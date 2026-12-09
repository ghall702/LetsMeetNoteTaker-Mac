import XCTest
@testable import LessonNotesCore

/// New recordings are transcribed as soon as they're found; confirming the lesson later reuses
/// that transcript instead of transcribing again.
final class EarlyTranscriptionTests: XCTestCase {
    /// Real files on disk (early transcription hashes the recording).
    func makeFiles(_ h: Harness, _ n: Int) throws -> [URL] {
        let dir = h.dir.appendingPathComponent("zoom", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try (0..<n).map { i in
            let u = dir.appendingPathComponent("zoom_\(i).mp4")
            try Data("recording \(i) \(UUID())".utf8).write(to: u)
            return u
        }
    }

    func request(_ u: URL) -> EarlyTranscriptionRequest {
        EarlyTranscriptionRequest(path: u.path, filename: u.lastPathComponent,
                                  fileSize: (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value ?? 0)
    }

    func confirm(_ h: Harness, files: [URL], mode: ProcessingMode, hashed: Bool = true) throws -> Lesson {
        var s = h.store.settings
        s.timeZoneIdentifier = "Europe/London"
        let recs = try files.enumerated().map { i, u in
            RecordingRef(filename: u.lastPathComponent, path: u.path, durationSec: 600, recordedAt: nil,
                         sha256: hashed ? try SHA256Hasher.hexOfFile(at: u) : nil, fileSize: request(u).fileSize, order: i)
        }
        let c = LessonConfirmation(roomId: roomEE, roomName: "LetsMeet - EE", studentId: nil, pupilName: "Ellie", lessonDate: "2027-01-15",
                                   startedAt: nil, dateSource: .zoomFolder, mode: mode, meetingTopic: "LetsMeet - EE", sourceFolder: "/tmp", recordings: recs)
        let l = try LessonFactory.make(c, settings: s, held: false, now: h.clock.value)
        h.store.addLesson(l)
        return l
    }

    func testFoundRecordingsAreTranscribedBeforeConfirmationAndReused() async throws {
        let h = try Harness()
        let files = try makeFiles(h, 2)
        let engine = h.engine()
        let events = Box<[EngineEvent]>([])
        await engine.setEventHandler { e in events.mutate { $0.append(e) } }
        await engine.requestEarlyTranscription(files.map(request))
        await engine.runUntilIdle()
        XCTAssertEqual(h.transcriber.calls.value, 2, "both recordings transcribed straight away")
        XCTAssertEqual(h.store.earlyTranscripts.all().count, 2)
        let status = await engine.earlyStatus
        XCTAssertEqual(status[files[0].path], .ready)
        XCTAssertTrue(events.value.contains(.early(path: files[1].path, status: .ready)))
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: h.tempRoot.path)) ?? []
        XCTAssertFalse(leftovers.contains { $0.hasPrefix("early-") }, "temporary audio removed")

        // Next day: George confirms it as a combined lesson.
        let l = try confirm(h, files: files, mode: .combined)
        await engine.runUntilIdle()
        let job = h.store.lesson(id: l.id)!.jobs[0]
        XCTAssertEqual(job.stage, .submitted)
        XCTAssertEqual(h.transcriber.calls.value, 2, "no second transcription")
        XCTAssertEqual(h.extractor.calls.value.count, 2, "no second audio extraction")
        let saved = h.store.transcript(jobId: job.id)!
        XCTAssertEqual(saved.parts.count, 2)
        XCTAssertEqual(saved.parts.map(\.recordingId), l.recordings.map(\.id), "parts belong to the confirmed recordings")
        XCTAssertEqual(saved.model, "whisperkit/test-model")
        XCTAssertEqual(h.store.earlyTranscripts.all().count, 0, "used early transcripts are tidied away")
        XCTAssertEqual(h.notes.calls.value, 1)
    }

    func testFoundByPathAndSizeBeforeHashing() async throws {
        let h = try Harness()
        let files = try makeFiles(h, 1)
        let engine = h.engine()
        await engine.requestEarlyTranscription(files.map(request))
        await engine.runUntilIdle()
        _ = try confirm(h, files: files, mode: .single, hashed: false)
        await engine.runUntilIdle()
        XCTAssertEqual(h.transcriber.calls.value, 1)
    }

    func testChangedTranscriptionSettingsMeanTranscribingAgain() async throws {
        let h = try Harness()
        let files = try makeFiles(h, 1)
        let engine = h.engine()
        await engine.requestEarlyTranscription(files.map(request))
        await engine.runUntilIdle()
        h.store.updateSettings { $0.transcriptionModel = "a-different-model" }
        _ = try confirm(h, files: files, mode: .single)
        await engine.runUntilIdle()
        XCTAssertEqual(h.transcriber.calls.value, 2, "an early transcript from another model is not reused")
    }

    func testDifferentContentIsNotReused() async throws {
        let h = try Harness()
        let files = try makeFiles(h, 1)
        let engine = h.engine()
        await engine.requestEarlyTranscription(files.map(request))
        await engine.runUntilIdle()
        // The file was replaced with a different recording of the same size? Use a different hash.
        try Data("something else entirely!!".utf8).write(to: files[0])
        _ = try confirm(h, files: files, mode: .single)
        await engine.runUntilIdle()
        XCTAssertEqual(h.transcriber.calls.value, 2)
    }

    func testOffInSettingsDoesNothing() async throws {
        let h = try Harness()
        h.store.updateSettings { $0.earlyTranscription = false }
        let files = try makeFiles(h, 1)
        let engine = h.engine()
        await engine.requestEarlyTranscription(files.map(request))
        await engine.runUntilIdle()
        XCTAssertEqual(h.transcriber.calls.value, 0)
        let status = await engine.earlyStatus
        XCTAssertNil(status[files[0].path])
    }

    func testPausedProcessingWaits() async throws {
        let h = try Harness()
        let files = try makeFiles(h, 1)
        let engine = h.engine()
        await engine.setPaused(true)
        await engine.requestEarlyTranscription(files.map(request))
        await engine.runUntilIdle()
        XCTAssertEqual(h.transcriber.calls.value, 0)
        await engine.setPaused(false)
        await engine.runUntilIdle()
        XCTAssertEqual(h.transcriber.calls.value, 1)
    }

    func testConfirmedLessonsComeFirst() async throws {
        let h = try Harness()
        let files = try makeFiles(h, 2)
        let engine = h.engine()
        // A confirmed lesson is already waiting for Whisper when a new recording appears.
        _ = try confirm(h, files: [files[0]], mode: .single)
        await engine.requestEarlyTranscription([request(files[1])])
        await engine.runUntilIdle()
        XCTAssertEqual(h.extractor.calls.value, ["zoom_0.mp4", "zoom_1.mp4"], "the confirmed lesson was transcribed first")
    }

    func testDismissedRecordingsAreForgottenAndDeleted() async throws {
        let h = try Harness()
        let files = try makeFiles(h, 1)
        let engine = h.engine()
        await engine.requestEarlyTranscription(files.map(request))
        await engine.runUntilIdle()
        XCTAssertEqual(h.store.earlyTranscripts.all().count, 1)
        await engine.forgetEarly(paths: [files[0].path], deleteTranscripts: true)
        XCTAssertEqual(h.store.earlyTranscripts.all().count, 0)
        let status = await engine.earlyStatus
        XCTAssertNil(status[files[0].path])
    }

    func testAlreadyTranscribedIsReportedReadyWithoutWork() async throws {
        let h = try Harness()
        let files = try makeFiles(h, 1)
        let first = h.engine()
        await first.requestEarlyTranscription(files.map(request))
        await first.runUntilIdle()
        // After a relaunch (a new engine), the recording is reported ready straight away.
        let engine = h.engine()
        await engine.requestEarlyTranscription(files.map(request))
        let status = await engine.earlyStatus
        XCTAssertEqual(status[files[0].path], .ready)
        await engine.runUntilIdle()
        XCTAssertEqual(h.transcriber.calls.value, 1)
    }

    func testOldUnusedEarlyTranscriptsArePurged() throws {
        let h = try Harness()
        let early = h.store.earlyTranscripts
        try early.save(EarlyTranscript(sha256: "abc", path: "/x.mp4", filename: "x.mp4", fileSize: 1, requestedModel: "", requestedLanguage: "en",
                                       modelId: "m", language: "en", segments: [], createdAt: Date(timeIntervalSince1970: 0)))
        early.purge(olderThan: Date(timeIntervalSince1970: 100))
        XCTAssertTrue(early.all().isEmpty)
    }

    func testSettingDecodesFromOlderData() throws {
        let data = try JSONEncoder().encode(AppSettings())
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj.removeValue(forKey: "earlyTranscription")
        let s = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertTrue(s.earlyTranscription, "on by default for existing installs")
    }
}

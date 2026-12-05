import XCTest
@testable import LessonNotesCore

/// Combined lessons where some recordings are left out of the AI notes
/// (e.g. a chat recorded before the lesson proper).
final class NotesExclusionTests: XCTestCase {
    func combined(_ h: Harness, recordings n: Int, excluding: [Int]) throws -> Lesson {
        var s = h.store.settings
        s.timeZoneIdentifier = "Europe/London"
        let recs = h.makeRecordings(n)
        var c = LessonConfirmation(roomId: roomEE, roomName: "LetsMeet - EE", studentId: nil, pupilName: "Ellie", lessonDate: "2027-01-15",
                                   startedAt: Date(timeIntervalSince1970: 1_800_000_000), dateSource: .zoomFolder, mode: .combined,
                                   meetingTopic: "LetsMeet - EE", sourceFolder: "/tmp", recordings: recs)
        c.notesExcludedRecordingIds = Set(excluding.map { recs[$0].id })
        let l = try LessonFactory.make(c, settings: s, held: false, now: h.clock.value)
        h.store.addLesson(l)
        return l
    }

    /// The mock transcriber says "Hello from <first 8 characters of the recording id>".
    func marker(_ r: RecordingRef) -> String { "Hello from \(r.id.uuidString.prefix(8))" }

    func testFactoryStoresExclusionsForCombinedOnly() throws {
        let h = try Harness()
        let l = try combined(h, recordings: 3, excluding: [0])
        XCTAssertEqual(l.jobs[0].notesExcludedRecordingIds, [l.recordings[0].id])
        XCTAssertEqual(l.jobs[0].recordingIds.count, 3, "every recording is still part of the lesson")

        // Excluding every recording is ignored: something must be written up.
        let all = try combined(h, recordings: 2, excluding: [0, 1])
        XCTAssertNil(all.jobs[0].notesExcludedRecordingIds)

        // Separate lessons don't use exclusions.
        var s = h.store.settings
        s.timeZoneIdentifier = "Europe/London"
        let recs = h.makeRecordings(2)
        var c = LessonConfirmation(roomId: roomEE, roomName: "LetsMeet - EE", studentId: nil, pupilName: "Ellie", lessonDate: "2027-01-15",
                                   startedAt: nil, dateSource: .zoomFolder, mode: .separate, meetingTopic: "x", sourceFolder: "/tmp", recordings: recs)
        c.notesExcludedRecordingIds = [recs[0].id]
        let sep = try LessonFactory.make(c, settings: s, held: false)
        XCTAssertTrue(sep.jobs.allSatisfy { $0.notesExcludedRecordingIds == nil })
    }

    func testExcludedRecordingIsTranscribedAndUploadedButNotSentToOpenAI() async throws {
        let h = try Harness()
        let l = try combined(h, recordings: 3, excluding: [0])
        await h.engine().runUntilIdle()
        let job = h.store.lesson(id: l.id)!.jobs[0]
        XCTAssertEqual(job.stage, .submitted)
        XCTAssertEqual(h.transcriber.calls.value, 3, "all three recordings were transcribed")

        let full = h.store.transcript(jobId: job.id)!.renderedText(timeZone: london)
        let body = try JSONSerialization.jsonObject(with: h.submitter.bodies.value[0]) as! [String: Any]
        XCTAssertEqual(body["transcript"] as? String, full, "LetsMeet gets the full transcript")
        XCTAssertEqual((body["recordings"] as? [[String: Any]])?.count, 3, "every recording is listed")
        XCTAssertTrue(full.contains(marker(l.recordings[0])))

        let sent = h.notes.lastTranscript.value
        XCTAssertFalse(sent.contains(marker(l.recordings[0])), "the chat recording was not sent to OpenAI")
        XCTAssertTrue(sent.contains(marker(l.recordings[1])))
        XCTAssertTrue(sent.contains(marker(l.recordings[2])))
        XCTAssertTrue(sent.contains("--- Part 2"), "parts are numbered among the included recordings")
        XCTAssertFalse(sent.contains("--- Part 3"))
        let summary = h.notes.lastContext.value?.recordingSummary ?? ""
        XCTAssertTrue(summary.contains("2 recordings combined"), summary)
        XCTAssertTrue(summary.contains("1 other recording was left out"), summary)
        XCTAssertFalse(summary.contains("zoom_0.mp4"), summary)
    }

    func testNoExclusionsSendsEverything() async throws {
        let h = try Harness()
        let l = try combined(h, recordings: 2, excluding: [])
        await h.engine().runUntilIdle()
        let job = h.store.lesson(id: l.id)!.jobs[0]
        XCTAssertEqual(h.notes.lastTranscript.value, h.store.transcript(jobId: job.id)!.renderedText(timeZone: london))
    }

    func testRegenerateCanChangeWhichRecordingsAreUsed() async throws {
        let h = try Harness()
        let l = try combined(h, recordings: 3, excluding: [0])
        await h.engine().runUntilIdle()
        let jobId = l.jobs[0].id
        let producer = FixedProducer(notes: GeneratedNotes(title: "Again", overview: "o"))

        // Keep the lesson's choice.
        _ = try await NotesRegeneration.regenerate(store: h.store, jobId: jobId, options: RegenerationOptions(), producer: producer, now: h.clock.value)
        XCTAssertFalse(producer.calls.value.last!.contains(marker(l.recordings[0])))

        // Now include everything except the last recording.
        _ = try await NotesRegeneration.regenerate(store: h.store, jobId: jobId,
                                                   options: RegenerationOptions(notesExcludedRecordingIds: [l.recordings[2].id]),
                                                   producer: producer, now: h.clock.value)
        let sent = producer.calls.value.last!
        XCTAssertTrue(sent.contains(marker(l.recordings[0])))
        XCTAssertFalse(sent.contains(marker(l.recordings[2])))
        XCTAssertEqual(h.store.job(id: jobId)?.notesExcludedRecordingIds, [l.recordings[2].id], "the new choice is kept")

        // Including everything clears the choice.
        _ = try await NotesRegeneration.regenerate(store: h.store, jobId: jobId,
                                                   options: RegenerationOptions(notesExcludedRecordingIds: []), producer: producer, now: h.clock.value)
        XCTAssertNil(h.store.job(id: jobId)?.notesExcludedRecordingIds)
    }

    func testReprocessKeepsTheChoiceForTheNewRecordingIds() throws {
        let h = try Harness()
        let l = try combined(h, recordings: 3, excluding: [1])
        let again = try LessonFactory.reprocess(l, settings: h.store.settings, held: false)
        XCTAssertEqual(again.jobs[0].notesExcludedRecordingIds, [again.recordings[1].id])
        XCTAssertNotEqual(again.recordings[1].id, l.recordings[1].id)
    }

    func testOlderSavedJobsDecodeWithoutTheField() throws {
        let job = Job(submissionId: "s", partLetter: "a", recordingIds: [UUID()])
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as! [String: Any]
        obj.removeValue(forKey: "notesExcludedRecordingIds")
        let decoded = try JSONDecoder().decode(Job.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertNil(decoded.notesExcludedRecordingIds)
    }
}

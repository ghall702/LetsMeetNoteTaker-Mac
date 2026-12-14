import XCTest
@testable import LessonNotesCore

/// Notes that aren't LetsMeet lessons: written the same way, but kept on this Mac.
final class MeetingNotesTests: XCTestCase {
    func addMeeting(_ h: Harness, type: MeetingType = .parentsMeeting, prompt: String? = nil, instructions: String = "", recordings n: Int = 1) throws -> Lesson {
        var s = h.store.settings
        s.timeZoneIdentifier = "Europe/London"
        var c = LessonConfirmation(roomId: "", roomName: "", studentId: nil, pupilName: "Parents' evening", lessonDate: "2027-01-15",
                                   startedAt: nil, dateSource: .zoomFolder, mode: n > 1 ? .combined : .single,
                                   meetingTopic: "George's Zoom Meeting", sourceFolder: "/tmp", recordings: h.makeRecordings(n))
        c.meeting = MeetingDetails(type: type, title: "Daniel's parents", prompt: prompt, instructions: instructions)
        let l = try LessonFactory.make(c, settings: s, held: false, now: h.clock.value)
        h.store.addLesson(l)
        return l
    }

    func testMeetingNeedsNoRoomAndKeepsItsDetails() throws {
        let h = try Harness()
        let l = try addMeeting(h, instructions: "Mention the mock exam.")
        XCTAssertTrue(l.isMeeting)
        XCTAssertEqual(l.meeting?.type, .parentsMeeting)
        XCTAssertEqual(l.meeting?.prompt, MeetingType.parentsMeeting.defaultPrompt, "starts from the preset")
        XCTAssertTrue(l.meeting!.effectiveInstructions.contains("Mention the mock exam."))
        XCTAssertTrue(l.meeting!.effectiveInstructions.contains("Required rules"))
        // A lesson still needs a valid room.
        var c = LessonConfirmation(roomId: "", roomName: "", studentId: nil, pupilName: "x", lessonDate: "2027-01-15", startedAt: nil,
                                   dateSource: .zoomFolder, mode: .single, meetingTopic: "x", sourceFolder: "/tmp", recordings: h.makeRecordings(1))
        XCTAssertThrowsError(try LessonFactory.make(c, settings: h.store.settings, held: false))
        c.meeting = MeetingDetails(type: .other, title: "")
        XCTAssertNoThrow(try LessonFactory.make(c, settings: h.store.settings, held: false))
    }

    func testMeetingIsTranscribedWrittenAndKeptLocally() async throws {
        let h = try Harness()
        let l = try addMeeting(h, prompt: "Custom meeting prompt", instructions: "Keep it short.")
        let events = Box<[EngineEvent]>([])
        let engine = h.engine()
        await engine.setEventHandler { e in events.mutate { $0.append(e) } }
        await engine.runUntilIdle()
        let job = h.store.lesson(id: l.id)!.jobs[0]
        XCTAssertEqual(job.stage, .saved)
        XCTAssertEqual(job.stage.label, "Notes ready")
        XCTAssertEqual(h.transcriber.calls.value, 1)
        XCTAssertEqual(h.notes.calls.value, 0, "the lesson-notes writer isn't used")
        XCTAssertTrue(h.submitter.bodies.value.isEmpty, "nothing is uploaded to LetsMeet")
        XCTAssertNil(job.noteId)
        XCTAssertNil(job.video)
        XCTAssertEqual(job.currentMeetingNotes?.title, "Meeting with Mrs Smith")
        XCTAssertEqual(job.currentMeetingNotes?.source, .generated)
        XCTAssertEqual(h.store.lesson(id: l.id)!.displayTitle, "Meeting with Mrs Smith")
        let sent = h.meetingNotes.calls.value[0]
        XCTAssertTrue(sent.hasPrefix("WRITE\nCustom meeting prompt"))
        XCTAssertTrue(sent.contains("Keep it short."))
        XCTAssertTrue(sent.contains("We practised fractions."), "the transcript was sent")
        XCTAssertEqual(h.meetingNotes.lastContext.value?.type, .parentsMeeting)
        XCTAssertTrue(events.value.contains(.saved(jobId: job.id)))
        XCTAssertTrue(h.store.transcript(jobId: job.id) != nil, "the transcript is kept for regenerating")
        // A later engine pass leaves it alone.
        await h.engine().runUntilIdle()
        XCTAssertEqual(h.meetingNotes.calls.value.count, 1)
    }

    func testMeetingFilesAreUsedAsContextAndNeverUploaded() async throws {
        let h = try Harness()
        let l = try addMeeting(h)
        let f = h.dir.appendingPathComponent("Agenda.txt")
        try Data("1. Mock results\n2. Revision plan".utf8).write(to: f)
        try h.store.addAttachment(from: f, toJob: l.jobs[0].id, shareWithPupil: false, includeInContext: true)
        await h.engine().runUntilIdle()
        let materials = h.meetingNotes.lastContext.value?.materials ?? []
        XCTAssertEqual(materials.map(\.filename), ["Agenda.txt"])
        XCTAssertTrue(h.meetingNotes.lastContext.value!.header().contains("Files provided for context"))
        XCTAssertTrue(h.submitter.bodies.value.isEmpty)
        XCTAssertTrue(h.submitter.files.value.isEmpty, "files are never uploaded for meetings")
    }

    func testReviseEditRestoreAndRewrite() async throws {
        let h = try Harness()
        let l = try addMeeting(h)
        await h.engine().runUntilIdle()
        let jobId = l.jobs[0].id

        let revised = try await MeetingNotesActions.revise(store: h.store, jobId: jobId, changeRequest: "Add the action to send the report",
                                                           producer: h.meetingNotes, now: h.clock.value)
        XCTAssertEqual(revised.source, .revised)
        XCTAssertEqual(revised.changeRequest, "Add the action to send the report")
        XCTAssertTrue(h.meetingNotes.calls.value.last!.contains("We discussed Daniel's progress."), "revision starts from the current notes")
        XCTAssertEqual(h.store.job(id: jobId)?.meetingVersions?.count, 2)

        await XCTAssertThrowsErrorAsync(try await MeetingNotesActions.revise(store: h.store, jobId: jobId, changeRequest: "  ",
                                                                             producer: h.meetingNotes))

        let edited = try MeetingNotesActions.saveEdit(store: h.store, jobId: jobId, title: "Parents' meeting — Daniel", markdown: "My own words")
        XCTAssertEqual(edited?.source, .edited)
        XCTAssertNil(try MeetingNotesActions.saveEdit(store: h.store, jobId: jobId, title: "Parents' meeting — Daniel", markdown: "My own words"),
                     "no version when nothing changed")

        let first = h.store.job(id: jobId)!.meetingVersions![0]
        let restored = try MeetingNotesActions.restore(store: h.store, jobId: jobId, versionId: first.id)
        XCTAssertEqual(restored.markdown, first.markdown)
        XCTAssertEqual(h.store.job(id: jobId)?.meetingVersions?.count, 4, "nothing is lost")

        var details = h.store.lesson(id: l.id)!.meeting!
        details.type = .professional
        details.prompt = MeetingType.professional.defaultPrompt
        let rewritten = try await MeetingNotesActions.rewrite(store: h.store, jobId: jobId, details: details, producer: h.meetingNotes)
        XCTAssertEqual(rewritten.source, .regenerated)
        XCTAssertEqual(h.store.lesson(id: l.id)?.meeting?.type, .professional, "the new choice is kept")
        XCTAssertTrue(h.meetingNotes.calls.value.last!.contains("professional minutes"))
    }

    func testLessonsCantUseMeetingActions() async throws {
        let h = try Harness()
        let l = try h.addLesson(mode: .single, recordings: 1)
        XCTAssertThrowsError(try MeetingNotesActions.saveEdit(store: h.store, jobId: l.jobs[0].id, title: "x", markdown: "y")) {
            XCTAssertEqual($0 as? MeetingNotesError, .notAMeeting)
        }
    }

    func testLessonChangeRequestRevisesTheCurrentNotes() async throws {
        let h = try Harness()
        let l = try h.addLesson(mode: .single, recordings: 1)
        await h.engine().runUntilIdle()
        let jobId = l.jobs[0].id
        let producer = FixedProducer(notes: GeneratedNotes(title: "Fractions", overview: "Shorter."))
        let v = try await NotesRegeneration.regenerate(store: h.store, jobId: jobId,
                                                       options: RegenerationOptions(changeRequest: "Make the overview shorter"),
                                                       producer: producer, now: h.clock.value)
        let sent = producer.calls.value[0]
        XCTAssertTrue(sent.contains("REVISION TASK"))
        XCTAssertTrue(sent.contains("Make the overview shorter"))
        XCTAssertTrue(sent.contains("\"title\" : \"Fractions\""), "the current notes are included")
        XCTAssertEqual(v.state, .draft, "reviewed before replacing, as before")
        XCTAssertEqual(v.additionalInstructions, "Changes asked for: Make the overview shorter")

        // With the website's current text (edited in Admin Tools), that is revised instead.
        let live = RemoteNoteContent(title: "Fractions (edited)", summary: "## Overview\nEdited on the website.", version: 7)
        let v2 = try await NotesRegeneration.regenerate(store: h.store, jobId: jobId,
                                                        options: RegenerationOptions(changeRequest: "Add homework", liveContent: live),
                                                        producer: producer, now: h.clock.value)
        XCTAssertTrue(producer.calls.value[1].contains("Edited on the website."))
        XCTAssertEqual(v2.baseVersion, 7, "replacement is based on the website's version")

        // Without a change request, it is a fresh regeneration as before.
        _ = try await NotesRegeneration.regenerate(store: h.store, jobId: jobId, options: RegenerationOptions(), producer: producer, now: h.clock.value)
        XCTAssertFalse(producer.calls.value[2].contains("REVISION TASK"))
    }

    func testSchemaParsing() throws {
        let r = try MeetingNotesSchema.parse(###"{"title":"  Catch-up ","notes_markdown":"## Summary\nHi"}"###)
        XCTAssertEqual(r.title, "Catch-up")
        XCTAssertEqual(r.markdown, "## Summary\nHi")
        XCTAssertThrowsError(try MeetingNotesSchema.parse(#"{"title":"x","notes_markdown":"  "}"#))
        XCTAssertThrowsError(try MeetingNotesSchema.parse("not json"))
        let body = ResponsesRequest(model: "m", instructions: "i", userContent: "u", format: .meetingNotes).body(stream: false)
        let format = (body["text"] as? [String: Any])?["format"] as? [String: Any]
        XCTAssertEqual(format?["name"] as? String, "meeting_notes")
        let lessonBody = ResponsesRequest(model: "m", instructions: "i", userContent: "u").body(stream: false)
        XCTAssertEqual(((lessonBody["text"] as? [String: Any])?["format"] as? [String: Any])?["name"] as? String, NotesSchema.name)
    }

    func testOlderLessonsDecodeAsLessons() throws {
        let h = try Harness()
        let l = try h.addLesson(mode: .single, recordings: 1)
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(l)) as! [String: Any]
        obj.removeValue(forKey: "kind")
        obj.removeValue(forKey: "meeting")
        let decoded = try JSONDecoder().decode(Lesson.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertFalse(decoded.isMeeting)
    }

    func testRemoteContentIsRequestedAndDecoded() async throws {
        let transport = StubTransport { r in
            XCTAssertTrue(r.url!.absoluteString.hasSuffix("notes/note-1?include=content"))
            return StubTransport.json(200, ###"{"note_id":"note-1","submission_id":"s","status":"pending","version":7,"content":{"title":"T","summary":"## Overview\nHi","private_notes":"P","version":7,"updated_by":"George"}}"###)
        }
        let client = try LetsMeetClient(baseURLString: LetsMeetClient.defaultBaseURL, apiKey: "ghln_K", transport: transport)
        let r = try await client.status(of: "note-1", includeContent: true)
        XCTAssertEqual(r.content?.title, "T")
        XCTAssertEqual(r.content?.privateNotes, "P")
        XCTAssertTrue(r.content!.asMarkdown.contains("## Private tutor notes"))
        // Older website without the field.
        let old = try JSONDecoder().decode(NoteStatusResponse.self, from: Data(#"{"submission_id":"s","status":"pending"}"#.utf8))
        XCTAssertNil(old.content)
    }

    func testEveryPresetHasAPromptAndLabel() {
        for t in MeetingType.allCases {
            XCTAssertFalse(t.label.isEmpty)
            XCTAssertTrue(t.defaultPrompt.count > 100)
        }
    }
}

func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do { _ = try await expression(); XCTFail("expected an error", file: file, line: line) } catch {}
}

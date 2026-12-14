import Foundation

public enum MeetingNotesError: Error, LocalizedError, Equatable {
    case notFound
    case notAMeeting
    case noNotesYet
    case transcriptMissing
    case emptyRequest

    public var errorDescription: String? {
        switch self {
        case .notFound: return "Those notes could not be found."
        case .notAMeeting: return "These are lesson notes; use Regenerate on the lesson instead."
        case .noNotesYet: return "The notes haven't been written yet."
        case .transcriptMissing: return "The transcript is no longer on this Mac (deleted by the retention setting or manually), so the notes can't be rewritten. You can still edit them by hand."
        case .emptyRequest: return "Say what you'd like to change."
        }
    }
}

/// Changing notes that stay on this Mac. Every change adds a version; earlier versions can be restored.
public enum MeetingNotesActions {
    static func find(_ store: LibraryStore, _ jobId: UUID) throws -> (Lesson, Job) {
        guard let l = store.lesson(containingJob: jobId), let j = l.jobs.first(where: { $0.id == jobId }) else { throw MeetingNotesError.notFound }
        guard l.isMeeting else { throw MeetingNotesError.notAMeeting }
        return (l, j)
    }

    static func context(_ lesson: Lesson, _ job: Job, _ details: MeetingDetails, store: LibraryStore,
                        loader: MaterialLoader) -> MeetingRequestContext {
        MeetingRequestContext(type: details.type, title: details.title, date: lesson.lessonDate,
                              recordingSummary: NotesInput.recordingSummary(lesson: lesson, job: job),
                              materials: materials(store, job, loader))
    }

    /// Files added for context (never uploaded).
    public static func materials(_ store: LibraryStore, _ job: Job, _ loader: MaterialLoader) -> [ContextMaterial] {
        (job.attachments ?? []).filter(\.includeInContext).map { loader.load($0, at: store.attachmentURL(jobId: job.id, $0)) }
    }

    @discardableResult
    static func append(_ store: LibraryStore, _ jobId: UUID, _ notes: MeetingNotes, now: Date) -> MeetingNotes {
        store.updateJob(id: jobId, now: now) { j in
            var v = j.meetingVersions ?? []
            v.append(notes)
            j.meetingVersions = v
        }
        return notes
    }

    /// "What would you like to change?" — revises the current notes, using the transcript for facts.
    @discardableResult
    public static func revise(store: LibraryStore, jobId: UUID, changeRequest: String, producer: MeetingNotesProducing,
                              materialLoader: MaterialLoader = MaterialLoader(), now: Date = Date(),
                              progress: @escaping @Sendable (Double, String) -> Void = { _, _ in }) async throws -> MeetingNotes {
        let (lesson, job) = try find(store, jobId)
        let change = changeRequest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !change.isEmpty else { throw MeetingNotesError.emptyRequest }
        guard let current = job.currentMeetingNotes else { throw MeetingNotesError.noNotesYet }
        guard job.hasTranscript, let transcript = store.transcript(jobId: jobId) else { throw MeetingNotesError.transcriptMissing }
        let details = lesson.meeting ?? MeetingDetails(type: .other, title: lesson.meetingTopic)
        let produced = try await UsageContext.$current.withValue(UsageContext(lessonId: lesson.id, jobId: jobId, purpose: .regenerate)) {
            try await producer.reviseMeetingNotes(current: current, changeRequest: change,
                                                  transcript: NotesInput.transcriptText(transcript, lesson: lesson, job: job),
                                                  context: context(lesson, job, details, store: store, loader: materialLoader), instructions: details.effectiveInstructions, progress: progress)
        }
        return append(store, jobId, MeetingNotes(title: produced.title, markdown: produced.markdown, createdAt: now, source: .revised,
                                                 model: produced.model, changeRequest: change), now: now)
    }

    /// Writes the notes again from the transcript, optionally with a different type, prompt or instructions
    /// (saved for the meeting).
    @discardableResult
    public static func rewrite(store: LibraryStore, jobId: UUID, details newDetails: MeetingDetails? = nil, producer: MeetingNotesProducing,
                               materialLoader: MaterialLoader = MaterialLoader(), now: Date = Date(), progress: @escaping @Sendable (Double, String) -> Void = { _, _ in }) async throws -> MeetingNotes {
        var (lesson, job) = try find(store, jobId)
        _ = job
        guard job.hasTranscript, let transcript = store.transcript(jobId: jobId) else { throw MeetingNotesError.transcriptMissing }
        if let newDetails {
            store.updateLesson(id: lesson.id) { $0.meeting = newDetails }
            lesson.meeting = newDetails
        }
        let details = lesson.meeting ?? MeetingDetails(type: .other, title: lesson.meetingTopic)
        let produced = try await UsageContext.$current.withValue(UsageContext(lessonId: lesson.id, jobId: jobId, purpose: .regenerate)) {
            try await producer.produceMeetingNotes(transcript: NotesInput.transcriptText(transcript, lesson: lesson, job: job),
                                                   context: context(lesson, job, details, store: store, loader: materialLoader), instructions: details.effectiveInstructions, progress: progress)
        }
        job = store.job(id: jobId) ?? job
        _ = job
        return append(store, jobId, MeetingNotes(title: produced.title, markdown: produced.markdown, createdAt: now, source: .regenerated,
                                                 model: produced.model), now: now)
    }

    /// Saves George's own edits (nothing is added if nothing changed).
    @discardableResult
    public static func saveEdit(store: LibraryStore, jobId: UUID, title: String, markdown: String, now: Date = Date()) throws -> MeetingNotes? {
        let (_, job) = try find(store, jobId)
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = job.currentMeetingNotes, c.title == t, c.markdown == markdown { return nil }
        return append(store, jobId, MeetingNotes(title: t, markdown: markdown, createdAt: now, source: .edited), now: now)
    }

    /// Makes an earlier version current again (as a new version, so nothing is lost).
    @discardableResult
    public static func restore(store: LibraryStore, jobId: UUID, versionId: UUID, now: Date = Date()) throws -> MeetingNotes {
        let (_, job) = try find(store, jobId)
        guard let v = job.meetingVersions?.first(where: { $0.id == versionId }) else { throw MeetingNotesError.notFound }
        return append(store, jobId, MeetingNotes(title: v.title, markdown: v.markdown, createdAt: now, source: .restored, model: v.model), now: now)
    }
}

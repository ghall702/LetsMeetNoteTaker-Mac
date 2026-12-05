import Foundation

/// What OpenAI reads for a job: the transcript of the recordings marked "in notes", and a short
/// description of them. Everything is still transcribed, stored and uploaded in full.
public enum NotesInput {
    /// Recordings of the job that the notes are written from (never empty while the job has recordings).
    public static func includedRecordings(lesson: Lesson, job: Job, excluding: Set<UUID>? = nil) -> [RecordingRef] {
        let recs = lesson.recordings(for: job)
        let skip = excluding ?? Set(job.notesExcludedRecordingIds ?? [])
        let kept = recs.filter { !skip.contains($0.id) }
        return kept.isEmpty ? recs : kept
    }

    /// Transcript text for OpenAI: only the included parts, numbered among themselves.
    public static func transcriptText(_ transcript: StoredTranscript, lesson: Lesson, job: Job, excluding: Set<UUID>? = nil) -> String {
        let included = Set(includedRecordings(lesson: lesson, job: job, excluding: excluding).map(\.id))
        var copy = transcript
        let parts = transcript.parts.filter { included.contains($0.recordingId) }
        if !parts.isEmpty { copy.parts = parts }
        return copy.renderedText(timeZone: lesson.timeZone)
    }

    /// The "recordings" line in the request context.
    public static func recordingSummary(lesson: Lesson, job: Job, excluding: Set<UUID>? = nil) -> String {
        let all = lesson.recordings(for: job)
        let recs = includedRecordings(lesson: lesson, job: job, excluding: excluding)
        if recs.count == 1 {
            let r = recs[0]
            var s = "\(r.filename), \(CoreFormat.duration(r.durationSec))"
            if all.count > 1 { s += " (the part of the lesson to write notes about; \(all.count - 1) other recording\(all.count == 2 ? " was" : "s were") left out)" }
            return s
        }
        var s = "\(recs.count) recordings combined in order (\(recs.map(\.filename).joined(separator: ", ")))"
        if all.count > recs.count { s += "; \(all.count - recs.count) other recording\(all.count - recs.count == 1 ? " was" : "s were") left out" }
        return s
    }

    /// Maps exclusions from one set of recordings onto a copy with new ids (same order).
    public static func remapExclusions(_ excluded: [UUID]?, from old: [RecordingRef], to new: [RecordingRef]) -> [UUID]? {
        guard let excluded, !excluded.isEmpty else { return nil }
        let skip = Set(excluded)
        let mapped = zip(old, new).filter { skip.contains($0.0.id) }.map { $0.1.id }
        return mapped.isEmpty ? nil : mapped
    }
}

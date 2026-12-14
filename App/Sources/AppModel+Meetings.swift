import Foundation
import SwiftUI
import LessonNotesCore

/// Notes that aren't LetsMeet lessons (kept on this Mac), and "what would you like to change?".
extension AppModel {
    nonisolated static func makeMeetingProducer(store: LibraryStore, usage: UsageMonitor?, model: String? = nil,
                                                effort: ReasoningEffort? = nil) throws -> MeetingNotesProducing {
        guard let key = KeychainStore.get(.openAI) else { throw OpenAIError.missingKey }
        let s = store.settings
        let m = (model ?? s.openAIModel).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { throw OpenAIError.modelUnavailable("No OpenAI model selected in Settings.") }
        var client = try OpenAIClient(apiKey: key, transport: URLSessionTransport(timeout: 900))
        client.usageMonitor = usage
        return MeetingNotesGenerator(performer: client, model: m, effort: effort ?? s.reasoningEffort,
                                     chunkThresholdTokens: s.chunkThresholdTokens, maxOutputTokens: s.maxOutputTokens)
    }

    var meetings: [Lesson] { lessons.filter(\.isMeeting) }

    /// "What would you like to change?" for notes kept on this Mac.
    func reviseMeeting(_ job: Job, changeRequest: String, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let producer = try Self.makeMeetingProducer(store: store, usage: usageMonitor)
        try await MeetingNotesActions.revise(store: store, jobId: job.id, changeRequest: changeRequest, producer: producer,
                                             materialLoader: AppMaterials.loader, progress: progress)
        reload()
    }

    /// Writes the notes again from the transcript with a (possibly new) type, prompt and instructions.
    func rewriteMeeting(_ job: Job, details: MeetingDetails, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let producer = try Self.makeMeetingProducer(store: store, usage: usageMonitor)
        try await MeetingNotesActions.rewrite(store: store, jobId: job.id, details: details, producer: producer,
                                              materialLoader: AppMaterials.loader, progress: progress)
        reload()
    }

    /// Files for a meeting: read by OpenAI only, never uploaded. Used the next time the notes are regenerated.
    func addMeetingFiles(_ urls: [URL], to job: Job) {
        var problems: [String] = []
        for u in urls {
            let name = AttachmentRules.storedFilename(u.lastPathComponent, pdfPreviewPrefix: settings.pdfPreviewPrefix)
            do { try store.addAttachment(from: u, toJob: job.id, role: AttachmentPicker.guessRole(name), shareWithPupil: false, includeInContext: true) }
            catch { problems.append(error.localizedDescription) }
        }
        if !problems.isEmpty { banner = "Some files could not be added: " + problems.joined(separator: " ") }
        reload()
    }

    func removeMeetingFile(_ a: LessonAttachment, from job: Job) {
        do { try store.removeAttachment(jobId: job.id, id: a.id) } catch { banner = error.localizedDescription }
        reload()
    }

    func saveMeetingEdit(_ job: Job, title: String, markdown: String) {
        do { try MeetingNotesActions.saveEdit(store: store, jobId: job.id, title: title, markdown: markdown) }
        catch { banner = error.localizedDescription }
        reload()
    }

    func restoreMeetingVersion(_ job: Job, _ version: MeetingNotes) {
        do { try MeetingNotesActions.restore(store: store, jobId: job.id, versionId: version.id) }
        catch { banner = error.localizedDescription }
        reload()
    }

    /// The note's text as it is now on LetsMeet (including edits made in Admin Tools), if the
    /// website supports returning it. nil = use the copy on this Mac.
    func fetchLiveContent(_ job: Job) async -> RemoteNoteContent? {
        let id = job.noteId ?? job.submissionId
        guard job.stage == .submitted, !isDemo,
              let key = KeychainStore.get(.website), !key.isEmpty,
              let client = try? LetsMeetClient(baseURLString: settings.websiteBaseURL, apiKey: key, transport: URLSessionTransport(timeout: 30))
        else { return nil }
        return (try? await client.status(of: id, includeContent: true))?.content
    }

    /// Transcribes a short dictation with the same on-device Whisper model.
    func transcribeDictation(_ url: URL) async throws -> String {
        guard let t = dictationTranscriber else { throw DictationError.unavailable }
        let out = try await t.transcribe(audioURL: url, language: settings.transcriptionLanguage) { _ in }
        return out.segments.map { TranscriptCleaner.clean($0.text) }.filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum DictationError: LocalizedError {
    case unavailable, microphoneDenied, nothingHeard
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Dictation needs a Whisper model. Download one in Settings → Transcription."
        case .microphoneDenied: return "Lesson Notes isn't allowed to use the microphone. Turn it on in System Settings → Privacy & Security → Microphone."
        case .nothingHeard: return "Nothing was heard. Try again a little closer to the microphone."
        }
    }
}

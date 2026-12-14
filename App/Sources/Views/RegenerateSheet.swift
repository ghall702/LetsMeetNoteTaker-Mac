import SwiftUI
import AppKit
import LessonNotesCore

/// Regenerate notes from the saved transcript, review/compare, then replace or discard.
struct RegenerateSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let lessonId: UUID
    let jobId: UUID
    let initialDraftId: UUID?

    init(lessonId: UUID, jobId: UUID, initialDraftId: UUID? = nil) {
        self.lessonId = lessonId
        self.jobId = jobId
        self.initialDraftId = initialDraftId
    }

    enum Phase: Equatable { case options, generating, review(UUID) }

    @State private var phase: Phase = .options
    @State private var useTemporaryPrompt = false
    @State private var temporaryPrompt = ""
    @State private var modelId = ""
    @State private var effort: ReasoningEffort = .modelDefault
    @State private var extra = ""
    @State private var progressValue = 0.0
    @State private var progressMessage = "Writing lesson notes…"
    @State private var error: String?
    @State private var confirmReplace = false
    @State private var resultMessage: String?
    @State private var task: Task<Void, Never>?
    /// Combined lessons: recordings left out of what OpenAI reads.
    @State private var notesExcluded = Set<UUID>()
    /// "What would you like to change?"
    @State private var changeRequest = ""
    /// The note as it is on LetsMeet now (nil: not uploaded, or the website can't send it yet).
    @State private var liveContent: RemoteNoteContent?
    @State private var checkingLive = false

    var lesson: Lesson? { model.lesson(lessonId) }
    var job: Job? { lesson?.jobs.first { $0.id == jobId } }
    var mapping: StudentMapping? { model.store.mapping(id: lesson?.studentId) }
    var currentPrompt: ResolvedPrompt { PromptResolver.resolve(globalPrompt: model.settings.globalPrompt, mapping: mapping) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text("Regenerate Notes").font(.title2.weight(.semibold))
                    if let l = lesson { Text("\(l.pupilName) · \(CoreFormat.longUKDate(l.lessonDate)) · uses the saved transcript (no re-transcription)").foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .padding(20)
            Divider()
            switch phase {
            case .options: optionsView
            case .generating: generatingView
            case .review(let id): reviewView(id)
            }
        }
        .frame(width: 1000, height: 760)
        .onAppear(perform: setUp)
        .task {
            guard let job, job.stage == .submitted, initialDraftId == nil else { return }
            checkingLive = true
            liveContent = await model.fetchLiveContent(job)
            checkingLive = false
        }
        .onDisappear { task?.cancel() }
    }

    var allRecordingsExcluded: Bool {
        guard let lesson, let job, lesson.mode == .combined else { return false }
        return notesExcluded.count >= lesson.recordings(for: job).count
    }

    func setUp() {
        modelId = model.settings.openAIModel
        effort = model.settings.reasoningEffort
        temporaryPrompt = currentPrompt.basePrompt
        notesExcluded = Set(job?.notesExcludedRecordingIds ?? [])
        if let id = initialDraftId { phase = .review(id) }
    }

    // MARK: Options

    var optionsView: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ChangeRequestBox(text: $changeRequest)
                    if checkingLive {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Getting the latest notes from LetsMeet…") }
                            .font(.caption).foregroundStyle(.secondary)
                    } else if let live = liveContent {
                        Label("Changes start from the notes as they are on LetsMeet now" + (live.updatedBy.map { " (last edited by \($0))" } ?? "") + ".",
                              systemImage: "checkmark.icloud").font(.caption).foregroundStyle(.secondary)
                    } else if job?.stage == .submitted {
                        Label("Changes start from the notes saved on this Mac. If you edited them on LetsMeet, you'll be asked before anything is overwritten.",
                              systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Leave this empty to write a completely new version instead. Either way you review it before it replaces anything.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Prompt") {
                    Picker("Prompt", selection: $useTemporaryPrompt) {
                        Text(currentPrompt.source == .custom ? "Student's custom prompt (current)" : "Global default prompt (current)").tag(false)
                        Text("Temporary custom prompt (this regeneration only)").tag(true)
                    }
                    .pickerStyle(.radioGroup)
                    if useTemporaryPrompt {
                        TextEditor(text: $temporaryPrompt)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 160)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                        Text("Not saved. Your global and student prompts stay as they are.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let lesson, let job, lesson.mode == .combined, lesson.recordings(for: job).count > 1 {
                    Section {
                        ForEach(lesson.recordings(for: job)) { r in
                            Toggle(isOn: Binding(get: { !notesExcluded.contains(r.id) }, set: { on in
                                if on { notesExcluded.remove(r.id) } else { notesExcluded.insert(r.id) }
                            })) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(r.filename)
                                    Text([r.recordedAt?.formatted(date: .omitted, time: .shortened), CoreFormat.duration(r.durationSec)]
                                            .compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    } header: {
                        Text("Recordings used for the notes")
                    } footer: {
                        Text(notesExcluded.count >= lesson.recordings(for: job).count
                             ? "Tick at least one recording."
                             : "Unticked recordings stay in the transcript and video on LetsMeet; OpenAI just doesn't read them. This choice is saved.")
                            .font(.caption).foregroundStyle(notesExcluded.count >= lesson.recordings(for: job).count ? Color.red : Color.secondary)
                    }
                }
                if let job {
                    Section {
                        JobAttachmentsSection(job: job, showsHeader: false)
                    } header: {
                        Text("Lesson files used as context")
                    } footer: {
                        Text("Tick or untick files for AI context or sharing, change what they are, or add files. These choices are saved. If the shared files differ from LetsMeet, accepting the new notes also replaces the files there.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Additional instructions (optional, this version only)") {
                    TextEditor(text: $extra)
                        .frame(minHeight: 70)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
                    Text("For example: “Add more detail on the persuasive techniques we analysed.”").font(.caption).foregroundStyle(.secondary)
                }
                Section("Model") {
                    HStack {
                        TextField("OpenAI model", text: $modelId).font(.body.monospaced())
                        Menu("Choose") {
                            ForEach(ModelCatalog.filterForNotes(model.modelList.models).prefix(40)) { m in
                                Button(m.id) { modelId = m.id }
                            }
                        }
                        .fixedSize()
                    }
                    Picker("Reasoning effort", selection: $effort) {
                        ForEach(ReasoningEffort.allCases) { Text($0.label).tag($0) }
                    }
                    Text("Only used for this regeneration; your default model in Settings is not changed.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).padding(.horizontal, 20).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(changeRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Generate New Version" : "Make Changes") { generate() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(modelId.trimmingCharacters(in: .whitespaces).isEmpty || allRecordingsExcluded || (useTemporaryPrompt && temporaryPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || !(job?.hasTranscript ?? false))
            }
            .padding(20)
        }
    }

    func generate() {
        guard let job else { return }
        error = nil
        progressValue = 0
        phase = .generating
        let excluded: Set<UUID>? = lesson?.mode == .combined ? notesExcluded : nil
        let options = RegenerationOptions(prompt: useTemporaryPrompt ? .temporary(temporaryPrompt) : .current, additionalInstructions: extra,
                                          notesExcludedRecordingIds: excluded, changeRequest: changeRequest, liveContent: liveContent)
        task = Task {
            do {
                let v = try await model.regenerate(job, options: options, model: modelId, effort: effort) { p, m in
                    Task { @MainActor in progressValue = p; progressMessage = m }
                }
                phase = .review(v.id)
            } catch is CancellationError {
                phase = .options
            } catch {
                self.error = error.localizedDescription
                phase = .options
            }
        }
    }

    var generatingView: some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView(value: progressValue).frame(width: 360)
            Text(progressMessage).foregroundStyle(.secondary)
            Text("The notes are only accepted once OpenAI reports the response as complete.").font(.caption).foregroundStyle(.tertiary)
            Button("Cancel") { task?.cancel(); phase = .options }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Review

    func describe(_ v: NoteVersion) -> String {
        var s = "Generated " + v.createdAt.shortDateTime + " with " + v.model
        if let e = v.effort, e != .modelDefault { s += " · effort " + e.label }
        if v.promptSource == .temporary { s += " · temporary prompt" }
        if v.additionalInstructions != nil { s += " · with additional instructions" }
        return s
    }

    @ViewBuilder func reviewView(_ versionId: UUID) -> some View {
        if let job, let draft = job.allNoteVersions.first(where: { $0.id == versionId }) {
            let current = job.currentVersion?.notes ?? job.notes ?? GeneratedNotes(title: "")
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(describe(draft)).font(.caption).foregroundStyle(.secondary)
                        CompareNotesView(left: current, leftTitle: "Current notes", right: draft.notes, rightTitle: "New version", rightAdjustments: draft.adjustments)
                    }
                    .padding(20)
                }
                Divider()
                if let resultMessage { Label(resultMessage, systemImage: "checkmark.circle.fill").foregroundStyle(.green).padding(.top, 8) }
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).padding(.top, 8) }
                HStack {
                    if draft.state == .draft {
                        Button("Discard This Version", role: .destructive) { model.discardDraft(job, draft); dismiss() }
                    } else {
                        Text("This version is \(draft.state.rawValue).").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Regenerate Again…") { phase = .options }
                    if draft.state == .draft {
                        Button("Replace Existing Notes…") { confirmReplace = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(20)
                .alert("Replace the existing notes?", isPresented: $confirmReplace) {
                    Button("Replace") {
                        do {
                            let outcome = try model.acceptDraft(job, draft)
                            resultMessage = outcome == .replacementQueued
                                ? "Replacement queued — the website note will return to Waiting for approval."
                                : "Notes replaced locally; they will be submitted with the full transcript."
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(job.stage == .submitted
                         ? "The note on the LetsMeet website will be updated (no duplicate is created) and will return to Waiting for approval until you approve it again. The current version is kept in this Mac's version history."
                         : "The local notes will be replaced before they are submitted. The current version is kept in the version history.")
                }
            }
        } else {
            Text("This version is no longer available.").padding()
        }
    }
}

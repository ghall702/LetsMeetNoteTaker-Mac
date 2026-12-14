import SwiftUI
import AppKit
import LessonNotesCore

/// Notes for recordings that aren't LetsMeet lessons. Nothing here is uploaded.
struct MeetingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var query = ""

    var filtered: [Lesson] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return model.meetings.filter { l in
            guard !q.isEmpty else { return true }
            let notes = l.jobs.compactMap { $0.currentMeetingNotes?.markdown }.joined(separator: " ")
            return [l.displayTitle, l.meeting?.type.label ?? "", CoreFormat.longUKDate(l.lessonDate), notes].contains { $0.lowercased().contains(q) }
        }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text("Meetings").font(Theme.serif(24)).foregroundStyle(Theme.ink)
                    Spacer()
                    Text("Kept on this Mac").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                List(selection: $model.selectedMeetingId) {
                    ForEach(filtered) { l in
                        MeetingRow(lesson: l).tag(l.id)
                            .contextMenu {
                                Button("Delete", role: .destructive) { model.deleteLocal(l) }
                            }
                    }
                }
                .scrollContentBackground(.hidden)
                .overlay {
                    if filtered.isEmpty {
                        VStack(spacing: 10) {
                            Sprig(color: Theme.sage).frame(width: 40, height: 40)
                            Text(model.meetings.isEmpty ? "No meeting notes yet" : "Nothing matches").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink2)
                            if model.meetings.isEmpty {
                                Text("When a recording isn't a lesson, choose “Not a lesson” on the Confirm screen. Its notes appear here and stay on this Mac.")
                                    .font(.system(size: 12)).foregroundStyle(Theme.ink3).multilineTextAlignment(.center).frame(maxWidth: 240)
                            }
                        }
                    }
                }
            }
            .background(Theme.sidebar.opacity(0.55))
            .frame(minWidth: 280, idealWidth: 320, maxWidth: 420)
            Group {
                if let id = model.selectedMeetingId, let l = model.lesson(id), l.isMeeting {
                    MeetingDetailView(lesson: l).id(l.id)
                } else {
                    VStack(spacing: 10) {
                        Sprig(color: Theme.sage).frame(width: 44, height: 44)
                        Text("Select notes").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search titles and notes")
        .navigationTitle("Meetings")
        .onAppear {
            if model.selectedMeetingId == nil { model.selectedMeetingId = filtered.first?.id }
        }
    }
}

struct MeetingRow: View {
    var lesson: Lesson
    var body: some View {
        let type = lesson.meeting?.type ?? .other
        HStack(alignment: .top, spacing: 11) {
            IconBadge(systemName: type.systemImage, tone: MeetingStyle.tone(type), size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(lesson.displayTitle).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(2)
                Text("\(type.label) · \(CoreFormat.longUKDate(lesson.lessonDate))").font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                FlowPills(spacing: 4) { ForEach(lesson.jobs) { StatusChip(job: $0) } }
            }
        }
        .padding(.vertical, 6)
    }
}

enum MeetingStyle {
    static func tone(_ t: MeetingType) -> Theme.Tone {
        switch t {
        case .lessonNotes: return .sage
        case .parentsMeeting: return .sand
        case .consultation: return .lavender
        case .professional: return .clay
        case .other: return .neutral
        }
    }
}

struct MeetingDetailView: View {
    @EnvironmentObject var model: AppModel
    var lesson: Lesson
    init(lesson: Lesson) { self.lesson = lesson }

    @State private var editing = false
    @State private var draftTitle = ""
    @State private var draftMarkdown = ""
    @State private var showRegenerate = false
    @State private var showTranscript = false
    @State private var confirmDelete = false
    @State private var exportError: String?

    var job: Job? { lesson.jobs.first }
    var notes: MeetingNotes? { job?.currentMeetingNotes }
    var type: MeetingType { lesson.meeting?.type ?? .other }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header.appearIn(0)
                if let job, job.stage.isActive || job.stage == .held || job.stage == .failed { statusCard(job).appearIn(1) }
                if notes != nil {
                    if editing { editor.appearIn(1) } else { notesCard.appearIn(1) }
                }
                if let job, !editing { filesCard(job).appearIn(2) }
                if lesson.jobs.count > 1 { otherParts }
            }
            .padding(.horizontal, 30).padding(.vertical, 24)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showRegenerate) {
            if let job { MeetingRegenerateSheet(lesson: lesson, job: job).environmentObject(model) }
        }
        .sheet(isPresented: $showTranscript) {
            if let job { MeetingTranscriptSheet(lesson: lesson, job: job).environmentObject(model) }
        }
        .alert("Delete these notes?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { model.deleteLocal(lesson); model.selectedMeetingId = nil }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the notes and transcript from this Mac. Your Zoom recordings are not touched.")
        }
        .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    // MARK: Header

    var eyebrow: String { "\(type.label) · \(CoreFormat.longUKDate(lesson.lessonDate))" }

    var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowPills(spacing: 8) {
                Pill(text: type.label, tone: MeetingStyle.tone(type), icon: type.systemImage).fixedSize()
                Text(CoreFormat.longUKDate(lesson.lessonDate)).font(.system(size: 12)).foregroundStyle(Theme.ink3).fixedSize().padding(.top, 3)
                if let n = notes {
                    Text("\(n.sourceLabel) · \(n.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 12)).foregroundStyle(Theme.ink3).fixedSize().padding(.top, 3)
                }
                Label("Not uploaded", systemImage: "lock").font(.system(size: 11)).foregroundStyle(Theme.ink3).fixedSize().padding(.top, 3)
            }
            Text(notes?.title ?? lesson.displayTitle).font(Theme.serif(32)).foregroundStyle(Theme.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if notes != nil && !editing {
                FlowPills(spacing: 8) {
                    Button { export(.pdf) } label: { Label("Export PDF", systemImage: "doc.richtext") }.buttonStyle(.primary)
                    Button { export(.word) } label: { Label("Export Word", systemImage: "doc.text") }.buttonStyle(.soft)
                    Button { showRegenerate = true } label: { Label("Regenerate…", systemImage: "sparkles") }.buttonStyle(.soft)
                    Button { startEditing() } label: { Label("Edit", systemImage: "pencil") }.buttonStyle(.soft)
                    Menu {
                        if let versions = job?.meetingVersions, versions.count > 1 {
                            Section("Earlier versions") {
                                ForEach(Array(versions.dropLast().reversed())) { v in
                                    Button("\(v.sourceLabel) — \(v.createdAt.formatted(date: .abbreviated, time: .shortened))") {
                                        if let job { model.restoreMeetingVersion(job, v) }
                                    }
                                }
                            }
                        }
                        Button("Show transcript") { showTranscript = true }.disabled(!(job?.hasTranscript ?? false))
                        Button("Copy notes as Markdown") { copyMarkdown() }
                        Divider()
                        Button("Delete…", role: .destructive) { confirmDelete = true }
                    } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.line2))
                }
            }
        }
    }

    func statusCard(_ job: Job) -> some View {
        let p = model.progress[job.id]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                StatusChip(job: job)
                Spacer()
                if job.stage == .failed { Button("Retry") { model.retry(job) }.buttonStyle(.primary) }
                if job.stage == .held { Button("Start") { model.start(job) }.buttonStyle(.primary) }
            }
            if job.stage.isActive {
                SoftBar(value: p?.fraction ?? 0)
                Text(p?.message ?? job.statusMessage ?? job.stage.label).font(.system(size: 12)).foregroundStyle(Theme.ink3)
            }
            if let e = job.error { Text(e.message).font(.system(size: 12.5)).foregroundStyle(Theme.clayInk).textSelection(.enabled) }
        }
        .cardSurface(padding: 16)
    }

    // MARK: Notes

    var notesCard: some View {
        MeetingNotesBody(markdown: notes?.markdown ?? "")
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(padding: 24, radius: 22)
            .onTapGesture(count: 2) { startEditing() }
            .help("Double-click to edit")
    }

    var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Editing").eyebrow()
                Spacer()
                Button("Cancel") { editing = false }.buttonStyle(.soft)
                Button("Save") { save() }.buttonStyle(.primary).keyboardShortcut("s", modifiers: .command)
            }
            TextField("Title", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(Theme.serif(24))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Notes (Markdown)").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                    TextEditor(text: $draftMarkdown)
                        .font(.system(size: 13, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 420)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.raised))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Preview").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                    ScrollView { MeetingNotesBody(markdown: draftMarkdown).padding(14) }
                        .frame(minHeight: 420)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line2))
                }
            }
            Text("## Heading · - bullet · - [ ] action · **bold** · *italic*").font(.system(size: 11)).foregroundStyle(Theme.ink3)
        }
    }

    /// Files OpenAI reads for these notes (never uploaded).
    func filesCard(_ job: Job) -> some View {
        let files = job.attachments ?? []
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                CardHeader(title: "Files for context", systemImage: "paperclip", tone: .lavender)
                Button { model.addMeetingFiles(AttachmentPicker.choose(), to: job) } label: { Label("Add files…", systemImage: "plus") }
                    .buttonStyle(.softCompact)
            }
            if files.isEmpty {
                Text("Add an agenda, a report or other papers. OpenAI reads them when the notes are written or regenerated; they stay on this Mac.")
                    .font(.system(size: 12)).foregroundStyle(Theme.ink3)
            }
            ForEach(files) { a in
                HStack(spacing: 10) {
                    Image(systemName: a.role.systemImage).foregroundStyle(Theme.lavInk).frame(width: 18)
                    Text(a.filename).font(.system(size: 13)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { model.removeMeetingFile(a, from: job) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("Remove")
                }
            }
            if !files.isEmpty, let n = notes, files.contains(where: { $0.addedAt > n.createdAt }) {
                Label("Files changed since these notes were written — use Regenerate to include them.", systemImage: "info.circle")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.sandInk)
            }
        }
        .cardSurface(padding: 16)
    }

    var otherParts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Other parts").eyebrow()
            ForEach(lesson.jobs.dropFirst()) { j in
                HStack {
                    Text("Part \(j.partLetter.uppercased()) — \(j.currentMeetingNotes?.title ?? j.stage.label)").font(.system(size: 13))
                    Spacer()
                    StatusChip(job: j)
                }
            }
        }
        .cardSurface(padding: 16)
    }

    func startEditing() {
        draftTitle = notes?.title ?? ""
        draftMarkdown = notes?.markdown ?? ""
        withAnimation(Theme.spring) { editing = true }
    }

    func save() {
        if let job { model.saveMeetingEdit(job, title: draftTitle, markdown: draftMarkdown) }
        withAnimation(Theme.spring) { editing = false }
    }

    func export(_ target: NotesExporter.Target) {
        guard let n = notes else { return }
        do { try NotesExporter.export(NotesExporter.Document(title: n.title, eyebrow: eyebrow, markdown: n.markdown), as: target) }
        catch { exportError = error.localizedDescription }
    }

    func copyMarkdown() {
        guard let n = notes else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("# \(n.title)\n\n\(n.markdown)", forType: .string)
    }
}

/// Notes rendered in the app's style: serif headings, tick boxes for actions.
struct MeetingNotesBody: View {
    var markdown: String

    var body: some View {
        let blocks = MarkdownBlocks.parse(markdown)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in block(b, first: i == 0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder func block(_ b: MarkdownBlock, first: Bool) -> some View {
        switch b {
        case .heading(let level, let t):
            MarkdownText.inline(t)
                .font(level <= 2 ? Theme.serif(21) : .system(size: 14, weight: .semibold))
                .foregroundStyle(level <= 2 ? Theme.forest : Theme.ink)
                .padding(.top, first ? 0 : (level <= 2 ? 10 : 4))
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, it in listItem(it, index: i) }
            }
        case .paragraph(let t):
            MarkdownText.inline(t).font(.system(size: 13.5)).foregroundStyle(Theme.ink).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        default:
            MarkdownText(markdownSource(b)).font(.system(size: 13.5))
        }
    }

    func listItem(_ it: MarkdownBlock.ListItem, index: Int) -> some View {
        var text = it.text
        var marker = AnyView(Text(it.ordered ? "\(it.number ?? index + 1)." : "•").font(.system(size: 13.5)).foregroundStyle(Theme.sageInk))
        if text.hasPrefix("[ ] ") {
            text.removeFirst(4)
            marker = AnyView(Image(systemName: "square").font(.system(size: 12)).foregroundStyle(Theme.sageInk))
        } else if text.lowercased().hasPrefix("[x] ") {
            text.removeFirst(4)
            marker = AnyView(Image(systemName: "checkmark.square.fill").font(.system(size: 12)).foregroundStyle(Theme.sage))
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker.frame(minWidth: 14, alignment: .leading)
            MarkdownText.inline(text).font(.system(size: 13.5)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, CGFloat(it.level) * 18)
    }

    /// Re-creates Markdown for blocks the shared renderer handles (tables, quotes, code, rules).
    func markdownSource(_ b: MarkdownBlock) -> String {
        switch b {
        case .table(let header, let rows):
            let head = "| " + header.joined(separator: " | ") + " |"
            let sep = "| " + header.map { _ in "---" }.joined(separator: " | ") + " |"
            return ([head, sep] + rows.map { "| " + $0.joined(separator: " | ") + " |" }).joined(separator: "\n")
        case .quote(let t): return "> " + t
        case .code(let t): return "```\n" + t + "\n```"
        case .rule: return "---"
        default: return ""
        }
    }
}

struct MeetingTranscriptSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var lesson: Lesson
    var job: Job
    @State private var text = "Loading…"
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Transcript").font(Theme.serif(22))
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.soft).keyboardShortcut(.cancelAction)
            }
            .padding(16)
            ReadOnlyText(text: text)
        }
        .frame(width: 760, height: 620)
        .task {
            let store = model.store, id = job.id, tz = lesson.timeZone
            text = await Task.detached { store.transcript(jobId: id)?.renderedText(timeZone: tz) ?? "The transcript is no longer on this Mac." }.value
        }
    }
}

/// Regenerate notes kept on this Mac: change what's there, or write them again with another prompt.
struct MeetingRegenerateSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var lesson: Lesson
    var job: Job
    init(lesson: Lesson, job: Job) { self.lesson = lesson; self.job = job }

    enum Mode: String, CaseIterable, Identifiable { case change = "Change these notes", rewrite = "Write again from the recording"; var id: String { rawValue } }
    @State private var mode: Mode = .change
    @State private var changeRequest = ""
    @State private var details = MeetingDetails(type: .other, title: "")
    @State private var working = false
    @State private var progressValue = 0.0
    @State private var progressMessage = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Regenerate").font(Theme.serif(26))
                    Text("Uses the transcript saved on this Mac. Your current notes are kept as an earlier version.").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                }
                Spacer()
            }
            .padding(20)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("", selection: $mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden()
                    if mode == .change {
                        ChangeRequestBox(text: $changeRequest)
                    } else {
                        MeetingPromptEditor(details: $details)
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
            if working {
                VStack(alignment: .leading, spacing: 6) {
                    SoftBar(value: progressValue)
                    Text(progressMessage).font(.system(size: 12)).foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 20)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.clayInk).padding(.horizontal, 20) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.soft).keyboardShortcut(.cancelAction)
                Button(mode == .change ? "Make changes" : "Write again") { run() }
                    .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                    .disabled(working || (mode == .change && changeRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || !job.hasTranscript)
            }
            .padding(20)
        }
        .frame(width: 720, height: 640)
        .background(Theme.bg)
        .onAppear { details = lesson.meeting ?? MeetingDetails(type: .other, title: lesson.displayTitle) }
    }

    func run() {
        error = nil
        working = true
        progressValue = 0.02
        progressMessage = mode == .change ? "Making your changes…" : "Writing notes…"
        let progress: @Sendable (Double, String) -> Void = { p, m in Task { @MainActor in progressValue = p; progressMessage = m } }
        Task {
            do {
                if mode == .change { try await model.reviseMeeting(job, changeRequest: changeRequest, progress: progress) }
                else { try await model.rewriteMeeting(job, details: details, progress: progress) }
                working = false
                dismiss()
            } catch {
                working = false
                self.error = error.localizedDescription
            }
        }
    }
}

/// Type, prompt and custom instructions for notes kept on this Mac.
struct MeetingPromptEditor: View {
    @Binding var details: MeetingDetails
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("What kind of notes?").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                FlowPills(spacing: 6) {
                    ForEach(MeetingType.allCases) { t in typeChip(t) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Prompt").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                    Spacer()
                    if details.prompt != details.type.defaultPrompt {
                        Button("Reset to the \(details.type.label.lowercased()) prompt") { details.prompt = details.type.defaultPrompt }
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Theme.sageInk)
                    }
                }
                TextEditor(text: $details.prompt)
                    .font(.system(size: 12.5))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: compact ? 120 : 170)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.raised))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Custom instructions (optional)").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $details.instructions)
                        .font(.system(size: 12.5))
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 70)
                    if details.instructions.isEmpty {
                        Text("For example: “The parent is Mrs Smith. Keep it to one page.”").font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                            .padding(.horizontal, 13).padding(.vertical, 16).allowsHitTesting(false)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
                DictationButton(text: $details.instructions)
            }
        }
    }

    func typeChip(_ t: MeetingType) -> some View {
        let on = details.type == t
        let tone = MeetingStyle.tone(t)
        return Button {
            withAnimation(Theme.spring) {
                // Switching type swaps in its prompt unless George has written his own.
                let untouched = details.prompt == details.type.defaultPrompt || details.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                details.type = t
                if untouched { details.prompt = t.defaultPrompt }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: t.systemImage).font(.system(size: 10.5))
                Text(t.label)
            }
            .font(.system(size: 12, weight: on ? .semibold : .medium))
            .foregroundStyle(on ? tone.ink : Theme.ink2)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Capsule().fill(on ? tone.fill : Theme.line2.opacity(0.6)))
            .overlay(Capsule().strokeBorder(tone.ink.opacity(on ? 0.35 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

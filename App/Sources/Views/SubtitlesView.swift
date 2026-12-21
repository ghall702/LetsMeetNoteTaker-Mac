import SwiftUI
import AppKit
import LessonNotesCore

/// Makes .srt and .vtt subtitles for every video in a folder, transcribed on this Mac with Whisper.
@MainActor
final class SubtitleBatch: ObservableObject {
    enum Status: Equatable { case waiting, skipped, working(Double, String), done, failed(String) }
    struct Item: Identifiable, Equatable {
        var id: String { url.path }
        var url: URL
        var status: Status = .waiting
    }

    @Published var folder: URL?
    @Published var items: [Item] = []
    @Published var includeSubfolders = false
    @Published var redoExisting = false
    @Published var running = false
    private var task: Task<Void, Never>?

    static let videoExtensions: Set<String> = ["mp4", "m4v", "mov"]

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose a folder of videos"
        panel.message = "Subtitles (.srt and .vtt) are saved next to each video, with the same name."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder?.stopAccessingSecurityScopedResource()
        _ = url.startAccessingSecurityScopedResource()
        folder = url
        scan()
    }

    func scan() {
        guard let folder else { items = []; return }
        let fm = FileManager.default
        var found: [URL] = []
        if includeSubfolders {
            let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let u = e?.nextObject() as? URL { if Self.videoExtensions.contains(u.pathExtension.lowercased()) { found.append(u) } }
        } else {
            found = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                .filter { Self.videoExtensions.contains($0.pathExtension.lowercased()) }
        }
        items = found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }.map { u in
            Item(url: u, status: (!redoExisting && Self.hasSubtitles(u)) ? .skipped : .waiting)
        }
    }

    static func outputs(_ video: URL) -> (srt: URL, vtt: URL) {
        let base = video.deletingPathExtension()
        return (base.appendingPathExtension("srt"), base.appendingPathExtension("vtt"))
    }

    static func hasSubtitles(_ video: URL) -> Bool {
        let o = outputs(video)
        return FileManager.default.fileExists(atPath: o.srt.path) && FileManager.default.fileExists(atPath: o.vtt.path)
    }

    var toDo: Int { items.filter { $0.status == .waiting }.count }
    var doneCount: Int { items.filter { $0.status == .done }.count }

    func start(model: AppModel) {
        guard !running, let transcriber = model.dictationTranscriber else { return }
        running = true
        let language = model.settings.transcriptionLanguage
        task = Task {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("subtitles-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temp) }
            for i in items.indices where items[i].status == .waiting {
                if Task.isCancelled { break }
                let video = items[i].url
                set(i, .working(0, "Reading audio…"))
                do {
                    let ref = RecordingRef(filename: video.lastPathComponent, path: video.path, durationSec: 0, recordedAt: nil, sha256: nil, fileSize: 0, order: 0)
                    let audio = try await AVAudioExtractor().extractAudio(for: ref, into: temp) { [weak self] p in
                        Task { @MainActor in self?.set(i, .working(p * 0.1, "Reading audio…")) }
                    }
                    defer { try? FileManager.default.removeItem(at: audio) }
                    set(i, .working(0.1, "Transcribing…"))
                    let out = try await transcriber.transcribe(audioURL: audio, language: language) { [weak self] p in
                        Task { @MainActor in self?.set(i, .working(0.1 + p * 0.9, "Transcribing…")) }
                    }
                    let cues = Subtitles.cues(from: out.segments)
                    let o = Self.outputs(video)
                    try Data(Subtitles.srt(cues).utf8).write(to: o.srt, options: .atomic)
                    try Data(Subtitles.vtt(cues).utf8).write(to: o.vtt, options: .atomic)
                    set(i, .done)
                } catch is CancellationError {
                    set(i, .waiting)
                    break
                } catch {
                    set(i, .failed(error.localizedDescription))
                }
            }
            running = false
            if doneCount > 0 {
                NotificationService.shared.notify(title: "Subtitles ready",
                                                  body: "\(doneCount) video\(doneCount == 1 ? "" : "s") in “\(folder?.lastPathComponent ?? "the folder")” now have .srt and .vtt files.",
                                                  lessonId: nil)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        running = false
        for i in items.indices { if case .working = items[i].status { items[i].status = .waiting } }
    }

    private func set(_ i: Int, _ s: Status) {
        guard items.indices.contains(i) else { return }
        items[i].status = s
    }
}

struct SubtitlesView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var batch = SubtitleBatch()

    init() {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                IconBadge(systemName: "captions.bubble", tone: .lavender, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Make subtitles").font(Theme.serif(26)).foregroundStyle(Theme.ink)
                    Text("Transcribed on this Mac with Whisper. Each video gets a .srt and a .vtt with the same name, in the same folder.")
                        .font(.system(size: 12)).foregroundStyle(Theme.ink3)
                }
            }
            .padding(20)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button { batch.chooseFolder() } label: { Label(batch.folder == nil ? "Choose folder…" : "Change folder…", systemImage: "folder") }
                        .buttonStyle(.soft).disabled(batch.running)
                    if let f = batch.folder {
                        Text(f.path).font(.system(size: 12)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                }
                HStack(spacing: 18) {
                    Toggle("Include subfolders", isOn: $batch.includeSubfolders).toggleStyle(.checkbox)
                    Toggle("Redo videos that already have subtitles", isOn: $batch.redoExisting).toggleStyle(.checkbox)
                }
                .font(.system(size: 12.5))
                .disabled(batch.running)
                .onChange(of: batch.includeSubfolders) { _, _ in batch.scan() }
                .onChange(of: batch.redoExisting) { _, _ in batch.scan() }
            }
            .padding(.horizontal, 20)

            List {
                ForEach(batch.items) { item in row(item) }
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if batch.items.isEmpty {
                    Text(batch.folder == nil ? "Choose a folder of MP4s to begin." : "No videos (MP4, M4V or MOV) in this folder.")
                        .font(.system(size: 13)).foregroundStyle(Theme.ink3)
                }
            }
            .frame(minHeight: 260)
            .padding(.horizontal, 12)

            if model.dictationTranscriber == nil {
                Label("Download a Whisper model in Settings → Transcription first.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(Theme.clayInk).padding(.horizontal, 20)
            }
            HStack {
                Text(summary).font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                Spacer()
                if let f = batch.folder, batch.doneCount > 0 {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([f]) }.buttonStyle(.soft)
                }
                if batch.running {
                    Button("Stop") { batch.cancel() }.buttonStyle(.soft)
                } else {
                    Button("Close") { batch.cancel(); dismiss() }.buttonStyle(.soft).keyboardShortcut(.cancelAction)
                    Button("Make \(batch.toDo) subtitle\(batch.toDo == 1 ? "" : "s")") { batch.start(model: model) }
                        .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                        .disabled(batch.toDo == 0 || model.dictationTranscriber == nil)
                }
            }
            .padding(20)
        }
        .frame(width: 680, height: 600)
        .background(Theme.bg)
    }

    var summary: String {
        let skipped = batch.items.filter { $0.status == .skipped }.count
        var parts = ["\(batch.items.count) video\(batch.items.count == 1 ? "" : "s")"]
        if batch.doneCount > 0 { parts.append("\(batch.doneCount) done") }
        if skipped > 0 { parts.append("\(skipped) already have subtitles") }
        return parts.joined(separator: " · ")
    }

    func row(_ item: SubtitleBatch.Item) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "film").foregroundStyle(Theme.ink3).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.url.lastPathComponent).font(.system(size: 13)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                if case .working(let p, let m) = item.status {
                    SoftBar(value: p).frame(maxWidth: 320)
                    Text(m).font(.system(size: 11)).foregroundStyle(Theme.ink3)
                } else if case .failed(let e) = item.status {
                    Text(e).font(.system(size: 11)).foregroundStyle(Theme.clayInk).lineLimit(2)
                }
            }
            Spacer()
            switch item.status {
            case .waiting: Pill(text: "To do", tone: .neutral)
            case .skipped: Pill(text: "Has subtitles", tone: .sand)
            case .working: Pill(text: "Working", tone: .lavender, dot: true)
            case .done: Pill(text: ".srt + .vtt", tone: .sage, icon: "checkmark")
            case .failed: Pill(text: "Failed", tone: .clay)
            }
        }
        .padding(.vertical, 4)
    }
}

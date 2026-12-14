import SwiftUI
import AVFoundation
import LessonNotesCore

/// Records from the microphone and adds what was said (transcribed on this Mac with Whisper)
/// to a text field. Click to start, click again to stop.
@MainActor
final class DictationRecorder: NSObject, ObservableObject {
    enum State: Equatable { case idle, recording, transcribing }
    @Published var state: State = .idle
    @Published var level: Float = 0
    @Published var error: String?

    private var recorder: AVAudioRecorder?
    private var url: URL?
    private var meter: Timer?

    func start() async {
        error = nil
        guard await Self.microphoneAllowed() else { error = DictationError.microphoneDenied.localizedDescription; return }
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            let r = try AVAudioRecorder(url: u, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else { throw DictationError.unavailable }
            recorder = r
            url = u
            state = .recording
            meter = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let r = self.recorder else { return }
                    r.updateMeters()
                    let db = r.averagePower(forChannel: 0)
                    self.level = max(0, min(1, (db + 50) / 50))
                }
            }
        } catch {
            self.error = "Couldn't start recording: \(error.localizedDescription)"
        }
    }

    /// Stops and returns what was said.
    func stop(using model: AppModel) async -> String? {
        meter?.invalidate()
        meter = nil
        recorder?.stop()
        recorder = nil
        level = 0
        guard let u = url else { state = .idle; return nil }
        url = nil
        state = .transcribing
        defer {
            try? FileManager.default.removeItem(at: u)
            state = .idle
        }
        do {
            let text = try await model.transcribeDictation(u)
            if text.isEmpty { error = DictationError.nothingHeard.localizedDescription; return nil }
            return text
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    static func microphoneAllowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}

/// Microphone button that appends dictated text to `text`.
struct DictationButton: View {
    @EnvironmentObject var model: AppModel
    @Binding var text: String
    @StateObject private var recorder = DictationRecorder()

    init(text: Binding<String>) { _text = text }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task {
                    switch recorder.state {
                    case .idle: await recorder.start()
                    case .recording:
                        if let said = await recorder.stop(using: model) {
                            let joiner = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : (text.hasSuffix(" ") || text.hasSuffix("\n") ? "" : " ")
                            text += joiner + said
                        }
                    case .transcribing: break
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    ZStack {
                        Circle().fill(recorder.state == .recording ? Theme.clay : Theme.sageTint)
                            .frame(width: 26, height: 26)
                            .scaleEffect(recorder.state == .recording ? 1 + CGFloat(recorder.level) * 0.35 : 1)
                            .animation(.easeOut(duration: 0.1), value: recorder.level)
                        Image(systemName: recorder.state == .recording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(recorder.state == .recording ? Theme.clayInk : Theme.sageInk)
                    }
                    Text(label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink2)
                    if recorder.state == .transcribing { ProgressView().controlSize(.small) }
                }
            }
            .buttonStyle(.plain)
            .disabled(recorder.state == .transcribing)
            .help("Speak instead of typing — transcribed on this Mac with Whisper")
            if let e = recorder.error {
                Text(e).font(.system(size: 11)).foregroundStyle(Theme.clayInk).lineLimit(2)
            }
        }
    }

    var label: String {
        switch recorder.state {
        case .idle: return "Speak"
        case .recording: return "Listening… click to stop"
        case .transcribing: return "Writing down what you said…"
        }
    }
}

/// "What would you like to change?" — a text box with dictation.
struct ChangeRequestBox: View {
    @Binding var text: String
    var placeholder = "For example: “Make the summary shorter and add the homework we agreed at the end.”"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What would you like to change?").font(Theme.serif(20)).foregroundStyle(Theme.ink)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 13.5))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 90)
                if text.isEmpty {
                    Text(placeholder).font(.system(size: 13.5)).foregroundStyle(Theme.ink3)
                        .padding(.horizontal, 13).padding(.vertical, 16).allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
            DictationButton(text: $text)
        }
    }
}

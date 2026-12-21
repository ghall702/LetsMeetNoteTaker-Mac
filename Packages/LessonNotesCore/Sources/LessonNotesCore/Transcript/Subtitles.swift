import Foundation

/// One caption on screen.
public struct SubtitleCue: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Turns Whisper segments into SRT and WebVTT captions: short, readable cues of at most
/// two lines, never overlapping.
public enum Subtitles {
    public static let maxLineLength = 42
    public static let maxLines = 2
    public static let maxCueSeconds = 6.0

    /// Splits long segments into readable cues (time shared out by text length).
    public static func cues(from segments: [TranscriptSegment]) -> [SubtitleCue] {
        var out: [SubtitleCue] = []
        for seg in segments {
            let text = TranscriptCleaner.clean(seg.text).replacingOccurrences(of: "\n", with: " ")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty else { continue }
            let start = max(0, seg.start)
            let end = max(start + 0.5, seg.end)
            let maxChars = maxLineLength * maxLines
            let pieces = split(text, maxChars: maxChars, minPieces: Int(((end - start) / maxCueSeconds).rounded(.up)))
            let total = Double(pieces.reduce(0) { $0 + $1.count })
            var t = start
            for p in pieces {
                let share = total > 0 ? Double(p.count) / total : 1 / Double(pieces.count)
                let next = min(end, t + (end - start) * share)
                out.append(SubtitleCue(start: t, end: next, text: wrap(p)))
                t = next
            }
        }
        // Never overlap; keep every cue visible for at least a moment.
        for i in out.indices {
            if i + 1 < out.count, out[i].end > out[i + 1].start { out[i].end = out[i + 1].start }
            if out[i].end - out[i].start < 0.3 { out[i].end = out[i].start + 0.3 }
            if i + 1 < out.count, out[i].end > out[i + 1].start { out[i + 1].start = out[i].end }
        }
        return out.filter { $0.end > $0.start }
    }

    /// Splits text at word boundaries into pieces no longer than `maxChars` (at least `minPieces` when it's long enough).
    static func split(_ text: String, maxChars: Int, minPieces: Int) -> [String] {
        let words = text.split(separator: " ").map(String.init)
        let target = max(1, min(maxChars, Int((Double(text.count) / Double(max(1, minPieces))).rounded(.up))))
        var pieces: [String] = []
        var current = ""
        for w in words {
            let candidate = current.isEmpty ? w : current + " " + w
            if candidate.count > target && !current.isEmpty {
                pieces.append(current)
                current = w
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// Breaks a cue into at most two balanced lines.
    static func wrap(_ text: String) -> String {
        guard text.count > maxLineLength else { return text }
        let words = text.split(separator: " ").map(String.init)
        var best = text
        var bestScore = Int.max
        for i in 1..<max(2, words.count) {
            let a = words[..<i].joined(separator: " "), b = words[i...].joined(separator: " ")
            let score = max(a.count, b.count)
            if score < bestScore { bestScore = score; best = a + "\n" + b }
        }
        return best
    }

    static func timestamp(_ seconds: Double, separator: Character) -> String {
        let ms = Int((max(0, seconds) * 1000).rounded())
        let h = ms / 3_600_000, m = (ms / 60_000) % 60, s = (ms / 1000) % 60, f = ms % 1000
        return String(format: "%02d:%02d:%02d%@%03d", h, m, s, String(separator), f)
    }

    public static func srt(_ cues: [SubtitleCue]) -> String {
        cues.enumerated().map { i, c in
            "\(i + 1)\n\(timestamp(c.start, separator: ",")) --> \(timestamp(c.end, separator: ","))\n\(c.text)\n"
        }.joined(separator: "\n")
    }

    public static func vtt(_ cues: [SubtitleCue]) -> String {
        "WEBVTT\n\n" + cues.map { c in
            "\(timestamp(c.start, separator: ".")) --> \(timestamp(c.end, separator: "."))\n\(c.text)\n"
        }.joined(separator: "\n")
    }
}

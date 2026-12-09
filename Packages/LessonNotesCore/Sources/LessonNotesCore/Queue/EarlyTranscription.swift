import Foundation

/// A recording transcribed as soon as it was found, before George confirmed whose lesson it is.
/// Kept in the app's data folder (never in the Zoom folder) and reused when the lesson is
/// confirmed, so only the notes are left to write.
public struct EarlyTranscript: Codable, Equatable, Sendable {
    public var sha256: String
    public var path: String
    public var filename: String
    public var fileSize: Int64
    /// Settings when it was made; it is reused only while they still match.
    public var requestedModel: String
    public var requestedLanguage: String?
    /// What the transcriber reported.
    public var modelId: String
    public var language: String
    public var segments: [TranscriptSegment]
    public var createdAt: Date

    public init(sha256: String, path: String, filename: String, fileSize: Int64, requestedModel: String, requestedLanguage: String?,
                modelId: String, language: String, segments: [TranscriptSegment], createdAt: Date) {
        self.sha256 = sha256
        self.path = path
        self.filename = filename
        self.fileSize = fileSize
        self.requestedModel = requestedModel
        self.requestedLanguage = requestedLanguage
        self.modelId = modelId
        self.language = language
        self.segments = segments
        self.createdAt = createdAt
    }

    public func matches(model: String, language: String?) -> Bool {
        requestedModel == model && requestedLanguage == language
    }
}

/// A recording to transcribe early (from a detection).
public struct EarlyTranscriptionRequest: Sendable, Equatable, Hashable {
    public var path: String
    public var filename: String
    public var fileSize: Int64
    public init(path: String, filename: String, fileSize: Int64) {
        self.path = path
        self.filename = filename
        self.fileSize = fileSize
    }
    public init(_ r: ScannedRecording) { self.init(path: r.path, filename: r.filename, fileSize: r.fileSize) }
}

public enum EarlyTranscriptStatus: Sendable, Equatable {
    case queued
    case transcribing(Double)
    case ready
    case failed(String)
}

/// Early transcripts on disk: `EarlyTranscripts/<sha256>.json` in the store's folder.
public struct EarlyTranscriptStore: Sendable {
    public let directory: URL
    /// Unused early transcripts are removed after this long.
    public static let keepFor: TimeInterval = 21 * 24 * 3600

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func url(_ sha: String) -> URL { directory.appendingPathComponent(sha + ".json") }

    public func save(_ t: EarlyTranscript) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(t).write(to: url(t.sha256), options: .atomic)
    }

    public func load(sha256: String) -> EarlyTranscript? {
        guard let data = try? Data(contentsOf: url(sha256)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(EarlyTranscript.self, from: data)
    }

    public func all() -> [EarlyTranscript] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { load(sha256: $0.deletingPathExtension().lastPathComponent) }
    }

    /// Found by content (preferred) or, before a recording has been hashed, by path and size.
    public func find(sha256: String?, path: String, fileSize: Int64) -> EarlyTranscript? {
        if let sha256, let t = load(sha256: sha256) { return t }
        return all().first { $0.path == path && $0.fileSize == fileSize }
    }

    public func remove(sha256: String) { try? FileManager.default.removeItem(at: url(sha256)) }

    public func remove(paths: Set<String>) {
        for t in all() where paths.contains(t.path) { remove(sha256: t.sha256) }
    }

    /// Removes early transcripts nobody used.
    public func purge(olderThan cutoff: Date) {
        for t in all() where t.createdAt < cutoff { remove(sha256: t.sha256) }
    }
}

extension LibraryStore {
    public var earlyTranscripts: EarlyTranscriptStore {
        EarlyTranscriptStore(directory: directory.appendingPathComponent("EarlyTranscripts", isDirectory: true))
    }
}

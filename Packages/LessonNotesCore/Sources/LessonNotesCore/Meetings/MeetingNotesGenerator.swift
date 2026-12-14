import Foundation

/// JSON shape for notes that stay on this Mac: a title and a Markdown body.
public enum MeetingNotesSchema {
    public static let name = "meeting_notes"

    public static var jsonSchema: [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "required": ["title", "notes_markdown"],
            "properties": [
                "title": ["type": "string", "description": "A short, specific title (no date)."],
                "notes_markdown": ["type": "string", "description": "The notes in Markdown, without repeating the title."],
            ],
        ]
    }

    public static var textFormat: [String: Any] {
        ["format": ["type": "json_schema", "name": name, "strict": true, "schema": jsonSchema]]
    }

    /// Always appended to the prompt.
    public static let rules = """
    Required rules:
    - Return JSON with "title" (short and specific, no date) and "notes_markdown" (the notes in Markdown).
    - Do not repeat the title as a heading in notes_markdown. Use "##" and "###" headings, bullet points, numbered steps, \
    **bold** for key terms and "- [ ]" for actions. Tables are allowed where they genuinely help.
    - Only include what the transcript (and any files provided) supports. Never invent names, figures, dates or decisions; \
    if something is unclear, say so briefly.
    - Leave out sections that would be empty rather than writing "None".
    """

    public enum ParseError: Error, LocalizedError, Equatable {
        case notJSON(String)
        case empty

        public var errorDescription: String? {
            switch self {
            case .notJSON(let why): return "OpenAI's reply was not valid notes (\(why))."
            case .empty: return "OpenAI returned empty notes."
            }
        }
    }

    public static func parse(_ text: String) throws -> (title: String, markdown: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !trimmed.isEmpty else { throw ParseError.notJSON("empty output") }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ParseError.notJSON("incomplete or not a JSON object") }
        guard let title = obj["title"] as? String, let md = obj["notes_markdown"] as? String else { throw ParseError.notJSON("missing fields") }
        let body = md.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw ParseError.empty }
        return (title.trimmingCharacters(in: .whitespacesAndNewlines), body)
    }
}

/// Details sent with a meeting transcript.
public struct MeetingRequestContext: Sendable, Equatable {
    public var type: MeetingType
    public var title: String
    public var date: String
    public var recordingSummary: String
    /// Files George added as context (read by OpenAI only; never uploaded).
    public var materials: [ContextMaterial]
    public init(type: MeetingType, title: String, date: String, recordingSummary: String = "", materials: [ContextMaterial] = []) {
        self.type = type
        self.title = title
        self.date = date
        self.recordingSummary = recordingSummary
        self.materials = materials
    }

    func header() -> String {
        var s = "Type: \(type.label)\n"
        if !title.trimmingCharacters(in: .whitespaces).isEmpty { s += "Working title: \(title)\n" }
        s += "Date: \(CoreFormat.longUKDate(date))\n"
        if !recordingSummary.isEmpty { s += "Recordings: \(recordingSummary)\n" }
        if !materials.isEmpty {
            s += "Files provided for context (included after the transcript):\n"
            for m in materials { s += "- \(m.label)\n" }
            s += "Use them to get names, figures and details right. Base the notes on what was said in the recording; do not summarise the files themselves unless they were discussed.\n"
        }
        return s
    }
}

public struct ProducedMeetingNotes: Sendable, Equatable {
    public var title: String
    public var markdown: String
    public var model: String
    public init(title: String, markdown: String, model: String) {
        self.title = title
        self.markdown = markdown
        self.model = model
    }
}

/// Writes and revises notes that stay on this Mac.
public protocol MeetingNotesProducing: Sendable {
    func produceMeetingNotes(transcript: String, context: MeetingRequestContext, instructions: String,
                             progress: @escaping @Sendable (Double, String) -> Void) async throws -> ProducedMeetingNotes
    /// Changes existing notes as George asked, using the transcript for facts.
    func reviseMeetingNotes(current: MeetingNotes, changeRequest: String, transcript: String, context: MeetingRequestContext,
                            instructions: String, progress: @escaping @Sendable (Double, String) -> Void) async throws -> ProducedMeetingNotes
}

public struct MeetingNotesGenerator: MeetingNotesProducing {
    public var performer: ResponsesPerforming
    public var model: String
    public var effort: ReasoningEffort
    public var chunkThresholdTokens: Int
    public var maxOutputTokens: Int?

    public init(performer: ResponsesPerforming, model: String, effort: ReasoningEffort, chunkThresholdTokens: Int = 100_000, maxOutputTokens: Int? = nil) {
        self.performer = performer
        self.model = model
        self.effort = effort
        self.chunkThresholdTokens = max(4_000, chunkThresholdTokens)
        self.maxOutputTokens = maxOutputTokens
    }

    func complete(instructions: String, content: String, materials: [ContextMaterial] = [],
                  onProgress: (@Sendable (Int) -> Void)?) async throws -> (title: String, markdown: String) {
        let r = try await performer.perform(ResponsesRequest(model: model, instructions: instructions, userContent: content, reasoningEffort: effort,
                                                             maxOutputTokens: maxOutputTokens, materials: materials, format: .meetingNotes), onProgress: onProgress)
        do { return try MeetingNotesSchema.parse(r.outputText) }
        catch { throw OpenAIError.invalidOutput(error.localizedDescription) }
    }

    public func produceMeetingNotes(transcript: String, context: MeetingRequestContext, instructions: String,
                                    progress: @escaping @Sendable (Double, String) -> Void) async throws -> ProducedMeetingNotes {
        let chunks = TranscriptChunker.estimateTokens(transcript) > chunkThresholdTokens
            ? TranscriptChunker.chunk(transcript, maxTokens: chunkThresholdTokens * 3 / 4)
            : [transcript]
        if chunks.count == 1 {
            progress(0.05, "Writing notes…")
            let r = try await complete(instructions: instructions, content: context.header() + "Transcript:\n" + transcript,
                                       materials: context.materials) { chars in
                progress(min(0.95, 0.1 + Double(chars) / 12000.0), "Writing notes…")
            }
            return ProducedMeetingNotes(title: r.title.isEmpty ? context.title : r.title, markdown: r.markdown, model: model)
        }
        // Very long recordings: notes for each part, then one combined set.
        var partials: [String] = []
        let total = Double(chunks.count + 1)
        for (i, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            progress(Double(i) / total, "Writing notes for part \(i + 1) of \(chunks.count)…")
            var partContext = context
            partContext.materials = [] // files are given once, when the parts are combined
            let content = partContext.header()
                + "This is part \(i + 1) of \(chunks.count) of ONE recording. Write notes for this part only; they will be combined later.\n"
                + "Transcript (part \(i + 1)):\n" + chunk
            partials.append(try await complete(instructions: instructions, content: content, onProgress: nil).markdown)
        }
        progress(Double(chunks.count) / total, "Combining notes…")
        let combine = instructions + "\n\nYou are now combining notes written for consecutive parts of ONE recording into a single final set. "
            + "Merge and de-duplicate them, keep every distinct point, decision and action, and write one title. Do not add anything new."
        let joined = partials.enumerated().map { "### Part \($0.offset + 1)\n\($0.element)" }.joined(separator: "\n\n")
        let r = try await complete(instructions: combine, content: context.header() + "Partial notes:\n" + joined,
                                   materials: context.materials, onProgress: nil)
        return ProducedMeetingNotes(title: r.title.isEmpty ? context.title : r.title, markdown: r.markdown, model: model)
    }

    public func reviseMeetingNotes(current: MeetingNotes, changeRequest: String, transcript: String, context: MeetingRequestContext,
                                   instructions: String, progress: @escaping @Sendable (Double, String) -> Void) async throws -> ProducedMeetingNotes {
        progress(0.05, "Making your changes…")
        let task = instructions + "\n\n" + NotesRevisionText.meetingTask
        let content = context.header()
            + "Current notes:\n# \(current.title)\n\n\(current.markdown)\n\n"
            + "Requested changes:\n\(changeRequest.trimmingCharacters(in: .whitespacesAndNewlines))\n\n"
            + "Transcript (for facts):\n" + transcript
        let r = try await complete(instructions: task, content: content, materials: context.materials) { chars in
            progress(min(0.95, 0.1 + Double(chars) / 12000.0), "Making your changes…")
        }
        return ProducedMeetingNotes(title: r.title.isEmpty ? current.title : r.title, markdown: r.markdown, model: model)
    }
}

/// Wording for "what would you like to change?" revisions.
public enum NotesRevisionText {
    public static let meetingTask = """
    REVISION TASK: You are revising existing notes, not starting again. Apply the requested changes exactly. \
    Keep everything else as it is (wording, order and sections) unless the change requires otherwise. \
    Use the transcript to check facts and to add detail that is asked for; never invent anything. \
    Return the complete revised notes.
    """

    public static func lessonTask(currentNotesJSON: String, changeRequest: String) -> String {
        """


        REVISION TASK: You are revising the existing lesson notes below, not starting again. Apply the tutor's requested changes exactly. \
        Keep every other field as it is (wording and order) unless the change requires otherwise. Use the transcript to check facts and \
        to add detail that is asked for; never invent anything. Return the complete revised notes in the same JSON format.

        Requested changes:
        \(changeRequest.trimmingCharacters(in: .whitespacesAndNewlines))

        Current notes:
        \(currentNotesJSON)
        """
    }
}

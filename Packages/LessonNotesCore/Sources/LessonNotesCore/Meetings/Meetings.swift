import Foundation

/// What a recording is: a LetsMeet lesson (notes go to the pupil's room) or anything else
/// (notes stay on this Mac).
public enum LessonKind: String, Codable, Sendable {
    case lesson, meeting
}

/// Starting points for notes that aren't LetsMeet lessons. Each fills in an editable prompt.
public enum MeetingType: String, Codable, Sendable, CaseIterable, Identifiable {
    case lessonNotes, parentsMeeting, consultation, professional, other
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .lessonNotes: return "Lesson notes"
        case .parentsMeeting: return "Parents' meeting"
        case .consultation: return "Consultation"
        case .professional: return "Professional meeting"
        case .other: return "Other"
        }
    }

    public var systemImage: String {
        switch self {
        case .lessonNotes: return "book"
        case .parentsMeeting: return "person.2"
        case .consultation: return "bubble.left.and.bubble.right"
        case .professional: return "briefcase"
        case .other: return "doc.text"
        }
    }

    /// The prompt this type starts from (George can edit it for each recording).
    public var defaultPrompt: String {
        switch self {
        case .lessonNotes:
            return """
            You are writing clear, well-organised notes of a tutoring lesson for the tutor's own records (they are not sent to a pupil). \
            Use British English. Write in Markdown with these sections, leaving out any that the transcript gives nothing for:
            ## Summary — two or three sentences on what the lesson covered.
            ## What we covered — the main topics, explanations and methods, in teaching order, with the important detail.
            ## Worked examples — any examples worked through, step by step.
            ## Strengths and difficulties — what went well and what the learner found hard.
            ## Homework and next steps — anything set or agreed, and what to cover next time.
            """
        case .parentsMeeting:
            return """
            You are writing notes of a meeting between a tutor and a pupil's parent or carer, for the tutor's own records. \
            Use British English and a professional, warm tone. Write in Markdown with these sections, leaving out any that the transcript gives nothing for:
            ## Summary — the purpose of the meeting and the main outcome in two or three sentences.
            ## Attendees — who took part, as far as the transcript makes clear.
            ## Progress discussed — how the pupil is doing, with specific examples mentioned.
            ## Concerns raised — anything the parent or tutor is worried about.
            ## Agreed actions — a checklist of who will do what, and by when if stated (use "- [ ]" items).
            ## Follow-up — the next contact or meeting, and anything to prepare.
            Record only what was said; do not add advice that wasn't given.
            """
        case .consultation:
            return """
            You are writing notes of an initial consultation with a prospective client (for example a parent or student enquiring about tuition), for the tutor's own records. \
            Use British English. Write in Markdown with these sections, leaving out any that the transcript gives nothing for:
            ## Summary — who the enquiry is about and what they are looking for.
            ## Background — year group, subjects, exam board, school, targets, past tuition and anything relevant about the learner.
            ## Goals and concerns — what they want to achieve and any worries.
            ## Logistics — availability, frequency, format, start date, pricing or terms discussed.
            ## Next steps — what was agreed and who will do what (use "- [ ]" items).
            Record only what was said; flag anything left undecided.
            """
        case .professional:
            return """
            You are writing professional minutes of a meeting for the organiser's records. Use British English and a concise, neutral tone. \
            Write in Markdown with these sections, leaving out any that the transcript gives nothing for:
            ## Summary — the purpose and the key outcomes in two or three sentences.
            ## Attendees — who took part, as far as the transcript makes clear.
            ## Discussion — the main points, grouped by topic, with the reasoning behind decisions.
            ## Decisions — what was decided.
            ## Action items — a checklist with owner and deadline where stated (use "- [ ]" items).
            ## Open questions — anything unresolved.
            """
        case .other:
            return """
            You are writing clear, well-organised notes of this recording for the listener's own records. Use British English. \
            Write in Markdown: start with a short "## Summary", then use headings and bullet points that suit the content, \
            and end with "## Actions" (as "- [ ]" items) if any were agreed. Record only what was said.
            """
        }
    }
}

/// What George chose on the Confirm screen for notes that stay on this Mac.
public struct MeetingDetails: Codable, Equatable, Sendable {
    public var type: MeetingType
    public var title: String
    /// The (possibly edited) prompt.
    public var prompt: String
    /// Extra instructions for this recording.
    public var instructions: String

    public init(type: MeetingType, title: String, prompt: String? = nil, instructions: String = "") {
        self.type = type
        self.title = title
        self.prompt = prompt ?? type.defaultPrompt
        self.instructions = instructions
    }

    /// The instructions sent to OpenAI.
    public var effectiveInstructions: String {
        var s = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = type.defaultPrompt }
        let extra = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { s += "\n\nAdditional instructions for these notes:\n" + extra }
        s += "\n\n" + MeetingNotesSchema.rules
        return s
    }
}

/// One version of the notes for a meeting (the last one is current).
public struct MeetingNotes: Codable, Equatable, Sendable, Identifiable {
    public enum Source: String, Codable, Sendable { case generated, regenerated, revised, edited, restored }
    public var id: UUID
    public var title: String
    public var markdown: String
    public var createdAt: Date
    public var source: Source
    public var model: String?
    /// What George asked to change (revisions).
    public var changeRequest: String?

    public init(id: UUID = UUID(), title: String, markdown: String, createdAt: Date, source: Source, model: String? = nil, changeRequest: String? = nil) {
        self.id = id
        self.title = title
        self.markdown = markdown
        self.createdAt = createdAt
        self.source = source
        self.model = model
        self.changeRequest = changeRequest
    }

    public var sourceLabel: String {
        switch source {
        case .generated: return "Written by OpenAI"
        case .regenerated: return "Rewritten"
        case .revised: return "Changed on request"
        case .edited: return "Edited by you"
        case .restored: return "Restored"
        }
    }
}

extension Lesson {
    public var isMeeting: Bool { kind == .meeting }

    /// What to call it in lists.
    public var displayTitle: String {
        if isMeeting {
            if let t = jobs.compactMap({ $0.meetingVersions?.last?.title }).first(where: { !$0.isEmpty }) { return t }
            if let t = meeting?.title, !t.isEmpty { return t }
            return meeting?.type.label ?? meetingTopic
        }
        return title
    }
}

extension Job {
    public var currentMeetingNotes: MeetingNotes? { meetingVersions?.last }
}

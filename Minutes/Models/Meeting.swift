import Foundation

enum Speaker: String, Codable, Hashable, Sendable {
    case me, them, recording

    var label: String {
        switch self {
        case .me: return "Me"
        case .them: return "Them"
        case .recording: return "Speaker"
        }
    }
}

struct TranscriptSegment: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var speaker: Speaker
    var start: TimeInterval
    var end: TimeInterval
    var text: String
    /// Which of the meeting's `voices` said this, once speakers have been
    /// told apart. Only for `.them` and `.recording` lines.
    var voice: Int?
}

/// One person told apart by voice. Numbered in order of first appearance.
struct Voice: Codable, Identifiable, Hashable, Sendable {
    var id: Int
    /// The name shown; empty means "Speaker \(id)". For a voice linked to a
    /// `Person`, a copy of their name, updated when they're renamed.
    var name: String = ""
    /// Voiceprint, so a resumed recording can recognize the same people.
    var embedding: [Float] = []
    /// The known person this voice is (see `PeopleStore`). Nil means the name,
    /// if any, is for this call only.
    var personID: UUID?
}

struct ChatMessage: Codable, Identifiable, Hashable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    var role: Role
    var text: String
}

struct Meeting: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String = ""
    var createdAt = Date()
    var duration: TimeInterval = 0
    var attendees: [String] = []
    var calendarEventID: String?
    /// The event the summary and action items were added to (the meeting's
    /// own, or one Minutes created), so adding them again updates it.
    var calendarNotesEventID: String?
    var template: NoteTemplate = .general
    var notes: String = ""
    var enhancedNotes: String?
    var transcript: [TranscriptSegment] = []
    var chat: [ChatMessage] = []
    var audioFiles: [String] = []
    var voices: [Voice] = []
    /// Readable copies of the notes and transcript written beside meeting.json
    /// (see `MeetingFiles`), so they can be replaced when the title or format changes.
    var exportedFiles: [String] = []
    /// Each time the meeting was sent to an integration (Settings › Integrations).
    var sends: [SendRecord] = []
    /// "Keep Private": never sent anywhere by itself ("Send after each
    /// meeting" skips it), and hidden from AI agents (`Minutes --mcp`).
    var keepPrivate = false

    var displayTitle: String {
        title.trimmed.isEmpty ? "Untitled meeting" : title
    }
}

// MARK: - Speaker labels

extension Meeting {
    /// Voices that actually appear in the transcript.
    var voicesInTranscript: [Voice] {
        let used = Set(transcript.compactMap(\.voice))
        return voices.filter { used.contains($0.id) }
    }

    /// The label for a line: the name you gave the voice, "Speaker 2" when
    /// more than one other person spoke, otherwise "Them" (or "Speaker").
    func label(for segment: TranscriptSegment) -> String {
        guard segment.speaker != .me, let id = segment.voice,
              let voice = voices.first(where: { $0.id == id }) else { return segment.speaker.label }
        if !voice.name.trimmed.isEmpty { return voice.name.trimmed }
        return voicesInTranscript.count > 1 ? "Speaker \(id)" : segment.speaker.label
    }

    func voiceLabel(_ id: Int) -> String {
        let name = voices.first { $0.id == id }?.name.trimmed ?? ""
        return name.isEmpty ? "Speaker \(id)" : name
    }
}

enum TranscriptMerge {
    /// Joins consecutive lines from the same person when they follow on
    /// closely, the way the live transcript does.
    static func merge(_ lines: [TranscriptSegment], maxGap: TimeInterval = 2.0, maxChars: Int = 500) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        for line in lines.sorted(by: { $0.start < $1.start }) where !line.text.trimmed.isEmpty {
            if var last = out.last, last.speaker == line.speaker, last.voice == line.voice,
               line.start - last.end < maxGap, last.text.count < maxChars {
                last.text += " " + line.text
                last.end = max(last.end, line.end)
                out[out.count - 1] = last
            } else {
                out.append(line)
            }
        }
        return out
    }
}

enum NoteTemplate: String, Codable, CaseIterable, Identifiable {
    case general, clientCall, oneOnOne, discovery, standup, interview

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .clientCall: return "Client call"
        case .oneOnOne: return "1:1"
        case .discovery: return "Sales / discovery"
        case .standup: return "Standup"
        case .interview: return "Interview"
        }
    }

    var sections: String {
        switch self {
        case .general:
            return "## Summary, then ## Key Points grouped under short ### topic headings, ## Decisions, ## Action Items, ## Open Questions."
        case .clientCall:
            return "## Summary, ## Client Goals & Context, ## Scope & Requirements, ## Risks & Concerns, ## Decisions, ## Action Items (split into ### Us and ### Client), ## Next Meeting."
        case .oneOnOne:
            return "## Summary, ## Updates & Wins, ## Challenges & Blockers, ## Feedback, ## Growth & Career (only if discussed), ## Action Items."
        case .discovery:
            return "## Summary, ## Company & People, ## Current Situation, ## Pain Points, ## Budget, Authority, Need & Timeline (only what was actually said), ## Objections & Concerns, ## Next Steps."
        case .standup:
            return "## Summary, then one ### heading per person with bullets for Done, Doing and Blockers, then ## Action Items."
        case .interview:
            return "## Summary, ## Background & Experience, ## Strengths, ## Concerns, ## Notable Answers (short paraphrases), ## Follow-ups. Do not give a hiring verdict of your own."
        }
    }
}

// MARK: - Decoding older and newer files
//
// Synthesized Decodable ignores property defaults: a key missing from the
// JSON fails the whole meeting. These decoders fill in the default for any
// missing key, so adding a property never hides meetings saved before it.
// An unknown enum value (from a newer version of the app) falls back too.
// A key that's present but holds the wrong type still throws: MeetingStore
// leaves that file alone and reports it rather than overwriting it.

extension Speaker {
    init(from decoder: Decoder) throws {
        self = Speaker(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .recording
    }
}

extension NoteTemplate {
    init(from decoder: Decoder) throws {
        self = NoteTemplate(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .general
    }
}

extension ChatMessage.Role {
    init(from decoder: Decoder) throws {
        self = ChatMessage.Role(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .assistant
    }
}

extension TranscriptSegment {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        speaker = try c.decodeIfPresent(Speaker.self, forKey: .speaker) ?? .recording
        start = try c.decodeIfPresent(TimeInterval.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(TimeInterval.self, forKey: .end) ?? start
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        voice = try c.decodeIfPresent(Int.self, forKey: .voice)
    }
}

extension Voice {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        embedding = try c.decodeIfPresent([Float].self, forKey: .embedding) ?? []
        personID = try c.decodeIfPresent(UUID.self, forKey: .personID)
    }
}

extension ChatMessage {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = try c.decodeIfPresent(Role.self, forKey: .role) ?? .assistant
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }
}

extension Meeting {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Meeting()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? defaults.id
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? defaults.title
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? defaults.createdAt
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? defaults.duration
        attendees = try c.decodeIfPresent([String].self, forKey: .attendees) ?? defaults.attendees
        calendarEventID = try c.decodeIfPresent(String.self, forKey: .calendarEventID)
        calendarNotesEventID = try c.decodeIfPresent(String.self, forKey: .calendarNotesEventID)
        template = try c.decodeIfPresent(NoteTemplate.self, forKey: .template) ?? defaults.template
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? defaults.notes
        enhancedNotes = try c.decodeIfPresent(String.self, forKey: .enhancedNotes)
        transcript = try c.decodeIfPresent([TranscriptSegment].self, forKey: .transcript) ?? defaults.transcript
        chat = try c.decodeIfPresent([ChatMessage].self, forKey: .chat) ?? defaults.chat
        audioFiles = try c.decodeIfPresent([String].self, forKey: .audioFiles) ?? defaults.audioFiles
        voices = try c.decodeIfPresent([Voice].self, forKey: .voices) ?? defaults.voices
        exportedFiles = try c.decodeIfPresent([String].self, forKey: .exportedFiles) ?? defaults.exportedFiles
        sends = (try? c.decodeIfPresent([SendRecord].self, forKey: .sends)) ?? defaults.sends
        keepPrivate = try c.decodeIfPresent(Bool.self, forKey: .keepPrivate) ?? defaults.keepPrivate
    }
}

#if DEBUG
/// A property added to one of these types but not to its `init(from:)` above
/// would quietly reset on every launch. This trips in Debug builds when the
/// number of stored properties changes, as a reminder to decode the new one.
enum DecoderCoverage {
    static func check() {
        let counts = [
            ("Meeting", Mirror(reflecting: Meeting()).children.count, 17),
            ("TranscriptSegment", Mirror(reflecting: TranscriptSegment(speaker: .me, start: 0, end: 0, text: "")).children.count, 6),
            ("ChatMessage", Mirror(reflecting: ChatMessage(role: .user, text: "")).children.count, 3),
            ("Voice", Mirror(reflecting: Voice(id: 1)).children.count, 4),
            ("Person", Mirror(reflecting: Person(name: "")).children.count, 4),
            ("SendRecord", Mirror(reflecting: SendRecord(integrationID: UUID(), name: "")).children.count, 7),
        ]
        for (name, actual, decoded) in counts where actual != decoded {
            assertionFailure("\(name) has \(actual) stored properties but its init(from:) in Meeting.swift decodes \(decoded). Decode the new one there, then update the count.")
        }
    }
}
#endif

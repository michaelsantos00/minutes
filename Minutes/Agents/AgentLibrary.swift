import Foundation
import CryptoKit

// MARK: - Settings and paths

/// Whether AI agents (through `Minutes --mcp`) may read meetings, and what.
/// Read fresh on every request, so turning access off applies at once.
enum AgentSettings {
    enum Key {
        /// Off by default: agents read nothing until the user turns this on.
        static let access = "agentAccess"
        static let transcripts = "agentTranscripts"
    }

    static var accessOn: Bool {
        if let test = AgentPaths.testOverride { return test.access }
        return UserDefaults.standard.object(forKey: Key.access) as? Bool ?? false
    }

    static var transcriptsOn: Bool {
        if let test = AgentPaths.testOverride { return test.transcripts }
        return UserDefaults.standard.object(forKey: Key.transcripts) as? Bool ?? true
    }
}

/// Where agents read meetings from, and where Minutes keeps what they've seen.
struct AgentPaths {
    /// The meetings folder.
    var meetings: URL
    /// The chosen meetings folder is missing (a drive that isn't connected),
    /// so `meetings` is the fallback: don't forget what agents have seen.
    var fallback = false
    /// Holds Agents.json (who connected, what they've seen, the access log)
    /// and AgentStatus.json (what the app is recording or still working on).
    var data: URL

    var ledger: URL { data.appendingPathComponent("Agents.json") }
    var lock: URL { data.appendingPathComponent(".Agents.lock") }
    var status: URL { data.appendingPathComponent("AgentStatus.json") }

    /// The app's own folders: the meetings folder chosen in Settings.
    @MainActor static var app: AgentPaths {
        if let test = testOverride { return AgentPaths(meetings: test.folder.appendingPathComponent("Meetings"), data: test.folder) }
        let root = MeetingStore.configuredRoot()
        return AgentPaths(meetings: root.url, fallback: root.problem != nil, data: AppFolder.data)
    }

    /// `MINUTES_MCP_TEST=<folder>` (Debug builds only) points the server at a
    /// throwaway folder with access on, for `--selftest-mcp`.
    static let testOverride: (folder: URL, access: Bool, transcripts: Bool)? = {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MINUTES_MCP_TEST"], !path.isEmpty else { return nil }
        return (URL(fileURLWithPath: path, isDirectory: true),
                env["MINUTES_MCP_TEST_ACCESS"] != "0", env["MINUTES_MCP_TEST_TRANSCRIPTS"] != "0")
        #else
        return nil
        #endif
    }()
}

// MARK: - What the app is doing

/// Written by the running app (`AppModel`) whenever it changes: the meeting
/// being recorded, and meetings still being worked on (speakers, notes). An
/// agent waits for those before treating a meeting as new.
struct AgentStatus: Codable, Equatable {
    var pid: Int32 = ProcessInfo.processInfo.processIdentifier
    var recording: UUID?
    var processing: [UUID] = []

    /// What the app last wrote, if it's still running.
    static func read(_ paths: AgentPaths) -> AgentStatus {
        guard let data = try? Data(contentsOf: paths.status),
              let status = try? JSONDecoder().decode(AgentStatus.self, from: data),
              status.pid > 0, kill(status.pid, 0) == 0 else { return AgentStatus(recording: nil) }
        return status
    }

    func write(_ paths: AgentPaths) {
        try? FileManager.default.createDirectory(at: paths.data, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? PrivateFile.write(data, to: paths.status)
    }

    func state(of id: UUID) -> String {
        if recording == id { return "recording" }
        return processing.contains(id) ? "processing" : "ready"
    }
}

// MARK: - Ledger

/// Who has connected, what each agent has already been given by
/// `get_new_meetings`, and an access log. Shared by every `--mcp` process and
/// the app (Settings), so changes go through a file lock.
struct AgentLedger: Codable {
    struct Client: Codable, Identifiable {
        var name: String
        var version = ""
        var firstSeen = Date()
        var lastSeen = Date()
        var requests = 0
        var blocked = false
        /// Meeting id → a fingerprint of what the agent was given
        /// (`AgentLibrary.Item.fingerprint`), so re-saves that change nothing
        /// it can see don't count as updates.
        var seen: [String: String] = [:]
        /// Meetings last changed before this count as seen: a new agent's
        /// first "what's new" covers the last week, not every meeting ever.
        var baseline: Date?
        var id: String { name }
    }

    struct Entry: Codable, Identifiable {
        var id = UUID()
        var date = Date()
        var client: String
        var tool: String
        var detail = ""
        var meetings: [String] = []
    }

    var clients: [String: Client] = [:]
    var log: [Entry] = []

    static let logLimit = 500

    /// The ledger for showing; empty when there's none or it can't be read.
    static func read(_ paths: AgentPaths) -> AgentLedger {
        load(paths) ?? AgentLedger()
    }

    /// Nil when the file exists but can't be read: then nothing may be
    /// decided from it (who's blocked) or written over it.
    static func load(_ paths: AgentPaths) -> AgentLedger? {
        guard FileManager.default.fileExists(atPath: paths.ledger.path) else { return AgentLedger() }
        guard let data = try? Data(contentsOf: paths.ledger) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(AgentLedger.self, from: data)
    }

    /// Reads, changes and writes the ledger while holding its lock. Nil (and
    /// nothing written) when the ledger exists but can't be read.
    @discardableResult
    static func update<T>(_ paths: AgentPaths, _ body: (inout AgentLedger) -> T) -> T? {
        try? FileManager.default.createDirectory(at: paths.data, withIntermediateDirectories: true)
        let fd = open(paths.lock.path, O_CREAT | O_RDWR, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer {
            if fd >= 0 {
                flock(fd, LOCK_UN)
                close(fd)
            }
        }
        guard var ledger = load(paths) else { return nil }
        let result = body(&ledger)
        if ledger.log.count > logLimit { ledger.log.removeFirst(ledger.log.count - logLimit) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(ledger), (try? PrivateFile.write(data, to: paths.ledger)) != nil else { return nil }
        return result
    }
}

extension AgentLedger.Client {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Unknown"
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        firstSeen = try c.decodeIfPresent(Date.self, forKey: .firstSeen) ?? Date()
        lastSeen = try c.decodeIfPresent(Date.self, forKey: .lastSeen) ?? firstSeen
        requests = try c.decodeIfPresent(Int.self, forKey: .requests) ?? 0
        blocked = try c.decodeIfPresent(Bool.self, forKey: .blocked) ?? false
        seen = (try? c.decodeIfPresent([String: String].self, forKey: .seen)) ?? [:]
        baseline = try c.decodeIfPresent(Date.self, forKey: .baseline)
    }
}

extension AgentLedger {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Not forgiving here: a client that doesn't read back (say, a
        // blocked one) must make the whole ledger unreadable, never vanish.
        clients = try c.decodeIfPresent([String: Client].self, forKey: .clients) ?? [:]
        log = (try? c.decodeIfPresent([Entry].self, forKey: .log)) ?? []
    }
}

// MARK: - Library

/// Meetings as agents see them, read straight from the meetings folder, so it
/// works whether or not Minutes is open. Meetings marked private are left out
/// everywhere. Decoded meetings are kept until their file changes.
final class AgentLibrary {
    struct Item {
        var meeting: Meeting
        var folder: URL
        /// When meeting.json last changed.
        var modified: Date
        /// "ready", "recording" or "processing".
        var state: String
        /// A hash of everything agents can see of the meeting, so a save that
        /// changes nothing they see (its readable files, its send log)
        /// doesn't make it "updated".
        var fingerprint: String
    }

    /// What says a cached meeting is still current: on a drive with coarse
    /// times, the size and file number (a new one on every atomic save) too.
    private struct Stamp: Equatable {
        var modified: Date
        var size: Int
        var file: Int
    }

    let paths: AgentPaths
    private var cache: [String: (stamp: Stamp, meeting: Meeting, fingerprint: String)] = [:]

    init(paths: AgentPaths) {
        self.paths = paths
    }

    /// Every meeting an agent may see, newest first.
    func items() -> [Item] {
        let status = AgentStatus.read(paths)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folders = (try? FileManager.default.contentsOfDirectory(at: paths.meetings, includingPropertiesForKeys: nil)) ?? []
        var out: [Item] = []
        var live: Set<String> = []
        for folder in folders {
            let file = folder.appendingPathComponent("meeting.json")
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
                  let modified = attributes[.modificationDate] as? Date else { continue }
            let stamp = Stamp(modified: modified, size: (attributes[.size] as? NSNumber)?.intValue ?? -1,
                              file: (attributes[.systemFileNumber] as? NSNumber)?.intValue ?? -1)
            live.insert(file.path)
            var meeting: Meeting
            let fingerprint: String
            if let cached = cache[file.path], cached.stamp == stamp {
                meeting = cached.meeting
                fingerprint = cached.fingerprint
            } else {
                guard let data = try? Data(contentsOf: file), let decoded = try? decoder.decode(Meeting.self, from: data) else { continue }
                meeting = decoded
                if let folderID = UUID(uuidString: folder.lastPathComponent) { meeting.id = folderID }
                fingerprint = Self.fingerprint(meeting)
                cache[file.path] = (stamp, meeting, fingerprint)
            }
            if let folderID = UUID(uuidString: folder.lastPathComponent) { meeting.id = folderID }
            guard !meeting.keepPrivate else { continue }
            out.append(Item(meeting: meeting, folder: folder, modified: modified, state: status.state(of: meeting.id),
                            fingerprint: fingerprint))
        }
        cache = cache.filter { live.contains($0.key) }
        return out.sorted { $0.meeting.createdAt > $1.meeting.createdAt }
    }

    func item(_ id: String) -> Item? {
        guard let uuid = UUID(uuidString: id.trimmed) else { return nil }
        return items().first { $0.meeting.id == uuid }
    }

    static func fingerprint(_ m: Meeting) -> String {
        var parts = [m.displayTitle, iso(m.createdAt), String(Int(m.duration)), m.attendees.joined(separator: "\u{1F}"),
                     m.enhancedNotes ?? "", m.notes]
        parts += m.transcript.map { "\(m.label(for: $0))\u{1F}\(Int($0.start))\u{1F}\($0.text)" }
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1E}").utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Shapes returned to agents

    /// A short description of a meeting, for lists.
    static func summary(_ item: Item) -> [String: Any] {
        let m = item.meeting
        let notes = m.enhancedNotes?.trimmed ?? ""
        var out: [String: Any] = [
            "id": m.id.uuidString,
            "title": m.displayTitle,
            "start": iso(m.createdAt),
            "durationMinutes": Int((m.duration / 60).rounded()),
            "attendees": m.attendees,
            "speakers": speakers(m),
            "status": item.state,
            "hasNotes": !notes.isEmpty,
            "actionItems": MeetingPayload.actionItems(in: notes).count,
            "lastChanged": iso(item.modified),
        ]
        let gist = gist(of: notes)
        if !gist.isEmpty { out["summary"] = gist }
        return out
    }

    /// The first paragraph of the notes' summary, plain.
    static func gist(of notes: String, limit: Int = 400) -> String {
        let section = CalendarNotes.summarySection(of: notes)
        let plain = section.components(separatedBy: "\n")
            .filter { !$0.trimmed.hasPrefix("#") }
            .joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
            .trimmed
        let squeezed = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return squeezed.count > limit ? String(squeezed.prefix(limit)) + "…" : squeezed
    }

    static func speakers(_ m: Meeting) -> [String] {
        var names: [String] = []
        for line in m.transcript {
            let name = line.speaker == .me ? AppSettings.current.userName : m.label(for: line)
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// Whether a person's name appears among the attendees or named speakers.
    static func involves(_ m: Meeting, _ person: String) -> Bool {
        let wanted = person.trimmed
        guard !wanted.isEmpty else { return true }
        return (m.attendees + m.voices.map(\.name) + speakers(m)).contains { $0.localizedStandardContains(wanted) }
    }

    /// Whether every word of the query appears somewhere in the text.
    static func matches(_ text: String, _ words: [String]) -> Bool {
        words.allSatisfy { text.localizedStandardContains($0) }
    }

    static func words(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
    }

    static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// With milliseconds, for cursors.
    static func preciseISO(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    /// A date from an agent: ISO 8601 (with or without time), or "today",
    /// "yesterday", "7d", "2w", "3m" (days, weeks, months ago). With
    /// `endOfDay`, a day without a time (2026-12-01, today, yesterday) means
    /// its last moment, so "until 2026-12-01" includes that day.
    static func date(_ text: String?, endOfDay: Bool = false) -> Date? {
        guard let raw = text?.trimmed.lowercased(), !raw.isEmpty else { return nil }
        let cal = Calendar.current
        func day(_ start: Date?) -> Date? {
            guard let start else { return nil }
            guard endOfDay, let next = cal.date(byAdding: .day, value: 1, to: start) else { return start }
            return next.addingTimeInterval(-0.001)
        }
        if raw == "today" { return day(cal.startOfDay(for: Date())) }
        if raw == "yesterday" { return day(cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: Date()))) }
        if let unit = raw.last, let n = Int(raw.dropLast()), n >= 0 {
            switch unit {
            case "h": return Date().addingTimeInterval(-Double(n) * 3600)
            case "d": return cal.date(byAdding: .day, value: -n, to: Date())
            case "w": return cal.date(byAdding: .day, value: -7 * n, to: Date())
            case "m": return cal.date(byAdding: .month, value: -n, to: Date())
            default: break
            }
        }
        let full = ISO8601DateFormatter()
        if let d = full.date(from: text!.trimmed) { return d }
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = full.date(from: text!.trimmed) { return d }
        let dateOnly = DateFormatter()
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        dateOnly.dateFormat = "yyyy-MM-dd"
        return day(dateOnly.date(from: text!.trimmed))
    }
}

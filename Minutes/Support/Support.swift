import Foundation
import Security
import AppKit
import ServiceManagement

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension FileManager {
    /// Bytes a folder takes on disk (0 if it doesn't exist).
    func allocatedSize(of directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let walker = enumerator(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}

enum Fmt {
    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m) min" }
        return "\(sec)s"
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

// MARK: - Settings

struct AppSettings {
    enum Key {
        static let userName = "userName"
        static let locale = "transcriptionLocale"
        /// "apple" or a `ParakeetModel` raw value.
        static let speechEngine = "speechEngine"
        static let separateSpeakers = "separateSpeakers"
        static let recognizePeople = "recognizePeople"
        /// Path of a folder the user chose for meetings; empty = the default.
        static let meetingsFolder = "meetingsFolder"
        static let notesFormat = "notesFileFormat"
        static let transcriptFormat = "transcriptFileFormat"
        static let echo = "echoCancellation"
        static let keepAudio = "keepAudio"
        static let autoEnhance = "autoEnhance"
        static let useCalendar = "useCalendar"
        static let provider = "llmProvider"
        static let anthropicModel = "anthropicModel"
        static let ollamaBaseURL = "ollamaBaseURL"
        static let ollamaModel = "ollamaModel"
        static let mlxModel = "mlxModel"
        static let openAIBaseURL = "openAIBaseURL"
        static let openAIModel = "openAIModel"
        static let localContext = "localContextTokens"
        /// Keep the downloaded (MLX) model in memory all the time.
        static let keepModelLoaded = "keepModelLoaded"
        static let callDetection = "callDetection"
        static let automaticRecordingMinimumSeconds = "automaticRecordingMinimumSeconds"
        static let discardAutomaticRecordingsWithoutSpeech = "discardAutomaticRecordingsWithoutSpeech"
        /// What to do when a recorded meeting seems over: a `MeetingEndAction`.
        static let meetingEnd = "meetingEndAction"
        /// Minutes without a word before a meeting counts as over; 0 = never.
        static let quietMinutes = "meetingEndQuietMinutes"
        /// Replaced by `meetingEnd`; read once to carry an "off" over.
        static let legacyAutoStop = "autoStopWhenCallEnds"
        static let hiddenCalendars = "hiddenCalendarIDs"
        static let onlyMeetingEvents = "onlyMeetingEvents"
        /// Add the summary and action items to Calendar when notes are written.
        static let addNotesToCalendar = "addNotesToCalendar"
        /// Identifier of the calendar for new notes events; empty = the default calendar.
        static let notesCalendar = "notesCalendarID"
        /// The welcome guide was finished or closed (or Minutes was in use before it existed).
        static let welcomeDone = "welcomeGuideDone"
        /// Other installed copies the user chose to keep (`AppCopies.Copy.keepKey`).
        static let keptAppCopies = "keptAppCopies"
        /// When Minutes shows in the Dock: a `DockIconMode`.
        static let dockIcon = "dockIcon"
        /// Open the main window when Minutes starts (else only the menu bar item).
        static let openWindowAtLaunch = "openWindowAtLaunch"
    }

    static let defaultAnthropicModel = "claude-sonnet-5-5"
    static let defaultProvider = LLMClient.Provider.apple.rawValue
    static let defaultOllamaURL = "http://localhost:11434"
    static let defaultOpenAIURL = "http://localhost:1234/v1"
    static let defaultLocalContext = 16384

    static func registerDefaults() {
        let d = UserDefaults.standard
        // "Stop recording when the call ends" became "When a meeting seems
        // over"; someone who had turned it off keeps recording.
        if let stopped = d.object(forKey: Key.legacyAutoStop) as? Bool {
            if !stopped, d.object(forKey: Key.meetingEnd) == nil {
                d.set(MeetingEndAction.off.rawValue, forKey: Key.meetingEnd)
            }
            d.removeObject(forKey: Key.legacyAutoStop)
        }
        d.register(defaults: [
            Key.userName: NSFullUserName(),
            Key.locale: "",
            Key.speechEngine: "apple",
            Key.separateSpeakers: true,
            Key.recognizePeople: true,
            Key.meetingsFolder: "",
            Key.notesFormat: NotesFileFormat.markdown.rawValue,
            Key.transcriptFormat: TranscriptFileFormat.markdown.rawValue,
            Key.echo: true,
            Key.keepAudio: true,
            Key.autoEnhance: true,
            Key.useCalendar: true,
            Key.provider: defaultProvider,
            Key.anthropicModel: defaultAnthropicModel,
            Key.ollamaBaseURL: defaultOllamaURL,
            Key.ollamaModel: "",
            Key.mlxModel: "",
            Key.openAIBaseURL: defaultOpenAIURL,
            Key.openAIModel: "",
            Key.localContext: defaultLocalContext,
            Key.keepModelLoaded: false,
            Key.callDetection: "notify",
            Key.dockIcon: DockIconMode.whileOpen.rawValue,
            Key.openWindowAtLaunch: true,
            Key.automaticRecordingMinimumSeconds: 0,
            Key.discardAutomaticRecordingsWithoutSpeech: false,
            Key.meetingEnd: MeetingEndAction.ask.rawValue,
            Key.quietMinutes: 5,
            Key.onlyMeetingEvents: false,
            Key.addNotesToCalendar: false,
            Key.notesCalendar: "",
        ])
    }

    static var current: AppSettings { AppSettings() }

    private var d: UserDefaults { .standard }

    var userName: String {
        let name = d.string(forKey: Key.userName)?.trimmed ?? ""
        return name.isEmpty ? "Me" : name
    }
    var localeIdentifier: String { d.string(forKey: Key.locale) ?? "" }
    var speechEngine: String { d.string(forKey: Key.speechEngine) ?? "apple" }
    /// Label each person on a call by voice once the recording ends.
    var separateSpeakers: Bool { d.bool(forKey: Key.separateSpeakers) }
    /// Label people you've named when they speak in a new call.
    var recognizePeople: Bool { d.bool(forKey: Key.recognizePeople) }
    var notesFormat: NotesFileFormat { NotesFileFormat(rawValue: d.string(forKey: Key.notesFormat) ?? "") ?? .markdown }
    var transcriptFormat: TranscriptFileFormat { TranscriptFileFormat(rawValue: d.string(forKey: Key.transcriptFormat) ?? "") ?? .markdown }
    /// Leave out of "Me" what your mic hears of the call through your speakers.
    var removeEcho: Bool { d.bool(forKey: Key.echo) }
    var keepAudio: Bool { d.bool(forKey: Key.keepAudio) }
    var autoEnhance: Bool { d.bool(forKey: Key.autoEnhance) }
    var useCalendar: Bool { d.bool(forKey: Key.useCalendar) }
    var onlyMeetingEvents: Bool { d.bool(forKey: Key.onlyMeetingEvents) }
    var addNotesToCalendar: Bool { d.bool(forKey: Key.addNotesToCalendar) }
    var notesCalendar: String { d.string(forKey: Key.notesCalendar) ?? "" }
    /// "notify", "auto" or "off"
    var callDetection: String { d.string(forKey: Key.callDetection) ?? "notify" }
    var automaticRecordingFilter: AutomaticRecordingFilter {
        AutomaticRecordingFilter(minimumSeconds: d.integer(forKey: Key.automaticRecordingMinimumSeconds),
                                 discardWithoutSpeech: d.bool(forKey: Key.discardAutomaticRecordingsWithoutSpeech))
    }
    var meetingEnd: MeetingEndAction { MeetingEndAction(rawValue: d.string(forKey: Key.meetingEnd) ?? "") ?? .ask }
    var quietMinutes: Int { max(0, d.integer(forKey: Key.quietMinutes)) }
    var provider: String { d.string(forKey: Key.provider) ?? Self.defaultProvider }
    var providerKind: LLMClient.Provider { LLMClient.Provider(rawValue: provider) ?? .apple }
    var anthropicModel: String {
        let m = d.string(forKey: Key.anthropicModel)?.trimmed ?? ""
        return m.isEmpty ? Self.defaultAnthropicModel : m
    }
    var ollamaBaseURL: String {
        let u = d.string(forKey: Key.ollamaBaseURL)?.trimmed ?? ""
        return u.isEmpty ? Self.defaultOllamaURL : u
    }
    var ollamaModel: String { d.string(forKey: Key.ollamaModel)?.trimmed ?? "" }
    /// Hugging Face id of the downloaded MLX model, e.g. mlx-community/Qwen3.5-4B-4bit.
    var mlxModel: String { d.string(forKey: Key.mlxModel)?.trimmed ?? "" }
    var openAIBaseURL: String { d.string(forKey: Key.openAIBaseURL)?.trimmed ?? "" }
    var openAIModel: String { d.string(forKey: Key.openAIModel)?.trimmed ?? "" }
    var keepModelLoaded: Bool { d.bool(forKey: Key.keepModelLoaded) }
    var localContext: Int {
        let n = d.integer(forKey: Key.localContext)
        return n >= 2048 ? n : Self.defaultLocalContext
    }
    var anthropicKey: String { Keychain.get(Keychain.anthropic) ?? "" }
    var openAIKey: String { Keychain.get(Keychain.openAI) ?? "" }

    var llmConfigured: Bool {
        switch providerKind {
        case .apple: return AppleModels.onDevice.isAvailable
        case .applePCC: return AppleModels.privateCloud.isAvailable
        case .anthropic: return !anthropicKey.isEmpty
        case .mlx: return LocalLLM.isInstalled(mlxModel)
        case .ollama: return !ollamaModel.isEmpty
        case .openai: return !openAIBaseURL.isEmpty && !openAIModel.isEmpty
        }
    }

    var llmNotConfiguredReason: String {
        switch providerKind {
        case .apple: return AppleModels.onDeviceStatus().message
        case .applePCC: return AppleModels.privateCloudStatus().message
        case .anthropic: return "Add your Anthropic API key in Settings › AI to write notes with Claude."
        case .mlx: return "Download or choose a model in Settings › Models."
        case .ollama: return "Download or choose an Ollama model in Settings › Models."
        case .openai: return "Set a server URL and model name in Settings › AI."
        }
    }
}

// MARK: - Keychain

/// "Open at login". macOS keeps this (System Settings › General › Login
/// Items), not Minutes' settings, and the user can change it there, so it's
/// read fresh rather than stored.
/// Where Minutes keeps meetings, people and dictations:
/// ~/Library/Application Support/Minutes. A copy built with another bundle
/// identifier (`scripts/install-test-copy.sh`) keeps them in
/// "Minutes (<identifier>)" instead; its settings, permissions and keychain
/// items also go with its identifier. So a test copy starts like a fresh
/// install and never touches the real app's data. Downloaded models
/// (Minutes/Models) are shared.
enum AppFolder {
    static let realIdentifier = "com.devenio.Minutes"
    static let identifier = Bundle.main.bundleIdentifier ?? realIdentifier
    static var isTestCopy: Bool { identifier != realIdentifier }
    static let data = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(isTestCopy ? "Minutes (\(identifier))" : "Minutes", isDirectory: true)
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    /// Turned on, but macOS wants the user to allow it in Login Items.
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    /// Returns a message if macOS refused.
    static func set(_ on: Bool) -> String? {
        let service = SMAppService.mainApp
        do {
            if on {
                try service.register()
            } else if service.status != .notRegistered {
                try service.unregister()
            }
            return nil
        } catch {
            return "Couldn't change Open at Login: \(error.localizedDescription)"
        }
    }

    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

enum Keychain {
    /// The app's bundle identifier, so a test copy has its own keys.
    static let service = AppFolder.identifier
    static let anthropic = "anthropic-api-key"
    static let openAI = "openai-compatible-api-key"

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        let trimmed = value.trimmed
        guard !trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Markdown export

enum MarkdownExport {
    static func render(_ m: Meeting) -> String {
        var out = "# \(m.displayTitle)\n\n"
        var meta = ["**Date:** \(m.createdAt.formatted(date: .long, time: .shortened))"]
        if m.duration > 0 { meta.append("**Duration:** \(Fmt.duration(m.duration))") }
        if !m.attendees.isEmpty { meta.append("**Attendees:** \(m.attendees.joined(separator: ", "))") }
        out += meta.joined(separator: "  \n") + "\n\n"
        if let notes = m.enhancedNotes, !notes.trimmed.isEmpty {
            out += notes.trimmed + "\n\n"
        }
        if !m.notes.trimmed.isEmpty {
            out += "## My Notes\n\n" + m.notes.trimmed + "\n\n"
        }
        if !m.transcript.isEmpty {
            out += "## Transcript\n\n"
            out += m.transcript
                .map { "**\(m.label(for: $0))** [\(Fmt.clock($0.start))]: \($0.text)" }
                .joined(separator: "\n\n")
            out += "\n"
        }
        return out
    }
}

// MARK: - Private files

/// Writes a file that may hold secrets (agent configs with API keys, the
/// agents ledger) without a moment where it's readable by others: a new file
/// created with `mode` beside the target, then renamed over it. A symlinked
/// target is written through to the file it points at.
enum PrivateFile {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func write(_ data: Data, to url: URL, mode: mode_t = 0o600) throws {
        let target = url.resolvingSymlinksInPath()
        let folder = target.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY, mode)
        guard fd >= 0 else { throw Failure(message: "Couldn't write \(target.lastPathComponent): \(String(cString: strerror(errno)))") }
        // The first thing that failed, kept before later calls change errno.
        var failure: Int32 = 0
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { failure = n < 0 ? errno : EIO; break }
                offset += n
            }
        }
        // The umask may have narrowed it; make it exactly `mode`.
        if failure == 0, fchmod(fd, mode) != 0 { failure = errno }
        if failure == 0, fsync(fd) != 0 { failure = errno }
        close(fd)
        if failure == 0, rename(temp.path, target.path) != 0 { failure = errno }
        guard failure == 0 else {
            unlink(temp.path)
            throw Failure(message: "Couldn't write \(target.lastPathComponent): \(String(cString: strerror(failure)))")
        }
    }

    /// The file's permission bits, if it exists.
    static func mode(of url: URL) -> mode_t? {
        var info = stat()
        guard stat(url.resolvingSymlinksInPath().path, &info) == 0 else { return nil }
        return info.st_mode & 0o777
    }
}

import Foundation
import AppKit

/// Connects local Mac AI apps and coding tools to Minutes' MCP server (`Minutes --mcp`).
/// Edits each app's config file in place (keeping everything else and a `.before-minutes`
/// backup), or provides the command/snippet for apps configured in their own UI or CLI.
enum AgentSetup {
    enum Client: String, CaseIterable, Identifiable {
        case claudeDesktop
        case chatGPT
        case cursor
        case claudeCode
        case museCode
        case vsCode
        case windsurf
        case raycast
        case geminiCLI
        case other

        var id: String { rawValue }

        var title: String {
            switch self {
            case .claudeDesktop: return "Claude"
            case .chatGPT: return "ChatGPT"
            case .cursor: return "Cursor"
            case .claudeCode: return "Claude Code"
            case .museCode: return "Muse Code"
            case .vsCode: return "VS Code"
            case .windsurf: return "Windsurf"
            case .raycast: return "Raycast"
            case .geminiCLI: return "Gemini CLI"
            case .other: return "Custom Mac App"
            }
        }

        var subtitle: String {
            switch self {
            case .claudeDesktop: return "Mac desktop app"
            case .chatGPT: return "Mac app & Codex"
            case .cursor: return "AI code editor"
            case .claudeCode: return "Terminal coding agent"
            case .museCode: return "Meta terminal agent"
            case .vsCode: return "Copilot MCP"
            case .windsurf: return "AI code editor"
            case .raycast: return "Mac launcher AI"
            case .geminiCLI: return "Google terminal agent"
            case .other: return "Any local MCP app"
            }
        }

        var symbol: String {
            switch self {
            case .claudeDesktop: return "asterisk"
            case .chatGPT: return "bubble.left.and.bubble.right"
            case .cursor: return "cursorarrow.rays"
            case .claudeCode: return "terminal"
            case .museCode: return "terminal.fill"
            case .vsCode: return "chevron.left.forwardslash.chevron.right"
            case .windsurf: return "wind"
            case .raycast: return "magnifyingglass.circle"
            case .geminiCLI: return "sparkles"
            case .other: return "puzzlepiece.extension"
            }
        }

        /// macOS bundle identifiers used to detect the app and fetch its real icon.
        var bundleIDs: [String] {
            switch self {
            case .claudeDesktop: return ["com.anthropic.claudefordesktop"]
            case .chatGPT: return ["com.openai.codex", "com.openai.chat"]
            case .cursor: return ["com.todesktop.230313mzl4w4u92"]
            case .vsCode: return ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]
            case .windsurf: return ["com.exafunction.windsurf"]
            case .raycast: return ["com.raycast.macos"]
            case .claudeCode, .museCode, .geminiCLI, .other: return []
            }
        }

        /// Command-line binary names checked in common macOS install directories.
        var cliNames: [String] {
            switch self {
            case .chatGPT: return ["codex"]
            case .claudeCode: return ["claude"]
            case .museCode: return ["muse"]
            case .geminiCLI: return ["gemini"]
            default: return []
            }
        }

        /// The config file Minutes edits directly for 1-click connect/disconnect.
        var configFile: URL? {
            let home = FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .claudeDesktop:
                return home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
            case .chatGPT:
                return home.appendingPathComponent(".codex/config.toml")
            case .cursor:
                return home.appendingPathComponent(".cursor/mcp.json")
            case .museCode:
                return home.appendingPathComponent(".config/muse/settings.json")
            case .vsCode:
                return home.appendingPathComponent(".copilot/mcp-config.json")
            case .windsurf:
                return home.appendingPathComponent(".codeium/windsurf/mcp_config.json")
            case .geminiCLI:
                return home.appendingPathComponent(".gemini/settings.json")
            case .claudeCode, .raycast, .other:
                return nil
            }
        }

        /// Read-only config file checked for connection state when Minutes doesn't write it directly.
        var statusFile: URL? {
            if let configFile { return configFile }
            let home = FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .claudeCode: return home.appendingPathComponent(".claude.json")
            default: return nil
            }
        }

        /// Whether Minutes can connect and disconnect this app in one click.
        var canAutoConnect: Bool { configFile != nil }

        /// Whether the config file uses TOML (`~/.codex/config.toml`) instead of JSON.
        var usesTOML: Bool { self == .chatGPT }

        /// Installed `.app` bundle URL on this Mac, if found.
        var appURL: URL? { AgentSetup.appURL(bundleIDs: bundleIDs) }

        /// Real macOS app icon when installed.
        var appIcon: NSImage? { AgentSetup.appIcon(bundleIDs: bundleIDs) }

        /// Whether the app or CLI is detected on this Mac.
        var isInstalled: Bool {
            if self == .other { return false }
            if appURL != nil { return true }
            if cliNames.contains(where: AgentSetup.hasCLI) { return true }
            let fm = FileManager.default
            let home = fm.homeDirectoryForCurrentUser
            switch self {
            case .claudeDesktop:
                return fm.fileExists(atPath: home.appendingPathComponent("Library/Application Support/Claude").path)
            case .chatGPT:
                return fm.fileExists(atPath: home.appendingPathComponent(".codex").path)
            case .cursor:
                return fm.fileExists(atPath: home.appendingPathComponent(".cursor").path)
            case .claudeCode:
                return fm.fileExists(atPath: home.appendingPathComponent(".claude.json").path)
                    || fm.fileExists(atPath: home.appendingPathComponent(".claude").path)
            case .museCode:
                return fm.fileExists(atPath: home.appendingPathComponent(".config/muse/settings.json").path)
            case .vsCode:
                return fm.fileExists(atPath: home.appendingPathComponent(".copilot/mcp-config.json").path)
            case .windsurf:
                return fm.fileExists(atPath: home.appendingPathComponent(".codeium/windsurf").path)
            case .geminiCLI:
                return fm.fileExists(atPath: home.appendingPathComponent(".gemini/settings.json").path)
            case .raycast, .other:
                return false
            }
        }

        /// Lowercased `clientInfo.name` aliases in `AgentLedger` that correspond to this app,
        /// so Settings merges the configured app and its usage stats into one row.
        var ledgerAliases: [String] {
            switch self {
            case .claudeDesktop: return ["claude-ai", "claude", "claude-desktop"]
            case .chatGPT: return ["codex", "codex-mcp-client", "chatgpt", "openai-codex"]
            case .cursor: return ["cursor-vscode", "cursor"]
            case .claudeCode: return ["claude-code"]
            case .museCode: return ["muse-code", "muse-cli"]
            case .vsCode: return ["visual studio code", "vscode", "github-copilot", "copilot", "copilot-cli"]
            case .windsurf: return ["windsurf", "codeium"]
            case .raycast: return ["raycast"]
            case .geminiCLI: return ["gemini-cli", "gemini"]
            case .other: return []
            }
        }

        func matchesLedgerName(_ name: String) -> Bool {
            let lowered = name.trimmed.lowercased()
            return ledgerAliases.contains(lowered)
        }
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// The name Minutes' server goes by in agents' settings.
    static var serverName: String { AppFolder.isTestCopy ? "minutes-test" : "minutes" }

    /// This copy of Minutes, run as the server.
    static var executable: String { Bundle.main.executablePath ?? "/Applications/Minutes.app/Contents/MacOS/Minutes" }

    /// Finds an installed Mac app for any of the given bundle IDs.
    static func appURL(bundleIDs: [String]) -> URL? {
        for id in bundleIDs {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                return url
            }
        }
        return nil
    }

    /// Returns the real macOS app icon for any installed bundle ID.
    static func appIcon(bundleIDs: [String]) -> NSImage? {
        guard let url = appURL(bundleIDs: bundleIDs) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Checks common macOS install directories for a CLI binary.
    static func hasCLI(_ name: String) -> Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let dirs = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.bun/bin",
            "\(home)/.cargo/bin",
        ]
        return dirs.contains { fm.isExecutableFile(atPath: "\($0)/\(name)") }
    }

    /// Whether the client's config file has Minutes' server pointing at this copy.
    static func isConnected(_ client: Client, file: URL? = nil) -> Bool {
        configuredCommand(client, file: file) == executable
    }

    /// The program the client's config starts as Minutes' server; nil when
    /// there's none (or it's switched off).
    static func configuredCommand(_ client: Client, file: URL? = nil) -> String? {
        guard let url = file ?? client.statusFile else { return nil }
        if client.usesTOML {
            return tomlCommand(at: url)
        }
        guard let config = try? readJSONConfig(url),
              let servers = config["mcpServers"] as? [String: Any],
              let minutes = servers[serverName] as? [String: Any] else { return nil }
        return minutes["command"] as? String
    }

    /// Another copy of Minutes was removed: each app whose config started
    /// that copy (`old`, its executable) now starts this one, keeping the rest
    /// of its entry. Returns the apps changed, and those still starting the
    /// old copy that Minutes doesn't edit (Claude Code) or couldn't.
    /// - Parameter files: other config files, for self-tests.
    static func repoint(from old: String, files: [Client: URL]? = nil) -> (updated: [Client], manual: [Client]) {
        var updated: [Client] = []
        var manual: [Client] = []
        for client in Client.allCases {
            let file: URL? = if let files { files[client] } else { client.statusFile }
            guard let file, configuredCommand(client, file: file) == old else { continue }
            guard client.canAutoConnect else {
                manual.append(client)
                continue
            }
            do {
                if client.usesTOML {
                    try connectTOML(at: file, createFolder: false)
                } else {
                    try repointJSON(at: file)
                }
                updated.append(client)
            } catch {
                manual.append(client)
            }
        }
        return (updated, manual)
    }

    private static func repointJSON(at url: URL) throws {
        guard var config = try readJSONConfig(url),
              var servers = config["mcpServers"] as? [String: Any],
              var minutes = servers[serverName] as? [String: Any] else { return }
        minutes["command"] = executable
        servers[serverName] = minutes
        config["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try writeConfigData(data, to: url, createFolder: false)
    }

    /// Adds (or points at this copy) Minutes' server in the client's config.
    /// A config Minutes can't read is left alone.
    static func connect(_ client: Client, file: URL? = nil) throws {
        guard let url = file ?? client.configFile else { return }
        if file == nil && !client.isInstalled {
            throw Failure("\(client.title) doesn't appear to be installed on this Mac.")
        }
        if client.usesTOML {
            try connectTOML(at: url, createFolder: file != nil || client.isInstalled)
            return
        }
        var config = try readJSONConfig(url) ?? [:]
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        if client == .museCode {
            if config["schema_version"] == nil { config["schema_version"] = 1 }
            servers[serverName] = ["type": "stdio", "command": executable, "args": ["--mcp"]]
        } else {
            servers[serverName] = ["command": executable, "args": ["--mcp"]]
        }
        config["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try writeConfigData(data, to: url, createFolder: file != nil || client.isInstalled)
    }

    /// Removes Minutes' server from the client's config, nothing else.
    static func disconnect(_ client: Client, file: URL? = nil) throws {
        guard let url = file ?? client.configFile else { return }
        if client.usesTOML {
            try disconnectTOML(at: url)
            return
        }
        guard var config = try readJSONConfig(url),
              var servers = config["mcpServers"] as? [String: Any], servers[serverName] != nil else { return }
        servers.removeValue(forKey: serverName)
        config["mcpServers"] = servers
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try writeConfigData(data, to: url, createFolder: false)
    }

    /// Command or config snippet for manual setup (or fallback when an app isn't auto-configured).
    static func snippet(_ client: Client) -> String {
        let path = executable
        switch client {
        case .claudeCode:
            return "claude mcp add --scope user \(serverName) -- \(shellQuoted(path)) --mcp"
        case .museCode:
            return "muse mcp add \(serverName) --user -- \(shellQuoted(path)) --mcp"
        case .chatGPT:
            return "[mcp_servers.\(serverName)]\ncommand = \(tomlQuoted(path))\nargs = [\"--mcp\"]\n"
        default:
            let json: [String: Any] = ["mcpServers": [serverName: ["command": path, "args": ["--mcp"]]]]
            let data = (try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Command to remove Minutes from CLI-managed tools like Claude Code.
    static func removeSnippet(_ client: Client) -> String? {
        switch client {
        case .claudeCode:
            return "claude mcp remove --scope user \(serverName)"
        default:
            return nil
        }
    }

    private static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func tomlQuoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: JSON config helpers

    /// The config as a dictionary; nil when there's no file yet.
    private static func readJSONConfig(_ url: URL) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data), let config = object as? [String: Any] else {
            throw Failure("\(url.lastPathComponent) isn't JSON Minutes can read, so it was left alone. Add Minutes by hand instead.")
        }
        return config
    }

    // MARK: TOML config helpers (ChatGPT / Codex ~/.codex/config.toml)

    private enum TOMLSection {
        case root
        case target
        case targetSubtable
        case other
    }

    private static func tomlSectionHeader(from trimmedLine: String) -> TOMLSection? {
        guard trimmedLine.hasPrefix("[") else { return nil }
        // Array of tables `[[...]]` starts a new section (never our plain table).
        if trimmedLine.hasPrefix("[[") { return .other }
        // Strip optional trailing `# comment` outside quotes, then verify it ends with `]`.
        let body = stripTOMLComment(trimmedLine).trimmed
        guard body.hasSuffix("]"), body.count >= 3 else { return nil }
        let inner = String(body.dropFirst().dropLast()).trimmed
        // Ignore array values like `["--mcp"]` that happen to sit on their own line.
        if inner.hasPrefix("\"") && !inner.contains(".") { return nil }
        if inner.hasPrefix("'") && !inner.contains(".") { return nil }

        let exactNames = [
            "mcp_servers.\(serverName)",
            "mcp_servers.\"\(serverName)\"",
            "mcp_servers.'\(serverName)'",
        ]
        if exactNames.contains(inner) { return .target }
        if exactNames.contains(where: { inner.hasPrefix($0 + ".") }) { return .targetSubtable }
        return .other
    }

    private static func tomlCommand(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var section: TOMLSection = .root
        var inTripleDouble = false
        var inTripleSingle = false
        var foundCommand: String?
        var enabled = true

        for rawLine in text.components(separatedBy: .newlines) {
            if inTripleDouble || inTripleSingle {
                updateTripleQuotes(rawLine, double: &inTripleDouble, single: &inTripleSingle)
                continue
            }
            let trimmed = rawLine.trimmed
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if let next = tomlSectionHeader(from: trimmed) {
                section = next
                continue
            }
            if section == .target, let eq = trimmed.firstIndex(of: "=") {
                let key = String(trimmed[..<eq]).trimmed
                let rawVal = stripTOMLComment(String(trimmed[trimmed.index(after: eq)...])).trimmed
                if key == "command" {
                    foundCommand = parseTOMLString(rawVal)
                } else if key == "enabled" {
                    enabled = rawVal != "false"
                }
            }
            updateTripleQuotes(rawLine, double: &inTripleDouble, single: &inTripleSingle)
        }
        return enabled ? foundCommand : nil
    }

    private static func connectTOML(at url: URL, createFolder: Bool) throws {
        let existing = try readTOMLText(url)
        let cleaned = removeTOMLTargetSections(existing)
        let block = "[mcp_servers.\(serverName)]\ncommand = \(tomlQuoted(executable))\nargs = [\"--mcp\"]\n"
        let trimmed = cleaned.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let output = trimmed.isEmpty ? block : trimmed + "\n\n" + block
        try writeConfigData(Data(output.utf8), to: url, createFolder: createFolder)
    }

    private static func disconnectTOML(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let existing = try readTOMLText(url)
        let cleaned = removeTOMLTargetSections(existing)
        guard cleaned != existing else { return }
        try writeConfigData(Data(cleaned.utf8), to: url, createFolder: false)
    }

    private static func readTOMLText(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw Failure("\(url.lastPathComponent) isn't UTF-8 text Minutes can read, so it was left alone.")
        }
        return text
    }

    private static func removeTOMLTargetSections(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let lines = text.components(separatedBy: "\n")
        var kept: [String] = []
        var section: TOMLSection = .root
        var inTripleDouble = false
        var inTripleSingle = false
        var removedAny = false

        for line in lines {
            if inTripleDouble || inTripleSingle {
                if section != .target && section != .targetSubtable { kept.append(line) }
                updateTripleQuotes(line, double: &inTripleDouble, single: &inTripleSingle)
                continue
            }
            let trimmed = line.trimmed
            if let next = tomlSectionHeader(from: trimmed) {
                section = next
                if section == .target || section == .targetSubtable {
                    removedAny = true
                    // Trim a single blank separator line immediately preceding the removed section.
                    while kept.last?.trimmed.isEmpty == true && kept.count > 1 && kept[kept.count - 2].trimmed.isEmpty {
                        kept.removeLast()
                    }
                    continue
                }
            }
            if section == .target || section == .targetSubtable {
                updateTripleQuotes(line, double: &inTripleDouble, single: &inTripleSingle)
                continue
            }
            kept.append(line)
            updateTripleQuotes(line, double: &inTripleDouble, single: &inTripleSingle)
        }
        guard removedAny else { return text }
        var result = kept.joined(separator: "\n")
        result = result.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? "" : result + "\n"
    }

    private static func stripTOMLComment(_ s: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        var out = ""
        for ch in s {
            if escaped {
                out.append(ch)
                escaped = false
                continue
            }
            if inDouble {
                if ch == "\\" { escaped = true }
                else if ch == "\"" { inDouble = false }
                out.append(ch)
            } else if inSingle {
                if ch == "'" { inSingle = false }
                out.append(ch)
            } else {
                if ch == "#" { break }
                if ch == "\"" { inDouble = true }
                else if ch == "'" { inSingle = true }
                out.append(ch)
            }
        }
        return out
    }

    private static func parseTOMLString(_ raw: String) -> String? {
        if raw.hasPrefix("\"") && raw.hasSuffix("\"") && raw.count >= 2 {
            let inner = raw.dropFirst().dropLast()
            var out = ""
            var escaped = false
            for ch in inner {
                if escaped {
                    switch ch {
                    case "\\": out.append("\\")
                    case "\"": out.append("\"")
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    default: out.append(ch)
                    }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else {
                    out.append(ch)
                }
            }
            return out
        }
        if raw.hasPrefix("'") && raw.hasSuffix("'") && raw.count >= 2 {
            return String(raw.dropFirst().dropLast())
        }
        return nil
    }

    private static func updateTripleQuotes(_ line: String, double: inout Bool, single: inout Bool) {
        var i = line.startIndex
        while i < line.endIndex {
            let rest = line[i...]
            if !single && rest.hasPrefix("\"\"\"") {
                double.toggle()
                i = line.index(i, offsetBy: 3)
            } else if !double && rest.hasPrefix("'''") {
                single.toggle()
                i = line.index(i, offsetBy: 3)
            } else {
                if !double && !single && line[i] == "#" { break }
                i = line.index(after: i)
            }
        }
    }

    // MARK: File writing

    /// Writes the config, keeping a copy of the file as it was the first time.
    private static func writeConfigData(_ data: Data, to url: URL, createFolder: Bool) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: folder.path) {
            if createFolder {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            } else {
                throw Failure("The app doesn't seem to be installed (there's no \(folder.path)).")
            }
        }
        // Configs can hold other servers' keys: the backup is private, and
        // the config keeps its own permissions (private when new).
        let target = url.resolvingSymlinksInPath()
        let backup = target.appendingPathExtension("before-minutes")
        if fm.fileExists(atPath: target.path), !fm.fileExists(atPath: backup.path), let original = try? Data(contentsOf: target) {
            try? PrivateFile.write(original, to: backup)
        }
        try PrivateFile.write(data, to: target, mode: PrivateFile.mode(of: target) ?? 0o600)
    }
}

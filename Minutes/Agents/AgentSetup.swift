import Foundation

/// Adds Minutes' MCP server to agent apps: writes Claude Desktop's and
/// Cursor's config files (keeping everything else in them), or gives the
/// command or snippet for the others.
enum AgentSetup {
    enum Client: String, CaseIterable, Identifiable {
        case claudeDesktop, cursor, claudeCode, codex, other
        var id: String { rawValue }

        var title: String {
            switch self {
            case .claudeDesktop: return "Claude Desktop"
            case .cursor: return "Cursor"
            case .claudeCode: return "Claude Code"
            case .codex: return "Codex"
            case .other: return "Other MCP apps"
            }
        }

        /// The config file Minutes edits itself, if any.
        var configFile: URL? {
            let home = FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .claudeDesktop:
                return home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
            case .cursor:
                return home.appendingPathComponent(".cursor/mcp.json")
            default:
                return nil
            }
        }

        /// The folder that shows the app is installed (its config's folder).
        var isInstalled: Bool {
            guard let folder = configFile?.deletingLastPathComponent() else { return true }
            return FileManager.default.fileExists(atPath: folder.path)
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

    /// Whether the config file has Minutes' server, pointing at this copy.
    static func isConnected(_ client: Client, file: URL? = nil) -> Bool {
        guard let url = file ?? client.configFile, let config = try? readConfig(url),
              let servers = config["mcpServers"] as? [String: Any],
              let minutes = servers[serverName] as? [String: Any] else { return false }
        return minutes["command"] as? String == executable
    }

    /// Adds (or points at this copy) Minutes' server in the client's config.
    /// A config Minutes can't read is left alone.
    static func connect(_ client: Client, file: URL? = nil) throws {
        guard let url = file ?? client.configFile else { return }
        var config = try readConfig(url) ?? [:]
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        servers[serverName] = ["command": executable, "args": ["--mcp"]]
        config["mcpServers"] = servers
        try writeConfig(config, to: url)
    }

    /// Removes Minutes' server from the client's config, nothing else.
    static func disconnect(_ client: Client, file: URL? = nil) throws {
        guard let url = file ?? client.configFile, var config = try readConfig(url),
              var servers = config["mcpServers"] as? [String: Any], servers[serverName] != nil else { return }
        servers.removeValue(forKey: serverName)
        config["mcpServers"] = servers
        try writeConfig(config, to: url)
    }

    /// What to paste for clients Minutes doesn't set up itself.
    static func snippet(_ client: Client) -> String {
        let path = executable
        switch client {
        case .claudeCode:
            return "claude mcp add --scope user \(serverName) -- \(shellQuoted(path)) --mcp"
        case .codex:
            return "[mcp_servers.\(serverName)]\ncommand = \(tomlQuoted(path))\nargs = [\"--mcp\"]\n"
        default:
            let json: [String: Any] = ["mcpServers": [serverName: ["command": path, "args": ["--mcp"]]]]
            let data = (try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }

    private static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func tomlQuoted(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The config as a dictionary; nil when there's no file yet.
    private static func readConfig(_ url: URL) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data), let config = object as? [String: Any] else {
            throw Failure("\(url.lastPathComponent) isn't JSON Minutes can read, so it was left alone. Add Minutes by hand with the snippet below.")
        }
        return config
    }

    /// Writes the config, keeping a copy of the file as it was the first time.
    private static func writeConfig(_ config: [String: Any], to url: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.deletingLastPathComponent().path) else {
            throw Failure("The app doesn't seem to be installed (there's no \(url.deletingLastPathComponent().path)).")
        }
        // Configs can hold other servers' keys: the backup is private, and
        // the config keeps its own permissions (private when new).
        let target = url.resolvingSymlinksInPath()
        let backup = target.appendingPathExtension("before-minutes")
        if fm.fileExists(atPath: target.path), !fm.fileExists(atPath: backup.path), let original = try? Data(contentsOf: target) {
            try? PrivateFile.write(original, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try PrivateFile.write(data, to: target, mode: PrivateFile.mode(of: target) ?? 0o600)
    }
}

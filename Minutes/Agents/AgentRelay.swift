import Foundation
import AppKit
import CryptoKit
import Network
import Observation

/// "Reach Minutes from the web": agents that run in the cloud (Grok Bot, the
/// xAI API…) can't start `Minutes --mcp` on this Mac, so Minutes keeps a
/// connection open to its relay on Cloudflare, and the relay hands each
/// agent request down it. Requests are answered by the same server as
/// `--mcp` (a child process per connector), with the same switches: agent
/// access, transcripts, private meetings, blocking, the access log.
///
/// - The address is `<relay>/u/<relay ID>/mcp`. The relay ID and a device
///   secret are made here; the first connection claims the ID, after that
///   only this secret can connect.
/// - Each connector (one per agent) has its own token. Minutes shows a token
///   once and keeps only its hash, which it sends to the relay so the relay
///   can turn away anything else without waking the Mac.
/// - The relay keeps no requests or answers.
enum RelaySettings {
    enum Key {
        /// Off by default; only works while agent access is on too.
        static let enabled = "relayEnabled"
        static let id = "relayID"
        static let connectors = "relayConnectors"
        /// Another relay (self-hosted, or a local one for testing).
        static let url = "relayURL"
    }

    static let defaultURL = URL(string: "https://minutes-relay.mike-fad.workers.dev")!
    static let secretAccount = "relay-device-secret"
}

struct RelayConnector: Codable, Identifiable, Hashable {
    var id = UUID()
    /// Also the agent's name in the access log.
    var name: String
    /// SHA-256 (hex) of the token. The token itself isn't kept.
    var hash: String
    var created = Date()
}

struct RelayIdentity: Equatable {
    var base: URL
    var id: String
    var secret: String

    /// What agents connect to.
    var address: URL { base.appendingPathComponent("u").appendingPathComponent(id).appendingPathComponent("mcp") }

    /// Where this Mac connects (and, with DELETE, gives the address up).
    var connectURL: URL { base.appendingPathComponent("u").appendingPathComponent(id).appendingPathComponent("connect") }

    var socketURL: URL {
        var parts = URLComponents(url: connectURL, resolvingAgainstBaseURL: false)!
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        return parts.url!
    }

    static func random(base: URL) -> RelayIdentity {
        RelayIdentity(base: base, id: AgentRelay.randomID(), secret: AgentRelay.randomSecret())
    }
}

@MainActor @Observable
final class AgentRelay {
    enum State: Equatable {
        case off
        case connecting
        case connected
        /// Not connected; trying again at the date.
        case waiting(String, Date)
        /// The relay won't take this Mac's secret for the address: a new
        /// address is needed.
        case refused(String)
    }

    private(set) var state: State = .off
    private(set) var connectors: [RelayConnector] = []
    private(set) var identity: RelayIdentity?
    /// When an agent last asked something.
    private(set) var lastRequest: Date?
    /// The relay has the current list of tokens.
    private(set) var tokensSaved = false

    /// Self-tests: a fixed relay and identity, connectors kept in memory, and
    /// extra environment for the server (its throwaway folder).
    struct Test {
        var identity: RelayIdentity
        var environment: [String: String]
    }
    @ObservationIgnored private let test: Test?

    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    /// Bumped on every (re)connection, so callbacks from an old socket are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var running = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var servers: [String: MCPChild] = [:]

    /// The largest answer sent back (the relay takes up to 32 MiB).
    static let maxAnswer = 8 << 20

    init(test: Test? = nil) {
        self.test = test
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
        if let test {
            identity = test.identity
        } else {
            connectors = Self.loadConnectors()
            identity = storedIdentity()
        }
    }

    // MARK: On and off

    /// Follows the settings from now on (the app; tests call start/stop).
    func follow() {
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconnectNow() }
        })
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.networkCameBack() }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
        refresh()
    }

    /// On while both "Let AI agents read your meetings" and "Reach Minutes
    /// from the web" are.
    private func refresh() {
        guard test == nil else { return }
        let wanted = UserDefaults.standard.bool(forKey: RelaySettings.Key.enabled) && AgentSettings.accessOn
        if wanted && !running { start() } else if !wanted && running { stop() }
        // A changed relay URL (testing) takes a new identity.
        if running, let identity, identity.base != Self.configuredBase {
            self.identity = nil
            reconnectNow()
        }
    }

    func start() {
        running = true
        failures = 0
        connect()
    }

    func stop() {
        running = false
        generation += 1
        retry?.cancel()
        heartbeat?.cancel()
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        for server in servers.values { server.stop() }
        servers = [:]
        state = .off
        tokensSaved = false
    }

    private func reconnectNow() {
        guard running else { return }
        failures = 0
        connect()
    }

    private func networkCameBack() {
        if running, case .waiting = state { reconnectNow() }
    }

    // MARK: The connection

    private func connect() {
        guard running else { return }
        if identity == nil { identity = loadIdentity() }
        guard let identity else { return }
        generation += 1
        let current = generation
        retry?.cancel()
        heartbeat?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)

        var request = URLRequest(url: identity.socketURL)
        request.timeoutInterval = 20
        request.setValue("Bearer \(identity.secret)", forHTTPHeaderField: "Authorization")
        request.setValue("Minutes/\(IntegrationRunner.appVersion)", forHTTPHeaderField: "User-Agent")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 4 << 20   // the relay sends at most 1 MiB requests
        socket = task
        state = .connecting
        tokensSaved = false
        task.resume()
        // Queued until the connection opens; the relay's "tokens-saved"
        // answer is what marks it connected.
        sendTokens()
        receive(task, current)
        heartbeat = Task { [weak self] in await self?.beat(task, current) }
    }

    private func receive(_ task: URLSessionWebSocketTask, _ current: Int) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, current == self.generation else { return }
                switch result {
                case .success(.string(let text)):
                    self.handle(text)
                    self.receive(task, current)
                case .success:
                    self.receive(task, current)
                case .failure(let error):
                    self.lost(task, error.localizedDescription)
                }
            }
        }
    }

    /// Pings every 25 s; a ping without an answer in 15 s means the
    /// connection is gone (a sleeping router, a dropped Wi-Fi), so connect again.
    private func beat(_ task: URLSessionWebSocketTask, _ current: Int) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, current == generation else { return }
            closeIdleServers()
            let answered = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let once = ResumeOnce(continuation)
                task.sendPing { error in once.resume(error == nil) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { once.resume(false) }
            }
            guard current == generation else { return }
            if !answered { lost(task, "The relay stopped answering.") }
        }
    }

    private func lost(_ task: URLSessionWebSocketTask, _ reason: String) {
        guard running else { return }
        generation += 1
        heartbeat?.cancel()
        task.cancel(with: .goingAway, reason: nil)
        socket = nil
        tokensSaved = false
        if (task.response as? HTTPURLResponse)?.statusCode == 401 {
            state = .refused("The relay says this address belongs to another Mac. Get a new address to use the relay from this one.")
            return
        }
        let delays: [Double] = [1, 2, 5, 10, 30, 60]
        let delay = delays[min(failures, delays.count - 1)]
        failures += 1
        state = .waiting(Self.describe(reason), Date().addingTimeInterval(delay))
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }

    private static func describe(_ reason: String) -> String {
        reason.isEmpty ? "Not connected." : reason
    }

    private func send(_ object: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        socket.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
    }

    private func sendTokens() {
        send(["type": "tokens", "tokens": connectors.map { ["name": $0.name, "hash": $0.hash] }])
    }

    private func handle(_ text: String) {
        guard let frame = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        switch frame["type"] as? String {
        case "tokens-saved":
            tokensSaved = true
            failures = 0
            state = .connected
        case "request":
            guard let id = frame["id"] as? String, let body = frame["body"] as? String else { return }
            let client = (frame["client"] as? String).flatMap { $0.trimmed.isEmpty ? nil : $0 } ?? "web agent"
            lastRequest = Date()
            let current = generation
            Task {
                let answer = await self.answer(body, client: client)
                guard current == self.generation else { return }
                var reply: [String: Any] = ["type": "answer", "id": id]
                if let answer { reply["body"] = answer }
                self.send(reply)
            }
        default:
            break
        }
    }

    // MARK: Answering

    /// One JSON-RPC message from an agent → the server's reply (nil for a
    /// notification), as JSON text.
    private func answer(_ body: String, client: String) async -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) else {
            return Self.rpcError(nil, -32700, "Parse error")
        }
        guard let message = object as? [String: Any] else {
            return Self.rpcError(nil, -32600, "Send one JSON-RPC message per request; batches aren't supported.")
        }
        guard message["method"] is String else { return nil }   // a response: we send no requests
        let server: MCPChild
        do {
            server = try self.server(for: client)
        } catch {
            return Self.rpcError(message["id"], -32603, "Minutes couldn't start its agent server: \(error.localizedDescription)")
        }
        guard let id = message["id"], !(id is NSNull) else {
            server.notify(message)
            return nil
        }
        do {
            let reply = try await server.send(message)
            let data = try JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes])
            guard data.count <= Self.maxAnswer else {
                return Self.rpcError(id, -32000, "The answer is too large to send. Ask for less, for example with max_transcript_chars or parts.")
            }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return Self.rpcError(id, -32603, "Minutes couldn't answer: \(error.localizedDescription)")
        }
    }

    /// The server for one connector: `Minutes --mcp` named after it, so the
    /// access log, blocking and "what's new" are per connector.
    private func server(for client: String) throws -> MCPChild {
        if let running = servers[client], running.isRunning { return running }
        var environment = test?.environment ?? [:]
        environment["MINUTES_MCP_CLIENT"] = client
        let server = try MCPChild(environment: environment)
        servers[client] = server
        return server
    }

    /// Servers nobody has asked anything for 10 minutes.
    private func closeIdleServers() {
        for (name, server) in servers where !server.isRunning || server.idle > 600 {
            server.stop()
            servers[name] = nil
        }
    }

    private static func rpcError(_ id: Any?, _ code: Int, _ message: String) -> String {
        let object: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Connectors

    /// Adds a connector and returns its token, to show once.
    func addConnector(named name: String) -> String {
        // The address exists from the first connector on, even before the
        // relay is switched on (the welcome guide adds one first).
        if identity == nil { identity = loadIdentity() }
        let token = "mnt_" + Self.randomSecret()
        var base = name.trimmed.isEmpty ? "Web agent" : String(name.trimmed.prefix(80))
        if connectors.contains(where: { $0.name == base }) {
            let stem = base
            var n = 2
            while connectors.contains(where: { $0.name == "\(stem) \(n)" }) { n += 1 }
            base = "\(stem) \(n)"
        }
        connectors.append(RelayConnector(name: base, hash: Self.hash(token)))
        connectorsChanged()
        return token
    }

    func removeConnector(_ id: UUID) {
        guard let connector = connectors.first(where: { $0.id == id }) else { return }
        connectors.removeAll { $0.id == id }
        servers.removeValue(forKey: connector.name)?.stop()
        connectorsChanged()
    }

    private func connectorsChanged() {
        if test == nil, let data = try? JSONEncoder().encode(connectors) {
            UserDefaults.standard.set(data, forKey: RelaySettings.Key.connectors)
        }
        tokensSaved = false
        sendTokens()
    }

    /// A new address: the relay forgets the old one, and every connector
    /// goes with it (agents have to be added again).
    func newAddress() async {
        if let old = identity ?? (test == nil ? storedIdentity() : nil) {
            var request = URLRequest(url: old.connectURL)
            request.httpMethod = "DELETE"
            request.timeoutInterval = 15
            request.setValue("Bearer \(old.secret)", forHTTPHeaderField: "Authorization")
            _ = try? await session.data(for: request)
        }
        let fresh = RelayIdentity.random(base: test?.identity.base ?? Self.configuredBase)
        if test == nil {
            UserDefaults.standard.set(fresh.id, forKey: RelaySettings.Key.id)
            Keychain.set(fresh.secret, for: RelaySettings.secretAccount)
        }
        identity = fresh
        for server in servers.values { server.stop() }
        servers = [:]
        connectors = []
        connectorsChanged()
        if running { reconnectNow() }
    }

    /// The address agents use (made the first time the relay is turned on).
    var address: URL? { identity?.address }

    // MARK: Identity and storage

    private static var configuredBase: URL {
        if let custom = UserDefaults.standard.string(forKey: RelaySettings.Key.url)?.trimmed, !custom.isEmpty,
           let url = URL(string: custom), url.scheme == "https" || url.scheme == "http" {
            return url
        }
        return RelaySettings.defaultURL
    }

    private func storedIdentity() -> RelayIdentity? {
        guard let id = UserDefaults.standard.string(forKey: RelaySettings.Key.id),
              let secret = Keychain.get(RelaySettings.secretAccount) else { return nil }
        return RelayIdentity(base: Self.configuredBase, id: id, secret: secret)
    }

    private func loadIdentity() -> RelayIdentity {
        if let test { return test.identity }
        if let stored = storedIdentity() { return stored }
        let fresh = RelayIdentity.random(base: Self.configuredBase)
        UserDefaults.standard.set(fresh.id, forKey: RelaySettings.Key.id)
        Keychain.set(fresh.secret, for: RelaySettings.secretAccount)
        return fresh
    }

    private static func loadConnectors() -> [RelayConnector] {
        guard let data = UserDefaults.standard.data(forKey: RelaySettings.Key.connectors) else { return [] }
        return (try? JSONDecoder().decode([RelayConnector].self, from: data)) ?? []
    }

    // MARK: Random values

    /// 26 base32 characters (130 random bits): the relay ID.
    nonisolated static func randomID() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var generator = SystemRandomNumberGenerator()
        return String((0..<26).map { _ in alphabet[Int.random(in: 0..<32, using: &generator)] })
    }

    /// 32 random bytes, base64url.
    nonisolated static func randomSecret() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Resumes a continuation once, whichever of two callbacks comes first.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<Bool, Never>?
    private let lock = NSLock()
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
    func resume(_ value: Bool) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

/// `Minutes --mcp` as a child process, a JSON-RPC message per line. Requests
/// get their own ids on the way in (several agents' requests can share an
/// id), and the agent's id back on the way out.
final class MCPChild: @unchecked Sendable {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let lock = NSLock()
    /// Writes happen off the main thread: a pipe can block.
    private let writer = DispatchQueue(label: "com.devenio.Minutes.relay.write")
    private var buffer = Data()
    private var nextID = 1
    private var waiting: [Int: (original: Any, continuation: CheckedContinuation<[String: Any], Error>)] = [:]
    private var lastUsed = Date()

    init(environment extra: [String: String]) throws {
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--mcp"]
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in extra { environment[key] = value }
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A write after the server quit fails instead of killing the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                self?.failAll("Minutes' agent server stopped.")
            } else {
                self?.read(data)
            }
        }
        process.terminationHandler = { [weak self] _ in self?.failAll("Minutes' agent server stopped.") }
        try process.run()
    }

    var isRunning: Bool { process.isRunning }

    var idle: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return waiting.isEmpty ? Date().timeIntervalSince(lastUsed) : 0
    }

    func send(_ message: [String: Any], timeout: TimeInterval = 25) async throws -> [String: Any] {
        var message = message
        let original = message["id"] ?? NSNull()
        lock.lock()
        let id = nextID
        nextID += 1
        lastUsed = Date()
        lock.unlock()
        message["id"] = id
        var line = try JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])
        line.append(0x0A)
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            waiting[id] = (original, continuation)
            lock.unlock()
            write(line)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(id, .failure(Failure("Minutes' agent server didn't answer in time.")))
            }
        }
    }

    func notify(_ message: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        line.append(0x0A)
        write(line)
    }

    func stop() {
        writer.async { [input] in try? input.fileHandleForWriting.close() }
        let process = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
    }

    private func write(_ line: Data) {
        writer.async { [weak self] in
            guard let self else { return }
            do {
                try self.input.fileHandleForWriting.write(contentsOf: line)
            } catch {
                self.failAll("Minutes' agent server stopped.")
            }
        }
    }

    private func read(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(Data(buffer[buffer.startIndex..<newline]))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        lock.unlock()
        for line in lines {
            guard let reply = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = (reply["id"] as? NSNumber)?.intValue else { continue }
            finish(id, .success(reply))
        }
    }

    private func finish(_ id: Int, _ result: Result<[String: Any], Error>) {
        lock.lock()
        let entry = waiting.removeValue(forKey: id)
        lock.unlock()
        guard let entry else { return }
        switch result {
        case .success(var reply):
            reply["id"] = entry.original
            entry.continuation.resume(returning: reply)
        case .failure(let error):
            entry.continuation.resume(throwing: error)
        }
    }

    private func failAll(_ message: String) {
        lock.lock()
        let all = waiting
        waiting = [:]
        lock.unlock()
        for entry in all.values { entry.continuation.resume(throwing: Failure(message)) }
    }
}

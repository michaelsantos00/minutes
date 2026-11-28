import Foundation
import FoundationModels

struct LLMMessage: Sendable {
    let role: String
    let content: String
}

enum LLMError: LocalizedError {
    case notConfigured(String)
    case invalidURL
    case http(Int, String)
    case apple(String)
    /// The prompt didn't fit the model's context window.
    case contextExceeded

    var errorDescription: String? {
        switch self {
        case .notConfigured(let reason):
            return reason
        case .contextExceeded:
            return "This meeting is too long for the selected model. Try a model with a larger context window in Settings › AI."
        case .invalidURL:
            return "The server URL in Settings › AI isn't valid."
        case .apple(let message):
            return message
        case .http(let status, let body):
            if status == 401 { return "The API key was rejected. Check it in Settings › AI." }
            if let data = body.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let err = obj["error"] as? [String: Any], let message = err["message"] as? String {
                    return "The AI service returned an error (\(status)): \(message)"
                }
                if let message = obj["error"] as? String {
                    return "The model server returned an error: \(message)"
                }
            }
            if status == 0 { return "Couldn't reach the model server. \(body)" }
            return "The AI service returned an error (\(status)). \(body.prefix(300))"
        }
    }
}

// MARK: - Apple models

enum AppleModels {
    static let onDevice = SystemLanguageModel.default
    /// For writing notes and answers. These rework the user's own meeting, which
    /// is what this guardrail setting is for; the default one can refuse
    /// ordinary transcripts that mention sensitive topics.
    static let onDeviceForText = SystemLanguageModel(guardrails: .permissiveContentTransformations)
    static let privateCloud = PrivateCloudComputeLanguageModel()

    static func onDeviceStatus() -> (available: Bool, message: String) {
        switch onDevice.availability {
        case .available:
            return (true, "Ready · runs entirely on this Mac")
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return (false, "This Mac doesn't support Apple Intelligence.")
            case .appleIntelligenceNotEnabled:
                return (false, "Turn on Apple Intelligence in System Settings › Apple Intelligence & Siri.")
            case .modelNotReady:
                return (false, "Apple Intelligence is still downloading its model. Try again in a little while.")
            default:
                return (false, "Apple Intelligence isn't available right now.")
            }
        }
    }

    static func privateCloudStatus() -> (available: Bool, message: String) {
        switch privateCloud.availability {
        case .available:
            return (true, "Ready · Apple's larger model, processed privately on Apple silicon servers")
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return (false, "This Mac can't use Private Cloud Compute.")
            case .systemNotReady:
                return (false, "Private Cloud Compute isn't ready yet. Make sure Apple Intelligence is on.")
            default:
                return (false, "Private Cloud Compute isn't available right now.")
            }
        }
    }
}

// MARK: - Client

/// Streams text from Apple's models, a downloaded open model (MLX), Anthropic,
/// Ollama, or any OpenAI-compatible server (LM Studio, OpenAI…).
struct LLMClient: Sendable {
    enum Provider: String, Sendable, CaseIterable {
        case apple, applePCC, mlx, anthropic, ollama, openai

        var title: String {
            switch self {
            case .apple: return "Apple Intelligence (on-device)"
            case .applePCC: return "Apple Private Cloud Compute"
            case .mlx: return "Downloaded model (on this Mac)"
            case .anthropic: return "Anthropic (Claude)"
            case .ollama: return "Ollama"
            case .openai: return "Other OpenAI-compatible server"
            }
        }
    }

    let provider: Provider
    let model: String
    let apiKey: String
    let baseURL: String
    let localContext: Int
    var contextOverride: Int?

    init(settings: AppSettings) throws {
        guard settings.llmConfigured else { throw LLMError.notConfigured(settings.llmNotConfiguredReason) }
        provider = settings.providerKind
        localContext = settings.localContext
        switch provider {
        case .anthropic:
            model = settings.anthropicModel
            apiKey = settings.anthropicKey
            baseURL = "https://api.anthropic.com/v1"
        case .ollama:
            model = settings.ollamaModel
            apiKey = ""
            baseURL = settings.ollamaBaseURL
        case .mlx:
            model = settings.mlxModel
            apiKey = ""
            baseURL = ""
        case .openai:
            model = settings.openAIModel
            apiKey = settings.openAIKey
            baseURL = settings.openAIBaseURL
        case .apple, .applePCC:
            model = ""
            apiKey = ""
            baseURL = ""
        }
    }

    init(provider: Provider, model: String = "", apiKey: String = "", baseURL: String = "", localContext: Int = 16384) {
        self.provider = provider
        self.model = model
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.localContext = localContext
    }

    /// How many tokens of prompt + answer the model can handle.
    func contextTokens() async -> Int {
        if let contextOverride { return contextOverride }
        switch provider {
        case .anthropic:
            return 180_000
        case .apple:
            return AppleModels.onDevice.contextSize
        case .applePCC:
            return (try? await AppleModels.privateCloud.contextSize) ?? 32_000
        case .mlx, .ollama, .openai:
            return localContext
        }
    }

    /// Tokens in `text`: exact for Apple's on-device model, estimated for the rest.
    func tokenCount(_ text: String) async -> Int {
        if provider == .apple, let count = try? await AppleModels.onDevice.tokenCount(for: text) {
            return count
        }
        return Self.estimateTokens(text)
    }

    /// Rough token count that errs high. Measured on Apple's tokenizer: English
    /// runs about 4.6 characters a token, Japanese 1.7 and Chinese 1.2. Counted
    /// here as 3 for Latin script, 1 for Chinese, Japanese and Korean, and 2 for
    /// everything else (Cyrillic, Arabic, Hindi…).
    static func estimateTokens(_ text: String) -> Int {
        var latin = 0, cjk = 0, other = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0..<0x250, 0x1E00..<0x1F00, 0x2000..<0x2070:
                latin += 1
            case 0x1100..<0x1200, 0x2E80..<0xA000, 0xAC00..<0xD7B0, 0xF900..<0xFB00, 0xFF00..<0xFFF0, 0x20000..<0x32000:
                cjk += 1
            default:
                other += 1
            }
        }
        return latin / 3 + cjk + other / 2 + 1
    }

    /// Starts loading the model in the background so the next request starts
    /// quickly (a downloaded MLX model can take seconds to load). Servers
    /// manage their own models, so this does nothing for them.
    func prewarm() {
        switch provider {
        case .apple:
            LanguageModelSession(model: AppleModels.onDeviceForText).prewarm()
        case .applePCC:
            LanguageModelSession(model: AppleModels.privateCloud).prewarm()
        case .mlx:
            guard let model = try? LocalLLM.languageModel(id: model) else { return }
            Task { @MainActor in MLXUsage.touch() }
            LanguageModelSession(model: model).prewarm()
        case .anthropic, .ollama, .openai:
            break
        }
    }

    /// Collects a whole response.
    func complete(system: String, user: String, maxTokens: Int) async throws -> String {
        var out = ""
        for try await chunk in stream(system: system, messages: [LLMMessage(role: "user", content: user)], maxTokens: maxTokens) {
            out += chunk
        }
        return out
    }

    func stream(system: String, messages: [LLMMessage], maxTokens: Int = 8000) -> AsyncThrowingStream<String, Error> {
        switch provider {
        case .apple, .applePCC, .mlx:
            return appleStream(system: system, messages: messages, maxTokens: maxTokens)
        case .anthropic, .ollama, .openai:
            return httpStream(system: system, messages: messages, maxTokens: maxTokens)
        }
    }

    // MARK: Apple

    /// Apple's models and downloaded MLX models all run through `LanguageModelSession`.
    private func appleStream(system: String, messages: [LLMMessage], maxTokens: Int) -> AsyncThrowingStream<String, Error> {
        let prompt = Self.flatten(messages)
        let provider = self.provider
        let model = self.model
        return AsyncThrowingStream { continuation in
            let task = Task {
                let local = provider == .mlx
                if local { await MLXUsage.begin() }
                defer { if local { Task { @MainActor in MLXUsage.end() } } }
                func run(reasoning: Bool) async throws {
                    let session: LanguageModelSession
                    switch provider {
                    case .applePCC:
                        session = LanguageModelSession(model: AppleModels.privateCloud, instructions: system)
                    case .mlx:
                        session = LanguageModelSession(model: try LocalLLM.languageModel(id: model, reasoning: reasoning), instructions: system)
                    default:
                        session = LanguageModelSession(model: AppleModels.onDeviceForText, instructions: system)
                    }
                    let options = GenerationOptions(maximumResponseTokens: maxTokens)
                    var emitted = ""
                    for try await snapshot in session.streamResponse(to: prompt, options: options) {
                        let full = snapshot.content
                        if full.hasPrefix(emitted) {
                            let delta = String(full.dropFirst(emitted.count))
                            if !delta.isEmpty { continuation.yield(delta) }
                            emitted = full
                        }
                    }
                }
                do {
                    do {
                        try await run(reasoning: false)
                    } catch let error as LanguageModelError where local {
                        // A model that always thinks can't run with reasoning off.
                        guard case .unsupportedCapability = error else { throw error }
                        try await run(reasoning: true)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.appleError(error, provider: provider, model: model))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func appleError(_ error: Error, provider: Provider, model: String) -> Error {
        if error is CancellationError || error is LLMError { return error }
        let name: String
        switch provider {
        case .applePCC: name = "Private Cloud Compute"
        case .mlx: name = LocalLLM.displayName(model)
        default: name = "Apple Intelligence"
        }
        guard let error = error as? LanguageModelError else {
            return LLMError.apple("\(name) couldn't finish: \(error.localizedDescription)")
        }
        switch error {
        case .contextSizeExceeded:
            return LLMError.contextExceeded
        case .guardrailViolation, .refusal:
            return LLMError.apple("\(name) wouldn't write about this meeting (its safety filter was triggered). Try another model in Settings › AI.")
        case .unsupportedLanguageOrLocale:
            return LLMError.apple("\(name) doesn't support this meeting's language yet. Try another model in Settings › AI.")
        case .rateLimited:
            return LLMError.apple("\(name) has hit its usage limit for now. Try again later, or pick another model in Settings › AI.")
        default:
            return LLMError.apple("\(name) couldn't finish: \(error.localizedDescription)")
        }
    }

    /// Apple sessions take one prompt, so earlier chat turns are inlined.
    private static func flatten(_ messages: [LLMMessage]) -> String {
        guard messages.count > 1, let last = messages.last else { return messages.first?.content ?? "" }
        let earlier = messages.dropLast().map { "\($0.role == "user" ? "User" : "Assistant"): \($0.content)" }
        return "Conversation so far:\n\n" + earlier.joined(separator: "\n\n") + "\n\nNew question: " + last.content
    }

    // MARK: HTTP

    private func httpStream(system: String, messages: [LLMMessage], maxTokens: Int) -> AsyncThrowingStream<String, Error> {
        let request: URLRequest
        do {
            request = try makeRequest(system: system, messages: messages, maxTokens: maxTokens)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let provider = self.provider

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status != 200 {
                        var body = ""
                        for try await line in bytes.lines {
                            body += line
                            if body.count > 4000 { break }
                        }
                        if Self.isContextError(status: status, body: body) { throw LLMError.contextExceeded }
                        throw LLMError.http(status, body)
                    }
                    for try await line in bytes.lines {
                        var payload = Substring(line)
                        if provider != .ollama {
                            guard line.hasPrefix("data:") else { continue }
                            payload = line.dropFirst(5)
                        }
                        let trimmed = payload.trimmingCharacters(in: .whitespaces)
                        if trimmed == "[DONE]" { break }
                        guard let data = trimmed.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        if obj["error"] != nil {
                            let body = String(data: data, encoding: .utf8) ?? ""
                            throw LLMError.http(status, body)
                        }
                        if let text = Self.delta(from: obj, provider: provider), !text.isEmpty {
                            continuation.yield(text)
                        }
                        if provider == .ollama, obj["done"] as? Bool == true { break }
                    }
                    continuation.finish()
                } catch let error as LLMError {
                    continuation.finish(throwing: error)
                } catch {
                    if provider == .ollama || provider == .openai, (error as? URLError) != nil {
                        continuation.finish(throwing: LLMError.http(0, "Is the server running at \(request.url?.host ?? "")? (\(error.localizedDescription))"))
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Anthropic: 400 "prompt is too long" (or 413 for a huge request).
    /// OpenAI: "context_length_exceeded". LM Studio / llama.cpp: "context length".
    private static func isContextError(status: Int, body: String) -> Bool {
        guard status == 400 || status == 413 else { return false }
        let text = body.lowercased()
        return ["prompt is too long", "context_length_exceeded", "context length", "context window",
                "request_too_large", "too many tokens"].contains { text.contains($0) }
    }

    private static func delta(from obj: [String: Any], provider: Provider) -> String? {
        switch provider {
        case .anthropic:
            guard obj["type"] as? String == "content_block_delta",
                  let delta = obj["delta"] as? [String: Any],
                  delta["type"] as? String == "text_delta" else { return nil }
            return delta["text"] as? String
        case .ollama:
            return (obj["message"] as? [String: Any])?["content"] as? String
        case .openai:
            guard let choices = obj["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else { return nil }
            return delta["content"] as? String
        case .apple, .applePCC, .mlx:
            return nil
        }
    }

    private func makeRequest(system: String, messages: [LLMMessage], maxTokens: Int) throws -> URLRequest {
        let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        let path: String
        switch provider {
        case .anthropic: path = "/messages"
        case .ollama: path = "/api/chat"
        default: path = "/chat/completions"
        }
        guard let url = URL(string: base + path) else { throw LLMError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 900
        request.setValue("application/json", forHTTPHeaderField: "content-type")

        let chat = messages.map { ["role": $0.role, "content": $0.content] }
        var body: [String: Any] = ["model": model, "stream": true]
        switch provider {
        case .anthropic:
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body["max_tokens"] = maxTokens
            body["system"] = system
            body["messages"] = chat
        case .ollama:
            body["messages"] = [["role": "system", "content": system]] + chat
            body["options"] = ["num_ctx": localContext, "num_predict": maxTokens]
        default:
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            body["max_tokens"] = maxTokens
            body["messages"] = [["role": "system", "content": system]] + chat
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}

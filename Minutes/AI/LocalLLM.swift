import Foundation
import FoundationModels
import HuggingFace
import MLXFoundationModels
import MLXLLM
import MLXLMCommon
import Tokenizers

/// Open-weight models that write notes on this Mac through MLX. They're
/// downloaded from Hugging Face into Minutes' own folder and run through the
/// same `LanguageModelSession` code as Apple's model (`MLXLanguageModel`
/// conforms to FoundationModels' `LanguageModel`).
///
/// MLX imports stay in this file: MLXLMCommon has its own `LanguageModel`
/// and `Tokenizer` types that would clash with FoundationModels elsewhere.
enum LocalLLM {
    struct Entry: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let detail: String
        let bytes: Int64
        var extraEOSTokens: Set<String> = []
    }

    /// Suggested models. Any other MLX model on Hugging Face with a supported
    /// architecture works too.
    static let catalog: [Entry] = [
        Entry(id: "mlx-community/Qwen3.5-4B-4bit", name: "Qwen 3.5 4B",
              detail: "Quick, with good notes. A good first pick.",
              bytes: 3_060_000_000, extraEOSTokens: ["<|im_end|>"]),
        Entry(id: "mlx-community/Qwen3.5-9B-4bit", name: "Qwen 3.5 9B",
              detail: "Better notes on long meetings. Wants 16 GB of memory or more.",
              bytes: 5_980_000_000, extraEOSTokens: ["<|im_end|>"]),
        Entry(id: "mlx-community/gemma-4-e4b-it-4bit", name: "Gemma 4 E4B",
              detail: "Google's open model. Strong in many languages.",
              bytes: 5_180_000_000, extraEOSTokens: ["<turn|>"]),
        Entry(id: "mlx-community/Llama-3.2-3B-Instruct-4bit", name: "Llama 3.2 3B",
              detail: "Smallest and quickest, with simpler notes.",
              bytes: 1_820_000_000, extraEOSTokens: ["<|eot_id|>"]),
    ]

    static func entry(_ id: String) -> Entry? { catalog.first { $0.id == id } }
    static func displayName(_ id: String) -> String {
        entry(id)?.name ?? (id.split(separator: "/").last.map(String.init) ?? id)
    }

    // MARK: Storage

    /// Hugging Face cache layout (`models--org--name/…`), kept apart from the
    /// shared `~/.cache/huggingface` so removing a model here can't break
    /// another tool.
    static let root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Minutes/Models/MLX", isDirectory: true)
    private static let cache = HubCache(cacheDirectory: root)
    /// Written once a download has finished; holds the model id.
    private static let marker = ".minutes-complete"
    private static let patterns = ["*.safetensors", "*.json", "*.jinja"]

    private static func repoID(_ id: String) -> Repo.ID? { Repo.ID(rawValue: id.trimmed) }

    private static func repoDirectory(_ repo: Repo.ID) -> URL {
        cache.repoDirectory(repo: repo, kind: .model)
    }

    /// The downloaded weights, or nil if the model isn't fully downloaded.
    static func directory(for id: String) -> URL? {
        guard let repo = repoID(id),
              FileManager.default.fileExists(atPath: repoDirectory(repo).appendingPathComponent(marker).path),
              let commit = cache.resolveRevision(repo: repo, kind: .model, ref: "main"),
              let snapshot = try? cache.snapshotPath(repo: repo, kind: .model, commitHash: commit),
              FileManager.default.fileExists(atPath: snapshot.appendingPathComponent("config.json").path)
        else { return nil }
        return snapshot
    }

    static func isInstalled(_ id: String) -> Bool { directory(for: id) != nil }

    struct Installed: Identifiable, Hashable {
        let id: String
        let bytes: Int64
    }

    static func installed() -> [Installed] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return dirs.compactMap { dir -> Installed? in
            guard dir.lastPathComponent.hasPrefix("models--"),
                  let data = fm.contents(atPath: dir.appendingPathComponent(marker).path),
                  let id = String(data: data, encoding: .utf8)?.trimmed, !id.isEmpty,
                  isInstalled(id) else { return nil }
            return Installed(id: id, bytes: fm.allocatedSize(of: dir))
        }
        .sorted { $0.id < $1.id }
    }

    /// Downloads a model's weights, tokenizer and chat template.
    static func download(_ id: String, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        guard let repo = repoID(id), id.contains("/") else {
            throw LLMError.notConfigured("“\(id)” isn't a Hugging Face model name. Use the form mlx-community/Qwen3.5-4B-4bit.")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let client = HubClient(cache: cache)
        let snapshot = try await client.downloadSnapshot(
            of: repo, kind: .model, revision: "main", matching: patterns,
            progressHandler: { p in progress(p.fractionCompleted) })
        let files = (try? FileManager.default.contentsOfDirectory(atPath: snapshot.path)) ?? []
        guard files.contains("config.json"), files.contains(where: { $0.hasSuffix(".safetensors") }) else {
            try? FileManager.default.removeItem(at: repoDirectory(repo))
            throw LLMError.notConfigured("“\(id)” isn't an MLX model (it has no MLX weights). Look for one from mlx-community.")
        }
        try Data(id.trimmed.utf8).write(to: repoDirectory(repo).appendingPathComponent(marker))
    }

    /// Deletes a model's files. `unload` also frees any model in memory;
    /// a cancelled download was never loaded, so it skips that.
    static func remove(_ id: String, unload: Bool = true) async {
        guard let repo = repoID(id) else { return }
        if unload { await MLXLanguageModel.evictAll() }
        try? FileManager.default.removeItem(at: repoDirectory(repo))
    }

    // MARK: Running

    /// A FoundationModels language model backed by the downloaded weights.
    /// Loading happens on first use and is cached until `MLXUsage` evicts it.
    /// - Parameter reasoning: for models that always think (DeepSeek-R1
    ///   style), which MLX refuses to run with reasoning off. Their thinking
    ///   then goes to the reasoning channel, not the notes.
    static func languageModel(id: String, reasoning: Bool = false) throws -> MLXLanguageModel {
        guard let directory = directory(for: id) else {
            throw LLMError.notConfigured("\(displayName(id)) isn't downloaded. Get it in Settings › Models.")
        }
        let configuration = ModelConfiguration(directory: directory, extraEOSTokens: entry(id)?.extraEOSTokens ?? [])
        // Without `.reasoning`, models that can think (Qwen) are told not to,
        // which keeps <think> blocks out of the notes and is much faster.
        return MLXLanguageModel(
            configuration: configuration,
            capabilities: reasoning ? [.reasoning] : [],
            weightsLocation: { _ in directory },
            load: { configuration, progress in
                try await LLMModelFactory.shared.loadContainer(
                    from: LocalOnlyDownloader(), using: TransformersTokenizerLoader(),
                    configuration: configuration, progress: progress)
            })
    }
}

/// Keeps a local model in memory while it's in use and for a few minutes
/// after, so a follow-up question doesn't reload it, then frees the memory.
@MainActor
enum MLXUsage {
    private static var active = 0
    private static var idle: Task<Void, Never>?
    /// The model held in memory because "Keep it loaded" is on.
    private(set) static var held: String?

    static func begin() {
        active += 1
        idle?.cancel()
    }

    static func end() {
        active = max(0, active - 1)
        touch()
    }

    /// Restarts the idle countdown (also used when warming a model up).
    /// Nothing is unloaded while a model is being kept loaded.
    static func touch() {
        guard active == 0 else { return }
        idle?.cancel()
        guard held == nil else { return }
        idle = Task {
            try? await Task.sleep(for: .seconds(idleSeconds))
            guard !Task.isCancelled, active == 0 else { return }
            await MLXLanguageModel.evictAll()
        }
    }

    /// Five minutes, or half an hour while dictation polishes with it, so
    /// dictating now and then doesn't reload the model each time.
    private static var idleSeconds: Double {
        let settings = AppSettings.current
        return settings.dictationEnabled && settings.dictationStyle == .polish ? 1800 : 300
    }

    /// Follows "Keep it loaded" (Settings › AI): the chosen downloaded model
    /// is loaded right away and never unloaded. Switching models swaps which
    /// one is held; turning it off goes back to unloading when idle.
    /// Called at launch and whenever settings change.
    static func applyKeepLoaded() {
        let settings = AppSettings.current
        let wanted = settings.keepModelLoaded && settings.providerKind == .mlx && LocalLLM.isInstalled(settings.mlxModel)
            ? settings.mlxModel : nil
        guard wanted != held else { return }
        let previous = held
        held = wanted
        if let previous, let model = try? LocalLLM.languageModel(id: previous) {
            Task { await model.evict() }
        }
        if wanted != nil {
            idle?.cancel()
            (try? LLMClient(settings: settings))?.prewarm()
        } else {
            touch()
        }
    }
}

// MARK: - Bridges

/// Models load from disk only; downloads go through `LocalLLM.download`.
private struct LocalOnlyDownloader: MLXLMCommon.Downloader {
    func download(id: String, revision: String?, matching patterns: [String], useLatest: Bool,
                  progressHandler: @Sendable @escaping (Progress) -> Void) async throws -> URL {
        throw LLMError.notConfigured("This model isn't downloaded. Get it in Settings › Models.")
    }
}

private struct TransformersTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerBridge(upstream: try await AutoTokenizer.from(modelFolder: directory))
    }
}

/// swift-transformers' tokenizer as MLX's `Tokenizer`.
private struct TokenizerBridge: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}

import Foundation

/// Live lists of popular models on Hugging Face: MLX models that can write
/// notes on this Mac, and download counts for the speech models.
enum HubCatalog {
    struct Model: Identifiable, Hashable, Sendable {
        let id: String
        /// Downloads in the last 30 days.
        let downloads: Int
        let bytes: Int64
        let modelType: String

        var name: String { id.split(separator: "/").last.map(String.init) ?? id }
    }

    /// Architectures MLXLLM 3.33 can load (LLMModelFactory's registry, which
    /// isn't public). Update when bumping mlx-swift-lm.
    static let supportedTypes: Set<String> = [
        "acereason", "afmoe", "apertus", "baichuan_m1", "bailing_moe", "bitnet", "cohere", "deepseek_v2", "deepseek_v3",
        "ernie4_5", "exaone4", "falcon_h1", "gemma", "gemma2", "gemma3", "gemma3_text", "gemma3n", "gemma4", "gemma4_text",
        "gemma4_unified", "glm4", "glm4_moe", "glm4_moe_lite", "gpt_oss", "granite", "granitemoehybrid", "helium",
        "hunyuan_v1_dense", "internlm2", "jamba", "lfm2", "lfm2_moe", "lfm3", "llama", "mamba2", "mellum", "mimo",
        "mimo_v2_flash", "minicpm", "minimax", "mistral", "mistral3", "mixtral", "nanbeige", "nanochat", "nemotron_h",
        "olmo2", "olmo3", "olmoe", "openelm", "phi", "phi3", "phimoe", "qwen2", "qwen3", "qwen3_5", "qwen3_5_moe",
        "qwen3_5_text", "qwen3_8", "qwen3_8_moe", "qwen3_8_text", "qwen3_moe", "qwen3_next", "smollm3", "starcoder2",
    ]

    /// Names that mark a model that isn't for writing notes.
    private static let unsuitable = ["coder", "embedding", "rerank", "guard", "-base", "base-", "vl-", "-vl", "vision",
                                     "ocr", "math", "uncensored", "abliterated", "draft", "-mtp", "diffusion", "translate",
                                     "-mt-", "-bf16", "-fp16", "-f16"]

    /// The most downloaded MLX text models this month that this Mac can run:
    /// a supported architecture, quantized, not tiny, and within about 60%
    /// of memory. One per model (the most downloaded quantization).
    static func popularMLX(limit: Int = 10, memory: UInt64 = ProcessInfo.processInfo.physicalMemory) async throws -> [Model] {
        var components = URLComponents(string: "https://huggingface.co/api/models")!
        components.queryItems = [
            URLQueryItem(name: "author", value: "mlx-community"),
            URLQueryItem(name: "pipeline_tag", value: "text-generation"),
            URLQueryItem(name: "sort", value: "downloads"),
            URLQueryItem(name: "direction", value: "-1"),
            URLQueryItem(name: "limit", value: "120"),
            URLQueryItem(name: "expand[]", value: "downloads"),
            URLQueryItem(name: "expand[]", value: "config"),
            URLQueryItem(name: "expand[]", value: "tags"),
        ]
        let list = try await json(components.url!) as? [[String: Any]] ?? []

        var seen = Set<String>()
        var candidates: [(id: String, downloads: Int, type: String)] = []
        for item in list {
            guard let id = item["id"] as? String,
                  let type = (item["config"] as? [String: Any])?["model_type"] as? String,
                  supportedTypes.contains(type) else { continue }
            let lower = id.lowercased()
            let tags = item["tags"] as? [String] ?? []
            let quantized = tags.contains { $0.hasSuffix("-bit") }
                || ["bit", "mxfp", "qat", "-q4", "-q8"].contains { lower.contains($0) }
            guard quantized, !unsuitable.contains(where: { lower.contains($0) }) else { continue }
            let family = baseName(lower)
            guard seen.insert(family).inserted else { continue }
            candidates.append((id, item["downloads"] as? Int ?? 0, type))
            if candidates.count >= limit * 3 { break }
        }

        // Sizes need one request per model.
        let sizes = await withTaskGroup(of: (String, Int64?).self) { group in
            for candidate in candidates {
                group.addTask { (candidate.id, try? await size(of: candidate.id)) }
            }
            var out: [String: Int64] = [:]
            for await (id, bytes) in group { out[id] = bytes }
            return out
        }
        let budget = Int64(Double(memory) * 0.6)
        return candidates.compactMap { candidate -> Model? in
            guard let bytes = sizes[candidate.id] ?? nil, bytes >= 600_000_000, bytes <= budget else { return nil }
            return Model(id: candidate.id, downloads: candidate.downloads, bytes: bytes, modelType: candidate.type)
        }
        .prefix(limit)
        .map { $0 }
    }

    /// "qwen3-4b-instruct-2507-4bit" → "qwen3-4b-instruct-2507", to keep one
    /// quantization per model.
    static func baseName(_ id: String) -> String {
        let name = id.split(separator: "/").last.map(String.init) ?? id
        return name.replacingOccurrences(of: #"[-_.](\d+bit|mxfp\d|q\d|dwq|qat|optiq|mlx).*$"#, with: "",
                                         options: [.regularExpression, .caseInsensitive])
    }

    /// Bytes of the files an MLX download takes.
    static func size(of id: String) async throws -> Int64 {
        let url = URL(string: "https://huggingface.co/api/models/\(id)?blobs=true")!
        let info = try await json(url) as? [String: Any]
        let files = info?["siblings"] as? [[String: Any]] ?? []
        return files.reduce(Int64(0)) { total, file in
            guard let name = file["rfilename"] as? String,
                  name.hasSuffix(".safetensors") || name.hasSuffix(".json") || name.hasSuffix(".jinja") else { return total }
            return total + ((file["size"] as? NSNumber)?.int64Value ?? 0)
        }
    }

    /// 30-day download counts for repositories, by id. Missing ones failed.
    static func downloads(of repos: [String]) async -> [String: Int] {
        await withTaskGroup(of: (String, Int?).self) { group in
            for repo in Set(repos) {
                group.addTask {
                    let url = URL(string: "https://huggingface.co/api/models/\(repo)?expand[]=downloads")!
                    let info = try? await json(url) as? [String: Any]
                    return (repo, info?["downloads"] as? Int)
                }
            }
            var out: [String: Int] = [:]
            for await (repo, count) in group { if let count { out[repo] = count } }
            return out
        }
    }

    private static func json(_ url: URL) async throws -> Any {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMError.http(http.statusCode, "Hugging Face didn't answer (\(http.statusCode)).")
        }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// "258K", "1.2M".
    static func count(_ n: Int) -> String {
        n.formatted(.number.notation(.compactName))
    }
}

import Foundation
import AppKit
import Speech
import Observation

/// Downloads and manages models: Apple's on-device speech models (per
/// language), Parakeet speech models, open note-writing models run with MLX,
/// and local LLMs pulled through Ollama.
@MainActor @Observable
final class ModelManager {
    // MARK: Note models (MLX)

    var mlxInstalled: [LocalLLM.Installed] = []
    var mlxDownloads: [String: Double] = [:]
    var mlxError: String?
    @ObservationIgnored private var mlxTasks: [String: Task<Void, Never>] = [:]

    func refreshMLX() {
        mlxInstalled = LocalLLM.installed()
    }

    func downloadMLX(_ rawID: String) {
        let id = rawID.trimmed
        guard !id.isEmpty, mlxDownloads[id] == nil else { return }
        mlxError = nil
        mlxDownloads[id] = 0
        mlxTasks[id] = Task { [weak self] in
            do {
                try await LocalLLM.download(id) { fraction in
                    if self?.mlxDownloads[id] != nil { self?.mlxDownloads[id] = fraction }
                }
                if AppSettings.current.mlxModel.isEmpty {
                    UserDefaults.standard.set(id, forKey: AppSettings.Key.mlxModel)
                }
            } catch {
                if Task.isCancelled {
                    await LocalLLM.remove(id, unload: false)
                } else {
                    self?.mlxError = "Couldn't download \(LocalLLM.displayName(id)): \(error.localizedDescription)"
                }
            }
            self?.mlxDownloads[id] = nil
            self?.mlxTasks[id] = nil
            self?.refreshMLX()
        }
    }

    func cancelMLX(_ id: String) {
        mlxTasks[id]?.cancel()
        mlxDownloads[id] = nil
    }

    func removeMLX(_ id: String) async {
        await LocalLLM.remove(id)
        if AppSettings.current.mlxModel == id {
            UserDefaults.standard.set(mlxInstalled.first { $0.id != id }?.id ?? "", forKey: AppSettings.Key.mlxModel)
        }
        refreshMLX()
    }

    // MARK: Speech models (Parakeet)

    var parakeetSizes: [ParakeetModel: Int64] = [:]
    var parakeetDownloads: [ParakeetModel: Double] = [:]
    var parakeetError: String?
    @ObservationIgnored private var parakeetTasks: [ParakeetModel: Task<Void, Never>] = [:]

    func isInstalled(_ model: ParakeetModel) -> Bool { parakeetSizes[model] != nil }

    func refreshParakeet() {
        var sizes: [ParakeetModel: Int64] = [:]
        for model in ParakeetModel.allCases where Parakeet.isInstalled(model) {
            sizes[model] = Parakeet.diskSize(model)
        }
        parakeetSizes = sizes
    }

    func downloadParakeet(_ model: ParakeetModel) {
        guard parakeetDownloads[model] == nil else { return }
        parakeetError = nil
        parakeetDownloads[model] = 0
        parakeetTasks[model] = Task { [weak self] in
            do {
                try await Parakeet.download(model) { fraction in
                    if self?.parakeetDownloads[model] != nil { self?.parakeetDownloads[model] = fraction }
                }
            } catch {
                if !Task.isCancelled {
                    self?.parakeetError = "Couldn't download \(model.name): \(error.localizedDescription)"
                }
            }
            self?.parakeetDownloads[model] = nil
            self?.parakeetTasks[model] = nil
            self?.refreshParakeet()
        }
    }

    func cancelParakeet(_ model: ParakeetModel) {
        parakeetTasks[model]?.cancel()
        parakeetDownloads[model] = nil
    }

    // MARK: Popular on Hugging Face

    var popularMLX: [HubCatalog.Model] = []
    var popularMLXError: String?
    var loadingPopularMLX = false
    /// 30-day downloads per speech model, for ranking.
    var speechPopularity: [ParakeetModel: Int] = [:]

    func loadPopularMLX() async {
        guard !loadingPopularMLX else { return }
        loadingPopularMLX = true
        popularMLXError = nil
        defer { loadingPopularMLX = false }
        do {
            popularMLX = try await HubCatalog.popularMLX()
        } catch {
            popularMLXError = "Couldn't reach Hugging Face. \(error.localizedDescription)"
        }
    }

    func loadSpeechPopularity() async {
        guard speechPopularity.isEmpty else { return }
        let counts = await HubCatalog.downloads(of: ParakeetModel.allCases.map(\.repo))
        var ranked: [ParakeetModel: Int] = [:]
        for model in ParakeetModel.allCases { ranked[model] = counts[model.repo] }
        speechPopularity = ranked
    }

    /// Speech models, most downloaded first (in catalog order until counts arrive).
    var rankedSpeechModels: [ParakeetModel] {
        let order = Dictionary(uniqueKeysWithValues: ParakeetModel.allCases.enumerated().map { ($1, $0) })
        return ParakeetModel.allCases.sorted {
            let a = speechPopularity[$0] ?? -1, b = speechPopularity[$1] ?? -1
            return a != b ? a > b : order[$0]! < order[$1]!
        }
    }

    // MARK: Speaker model

    var speakerModelSize: Int64?
    var speakerDownload: Double?
    var speakerError: String?
    @ObservationIgnored private var speakerTask: Task<Void, Never>?

    func refreshSpeakers() {
        speakerModelSize = SpeakerSeparation.isInstalled ? SpeakerSeparation.diskSize : nil
    }

    func downloadSpeakers() {
        guard speakerDownload == nil, !SpeakerSeparation.isInstalled else { return }
        speakerError = nil
        speakerDownload = 0
        speakerTask = Task { [weak self] in
            do {
                try await SpeakerSeparation.download { fraction in
                    if self?.speakerDownload != nil { self?.speakerDownload = fraction }
                }
            } catch {
                if !Task.isCancelled { self?.speakerError = "Couldn't download the speaker model: \(error.localizedDescription)" }
            }
            self?.speakerDownload = nil
            self?.speakerTask = nil
            self?.refreshSpeakers()
        }
    }

    func cancelSpeakers() {
        speakerTask?.cancel()
        speakerDownload = nil
    }

    func removeSpeakers() {
        SpeakerSeparation.remove()
        UserDefaults.standard.set(false, forKey: AppSettings.Key.separateSpeakers)
        refreshSpeakers()
    }

    func removeParakeet(_ model: ParakeetModel) async {
        await Parakeet.remove(model)
        if AppSettings.current.speechEngine == model.rawValue {
            UserDefaults.standard.set(SpeechEngine.apple.setting, forKey: AppSettings.Key.speechEngine)
        }
        refreshParakeet()
    }

    // MARK: Apple speech languages

    struct SpeechLanguage: Identifiable, Hashable {
        let id: String
        let name: String
        var installed: Bool
        var reserved: Bool
    }

    var languages: [SpeechLanguage] = []
    var speechDownloads: [String: Double] = [:]
    var speechError: String?

    func refreshSpeech() async {
        let supported = await SpeechTranscriber.supportedLocales
        let installed = Set(await SpeechTranscriber.installedLocales.map(\.identifier))
        let reserved = Set(await AssetInventory.reservedLocales.map(\.identifier))
        languages = supported
            .map { locale in
                SpeechLanguage(id: locale.identifier,
                               name: Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier,
                               installed: installed.contains(locale.identifier),
                               reserved: reserved.contains(locale.identifier))
            }
            .sorted { ($0.installed ? 0 : 1, $0.name) < ($1.installed ? 0 : 1, $1.name) }
    }

    func downloadSpeech(_ id: String) async {
        guard speechDownloads[id] == nil else { return }
        speechError = nil
        speechDownloads[id] = 0
        defer { speechDownloads[id] = nil }
        let locale = Locale(identifier: id)
        do {
            do {
                _ = try await AssetInventory.reserve(locale: locale)
            } catch {
                let max = AssetInventory.maximumReservedLocales
                throw LLMError.apple("Your Mac can keep up to \(max) transcription languages for apps at once. Remove one first.")
            }
            try await SpeechModel.ensureInstalled([SpeechModel.makeTranscriber(locale: locale)]) { [weak self] fraction in
                Task { @MainActor in
                    if self?.speechDownloads[id] != nil { self?.speechDownloads[id] = fraction }
                }
            }
        } catch {
            let name = Locale.current.localizedString(forIdentifier: id) ?? id
            speechError = "Couldn't download \(name): \(error.localizedDescription)"
        }
        await refreshSpeech()
    }

    func removeSpeech(_ id: String) async {
        _ = await AssetInventory.release(reservedLocale: Locale(identifier: id))
        await refreshSpeech()
    }

    // MARK: Ollama

    struct LocalModel: Identifiable, Hashable {
        var id: String { name }
        let name: String
        let size: Int64
    }

    struct PullProgress: Equatable {
        var status: String
        var fraction: Double?
    }

    struct Suggestion: Identifiable {
        var id: String { name }
        let name: String
        let detail: String
    }

    static let suggestions: [Suggestion] = [
        Suggestion(name: "llama3.2:3b", detail: "Fast and light · about 2 GB"),
        Suggestion(name: "qwen3:8b", detail: "Good all-rounder for summaries · about 5 GB"),
        Suggestion(name: "gemma3:12b", detail: "Higher quality, needs more memory · about 8 GB"),
        Suggestion(name: "gpt-oss:20b", detail: "OpenAI's open-weight model · about 14 GB"),
    ]

    var ollamaRunning: Bool?
    var localModels: [LocalModel] = []
    var pulls: [String: PullProgress] = [:]
    var ollamaError: String?
    @ObservationIgnored private var pullTasks: [String: Task<Void, Never>] = [:]

    private var ollamaBase: String {
        let base = AppSettings.current.ollamaBaseURL
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    func refreshOllama() async {
        guard let url = URL(string: ollamaBase + "/api/tags") else {
            ollamaRunning = false
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let models = obj?["models"] as? [[String: Any]] ?? []
            localModels = models.compactMap { m in
                guard let name = m["name"] as? String else { return nil }
                return LocalModel(name: name, size: (m["size"] as? NSNumber)?.int64Value ?? 0)
            }
            .sorted { $0.name < $1.name }
            ollamaRunning = true
        } catch {
            ollamaRunning = false
            localModels = []
        }
    }

    func startPull(_ rawName: String) {
        let name = rawName.trimmed
        guard !name.isEmpty, pulls[name] == nil else { return }
        ollamaError = nil
        pulls[name] = PullProgress(status: "Starting…", fraction: nil)
        pullTasks[name] = Task { [weak self] in
            await self?.pull(name)
        }
    }

    func cancelPull(_ name: String) {
        pullTasks[name]?.cancel()
        pullTasks[name] = nil
        pulls[name] = nil
    }

    private func pull(_ name: String) async {
        defer {
            pulls[name] = nil
            pullTasks[name] = nil
        }
        do {
            guard let url = URL(string: ollamaBase + "/api/pull") else { throw LLMError.invalidURL }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 3600
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["model": name, "stream": true])
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 {
                var body = ""
                for try await line in bytes.lines { body += line }
                throw LLMError.http(status, body)
            }
            for try await line in bytes.lines {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let message = obj["error"] as? String {
                    throw LLMError.apple(message)
                }
                let state = obj["status"] as? String ?? ""
                var fraction: Double?
                if let total = (obj["total"] as? NSNumber)?.doubleValue, total > 0,
                   let completed = (obj["completed"] as? NSNumber)?.doubleValue {
                    fraction = completed / total
                }
                if pulls[name] != nil {
                    pulls[name] = PullProgress(status: Self.describe(state), fraction: fraction)
                }
            }
            await refreshOllama()
            if AppSettings.current.ollamaModel.isEmpty {
                UserDefaults.standard.set(name, forKey: AppSettings.Key.ollamaModel)
            }
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            ollamaError = "Couldn't download \(name): \(error.localizedDescription)"
        }
    }

    func deleteLocal(_ name: String) async {
        guard let url = URL(string: ollamaBase + "/api/delete") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": name])
        _ = try? await URLSession.shared.data(for: request)
        if AppSettings.current.ollamaModel == name {
            UserDefaults.standard.set("", forKey: AppSettings.Key.ollamaModel)
        }
        await refreshOllama()
    }

    func openOllama() {
        let app = URL(fileURLWithPath: "/Applications/Ollama.app")
        if FileManager.default.fileExists(atPath: app.path) {
            NSWorkspace.shared.open(app)
            Task {
                try? await Task.sleep(for: .seconds(3))
                await refreshOllama()
            }
        } else if let url = URL(string: "https://ollama.com/download") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func describe(_ status: String) -> String {
        if status == "success" { return "Done" }
        if status.hasPrefix("pulling manifest") { return "Preparing…" }
        if status.hasPrefix("pulling") { return "Downloading…" }
        if status.hasPrefix("verifying") { return "Verifying…" }
        if status.hasPrefix("writing") { return "Finishing…" }
        return status.isEmpty ? "Working…" : status.capitalized
    }
}

import Foundation
import AVFoundation
import FluidAudio

/// Open-weight speech models from the Parakeet family (NVIDIA's, and
/// retrainings of it), converted to Core ML and run by FluidAudio. They all
/// share one API, so any of them can transcribe a meeting.
enum ParakeetModel: String, CaseIterable, Identifiable, Sendable {
    case ultra = "parakeet-ultra"
    case v3 = "parakeet-v3"
    case english = "parakeet-v2"
    case redux = "parakeet-redux"
    case phonon2 = "phonon-2"
    case phonon25 = "phonon-2.5"
    case bark3 = "bark-3"
    case bark3Clean = "bark-3-clean"
    case small = "parakeet-110m"
    case japanese = "parakeet-ja"

    var id: String { rawValue }

    var version: AsrModelVersion {
        switch self {
        case .ultra: return .ultra
        case .v3: return .v3
        case .english: return .v2
        case .redux: return .redux
        case .phonon2: return .phonon2
        case .phonon25: return .phonon25
        case .bark3: return .bark3
        case .bark3Clean: return .bark3Clean
        case .small: return .tdtCtc110m
        case .japanese: return .tdtJa
        }
    }

    var name: String {
        switch self {
        case .ultra: return "Parakeet Ultra"
        case .v3: return "Parakeet v3"
        case .english: return "Parakeet English"
        case .redux: return "Parakeet Redux"
        case .phonon2: return "Phonon-2"
        case .phonon25: return "Phonon-2.5"
        case .bark3: return "Bark 3.0"
        case .bark3Clean: return "Bark 3.0 Clean"
        case .small: return "Parakeet 110M"
        case .japanese: return "Parakeet Japanese"
        }
    }

    var detail: String {
        switch self {
        case .ultra: return "25 European languages, detected automatically. The most accurate."
        case .v3: return "25 European languages. The original multilingual Parakeet."
        case .english: return "English only. Slightly better at rare words."
        case .redux: return "25 European languages in the smallest download."
        case .phonon2: return "English only, with the quickest encoder."
        case .phonon25: return "25 languages. Runs on the graphics chip."
        case .bark3: return "English, word for word."
        case .bark3Clean: return "English, tidied up: drops fillers, false starts and repeats."
        case .small: return "English only. Tiny and very fast; a little less accurate."
        case .japanese: return "Japanese only."
        }
    }

    /// What it listens for, for the General settings.
    var languages: String {
        switch self {
        case .ultra, .v3, .redux, .phonon25: return "Detected automatically"
        case .japanese: return "Japanese"
        default: return "English"
        }
    }

    /// Where the model lives on Hugging Face, for its download count.
    var repo: String {
        switch self {
        case .ultra: return "FluidInference/parakeet-ultra-coreml"
        case .v3: return "FluidInference/parakeet-tdt-0.6b-v3-coreml"
        case .english: return "FluidInference/parakeet-tdt-0.6b-v2-coreml"
        case .redux: return "FluidInference/parakeet-redux-coreml"
        case .phonon2: return "FluidInference/phonon-2-coreml"
        case .phonon25: return "Muesli-HQ/phonon-2.5-coreml"
        case .bark3, .bark3Clean: return "FluidInference/bark-3.0-coreml"
        case .small: return "FluidInference/parakeet-tdt-ctc-110m-coreml"
        case .japanese: return "FluidInference/parakeet-0.6b-ja-coreml"
        }
    }

    /// Approximate download size, for progress.
    var bytes: Int64 {
        switch self {
        case .ultra: return 633_000_000
        case .v3: return 480_000_000
        case .english: return 463_000_000
        case .redux: return 220_000_000
        case .phonon2: return 378_000_000
        case .phonon25: return 290_000_000
        case .bark3: return 436_000_000
        case .bark3Clean: return 447_000_000
        case .small: return 327_000_000
        case .japanese: return 625_000_000
        }
    }

    /// Extra folders FluidAudio fetches beside the model on first load: the
    /// 110M model's custom-vocabulary head (~100 MB).
    var companionFolders: [String] {
        self == .small ? ["parakeet-ctc-110m-coreml"] : []
    }
}

enum Parakeet {
    static let root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Minutes/Models/Parakeet", isDirectory: true)

    /// FluidAudio's folder name for the model, under Minutes' own root.
    static func directory(for model: ParakeetModel) -> URL {
        let folder = AsrModels.defaultCacheDirectory(for: model.version).lastPathComponent
        return root.appendingPathComponent(folder, isDirectory: true)
    }

    /// Where the files actually land. FluidAudio keeps some models in a
    /// nested folder (Bark: bark-3.0-coreml/bark-3.0) under the root.
    static func filesDirectory(for model: ParakeetModel) -> URL {
        let path = AsrModels.defaultCacheDirectory(for: model.version).path
        guard let range = path.range(of: "/FluidAudio/Models/") else { return directory(for: model) }
        return root.appendingPathComponent(String(path[range.upperBound...]), isDirectory: true)
    }

    static func isInstalled(_ model: ParakeetModel) -> Bool {
        AsrModels.modelsExist(at: directory(for: model), version: model.version)
    }

    static func diskSize(_ model: ParakeetModel) -> Int64 {
        ([filesDirectory(for: model)] + model.companionFolders.map { root.appendingPathComponent($0) })
            .reduce(0) { $0 + FileManager.default.allocatedSize(of: $1) }
    }

    /// Downloads and compiles the model. Progress is measured from the files
    /// on disk, since FluidAudio reports each file separately.
    static func download(_ model: ParakeetModel, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        let directory = directory(for: model)
        let files = filesDirectory(for: model)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let expected = Double(model.bytes)
        let poller = Task { @MainActor in
            while !Task.isCancelled {
                let size = Double(FileManager.default.allocatedSize(of: files))
                progress(min(0.99, size / expected))
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer { poller.cancel() }
        do {
            _ = try await AsrModels.download(to: directory, version: model.version)
        } catch {
            try? FileManager.default.removeItem(at: files)
            throw error
        }
    }

    static func remove(_ model: ParakeetModel) async {
        await ParakeetCache.shared.unload(model)
        try? FileManager.default.removeItem(at: filesDirectory(for: model))
        for folder in model.companionFolders {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(folder))
        }
    }

    /// The loaded model, shared by both streams of a recording.
    static func runtime(for model: ParakeetModel) async throws -> ParakeetRuntime {
        try await ParakeetCache.shared.runtime(for: model)
    }

    /// Frees the model's memory a while after the last use.
    static func releaseSoon() {
        Task { await ParakeetCache.shared.releaseSoon() }
    }

    /// Transcribes a whole file, one line per utterance.
    static func transcribeFile(url: URL, runtime: ParakeetRuntime) async throws -> [TranscriptSegment] {
        defer { releaseSoon() }
        let file = try AVAudioFile(forReading: url)
        let resampler = MonoResampler(outputFormat: ParakeetBackend.audioFormat)
        let lines = LineCollector()
        let segmenter = UtteranceSegmenter(runtime: runtime, live: false) { text, start, end, isFinal, _ in
            if isFinal, !text.isEmpty { lines.items.append((text, start, end)) }
        }
        while file.framePosition < file.length {
            try Task.checkCancellation()
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { break }
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            guard let converted = resampler.convert(buffer) else { continue }
            await segmenter.push(converted.monoSamples)
        }
        await segmenter.flush()
        return lines.items.map { TranscriptSegment(speaker: .recording, start: $0.1, end: $0.2, text: $0.0) }
    }

    private final class LineCollector {
        var items: [(String, TimeInterval, TimeInterval)] = []
    }
}

// MARK: - Runtime

/// A loaded Parakeet model. `AsrManager` is an actor, so both streams can
/// share it; each utterance gets a fresh decoder state.
final class ParakeetRuntime: @unchecked Sendable {
    let model: ParakeetModel
    private let manager: AsrManager
    private let decoderLayers: Int

    private init(model: ParakeetModel, manager: AsrManager, decoderLayers: Int) {
        self.model = model
        self.manager = manager
        self.decoderLayers = decoderLayers
    }

    static func load(_ model: ParakeetModel) async throws -> ParakeetRuntime {
        guard Parakeet.isInstalled(model) else { throw TranscriptionError.modelMissing(model.name) }
        let models = try await AsrModels.load(from: Parakeet.directory(for: model), version: model.version)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        let layers = await manager.decoderLayerCount
        return ParakeetRuntime(model: model, manager: manager, decoderLayers: layers)
    }

    struct Words {
        let text: String
        /// Seconds from the start of the audio passed in.
        let start: TimeInterval?
        let end: TimeInterval?
        /// When each word was said, on the same clock.
        let words: [SpokenWord]
    }

    func transcribe(_ samples: [Float]) async throws -> Words {
        var audio = samples
        let minimum = Int(0.35 * ParakeetBackend.sampleRate)
        if audio.count < minimum { audio += [Float](repeating: 0, count: minimum - audio.count) }
        var state = TdtDecoderState.make(decoderLayers: decoderLayers)
        let result = try await manager.transcribe(audio, decoderState: &state)
        let timings = result.tokenTimings ?? []
        let words = buildWordTimings(from: timings).map { SpokenWord(text: $0.word, start: $0.startTime, end: $0.endTime) }
        return Words(text: result.text.trimmed, start: timings.first?.startTime, end: timings.last?.endTime, words: words)
    }
}

/// Keeps one model loaded and frees it ten minutes after the last use.
actor ParakeetCache {
    static let shared = ParakeetCache()

    private var loaded: ParakeetRuntime?
    private var loading: (model: ParakeetModel, task: Task<ParakeetRuntime, Error>)?
    private var release: Task<Void, Never>?

    func runtime(for model: ParakeetModel) async throws -> ParakeetRuntime {
        release?.cancel()
        release = nil
        if let loaded, loaded.model == model { return loaded }
        if let loading, loading.model == model { return try await loading.task.value }
        loaded = nil
        let task = Task { try await ParakeetRuntime.load(model) }
        loading = (model, task)
        do {
            let runtime = try await task.value
            if loading?.model == model { loading = nil }
            loaded = runtime
            return runtime
        } catch {
            if loading?.model == model { loading = nil }
            throw error
        }
    }

    func unload(_ model: ParakeetModel) {
        if loaded?.model == model { loaded = nil }
    }

    func releaseSoon() {
        release?.cancel()
        release = Task {
            try? await Task.sleep(for: .seconds(600))
            guard !Task.isCancelled else { return }
            self.dropLoaded()
        }
    }

    private func dropLoaded() {
        loaded = nil
    }
}

// MARK: - Live backend

/// Feeds a live stream to Parakeet. Audio arrives on audio threads and is
/// handed to one worker task that splits it into utterances.
final class ParakeetBackend: SpeechBackend, @unchecked Sendable {
    static let sampleRate: Double = 16_000
    static let audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!

    var format: AVAudioFormat { Self.audioFormat }

    private let runtime: ParakeetRuntime
    private let input: AsyncStream<[Float]>
    private let continuation: AsyncStream<[Float]>.Continuation
    private var worker: Task<Void, Never>?

    init(runtime: ParakeetRuntime) {
        self.runtime = runtime
        (input, continuation) = AsyncStream.makeStream(of: [Float].self, bufferingPolicy: .unbounded)
    }

    func start(onResult: @escaping @Sendable (String, TimeInterval, TimeInterval, Bool, [SpokenWord]) -> Void) async throws {
        let runtime = self.runtime
        let input = self.input
        worker = Task.detached(priority: .userInitiated) {
            let segmenter = UtteranceSegmenter(runtime: runtime, live: true, emit: onResult)
            for await samples in input {
                await segmenter.push(samples)
            }
            if !Task.isCancelled { await segmenter.flush() }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        continuation.yield(buffer.monoSamples)
    }

    func finish() async {
        continuation.finish()
        await worker?.value
        Parakeet.releaseSoon()
    }

    func cancel() async {
        worker?.cancel()
        continuation.finish()
        await worker?.value
        Parakeet.releaseSoon()
    }
}

// MARK: - Segmenting

/// Splits 16 kHz mono audio into utterances at pauses and transcribes each
/// one, so every line gets its own start and end time. While someone is
/// speaking, it re-transcribes the utterance so far about once a second for
/// the live preview. Used from one task at a time.
final class UtteranceSegmenter {
    typealias Emit = (_ text: String, _ start: TimeInterval, _ end: TimeInterval, _ isFinal: Bool, _ words: [SpokenWord]) -> Void

    private let runtime: ParakeetRuntime
    private let live: Bool
    private let emit: Emit
    private let rate = ParakeetBackend.sampleRate
    /// 20 ms analysis frames.
    private let frame = 320

    /// The current utterance, plus a little audio before it.
    private var buffer: [Float] = []
    /// Sample index of `buffer[0]` from the start of the stream.
    private var bufferStart = 0
    private var inSpeech = false
    private var silentRun = 0
    private var sinceUpdate = 0
    private var noiseFloor: Float = 0.002
    private var showingPreview = false

    init(runtime: ParakeetRuntime, live: Bool, emit: @escaping Emit) {
        self.runtime = runtime
        self.live = live
        self.emit = emit
    }

    private func samples(_ seconds: Double) -> Int { Int(seconds * rate) }

    func push(_ samples: [Float]) async {
        var index = 0
        while index < samples.count {
            let n = min(frame, samples.count - index)
            var energy: Float = 0
            for i in index..<(index + n) { energy += samples[i] * samples[i] }
            let rms = (energy / Float(n)).squareRoot()
            buffer.append(contentsOf: samples[index..<(index + n)])
            index += n

            // Background level: follows drops at once, rises slowly.
            noiseFloor = rms < noiseFloor ? rms : noiseFloor + (rms - noiseFloor) * 0.0005
            if rms > max(noiseFloor * 3, 0.004) {
                inSpeech = true
                silentRun = 0
            } else {
                silentRun += n
            }
            sinceUpdate += n

            if !inSpeech {
                // Keep a short lead-in so the first word isn't clipped.
                if buffer.count > self.samples(1.2) { drop(buffer.count - self.samples(0.3)) }
                continue
            }
            if silentRun >= self.samples(0.7) {
                await finalize(through: buffer.count - silentRun + self.samples(0.25), stillSpeaking: false)
            } else if buffer.count >= self.samples(14) {
                // Parakeet reads 15 s at a time; cut where it's quietest.
                await finalize(through: quietestPoint(), stillSpeaking: true)
            } else if live, sinceUpdate >= self.samples(1.2), buffer.count >= self.samples(0.5) {
                sinceUpdate = 0
                await preview()
            }
        }
    }

    func flush() async {
        if inSpeech, buffer.count >= samples(0.3) {
            await finalize(through: buffer.count, stillSpeaking: false)
        } else if showingPreview {
            emit("", Double(bufferStart) / rate, Double(bufferStart) / rate, true, [])
            showingPreview = false
        }
    }

    private func preview() async {
        let offset = Double(bufferStart) / rate
        guard let words = try? await runtime.transcribe(buffer), !words.text.isEmpty else { return }
        showingPreview = true
        emit(words.text, offset + (words.start ?? 0), offset + (words.end ?? Double(buffer.count) / rate), false,
             words.words.map { SpokenWord(text: $0.text, start: $0.start + offset, end: $0.end + offset) })
    }

    private func finalize(through end: Int, stillSpeaking: Bool) async {
        let end = min(max(end, 0), buffer.count)
        let offset = Double(bufferStart) / rate
        var words: ParakeetRuntime.Words?
        do {
            words = try await runtime.transcribe(Array(buffer[0..<end]))
        } catch {
            print("[Minutes] Parakeet couldn't transcribe a line: \(error)")
        }
        let text = words?.text ?? ""
        // An empty final still clears the live preview.
        if !text.isEmpty || showingPreview {
            emit(text, offset + (words?.start ?? 0), offset + (words?.end ?? Double(end) / rate), true,
                 (words?.words ?? []).map { SpokenWord(text: $0.text, start: $0.start + offset, end: $0.end + offset) })
        }
        showingPreview = false
        drop(end)
        inSpeech = stillSpeaking
        silentRun = 0
        sinceUpdate = 0
    }

    private func drop(_ count: Int) {
        guard count > 0 else { return }
        buffer.removeFirst(min(count, buffer.count))
        bufferStart += count
    }

    /// The middle of the quietest 100 ms in the last 4 s.
    private func quietestPoint() -> Int {
        let window = samples(0.1)
        var i = max(0, buffer.count - samples(4))
        var best = buffer.count
        var bestEnergy = Float.greatestFiniteMagnitude
        while i + window <= buffer.count {
            var energy: Float = 0
            for j in i..<(i + window) { energy += buffer[j] * buffer[j] }
            if energy < bestEnergy {
                bestEnergy = energy
                best = i + window / 2
            }
            i += window / 2
        }
        return best
    }
}

extension AVAudioPCMBuffer {
    /// Channel 0 as an array (the buffers here are already mono Float32).
    var monoSamples: [Float] {
        guard let data = floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: data, count: Int(frameLength)))
    }
}

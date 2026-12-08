import Foundation
import AVFoundation
import Speech

enum TranscriptionError: LocalizedError {
    case noAudioFormat
    case unreadableFile
    case modelMissing(String)

    var errorDescription: String? {
        switch self {
        case .noAudioFormat: return "The speech model isn't available for this language."
        case .unreadableFile: return "That file doesn't contain audio Minutes can read."
        case .modelMissing(let name): return "\(name) isn't downloaded. Get it in Settings › Models, or switch back to Apple speech."
        }
    }
}

/// Helpers around Apple's on-device SpeechAnalyzer / SpeechTranscriber.
enum SpeechModel {
    static func locale(preferred identifier: String?) async -> Locale {
        let wanted: Locale
        if let identifier, !identifier.isEmpty {
            wanted = Locale(identifier: identifier)
        } else {
            wanted = Locale.current
        }
        if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            return supported
        }
        return Locale(identifier: "en_US")
    }

    static func makeTranscriber(locale: Locale, volatile: Bool = true) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: volatile ? [.volatileResults] : [],
            attributeOptions: [.audioTimeRange])
    }

    /// Downloads the on-device speech model the first time it's needed.
    static func ensureInstalled(_ modules: [any SpeechModule], progress: ((Double) -> Void)? = nil) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: modules) else { return }
        let reporter = Task {
            while !Task.isCancelled {
                progress?(request.progress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { reporter.cancel() }
        try await request.downloadAndInstall()
    }

    /// Transcribes a recording from disk (audio or video), one line per
    /// result. Callers join lines with `TranscriptMerge`.
    static func transcribeFile(url: URL, locale: Locale) async throws -> [TranscriptSegment] {
        let audioURL = try await readableAudioURL(for: url)
        let transcriber = makeTranscriber(locale: locale, volatile: false)
        try await ensureInstalled([transcriber])
        let file = try AVAudioFile(forReading: audioURL)

        let collector = Task.detached { () -> [TranscriptSegment] in
            var segments: [TranscriptSegment] = []
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmed
                guard !text.isEmpty else { continue }
                let start = result.range.start.seconds.finiteOrZero
                let end = max(start, CMTimeRangeGetEnd(result.range).seconds.finiteOrZero)
                segments.append(TranscriptSegment(speaker: .recording, start: start, end: end, text: text))
            }
            return segments
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if let lastSample = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: lastSample)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collector.value
    }

    /// AVAudioFile can't open every container (e.g. some .mov files), so
    /// extract the audio track first when needed.
    static func readableAudioURL(for url: URL) async throws -> URL {
        if (try? AVAudioFile(forReading: url)) != nil { return url }
        let asset = AVURLAsset(url: url)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw TranscriptionError.unreadableFile
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        try await export.export(to: out, as: .m4a)
        return out
    }
}

extension Double {
    var finiteOrZero: Double { isFinite ? self : 0 }
}

// MARK: - Engines

/// Which model turns speech into text: Apple's built-in one, or a downloaded
/// Parakeet model (see `Parakeet.swift`).
enum SpeechEngine: Equatable, Sendable {
    case apple
    case parakeet(ParakeetModel)

    /// Stored in settings as "apple" or a `ParakeetModel` raw value.
    init(setting: String) {
        self = ParakeetModel(rawValue: setting).map(SpeechEngine.parakeet) ?? .apple
    }

    var setting: String {
        switch self {
        case .apple: return "apple"
        case .parakeet(let model): return model.rawValue
        }
    }

    var name: String {
        switch self {
        case .apple: return "Apple speech"
        case .parakeet(let model): return model.name
        }
    }

    /// The engine to record with. Falls back to Apple's if the chosen
    /// Parakeet model has been removed.
    static var current: SpeechEngine {
        let engine = SpeechEngine(setting: AppSettings.current.speechEngine)
        if case .parakeet(let model) = engine, !Parakeet.isInstalled(model) { return .apple }
        return engine
    }
}

enum Transcription {
    /// Transcribes a recording from disk with the current engine. Returns
    /// unjoined lines, so speakers can be told apart before they're merged.
    static func transcribeFile(url: URL, engine: SpeechEngine = .current, localeIdentifier: String = AppSettings.current.localeIdentifier) async throws -> [TranscriptSegment] {
        switch engine {
        case .apple:
            let locale = await SpeechModel.locale(preferred: localeIdentifier)
            return try await SpeechModel.transcribeFile(url: url, locale: locale)
        case .parakeet(let model):
            let runtime = try await Parakeet.runtime(for: model)
            return try await Parakeet.transcribeFile(url: try await SpeechModel.readableAudioURL(for: url), runtime: runtime)
        }
    }
}

/// A word (or piece of one) as the recognizer timed it, in seconds on the
/// same clock as its result.
struct SpokenWord: Sendable, Equatable, Codable {
    var text: String
    var start: TimeInterval
    var end: TimeInterval
}

/// Turns one stream of mono audio into text. `LiveStreamTranscriber` owns
/// resampling, level metering, the audio file and gap filling; a backend only
/// recognizes speech.
protocol SpeechBackend: AnyObject, Sendable {
    /// The audio format `feed` takes.
    var format: AVAudioFormat { get }
    /// `words` says when each word was said; empty when the engine doesn't.
    func start(onResult: @escaping @Sendable (_ text: String, _ start: TimeInterval, _ end: TimeInterval, _ isFinal: Bool, _ words: [SpokenWord]) -> Void) async throws
    /// Called in order, one buffer at a time, from audio threads.
    func feed(_ buffer: AVAudioPCMBuffer)
    /// Stops taking audio and waits for the last words.
    func finish() async
    func cancel() async
}

/// Apple's on-device SpeechAnalyzer + SpeechTranscriber.
final class AppleSpeechBackend: SpeechBackend, @unchecked Sendable {
    let format: AVAudioFormat
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private var resultsTask: Task<Void, Never>?

    init(locale: Locale) async throws {
        let transcriber = SpeechModel.makeTranscriber(locale: locale)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw TranscriptionError.noAudioFormat
        }
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .unbounded)
        self.transcriber = transcriber
        self.format = format
        self.analyzer = SpeechAnalyzer(modules: [transcriber])
        self.input = stream
        self.continuation = continuation
    }

    func start(onResult: @escaping @Sendable (String, TimeInterval, TimeInterval, Bool, [SpokenWord]) -> Void) async throws {
        try await analyzer.start(inputSequence: input)
        let transcriber = self.transcriber
        resultsTask = Task.detached {
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters).trimmed
                    let start = result.range.start.seconds.finiteOrZero
                    let end = max(start, CMTimeRangeGetEnd(result.range).seconds.finiteOrZero)
                    onResult(text, start, end, result.isFinal, Self.words(in: result.text))
                }
            } catch {
                print("[Minutes] Transcription stopped: \(error)")
            }
        }
    }

    /// The timed runs of a result (`.audioTimeRange`), usually one per word.
    static func words(in text: AttributedString) -> [SpokenWord] {
        text.runs.compactMap { run in
            guard let range = run.audioTimeRange else { return nil }
            let piece = String(text[run.range].characters).trimmed
            let start = range.start.seconds
            let end = CMTimeRangeGetEnd(range).seconds
            guard !piece.isEmpty, start.isFinite, end.isFinite else { return nil }
            return SpokenWord(text: piece, start: start, end: max(start, end))
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        continuation.yield(AnalyzerInput(buffer: buffer))
    }

    func finish() async {
        continuation.finish()
        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            print("[Minutes] Finalize failed: \(error)")
        }
        await resultsTask?.value
    }

    func cancel() async {
        continuation.finish()
        await analyzer.cancelAndFinishNow()
        resultsTask?.cancel()
    }
}

/// One live audio stream (your mic, or everyone else) feeding its own
/// speech backend. `append` is called from audio threads.
final class LiveStreamTranscriber: @unchecked Sendable {
    typealias ResultHandler = @Sendable (_ speaker: Speaker, _ text: String, _ start: TimeInterval, _ end: TimeInterval, _ isFinal: Bool, _ words: [SpokenWord]) -> Void

    let speaker: Speaker
    var format: AVAudioFormat { backend.format }
    var onLevel: ((Float) -> Void)?

    private let backend: any SpeechBackend
    private let resampler: MonoResampler
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var finished = false
    private var lastLevelReport: CFAbsoluteTime = 0
    /// Uptime when the audio fed so far would have started, for spotting gaps.
    private var clockStart: TimeInterval?
    private var framesFed: AVAudioFramePosition = 0

    init(speaker: Speaker, backend: any SpeechBackend, audioFileURL: URL?) {
        let format = backend.format
        var file: AVAudioFile?
        if let audioFileURL {
            // Saved as 16-bit PCM whatever the backend works in.
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
            file = try? AVAudioFile(forWriting: audioFileURL, settings: settings,
                                    commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        }
        self.speaker = speaker
        self.backend = backend
        self.resampler = MonoResampler(outputFormat: format)
        self.file = file
    }

    func start(onResult: @escaping ResultHandler) async throws {
        let speaker = self.speaker
        try await backend.start { text, start, end, isFinal, words in
            onResult(speaker, text, start, end, isFinal, words)
        }
    }

    /// Times this stream from `uptime` instead of its first buffer, so both
    /// streams of a recording share a clock: one whose audio starts later
    /// (the system tap takes a moment to set up) begins with silence.
    /// Call before the first `append`.
    func startClock(at uptime: TimeInterval) {
        lock.withLock { clockStart = uptime }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let converted = resampler.convert(buffer) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastLevelReport > 0.08 {
            lastLevelReport = now
            onLevel?(resampler.lastRMS)
        }
        padGap(before: converted)
        feed(converted)
    }

    /// Must be called with `lock` held.
    private func feed(_ buffer: AVAudioPCMBuffer) {
        framesFed += AVAudioFramePosition(buffer.frameLength)
        if let file {
            try? file.write(from: buffer)
        }
        backend.feed(buffer)
    }

    /// When capture restarts after a device change, the audio has a hole in it.
    /// Both engines time words by counting samples, so fill the hole with
    /// silence to keep this stream's timestamps in step with the other one.
    /// Uses uptime, which pauses while the Mac sleeps — both streams pause then.
    /// Must be called with `lock` held.
    private func padGap(before buffer: AVAudioPCMBuffer) {
        let rate = format.sampleRate
        let duration = Double(buffer.frameLength) / rate
        let bufferStart = ProcessInfo.processInfo.systemUptime - duration
        guard let clockStart else {
            clockStart = bufferStart
            return
        }
        let gap = (bufferStart - clockStart) - Double(framesFed) / rate
        // Later gaps are only filled when they're clearly a hole, not callback jitter.
        guard gap > (framesFed == 0 ? 0.02 : 0.5) else { return }
        guard gap < 300 else {
            // Too long to be a device switch; start measuring afresh.
            self.clockStart = bufferStart - Double(framesFed) / rate
            return
        }
        var remaining = AVAudioFrameCount(gap * rate)
        while remaining > 0 {
            let count = min(remaining, AVAudioFrameCount(rate))
            guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return }
            silence.frameLength = count
            for channel in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) }
            }
            feed(silence)
            remaining -= count
        }
    }

    /// Stops taking audio and waits for the last words to be finalized.
    func finish() async {
        lock.withLock { finished = true }
        await backend.finish()
        lock.withLock { file = nil }
    }

    func cancel() async {
        lock.withLock { finished = true }
        await backend.cancel()
        lock.withLock { file = nil }
    }
}

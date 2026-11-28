import Foundation
import AVFoundation
import Speech

enum DictationError: LocalizedError {
    case noMicrophone
    case microphoneDenied

    var errorDescription: String? {
        switch self {
        case .noMicrophone: return "No microphone is available."
        case .microphoneDenied: return "Minutes isn't allowed to use the microphone. Turn it on in System Settings › Privacy & Security › Microphone."
        }
    }
}

/// Recognizes one dictation. `feed` is called from the audio thread, in order.
protocol DictationRecognizer: AnyObject, Sendable {
    /// The audio format `feed` takes.
    var format: AVAudioFormat { get }
    /// `onText` gets everything heard so far, while it's being heard.
    func start(onText: @escaping @Sendable (String) -> Void) async throws
    func feed(_ buffer: AVAudioPCMBuffer)
    /// Stops listening and returns everything heard.
    func finish() async -> String
    func cancel() async
}

/// Apple's on-device dictation model: punctuation, live words, and a bias
/// toward names you use (People and calendar attendees).
final class AppleDictationRecognizer: DictationRecognizer, @unchecked Sendable {
    let format: AVAudioFormat
    private let transcriber: DictationTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private var resultsTask: Task<Void, Never>?
    private let lock = NSLock()
    private var finals: [String] = []
    private var pending = ""

    static func locale(preferred identifier: String) async -> Locale {
        let wanted = identifier.isEmpty ? Locale.current : Locale(identifier: identifier)
        return await DictationTranscriber.supportedLocale(equivalentTo: wanted) ?? Locale(identifier: "en_US")
    }

    /// - Parameter long: for press-to-start dictation, which can run for minutes.
    init(locale: Locale, long: Bool, vocabulary: [String]) async throws {
        let transcriber = DictationTranscriber(locale: locale, preset: long ? .progressiveLongDictation : .progressiveShortDictation)
        try await SpeechModel.ensureInstalled([transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw TranscriptionError.noAudioFormat
        }
        // Keep the model loaded between dictations, and run at user priority.
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering))
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = Array(vocabulary.prefix(100))
            try? await analyzer.setContext(context)
        }
        (input, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .unbounded)
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.format = format
    }

    func start(onText: @escaping @Sendable (String) -> Void) async throws {
        try await analyzer.start(inputSequence: input)
        let transcriber = self.transcriber
        resultsTask = Task.detached { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters).trimmed
                    let heard: String = self.lock.withLock {
                        if result.isFinal {
                            if !text.isEmpty { self.finals.append(text) }
                            self.pending = ""
                        } else {
                            self.pending = text
                        }
                        return (self.finals + [self.pending]).filter { !$0.isEmpty }.joined(separator: " ")
                    }
                    onText(heard)
                }
            } catch {
                print("[Minutes] Dictation stopped: \(error)")
            }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        continuation.yield(AnalyzerInput(buffer: buffer))
    }

    func finish() async -> String {
        continuation.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await resultsTask?.value
        return lock.withLock { (finals + [pending]).filter { !$0.isEmpty }.joined(separator: " ") }
    }

    func cancel() async {
        continuation.finish()
        await analyzer.cancelAndFinishNow()
        resultsTask?.cancel()
    }
}

/// A downloaded Parakeet model. It hears the whole dictation at once when
/// you stop (fast and accurate); the live words come from re-reading the
/// audio so far about once a second.
final class ParakeetDictationRecognizer: DictationRecognizer, @unchecked Sendable {
    var format: AVAudioFormat { ParakeetBackend.audioFormat }
    private let runtime: ParakeetRuntime
    private let lock = NSLock()
    private var samples: [Float] = []
    private var previewTask: Task<Void, Never>?

    init(runtime: ParakeetRuntime) {
        self.runtime = runtime
    }

    func start(onText: @escaping @Sendable (String) -> Void) async throws {
        let runtime = self.runtime
        previewTask = Task.detached { [weak self] in
            var lastCount = 0
            let rate = Int(ParakeetBackend.sampleRate)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(900))
                guard let self, !Task.isCancelled else { return }
                let audio = self.lock.withLock { self.samples }
                guard audio.count - lastCount > rate / 2 else { continue }
                lastCount = audio.count
                // Long dictations: preview just the last 15 seconds.
                let window = audio.count > rate * 20 ? Array(audio.suffix(rate * 15)) : audio
                if let words = try? await runtime.transcribe(window), !words.text.isEmpty, !Task.isCancelled {
                    onText((window.count < audio.count ? "… " : "") + words.text)
                }
            }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        let new = buffer.monoSamples
        lock.withLock { samples += new }
    }

    func finish() async -> String {
        previewTask?.cancel()
        await previewTask?.value
        let audio = lock.withLock { samples }
        guard audio.count > Int(ParakeetBackend.sampleRate * 0.3) else { return "" }
        return (try? await runtime.transcribe(audio))?.text ?? ""
    }

    func cancel() async {
        previewTask?.cancel()
        lock.withLock { samples = [] }
    }
}

/// The microphone for one dictation: a plain input with no voice processing,
/// so it starts quickly and doesn't turn other audio down.
final class DictationMic: @unchecked Sendable {
    private let engine = AVAudioEngine()
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationError.noMicrophone }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.onBuffer?(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

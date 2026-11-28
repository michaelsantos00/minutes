import Foundation
import AppKit
import AVFoundation
import Observation

/// Dictate anywhere: the shortcut starts listening, the words show in a
/// floating bar, and when you stop they're cleaned up (if chosen) and pasted
/// where you were typing. Everything runs on this Mac.
@MainActor @Observable
final class DictationController {
    enum Phase: Equatable {
        case idle
        /// Loading the speech model and opening the microphone.
        case starting
        case listening
        case finishing
        case polishing
        /// Finished; the message says what happened.
        case done(String)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// Everything heard so far.
    private(set) var liveText = ""
    private(set) var level: Float = 0
    /// False when the shortcut can't be watched (no Accessibility access).
    private(set) var listeningForShortcut = false
    let history = DictationHistory()

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private let monitor = HotkeyMonitor()
    @ObservationIgnored private let hud = DictationHUD()
    @ObservationIgnored private var recognizer: (any DictationRecognizer)?
    /// The speech model getting ready, while the microphone already listens.
    @ObservationIgnored private var ready: Task<any DictationRecognizer, Error>?
    @ObservationIgnored private var mic: DictationMic?
    @ObservationIgnored private var target: NSRunningApplication?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var keyDownAt: Date?
    @ObservationIgnored private var stopWhenReady = false
    @ObservationIgnored private var session: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var defaultsObserver: NSObjectProtocol?

    /// Between pressing the shortcut and the text going in.
    var isActive: Bool {
        switch phase {
        case .starting, .listening, .finishing, .polishing: return true
        default: return false
        }
    }

    init() {
        monitor.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// Starts following the settings: the shortcut is watched while
    /// dictation is on. Not called for self-tests.
    func activate() {
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        refresh()
    }

    /// Matches the shortcut watcher to the settings. Retries every few
    /// seconds until Accessibility access is granted.
    func refresh() {
        let settings = AppSettings.current
        guard settings.dictationEnabled else {
            monitor.stop()
            retry?.cancel()
            listeningForShortcut = false
            return
        }
        let shortcut = settings.dictationShortcut
        if monitor.shortcut != shortcut {
            monitor.shortcut = shortcut
            monitor.stop()
        }
        if !monitor.isRunning { monitor.start() }
        listeningForShortcut = monitor.isRunning
        if !listeningForShortcut, retry == nil {
            retry = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    guard let self, !Task.isCancelled else { return }
                    if TextInserter.isTrusted {
                        self.retry = nil
                        self.refresh()
                        return
                    }
                }
            }
        }
    }

    /// "Hold Right ⌥ and speak; let go to insert."
    var hint: String {
        let settings = AppSettings.current
        let key = settings.dictationShortcut.title
        switch settings.dictationTrigger {
        case .hold: return "Hold \(key) and speak; let go to insert. Esc cancels."
        case .toggle: return "Press \(key) to start and again to insert. Esc cancels."
        }
    }

    // MARK: Shortcut

    private func handle(_ event: HotkeyMonitor.Event) {
        let settings = AppSettings.current
        let isModifier = settings.dictationShortcut.kind == .modifier
        switch event {
        case .escape:
            cancel()
        case .otherKey:
            // The modifier is being used normally (⌥-typing): drop a
            // dictation it only just started.
            if settings.dictationTrigger == .hold, isActive,
               Date().timeIntervalSince(startedAt ?? .distantPast) < 1.5 {
                cancel(quietly: true)
            }
            keyDownAt = nil
        case .down:
            keyDownAt = Date()
            switch settings.dictationTrigger {
            case .hold:
                if !isActive { begin() }
            case .toggle:
                // A modifier toggles on a quick tap (see `.up`), so holding
                // it for ⌥-typing doesn't start anything.
                if !isModifier { isActive ? finish() : begin() }
            }
        case .up:
            defer { keyDownAt = nil }
            switch settings.dictationTrigger {
            case .hold:
                guard isActive else { return }
                if Date().timeIntervalSince(startedAt ?? .distantPast) < 0.3 {
                    cancel(quietly: true)   // a tap, not a dictation
                } else {
                    finish()
                }
            case .toggle:
                if isModifier, let down = keyDownAt, Date().timeIntervalSince(down) < 0.45 {
                    isActive ? finish() : begin()
                }
            }
        }
    }

    // MARK: Dictating

    func begin() {
        guard !isActive else { return }
        let settings = AppSettings.current
        target = NSWorkspace.shared.frontmostApplication
        liveText = ""
        level = 0
        startedAt = Date()
        stopWhenReady = false
        phase = .starting
        monitor.capturesEscape = true
        if settings.dictationTrigger == .hold {
            // Listen at once, but only show the bar once it's clearly a hold,
            // so a quick tap of the key doesn't flash it.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard let self, self.isActive else { return }
                self.hud.show(self)
            }
        } else {
            hud.show(self)
        }
        app?.recorder.setMicMuted(true)
        // Load the polishing model while you talk, not after.
        if settings.dictationStyle == .polish, settings.llmConfigured {
            (try? LLMClient(settings: settings))?.prewarm()
        }
        session = Task { await run(settings) }
    }

    private func run(_ settings: AppSettings) async {
        do {
            guard await AVAudioApplication.requestRecordPermission() else { throw DictationError.microphoneDenied }
            // The microphone first: anything said while the speech model gets
            // ready waits in the pipe, so the first words aren't lost.
            let pipe = DictationPipe { [weak self] level in
                Task { @MainActor in self?.level = level }
            }
            let mic = DictationMic()
            mic.onBuffer = { pipe.push($0) }
            try mic.start()
            guard !Task.isCancelled, phase == .starting else {
                mic.stop()
                return
            }
            self.mic = mic
            phase = .listening

            let names = vocabulary()
            let ready = Task { [weak self] () throws -> any DictationRecognizer in
                let recognizer: any DictationRecognizer
                switch settings.dictationSpeech {
                case .apple:
                    let locale = await AppleDictationRecognizer.locale(preferred: settings.localeIdentifier)
                    recognizer = try await AppleDictationRecognizer(locale: locale, long: settings.dictationTrigger == .toggle,
                                                                    vocabulary: names)
                case .parakeet(let model):
                    recognizer = ParakeetDictationRecognizer(runtime: try await Parakeet.runtime(for: model))
                }
                try await recognizer.start { [weak self] text in
                    Task { @MainActor in
                        guard let self, self.phase == .listening else { return }
                        self.liveText = text
                    }
                }
                pipe.connect(recognizer)
                return recognizer
            }
            self.ready = ready
            if stopWhenReady {
                await complete()
                return
            }
            do {
                recognizer = try await ready.value
            } catch {
                if phase == .listening { fail(error.localizedDescription) }
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// Stops listening and inserts what was said.
    func finish() {
        switch phase {
        case .starting: stopWhenReady = true
        case .listening: Task { await complete() }
        default: break
        }
    }

    private func complete() async {
        guard phase == .listening else { return }
        phase = .finishing
        mic?.stop()
        mic = nil
        app?.recorder.setMicMuted(false)
        let seconds = Date().timeIntervalSince(startedAt ?? Date())
        // If you stopped before the speech model was ready, it catches up on
        // the audio that was kept for it.
        let recognizer: any DictationRecognizer
        do {
            guard let ready else { return }
            recognizer = try await ready.value
        } catch {
            fail(error.localizedDescription)
            return
        }
        let raw = (await recognizer.finish()).trimmed
        self.recognizer = nil
        self.ready = nil
        guard phase == .finishing else { return }   // cancelled meanwhile
        guard !raw.isEmpty else {
            end("Didn't catch anything")
            return
        }

        let settings = AppSettings.current
        var text = raw
        switch settings.dictationStyle {
        case .exact:
            break
        case .clean:
            text = DictationText.clean(raw)
        case .polish:
            phase = .polishing
            do {
                let client = try LLMClient(settings: settings)
                text = try await DictationText.polish(raw, appName: target?.localizedName, client: client)
            } catch {
                text = DictationText.clean(raw)
            }
            guard phase == .polishing else { return }
        }
        guard !text.isEmpty else {
            end("Nothing left to insert")
            return
        }

        let outcome = await TextInserter.insert(text, into: target)
        if settings.dictationKeepsHistory {
            history.add(DictationEntry(text: text, raw: raw, app: target?.localizedName, seconds: seconds))
        }
        switch outcome {
        case .pasted: end(target?.localizedName.map { "Inserted into \($0)" } ?? "Inserted")
        case .copied(let reason): end(reason, linger: 3.5)
        }
    }

    func cancel(quietly: Bool = false) {
        guard isActive else { return }
        session?.cancel()
        mic?.stop()
        mic = nil
        if let ready {
            ready.cancel()
            Task { if let recognizer = try? await ready.value { await recognizer.cancel() } }
        }
        ready = nil
        recognizer = nil
        app?.recorder.setMicMuted(false)
        if quietly {
            monitor.capturesEscape = false
            phase = .idle
            hud.hide()
        } else {
            end("Cancelled")
        }
    }

    private func fail(_ message: String) {
        mic?.stop()
        mic = nil
        ready?.cancel()
        ready = nil
        recognizer = nil
        app?.recorder.setMicMuted(false)
        monitor.capturesEscape = false
        phase = .failed(message)
        hud.hide(after: 4) { [weak self] in
            if case .failed = self?.phase { self?.phase = .idle }
        }
    }

    private func end(_ message: String, linger: Double = 1.2) {
        monitor.capturesEscape = false
        phase = .done(message)
        hud.hide(after: linger) { [weak self] in
            if case .done = self?.phase { self?.phase = .idle }
        }
    }

    /// Names to listen for: people you've named, and today's attendees.
    private func vocabulary() -> [String] {
        guard let app else { return [] }
        var names = app.people.people.map(\.name)
        names += app.calendar.upcoming.flatMap(\.attendees)
        names.append(AppSettings.current.userName)
        var seen = Set<String>()
        return names.map(\.trimmed)
            .filter { !$0.isEmpty && $0.count <= 40 && !$0.contains("@") && seen.insert($0.lowercased()).inserted }
    }

    #if DEBUG
    /// For self-tests: show a state without dictating.
    func preview(_ phase: Phase, text: String = "", level: Float = 0) {
        self.phase = phase
        liveText = text
        self.level = level
    }
    #endif

    /// The words for the floating bar.
    var message: String {
        switch phase {
        case .idle: return ""
        case .starting: return "Getting ready…"
        case .listening:
            if !liveText.isEmpty { return liveText }
            return AppSettings.current.dictationTrigger == .hold ? "Listening… let go to insert" : "Listening… press again to insert"
        case .finishing: return "Finishing…"
        case .polishing: return "Polishing…"
        case .done(let text), .failed(let text): return text
        }
    }
}

/// Carries microphone audio to the speech model. Audio that arrives before
/// the model is ready is kept (up to a minute) and handed over on `connect`.
/// Also reports the level for the meter. Called on the audio thread.
final class DictationPipe: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [AVAudioPCMBuffer] = []
    private var pendingFrames: AVAudioFramePosition = 0
    private var target: (recognizer: any DictationRecognizer, resampler: MonoResampler)?
    private var lastLevel: CFAbsoluteTime = 0
    private let onLevel: (Float) -> Void

    init(onLevel: @escaping (Float) -> Void) {
        self.onLevel = onLevel
    }

    func push(_ buffer: AVAudioPCMBuffer) {
        reportLevel(buffer)
        lock.lock()
        defer { lock.unlock() }
        if let target {
            deliver(buffer, to: target)
        } else if pendingFrames < AVAudioFramePosition(buffer.format.sampleRate * 60), let copy = buffer.copied() {
            pending.append(copy)
            pendingFrames += AVAudioFramePosition(copy.frameLength)
        }
    }

    func connect(_ recognizer: any DictationRecognizer) {
        lock.lock()
        defer { lock.unlock() }
        let target = (recognizer: recognizer, resampler: MonoResampler(outputFormat: recognizer.format))
        for buffer in pending { deliver(buffer, to: target) }
        pending = []
        self.target = target
    }

    private func deliver(_ buffer: AVAudioPCMBuffer, to target: (recognizer: any DictationRecognizer, resampler: MonoResampler)) {
        if let converted = target.resampler.convert(buffer) { target.recognizer.feed(converted) }
    }

    private func reportLevel(_ buffer: AVAudioPCMBuffer) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastLevel > 0.06, let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        lastLevel = now
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        onLevel((sum / Float(buffer.frameLength)).squareRoot())
    }
}

extension AVAudioPCMBuffer {
    /// A copy that outlives the tap callback that delivered this buffer.
    func copied() -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength) else { return nil }
        copy.frameLength = frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, target) {
            guard let src = from.mData, let dst = to.mData else { continue }
            memcpy(dst, src, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return copy
    }
}

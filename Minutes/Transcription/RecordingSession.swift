import Foundation
import AVFoundation
import Observation

/// What one recording left behind, for the work done after it stops.
struct FinishedRecording {
    let meetingID: UUID
    /// Meeting time when this recording started.
    let offset: TimeInterval
    /// Every final line, unjoined.
    let lines: [TranscriptSegment]
    /// The call audio ("Them"), if it was written.
    let remoteAudio: URL?
    /// The audio was only kept to tell speakers apart; delete it afterwards.
    let remoteAudioIsTemporary: Bool
}

/// Runs one recording: mic → "Me", system audio → "Them", both transcribed live.
@MainActor @Observable
final class RecordingSession {
    enum Phase: Equatable {
        case idle
        case preparing(String)
        case recording
        case finishing
    }

    private(set) var phase: Phase = .idle
    private(set) var meetingID: UUID?
    private(set) var startedAt: Date?
    private(set) var volatileText: [Speaker: String] = [:]
    private(set) var micLevel: Float = 0
    private(set) var systemLevel: Float = 0
    private(set) var capturingSystemAudio = false
    private(set) var micWarning: String?
    private(set) var systemWarning: String?
    var errorMessage: String?
    /// When either side last said something in this recording (live words
    /// count too), for noticing that a meeting has gone quiet.
    @ObservationIgnored private(set) var lastWordsAt: Date?

    /// Shown as a banner over the live meeting.
    var warning: String? {
        let parts = [systemWarning, micWarning].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    @ObservationIgnored var onFinished: ((FinishedRecording) -> Void)?
    @ObservationIgnored private var lines: [TranscriptSegment] = []
    @ObservationIgnored private let micMute = MuteFlag()
    @ObservationIgnored private var remoteAudio: (url: URL, temporary: Bool)?
    @ObservationIgnored private var mic: MicCapture?
    @ObservationIgnored private var system: SystemAudioCapture?
    @ObservationIgnored private var transcribers: [LiveStreamTranscriber] = []
    @ObservationIgnored private var timeOffset: TimeInterval = 0
    /// Take your speakers out of "Me" (setting `echoCancellation`).
    @ObservationIgnored private var removeEcho = true
    @ObservationIgnored private weak var store: MeetingStore?

    var isRecording: Bool { phase == .recording }
    var isBusy: Bool { phase != .idle }
    func isActive(_ id: UUID) -> Bool { isBusy && meetingID == id }

    func start(meetingID id: UUID, store: MeetingStore) async {
        guard phase == .idle else { return }
        self.store = store
        meetingID = id
        micWarning = nil
        systemWarning = nil
        errorMessage = nil
        volatileText = [:]
        lines = []
        remoteAudio = nil
        lastWordsAt = nil
        phase = .preparing("Getting ready…")
        let settings = AppSettings.current
        timeOffset = store[id]?.duration ?? 0
        removeEcho = settings.removeEcho

        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw CaptureError.microphoneDenied
            }

            let makeBackend: () async throws -> any SpeechBackend
            switch SpeechEngine.current {
            case .apple:
                let locale = await SpeechModel.locale(preferred: settings.localeIdentifier)
                try await SpeechModel.ensureInstalled([SpeechModel.makeTranscriber(locale: locale)]) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, case .preparing = self.phase else { return }
                        self.phase = .preparing("Downloading speech model… \(Int(fraction * 100))%")
                    }
                }
                makeBackend = { try await AppleSpeechBackend(locale: locale) }
            case .parakeet(let model):
                phase = .preparing("Loading \(model.name)…")
                let runtime = try await Parakeet.runtime(for: model)
                makeBackend = { ParakeetBackend(runtime: runtime) }
            }

            let folder = store.folder(for: id)
            let stamp = Int(Date().timeIntervalSince1970)
            let meURL = settings.keepAudio ? folder.appendingPathComponent("me-\(stamp).caf") : nil
            // Telling speakers apart needs the call audio, so it's written to a
            // temporary file even when recordings aren't kept.
            var themURL: URL?
            if settings.keepAudio {
                themURL = folder.appendingPathComponent("them-\(stamp).caf")
            } else if settings.separateSpeakers {
                themURL = FileManager.default.temporaryDirectory.appendingPathComponent("minutes-them-\(UUID().uuidString).caf")
            }
            if let themURL { remoteAudio = (themURL, !settings.keepAudio) }

            let me = LiveStreamTranscriber(speaker: .me, backend: try await makeBackend(), audioFileURL: meURL)
            let them = LiveStreamTranscriber(speaker: .them, backend: try await makeBackend(), audioFileURL: themURL)

            let offset = timeOffset
            let handler: LiveStreamTranscriber.ResultHandler = { [weak self] speaker, text, start, end, isFinal in
                Task { @MainActor in
                    self?.handle(meetingID: id, speaker: speaker, text: text,
                                 start: start + offset, end: end + offset, isFinal: isFinal)
                }
            }
            try await me.start(onResult: handler)
            try await them.start(onResult: handler)
            me.onLevel = { [weak self] level in Task { @MainActor in self?.micLevel = level } }
            them.onLevel = { [weak self] level in Task { @MainActor in self?.systemLevel = level } }
            transcribers = [me, them]

            let mic = MicCapture()
            let mute = micMute
            mic.onBuffer = { buffer in me.append(mute.isOn ? buffer.silenced() : buffer) }
            mic.onStatusChange = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.meetingID == id else { return }
                    self.micWarning = message
                }
            }
            // Both streams are timed from here, so an echo in "Me" lines up
            // with the "Them" line it repeats.
            let origin = ProcessInfo.processInfo.systemUptime
            me.startClock(at: origin)
            them.startClock(at: origin)
            try mic.start()
            self.mic = mic

            let system = SystemAudioCapture()
            system.onBuffer = { buffer in them.append(buffer) }
            system.onStatusChange = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.meetingID == id else { return }
                    self.systemWarning = message
                    self.capturingSystemAudio = message == nil
                }
            }
            do {
                try system.start()
                self.system = system
                capturingSystemAudio = true
            } catch {
                capturingSystemAudio = false
                systemWarning = "Only your microphone is being transcribed — Minutes couldn't capture your Mac's audio. \(error.localizedDescription)"
            }

            if settings.keepAudio {
                let names = [meURL, themURL].compactMap { $0?.lastPathComponent }
                store.mutate(id) { $0.audioFiles += names }
            }
            startedAt = Date()
            phase = .recording
        } catch {
            errorMessage = error.localizedDescription
            await teardown(finishTranscribers: false)
            if let remoteAudio, remoteAudio.temporary { try? FileManager.default.removeItem(at: remoteAudio.url) }
            remoteAudio = nil
            phase = .idle
            meetingID = nil
        }
    }

    /// While you dictate into another app, your side of the meeting hears
    /// silence instead, so the dictation doesn't end up in the transcript
    /// (timestamps keep running).
    func setMicMuted(_ muted: Bool) {
        micMute.isOn = muted
    }

    func stop() async {
        guard phase == .recording, let id = meetingID else { return }
        phase = .finishing
        let elapsed = Date().timeIntervalSince(startedAt ?? Date())
        await teardown(finishTranscribers: true)
        // Let the last result hops land on the main actor.
        try? await Task.sleep(for: .milliseconds(250))
        let total = timeOffset + elapsed
        // Check "Me" again now that every "Them" line is in: some arrive
        // after their echo did.
        var finalLines = lines
        if removeEcho, let store {
            let cleaned = EchoFilter.clean(lines)
            if cleaned != lines {
                store.replaceLines(in: id, replacing: Set(lines.map(\.id)), with: cleaned, voices: store[id]?.voices ?? [])
                finalLines = cleaned
            }
        }
        let finished = FinishedRecording(meetingID: id, offset: timeOffset,
                                         lines: finalLines, remoteAudio: remoteAudio?.url,
                                         remoteAudioIsTemporary: remoteAudio?.temporary ?? false)
        lines = []
        remoteAudio = nil
        store?.mutate(id) { $0.duration = total }
        store?.saveNow(id)
        volatileText = [:]
        micLevel = 0
        systemLevel = 0
        startedAt = nil
        lastWordsAt = nil
        capturingSystemAudio = false
        micWarning = nil
        systemWarning = nil
        phase = .idle
        meetingID = nil
        onFinished?(finished)
    }

    private func teardown(finishTranscribers: Bool) async {
        mic?.stop()
        mic = nil
        system?.stop()
        system = nil
        for transcriber in transcribers {
            if finishTranscribers {
                await transcriber.finish()
            } else {
                await transcriber.cancel()
            }
        }
        transcribers = []
    }

    private func handle(meetingID id: UUID, speaker: Speaker, text: String,
                        start: TimeInterval, end: TimeInterval, isFinal: Bool) {
        if meetingID == id, phase == .recording, !text.trimmed.isEmpty { lastWordsAt = Date() }
        if isFinal {
            if meetingID == id { volatileText[speaker] = nil }
            guard !text.isEmpty else { return }
            var segment = TranscriptSegment(speaker: speaker, start: start, end: end, text: text)
            // Your mic heard the call through your speakers. "Them" lines that
            // arrive later are checked again when the recording stops.
            if speaker == .me, removeEcho, meetingID == id {
                guard let kept = EchoFilter.strip(segment, reference: lines) else { return }
                segment = kept
            }
            if meetingID == id { lines.append(segment) }
            store?.appendSegment(segment, to: id, notBefore: timeOffset)
        } else if meetingID == id {
            volatileText[speaker] = text
        }
    }
}

/// A flag read on the audio thread.
final class MuteFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

extension AVAudioPCMBuffer {
    /// A copy of the same length and format with every sample zero.
    func silenced() -> AVAudioPCMBuffer {
        guard let silent = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength) else { return self }
        silent.frameLength = frameLength
        for channel in UnsafeMutableAudioBufferListPointer(silent.mutableAudioBufferList) {
            if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) }
        }
        return silent
    }
}

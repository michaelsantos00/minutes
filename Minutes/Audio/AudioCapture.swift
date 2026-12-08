import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import Accelerate

enum CaptureError: LocalizedError {
    case microphoneDenied
    case noMicrophone
    case coreAudio(String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "Minutes doesn't have access to your microphone. Turn it on in System Settings › Privacy & Security › Microphone."
        case .noMicrophone:
            return "No microphone was found."
        case .coreAudio(let message):
            return message
        }
    }
}

private func check(_ status: OSStatus, _ action: String) throws {
    guard status == noErr else {
        throw CaptureError.coreAudio("Couldn't \(action) (error \(status)).")
    }
}

// MARK: - Device helpers

private func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var deviceID = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
    return status == noErr && deviceID != kAudioObjectUnknown ? deviceID : nil
}

private func deviceUID(_ deviceID: AudioDeviceID) -> String? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceUID,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var uid: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid) == noErr,
          let value = uid?.takeRetainedValue() else { return nil }
    return value as String
}

private func uint32Property(_ deviceID: AudioDeviceID, _ selector: AudioObjectPropertySelector,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr ? value : nil
}

private func deviceName(_ deviceID: AudioDeviceID) -> String? {
    var address = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name) == noErr,
          let value = name?.takeRetainedValue() else { return nil }
    return value as String
}

/// Where the Mac's sound is going.
enum AudioRoute {
    /// True when the default output is clearly headphones, so the mic can't
    /// hear the call: headphones in the built-in jack, or a Bluetooth or USB
    /// device whose name says so. Anything else counts as speakers.
    static func outputIsHeadphones() -> Bool {
        guard let device = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return false }
        switch uint32Property(device, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeBuiltIn:
            // 'hdpn': the jack, as opposed to 'ispk', the built-in speakers.
            return uint32Property(device, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) == 0x6864_706E
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeUSB:
            let name = deviceName(device)?.lowercased() ?? ""
            return headphoneNames.contains { name.contains($0) }
        default:
            return false
        }
    }

    /// Names that only headphones have (not "Beats", since there's a Beats speaker).
    static let headphoneNames = ["airpods", "buds", "headphone", "headset", "earphone", "earbud", "powerbeats",
                                 "beats studio", "beats solo", "beats fit", "beats flex", "wh-", "wf-", "quietcomfort"]
}

/// Calls `handler` on `queue` whenever the Mac's default input or output device changes.
private final class DefaultDeviceListener {
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private var block: AudioObjectPropertyListenerBlock?

    init(_ selector: AudioObjectPropertySelector, queue: DispatchQueue, handler: @escaping () -> Void) {
        address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        self.queue = queue
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block) == noErr {
            self.block = block
        }
    }

    func cancel() {
        guard let block else { return }
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        self.block = nil
    }

    deinit { cancel() }
}

// MARK: - Microphone

/// Captures the default input device with AVAudioEngine. When the input
/// changes mid-recording (AirPods connect, a headset is unplugged) the engine
/// stops itself; this rebuilds it on the new device and carries on.
///
/// The mic is read as it is, without Apple's voice processing. On macOS,
/// voice processing changes the shared microphone for every app using it, so
/// the call app sends a quieter, thinner voice with dropouts, and it turns
/// down other audio. Echo from your speakers is taken out of the transcript
/// instead (`EchoFilter`).
final class MicCapture {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// A message when the mic stopped and couldn't be restarted; nil once it's back.
    var onStatusChange: ((String?) -> Void)?

    // Everything below is only touched on `queue`.
    private let queue = DispatchQueue(label: "com.devenio.minutes.mic", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var engineDevice: AudioDeviceID?
    private var configObserver: NSObjectProtocol?
    private var running = false
    private var restartGeneration = 0
    private var recentRestarts: [TimeInterval] = []

    private var deviceListener: DefaultDeviceListener?

    func start() throws {
        try queue.sync {
            try startEngine()
            running = true
        }
        deviceListener = DefaultDeviceListener(kAudioHardwarePropertyDefaultInputDevice, queue: queue) { [weak self] in
            self?.scheduleRestart()
        }
    }

    func stop() {
        deviceListener?.cancel()
        deviceListener = nil
        queue.sync {
            running = false
            stopEngine()
        }
    }

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noMicrophone }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.onBuffer?(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        engineDevice = defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.scheduleRestart() }
        }
    }

    private func stopEngine() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        engineDevice = nil
    }

    /// Device changes arrive in bursts; wait for them to settle, then rebuild.
    private func scheduleRestart(attempt: Int = 0) {
        guard running else { return }
        restartGeneration += 1
        let generation = restartGeneration
        queue.asyncAfter(deadline: .now() + (attempt == 0 ? 0.3 : 1.0)) { [weak self] in
            guard let self, self.running, generation == self.restartGeneration else { return }
            self.restart(attempt: attempt)
        }
    }

    private func restart(attempt: Int) {
        if let engine, engine.isRunning, engineDevice == defaultDevice(kAudioHardwarePropertyDefaultInputDevice) {
            return
        }
        // If a fresh engine keeps stopping itself, don't spin rebuilding it.
        let now = ProcessInfo.processInfo.systemUptime
        recentRestarts = recentRestarts.filter { now - $0 < 30 } + [now]
        guard recentRestarts.count <= 5 else {
            onStatusChange?("Your microphone keeps stopping, so \"Me\" may not be transcribed. Try choosing your microphone again in System Settings › Sound.")
            return
        }
        stopEngine()
        do {
            try startEngine()
            print("[Minutes] Microphone restarted on the new input device.")
            onStatusChange?(nil)
        } catch {
            print("[Minutes] Microphone restart failed (attempt \(attempt + 1)): \(error)")
            if attempt < 3 {
                scheduleRestart(attempt: attempt + 1)
            } else {
                onStatusChange?("Your microphone stopped when the input device changed, so \"Me\" isn't being transcribed. Minutes will pick it up again when you choose another microphone.")
            }
        }
    }
}

// MARK: - System audio (Core Audio process tap)

/// Captures everything the Mac is playing (Zoom, Meet, Teams, Slack huddles…)
/// with a Core Audio process tap. Needs the "System Audio Recording" permission,
/// not Screen Recording. The tap is read through an aggregate device built on
/// the current output device, so when the output changes (AirPods, a display's
/// speakers) the capture is rebuilt on the new one.
final class SystemAudioCapture {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// A message when capture stopped and couldn't be restarted; nil once it's back.
    var onStatusChange: ((String?) -> Void)?

    private let unknown = AudioObjectID(kAudioObjectUnknown)
    private let ioQueue = DispatchQueue(label: "com.devenio.minutes.system-audio", qos: .userInitiated)

    // Everything below is only touched on `controlQueue` (or in deinit).
    private let controlQueue = DispatchQueue(label: "com.devenio.minutes.system-audio.control", qos: .userInitiated)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var outputUID: String?
    private var running = false
    private var restartGeneration = 0

    private var deviceListener: DefaultDeviceListener?

    func start() throws {
        try controlQueue.sync {
            try startDevices()
            running = true
        }
        deviceListener = DefaultDeviceListener(kAudioHardwarePropertyDefaultOutputDevice, queue: controlQueue) { [weak self] in
            self?.scheduleRestart()
        }
    }

    func stop() {
        deviceListener?.cancel()
        deviceListener = nil
        controlQueue.sync {
            running = false
            stopDevices()
        }
    }

    deinit {
        deviceListener?.cancel()
        stopDevices()
    }

    private func startDevices() throws {
        do {
            try createDevices()
        } catch {
            stopDevices()
            throw error
        }
    }

    private func createDevices() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        description.name = "Minutes System Audio"

        var tap = unknown
        try check(AudioHardwareCreateProcessTap(description, &tap), "create the system audio tap")
        tapID = tap

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd), "read the system audio format")
        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            throw CaptureError.coreAudio("The system audio format isn't supported.")
        }

        guard let outputID = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
              let outputUID = deviceUID(outputID) else {
            throw CaptureError.coreAudio("Couldn't find the output device.")
        }
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Minutes Capture",
            kAudioAggregateDeviceUIDKey: "com.devenio.minutes.capture.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        var aggregate = unknown
        try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate), "create the capture device")
        aggregateID = aggregate
        self.outputUID = outputUID

        // The format is captured by the block so a rebuild never races the audio thread.
        let onBuffer = self.onBuffer
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, ioQueue) { _, inputData, _, _, _ in
            if let onBuffer { Self.deliver(inputData, format: format, to: onBuffer) }
        }, "attach to system audio")
        try check(AudioDeviceStart(aggregate, procID), "start system audio capture")
    }

    private static func deliver(_ inputData: UnsafePointer<AudioBufferList>, format: AVAudioFormat,
                                to onBuffer: (AVAudioPCMBuffer) -> Void) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        let needed = format.isInterleaved ? 1 : Int(format.channelCount)
        guard list.count >= needed else { return }

        if list.count == needed {
            if let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil) {
                onBuffer(buffer)
            }
            return
        }
        // If the output device also has inputs (e.g. a USB headset), the tap's
        // channels are the last buffers in the list.
        let tail = Array(list.suffix(needed))
        let subset = AudioBufferList.allocate(maximumBuffers: needed)
        defer { free(subset.unsafeMutablePointer) }
        for (i, b) in tail.enumerated() { subset[i] = b }
        if let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: subset.unsafePointer, deallocator: nil) {
            onBuffer(buffer)
        }
    }

    private func stopDevices() {
        if aggregateID != unknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != unknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = unknown
        tapID = unknown
        outputUID = nil
    }

    /// Device changes arrive in bursts; wait for them to settle, then rebuild.
    private func scheduleRestart(attempt: Int = 0) {
        guard running else { return }
        restartGeneration += 1
        let generation = restartGeneration
        controlQueue.asyncAfter(deadline: .now() + (attempt == 0 ? 0.3 : 1.0)) { [weak self] in
            guard let self, self.running, generation == self.restartGeneration else { return }
            self.restart(attempt: attempt)
        }
    }

    private func restart(attempt: Int) {
        let current = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice).flatMap(deviceUID)
        if aggregateID != unknown, current == outputUID { return }
        stopDevices()
        do {
            try startDevices()
            print("[Minutes] System audio capture moved to the new output device.")
            onStatusChange?(nil)
        } catch {
            print("[Minutes] System audio restart failed (attempt \(attempt + 1)): \(error)")
            if attempt < 3 {
                scheduleRestart(attempt: attempt + 1)
            } else {
                onStatusChange?("Minutes lost your Mac's audio when the output device changed, so \"Them\" isn't being transcribed. \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Conversion

/// Downmixes any PCM buffer to mono and resamples it to the format the
/// speech analyzer wants. Not thread-safe; each stream owns one.
final class MonoResampler {
    let outputFormat: AVAudioFormat
    private(set) var lastRMS: Float = 0
    private var converter: AVAudioConverter?
    private var converterSampleRate: Double = 0

    init(outputFormat: AVAudioFormat) {
        self.outputFormat = outputFormat
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let mono = monoFloat(from: buffer) else { return nil }
        if converter == nil || converterSampleRate != mono.format.sampleRate {
            converter = AVAudioConverter(from: mono.format, to: outputFormat)
            converterSampleRate = mono.format.sampleRate
        }
        guard let converter else { return nil }
        let ratio = outputFormat.sampleRate / mono.format.sampleRate
        let capacity = AVAudioFrameCount(Double(mono.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        _ = converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return mono
        }
        if let error {
            print("[Minutes] Conversion error: \(error)")
            return nil
        }
        return out.frameLength > 0 ? out : nil
    }

    private func monoFloat(from buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = Int(buffer.frameLength)
        guard frames > 0,
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frames)),
              let dst = out.floatChannelData?[0] else { return nil }
        out.frameLength = AVAudioFrameCount(frames)
        let channels = Int(buffer.format.channelCount)

        if let src = buffer.floatChannelData {
            if buffer.format.isInterleaved {
                let p = src[0]
                if channels <= 2 {
                    for i in 0..<frames {
                        var sum: Float = 0
                        for c in 0..<channels { sum += p[i * channels + c] }
                        dst[i] = sum / Float(channels)
                    }
                } else {
                    for i in 0..<frames { dst[i] = p[i * channels] }
                }
            } else if channels == 2 {
                for i in 0..<frames { dst[i] = (src[0][i] + src[1][i]) * 0.5 }
            } else {
                // Mono, or a multi-channel input (an audio interface): channel 0.
                dst.update(from: src[0], count: frames)
            }
        } else if let src = buffer.int16ChannelData {
            let stride = buffer.format.isInterleaved ? channels : 1
            let p = src[0]
            for i in 0..<frames { dst[i] = Float(p[i * stride]) / 32768 }
        } else if let src = buffer.int32ChannelData {
            let stride = buffer.format.isInterleaved ? channels : 1
            let p = src[0]
            for i in 0..<frames { dst[i] = Float(p[i * stride]) / 2_147_483_648 }
        } else {
            return nil
        }

        var rms: Float = 0
        vDSP_rmsqv(dst, 1, &rms, vDSP_Length(frames))
        lastRMS = rms
        return out
    }
}

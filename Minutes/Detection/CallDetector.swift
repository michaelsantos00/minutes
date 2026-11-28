import Foundation
import CoreAudio
import AppKit
import Observation

/// An app Minutes keeps an eye on. When it starts using the mic (or the
/// speakers, if chosen) a call has probably started.
struct WatchedApp: Codable, Identifiable, Hashable {
    var id: String { bundleID }
    var bundleID: String
    var name: String
    var onMic: Bool = true
    var onSpeakers: Bool = false
}

/// Reads which processes are using audio input/output right now
/// (Core Audio process objects, macOS 14.2+). This only sees *whether* an
/// app is using the mic or speakers — never the audio itself.
enum AudioProcesses {
    struct Client {
        let pid: pid_t
        let bundleID: String
        let input: Bool
        let output: Bool
    }

    static func snapshot() -> [Client] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }

        return ids.compactMap { id in
            let input = uint32(id, kAudioProcessPropertyIsRunningInput) != 0
            let output = uint32(id, kAudioProcessPropertyIsRunningOutput) != 0
            guard input || output else { return nil }
            return Client(pid: pid_t(bitPattern: uint32(id, kAudioProcessPropertyPID)),
                          bundleID: string(id, kAudioProcessPropertyBundleID) ?? "",
                          input: input,
                          output: output)
        }
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}

@MainActor @Observable
final class CallDetector {
    struct ActiveApp: Identifiable, Hashable {
        let id: String
        let name: String
        var mic: Bool
        var speakers: Bool
    }

    struct Event: Identifiable {
        let id = UUID()
        let date: Date
        let text: String
    }

    var watched: [WatchedApp]
    private(set) var active: [ActiveApp] = []
    private(set) var log: [Event] = []

    /// The watched app whose call started the current recording.
    @ObservationIgnored var sourceApp: String?
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var previous: [String: ActiveApp] = [:]
    @ObservationIgnored private var triggeredSince: [String: Date] = [:]
    @ObservationIgnored private var quietSince: [String: Date] = [:]
    @ObservationIgnored private var prompted: Set<String> = []
    @ObservationIgnored private var sourceQuietSince: Date?
    @ObservationIgnored private var nameCache: [String: String] = [:]

    static let candidates: [WatchedApp] = [
        WatchedApp(bundleID: "us.zoom.xos", name: "Zoom"),
        WatchedApp(bundleID: "com.microsoft.teams2", name: "Microsoft Teams"),
        WatchedApp(bundleID: "com.google.Chrome", name: "Google Chrome"),
        WatchedApp(bundleID: "com.apple.Safari", name: "Safari"),
        WatchedApp(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge"),
        WatchedApp(bundleID: "company.thebrowser.Browser", name: "Arc"),
        WatchedApp(bundleID: "com.brave.Browser", name: "Brave"),
        WatchedApp(bundleID: "com.tinyspeck.slackmacgap", name: "Slack"),
        WatchedApp(bundleID: "com.hnc.Discord", name: "Discord"),
        WatchedApp(bundleID: "com.apple.FaceTime", name: "FaceTime"),
        WatchedApp(bundleID: "Cisco-Systems.Spark", name: "Webex"),
    ]

    private static let storageKey = "watchedApps"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([WatchedApp].self, from: data) {
            watched = saved
        } else {
            watched = Self.candidates.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
        }
    }

    // MARK: Watch list

    func saveWatched() {
        if let data = try? JSONEncoder().encode(watched) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    func watch(_ active: ActiveApp) {
        guard !watched.contains(where: { $0.bundleID == active.id }) else { return }
        watched.append(WatchedApp(bundleID: active.id, name: active.name))
        saveWatched()
    }

    func unwatch(_ bundleID: String) {
        watched.removeAll { $0.bundleID == bundleID }
        saveWatched()
    }

    func addAppFromPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose an app to watch for calls"
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        guard !watched.contains(where: { $0.bundleID == bundleID }) else { return }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        watched.append(WatchedApp(bundleID: bundleID, name: name))
        saveWatched()
    }

    func state(for bundleID: String) -> ActiveApp? {
        active.first { $0.id == bundleID }
    }

    // MARK: Monitoring

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private func poll() {
        let me = ProcessInfo.processInfo.processIdentifier
        let myBundle = Bundle.main.bundleIdentifier ?? ""
        var current: [String: ActiveApp] = [:]
        for client in AudioProcesses.snapshot() {
            guard client.pid != me, client.bundleID != myBundle else { continue }
            let (id, name) = identity(for: client)
            var entry = current[id] ?? ActiveApp(id: id, name: name, mic: false, speakers: false)
            entry.mic = entry.mic || client.input
            entry.speakers = entry.speakers || client.output
            current[id] = entry
        }

        let watchedIDs = Set(watched.map(\.bundleID))
        for id in Set(current.keys).union(previous.keys) where watchedIDs.contains(id) {
            let before = previous[id], now = current[id]
            let name = now?.name ?? before?.name ?? id
            if now?.mic == true, before?.mic != true { record("\(name) started using the microphone") }
            if now?.mic != true, before?.mic == true { record("\(name) stopped using the microphone") }
            if now?.speakers == true, before?.speakers != true { record("\(name) started playing audio") }
            if now?.speakers != true, before?.speakers == true { record("\(name) stopped playing audio") }
        }
        previous = current
        let sorted = current.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if sorted != active { active = sorted }

        let mode = AppSettings.current.callDetection
        guard mode != "off" else { return }
        checkForCallStart(current, mode: mode)
        checkForCallEnd(current)
    }

    private func checkForCallStart(_ current: [String: ActiveApp], mode: String) {
        let now = Date()
        for w in watched {
            let state = current[w.bundleID]
            let inCall = (w.onMic && state?.mic == true) || (w.onSpeakers && state?.speakers == true)
            guard inCall else {
                triggeredSince[w.bundleID] = nil
                if quietSince[w.bundleID] == nil { quietSince[w.bundleID] = now }
                // Once the app has been quiet for a while, the next use is a new call.
                if let quiet = quietSince[w.bundleID], now.timeIntervalSince(quiet) > 30 { prompted.remove(w.bundleID) }
                continue
            }
            quietSince[w.bundleID] = nil
            let since = triggeredSince[w.bundleID] ?? now
            triggeredSince[w.bundleID] = since
            // Ignore blips (a notification sound, a mic check) shorter than 2 seconds.
            guard now.timeIntervalSince(since) >= 2, !prompted.contains(w.bundleID),
                  let app, !app.recorder.isBusy else { continue }
            prompted.insert(w.bundleID)
            record("Call detected in \(w.name)")

            let event = app.calendar.currentEvent()
            if mode == "auto" {
                app.startFromDetection(w.bundleID, openWindow: false)
                Notifier.shared.post(
                    title: "Recording \(event.map { "“\($0.title)”" } ?? "your \(w.name) call")",
                    body: AppSettings.current.autoStop
                        ? "Minutes will stop when the call ends."
                        : "Stop it from the menu bar when you're done.")
            } else {
                Notifier.shared.callDetected(appID: w.bundleID, appName: w.name, eventTitle: event?.title)
            }
        }
    }

    private func checkForCallEnd(_ current: [String: ActiveApp]) {
        guard let app else { return }
        guard let source = sourceApp else { return }
        guard app.recorder.isBusy else {
            sourceApp = nil
            sourceQuietSince = nil
            return
        }
        guard AppSettings.current.autoStop, app.recorder.isRecording else { return }
        let state = current[source]
        // Speakers count too, so muting yourself doesn't end the recording.
        if state?.mic == true || state?.speakers == true {
            sourceQuietSince = nil
            return
        }
        let now = Date()
        guard let quiet = sourceQuietSince else {
            sourceQuietSince = now
            return
        }
        if now.timeIntervalSince(quiet) >= 20 {
            let name = watched.first { $0.bundleID == source }?.name ?? "The"
            record("\(name) call ended — stopped recording")
            sourceApp = nil
            sourceQuietSince = nil
            app.stopRecording()
            Notifier.shared.post(title: "Call ended", body: "Minutes stopped recording and is writing up your notes.")
        }
    }

    private func record(_ text: String) {
        log.insert(Event(date: Date(), text: text), at: 0)
        if log.count > 50 { log.removeLast(log.count - 50) }
    }

    // MARK: Identity

    /// Maps helper processes (e.g. com.google.Chrome.helper) to their app.
    private func identity(for client: AudioProcesses.Client) -> (String, String) {
        var bundle = client.bundleID
        if bundle.isEmpty, let running = NSRunningApplication(processIdentifier: client.pid)?.bundleIdentifier {
            bundle = running
        }
        // Safari plays and records web audio in WebKit's GPU process.
        if bundle.hasPrefix("com.apple.WebKit") { bundle = "com.apple.Safari" }
        if let w = watched.first(where: { bundle == $0.bundleID || bundle.hasPrefix($0.bundleID + ".") }) {
            return (w.bundleID, w.name)
        }
        if bundle.isEmpty {
            var buffer = [CChar](repeating: 0, count: 256)
            let name = proc_name(client.pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : "Process \(client.pid)"
            return ("process:" + name, name)
        }
        let parent = parentBundle(bundle)
        return (parent, displayName(for: parent, pid: client.pid))
    }

    private func parentBundle(_ bundle: String) -> String {
        var parts = bundle.split(separator: ".").map(String.init)
        while parts.count > 2 {
            let candidate = parts.joined(separator: ".")
            if !candidate.lowercased().contains("helper"),
               NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate) != nil {
                return candidate
            }
            parts.removeLast()
        }
        return bundle
    }

    private func displayName(for bundle: String, pid: pid_t) -> String {
        if let cached = nameCache[bundle] { return cached }
        var name = bundle
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        } else if let running = NSRunningApplication(processIdentifier: pid)?.localizedName {
            name = running
        }
        nameCache[bundle] = name
        return name
    }
}

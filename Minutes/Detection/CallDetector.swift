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

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var previous: [String: ActiveApp] = [:]
    @ObservationIgnored private var triggeredSince: [String: Date] = [:]
    @ObservationIgnored private var quietSince: [String: Date] = [:]
    @ObservationIgnored private var prompted: Set<String> = []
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

        // Ending a recording doesn't depend on how it started.
        app?.meetingEnd.check(current, watched: watched)
        let mode = AppSettings.current.callDetection
        guard mode != "off" else { return }
        checkForCallStart(current, mode: mode)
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
                app.startFromDetection(w.bundleID, automatically: true)
                let ending = switch AppSettings.current.meetingEnd {
                case .ask: "Minutes will ask to stop when the call ends."
                case .stop: "Minutes will stop when the call ends."
                case .off: "Stop it from the menu bar when you're done."
                }
                Notifier.shared.post(
                    title: "Recording \(event.map { "“\($0.title)”" } ?? "your \(w.name) call")",
                    body: ending)
            } else {
                Notifier.shared.callDetected(appID: w.bundleID, appName: w.name, eventTitle: event?.title)
            }
        }
    }

    func record(_ text: String) {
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

// MARK: - Meeting end

/// What to do when a recorded meeting seems to be over.
enum MeetingEndAction: String, CaseIterable {
    /// A popup asks whether to stop.
    case ask
    /// The popup counts down, then the recording stops.
    case stop
    /// Keep recording until told otherwise.
    case off
}

/// Decides when the meeting being recorded seems to be over: the watched
/// app its call was in stopped using the mic and speakers, or no one has
/// said anything for a while. Free of the app, so the self-test can run it
/// on a made-up timeline.
struct MeetingEndRules {
    enum Reason: Equatable {
        /// The app the call was in stopped using the mic and speakers.
        case callEnded(app: String)
        /// No words for this many minutes.
        case quiet(minutes: Int)
    }

    /// A watched app using audio at one moment.
    struct App {
        var name: String
        /// In a call by its watch settings (the mic, or the speakers if chosen).
        var inCall: Bool
        /// Using the mic or the speakers at all. A call you've muted yourself
        /// in still plays the others, so this keeps it going.
        var busy: Bool
    }

    /// How long an app has to be quiet before its call counts as over.
    static let callGrace: TimeInterval = 10
    /// How long an app has to be in a call during the recording before it
    /// counts as the meeting's call, so a mic check or a voice search doesn't.
    static let minimumCall: TimeInterval = 20

    private struct Call {
        var name: String
        var time: TimeInterval = 0
        var quietSince: Date?
    }

    private var calls: [String: Call] = [:]
    private var lastStep: Date?
    /// The calls whose end the current reason is about.
    private var ended: Set<String> = []
    /// Silence only counts after words heard later than this.
    private var quietFloor = Date.distantPast
    private(set) var reason: Reason?
    /// When `reason` appeared.
    private(set) var since: Date?

    /// `callApp` is the watched app whose call started the recording; it
    /// counts as the meeting's call from the start.
    init(callApp: String? = nil, name: String = "") {
        if let callApp { calls[callApp] = Call(name: name, time: Self.minimumCall) }
    }

    /// Moves time on to `now`. `apps` holds the watched apps using audio,
    /// `lastWords` when anyone last said something, and `quietMinutes` the
    /// silence that ends a meeting (0 = never).
    mutating func step(now: Date, apps: [String: App], lastWords: Date?, quietMinutes: Int) {
        // Time asleep doesn't count as time in a call.
        let elapsed = lastStep.map { min(max(now.timeIntervalSince($0), 0), 5) } ?? 0
        lastStep = now
        for (id, app) in apps where app.inCall {
            calls[id, default: Call(name: app.name)].time += elapsed
        }
        for id in Array(calls.keys) {
            if let app = apps[id] { calls[id]?.name = app.name }
            if apps[id]?.busy == true {
                calls[id]?.quietSince = nil
            } else if calls[id]?.quietSince == nil {
                calls[id]?.quietSince = now
            }
        }

        // Take back a reason that no longer holds.
        switch reason {
        case .callEnded:
            if ended.contains(where: { apps[$0]?.busy == true }) { clear() }
        case .quiet:
            if let lastWords, let since, lastWords > since { clear() }
        case nil:
            break
        }
        guard reason == nil else { return }

        let meetingCalls = calls.filter { $0.value.time >= Self.minimumCall }
        let allOver = meetingCalls.values.allSatisfy { call in
            call.quietSince.map { now.timeIntervalSince($0) >= Self.callGrace } ?? false
        }
        if !meetingCalls.isEmpty, allOver,
           let main = meetingCalls.max(by: { $0.value.time < $1.value.time }) {
            reason = .callEnded(app: main.value.name)
            ended = Set(meetingCalls.keys)
            since = now
            return
        }

        // Silence ends a meeting only after someone has spoken, and never
        // while a call is still going on (people can be quiet on a call).
        let callGoingOn = apps.values.contains(where: \.inCall)
            || meetingCalls.values.contains { $0.quietSince == nil }
        if quietMinutes > 0, !callGoingOn, let lastWords, lastWords > quietFloor,
           now.timeIntervalSince(lastWords) >= TimeInterval(quietMinutes * 60) {
            reason = .quiet(minutes: quietMinutes)
            since = now
        }
    }

    /// "Keep recording": forget the calls that ended (a new call in the same
    /// app counts afresh), or count silence again only after new words.
    mutating func keep(now: Date) {
        switch reason {
        case .callEnded:
            for id in ended { calls[id] = nil }
        case .quiet:
            quietFloor = now
        case nil:
            break
        }
        clear()
    }

    private mutating func clear() {
        reason = nil
        since = nil
        ended = []
    }
}

/// Watches a recording for the end of its meeting and shows the popup that
/// asks whether to stop, or counts down to stopping (setting `meetingEnd`).
@MainActor @Observable
final class MeetingEndMonitor {
    enum Card: Equatable {
        /// The meeting seems over. With a deadline, the recording stops then.
        case ending(MeetingEndRules.Reason, deadline: Date?)
        /// Stopped from the popup, or by its countdown.
        case stopped(automatically: Bool)
    }

    static let countdown: TimeInterval = 15

    private(set) var card: Card?
    private(set) var meetingTitle = ""
    /// How long the meeting had been recorded when the popup appeared.
    private(set) var recordedFor: TimeInterval = 0
    /// Notes get written once the recording stops.
    private(set) var notesComing = false

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var rules = MeetingEndRules()
    @ObservationIgnored private var pendingCallApp: String?
    @ObservationIgnored private var recordingStarted: Date?
    @ObservationIgnored private var meetingID: UUID?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private lazy var panel = MeetingEndPanel(monitor: self)

    /// Call just before a recording starts. `callApp` is the watched app
    /// whose call started it, if call detection did.
    func recordingWillStart(callApp: String?) {
        pendingCallApp = callApp
    }

    /// Called on every call-detector poll with the apps using audio now.
    func check(_ current: [String: CallDetector.ActiveApp], watched: [WatchedApp]) {
        guard let app else { return }
        let recorder = app.recorder
        guard recorder.isRecording, let started = recorder.startedAt else {
            recordingStarted = nil
            if case .ending = card { show(nil) }
            return
        }
        if started != recordingStarted {
            // A new recording (or a resumed one): start over.
            recordingStarted = started
            let source = pendingCallApp
            pendingCallApp = nil
            rules = MeetingEndRules(callApp: source, name: watched.first { $0.bundleID == source }?.name ?? "")
            if card != nil { show(nil) }
        }
        let settings = AppSettings.current
        guard settings.meetingEnd != .off else {
            if case .ending = card { show(nil) }
            return
        }

        var apps: [String: MeetingEndRules.App] = [:]
        for w in watched {
            guard let state = current[w.bundleID] else { continue }
            apps[w.bundleID] = MeetingEndRules.App(
                name: w.name,
                inCall: (w.onMic && state.mic) || (w.onSpeakers && state.speakers),
                busy: state.mic || state.speakers)
        }
        let before = rules.reason
        rules.step(now: Date(), apps: apps, lastWords: recorder.lastWordsAt, quietMinutes: settings.quietMinutes)
        guard rules.reason != before else { return }

        guard let reason = rules.reason else {
            app.detector.record("The meeting picked up again")
            show(nil)
            return
        }
        meetingID = recorder.meetingID
        let meeting = meetingID.flatMap { app.store[$0] }
        meetingTitle = meeting?.displayTitle ?? ""
        recordedFor = (meeting?.duration ?? 0) + Date().timeIntervalSince(started)
        let automatic = settings.meetingEnd == .stop
        app.detector.record("\(Self.describe(reason)) — \(automatic ? "stopping soon" : "asked whether to stop")")
        show(.ending(reason, deadline: automatic ? Date().addingTimeInterval(Self.countdown) : nil))
    }

    func stopNow(automatically: Bool = false) {
        guard let app, app.recorder.isRecording, case .ending(let reason, _) = card else { return }
        app.detector.record("\(Self.describe(reason)) — stopped recording")
        let settings = AppSettings.current
        notesComing = settings.autoEnhance && settings.llmConfigured
        show(.stopped(automatically: automatically))
        app.stopRecording()
    }

    func keepRecording() {
        rules.keep(now: Date())
        app?.detector.record("Kept recording")
        show(nil)
    }

    func showMeeting() {
        if let app, let meetingID {
            app.store.selectedID = meetingID
            app.showWindow()
        }
        show(nil)
    }

    func dismiss() {
        show(nil)
    }

    func dismissStoppedCard(for id: UUID) {
        if meetingID == id, case .stopped = card { show(nil) }
    }

    /// The recording was stopped some other way.
    func recordingStopped() {
        if case .ending = card { show(nil) }
    }

    static func describe(_ reason: MeetingEndRules.Reason) -> String {
        switch reason {
        case .callEnded(let app): return "\(app.isEmpty ? "The" : app) call ended"
        case .quiet(let minutes): return "Quiet for \(minutes) minutes"
        }
    }

    private func show(_ card: Card?) {
        self.card = card
        timer?.cancel()
        timer = nil
        switch card {
        case .ending(_, let deadline?):
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                self?.stopNow(automatically: true)
            }
        case .stopped(let automatically):
            // Stopped on its own: stay up for whoever comes back to the Mac.
            guard !automatically else { break }
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                self?.show(nil)
            }
        default:
            break
        }
        if card == nil { panel.hide() } else { panel.show() }
    }

    #if DEBUG
    /// Puts the popup into a state without a recording, for the self-test.
    func preview(_ card: Card, title: String, recordedFor: TimeInterval, notesComing: Bool) {
        self.card = card
        meetingTitle = title
        self.recordedFor = recordedFor
        self.notesComing = notesComing
    }

    /// Shows the real panel in `card`'s state and returns what it draws.
    func snapshotPanel(_ card: Card) async -> NSImage? {
        self.card = card
        panel.show()
        try? await Task.sleep(for: .milliseconds(600))
        let image = panel.snapshot()
        show(nil)
        return image
    }

    /// Shows the question and clicks Keep Recording on the real panel.
    /// Returns whether the click got through.
    func clickKeepOnPanel() async -> Bool {
        show(.ending(.callEnded(app: "Zoom"), deadline: nil))
        try? await Task.sleep(for: .milliseconds(600))
        panel.click(at: NSPoint(x: 175, y: 106))
        try? await Task.sleep(for: .milliseconds(300))
        let worked = card == nil
        show(nil)
        return worked
    }
    #endif
}

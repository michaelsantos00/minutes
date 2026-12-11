import SwiftUI
import AppKit
import AVFoundation
import EventKit
import UserNotifications

// MARK: - State

/// The welcome guide: which page is showing, and the microphone and Mac
/// audio check on the "Let Minutes listen" page.
@MainActor @Observable
final class Onboarding {
    enum Step: Int, CaseIterable, Comparable {
        case welcome, listen, transcribe, notes, speakers, calendar, extras, agents, done

        static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
    }

    private(set) var step: Step
    private(set) var forward = true
    /// When the page last changed, so Min hops.
    private(set) var changedAt = Date()
    /// For the self-test's pictures: nothing is asked for, downloaded,
    /// recorded or saved.
    let preview: Bool

    init(step: Step = .welcome, preview: Bool = false) {
        self.step = step
        self.preview = preview
    }

    func go(to next: Step) {
        guard next != step else { return }
        forward = next > step
        changedAt = Date()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { step = next }
    }

    func next() {
        if let step = Step(rawValue: step.rawValue + 1) { go(to: step) }
    }

    func back() {
        if let step = Step(rawValue: step.rawValue - 1) { go(to: step) }
    }

    // MARK: Listening check

    enum MacAudio: Equatable {
        case notStarted, listening, heard
        case failed(String)
    }

    var micStatus = Onboarding.microphoneAccess()
    /// 0…1, smoothed.
    var micLevel = 0.0
    var micHeard = false
    var micError: String?
    var macLevel = 0.0
    var macAudio = MacAudio.notStarted

    @ObservationIgnored private var mic: MicCapture?
    @ObservationIgnored private var mac: SystemAudioCapture?

    /// Microphone access, read the way it's asked for (`AVAudioApplication`).
    /// AVCaptureDevice's status can stay "not determined" in this process
    /// after the prompt is answered (seen on macOS 27), which left the Allow
    /// button in place after allowing.
    static func microphoneAccess() -> AVAuthorizationStatus {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return .authorized
        case .denied: return .denied
        default: return .notDetermined
        }
    }

    func allowMicrophone() async {
        guard !preview else { return }
        let granted = await AVAudioApplication.requestRecordPermission()
        micStatus = granted ? .authorized : Self.microphoneAccess()
        startListening()
    }

    /// Opens the microphone (if allowed) for the level meter. Also re-reads
    /// the permission, e.g. after a change in System Settings.
    func startListening() {
        guard !preview else { return }
        micStatus = Self.microphoneAccess()
        guard mic == nil, micStatus == .authorized, !(AppModel.shared?.recorder.isBusy ?? false) else { return }
        let capture = MicCapture()
        capture.onBuffer = { [weak self] buffer in
            let level = AudioMeter.level(of: buffer)
            Task { @MainActor in self?.hear(level, fromMac: false) }
        }
        do {
            try capture.start()
            mic = capture
            micError = nil
        } catch {
            micError = error.localizedDescription
        }
    }

    /// Starts listening to the Mac's sound (macOS asks the first time), then
    /// plays a test sound to hear.
    func allowMacAudio() {
        guard !preview, !(AppModel.shared?.recorder.isBusy ?? false) else { return }
        if mac == nil {
            let capture = SystemAudioCapture()
            capture.onBuffer = { [weak self] buffer in
                let level = AudioMeter.level(of: buffer)
                Task { @MainActor in self?.hear(level, fromMac: true) }
            }
            do {
                try capture.start()
                mac = capture
                if macAudio != .heard { macAudio = .listening }
            } catch {
                macAudio = .failed(error.localizedDescription)
                return
            }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
    }

    func stopListening() {
        mic?.stop()
        mic = nil
        mac?.stop()
        mac = nil
        micLevel = 0
        macLevel = 0
        if macAudio == .listening { macAudio = .notStarted }
    }

    private func hear(_ level: Double, fromMac: Bool) {
        if fromMac {
            guard mac != nil else { return }
            macLevel = max(level, macLevel * 0.75)
            if level > 0.3 { macAudio = .heard }
        } else {
            guard mic != nil else { return }
            micLevel = max(level, micLevel * 0.75)
            if level > 0.45 { micHeard = true }
        }
    }
}

enum AudioMeter {
    /// How loud an RMS level is, 0…1: -55 dB or quieter is 0, -10 dB is 1.
    static func level(rms: Float) -> Double {
        guard rms > 0 else { return 0 }
        let db = 20 * log10(Double(rms))
        return min(max((db + 55) / 45, 0), 1)
    }

    /// How loud a buffer is, 0…1: -55 dB or quieter is 0, -10 dB is 1.
    static func level(of buffer: AVAudioPCMBuffer) -> Double {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        let count = buffer.format.isInterleaved ? frames * Int(buffer.format.channelCount) : frames
        var sum = 0.0
        if let data = buffer.floatChannelData {
            let p = data[0]
            for i in 0..<count { sum += Double(p[i] * p[i]) }
        } else if let data = buffer.int16ChannelData {
            let p = data[0]
            for i in 0..<count {
                let v = Double(p[i]) / 32768
                sum += v * v
            }
        } else {
            return 0
        }
        let rms = (sum / Double(count)).squareRoot()
        let db = 20 * log10(max(rms, 1e-7))
        return min(max((db + 55) / 45, 0), 1)
    }
}

// MARK: - Window

/// The welcome guide: Min on the left, one page of setup on the right.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var guide: Onboarding

    /// The content, under the window's hidden title bar; the backgrounds
    /// run up behind it.
    static let size = CGSize(width: 880, height: 610)

    init(guide: Onboarding? = nil) {
        _guide = State(initialValue: guide ?? Onboarding())
    }

    var body: some View {
        HStack(spacing: 0) {
            OnboardingStage()
                .frame(width: 320)
                .background { StageBackground().ignoresSafeArea() }
            VStack(alignment: .leading, spacing: 0) {
                StepProgress(step: guide.step)
                    .padding(.bottom, 26)
                ZStack(alignment: .topLeading) {
                    page
                        .id(guide.step)
                        .transition(.asymmetric(
                            insertion: .offset(x: guide.forward ? 36 : -36).combined(with: .opacity),
                            removal: .opacity))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                footer
                    .padding(.top, 18)
            }
            .padding(.horizontal, 48)
            .padding(.top, 10)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay {
            if guide.step == .done && !reduceMotion {
                Confetti(since: guide.changedAt, origin: UnitPoint(x: 160 / Self.size.width, y: 0.62))
                    .ignoresSafeArea()
            }
        }
        .environment(guide)
        .onDisappear {
            guide.stopListening()
            if !guide.preview { app.welcomeFinished() }
        }
    }

    @ViewBuilder private var page: some View {
        switch guide.step {
        case .welcome: WelcomePage()
        case .listen: ListenPage()
        case .transcribe: TranscribePage()
        case .notes: NotesPage()
        case .speakers: SpeakersPage()
        case .calendar: CalendarPage()
        case .extras: ExtrasPage()
        case .agents: AgentsPage()
        case .done: DonePage()
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            switch guide.step {
            case .welcome:
                Button("Skip Setup", action: finish)
                    .buttonStyle(.link)
            case .done:
                EmptyView()
            default:
                Button("Back") { guide.back() }
            }
            Spacer()
            Button {
                if guide.step == .done { finish() } else { guide.next() }
            } label: {
                Text(primaryTitle)
                    .frame(minWidth: 110)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var primaryTitle: String {
        switch guide.step {
        case .welcome: return "Get Started"
        case .done: return "Start Using Minutes"
        default: return "Continue"
        }
    }

    private func finish() {
        guard !guide.preview else { return }
        dismissWindow(id: "welcome")
        app.showWindow()
    }
}

/// The left side: Min on warm paper, saying something about the page.
private struct OnboardingStage: View {
    @Environment(Onboarding.self) private var guide
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            VStack(spacing: -16) {
                Spacer(minLength: 40)
                SpeechBubble(text: line, instant: guide.preview)
                    .frame(maxWidth: 250)
                    .id(guide.step)
                    .transition(.scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
                    .zIndex(1)
                Min(pose: pose, level: level, thought: thought, since: guide.changedAt, size: 200)
                Spacer(minLength: 60)
            }
            .padding(.horizontal, 26)
        }
    }

    private var pose: Min.Pose {
        switch guide.step {
        case .welcome: return .wave
        case .listen: return .listen
        case .transcribe: return .think
        case .notes: return .write
        case .speakers, .calendar: return .point
        case .extras: return .wave
        case .agents: return .think
        case .done: return .celebrate
        }
    }

    private var level: Double {
        guard guide.step == .listen else { return 0 }
        if guide.preview { return 0.75 }
        return max(guide.micLevel, guide.macLevel)
    }

    private var thought: String? {
        guard guide.step == .transcribe else { return nil }
        let downloading = !app.models.speechDownloads.isEmpty || !app.models.parakeetDownloads.isEmpty
        return downloading ? "arrow.down" : "text.bubble"
    }

    private var line: String {
        switch guide.step {
        case .welcome:
            return "Hi, I'm Min! I'll help you set up Minutes. It only takes a couple of minutes."
        case .listen:
            if guide.macAudio == .heard && guide.micHeard { return "I can hear you and your Mac. Perfect!" }
            if guide.micHeard { return "I can hear you! Now let's check your Mac's sound." }
            return guide.micStatus == .authorized
                ? "Say hello! I stretch along with your voice."
                : "First, let me hear you and your Mac."
        case .transcribe:
            return "I write down what's said as it happens, right here on your Mac."
        case .notes:
            return "When the meeting ends, I turn it all into tidy notes."
        case .speakers:
            return "Who said what? I can tell voices apart."
        case .calendar:
            return "I can keep an eye on your calendar and your calls."
        case .extras:
            return "A few handy extras, if you like."
        case .agents:
            return "Your AI helpers can look things up in your meetings, if you let them."
        case .done:
            return "You're all set. Let's take some notes!"
        }
    }
}

private struct StageBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            scheme == .dark ? Color(red: 0.16, green: 0.12, blue: 0.15) : Brand.paper
            RadialGradient(colors: [Brand.coral.opacity(scheme == .dark ? 0.32 : 0.26), .clear],
                           center: UnitPoint(x: 0.25, y: 0.18), startRadius: 0, endRadius: 330)
            RadialGradient(colors: [Brand.raspberry.opacity(scheme == .dark ? 0.3 : 0.18), .clear],
                           center: UnitPoint(x: 0.85, y: 0.95), startRadius: 0, endRadius: 320)
            // A faint sound wave along the bottom, drifting.
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    var x: CGFloat = 6
                    while x < size.width {
                        let a = 0.5 + 0.5 * sin(Double(x) * 0.045 + t * 1.2)
                        let b = 0.5 + 0.5 * sin(Double(x) * 0.012 - t * 0.45)
                        let h = CGFloat(6 + 34 * a * b)
                        let rect = CGRect(x: x, y: size.height - 30 - h / 2, width: 4, height: h)
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Brand.coral.opacity(0.22)))
                        x += 9
                    }
                }
            }
        }
    }
}

/// What Min says, typed out a letter at a time.
private struct SpeechBubble: View {
    let text: String
    var instant = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0

    private var all: Bool { instant || reduceMotion }

    var body: some View {
        Text(typed)
            .font(.system(size: 15, weight: .medium, design: .rounded))
            .foregroundStyle(Brand.ink)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background {
                BubbleShape()
                    .fill(.white)
                    .shadow(color: Brand.ink.opacity(0.12), radius: 8, y: 3)
            }
            .task(id: text) {
                guard !all else {
                    shown = text.count
                    return
                }
                shown = 0
                for i in 1...max(text.count, 1) {
                    try? await Task.sleep(for: .milliseconds(24))
                    if Task.isCancelled { return }
                    shown = i
                }
            }
    }

    /// The whole text, with the part not typed yet invisible, so the bubble
    /// is its full size from the start and lines don't jump.
    private var typed: AttributedString {
        var s = AttributedString(text)
        let count = all ? text.count : min(shown, text.count)
        let cut = s.index(s.startIndex, offsetByCharacters: count)
        s[cut..<s.endIndex].foregroundColor = .clear
        return s
    }
}

private struct BubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path(roundedRect: rect, cornerRadius: 16, style: .continuous)
        let x = rect.midX - 6
        p.move(to: CGPoint(x: x - 9, y: rect.maxY - 1))
        p.addLine(to: CGPoint(x: x + 2, y: rect.maxY + 11))
        p.addLine(to: CGPoint(x: x + 9, y: rect.maxY - 1))
        p.closeSubpath()
        return p
    }
}

/// The mark's seven bars, lighting up as the guide goes on.
private struct StepProgress: View {
    let step: Onboarding.Step

    /// The mark's seven bars, spread over the steps.
    private var lit: Int {
        Int((Double(step.rawValue) / Double(Onboarding.Step.allCases.count - 1) * Double(Brand.bars.count)).rounded())
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(alignment: .center, spacing: 4) {
                ForEach(0..<Brand.bars.count, id: \.self) { i in
                    Capsule()
                        .fill(i < lit ? AnyShapeStyle(Brand.blend(Double(i) / 6)) : AnyShapeStyle(Color.secondary.opacity(0.22)))
                        .frame(width: 5, height: 6 + Brand.bars[i] * 36)
                        .scaleEffect(y: i == lit - 1 ? 1.12 : 1, anchor: .center)
                }
            }
            .frame(height: 30)
            .animation(.spring(response: 0.5, dampingFraction: 0.55), value: lit)
            if step != .welcome {
                Text(step == .done ? "All done" : "Step \(step.rawValue) of \(Onboarding.Step.allCases.count - 2)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step == .welcome ? "Welcome" : "Step \(step.rawValue) of \(Onboarding.Step.allCases.count - 2)")
    }
}

// MARK: - Building blocks

private struct PageTitle: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.display(30))
            Text(detail)
                .font(.system(size: 14))
                .lineSpacing(3)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }
}

private enum SetupStatus {
    case done, todo, problem, off

    var tint: Color {
        switch self {
        case .done: return .green
        case .todo: return .accentColor
        case .problem: return .orange
        case .off: return .secondary
        }
    }
}

/// One thing to set up: an icon, what it is, where it stands, and a button.
private struct SetupRow<Accessory: View>: View {
    let icon: String
    let title: String
    let detail: String
    var status: SetupStatus = .todo
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                Circle().fill(status.tint.opacity(0.14))
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(status.tint)
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    if status == .done {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                Text(detail)
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: status == .done)
    }
}

/// One of a few choices, with more controls under it while it's chosen.
private struct ChoiceCard<Extra: View>: View {
    let selected: Bool
    let icon: String
    let title: String
    let detail: String
    var badge: String?
    let choose: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: choose) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(title).font(.system(size: 14, weight: .semibold))
                            if let badge {
                                Text(badge)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        Text(detail)
                            .font(.system(size: 12.5))
                            .lineSpacing(2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.45))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if selected {
                VStack(alignment: .leading, spacing: 8) { extra }
                    .padding(.leading, 40)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1))
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: selected)
    }
}

/// A download: a button, then progress, then "Downloaded".
private struct DownloadLine: View {
    let name: String
    let bytes: Int64?
    let installed: Bool
    let fraction: Double?
    var error: String?
    let start: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if installed {
                Label("\(name) is downloaded", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else if let fraction {
                HStack(spacing: 10) {
                    ProgressView(value: fraction)
                        .frame(maxWidth: 200)
                    Text("\(Int(fraction * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Cancel", action: cancel)
                        .buttonStyle(.link)
                }
                Text("Keeps going in the background if you move on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button(action: start) {
                    Label("Download \(name)" + (bytes.map { " · \(Fmt.bytes($0))" } ?? ""), systemImage: "arrow.down.circle")
                }
            }
            if let error, !installed, fraction == nil {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: installed)
    }
}

/// A row of bars that light up with a sound level.
private struct SetupLevel: View {
    let level: Double

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<24, id: \.self) { i in
                let on = Double(i) < level * 24
                Capsule()
                    .fill(on ? AnyShapeStyle(Brand.blend(Double(i) / 23)) : AnyShapeStyle(Color.secondary.opacity(0.18)))
                    .frame(width: 5, height: on ? 16 : 10)
            }
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }
}

private func openPrivacySettings(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Pages

private struct WelcomePage: View {
    @Environment(Onboarding.self) private var guide
    @AppStorage(AppSettings.Key.userName) private var userName = NSFullUserName()
    @State private var appeared = false

    private let features: [(String, String, String)] = [
        ("waveform", "Records both sides of a call", "Your microphone and your Mac's sound. It never joins the call."),
        ("text.bubble", "Writes it down as you talk", "The transcript appears live, made on your Mac."),
        ("list.bullet.clipboard", "Notes when it ends", "A summary, decisions and action items, ready to share."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            PageTitle("Welcome to Minutes", "Private meeting notes, written on your Mac.")
            VStack(alignment: .leading, spacing: 20) {
                ForEach(Array(features.enumerated()), id: \.offset) { i, feature in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: feature.0)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.gradient))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(feature.1).font(.system(size: 14, weight: .semibold))
                            Text(feature.2).font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    }
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 14)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8).delay(0.15 + Double(i) * 0.12), value: appeared)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("What's your name?").font(.system(size: 14, weight: .semibold))
                TextField("Your name", text: $userName)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 300)
                Text("Your lines and your action items are written under it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .opacity(appeared ? 1 : 0)
            .animation(.easeOut(duration: 0.4).delay(0.55), value: appeared)
        }
        .onAppear { appeared = true }
    }
}

private struct ListenPage: View {
    @Environment(Onboarding.self) private var guide
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle("Let Minutes listen",
                      "Minutes records your microphone as “Me” and your Mac's sound, the other people on the call, as “Them”. It doesn't join calls or change how you sound.")
            if app.recorder.isBusy {
                Label("A meeting is recording. Try this once it ends.", systemImage: "record.circle")
                    .foregroundStyle(.orange)
            }
            SetupRow(icon: "mic.fill", title: "Your microphone", detail: micDetail, status: micStatus) {
                switch guide.micStatus {
                case .notDetermined:
                    Button("Allow") { Task { await guide.allowMicrophone() } }
                case .denied, .restricted:
                    Button("Open Settings") { openPrivacySettings("Privacy_Microphone") }
                default:
                    EmptyView()
                }
            }
            if guide.micStatus == .authorized && !app.recorder.isBusy {
                SetupLevel(level: guide.preview ? 0.62 : guide.micLevel)
                    .padding(.leading, 60)
            }
            SetupRow(icon: "speaker.wave.2.fill", title: "Your Mac's sound", detail: macDetail, status: macStatus) {
                switch guide.macAudio {
                case .notStarted:
                    Button("Allow") { guide.allowMacAudio() }
                case .listening, .heard:
                    Button("Play Test Sound") { guide.allowMacAudio() }
                case .failed:
                    Button("Open Settings") { openPrivacySettings("Privacy_ScreenCapture") }
                }
            }
            .disabled(app.recorder.isBusy)
            if guide.macAudio != .notStarted && !app.recorder.isBusy {
                SetupLevel(level: guide.preview ? 0.4 : guide.macLevel)
                    .padding(.leading, 60)
            }
            Text("macOS asks once for each. You can change them in System Settings › Privacy & Security.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { guide.startListening() }
        .onDisappear { guide.stopListening() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guide.startListening()
        }
    }

    private var micStatus: SetupStatus {
        switch guide.micStatus {
        case .authorized: return .done
        case .denied, .restricted: return .problem
        default: return .todo
        }
    }

    private var micDetail: String {
        switch guide.micStatus {
        case .authorized:
            if let error = guide.micError { return "Couldn't open the microphone: \(error)" }
            return guide.micHeard ? "Heard you loud and clear." : "Allowed. Say something to try it."
        case .denied, .restricted:
            return "Minutes isn't allowed to use it. Turn Minutes on under Microphone."
        default:
            return "For your side of the conversation."
        }
    }

    private var macStatus: SetupStatus {
        switch guide.macAudio {
        case .heard: return .done
        case .failed: return .problem
        default: return .todo
        }
    }

    private var macDetail: String {
        switch guide.macAudio {
        case .notStarted:
            return "For everyone else on the call. Minutes plays a short sound to check."
        case .listening:
            return "Listening for the test sound. If macOS asked, allow it, then play the sound again."
        case .heard:
            return "Minutes can hear your Mac."
        case .failed(let message):
            return "\(message) Allow Minutes under Screen & System Audio Recording."
        }
    }
}

private struct TranscribePage: View {
    @Environment(Onboarding.self) private var guide
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.speechEngine) private var engine = SpeechEngine.apple.setting
    @AppStorage(AppSettings.Key.locale) private var localeID = ""
    /// The language Apple speech will use (resolved from "same as my Mac").
    @State private var languageID: String?

    private let parakeet = ParakeetModel.ultra

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle("How should Minutes transcribe?", "Both run on your Mac, so what's said never leaves it.")
            ChoiceCard(selected: engine == SpeechEngine.apple.setting, icon: "apple.logo", title: "Apple speech",
                       detail: "Built into macOS. Words appear as they're spoken. A small download for each language.",
                       badge: "Recommended", choose: { engine = SpeechEngine.apple.setting }) {
                Picker("Language", selection: $localeID) {
                    Text("Same as my Mac").tag("")
                    ForEach(app.models.languages) { Text($0.name).tag($0.id) }
                }
                .frame(maxWidth: 320)
                appleStatus
            }
            ChoiceCard(selected: engine == parakeet.rawValue, icon: "bird", title: parakeet.name,
                       detail: "\(parakeet.detail) Often better with names and accents.",
                       choose: { engine = parakeet.rawValue }) {
                DownloadLine(name: parakeet.name, bytes: parakeet.bytes,
                             installed: app.models.isInstalled(parakeet),
                             fraction: app.models.parakeetDownloads[parakeet],
                             error: app.models.parakeetError,
                             start: { if !guide.preview { app.models.downloadParakeet(parakeet) } },
                             cancel: { app.models.cancelParakeet(parakeet) })
                if !app.models.isInstalled(parakeet) {
                    Text("Until it's downloaded, Minutes uses Apple speech.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("More speech models are in Settings › Models.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task { app.models.refreshParakeet() }
        .task(id: localeID) {
            if app.models.languages.isEmpty { await app.models.refreshSpeech() }
            languageID = await SpeechModel.locale(preferred: localeID).identifier
        }
    }

    @ViewBuilder private var appleStatus: some View {
        if let id = languageID, let language = app.models.languages.first(where: { $0.id == id }) {
            if language.installed {
                Label("\(language.name) is ready", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                DownloadLine(name: language.name, bytes: nil, installed: false,
                             fraction: app.models.speechDownloads[id],
                             error: app.models.speechError,
                             start: { if !guide.preview { Task { await app.models.downloadSpeech(id) } } },
                             cancel: {})
                if app.models.speechDownloads[id] == nil {
                    Text("Or let it download when you first record.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct NotesPage: View {
    @Environment(Onboarding.self) private var guide
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.provider) private var provider = AppSettings.defaultProvider
    @AppStorage(AppSettings.Key.mlxModel) private var mlxModel = ""
    @AppStorage(AppSettings.Key.autoEnhance) private var autoEnhance = true
    @State private var choice = LocalLLM.catalog[0].id
    @State private var anthropicKey = Keychain.get(Keychain.anthropic) ?? ""
    @State private var apple = AppleModels.onDeviceStatus()

    /// The suggested models, then any other model already downloaded.
    private var choices: [(id: String, name: String, bytes: Int64)] {
        LocalLLM.catalog.map { ($0.id, $0.name, $0.bytes) }
            + app.models.mlxInstalled.filter { LocalLLM.entry($0.id) == nil }.map { ($0.id, LocalLLM.displayName($0.id), $0.bytes) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageTitle("Who writes your notes?",
                      "When a meeting ends, a language model turns the transcript into a summary, decisions and action items.")
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ChoiceCard(selected: provider == LLMClient.Provider.apple.rawValue, icon: "apple.intelligence",
                               title: "Apple Intelligence",
                               detail: apple.available ? "Built in and private: nothing leaves your Mac." : apple.message,
                               badge: apple.available ? "Recommended" : nil,
                               choose: { provider = LLMClient.Provider.apple.rawValue }) {
                        StatusLine(status: apple)
                            .font(.callout)
                    }
                    ChoiceCard(selected: provider == LLMClient.Provider.mlx.rawValue, icon: "cpu",
                               title: "An open model on your Mac",
                               detail: "Also private, often more thorough on long meetings. A one-time download.",
                               badge: apple.available ? nil : "Recommended",
                               choose: chooseMLX) {
                        Picker("Model", selection: $choice) {
                            ForEach(choices, id: \.id) { Text("\($0.name) · \(Fmt.bytes($0.bytes))").tag($0.id) }
                        }
                        .frame(maxWidth: 300)
                        .onChange(of: choice) { _, id in mlxModel = id }
                        if let detail = LocalLLM.entry(choice)?.detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        DownloadLine(name: LocalLLM.displayName(choice), bytes: choices.first { $0.id == choice }?.bytes,
                                     installed: app.models.mlxInstalled.contains { $0.id == choice },
                                     fraction: app.models.mlxDownloads[choice],
                                     error: app.models.mlxError,
                                     start: { if !guide.preview { app.models.downloadMLX(choice) } },
                                     cancel: { app.models.cancelMLX(choice) })
                    }
                    ChoiceCard(selected: provider == LLMClient.Provider.anthropic.rawValue, icon: "cloud",
                               title: "Claude, by Anthropic",
                               detail: "The transcript is sent to Anthropic to write the notes. Needs an API key.",
                               choose: { provider = LLMClient.Provider.anthropic.rawValue }) {
                        SecureField("API key", text: $anthropicKey)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 300)
                            .onChange(of: anthropicKey) { _, key in
                                if !guide.preview { Keychain.set(key, for: Keychain.anthropic) }
                            }
                        Link("Get an API key from the Claude Console",
                             destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                            .font(.callout)
                    }
                    HStack(spacing: 4) {
                        Text("Ollama, Private Cloud Compute and other servers are in")
                        SettingsLink { Text("Settings › AI") }
                            .buttonStyle(.link)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Toggle("Write up notes automatically when a meeting ends", isOn: $autoEnhance)
                        .padding(.top, 4)
                }
                .padding(2)
            }
            .scrollIndicators(.automatic)
        }
        .task {
            app.models.refreshMLX()
            apple = AppleModels.onDeviceStatus()
            if choices.contains(where: { $0.id == mlxModel }) { choice = mlxModel }
        }
    }

    private func chooseMLX() {
        provider = LLMClient.Provider.mlx.rawValue
        // Keep a model that's already downloaded; otherwise the one picked here.
        if !app.models.mlxInstalled.contains(where: { $0.id == mlxModel }) {
            mlxModel = choice
        }
    }
}

private struct SpeakersPage: View {
    @Environment(Onboarding.self) private var guide
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.separateSpeakers) private var separate = true
    @AppStorage(AppSettings.Key.recognizePeople) private var recognize = true

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageTitle("Who said what",
                      "After each call, Minutes tells the other voices apart and labels their lines. Name someone once and they're recognized in later calls.")
            SpeakerDemo(still: guide.preview)
            SetupRow(icon: "person.2.fill", title: "Tell speakers apart",
                     detail: "Uses a small speaker model (about 22 MB) on your Mac.",
                     status: separate ? .done : .off) {
                Toggle("Tell speakers apart", isOn: $separate)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if separate && app.models.speakerModelSize == nil {
                DownloadLine(name: "The speaker model", bytes: nil,
                             installed: false,
                             fraction: app.models.speakerDownload,
                             error: app.models.speakerError,
                             start: { if !guide.preview { app.models.downloadSpeakers() } },
                             cancel: { app.models.cancelSpeakers() })
                    .padding(.leading, 60)
            }
            SetupRow(icon: "person.crop.circle.badge.checkmark", title: "Recognize voices in other calls",
                     detail: "Keeps a voiceprint of the people you name, only on this Mac.",
                     status: separate && recognize ? .done : .off) {
                Toggle("Recognize voices in other calls", isOn: $recognize)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .disabled(!separate)
        }
        .task {
            app.models.refreshSpeakers()
            // It's on by default and tiny; fetch it now rather than after the first call.
            if separate, !guide.preview { app.models.downloadSpeakers() }
        }
        .onChange(of: separate) { _, on in
            if on, !guide.preview { app.models.downloadSpeakers() }
        }
    }
}

/// A few transcript lines whose labels turn from "Speaker 1" into names.
private struct SpeakerDemo: View {
    var still = false

    private let lines: [(String, String, Color, CGFloat)] = [
        ("Speaker 1", "Priya", .teal, 0.86),
        ("Me", "Me", .accentColor, 0.55),
        ("Speaker 2", "Dan", .orange, 0.72),
    ]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2.4)) { context in
            let named = still || Int(context.date.timeIntervalSinceReferenceDate / 2.4) % 2 == 1
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                    HStack(spacing: 10) {
                        Text(named ? line.1 : line.0)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(line.2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(line.2.opacity(0.14)))
                            .frame(width: 92, alignment: .leading)
                            .contentTransition(.interpolate)
                        GeometryReader { geo in
                            Capsule()
                                .fill(Color.secondary.opacity(0.18))
                                .frame(width: geo.size.width * line.3, height: 9)
                                .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: 20)
                    }
                    .animation(.spring(response: 0.45, dampingFraction: 0.75).delay(Double(i) * 0.08), value: named)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        }
        .accessibilityHidden(true)
    }
}

private struct CalendarPage: View {
    @Environment(Onboarding.self) private var guide
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.Key.useCalendar) private var useCalendar = true
    @AppStorage(AppSettings.Key.addNotesToCalendar) private var addNotes = false
    @AppStorage(AppSettings.Key.callDetection) private var callDetection = "notify"
    @State private var calendarStatus = EKEventStore.authorizationStatus(for: .event)
    @State private var notifications: UNAuthorizationStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle("Calendar and calls",
                      "Minutes can name meetings after your events and offer to record when a call starts.")
            SetupRow(icon: "calendar", title: "Your calendar", detail: calendarDetail, status: calendarRowStatus) {
                switch calendarStatus {
                case .notDetermined:
                    Button("Allow") { allowCalendar() }
                case .fullAccess:
                    EmptyView()
                default:
                    Button("Open Settings") { openPrivacySettings("Privacy_Calendars") }
                }
            }
            if calendarStatus == .fullAccess {
                Toggle(isOn: $addNotes) {
                    Text("Add the summary and action items to the meeting's event")
                    Text("Or to a new event, when the invitation isn't yours to change.")
                }
                .toggleStyle(.switch)
                .padding(.horizontal, 4)
            }
            SetupRow(icon: "phone.badge.waveform", title: "When a call starts",
                     detail: "In Zoom, Teams, Slack, FaceTime or a browser. Minutes only checks which apps use the mic and speakers.",
                     status: callDetection == "off" ? .off : .done) {
                Picker("When a call starts", selection: $callDetection) {
                    Text("Ask me").tag("notify")
                    Text("Record").tag("auto")
                    Text("Do nothing").tag("off")
                }
                .labelsHidden()
                .fixedSize()
            }
            if callDetection == "notify" {
                SetupRow(icon: "bell.badge.fill", title: "Notifications", detail: notificationDetail, status: notificationStatus) {
                    switch notifications {
                    case .notDetermined:
                        Button("Allow") { allowNotifications() }
                    case .denied:
                        Button("Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    default:
                        EmptyView()
                    }
                }
            }
        }
        .task { notifications = await Notifier.shared.authorizationStatus() }
    }

    private var calendarRowStatus: SetupStatus {
        switch calendarStatus {
        case .fullAccess: return .done
        case .notDetermined: return useCalendar ? .todo : .off
        default: return .problem
        }
    }

    private var calendarDetail: String {
        switch calendarStatus {
        case .fullAccess:
            return "Meetings get their event's title, and attendees are suggested when you name voices."
        case .notDetermined:
            return "For meeting titles, attendees' names and adding notes to events."
        default:
            return "Minutes isn't allowed to read your calendars. Turn on Full Access under Calendars."
        }
    }

    private var notificationStatus: SetupStatus {
        switch notifications {
        case .authorized, .provisional, .ephemeral: return .done
        case .denied: return .problem
        default: return .todo
        }
    }

    private var notificationDetail: String {
        switch notifications {
        case .authorized, .provisional, .ephemeral: return "Minutes can ask you when a call starts."
        case .denied: return "Notifications are off for Minutes, so it can't ask."
        default: return "So Minutes can ask whether to record."
        }
    }

    private func allowCalendar() {
        guard !guide.preview else { return }
        useCalendar = true
        Task {
            await app.calendar.activate()
            calendarStatus = EKEventStore.authorizationStatus(for: .event)
        }
    }

    private func allowNotifications() {
        guard !guide.preview else { return }
        Task {
            _ = await Notifier.shared.requestAuthorization()
            notifications = await Notifier.shared.authorizationStatus()
        }
    }
}

private struct ExtrasPage: View {
    @Environment(Onboarding.self) private var guide
    @Environment(AppModel.self) private var app
    @AppStorage(AppSettings.DictationKey.enabled) private var dictation = false
    @AppStorage(AppSettings.DictationKey.trigger) private var trigger = DictationTrigger.hold.rawValue
    @AppStorage(AppSettings.Key.keepAudio) private var keepAudio = true
    @State private var openAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
    @State private var loginMessage: String?
    @State private var shortcut = AppSettings.current.dictationShortcut
    @State private var trusted = TextInserter.isTrusted

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle("A few extras", "Turn these on now, or any time in Settings.")
            SetupRow(icon: "power", title: "Open at login",
                     detail: loginMessage ?? (LoginItem.needsApproval
                        ? "Allow Minutes in System Settings › General › Login Items to finish."
                        : "So call detection and dictation are always ready."),
                     status: openAtLogin ? .done : .off) {
                Toggle("Open at login", isOn: Binding(get: { openAtLogin }, set: setOpenAtLogin))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            SetupRow(icon: "keyboard", title: "Dictate anywhere",
                     detail: "Press a key in any app, speak, and the text appears where you're typing.",
                     status: dictation ? .done : .off) {
                Toggle("Dictate anywhere", isOn: $dictation)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if dictation {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Picker("Key", selection: shortcutBinding) {
                            ForEach(DictationShortcut.modifierKeys, id: \.self) { Text($0.title).tag($0) }
                            if shortcut.kind == .combo { Text(shortcut.title).tag(shortcut) }
                        }
                        .fixedSize()
                        Picker("Mode", selection: $trigger) {
                            ForEach(DictationTrigger.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    HStack(spacing: 8) {
                        Label(trusted ? "Accessibility access is on" : "Needs Accessibility access to paste for you",
                              systemImage: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(trusted ? Color.green : Color.orange)
                            .font(.callout)
                        if !trusted {
                            Button("Allow") {
                                guard !guide.preview else { return }
                                TextInserter.requestAccess()
                                TextInserter.openAccessibilitySettings()
                            }
                        }
                    }
                }
                .padding(.leading, 60)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            SetupRow(icon: "externaldrive", title: "Keep audio recordings",
                     detail: "Saves both sides of each meeting next to its notes.",
                     status: keepAudio ? .done : .off) {
                Toggle("Keep audio recordings", isOn: $keepAudio)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: dictation)
        .task {
            while !Task.isCancelled {
                trusted = TextInserter.isTrusted
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var shortcutBinding: Binding<DictationShortcut> {
        Binding(get: { shortcut }, set: { key in
            shortcut = key
            if !guide.preview { AppSettings.current.dictationShortcut = key }
        })
    }

    private func setOpenAtLogin(_ on: Bool) {
        guard !guide.preview else { return }
        loginMessage = LoginItem.set(on)
        openAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
    }
}

/// Lets AI apps read meetings: one switch, then one unified list of detected
/// apps plus "More…" opening the unified `ConnectAgentSheet`.
private struct AgentsPage: View {
    private enum SheetTarget: Identifiable {
        case catalog
        case direct(ConnectableAgent)

        var id: String {
            switch self {
            case .catalog: return "catalog"
            case .direct(let agent): return agent.id
            }
        }
    }

    @Environment(Onboarding.self) private var guide
    @Environment(AppModel.self) private var app
    @AppStorage(AgentSettings.Key.access) private var access = false
    @State private var connectedLocal: Set<AgentSetup.Client> = []
    @State private var problem: String?
    @State private var sheetTarget: SheetTarget?

    private var on: Bool { guide.preview || access }

    /// Detected flagship apps shown as quick-connect buttons (up to 4 so the
    /// welcome guide stays uncluttered).
    private var quickApps: [ConnectableAgent] {
        if guide.preview {
            return [.local(.claudeDesktop), .local(.chatGPT), .web(.grokBot), .local(.cursor)]
        }
        let candidates: [ConnectableAgent] = [
            .local(.claudeDesktop), .local(.chatGPT), .web(.grokBot), .web(.muse), .local(.cursor),
            .local(.claudeCode), .local(.museCode), .local(.vsCode), .local(.windsurf),
        ]
        let detected = candidates.filter { agent in
            switch agent {
            case .local(let client): return client.isInstalled
            case .web(let web): return web.appInstalled
            default: return false
            }
        }
        return Array(detected.prefix(4))
    }

    private var connectedNames: [String] {
        guard !guide.preview else { return [] }
        let local = AgentSetup.Client.allCases
            .filter { $0 != .other && connectedLocal.contains($0) }
            .map(\.title)
        return local + app.relay.connectors.map(\.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageTitle("Use your meetings with AI",
                      "Ask Claude, ChatGPT, Grok Bot, Muse, Cursor and other AI apps about your meetings — like “what did we decide about pricing?” Read-only, and private meetings stay hidden.")
            SetupRow(icon: "sparkle.magnifyingglass", title: "Let AI apps read your meetings",
                     detail: "Off until you turn it on. Change it any time in Settings › Integrations.",
                     status: on ? .done : .off) {
                Toggle("Let AI apps read your meetings", isOn: Binding(get: { on }, set: { if !guide.preview { access = $0 } }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if on {
                SetupRow(icon: "puzzlepiece.extension", title: "Connect your apps",
                         detail: connectDetail,
                         status: problem != nil ? .problem : (connectedNames.isEmpty ? .todo : .done)) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(quickApps) { agent in
                            let done = isConnected(agent)
                            Button {
                                connect(agent)
                            } label: {
                                Label(agent.title, systemImage: done ? "checkmark" : "plus")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .disabled(done)
                        }
                        Button {
                            if !guide.preview { sheetTarget = .catalog }
                        } label: {
                            Label(quickApps.isEmpty ? "Connect Apps…" : "More Apps…", systemImage: "ellipsis")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .fixedSize()
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: on)
        .sheet(item: $sheetTarget, onDismiss: refresh) { target in
            switch target {
            case .catalog:
                ConnectAgentSheet()
            case .direct(let agent):
                ConnectAgentSheet(initial: agent)
            }
        }
        .onAppear(perform: refresh)
    }

    private var connectDetail: String {
        if let problem { return problem }
        if !connectedNames.isEmpty {
            return "Connected: \(connectedNames.joined(separator: ", ")). Restart local apps if Minutes doesn't appear."
        }
        if quickApps.isEmpty {
            return "Claude, ChatGPT, Grok Bot, Cursor, Perplexity, n8n and more."
        }
        return "Connect installed apps in one click, or choose another. You can always add or remove apps in Settings."
    }

    private func isConnected(_ agent: ConnectableAgent) -> Bool {
        guard !guide.preview else { return false }
        switch agent {
        case .local(let client):
            return connectedLocal.contains(client)
        case .web(let web):
            return app.relay.connectors.contains { WebAgent.infer(fromConnectorName: $0.name) == web }
        case .customRemote:
            return false
        }
    }

    private func connect(_ agent: ConnectableAgent) {
        guard !guide.preview else { return }
        if case .local(let client) = agent, client.canAutoConnect {
            do {
                try AgentSetup.connect(client)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
            refresh()
        } else {
            sheetTarget = .direct(agent)
        }
    }

    private func refresh() {
        guard !guide.preview else { return }
        connectedLocal = Set(AgentSetup.Client.allCases.filter { $0.statusFile != nil && AgentSetup.isConnected($0) })
    }
}

private struct DonePage: View {
    @Environment(Onboarding.self) private var guide
    @Environment(AppModel.self) private var app
    @State private var calendarAllowed = EKEventStore.authorizationStatus(for: .event) == .fullAccess

    var body: some View {
        let settings = AppSettings.current
        VStack(alignment: .leading, spacing: 20) {
            PageTitle("You're all set", "Here's how Minutes is set up. You can change any of it in Settings.")
            VStack(spacing: 0) {
                summary("mic.fill", "Microphone",
                        guide.micStatus == .authorized ? "Allowed" : "Not allowed yet",
                        guide.micStatus == .authorized ? .done : .problem)
                summary("speaker.wave.2.fill", "Mac sound",
                        guide.macAudio == .heard ? "Heard" : "Checked when you first record",
                        guide.macAudio == .heard ? .done : .off)
                summary("text.bubble", "Transcription", speech.0, speech.1)
                summary("sparkles", "Notes", notes.0, notes.1)
                summary("person.2", "Speakers",
                        settings.separateSpeakers ? (app.models.speakerDownload.map { "Downloading… \(Int($0 * 100))%" } ?? "Told apart after each call") : "Off",
                        settings.separateSpeakers ? (app.models.speakerDownload == nil ? .done : .todo) : .off)
                summary("calendar", "Calendar", calendarAllowed ? "Connected" : "Not connected", calendarAllowed ? .done : .off)
                summary("phone.badge.waveform", "Calls", callText(settings.callDetection),
                        settings.callDetection == "off" ? .off : .done)
                summary("keyboard", "Dictation",
                        settings.dictationEnabled ? "\(settings.dictationTrigger == .hold ? "Hold" : "Press") \(settings.dictationShortcut.title)" : "Off",
                        settings.dictationEnabled ? .done : .off)
                summary("sparkle.magnifyingglass", "AI apps", agentsText, AgentSettings.accessOn ? .done : .off, last: true)
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            Text("Start a meeting with ⌘N or from the menu bar, or let Minutes notice your next call. This guide is in the Help menu.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { app.models.refreshParakeet(); app.models.refreshMLX() }
    }

    private var speech: (String, SetupStatus) {
        let setting = AppSettings.current.speechEngine
        if let model = ParakeetModel(rawValue: setting) {
            if let fraction = app.models.parakeetDownloads[model] { return ("\(model.name) · downloading… \(Int(fraction * 100))%", .todo) }
            if app.models.isInstalled(model) { return (model.name, .done) }
            return ("Apple speech, until \(model.name) is downloaded", .todo)
        }
        let downloading = app.models.speechDownloads.values.first
        return (downloading.map { "Apple speech · downloading… \(Int($0 * 100))%" } ?? "Apple speech", downloading == nil ? .done : .todo)
    }

    private var notes: (String, SetupStatus) {
        let settings = AppSettings.current
        switch settings.providerKind {
        case .mlx:
            let name = LocalLLM.displayName(settings.mlxModel)
            if let fraction = app.models.mlxDownloads[settings.mlxModel] { return ("\(name) · downloading… \(Int(fraction * 100))%", .todo) }
            return settings.llmConfigured ? (name, .done) : ("\(name) isn't downloaded yet", .problem)
        case .anthropic:
            return settings.llmConfigured ? ("Claude", .done) : ("Claude · add an API key in Settings › AI", .problem)
        case .apple:
            return settings.llmConfigured ? ("Apple Intelligence", .done) : (settings.llmNotConfiguredReason, .problem)
        default:
            return settings.llmConfigured ? (settings.providerKind.title, .done) : (settings.llmNotConfiguredReason, .problem)
        }
    }

    private var agentsText: String {
        guard AgentSettings.accessOn else { return "Off" }
        let local = AgentSetup.Client.allCases
            .filter { $0 != .other && $0.statusFile != nil && AgentSetup.isConnected($0) }
            .map(\.title)
        let names = local + app.relay.connectors.map(\.name)
        return names.isEmpty ? "Allowed · connect them in Settings › Integrations" : names.joined(separator: ", ")
    }

    private func callText(_ mode: String) -> String {
        switch mode {
        case "auto": return "Records when a call starts"
        case "off": return "Not watched"
        default: return "Asks when a call starts"
        }
    }

    private func summary(_ icon: String, _ title: String, _ value: String, _ status: SetupStatus, last: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                Text(title)
                    .font(.callout.weight(.medium))
                    .frame(width: 100, alignment: .leading)
                Text(value)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                Image(systemName: status == .done ? "checkmark.circle.fill" : status == .off ? "minus.circle" : "circle.dashed")
                    .foregroundStyle(status == .done ? Color.green : status == .problem ? Color.orange : Color.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            if !last { Divider().padding(.leading, 44) }
        }
    }
}

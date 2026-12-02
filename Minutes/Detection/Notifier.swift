import Foundation
import UserNotifications
import SwiftUI
import AppKit

/// Posts "call detected" notifications and handles the Start Recording
/// action. The "is the meeting over?" popup is `MeetingEndPanel`, below.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    var onStartRecording: ((String) -> Void)?
    var onOpen: (() -> Void)?

    private var center: UNUserNotificationCenter { .current() }
    private static let callCategory = "CALL_DETECTED"
    private static let startAction = "START_RECORDING"

    func setUp() {
        center.delegate = self
        let start = UNNotificationAction(identifier: Self.startAction, title: "Start Recording", options: [.foreground])
        let ignore = UNNotificationAction(identifier: "NOT_NOW", title: "Not Now", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.callCategory, actions: [start, ignore], intentIdentifiers: [], options: []),
        ])
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func callDetected(appID: String, appName: String, eventTitle: String?) {
        let content = UNMutableNotificationContent()
        if let eventTitle {
            content.title = "“\(eventTitle)” is starting"
            content.body = "\(appName) is using your microphone. Start recording?"
        } else {
            content.title = "\(appName) is using your microphone"
            content.body = "Looks like a call. Start recording and Minutes will write up the notes."
        }
        content.sound = .default
        content.categoryIdentifier = Self.callCategory
        content.userInfo = ["app": appID]
        center.add(UNNotificationRequest(identifier: "call-\(appID)", content: content, trigger: nil))
    }

    func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let content = response.notification.request.content
        let category = content.categoryIdentifier
        let appID = content.userInfo["app"] as? String ?? ""
        Task { @MainActor in
            if category == Self.callCategory,
               action == Self.startAction || action == UNNotificationDefaultActionIdentifier {
                self.onStartRecording?(appID)
            } else if action == UNNotificationDefaultActionIdentifier {
                self.onOpen?()
            }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}

// MARK: - Meeting end popup

/// The card in the top-right corner that asks whether to stop a recording
/// whose meeting seems over. It takes clicks without taking focus from the
/// app you're in, and stays on every Space, over full-screen apps too.
@MainActor
final class MeetingEndPanel {
    /// Room for the tallest card and its shadow; the rest is see-through
    /// and lets clicks through.
    static let size = NSSize(width: 400, height: 180)
    static let cardWidth: CGFloat = 352

    private let monitor: MeetingEndMonitor
    private var panel: NSPanel?

    init(monitor: MeetingEndMonitor) {
        self.monitor = monitor
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        guard !panel.isVisible else { return }
        place(panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    #if DEBUG
    /// Clicks the panel at `point` (from its top left) the way AppKit
    /// delivers a click to a window that isn't key, for the self-test.
    func click(at point: NSPoint) {
        guard let panel else { return }
        let location = NSPoint(x: point.x, y: Self.size.height - point.y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: panel.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                panel.sendEvent(event)
            }
        }
    }

    /// What the panel on screen draws, for the self-test.
    func snapshot() -> NSImage? {
        guard let view = panel?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }
    #endif

    private func makePanel() -> NSPanel {
        let panel = ClickablePanel(contentRect: NSRect(origin: .zero, size: Self.size),
                                   styleMask: [.nonactivatingPanel, .borderless],
                                   backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = FirstClickHostingView(rootView: MeetingEndCard(monitor: monitor))
        host.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = host
        return panel
    }

    /// Top right of the screen the pointer is on, under the menu bar.
    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        panel.setFrameOrigin(NSPoint(x: frame.maxX - Self.size.width, y: frame.maxY - Self.size.height))
    }
}

/// A panel whose buttons work on the first click, without making Minutes
/// the active app.
private final class ClickablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct MeetingEndCard: View {
    let monitor: MeetingEndMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let card = monitor.card {
                content(card)
            }
        }
        .padding(16)
        .frame(width: MeetingEndPanel.cardWidth, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
        .opacity(monitor.card == nil ? 0 : 1)
        // The panel never takes focus, so its buttons would draw grey like
        // those in a background window.
        .environment(\.appearsActive, true)
        .padding(.top, 10)
        .padding(.trailing, 14)
        .frame(width: MeetingEndPanel.size.width, height: MeetingEndPanel.size.height, alignment: .topTrailing)
    }

    @ViewBuilder private func content(_ card: MeetingEndMonitor.Card) -> some View {
        switch card {
        case .ending(let reason, let deadline?):
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let left = max(0, deadline.timeIntervalSince(context.date))
                header(title: "Stopping in \(Int(left.rounded(.up))) s", detail: Self.detail(reason)) {
                    CountdownRing(fraction: left / MeetingEndMonitor.countdown)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Stop Now") { monitor.stopNow() }
                    .buttonStyle(.bordered)
                Button("Keep Recording") { monitor.keepRecording() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        case .ending(let reason, nil):
            header(title: "Is the meeting over?", detail: Self.detail(reason)) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Keep Recording") { monitor.keepRecording() }
                    .buttonStyle(.bordered)
                Button("Stop Recording") { monitor.stopNow() }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
            .controlSize(.large)
        case .stopped:
            header(title: "Recording stopped",
                   detail: monitor.notesComing ? "Minutes is writing up the notes." : "The transcript is saved.") {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(.green)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Done") { monitor.dismiss() }
                    .buttonStyle(.bordered)
                Button(monitor.notesComing ? "Show Notes" : "Show Meeting") { monitor.showMeeting() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
    }

    private func header<Icon: View>(title: String, detail: String, @ViewBuilder icon: () -> Icon) -> some View {
        HStack(alignment: .top, spacing: 12) {
            icon()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .monospacedDigit()
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(meetingLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
    }

    private var meetingLine: String {
        let title = monitor.meetingTitle.isEmpty ? "This meeting" : monitor.meetingTitle
        return monitor.recordedFor >= 60 ? "\(title) · \(Fmt.duration(monitor.recordedFor))" : title
    }

    static func detail(_ reason: MeetingEndRules.Reason) -> String {
        switch reason {
        case .callEnded(let app):
            return app.isEmpty ? "The call seems to have ended." : "Your \(app) call seems to have ended."
        case .quiet(let minutes):
            return "No one has said anything for \(minutes) minutes."
        }
    }
}

/// A ring that empties as the countdown runs out.
private struct CountdownRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.25), lineWidth: 3)
            Circle()
                .trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(Color.red, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: fraction)
            Image(systemName: "stop.fill")
                .font(.system(size: 10))
                .foregroundStyle(.red)
        }
        .frame(width: 26, height: 26)
    }
}

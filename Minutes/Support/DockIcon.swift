import AppKit

/// When Minutes shows in the Dock (setting `dockIcon`). It always lives in the
/// menu bar, and closing its windows never quits it.
enum DockIconMode: String, CaseIterable, Identifiable {
    /// Only while one of its windows is open (or minimized), so closing the
    /// window leaves Minutes running in the menu bar alone.
    case whileOpen
    case always
    /// Menu bar only: windows still open, but without a Dock icon or ⌘-Tab.
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .whileOpen: "While a window is open"
        case .always: "Always"
        case .never: "Never"
        }
    }

    static var current: DockIconMode {
        DockIconMode(rawValue: UserDefaults.standard.string(forKey: AppSettings.Key.dockIcon) ?? "") ?? .whileOpen
    }
}

/// Switches the activation policy between `.regular` (Dock icon, app menu,
/// ⌘-Tab) and `.accessory` (menu bar only) as windows open and close.
@MainActor
final class DockIcon {
    static let shared = DockIcon()
    private var observers: [NSObjectProtocol] = []
    private var pending = false
    /// The main window may not be up yet right after launch; until then the
    /// icon isn't taken away.
    private var settledAfter = Date.distantFuture

    /// The policy for a mode, given the app's windows.
    static func policy(_ mode: DockIconMode, windows: [NSWindow]) -> NSApplication.ActivationPolicy {
        switch mode {
        case .always: .regular
        case .never: .accessory
        case .whileOpen: windows.contains(where: counts) ? .regular : .accessory
        }
    }

    /// A window someone works in: not the menu bar's, a panel (the meeting-end
    /// card, the dictation bar, alerts) or one that's closed. A minimized one
    /// counts, or it couldn't be brought back without the Dock (AppKit says a
    /// minimized window can't become main, so it's checked first).
    static func counts(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && (window.isMiniaturized || (window.isVisible && window.canBecomeMain))
    }

    /// Before launch finishes: menu bar only from the start when that's the
    /// setting, or when no window opens at launch.
    func prepareForLaunch() {
        let mode = DockIconMode.current
        let windowAtLaunch = UserDefaults.standard.bool(forKey: AppSettings.Key.openWindowAtLaunch)
        if mode == .never || (mode == .whileOpen && !windowAtLaunch) { NSApp.setActivationPolicy(.accessory) }
    }

    func start() {
        guard observers.isEmpty else { return }
        settledAfter = Date().addingTimeInterval(2)
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeOcclusionStateNotification, UserDefaults.didChangeNotification,
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DockIcon.shared.scheduleUpdate() }
            })
        }
        scheduleUpdate()
    }

    /// Call before opening a window from the menu bar: a Dock icon (and the
    /// app's menus) before it activates, not after.
    func windowWillOpen() {
        guard DockIconMode.current == .whileOpen else { return }
        apply(.regular)
    }

    /// After the current event: a closing window is still visible during its
    /// `willClose`.
    private func scheduleUpdate() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.pending = false
                let policy = Self.policy(DockIconMode.current, windows: NSApp.windows)
                if policy == .accessory, NSApp.activationPolicy() == .regular, Date() < self.settledAfter {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        MainActor.assumeIsolated { self.scheduleUpdate() }
                    }
                    return
                }
                self.apply(policy)
            }
        }
    }

    private func apply(_ policy: NSApplication.ActivationPolicy) {
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Becoming a regular app while already active can leave the menu bar
        // showing the previous app's menus until Minutes is activated again.
        if policy == .regular, NSApp.isActive { NSApp.activate() }
    }
}

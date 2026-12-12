import SwiftUI
import AppKit

/// Started from main.swift (unless the binary runs as an MCP server).
struct MinutesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app: AppModel

    init() {
        AppSettings.registerDefaults()
        AppSettings.registerDictationDefaults()
        let model = AppModel()
        _app = State(initialValue: model)
        AppModel.shared = model
        SelfTest.runIfRequested()
    }

    var body: some Scene {
        Window("Minutes", id: "main") {
            ContentView()
                .environment(app)
                .frame(minWidth: 880, minHeight: 580)
        }
        .defaultSize(width: 1180, height: 760)
        // Off: Minutes starts in the menu bar only (and doesn't bring back a
        // window left open at quit).
        .defaultLaunchBehavior(Self.openWindowAtLaunch ? .automatic : .suppressed)
        .restorationBehavior(Self.openWindowAtLaunch ? .automatic : .disabled)
        .commands { AppCommands(app: app) }

        Settings {
            SettingsView()
                .environment(app)
        }

        Window("Welcome to Minutes", id: "welcome") {
            OnboardingView()
                .environment(app)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        .defaultPosition(.center)

        Window("Dictation History", id: "dictation") {
            DictationHistoryView()
                .environment(app)
        }
        .defaultSize(width: 560, height: 620)

        MenuBarExtra {
            MenuBarView()
                .environment(app)
        } label: {
            MenuBarLabel()
                .environment(app)
        }
    }

    /// Self-tests always open it (they draw windows of their own).
    private static var openWindowAtLaunch: Bool {
        UserDefaults.standard.bool(forKey: AppSettings.Key.openWindowAtLaunch)
            || CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") })
    }
}

struct AppCommands: Commands {
    let app: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Welcome Guide") { openWindow(id: "welcome") }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Meeting") { app.startNewMeeting() }
                .keyboardShortcut("n")
            Button("Transcribe Audio File…") { app.importAudio() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
        }
        CommandMenu("Recording") {
            Button("Stop Recording") { app.stopRecording() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!app.recorder.isRecording)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var selfTest: Bool { CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") }) }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !selfTest else { return }
        DockIcon.shared.prepareForLaunch()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !selfTest else { return }
        DockIcon.shared.start()
        // Once the window is up, so the question isn't hidden behind it.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            AppCopies.checkAtLaunch()
        }
    }

    /// Opened again (Spotlight, Finder, Launchpad) while it runs in the menu
    /// bar with no window: show the main window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppModel.shared?.showWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let app = AppModel.shared else { return .terminateNow }
        guard app.recorder.isRecording else {
            app.store.saveAll()
            return .terminateNow
        }
        Task { @MainActor in
            await app.recorder.stop()
            app.store.saveAll()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

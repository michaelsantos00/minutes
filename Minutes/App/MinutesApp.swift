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
            Image(systemName: app.recorder.isRecording ? "record.circle.fill" : "waveform")
        }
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
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") }) else { return }
        // Once the window is up, so the question isn't hidden behind it.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            AppCopies.checkAtLaunch()
        }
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

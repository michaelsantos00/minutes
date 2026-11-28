import SwiftUI
import AppKit
import Carbon.HIToolbox

struct DictationSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @AppStorage(AppSettings.DictationKey.enabled) private var enabled = false
    @AppStorage(AppSettings.DictationKey.trigger) private var trigger = DictationTrigger.hold.rawValue
    @AppStorage(AppSettings.DictationKey.style) private var style = DictationStyle.clean.rawValue
    @AppStorage(AppSettings.DictationKey.speech) private var speech = "apple"
    @AppStorage(AppSettings.DictationKey.history) private var keepHistory = true
    @AppStorage(AppSettings.Key.keepModelLoaded) private var keepModelLoaded = false
    @State private var shortcut = AppSettings.current.dictationShortcut
    @State private var recordingShortcut = false
    @State private var keyMonitor: Any?
    @State private var trusted = TextInserter.isTrusted

    private var styleKind: DictationStyle { DictationStyle(rawValue: style) ?? .clean }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $enabled) {
                    Text("Dictate anywhere")
                    Text("Press a shortcut in any app, speak, and the text appears where you're typing. Speech is recognized on this Mac.")
                }
            }

            if enabled {
                Section {
                    HStack {
                        Label(trusted ? "Accessibility access is on" : "Needs Accessibility access",
                              systemImage: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(trusted ? Color.green : Color.orange)
                        Spacer()
                        if !trusted {
                            Button("Allow…") {
                                TextInserter.requestAccess()
                                TextInserter.openAccessibilitySettings()
                            }
                        }
                    }
                } header: {
                    Text("Permission")
                } footer: {
                    Text("Minutes uses it to notice the shortcut in other apps and to paste what you said. Until it's on, dictations are copied for you to paste.")
                }

                Section {
                    Picker("Key", selection: shortcutBinding) {
                        ForEach(DictationShortcut.modifierKeys, id: \.self) { Text($0.title).tag($0) }
                        if shortcut.kind == .combo { Text(shortcut.title).tag(shortcut) }
                    }
                    HStack {
                        Button(recordingShortcut ? "Press keys… (Esc to stop)" : "Record a Key Combination…", action: toggleRecording)
                        if recordingShortcut { ProgressView().controlSize(.small) }
                    }
                    Picker("Mode", selection: $trigger) {
                        ForEach(DictationTrigger.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                } header: {
                    Text("Shortcut")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.dictation.hint)
                        if shortcut == .fn {
                            Text("Set “Press 🌐 key to” to “Do Nothing” in System Settings › Keyboard, so macOS doesn't react to it too.")
                        }
                    }
                }

                Section {
                    Picker("Speech model", selection: $speech) {
                        Text("Apple dictation").tag("apple")
                        ForEach(ParakeetModel.allCases.filter { app.models.isInstalled($0) || speech == $0.rawValue }) { model in
                            Text(model.name).tag(model.rawValue)
                        }
                    }
                    Picker("Text", selection: $style) {
                        ForEach(DictationStyle.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    if styleKind == .polish, AppSettings.current.providerKind == .mlx {
                        Toggle(isOn: $keepModelLoaded) {
                            Text("Keep \(LocalLLM.displayName(AppSettings.current.mlxModel)) loaded")
                            Text("No wait for it to load; it holds its memory all the time.")
                        }
                    }
                    if styleKind == .polish, !AppSettings.current.llmConfigured {
                        Label("Choose a model in Settings › AI first; until then it's cleaned up instead.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Text")
                } footer: {
                    Text(styleKind.detail + (speech == "apple"
                        ? " Apple dictation shows words as you speak and learns names from People and your calendar."
                        : " Parakeet hears the whole dictation when you stop, which takes a moment."))
                }

                Section {
                    Toggle("Keep a history of dictations", isOn: $keepHistory)
                    HStack {
                        Button("Open History…") {
                            openWindow(id: "dictation")
                            NSApp.activate()
                        }
                        Text(countText).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("History")
                } footer: {
                    Text("Kept on this Mac only, up to the last \(DictationHistory.limit).")
                }
            }
        }
        .formStyle(.grouped)
        .task {
            app.models.refreshParakeet()
            while !Task.isCancelled {
                trusted = TextInserter.isTrusted
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onDisappear(perform: stopRecording)
    }

    private var countText: String {
        let n = app.dictation.history.entries.count
        return n == 1 ? "1 saved" : "\(n) saved"
    }

    private var shortcutBinding: Binding<DictationShortcut> {
        Binding(get: { shortcut }, set: { newValue in
            shortcut = newValue
            AppSettings.current.dictationShortcut = newValue
        })
    }

    // MARK: Recording a combination

    private func toggleRecording() {
        if recordingShortcut {
            stopRecording()
            return
        }
        recordingShortcut = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let functionKey = Self.functionKeys[Int(event.keyCode)] != nil
            // Needs ⌘, ⌥ or ⌃ (or a function key), so typing isn't hijacked.
            guard !modifiers.subtracting(.shift).isEmpty || functionKey else {
                NSSound.beep()
                return nil
            }
            shortcutBinding.wrappedValue = DictationShortcut(kind: .combo, keyCode: event.keyCode,
                                                            modifiers: modifiers.rawValue, keyLabel: Self.label(for: event))
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recordingShortcut = false
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static func label(for event: NSEvent) -> String {
        let code = Int(event.keyCode)
        if let name = functionKeys[code] { return name }
        switch code {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default: return event.charactersIgnoringModifiers?.uppercased() ?? "Key \(code)"
        }
    }
}

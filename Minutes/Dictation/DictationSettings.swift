import Foundation
import AppKit
import Carbon.HIToolbox

/// How the shortcut starts and stops dictation.
enum DictationTrigger: String, CaseIterable, Identifiable {
    /// Talk while the key is held; let go to insert.
    case hold
    /// Press once to start, again to stop.
    case toggle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hold: return "Hold to talk"
        case .toggle: return "Press to start, press again to stop"
        }
    }
}

/// What happens to the words before they're inserted.
enum DictationStyle: String, CaseIterable, Identifiable {
    /// Exactly what the recognizer heard.
    case exact
    /// Fillers and stutters removed; "new line", "new paragraph" and
    /// "scratch that" work.
    case clean
    /// Rewritten by the notes model (Settings › AI), falling back to `clean`.
    case polish

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exact: return "Exact words"
        case .clean: return "Cleaned up"
        case .polish: return "Polished by AI"
        }
    }

    var detail: String {
        switch self {
        case .exact: return "Inserts exactly what was heard."
        case .clean: return "Drops ums, ahs and repeated words. Say “new line”, “new paragraph” or “scratch that”."
        case .polish: return "Your notes model (Settings › AI) fixes punctuation, false starts and stray words, without changing what you said. Falls back to “Cleaned up” if it takes too long."
        }
    }
}

/// The key that starts dictation: a modifier key on its own (Right Option…),
/// or a key combination such as ⌃⌥Space.
struct DictationShortcut: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case modifier, combo }

    var kind: Kind
    /// Virtual key code (`kVK_…`).
    var keyCode: UInt16
    /// For combinations: ⌘⌥⌃⇧ as `NSEvent.ModifierFlags` raw value.
    var modifiers: UInt = 0
    /// For combinations: the key as shown, e.g. "Space" or "D".
    var keyLabel: String = ""

    static let rightOption = DictationShortcut(kind: .modifier, keyCode: UInt16(kVK_RightOption))
    static let rightCommand = DictationShortcut(kind: .modifier, keyCode: UInt16(kVK_RightCommand))
    static let rightControl = DictationShortcut(kind: .modifier, keyCode: UInt16(kVK_RightControl))
    static let fn = DictationShortcut(kind: .modifier, keyCode: UInt16(kVK_Function))
    static let modifierKeys: [DictationShortcut] = [rightOption, rightCommand, rightControl, fn]

    var title: String {
        switch kind {
        case .modifier:
            switch Int(keyCode) {
            case kVK_RightOption: return "Right ⌥ Option"
            case kVK_RightCommand: return "Right ⌘ Command"
            case kVK_RightControl: return "Right ⌃ Control"
            case kVK_Function: return "fn / 🌐 Globe"
            default: return "Key \(keyCode)"
            }
        case .combo:
            let flags = NSEvent.ModifierFlags(rawValue: modifiers)
            var symbols = ""
            if flags.contains(.control) { symbols += "⌃" }
            if flags.contains(.option) { symbols += "⌥" }
            if flags.contains(.shift) { symbols += "⇧" }
            if flags.contains(.command) { symbols += "⌘" }
            return symbols + keyLabel
        }
    }

    /// Words for the settings hint: "hold Right ⌥ Option".
    var shortTitle: String {
        kind == .modifier ? title.replacingOccurrences(of: " Option", with: "").replacingOccurrences(of: " Command", with: "")
            .replacingOccurrences(of: " Control", with: "").replacingOccurrences(of: " Globe", with: "") : title
    }
}

extension AppSettings {
    enum DictationKey {
        static let enabled = "dictationEnabled"
        static let trigger = "dictationTrigger"
        static let shortcut = "dictationShortcut"
        static let style = "dictationStyle"
        /// "apple" or a `ParakeetModel` raw value.
        static let speech = "dictationSpeech"
        static let history = "dictationHistory"
    }

    static func registerDictationDefaults() {
        UserDefaults.standard.register(defaults: [
            DictationKey.enabled: false,
            DictationKey.trigger: DictationTrigger.hold.rawValue,
            DictationKey.style: DictationStyle.clean.rawValue,
            DictationKey.speech: "apple",
            DictationKey.history: true,
        ])
    }

    var dictationEnabled: Bool { UserDefaults.standard.bool(forKey: DictationKey.enabled) }
    var dictationTrigger: DictationTrigger {
        DictationTrigger(rawValue: UserDefaults.standard.string(forKey: DictationKey.trigger) ?? "") ?? .hold
    }
    var dictationStyle: DictationStyle {
        DictationStyle(rawValue: UserDefaults.standard.string(forKey: DictationKey.style) ?? "") ?? .clean
    }
    var dictationKeepsHistory: Bool { UserDefaults.standard.bool(forKey: DictationKey.history) }

    var dictationShortcut: DictationShortcut {
        get {
            guard let data = UserDefaults.standard.data(forKey: DictationKey.shortcut),
                  let shortcut = try? JSONDecoder().decode(DictationShortcut.self, from: data) else { return .rightOption }
            return shortcut
        }
        nonmutating set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: DictationKey.shortcut)
        }
    }

    /// The speech model for dictation; Apple's if the chosen Parakeet model is gone.
    var dictationSpeech: SpeechEngine {
        let engine = SpeechEngine(setting: UserDefaults.standard.string(forKey: DictationKey.speech) ?? "apple")
        if case .parakeet(let model) = engine, !Parakeet.isInstalled(model) { return .apple }
        return engine
    }
}

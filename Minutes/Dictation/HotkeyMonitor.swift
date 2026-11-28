import Foundation
import AppKit
import Carbon.HIToolbox

/// Watches the keyboard everywhere for the dictation shortcut, with a
/// session event tap on the main run loop. Needs Accessibility access; with
/// it, a key combination is swallowed so it doesn't also reach the app
/// you're typing in. A modifier key on its own is only observed.
@MainActor
final class HotkeyMonitor {
    enum Event {
        /// The shortcut went down / came up.
        case down, up
        /// Another key was pressed while the modifier was held: it's being
        /// used as an ordinary modifier, not to dictate.
        case otherKey
        /// Escape, while `capturesEscape` is on.
        case escape
    }

    var onEvent: ((Event) -> Void)?
    var shortcut: DictationShortcut = .rightOption
    /// While dictating, Escape cancels and doesn't reach the app.
    var capturesEscape = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var modifierDown = false
    private var comboDown = false

    var isRunning: Bool { tap != nil }

    /// False when Accessibility access is missing.
    @discardableResult
    func start() -> Bool {
        stop()
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                // The tap's run loop source is on the main run loop.
                return MainActor.assumeIsolated { monitor.handle(type, event) }
            },
            userInfo: refcon) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        modifierDown = false
        comboDown = false
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        if capturesEscape, type == .keyDown, keyCode == UInt16(kVK_Escape) {
            onEvent?(.escape)
            return nil
        }

        switch shortcut.kind {
        case .modifier:
            if type == .flagsChanged, keyCode == shortcut.keyCode {
                let pressed = Self.isPressed(keyCode, flags: event.flags)
                if pressed, !modifierDown {
                    modifierDown = true
                    onEvent?(.down)
                } else if !pressed, modifierDown {
                    modifierDown = false
                    onEvent?(.up)
                }
            } else if type == .keyDown, modifierDown {
                onEvent?(.otherKey)
            }
            return pass

        case .combo:
            guard keyCode == shortcut.keyCode else { return pass }
            if type == .keyDown {
                guard Self.modifiers(event.flags) == NSEvent.ModifierFlags(rawValue: shortcut.modifiers)
                        .intersection([.command, .option, .control, .shift]) else { return pass }
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0, !comboDown {
                    comboDown = true
                    onEvent?(.down)
                }
                return nil
            }
            if type == .keyUp, comboDown {
                comboDown = false
                onEvent?(.up)
                return nil
            }
            return pass
        }
    }

    /// Whether this particular modifier key (right, not left) is down.
    private static func isPressed(_ keyCode: UInt16, flags: CGEventFlags) -> Bool {
        let raw = flags.rawValue
        switch Int(keyCode) {
        case kVK_RightOption: return raw & 0x0000_0040 != 0      // NX_DEVICERALTKEYMASK
        case kVK_RightCommand: return raw & 0x0000_0010 != 0     // NX_DEVICERCMDKEYMASK
        case kVK_RightControl: return raw & 0x0000_2000 != 0     // NX_DEVICERCTLKEYMASK
        case kVK_Function: return flags.contains(.maskSecondaryFn)
        default: return false
        }
    }

    private static func modifiers(_ flags: CGEventFlags) -> NSEvent.ModifierFlags {
        var out: NSEvent.ModifierFlags = []
        if flags.contains(.maskCommand) { out.insert(.command) }
        if flags.contains(.maskAlternate) { out.insert(.option) }
        if flags.contains(.maskControl) { out.insert(.control) }
        if flags.contains(.maskShift) { out.insert(.shift) }
        return out
    }
}

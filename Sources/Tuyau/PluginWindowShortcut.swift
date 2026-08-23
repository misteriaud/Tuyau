import AppKit
import Carbon.HIToolbox

/// A single physical key + modifier combination for the "toggle plugin window" global shortcut,
/// captured from an `NSEvent` when the user records one in the picker. `keyCode` is the
/// hardware-independent virtual key code Carbon's hot key APIs expect; `displayString` is
/// resolved from the current keyboard layout at record time, purely for UI display.
struct PluginWindowShortcut: Codable, Equatable {
    let keyCode: UInt16
    let modifierFlags: UInt
    let displayString: String

    var carbonModifiers: UInt32 {
        let flags = NSEvent.ModifierFlags(rawValue: modifierFlags)
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        return carbon
    }

    init(keyCode: UInt16, modifierFlags: UInt, displayString: String) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags
        self.displayString = displayString
    }

    /// `nil` if the event carries no modifier — a bare letter key would be indistinguishable
    /// from normal typing once registered as a systemwide shortcut.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !flags.isEmpty else { return nil }

        var display = ""
        if flags.contains(.control) { display += "⌃" }
        if flags.contains(.option) { display += "⌥" }
        if flags.contains(.shift) { display += "⇧" }
        if flags.contains(.command) { display += "⌘" }
        display += (event.charactersIgnoringModifiers ?? "?").uppercased()

        self.init(keyCode: event.keyCode, modifierFlags: flags.rawValue, displayString: display)
    }
}

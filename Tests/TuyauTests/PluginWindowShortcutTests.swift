import XCTest
import AppKit
import Carbon.HIToolbox
@testable import Tuyau

final class PluginWindowShortcutTests: XCTestCase {
    private func makeKeyDownEvent(modifierFlags: NSEvent.ModifierFlags, keyCode: UInt16, characters: String) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    func testInitFromEventWithNoModifierReturnsNil() {
        let event = makeKeyDownEvent(modifierFlags: [], keyCode: 35, characters: "p")
        XCTAssertNil(PluginWindowShortcut(event: event))
    }

    func testInitFromEventCapturesKeyCodeModifiersAndDisplayString() throws {
        let event = makeKeyDownEvent(modifierFlags: [.command, .shift], keyCode: 35, characters: "p")
        let shortcut = try XCTUnwrap(PluginWindowShortcut(event: event))

        XCTAssertEqual(shortcut.keyCode, 35)
        XCTAssertEqual(NSEvent.ModifierFlags(rawValue: shortcut.modifierFlags), [.command, .shift])
        XCTAssertEqual(shortcut.displayString, "⇧⌘P")
    }

    func testCarbonModifiersMapsEachCocoaFlag() {
        let shortcut = PluginWindowShortcut(
            keyCode: 0,
            modifierFlags: NSEvent.ModifierFlags([.command, .option, .control, .shift]).rawValue,
            displayString: ""
        )
        XCTAssertEqual(shortcut.carbonModifiers, UInt32(cmdKey | optionKey | controlKey | shiftKey))
    }
}

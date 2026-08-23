import XCTest
import AppKit
@testable import Tuyau

final class PluginWindowShortcutStoreTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "PluginWindowShortcutStoreTests")
        defaults.removePersistentDomain(forName: "PluginWindowShortcutStoreTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "PluginWindowShortcutStoreTests")
        defaults = nil
        super.tearDown()
    }

    func testLoadWithNothingSavedReturnsNil() {
        XCTAssertNil(PluginWindowShortcutStore.load(from: defaults))
    }

    func testSaveThenLoadRoundTrips() {
        let shortcut = PluginWindowShortcut(
            keyCode: 35,
            modifierFlags: NSEvent.ModifierFlags([.command, .shift]).rawValue,
            displayString: "⇧⌘P"
        )
        PluginWindowShortcutStore.save(shortcut, in: defaults)
        XCTAssertEqual(PluginWindowShortcutStore.load(from: defaults), shortcut)
    }

    func testSavingNilClearsTheStoredValue() {
        let shortcut = PluginWindowShortcut(keyCode: 35, modifierFlags: NSEvent.ModifierFlags.command.rawValue, displayString: "⌘P")
        PluginWindowShortcutStore.save(shortcut, in: defaults)
        PluginWindowShortcutStore.save(nil, in: defaults)
        XCTAssertNil(PluginWindowShortcutStore.load(from: defaults))
    }
}

import XCTest
@testable import AudioUnitHost

final class PluginSelectionStoreTests: XCTestCase {
    /// Isolated suite so these tests never touch (or depend on) the app's real persisted state.
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "PluginSelectionStoreTests")
        defaults.removePersistentDomain(forName: "PluginSelectionStoreTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "PluginSelectionStoreTests")
        defaults = nil
        super.tearDown()
    }

    func testLoadWithNothingSavedReturnsNil() {
        XCTAssertNil(PluginSelectionStore.load(from: defaults))
    }

    func testSaveThenLoadRoundTrips() {
        PluginSelectionStore.save("1635085168-1684237680-1634758764", in: defaults)
        XCTAssertEqual(PluginSelectionStore.load(from: defaults), "1635085168-1684237680-1634758764")
    }

    func testClearRemovesSavedValue() {
        PluginSelectionStore.save("some-id", in: defaults)
        PluginSelectionStore.clear(in: defaults)
        XCTAssertNil(PluginSelectionStore.load(from: defaults))
    }

    func testSaveOverwritesPreviousValue() {
        PluginSelectionStore.save("first", in: defaults)
        PluginSelectionStore.save("second", in: defaults)
        XCTAssertEqual(PluginSelectionStore.load(from: defaults), "second")
    }
}

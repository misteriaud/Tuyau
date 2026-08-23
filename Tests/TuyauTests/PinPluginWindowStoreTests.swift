import XCTest
@testable import Tuyau

final class PinPluginWindowStoreTests: XCTestCase {
    /// Isolated suite so these tests never touch (or depend on) the app's real persisted state.
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "PinPluginWindowStoreTests")
        defaults.removePersistentDomain(forName: "PinPluginWindowStoreTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "PinPluginWindowStoreTests")
        defaults = nil
        super.tearDown()
    }

    func testLoadWithNothingSavedDefaultsToFalse() {
        XCTAssertFalse(PinPluginWindowStore.load(from: defaults))
    }

    func testSaveThenLoadRoundTrips() {
        PinPluginWindowStore.save(true, in: defaults)
        XCTAssertTrue(PinPluginWindowStore.load(from: defaults))

        PinPluginWindowStore.save(false, in: defaults)
        XCTAssertFalse(PinPluginWindowStore.load(from: defaults))
    }
}

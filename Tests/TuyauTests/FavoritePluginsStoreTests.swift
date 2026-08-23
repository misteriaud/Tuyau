import XCTest
@testable import Tuyau

final class FavoritePluginsStoreTests: XCTestCase {
    /// Isolated suite so these tests never touch (or depend on) the app's real persisted state.
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "FavoritePluginsStoreTests")
        defaults.removePersistentDomain(forName: "FavoritePluginsStoreTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "FavoritePluginsStoreTests")
        defaults = nil
        super.tearDown()
    }

    func testLoadWithNothingSavedReturnsEmptySet() {
        XCTAssertEqual(FavoritePluginsStore.load(from: defaults), [])
    }

    func testSaveThenLoadRoundTrips() {
        FavoritePluginsStore.save(["a", "b"], in: defaults)
        XCTAssertEqual(FavoritePluginsStore.load(from: defaults), ["a", "b"])
    }

    func testSaveOverwritesPreviousValue() {
        FavoritePluginsStore.save(["a"], in: defaults)
        FavoritePluginsStore.save(["b"], in: defaults)
        XCTAssertEqual(FavoritePluginsStore.load(from: defaults), ["b"])
    }

    func testSaveEmptySetClearsFavorites() {
        FavoritePluginsStore.save(["a"], in: defaults)
        FavoritePluginsStore.save([], in: defaults)
        XCTAssertEqual(FavoritePluginsStore.load(from: defaults), [])
    }
}

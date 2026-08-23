import XCTest
@testable import Tuyau

final class BufferSizeStoreTests: XCTestCase {
    /// Isolated suite so these tests never touch (or depend on) the app's real persisted state.
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "BufferSizeStoreTests")
        defaults.removePersistentDomain(forName: "BufferSizeStoreTests")
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "BufferSizeStoreTests")
        defaults = nil
        super.tearDown()
    }

    func testLoadWithNothingSavedReturnsTheDefault() {
        XCTAssertEqual(BufferSizeStore.load(from: defaults), BufferSizeStore.defaultValue)
    }

    func testSaveThenLoadRoundTrips() {
        BufferSizeStore.save(2048, in: defaults)
        XCTAssertEqual(BufferSizeStore.load(from: defaults), 2048)
    }

    func testLoadWithAnInvalidStoredValueFallsBackToTheDefault() {
        // Bypasses the store's own save() to simulate corrupt/foreign UserDefaults state.
        defaults.set(999, forKey: "Tuyau.bufferFrameSize")
        XCTAssertEqual(BufferSizeStore.load(from: defaults), BufferSizeStore.defaultValue)
    }
}

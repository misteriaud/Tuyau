import XCTest
@testable import AudioUnitHost

final class AudioUnitDiscoveryTests: XCTestCase {
    func testDiscoversAtLeastApplesBuiltInEffects() {
        let units = AudioUnitDiscovery.discoverEffects()
        XCTAssertFalse(units.isEmpty, "Every Mac ships Apple's built-in AU effects")
        XCTAssertTrue(units.contains { $0.manufacturerName.contains("Apple") })
    }

    func testResultsAreSortedByName() {
        let units = AudioUnitDiscovery.discoverEffects()
        let names = units.map(\.name)
        XCTAssertEqual(names, names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
    }
}

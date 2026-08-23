import XCTest
import AudioToolbox
@testable import AudioUnitHost

final class DiscoveredAudioUnitTests: XCTestCase {
    private func makeUnit(name: String, manufacturer: String, subType: UInt32 = 1) -> DiscoveredAudioUnit {
        DiscoveredAudioUnit(
            name: name,
            manufacturerName: manufacturer,
            componentDescription: AudioComponentDescription(
                componentType: kAudioUnitType_Effect,
                componentSubType: subType,
                componentManufacturer: kAudioUnitManufacturer_Apple,
                componentFlags: 0,
                componentFlagsMask: 0
            )
        )
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertTrue(makeUnit(name: "Delay", manufacturer: "Apple").matches(""))
    }

    func testMatchesByNameCaseInsensitive() {
        XCTAssertTrue(makeUnit(name: "Graphic EQ", manufacturer: "Apple").matches("graphic"))
    }

    func testMatchesByManufacturerCaseInsensitive() {
        XCTAssertTrue(makeUnit(name: "Delay", manufacturer: "Acme Audio").matches("acme"))
    }

    func testNoMatchReturnsFalse() {
        XCTAssertFalse(makeUnit(name: "Delay", manufacturer: "Apple").matches("reverb"))
    }

    func testIdentityIsDerivedFromComponentDescriptionNotName() {
        let a = makeUnit(name: "Delay", manufacturer: "Apple", subType: 1)
        let b = makeUnit(name: "Renamed Delay", manufacturer: "Apple", subType: 1)
        XCTAssertEqual(a, b)

        let c = makeUnit(name: "Delay", manufacturer: "Apple", subType: 2)
        XCTAssertNotEqual(a, c)
    }
}

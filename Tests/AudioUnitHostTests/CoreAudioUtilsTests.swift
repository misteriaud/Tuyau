import XCTest
import AudioToolbox
@testable import AudioUnitHost

final class CoreAudioUtilsTests: XCTestCase {
    func testUnknownObjectIDIsInvalid() {
        XCTAssertFalse(AudioObjectID.unknown.isValid)
    }

    func testNonZeroObjectIDIsValid() {
        XCTAssertTrue(AudioObjectID(5).isValid)
    }

    func testSystemObjectIDMatchesConstant() {
        XCTAssertEqual(AudioObjectID.system, AudioObjectID(kAudioObjectSystemObject))
    }

    func testStringErrorDescriptionRoundTrips() {
        let error: Error = "boom"
        XCTAssertEqual(error.localizedDescription, "boom")
    }
}

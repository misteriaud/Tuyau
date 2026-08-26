import XCTest
import AudioToolbox
import SystemAudioCapture
@testable import Tuyau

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

    func testCoreAudioErrorHasUsefulDescription() {
        let error = SystemMixCaptureError.coreAudio(operation: "start", status: -1)
        XCTAssertEqual(error.localizedDescription, "Core Audio failed to start (status -1).")
    }
}

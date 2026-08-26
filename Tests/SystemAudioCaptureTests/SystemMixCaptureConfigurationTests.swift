import XCTest
@testable import SystemAudioCapture

final class SystemMixCaptureConfigurationTests: XCTestCase {
    func testConfigurationPreservesExplicitCapturePolicy() {
        let configuration = SystemMixCaptureConfiguration(
            mode: .observe,
            aggregateDeviceName: "Spoken-SystemMix",
            bufferFrameSize: 1_024,
            excludeOwnProcess: false
        )
        XCTAssertEqual(configuration.aggregateDeviceName, "Spoken-SystemMix")
        XCTAssertEqual(configuration.bufferFrameSize, 1_024)
        XCTAssertFalse(configuration.excludeOwnProcess)
    }

    func testDiagnosticsStartAtZero() {
        XCTAssertEqual(SystemMixCaptureDiagnostics(), .init())
    }
}

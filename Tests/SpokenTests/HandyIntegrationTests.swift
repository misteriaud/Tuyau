import XCTest
@testable import Spoken

/// Opt-in validation of the installed Handy + Parakeet model. It never contacts a network service.
/// Run with SPOKEN_RUN_HANDY_INTEGRATION_TESTS=1 after installing Handy and any local model.
final class HandyIntegrationTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SPOKEN_RUN_HANDY_INTEGRATION_TESTS"] == "1",
            "Set SPOKEN_RUN_HANDY_INTEGRATION_TESTS=1 to run against installed Handy."
        )
    }

    func testInstalledHandyTranscribesSayOutput() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let aiffURL = directory.appendingPathComponent("spoken.aiff")
        let wavURL = directory.appendingPathComponent("spoken.wav")
        try run("/usr/bin/say", ["-o", aiffURL.path, "the launch decision is Tuesday"])
        try run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiffURL.path, wavURL.path])

        let result = try await HandyASREngine().transcribe(audioURL: wavURL, duration: 3)
        XCTAssertFalse(result.text.isEmpty)
        XCTAssertTrue(result.text.localizedCaseInsensitiveContains("launch") || result.text.localizedCaseInsensitiveContains("Tuesday"), result.text)
    }

    private func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(executable) failed")
    }
}

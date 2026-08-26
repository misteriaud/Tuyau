import XCTest
@testable import Spoken

final class ASREngineTests: XCTestCase {
    func testMissingRunnerHasClearLocalConfigurationError() async {
        let engine = ParakeetASREngine(executableURL: nil)
        do {
            _ = try await engine.transcribe(audioURL: URL(fileURLWithPath: "/tmp/voice.caf"))
            XCTFail("Expected missing runner error")
        } catch let error as ASRError {
            XCTAssertEqual(error, .runnerNotConfigured)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testResultCombinesSegmentText() {
        let result = ASRResult(modelVersion: "v1", languageCode: "en", segments: [
            .init(id: UUID(), startOffset: 0, endOffset: 1, text: "hello", confidence: nil),
            .init(id: UUID(), startOffset: 1, endOffset: 2, text: "world", confidence: nil)
        ])
        XCTAssertEqual(result.text, "hello world")
    }
}

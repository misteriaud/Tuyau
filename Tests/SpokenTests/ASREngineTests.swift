import XCTest
@testable import Spoken

final class ASREngineTests: XCTestCase {
    private var rootURL: URL!

    override func setUpWithError() throws {
        rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: rootURL)
    }

    func testMissingHandyHasClearError() async {
        let engine = HandyASREngine(executableURL: nil)
        do {
            _ = try await engine.transcribe(audioURL: rootURL.appendingPathComponent("voice.wav"), duration: 3)
            XCTFail("Expected missing Handy error")
        } catch let error as ASRError {
            XCTAssertEqual(error, .handyNotFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testUsesHandySelectedModelWhenNoOverrideIsSet() async throws {
        let argumentsURL = rootURL.appendingPathComponent("arguments.txt")
        let executableURL = try makeFakeHandy(argumentsURL: argumentsURL)
        let wavURL = rootURL.appendingPathComponent("spoken.wav")
        try Data("RIFF".utf8).write(to: wavURL)

        let result = try await HandyASREngine(executableURL: executableURL, modelID: nil).transcribe(audioURL: wavURL, duration: 9.5)

        XCTAssertEqual(result.modelVersion, "parakeet-unified-en-0.6b")
        XCTAssertEqual(result.languageCode, "und")
        XCTAssertEqual(result.text, "the launch decision is Tuesday")
        XCTAssertEqual(result.segments.first?.startOffset, 0)
        XCTAssertEqual(result.segments.first?.endOffset, 9.5)
        let arguments = try String(contentsOf: argumentsURL)
        XCTAssertEqual(arguments, "--transcribe-file\n\(wavURL.path)\n--json\n")
    }

    func testAddsModelFlagOnlyForExplicitOverride() async throws {
        let argumentsURL = rootURL.appendingPathComponent("arguments.txt")
        let executableURL = try makeFakeHandy(argumentsURL: argumentsURL)
        let wavURL = rootURL.appendingPathComponent("spoken.wav")
        try Data("RIFF".utf8).write(to: wavURL)

        _ = try await HandyASREngine(executableURL: executableURL, modelID: "parakeet-tdt-0.6b-v3").transcribe(audioURL: wavURL, duration: 1)
        let arguments = try String(contentsOf: argumentsURL)
        XCTAssertEqual(arguments, "--transcribe-file\n\(wavURL.path)\n--model\nparakeet-tdt-0.6b-v3\n--json\n")
    }

    func testChecksOnlyAnExplicitModelOverride() async throws {
        let executableURL = try makeFakeHandy(argumentsURL: rootURL.appendingPathComponent("arguments.txt"))
        let defaultMode = try await HandyASREngine(executableURL: executableURL, modelID: nil).isModelOverrideInstalled()
        let installed = try await HandyASREngine(executableURL: executableURL, modelID: "parakeet-tdt-0.6b-v3").isModelOverrideInstalled()
        let missing = try await HandyASREngine(executableURL: executableURL, modelID: "not-installed").isModelOverrideInstalled()
        XCTAssertTrue(defaultMode)
        XCTAssertTrue(installed)
        XCTAssertFalse(missing)
    }

    private func makeFakeHandy(argumentsURL: URL) throws -> URL {
        let executableURL = rootURL.appendingPathComponent("handy")
        let script = """
            #!/bin/sh
            printf '%s\\n' "$@" > "\(argumentsURL.path)"
            if [ "$1" = "--list-models" ]; then
              printf '%s' '[{"id":"parakeet-tdt-0.6b-v3","isDownloaded":true},{"id":"not-installed","isDownloaded":false}]'
            else
              printf '%s' '{"model":"parakeet-unified-en-0.6b","text":"the launch decision is Tuesday"}'
            fi
            """
        try script.write(to: executableURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
        return executableURL
    }
}

import Foundation

protocol ASREngine: Sendable {
    func transcribe(audioURL: URL) async throws -> ASRResult
}

enum ASRError: Error, LocalizedError, Equatable {
    case runnerNotConfigured
    case runnerFailed(status: Int32, stderr: String)
    case malformedResponse

    var errorDescription: String? {
        switch self {
        case .runnerNotConfigured:
            "Set a local Parakeet runner path in Spoken settings before transcription can begin."
        case let .runnerFailed(status, stderr):
            "The local ASR runner failed (status \(status)): \(stderr)"
        case .malformedResponse:
            "The local ASR runner did not return the expected JSON response."
        }
    }
}

/// V1's only ASR integration. The executable gets one finalized CAF/WAV path and must write JSON:
/// {"modelVersion":"…", "languageCode":"en", "segments":[{"id":"UUID", "startOffset":0,
/// "endOffset":1, "text":"…", "confidence":0.9}]}. Keeping this boundary external lets a
/// local Parakeet installation evolve independently of this app and guarantees no cloud request.
struct ParakeetASREngine: ASREngine {
    let executableURL: URL?

    init(executableURL: URL? = UserDefaults.standard.string(forKey: "Spoken.parakeetRunnerPath").map(URL.init(fileURLWithPath:)) ) {
        self.executableURL = executableURL
    }

    func transcribe(audioURL: URL) async throws -> ASRResult {
        guard let executableURL else { throw ASRError.runnerNotConfigured }
        return try await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe()
            let error = Pipe()
            process.executableURL = executableURL
            process.arguments = [audioURL.path]
            process.standardOutput = output
            process.standardError = error
            try process.run()
            process.waitUntilExit()
            let stdout = output.fileHandleForReading.readDataToEndOfFile()
            let stderr = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            guard process.terminationStatus == 0 else {
                throw ASRError.runnerFailed(status: process.terminationStatus, stderr: stderr)
            }
            do {
                return try JSONDecoder().decode(ASRResult.self, from: stdout)
            } catch {
                throw ASRError.malformedResponse
            }
        }.value
    }
}

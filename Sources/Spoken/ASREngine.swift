import Foundation

protocol ASREngine: Sendable {
    func transcribe(audioURL: URL, duration: TimeInterval) async throws -> ASRResult
}

enum ASRError: Error, LocalizedError, Equatable {
    case handyNotFound
    case handyFailed(status: Int32, stderr: String)
    case malformedHandyResponse
    case selectedModelUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .handyNotFound:
            "Handy was not found. Install Handy or set its executable path in Spoken settings."
        case let .handyFailed(status, stderr):
            "Handy transcription failed (status \(status)): \(stderr)"
        case .malformedHandyResponse:
            "Handy did not return the expected JSON transcription response."
        case let .selectedModelUnavailable(model):
            "Handy does not have the selected model installed: \(model)."
        }
    }
}

/// Adapter for Handy's supported headless file-transcription CLI. Handy takes a 16 kHz mono
/// signed-16-bit PCM WAV and emits one text result for the whole file. Spoken turns that text into
/// one chunk-wide segment; exact word timings remain a later enhancement.
struct HandyASREngine: ASREngine {
    static let defaultModelID = "parakeet-tdt-0.6b-v3"
    static let bundledExecutableURL = URL(fileURLWithPath: "/Applications/Handy.app/Contents/MacOS/Handy")

    let executableURL: URL?
    let modelID: String

    init(
        executableURL: URL? = HandyASREngine.configuredExecutableURL(),
        modelID: String = UserDefaults.standard.string(forKey: "Spoken.handyModelID") ?? HandyASREngine.defaultModelID
    ) {
        self.executableURL = executableURL
        self.modelID = modelID
    }

    static func configuredExecutableURL() -> URL? {
        if let configured = UserDefaults.standard.string(forKey: "Spoken.handyExecutablePath"), !configured.isEmpty {
            return URL(fileURLWithPath: configured)
        }
        return FileManager.default.isExecutableFile(atPath: bundledExecutableURL.path) ? bundledExecutableURL : nil
    }

    func transcribe(audioURL: URL, duration: TimeInterval) async throws -> ASRResult {
        guard let executableURL, FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw ASRError.handyNotFound
        }
        let response: HandyFileTranscriptionResponse = try await run(
            executableURL: executableURL,
            arguments: ["--transcribe-file", audioURL.path, "--model", modelID, "--json"]
        )
        let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ASRResult(
            modelVersion: response.model,
            languageCode: "und",
            segments: text.isEmpty ? [] : [
                TranscriptSegment(id: UUID(), startOffset: 0, endOffset: duration, text: text, confidence: nil)
            ]
        )
    }

    /// Checks the installed model registry before starting a recording. Handy keeps stdout as JSON
    /// in headless mode, so this remains safe to call from app code without parsing log noise.
    func isSelectedModelInstalled() async throws -> Bool {
        guard let executableURL, FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw ASRError.handyNotFound
        }
        let models: [HandyModelInfo] = try await run(executableURL: executableURL, arguments: ["--list-models", "--json"])
        return models.contains { $0.id == modelID && $0.isDownloaded }
    }

    private func run<Response: Decodable & Sendable>(executableURL: URL, arguments: [String]) async throws -> Response {
        try await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe()
            let error = Pipe()
            process.executableURL = executableURL
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = error
            try process.run()
            process.waitUntilExit()
            let stdout = output.fileHandleForReading.readDataToEndOfFile()
            let stderr = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            guard process.terminationStatus == 0 else {
                throw ASRError.handyFailed(status: process.terminationStatus, stderr: stderr)
            }
            do {
                return try JSONDecoder().decode(Response.self, from: stdout)
            } catch {
                throw ASRError.malformedHandyResponse
            }
        }.value
    }
}

private struct HandyFileTranscriptionResponse: Decodable, Sendable {
    let model: String
    let text: String
}

private struct HandyModelInfo: Decodable, Sendable {
    let id: String
    let isDownloaded: Bool
}

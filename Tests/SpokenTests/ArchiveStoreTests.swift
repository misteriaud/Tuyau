import XCTest
@testable import Spoken

final class ArchiveStoreTests: XCTestCase {
    private var rootURL: URL!

    override func setUpWithError() throws {
        rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: rootURL)
    }

    func testAcceptedTranscriptIsSearchableLocally() async throws {
        let store = try ArchiveStore(rootURL: rootURL)
        let sessionID = UUID()
        let chunkID = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.createSession(id: sessionID, startedAt: start, deviceName: "Headphones", frontmostAppName: "Safari")
        let audioURL = rootURL.appendingPathComponent("chunk.caf")
        try Data().write(to: audioURL)
        try await store.stageChunk(id: chunkID, sessionID: sessionID, sequence: 0, startedAt: start, endedAt: start.addingTimeInterval(10), url: audioURL)
        let result = ASRResult(modelVersion: "parakeet-test", languageCode: "en", segments: [
            .init(id: UUID(), startOffset: 2, endOffset: 3, text: "decide the launch date", confidence: 0.9)
        ])
        try await store.saveTranscript(chunkID: chunkID, sessionID: sessionID, sessionStart: start, result: result)

        let matches = try await store.search("launch")
        XCTAssertEqual(matches.map(\.text), ["decide the launch date"])
        XCTAssertEqual(matches.first?.audioURL, audioURL)
        let sessions = try await store.sessions()
        XCTAssertEqual(sessions.first?.frontmostAppName, "Safari")
    }

    func testEmptyTranscriptDoesNotEnterSearch() async throws {
        let store = try ArchiveStore(rootURL: rootURL)
        let sessionID = UUID()
        let chunkID = UUID()
        let start = Date()
        try await store.createSession(id: sessionID, startedAt: start, deviceName: nil, frontmostAppName: nil)
        try await store.stageChunk(id: chunkID, sessionID: sessionID, sequence: 0, startedAt: start, endedAt: start, url: rootURL.appendingPathComponent("empty.caf"))
        try await store.saveTranscript(chunkID: chunkID, sessionID: sessionID, sessionStart: start, result: .init(modelVersion: "test", languageCode: "en", segments: []))
        let matches = try await store.search("anything")
        XCTAssertTrue(matches.isEmpty)
    }

    func testRecoveryMarksUnfinishedSessionInterrupted() async throws {
        let store = try ArchiveStore(rootURL: rootURL)
        let id = UUID()
        try await store.createSession(id: id, startedAt: Date(), deviceName: nil, frontmostAppName: nil)
        try await store.recoverInterruptedSessions()
        let sessions = try await store.sessions()
        XCTAssertEqual(sessions.first?.state, "interrupted")
    }
}

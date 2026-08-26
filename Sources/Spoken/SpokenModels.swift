import Foundation

struct SpokenSession: Identifiable, Sendable, Equatable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date?
    let state: String
    let deviceName: String?
    let frontmostAppName: String?
    let transcript: String?
}

struct SpokenSearchResult: Identifiable, Sendable, Equatable {
    let id: UUID
    let sessionID: UUID
    let startedAt: Date
    let text: String
    let audioURL: URL?
}

struct TranscriptSegment: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let startOffset: TimeInterval
    let endOffset: TimeInterval
    let text: String
    let confidence: Double?
}

struct ASRResult: Codable, Sendable, Equatable {
    let modelVersion: String
    let languageCode: String
    let segments: [TranscriptSegment]

    var text: String {
        segments.map(\.text).joined(separator: " ")
    }
}

enum AudioChunkState: String, Codable, Sendable {
    case staged
    case transcribing
    case accepted
    case empty
    case uncertain
    case failed
    case deleted
}

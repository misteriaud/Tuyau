import Foundation
import SQLite3

/// File-first archive index. Every mutating operation runs on this actor; WAV files are created by
/// the chunk writer before their path is committed here. SQLite FTS5 is local search, not a cloud
/// service or a second media store.
actor ArchiveStore {
    nonisolated(unsafe) private var database: OpaquePointer?
    let rootURL: URL

    init(rootURL: URL = ArchiveStore.defaultRootURL) throws {
        self.rootURL = rootURL
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let databaseURL = rootURL.appendingPathComponent("archive.sqlite")
        guard sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw ArchiveError.openFailed
        }
        try Self.execute(database, sql: "PRAGMA journal_mode=WAL;")
        try Self.execute(database, sql: """
            CREATE TABLE IF NOT EXISTS sessions (
                id TEXT PRIMARY KEY, started_at REAL NOT NULL, ended_at REAL,
                state TEXT NOT NULL, device_name TEXT, frontmost_app_name TEXT
            );
            CREATE TABLE IF NOT EXISTS audio_chunks (
                id TEXT PRIMARY KEY, session_id TEXT NOT NULL, sequence INTEGER NOT NULL,
                started_at REAL NOT NULL, ended_at REAL NOT NULL, path TEXT,
                state TEXT NOT NULL, error TEXT,
                FOREIGN KEY(session_id) REFERENCES sessions(id)
            );
            CREATE TABLE IF NOT EXISTS transcript_segments (
                id TEXT PRIMARY KEY, chunk_id TEXT NOT NULL, session_id TEXT NOT NULL,
                started_at REAL NOT NULL, ended_at REAL NOT NULL, text TEXT NOT NULL,
                confidence REAL, FOREIGN KEY(chunk_id) REFERENCES audio_chunks(id)
            );
            CREATE VIRTUAL TABLE IF NOT EXISTS transcript_fts USING fts5(text, segment_id UNINDEXED);
        """)
        // Lightweight forward migration for archives created before model provenance existed.
        if !Self.hasColumn(database, table: "audio_chunks", named: "model_version") {
            try Self.execute(database, sql: "ALTER TABLE audio_chunks ADD COLUMN model_version TEXT")
        }
    }

    deinit { sqlite3_close(database) }

    private static func execute(_ database: OpaquePointer?, sql: String) throws {
        var error: UnsafeMutablePointer<Int8>?
        guard sqlite3_exec(database, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "Unknown SQLite error"
            sqlite3_free(error)
            throw ArchiveError.sql(message: message)
        }
    }

    private static func hasColumn(_ database: OpaquePointer?, table: String, named column: String) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1), String(cString: name) == column { return true }
        }
        return false
    }

    static var defaultRootURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("run.maria.spoken", isDirectory: true)
    }

    /// Sessions left in `recording` after a process crash are retained and surfaced as interrupted;
    /// staged WAV files remain available for a later retry/review policy.
    func recoverInterruptedSessions() throws {
        try execute("UPDATE sessions SET state = 'interrupted', ended_at = COALESCE(ended_at, started_at) WHERE state = 'recording'")
    }

    func createSession(id: UUID, startedAt: Date, deviceName: String?, frontmostAppName: String?) throws {
        try execute("INSERT INTO sessions (id, started_at, state, device_name, frontmost_app_name) VALUES (?, ?, 'recording', ?, ?)", [id.uuidString, startedAt.timeIntervalSince1970, deviceName ?? NSNull(), frontmostAppName ?? NSNull()])
    }

    func finishSession(id: UUID, endedAt: Date, state: String = "finished") throws {
        try execute("UPDATE sessions SET ended_at = ?, state = ? WHERE id = ?", [endedAt.timeIntervalSince1970, state, id.uuidString])
    }

    func stageChunk(id: UUID, sessionID: UUID, sequence: Int, startedAt: Date, endedAt: Date, url: URL) throws {
        try execute("INSERT INTO audio_chunks (id, session_id, sequence, started_at, ended_at, path, state) VALUES (?, ?, ?, ?, ?, ?, 'staged')", [id.uuidString, sessionID.uuidString, sequence, startedAt.timeIntervalSince1970, endedAt.timeIntervalSince1970, url.path])
    }

    func markChunk(id: UUID, state: AudioChunkState, error: String? = nil) throws {
        try execute("UPDATE audio_chunks SET state = ?, error = ? WHERE id = ?", [state.rawValue, error ?? NSNull(), id.uuidString])
    }

    func saveTranscript(chunkID: UUID, sessionID: UUID, sessionStart: Date, result: ASRResult) throws {
        let chunkIDString = chunkID.uuidString
        for segment in result.segments where !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let startedAt = sessionStart.addingTimeInterval(segment.startOffset).timeIntervalSince1970
            let endedAt = sessionStart.addingTimeInterval(segment.endOffset).timeIntervalSince1970
            try execute("INSERT INTO transcript_segments (id, chunk_id, session_id, started_at, ended_at, text, confidence) VALUES (?, ?, ?, ?, ?, ?, ?)", [segment.id.uuidString, chunkIDString, sessionID.uuidString, startedAt, endedAt, segment.text, segment.confidence ?? NSNull()])
            try execute("INSERT INTO transcript_fts (text, segment_id) VALUES (?, ?)", [segment.text, segment.id.uuidString])
        }
        try execute("UPDATE audio_chunks SET state = ?, model_version = ? WHERE id = ?", [result.segments.isEmpty ? AudioChunkState.empty.rawValue : AudioChunkState.accepted.rawValue, result.modelVersion, chunkID.uuidString])
    }

    func sessions() throws -> [SpokenSession] {
        try query("SELECT s.id, s.started_at, s.ended_at, s.state, s.device_name, s.frontmost_app_name, (SELECT group_concat(text, ' ') FROM transcript_segments t WHERE t.session_id = s.id) FROM sessions s ORDER BY s.started_at DESC") { statement in
            SpokenSession(
                id: UUID(uuidString: string(statement, 0))!, startedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                endedAt: sqlite3_column_type(statement, 2) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                state: string(statement, 3), deviceName: optionalString(statement, 4), frontmostAppName: optionalString(statement, 5), transcript: optionalString(statement, 6)
            )
        }
    }

    func search(_ term: String) throws -> [SpokenSearchResult] {
        guard !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return try query("SELECT t.id, t.session_id, t.started_at, t.text, c.path FROM transcript_fts f JOIN transcript_segments t ON t.id = f.segment_id LEFT JOIN audio_chunks c ON c.id = t.chunk_id WHERE transcript_fts MATCH ? ORDER BY rank LIMIT 100", [term]) { statement in
            SpokenSearchResult(id: UUID(uuidString: string(statement, 0))!, sessionID: UUID(uuidString: string(statement, 1))!, startedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)), text: string(statement, 3), audioURL: optionalString(statement, 4).map(URL.init(fileURLWithPath:)))
        }
    }

    private func execute(_ sql: String, _ values: [Any] = []) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw ArchiveError.sql(message: errorMessage) }
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw ArchiveError.sql(message: errorMessage) }
    }

    private func query<T>(_ sql: String, _ values: [Any] = [], map: (OpaquePointer) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw ArchiveError.sql(message: errorMessage) }
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        var results: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW { results.append(try map(statement!)) }
        return results
    }

    private func bind(_ values: [Any], to statement: OpaquePointer?) throws {
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let result: Int32
            switch value {
            case let string as String: result = sqlite3_bind_text(statement, position, string, -1, SQLITE_TRANSIENT)
            case let number as Double: result = sqlite3_bind_double(statement, position, number)
            case let number as Int: result = sqlite3_bind_int64(statement, position, sqlite3_int64(number))
            case is NSNull: result = sqlite3_bind_null(statement, position)
            default: throw ArchiveError.unsupportedValue
            }
            guard result == SQLITE_OK else { throw ArchiveError.sql(message: errorMessage) }
        }
    }

    private var errorMessage: String { database.flatMap { sqlite3_errmsg($0) }.map(String.init(cString:)) ?? "Unknown SQLite error" }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
private func string(_ statement: OpaquePointer, _ index: Int32) -> String { String(cString: sqlite3_column_text(statement, index)) }
private func optionalString(_ statement: OpaquePointer, _ index: Int32) -> String? { sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : string(statement, index) }

enum ArchiveError: Error, LocalizedError, Equatable {
    case openFailed
    case sql(message: String)
    case unsupportedValue
    var errorDescription: String? { switch self { case .openFailed: "Could not open Spoken archive."; case let .sql(message): message; case .unsupportedValue: "Unsupported archive value." } }
}

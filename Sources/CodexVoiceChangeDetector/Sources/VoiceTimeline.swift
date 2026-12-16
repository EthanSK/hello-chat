// ================================================================
// **MOVED FROM — MOVE HISTORY**
// 2026-12-16 • VoiceCallMonitor.swift
// Extraction of existing launch-scoped saved boundaries for the Codex Voice change detector.
// ================================================================
import Foundation
import SQLite3

public enum VoiceTimeline {
    public static func databaseURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let codex = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        return codex.appendingPathComponent("sqlite/codex.db")
    }

    // This private schema is supplementary evidence, not a public Codex API.
    // Temporary calls can be memory-only, so their actual controls still win.
    public static func hasActiveCall(database: URL, since: Date) -> Bool? {
        activeSessions(database: database, since: since).map { !$0.isEmpty }
    }

    public static func activeSessions(database: URL, since: Date) -> Set<String>? {
        sessions(database: database, since: since)?.active
    }

    // Also report each exact session's own End record. Absence from the
    // active set alone is not proof that a call closed.
    public static func sessions(database: URL, since: Date) -> VoiceLedgerSessions? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else { if let db { sqlite3_close(db) }; return nil }
        defer { sqlite3_close(db) }
        let sql = """
            SELECT thread_id, json_extract(payload_json, '$.sessionId'),
                   json_extract(payload_json, '$.type'), json_extract(payload_json, '$.occurredAtMs')
            FROM thread_timeline_ledger
            WHERE host_id = 'local' AND json_valid(payload_json)
              AND json_extract(payload_json, '$.occurredAtMs') >= ?
              AND json_extract(payload_json, '$.type') IN ('session-started', 'session-ended')
            ORDER BY thread_id, sequence LIMIT 2000
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_double(statement, 1, since.timeIntervalSince1970 * 1000)
        var starts: [String: Int64] = [:], ended = Set<String>(), count = 0
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE {
                return count < 2000 ? VoiceLedgerSessions(startedAtMilliseconds: starts, ended: ended) : nil
            }
            guard result == SQLITE_ROW,
                  sqlite3_column_type(statement, 0) == SQLITE_TEXT, sqlite3_column_type(statement, 1) == SQLITE_TEXT,
                  sqlite3_column_type(statement, 3) == SQLITE_INTEGER,
                  let thread = sqlite3_column_text(statement, 0),
                  let session = sqlite3_column_text(statement, 1),
                  let kind = sqlite3_column_text(statement, 2) else { return nil }
            count += 1
            let key = String(cString: thread) + ":" + String(cString: session)
            switch String(cString: kind) {
            case "session-started":
                let startedAt = sqlite3_column_int64(statement, 3)
                starts[key] = min(starts[key] ?? startedAt, startedAt)
            case "session-ended": starts.removeValue(forKey: key); ended.insert(key)
            default: return nil
            }
        }
    }
}

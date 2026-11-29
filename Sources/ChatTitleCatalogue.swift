// Read the existing Codex local-chat catalogue without transcript bodies or
// guessed private pin files. Current-account pins come from native UI. — GPT-6.1 Sol
import Foundation
import SQLite3

enum ChatTitleCatalogue {
    typealias Entry = ChatTitleSearch.Entry<UUID>
    static let maximumEntries = 10_000
    static func read(database: URL, pinnedTitles: Set<String>?, deadline: TimeInterval) -> [Entry]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else { if let db { sqlite3_close(db) }; return nil }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 100)
        var statement: OpaquePointer?
        let sql = "SELECT thread_id, display_title FROM local_thread_catalog WHERE host_id='local' AND missing_candidate=0 AND length(display_title)>0 LIMIT \(maximumEntries + 1)"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        var entries: [Entry] = [], titles = Set<String>(), ids = Set<UUID>()
        while true {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            switch sqlite3_step(statement) {
            case SQLITE_DONE:
                // A native pinned name outside this exact local catalogue is not permission
                // to silently search an incomplete subset or open another account's chat.
                guard pinnedTitles.map({ $0.isSubset(of: titles) }) ?? true else { return nil }
                return entries
            case SQLITE_ROW:
                guard entries.count < maximumEntries,
                      sqlite3_column_bytes(statement, 0) <= 36,
                      let raw = sqlite3_column_text(statement, 0),
                      let id = UUID(uuidString: String(cString: raw)), ids.insert(id).inserted,
                      let value = sqlite3_column_text(statement, 1), sqlite3_column_bytes(statement, 1) <= 16_384 else { return nil }
                let title = String(cString: value)
                guard title.utf16.count <= 4096 else { return nil }
                titles.insert(title)
                entries.append(.init(id: id, title: title,
                                     pin: pinnedTitles.map { $0.contains(title) ? .pinned : .unpinned } ?? .unknown))
            default: return nil
            }
        }
    }
}

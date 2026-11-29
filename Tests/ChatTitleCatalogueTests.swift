// Real read-only SQLite catalogue boundaries; only task-owned fixture data. — GPT-6.1 Sol
import Foundation
import SQLite3

@main enum ChatTitleCatalogueTests {
    static func main() throws {
        guard let scratch = CommandLine.arguments.dropFirst().first ?? ProcessInfo.processInfo.environment["AGENT_SCRATCH_DIR"] else { fatalError("Needs disposable scratch") }
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let file = URL(fileURLWithPath: scratch).appendingPathComponent("catalogue.sqlite")
        precondition(!FileManager.default.fileExists(atPath: file.path), "Refuse an existing database")
        var db: OpaquePointer?
        precondition(sqlite3_open(file.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db); try? FileManager.default.removeItem(at: file) }
        func sql(_ s: String) { precondition(sqlite3_exec(db, s, nil, nil, nil) == SQLITE_OK) }
        sql("CREATE TABLE local_thread_catalog(host_id TEXT,thread_id TEXT,display_title TEXT,missing_candidate INTEGER)")
        let first = UUID(), second = UUID()
        sql("INSERT INTO local_thread_catalog VALUES('local','\(first.uuidString)','Kitchen audio',0),('local','\(second.uuidString)','Model Bar',0),('other','not-a-local-uuid','Other account',0),('local','missing','Removed chat',1)")
        var checks = 0
        func check(_ v: Bool, _ m: String) { precondition(v,m); checks += 1 }
        func read(_ pins: Set<String>? = nil, expired: Bool = false) -> [ChatTitleCatalogue.Entry]? {
            ChatTitleCatalogue.read(database: file, pinnedTitles: pins, deadline: ProcessInfo.processInfo.systemUptime + (expired ? -1 : 2))
        }
        check(read()?.count == 2, "Other account and missing entries excluded")
        let pinned = read(["Kitchen audio"])
        check(pinned?.first(where: { $0.id == first })?.pin == .pinned, "Native exact pin evidence applied")
        check(pinned?.first(where: { $0.id == second })?.pin == .unpinned, "No guessed pins")
        check(read()?.allSatisfy { $0.pin == .unknown } == true, "Wider search does not invent pin state")
        check(read(["Unavailable current pin"]) == nil, "Partial current-account catalogue refuses")
        check(read(expired: true) == nil, "Expired search stops")
        sql("INSERT INTO local_thread_catalog VALUES('local','bad-uuid','Bad entry',0)")
        check(read() == nil, "Invalid identity does not produce a partial best match")
        sql("DELETE FROM local_thread_catalog WHERE thread_id='bad-uuid'")
        sql("INSERT INTO local_thread_catalog VALUES('local','\(first.uuidString)','Conflicting title',0)")
        check(read() == nil, "Duplicate identity refuses")
        print("Passed \(checks) actual catalogue checks; no live database touched")
    }
}

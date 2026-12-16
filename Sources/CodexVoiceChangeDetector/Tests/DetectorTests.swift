// Test the standalone package without a host, live call, audio or Codex database.
import AppKit
import SQLite3
import XCTest
import CodexVoiceChangeDetector

final class DetectorTests: XCTestCase {
    private func read(_ live: Bool, _ saved: String? = nil, ended: Set<String> = [],
                      complete: Bool = true, pid: pid_t = 1) -> VoiceCallRead {
        VoiceCallRead(controlsPresent: live, controlsComplete: complete, applicationAbsent: false,
                      process: pid, ledger: saved == nil && ended.isEmpty ? nil :
                        .init(startedAtMilliseconds: saved.map { [$0: 1] } ?? [:], ended: ended))
    }

    func testComposerProvesPresenceOnly() {
        let actions = ["Steer", "Unmute speakers", "Mute microphone", "Add files and more"]
        XCTAssertTrue(VoiceComposer.isLive(buttons: actions, hasEditor: true))
        XCTAssertFalse(VoiceComposer.isLive(buttons: actions, hasEditor: false))
        for extra in ["Start voice chat", "Cancel voice chat", "Mute speakers", "Unmute microphone"] {
            XCTAssertFalse(VoiceComposer.isLive(buttons: actions + [extra], hasEditor: true))
        }
        var tracker = VoiceCallTracker()
        var input = read(true, "stale")
        input.identityEligible = false
        let observation = tracker.observe(input).observations.last
        XCTAssertEqual(observation?.presence, .active)
        XCTAssertNil(observation?.verifiedCallIdentifier)
    }

    func testIndependentTemporaryCall() {
        var a = VoiceCallTracker(), b = VoiceCallTracker()
        XCTAssertEqual(a.observe(read(true)).observations.last?.presence, .active)
        XCTAssertEqual(b.presence, .unknown)
        XCTAssertNil(b.observe(read(false, "stale")).observations.last?.verifiedCallIdentifier)
        XCTAssertEqual(b.presence, .unknown)
        XCTAssertEqual(a.observe(read(false, complete: false)).observations.last?.presence, .unknown)
        XCTAssertTrue(a.observe(read(false)).readAgain)
        XCTAssertEqual(a.observe(read(false)).observations.last?.presence, .inactive)
    }

    func testReplacementNeedsFreshControls() {
        var tracker = VoiceCallTracker()
        _ = tracker.observe(read(true, "A"))
        XCTAssertEqual(tracker.observe(read(false, "B", ended: ["A"])).observations.map(\.presence), [.inactive, .unknown])
        XCTAssertEqual(tracker.observe(read(true, "B")).observations.last?.verifiedCallIdentifier, "B")
        XCTAssertEqual(tracker.observe(read(true, "C", ended: ["B"])).observations.map(\.presence), [.inactive, .active])
        XCTAssertEqual(tracker.observe(read(true, ended: ["C"])).observations.last?.presence, .inactive)
        XCTAssertEqual(tracker.observe(read(true, pid: 2)).observations.last?.presence, .active)
    }

    func testUnavailableLedgerCannotKeepAStaleStartAlive() {
        var tracker = VoiceCallTracker()
        _ = tracker.observe(read(true, "A"))
        XCTAssertTrue(tracker.observe(read(false)).readAgain)
        XCTAssertEqual(tracker.observe(read(false)).observations.last?.presence, .inactive)
    }

    @MainActor func testTwoSubscriptionsAndDatabaseReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("fixture.db")
        XCTAssertNil(VoiceTimeline.sessions(database: url, since: .distantPast))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        func replace(_ statement: String) throws {
            let temp = root.appendingPathComponent(UUID().uuidString)
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(temp.path, &db), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(db, statement, nil, nil, nil), SQLITE_OK)
            sqlite3_close(db)
            XCTAssertEqual(rename(temp.path, url.path), 0)
        }
        try replace("CREATE TABLE other(dummy)")
        XCTAssertNil(VoiceTimeline.sessions(database: url, since: .distantPast))
        let changed = expectation(description: "only remaining client sees a saved call")
        var stoppedEvents = 0
        let first = VoiceChangeEvents(database: url, launchDate: { .distantPast }) { _ in stoppedEvents += 1 }
        let second = VoiceChangeEvents(database: url, launchDate: { .distantPast }) { event in
            if case .sessions = event { changed.fulfill() }
        }
        first.start()
        second.start()
        defer { second.stop() }
        first.stop()
        XCTAssertEqual(first.eventSourceCounts.files, 0)
        XCTAssertEqual(second.eventSourceCounts.files, 2)
        let ready = expectation(description: "initial incompatible schema read")
        second.onMetadataChanged = { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 4)
        second.onMetadataChanged = nil
        try replace("""
            CREATE TABLE thread_timeline_ledger(host_id, thread_id, sequence, payload_json);
            INSERT INTO thread_timeline_ledger VALUES('local','chat',1,
            '{"sessionId":"A","type":"session-started","occurredAtMs":\(Int64(Date().timeIntervalSince1970 * 1000) + 1000)}');
            """)
        XCTAssertEqual(VoiceTimeline.activeSessions(database: url, since: .distantPast), ["chat:A"])
        await fulfillment(of: [changed], timeout: 4)
        XCTAssertEqual(stoppedEvents, 0)
    }
}

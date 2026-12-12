// Exercise the actual shared speech/control history owner with inert windows and
// input posting. No user window is ordered and no native event is dispatched. — GPT-6.1 Sol
import AppKit
import CoreGraphics
import XCTest
@testable import HelloChat

@MainActor final class HistoryCommandIntegrationTests: XCTestCase {
    private final class FeedbackWindow: NSWindow {
        var raises = 0
        override func orderFrontRegardless() { raises += 1 }
    }
    private func isolated() throws {
        guard let path = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              path == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: path + "/control-fixture-owner") else { throw XCTSkip("Needs isolated app profile") }
    }
    func testHomeFeedbackYieldsBeforeTheSameOrdinaryHistoryControlPosts() async throws {
        try isolated()
        let pid = try XCTUnwrap(NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let target = AppCandidate(id: "fixture.active", names: ["Fixture"], url: nil, pid: pid)
        var coversPointer = false, reveals = 0, posts: [UInt32] = []
        let model = GateModel(enableSpotifyControl: false)
        model.bringHomeForward = true
        let window = FeedbackWindow(contentRect: .init(x: -20000, y: -20000, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        model.phraseWindow.attach(window)
        var e = DesktopCommands.Environment()
        e.session = { .interactive }; e.running = { [target] }; e.isFrontmost = { $0 == target }
        e.reveal = { app in
            XCTAssertEqual(app, target); XCTAssertTrue(coversPointer)
            reveals += 1; coversPointer = false; return true
        }
        e.activate = { _ in XCTFail("History must never activate another app"); return false }
        e.open = { _ in XCTFail("History must never open an app"); return false }
        model.desktopCommands = DesktopCommands(environment: e)
        model.historyNavigation.session = { .interactive }; model.historyNavigation.trusted = { true }
        // The fixture models an ordinary app even when Codex is frontmost. Never
        // route its fake navigation to a live shortcut. Found and fixed by GPT-6.3 Astra.
        model.historyNavigation.codexShortcut = { _, _, _ in nil }
        model.historyNavigation.frontmost = { pid }
        model.historyNavigation.post = { pair, tap in
            XCTAssertFalse(coversPointer, "Home was yielded before mouse-button input")
            XCTAssertEqual(tap, .cghidEventTap); XCTAssertEqual(pair.map(\.type), [.otherMouseDown, .otherMouseUp])
            posts.append(UInt32(pair[0].getIntegerValueField(.mouseEventButtonNumber)))
        }
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        for direction in HistoryNavigation.Direction.allCases {
            let prior = window.raises
            // This row tests the actual presentation/yield owner, not speech admission. The
            // registry tests inject speech; inventing the same word range for Back and Forward
            // correctly hits their shared occurrence guard. — GPT-6.1 Sol
            XCTAssertTrue(model.phraseWindow.show())
            XCTAssertEqual(window.raises, prior + 1, "Keep the user's normal Home feedback")
            coversPointer = true
            let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": "desktop.navigate", "arguments": ["direction": direction.rawValue]]))
            let outcome = try await control.handle(request)
            XCTAssertEqual(outcome.state, .sent)
        }
        XCTAssertEqual(reveals, 2); XCTAssertEqual(posts, [3, 4]); XCTAssertFalse(window.isVisible)
        XCTAssertFalse(model.enabled)
        await model.notificationReplies.shutdown()
    }
    func testProcessOnlyAppIdentityUsesTheSameNativeOwnershipGuard() throws {
        try isolated()
        let app = AppCandidate(id: "pid:42", names: ["Standalone fixture"], url: nil, pid: 42)
        XCTAssertTrue(PhraseWindowPresentation.matchesFrontmost(app, pid: 42, bundleID: nil, bundleURL: nil))
        XCTAssertFalse(PhraseWindowPresentation.matchesFrontmost(app, pid: 43, bundleID: nil, bundleURL: nil))
        XCTAssertFalse(PhraseWindowPresentation.matchesFrontmost(app, pid: 42, bundleID: "another.app", bundleURL: nil))
        XCTAssertFalse(PhraseWindowPresentation.matchesFrontmost(.init(id: "pid:42", names: [], url: nil, pid: nil), pid: 42, bundleID: nil, bundleURL: nil))
    }
    func testHomeMustClearEveryWindowOfTheSameTargetApp() throws {
        try isolated()
        func row(_ id: Int, _ pid: Int32) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: 0]
        }
        let upper = row(10, 42), lower = row(20, 42), home = row(99, 100)
        XCTAssertEqual(PhraseWindowPresentation.backmostTargetWindow(in: [upper, home, lower], pid: 42), 20)
        XCTAssertFalse(PhraseWindowPresentation.isBelowAllTargets(ownNumber: 99, pid: 42, windows: [upper, home, lower]))
        XCTAssertTrue(PhraseWindowPresentation.isBelowAllTargets(ownNumber: 99, pid: 42, windows: [upper, lower, home]))
        XCTAssertFalse(PhraseWindowPresentation.isBelowAllTargets(ownNumber: 99, pid: 42, windows: [upper, home, lower, row(30, 42)]))
        XCTAssertFalse(PhraseWindowPresentation.isBelowAllTargets(ownNumber: 99, pid: 100, windows: [home]))
    }
    func testUnconfirmedOrChangedTargetNeverPostsHistoryOrBorrowsFocus() async throws {
        try isolated()
        let model = GateModel(enableSpotifyControl: false)
        let target = AppCandidate(id: "fixture.active", names: ["Fixture"], url: nil, pid: 42)
        var front = true, revealAllowed = false, reveals = 0, posts = 0
        var e = DesktopCommands.Environment()
        e.session = { .interactive }; e.running = { [target] }; e.isFrontmost = { _ in front }
        e.reveal = { _ in reveals += 1; return revealAllowed }
        e.activate = { _ in XCTFail("No activation fallback"); return false }
        e.open = { _ in XCTFail("No launch fallback"); return false }
        model.desktopCommands = DesktopCommands(environment: e)
        model.historyNavigation.session = { .interactive }; model.historyNavigation.trusted = { true }
        model.historyNavigation.frontmost = { 42 }; model.historyNavigation.post = { _, _ in posts += 1 }
        XCTAssertFalse(model.sendHistory(.back, expectedPID: 42)); XCTAssertEqual(reveals, 1); XCTAssertEqual(posts, 0)
        front = false; revealAllowed = true
        XCTAssertFalse(model.sendHistory(.forward, expectedPID: 42)); XCTAssertEqual(reveals, 1); XCTAssertEqual(posts, 0)
        front = true; e.reveal = { _ in reveals += 1; front = false; return true }
        model.desktopCommands = DesktopCommands(environment: e)
        XCTAssertFalse(model.sendHistory(.back, expectedPID: 42)); XCTAssertEqual(reveals, 2); XCTAssertEqual(posts, 0)
        front = true; model.historyNavigation.session = { .locked }
        XCTAssertFalse(model.sendHistory(.forward, expectedPID: 42)); XCTAssertEqual(reveals, 2); XCTAssertEqual(posts, 0)
        model.historyNavigation.session = { .interactive }; model.historyNavigation.trusted = { false }
        XCTAssertFalse(model.sendHistory(.back, expectedPID: 42)); XCTAssertEqual(reveals, 2); XCTAssertEqual(posts, 0)
        XCTAssertFalse(model.sendHistory(.back, expectedPID: 43)); XCTAssertEqual(posts, 0)
        model.historyNavigation.trusted = { true }
        var permitted = true
        e.reveal = { _ in reveals += 1; permitted = false; return true }
        model.desktopCommands = DesktopCommands(environment: e)
        XCTAssertFalse(model.sendHistory(.back, expectedPID: 42, valid: { permitted }))
        XCTAssertEqual(reveals, 3); XCTAssertEqual(posts, 0, "Expiry during Home preparation cannot dispatch")
        await model.notificationReplies.shutdown()
    }
}

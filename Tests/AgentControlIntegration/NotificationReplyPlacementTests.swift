import AppKit
import XCTest
@testable import HelloChat

@MainActor final class NotificationReplyPlacementTests: XCTestCase {
    private typealias Placement = NotificationReplyPlacement
    private let area = CGRect(x: 0, y: 0, width: 3440, height: 1410)
    private let overlay = CGRect(x: 1466, y: 1288, width: 509, height: 150)

    func testOnlyVisibleSkydiveOverlaysUseGlobalDesktopCoordinates() {
        func row(_ rect: CGRect, owner: Int32 = 51, layer: Int = 104, visible: Bool = true, alpha: Double = 1) -> [String: Any] {
            [kCGWindowOwnerPID as String: NSNumber(value: owner), kCGWindowLayer as String: layer,
             kCGWindowIsOnscreen as String: visible, kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: rect.dictionaryRepresentation]
        }
        let main = CGRect(x: 1466, y: 2, width: 509, height: 150)
        let upper = CGRect(x: 3540, y: -912, width: 397, height: 166)
        let rows = [row(main), row(upper), row(main, owner: 88), row(main, layer: 0),
                    row(main, visible: false), row(main, alpha: 0), row(.zero), [:]]
        XCTAssertEqual(Placement.frames(in: rows, owners: [51], desktopTop: 1440),
                       [overlay, CGRect(x: 3540, y: 2186, width: 397, height: 166)])
        XCTAssertTrue(Placement.frames(in: rows, owners: [], desktopTop: 1440).isEmpty)
    }

    func testMovesOnlyOnIntersectionAndStaysOnScreen() {
        let frame = CGRect(x: 1571, y: 1195, width: 480, height: 200)
        let desktop = CGRect(x: 0, y: 0, width: 3440, height: 1440)
        let adjacent = CGRect(x: frame.maxX, y: frame.minY, width: 170, height: 100)
        for obstacles in [[], [desktop], [adjacent], [overlay.offsetBy(dx: -3440, dy: 0)], [overlay.offsetBy(dx: 0, dy: -400)]] {
            XCTAssertEqual(Placement.avoidingSkydive(frame, in: area, frames: obstacles), frame)
        }
        let right = Placement.avoidingSkydive(frame, in: area, frames: [overlay, desktop])
        XCTAssertEqual(right.minX, overlay.maxX + 12)
        XCTAssertEqual(right.maxY, frame.maxY)
        XCTAssertEqual(right.size, frame.size)
        let wider = overlay.offsetBy(dx: 103, dy: 0)
        let unrelated = overlay.offsetBy(dx: -960, dy: 0)
        XCTAssertEqual(Placement.avoidingSkydive(frame, in: area, frames: [unrelated, overlay, wider]).minX, wider.maxX + 12)
        let left = Placement.avoidingSkydive(frame, in: CGRect(x: 0, y: 0, width: 2160, height: 1410), frames: [overlay])
        XCTAssertEqual(left.maxX, overlay.minX - 12)
        let narrow = CGRect(x: 1400, y: 0, width: 720, height: 1410)
        let below = Placement.avoidingSkydive(frame, in: narrow, frames: [overlay])
        XCTAssertEqual(below.maxY, overlay.minY - 12)
        XCTAssertTrue(narrow.contains(below))
        XCTAssertEqual(Placement.avoidingSkydive(frame, in: frame.insetBy(dx: -9, dy: -9), frames: [overlay]), frame)
    }

    func testRealPanelsKeepSavedPositionAndDraftThroughTemporaryMove() throws {
        let suite = "HChatPlacement." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "notificationReplyHUDPositions"
        let saved = ["main": [1571.0, 1395.0]]
        defaults.set(saved, forKey: key)
        let hud = NotificationReplyHUD(defaults: defaults, showsWindows: false)
        defer { hud.clear() }
        hud.displays = { [area] in
            [.init(id: 1, area: area, key: "main", name: "Main"),
             .init(id: 2, area: CGRect(x: -1728, y: -289, width: 1728, height: 1085), key: "other", name: "Other")]
        }
        var visible = [overlay], reads = 0
        hud.skydiveFrames = { reads += 1; return visible }
        let event = UUID()
        hud.show(.init(event: event, phase: .preparing, reason: "", spokenText: "Hello"))
        let panel = try XCTUnwrap(hud.panels[1])
        XCTAssertEqual(panel.frame.minX, overlay.maxX + 12)
        XCTAssertEqual(panel.frame.maxY, 1395)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(hud.panels[2]?.frame.midX, -864)
        panel.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        var update = NotificationReplyCoordinator.Presentation(event: event, phase: .composing, reason: "",
            spokenText: "Hello", replyText: "Draft to keep")
        update.typingReply = true
        hud.show(update)
        XCTAssertEqual(panel.frame.minX, overlay.maxX + 12)
        XCTAssertEqual(hud.presentation?.replyText, "Draft to keep")
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(defaults.dictionary(forKey: key) as? [String: [Double]], saved)
        visible = []
        hud.show(.init(event: UUID(), phase: .preparing, reason: "", spokenText: "Next"))
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(panel.frame.minX, 1571)
        XCTAssertEqual(panel.frame.maxY, 1395)
        visible = [overlay]
        hud.show(update)
        XCTAssertEqual(panel.frame.minX, overlay.maxX + 12)
        let moved = panel.frame.offsetBy(dx: -200, dy: -10)
        panel.setFrame(moved, display: false)
        panel.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        hud.show(update)
        XCTAssertEqual(panel.frame.minX, moved.minX, "A deliberate drag wins for this reply")
        hud.show(.init(event: UUID(), phase: .preparing, reason: "", spokenText: "Another"))
        XCTAssertEqual(panel.frame.minX, overlay.maxX + 12)
        visible = []
        hud.show(.init(event: UUID(), phase: .preparing, reason: "", spokenText: "Clear"))
        XCTAssertEqual(panel.frame.minX, moved.minX)
        XCTAssertEqual(panel.frame.maxY, moved.maxY)
    }
}

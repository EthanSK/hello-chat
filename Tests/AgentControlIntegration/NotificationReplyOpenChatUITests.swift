// Hidden native HUD checks for Ethan's explicit Open chat action. No navigation, audio,
// microphone or model: only an event-recording closure and offscreen native views. — GPT-6.1 Sol
import AppKit
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class NotificationReplyOpenChatUITests: XCTestCase {
    private typealias P = NotificationReplyCoordinator.Presentation
    private let reference = "Agent Flow Bridge: the notification's exact original chat stays the destination."
    private func value(_ event: UUID = UUID(), phase: NotificationReplyCore.Phase = .releasing,
                       canOpen: Bool = true, typing: Bool = false, long: Bool = false) -> P {
        var v = P(event: event, phase: phase, reason: phase == .cancelled ? "recognition-audio-gap" : "",
                  spokenText: long ? String(repeating: reference + " ", count: 30) : reference,
                  replyText: long ? String(repeating: "Keep this exact draft. ", count: 40) : "Yes, you may",
                  replyAccepted: true)
        v.canOpenChat = canOpen; v.typingReply = typing; v.canSubmitTypedReply = typing
        return v
    }
    private func withHUD(_ body: (NotificationReplyHUD) throws -> Void) throws {
        let suite = "HChatOpenChat." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let hud = NotificationReplyHUD(defaults: defaults, showsWindows: false)
        defer { hud.clear(); defaults.removePersistentDomain(forName: suite) }
        try body(hud)
    }
    func testDismissAndShutUpKeepTheRenderedEventWhenThePanelChanges() throws {
        try withHUD { hud in
            var dismissed: [UUID] = []
            hud.onDismiss = { dismissed.append($0) }
            let old = value(phase: .announcing), current = value(phase: .announcing)
            hud.show(old)
            let oldAction = hud.dismissAction(for: old)
            hud.show(current)
            oldAction()
            XCTAssertEqual(hud.presentation?.event, current.event)
            XCTAssertTrue(dismissed.isEmpty, "An old Shut up button cannot stop the replacement notification")
            hud.dismissAction(for: current)()
            XCTAssertEqual(dismissed, [current.event])
            XCTAssertNil(hud.presentation)
            XCTAssertTrue(hud.panels.isEmpty)
            hud.dismissAction(for: current)()
            XCTAssertEqual(dismissed, [current.event], "Repeated button callbacks stay once-only")
        }
    }
    func testDefaultAndMissingHandlerDoNotOfferNavigation() throws {
        let plain = P(event: UUID(), phase: .delivered, reason: "", spokenText: reference)
        XCTAssertFalse(plain.canOpenChat)
        XCTAssertFalse(NotificationReplyHUDContent(presentation: plain, openChat: {}).offersOpenChat)
        XCTAssertFalse(NotificationReplyHUDContent(presentation: value()).offersOpenChat)
        XCTAssertTrue(NotificationReplyHUDContent(presentation: value(), openChat: {}).offersOpenChat)
        try withHUD { hud in
            hud.show(value())
            XCTAssertNil(hud.openChatAction(for: try XCTUnwrap(hud.presentation)))
            hud.onOpenChat = { _ in XCTFail("Disabled navigation must not fire") }
            hud.show(value(canOpen: false))
            XCTAssertNil(hud.openChatAction(for: try XCTUnwrap(hud.presentation)))
        }
    }
    func testExplicitClickUsesRenderedEventAndNeverChangesReply() throws {
        try withHUD { hud in
            var opened: [UUID] = [], other = 0
            hud.onOpenChat = { opened.append($0) }
            hud.onDismiss = { _ in other += 1 }; hud.onSubmitTyped = { _ in other += 1 }
            hud.onBeginTyping = { _ in other += 1 }; hud.onTypedTextChanged = { _, _ in other += 1 }
            let v = value(phase: .composing, typing: true)
            hud.show(v)
            XCTAssertTrue(opened.isEmpty, "Publishing a button never opens a chat")
            let click = try XCTUnwrap(hud.openChatAction(for: v))
            click()
            XCTAssertEqual(opened, [v.event]); XCTAssertEqual(other, 0)
            XCTAssertEqual(hud.presentation?.replyText, v.replyText)
            XCTAssertEqual(hud.presentation?.phase, .composing)
            XCTAssertNil(hud.focusDisplay)
            XCTAssertTrue(hud.panels.values.allSatisfy { !$0.isVisible && !$0.allowsKey })
            // An old rendered control must not target a replacement notification.
            let replacement = value()
            hud.show(replacement); click()
            XCTAssertEqual(opened, [v.event])
            let current = try XCTUnwrap(hud.openChatAction(for: replacement))
            var disabled = replacement; disabled.canOpenChat = false
            hud.show(disabled); current()
            XCTAssertEqual(opened, [v.event], "A withdrawn capability refuses an already-rendered click")
            hud.clear(); current()
            XCTAssertEqual(opened, [v.event])
        }
    }
    func testEndingKeepsExactEventAndExistingReadDuration() throws {
        try withHUD { hud in
            var opened: [UUID] = []; hud.onOpenChat = { opened.append($0) }
            for phase in [NotificationReplyCore.Phase.releasing, .queued, .delivered, .cancelled, .unavailable] {
                hud.clear()
                let v = value(phase: phase)
                hud.show(v)
                let click = try XCTUnwrap(hud.openChatAction(for: v)); click()
                XCTAssertEqual(opened.last, v.event)
                if NotificationReplyHUD.lingers(v) {
                    hud.show(nil)
                    XCTAssertEqual(hud.presentation?.event, v.event)
                    try XCTUnwrap(hud.openChatAction(for: v))()
                    XCTAssertEqual(opened.last, v.event)
                }
                var without = v; without.canOpenChat = false
                XCTAssertEqual(NotificationReplyHUD.readSeconds(v), NotificationReplyHUD.readSeconds(without))
            }
        }
    }
    func testCompactNativeLayoutsKeepReferenceAndControlsVisible() throws {
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("No native display for hidden layout") }
        try withHUD { hud in
            hud.onOpenChat = { _ in XCTFail("Rendering must not navigate") }
            var typed = value(phase: .composing, typing: true, long: true)
            typed.typingError = "Your reply is too long. Shorten it to send."
            let cases: [(String, P)] = [
                ("sending", value()), ("sent", value(phase: .delivered)),
                ("interrupted-long", value(phase: .cancelled, long: true)),
                ("typing-long", typed), ("announcing", value(phase: .announcing)),
                ("waiting", value(phase: .waiting))
            ]
            for (name, v) in cases {
                hud.clear(); hud.show(v)
                for panel in hud.panels.values {
                    panel.contentView?.layoutSubtreeIfNeeded()
                    XCTAssertFalse(panel.isVisible)
                    XCTAssertLessThanOrEqual(panel.host.fittingSize.height, panel.frame.height + 1, name + " must not crop")
                    XCTAssertLessThanOrEqual(panel.frame.height, 286.5, name + " stays compact")
                }
                if let folder = ProcessInfo.processInfo.environment["HCHAT_NOTIFICATION_HUD_CAPTURE_DIR"],
                   let view = hud.panels.values.first?.contentView {
                    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    let path = URL(fileURLWithPath: folder).appendingPathComponent("open-chat-" + name + ".png")
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: path)
                }
            }
        }
    }
}

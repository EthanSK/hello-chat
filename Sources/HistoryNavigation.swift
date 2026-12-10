// Ethan: “send it in the same way Agent Mouse sends its back and forth.”
// Reuse its ordinary auxiliary button pair AND cghidEventTap delivery. Posting to a
// process queue bypassed the hardware-input route. No caret keys or focus change. — GPT-6.1 Sol
import AppKit
import ApplicationServices
import CoreGraphics

struct HistoryNavigation {
    enum Direction: String, CaseIterable, Hashable {
        case back, forward
        var button: UInt32 { self == .back ? 3 : 4 }
        var slot: PhraseSlot { self == .back ? .backPhrase : .forwardPhrase }
    }
    var session: () -> DesktopSessionState = { .current }
    var trusted: () -> Bool = { AXIsProcessTrusted() }
    var frontmost: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var makeEvents: (Direction) -> [CGEvent]? = Self.events
    var prepareTarget: @MainActor (pid_t) -> Bool = { _ in true }
    var post: ([CGEvent], CGEventTapLocation) -> Void = { events, tap in events.forEach { $0.post(tap: tap) } }
    // Codex has configured history shortcuts; other apps retain Ethan's Mouse
    // auxiliary-button route. A refused Codex post never falls back to a click. — GPT-6.1 Sol
    var codexShortcut: (Direction, pid_t, () -> Bool) -> Bool? = { _, _, _ in nil }

    @MainActor func perform(_ direction: Direction, expectedPID: pid_t, valid: () -> Bool = { true }) -> Bool {
        guard expectedPID > 0, valid(), session() == .interactive, trusted(), frontmost() == expectedPID else { return false }
        if let sent = codexShortcut(direction, expectedPID, valid) { return sent }
        guard prepareTarget(expectedPID), frontmost() == expectedPID,
              let events = makeEvents(direction), events.count == 2, frontmost() == expectedPID, valid() else { return false }
        post(events, .cghidEventTap)
        return true // Submitted only: the receiving app owns its navigation behavior.
    }
    static func events(_ direction: Direction) -> [CGEvent]? {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let button = CGMouseButton(rawValue: direction.button),
              let location = CGEvent(source: source)?.location,
              let down = CGEvent(mouseEventSource: source, mouseType: .otherMouseDown,
                  mouseCursorPosition: location, mouseButton: button),
              let up = CGEvent(mouseEventSource: source, mouseType: .otherMouseUp,
                  mouseCursorPosition: location, mouseButton: button) else { return nil }
        return [down, up]
    }
}

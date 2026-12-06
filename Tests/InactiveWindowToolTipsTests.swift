// Invisible native windows verify the background-tooltip flag, not a real hover
// or the cause of Ethan's missing help. — Claude Opus 5.5; GPT-6.1 Sol
import AppKit
import Foundation

@main enum InactiveWindowToolTipsTests {
    @MainActor static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        _ = NSApplication.shared
        func window() -> NSWindow {
            let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 300, height: 200),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            return window
        }
        let center = NotificationCenter()
        let home = window(), sheet = window(), panel = window()
        check(!home.allowsToolTipsWhenApplicationIsInactive, "AppKit's default hides tooltips while another app is active")
        InactiveWindowToolTips.install(center: center)
        InactiveWindowToolTips.install(center: center) // A second launch path adds no duplicate observers.
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: home)
        center.post(name: NSWindow.didBecomeKeyNotification, object: sheet)
        center.post(name: NSWindow.didBecomeMainNotification, object: panel)
        check(home.allowsToolTipsWhenApplicationIsInactive, "A window shown beside the active app keeps its tooltips")
        check(sheet.allowsToolTipsWhenApplicationIsInactive, "A gear sheet keeps its tooltips after you switch apps")
        check(panel.allowsToolTipsWhenApplicationIsInactive, "Any H Chat window that becomes main keeps its tooltips")
        center.post(name: NSWindow.didBecomeKeyNotification, object: nil)
        check(!home.isVisible && !sheet.isVisible && !panel.isVisible, "No user-visible window or focus change")
        [home, sheet, panel].forEach { $0.close() }
        print("Passed \(checks) inactive-window tooltip checks; invisible native windows only")
    }
}

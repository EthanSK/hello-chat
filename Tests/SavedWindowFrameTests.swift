// Actual native decoding regression on an invisible window; no user window or defaults writes. — GPT-6.1 Sol
import AppKit
import Foundation

@main enum SavedWindowFrameTests {
    @MainActor static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        let available = CGRect(x: 3440, y: 1295, width: 1920, height: 1050)
        let saved = "4499 1450 565 759 3440 1295 1920 1050 "
        let expected = CGRect(x: 4499, y: 1450, width: 565, height: 759)
        check(SavedWindowFrame.exact(saved, visibleFrames: [available]) == expected, "Keep the valid multi-display Home frame")
        check(SavedWindowFrame.exact(saved, visibleFrames: []) == nil, "Disconnected display uses existing native recovery")
        check(SavedWindowFrame.exact(saved, visibleFrames: [.init(x: 0, y: 0, width: 1024, height: 768)]) == nil, "A changed layout cannot strand Home offscreen")
        for invalid in ["", "4499 1450 565", "x 1450 565 759", "nan 0 565 759", "0 inf 565 759", "0 0 -5 30", "0 0 5 0"] {
            check(SavedWindowFrame.exact(invalid, visibleFrames: [available]) == nil, "Malformed frame refused")
        }
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 565, height: 759), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrame(SavedWindowFrame.exact(saved, visibleFrames: [available])!, display: true)
        check(window.frame == expected, "The production exact-frame route is accepted by AppKit")
        check(!window.isVisible, "Native regression has no visible user window")
        window.close()
        print("Passed \(checks) saved Home frame checks; invisible native window only")
    }
}

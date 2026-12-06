// Ethan, 6 December 2026: "If I hover over it, it should have the tooltip explaining what it
// is. Like, right now, I don't know what repeat count means ... I'm hovering over it, there's
// no tooltip." The Repeat count checkbox already had `.help` text, so the wording wasn't the
// only gap. AppKit hides every tooltip in an app's windows while another app is frontmost
// (NSWindow.allowsToolTipsWhenApplicationIsInactive defaults to false). This can
// hide help beside an active Codex window. The original incident's cause and an
// actual background hover remain separate from the native flag test. — Claude Opus 5.5;
// evidence wording clarified by GPT-6.1 Sol.
import AppKit

/// Lets every H Chat window, including gear sheets, Settings and the notification Reply panel,
/// show its hover tooltips while another app is active. The windows are created by SwiftUI, so
/// this watches AppKit's own window notifications instead of reaching into each scene.
@MainActor enum InactiveWindowToolTips {
    private static var observers: [NSObjectProtocol] = []

    /// Registers once per launch. A window gets the flag when it first becomes visible
    /// (occlusion change) or key, which covers Home, Settings, sheets and panels. Only tooltip
    /// display changes: focus, activation and window order stay exactly as before.
    static func install(center: NotificationCenter = .default) {
        guard observers.isEmpty else { return }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didBecomeMainNotification] {
            // queue nil runs synchronously on the posting thread. AppKit posts window
            // notifications on the main thread; an unexpected background post hops there first.
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { note in
                guard let window = note.object as? NSWindow else { return }
                if Thread.isMainThread { MainActor.assumeIsolated { allow(window) } }
                else { DispatchQueue.main.async { MainActor.assumeIsolated { allow(window) } } }
            })
        }
        // Windows that already exist before installation (normally none) are covered too.
        NSApplication.shared.windows.forEach(allow)
    }

    static func allow(_ window: NSWindow) {
        if !window.allowsToolTipsWhenApplicationIsInactive { window.allowsToolTipsWhenApplicationIsInactive = true }
    }
}

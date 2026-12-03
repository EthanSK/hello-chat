// Read macOS's window visibility for Home's optional display work. MainView uses this
// event-driven signal for its meter and transcript; listening and commands keep their own
// lifecycle. No polling, process suspension or window/focus changes. — GPT-6.1 Sol
import AppKit
import SwiftUI

@MainActor struct WindowRenderingVisibility: NSViewRepresentable {
    typealias VisibilityReader = @MainActor (NSView) -> Bool
    let onChange: @MainActor (Bool) -> Void
    var readVisibility: VisibilityReader = WindowRenderingVisibility.systemVisibility

    func makeNSView(context: Context) -> Host {
        let host = Host()
        host.configure(readVisibility: readVisibility, onChange: onChange)
        return host
    }
    func updateNSView(_ host: Host, context: Context) {
        host.configure(readVisibility: readVisibility, onChange: onChange)
    }
    static func dismantleNSView(_ host: Host, coordinator: ()) { host.retire() }

    /// Occlusion is independent of focus: a visible background window must keep its normal
    /// cadence. Let AppKit decide when the entire window is unseen. — GPT-6.1 Sol
    private static func systemVisibility(_ view: NSView) -> Bool {
        guard let window = view.window else { return false }
        return window.isVisible && !window.isMiniaturized
            && window.occlusionState.contains(.visible) && !view.isHiddenOrHasHiddenAncestor
    }

    final class Host: NSView {
        private var readVisibility: VisibilityReader = WindowRenderingVisibility.systemVisibility
        private var onChange: (@MainActor (Bool) -> Void)?
        private var lastReported: Bool?
        private var reportQueued = false

        func configure(readVisibility: @escaping VisibilityReader, onChange: @escaping @MainActor (Bool) -> Void) {
            self.readVisibility = readVisibility; self.onChange = onChange
            queueReport()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                             NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: name, object: window)
                }
                for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: name, object: NSApp)
                }
            }
            queueReport()
        }
        override func viewDidHide() { super.viewDidHide(); queueReport() }
        override func viewDidUnhide() { super.viewDidUnhide(); queueReport() }
        @objc private func visibilityChanged(_ notification: Notification) { queueReport() }

        /// Deliver outside SwiftUI's native-view update, coalescing lifecycle notifications.
        /// Read again on delivery so an older hide cannot override a newer reveal. — GPT-6.1 Sol
        private func queueReport() {
            guard !reportQueued else { return }
            reportQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reportQueued = false
                guard let onChange = self.onChange else { return }
                let visible = self.readVisibility(self)
                guard self.lastReported != visible else { return }
                self.lastReported = visible
                onChange(visible)
            }
        }
        func retire() {
            onChange = nil
            NotificationCenter.default.removeObserver(self)
        }
        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

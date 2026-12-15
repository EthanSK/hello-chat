import AppKit
import SwiftUI

// Ethan's "quick temporary pulse" follows the actual seek, including a shorter
// trip to the start. One click-through panel, even as the user repeats a seek.
@MainActor final class RewindPulse {
    private var dismissal: Task<Void, Never>?
    private(set) var panel: Panel?

    final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }

        init() {
            super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                       backing: .buffered, defer: true)
            isReleasedWhenClosed = false
            ignoresMouseEvents = true
            hidesOnDeactivate = false
            isOpaque = false
            backgroundColor = .clear
            hasShadow = true
            level = .statusBar
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
            animationBehavior = .none
        }
    }

    struct Badge: View {
        let message: String
        var body: some View {
            HStack(spacing: 11) {
                Image(systemName: "backward.fill")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 33, height: 33)
                    .background(LinearGradient(colors: [Color(red: 0.27, green: 0.60, blue: 1),
                        Color(red: 0.19, green: 0.27, blue: 0.96)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: Circle())
                    .accessibilityHidden(true)
                Text(message).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            .foregroundStyle(.white)
            .padding(.leading, 11).padding(.trailing, 20).padding(.vertical, 10)
            .background(LinearGradient(colors: [Color(red: 0.10, green: 0.17, blue: 0.39),
                Color(red: 0.035, green: 0.055, blue: 0.15)], startPoint: .leading, endPoint: .trailing),
                in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 1))
            .fixedSize()
        }
    }

    static func message(for seconds: Double) -> String {
        if seconds < 0.05 { return "Rewound less than a second" }
        let rounded = (seconds * 10).rounded() / 10
        let amount = rounded.formatted(.number.precision(.fractionLength(0...1)))
        return rounded == 1 ? "Rewound 1 second" : "Rewound \(amount) seconds"
    }

    static func frame(for size: NSSize, in screen: NSRect) -> NSRect {
        NSRect(x: screen.midX - size.width / 2, y: screen.midY + screen.height * 0.19 - size.height / 2,
               width: size.width, height: size.height).integral
    }

    func show(_ message: String) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        show(message, in: screen.visibleFrame, reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
            $0.orderFrontRegardless()
        }
    }

    func show(_ message: String, in screen: NSRect, reduced: Bool, present: (Panel) -> Void) {
        let panel = self.panel ?? Panel()
        self.panel = panel
        dismissal?.cancel()
        let view = NSHostingView(rootView: Badge(message: message))
        let frame = Self.frame(for: view.fittingSize, in: screen)
        panel.contentView = view
        panel.setFrame(frame, display: true)
        panel.alphaValue = reduced || panel.isVisible ? 1 : 0
        present(panel)
        if !reduced { Self.fade(panel, to: 1, duration: 0.09) }
        dismissal = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(1100))
                if !reduced {
                    Self.fade(panel, to: 0, duration: 0.18)
                    try await Task.sleep(for: .milliseconds(190))
                }
                guard !Task.isCancelled else { return }
                panel.orderOut(nil)
                self?.panel = nil
            } catch { return } // A newer result owns the panel now.
        }
    }

    private static func fade(_ panel: Panel, to opacity: CGFloat, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = opacity
        }
    }
}

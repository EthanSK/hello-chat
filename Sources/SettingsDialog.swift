import AppKit
import SwiftUI

// Ethan wants each gear to present its own dialog. Size the window from
// the whole editor, with one vertical scroll area when it exceeds the display.
struct SettingsDialogBounds: Equatable {
    let width: CGFloat
    let height: CGFloat
    init(screen: CGSize, idealWidth: CGFloat, contentHeight: CGFloat) {
        width = max(1, min(idealWidth, screen.width - 48))
        height = max(1, min(ceil(contentHeight), screen.height - 100))
    }
}

private struct SettingsDialog: ViewModifier {
    let width: CGFloat
    @State private var measuredHeight: CGFloat?
    @State private var displaySize = NSScreen.main?.visibleFrame.size ?? CGSize(width: 900, height: 700)

    func body(content: Content) -> some View {
        let bounds = SettingsDialogBounds(screen: displaySize, idealWidth: width, contentHeight: measuredHeight ?? 320)
        ScrollView {
            content
                .environment(\.inSettingsDialog, true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { value in
                    if value > 0 { measuredHeight = value }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: bounds.width, height: bounds.height)
        .hchatSheet()
        .presentationSizing(.fitted)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { note in
            if let window = note.object as? NSWindow, window.isKeyWindow, let screen = window.screen {
                displaySize = screen.visibleFrame.size
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            if let screen = NSApp.keyWindow?.screen { displaySize = screen.visibleFrame.size }
        }
    }
}

extension View {
    func settingsDialog(width: CGFloat) -> some View { modifier(SettingsDialog(width: width)) }
}

struct AppOptionsDialog<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HChatSectionTitle(title: title, symbol: symbol)
                Spacer()
                Button("Done", systemImage: "checkmark") { dismiss() }.keyboardShortcut(.cancelAction)
                    .help("Close these settings.")
            }
            content()
        }
        .padding(20).settingsDialog(width: 480)
    }
}

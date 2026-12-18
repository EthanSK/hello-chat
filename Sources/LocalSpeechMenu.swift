import AppKit
import SwiftUI

// Ethan's Local speech model chooser is a single native pop-up. Keep the
// compact selected title independent of the full model names in the menu.
struct LocalSpeechMenu: NSViewRepresentable {
    struct Choice: Equatable {
        let model: SpeechModel
        let title: String
        let reason: String?
    }

    let shown: SpeechModel
    let choices: [Choice]
    let disabled: Bool
    let disabledReason: String?
    let request: (SpeechModel) -> Void

    @MainActor final class Coordinator: NSObject {
        var current: LocalSpeechMenu
        init(_ current: LocalSpeechMenu) { self.current = current }

        @objc func choose(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            defer { current.reflectSelection(in: sender) }
            guard !current.disabled, current.choices.indices.contains(index),
                  current.choices[index].reason == nil else { return }
            current.request(current.choices[index].model)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setAccessibilityLabel("Local speech model")
        button.setAccessibilityIdentifier("speechModelPicker")
        // The native pop-up draws its selected item. Using a separate cell
        // title left an empty field on macOS even with a valid selection.
        (button.cell as? NSPopUpButtonCell)?.usesItemFromMenu = true
        button.cell?.lineBreakMode = .byTruncatingTail
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom
        button.autoenablesItems = false
        button.menu?.autoenablesItems = false
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let previous = context.coordinator.current
        context.coordinator.current = self
        if previous.shown != shown || previous.choices != choices || button.numberOfItems != choices.count {
            configureItems(in: button)
        }
        button.toolTip = disabled ? disabledReason : "Choose how this Mac turns your speech into text."
        button.isEnabled = !disabled && context.environment.isEnabled
        reflectSelection(in: button)
    }

    func configureItems(in button: NSPopUpButton) {
        button.removeAllItems()
        for choice in choices {
            let title = choice.model == shown ? shown.compactTitle : choice.title
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.toolTip = choice.reason ?? SpeechModelText.guidance(choice.model)
            button.menu?.addItem(item)
            item.isEnabled = choice.reason == nil
        }
    }

    func reflectSelection(in button: NSPopUpButton) {
        if let index = choices.firstIndex(where: { $0.model == shown }), button.indexOfSelectedItem != index {
            button.selectItem(at: index)
        }
        // A cancelled download must leave the previous choice selected.
        button.synchronizeTitleAndSelectedItem()
        button.setAccessibilityValue(shown.title)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 280, height: max(26, nsView.intrinsicContentSize.height))
    }
}

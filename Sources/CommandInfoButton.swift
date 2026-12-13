// ================================================================
// **MOVED FROM — MOVE HISTORY**
// 2 December 2026: CommandInfoButton moved unchanged from HelloChatApp.swift
// so Voice Clarity and command views share the same accessible info popover.
// Task: 01a1f046-3f24-76c2-833d-80f22ec44dab. No new popup behavior. — GPT-6.1 Sol
// ================================================================
import SwiftUI

struct CommandInfoButton: View {
    let title: String
    let detail: String
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: { Image(systemName: "info.circle") }
            .buttonStyle(.borderless)
            .help("About " + title)
            .accessibilityLabel("About " + title)
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 8) {
                    HChatSectionTitle(title: title, symbol: "info.circle.fill")
                    Text(detail).fixedSize(horizontal: false, vertical: true)
                }.padding().frame(width: 270, alignment: .leading).hchatSheet()
            }
    }
}

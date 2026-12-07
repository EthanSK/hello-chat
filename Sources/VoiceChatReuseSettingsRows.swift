// The two Voice reuse choices share their production rows with offscreen checks.
// Phrase and device settings remain with their existing owners. — GPT-6.1 Sol
import SwiftUI

struct VoiceChatReuseSettingsRows: View {
    @Binding var enabled: Bool
    @Binding var pinnedOnly: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
        Toggle("Use existing Voice chat", isOn: $enabled)
            .accessibilityIdentifier("reuseLastCreatedVoiceChat")
            .help("Open Voice in the last Voice chat H Chat created instead of a new chat.")
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // Ethan's nested option uses the same return arrow as his response
            // preferences; keep a real labeled checkbox beside it. — GPT-6.1 Sol
            Text("⮑").accessibilityHidden(true)
            // Ethan, 7 Dec 2026: label this option experimental (off by default for fresh
            // installs). Binding, identifier and tooltip stay unchanged.
            Toggle("Only if still pinned (experimental)", isOn: $pinnedOnly)
                .toggleStyle(.checkbox)
                .disabled(!enabled).accessibilityIdentifier("reuseVoiceChatOnlyIfPinned")
                .help("Reuse that chat only while it’s pinned in the Codex sidebar.")
        }.padding(.leading, 16)
        Text("Uses the last Voice chat H Chat created. If it’s unavailable, H Chat opens a new chat.")
            .foregroundStyle(.secondary)
        }
    }
}

// The two Voice reuse choices share their production rows with offscreen checks.
// Phrase and device settings remain with their existing owners. — GPT-6.1 Sol
import SwiftUI

struct VoiceChatReuseSettingsRows: View {
    @Binding var enabled: Bool
    @Binding var pinnedOnly: Bool
    var body: some View {
        Toggle("Use existing Voice chat", isOn: $enabled)
            .accessibilityIdentifier("reuseLastCreatedVoiceChat")
        Toggle("Only if still pinned", isOn: $pinnedOnly)
            .disabled(!enabled).accessibilityIdentifier("reuseVoiceChatOnlyIfPinned")
        Text("Uses the last Voice chat H Chat created. If it’s unavailable, H Chat opens a new chat.")
            .foregroundStyle(.secondary)
    }
}

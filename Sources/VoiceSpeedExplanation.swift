import Foundation
import SwiftUI

// Settings describes the shared Model Bar startup flow and keeps its existing
// underlined public-page link. — GPT-6.1 Sol
struct VoiceSpeedExplanation: View {
    static let modelBarURL = URL(string: "https://ethansk.github.io/codex-model-bar/")!
    static var message: AttributedString {
        var value = AttributedString("After Voice opens, H Chat selects the latest supported Sol model through Model Bar and keeps the reasoning level. Turning off Ultrafast keeps the chat’s speed. Codex may remember speed changes for future chats. The first response may start before setup finishes.")
        if let range = value.range(of: "Model Bar") {
            value[range].link = modelBarURL
            value[range].underlineStyle = .single
        }
        return value
    }
    var body: some View {
        Text(Self.message)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("voiceSpeedExplanation")
    }
}

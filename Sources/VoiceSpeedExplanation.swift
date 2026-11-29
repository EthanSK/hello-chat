import Foundation
import SwiftUI

// Extracted from Settings' existing speed explanation. Only Model Bar gains
// the requested underlined public-page link; its wording and behavior stay.
struct VoiceSpeedExplanation: View {
    static let modelBarURL = URL(string: "https://ethansk.github.io/codex-model-bar/")!
    static var message: AttributedString {
        var value = AttributedString("After Voice opens, H Chat sets its speed through Model Bar. Model and reasoning stay the same. The first response may start before the speed is set.")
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

import Foundation

@main enum SpeechModelTests {
    static func main() {
        let domain = "HelloChat.SpeechModelTests.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }

        precondition(SpeechModel.saved(in: preferences) == .nemotron560)
        precondition(SpeechModel.allCases.first == .nemotron560)
        precondition(Set(SpeechModel.allCases.map(\.rawValue)).count == 5)
        precondition(SpeechModel.nemotron560.title == "Nemotron Speech EN 0.6B · 560 ms")
        precondition(SpeechModel.parakeet320.title == "Parakeet Realtime EOU 120M · 320 ms")
        precondition(SpeechModel.parakeet160.title == "Parakeet Realtime EOU 120M · 160 ms")
        precondition(SpeechModel.appleLocal.title == "Apple Speech · local" && SpeechModel.appleLocal.latencyMilliseconds == nil,
                     "Do not invent an Apple model version or latency")
        precondition(SpeechModel.nemotron35Latin560.title == "Nemotron 3.5 Latin 0.6B (supports word hints) · 560 ms")
        precondition(SpeechModel.allCases.filter(\.supportsWordHints) == [.nemotron35Latin560])
        precondition(SpeechModel.nemotron35Latin560.usesTimedCommandGrouping && !SpeechModel.nemotron35Latin560.hasNativeUtteranceEnd)
        for model in SpeechModel.allCases {
            preferences.set(model.rawValue, forKey: "speechModel")
            let reopened = UserDefaults(suiteName: domain)!
            precondition(SpeechModel.saved(in: reopened) == model, "Preserve an existing saved choice")
        }
        preferences.set("unknown-model", forKey: "speechModel")
        precondition(SpeechModel.saved(in: preferences) == .nemotron560)
        precondition(preferences.string(forKey: "speechModel") == "unknown-model", "Reading must not overwrite preferences")
        print("Speech model defaults, list order, saved choices and fallback passed")
    }
}

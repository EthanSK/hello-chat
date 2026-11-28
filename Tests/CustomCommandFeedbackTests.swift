// Actual feedback owner with fake players: never emits audio or launches a script. — GPT-6.1 Sol
import Foundation

private final class Player: FeedbackPlayback {
    var currentTime: TimeInterval = 0
    var volume: Float = 0
    let duration: TimeInterval = 0.3
    var plays = 0, stops = 0
    func play() -> Bool { plays += 1; return true }
    func stop() { stops += 1 }
}
private actor PausedResolution {
    private var release: CheckedContinuation<UInt32, Error>?
    private var ready: CheckedContinuation<Void, Never>?
    func resolve() async throws -> UInt32 {
        try await withCheckedThrowingContinuation { next in
            release = next; ready?.resume(); ready = nil
        }
    }
    func waiting() async {
        if release != nil { return }
        await withCheckedContinuation { ready = $0 }
    }
    func finish(_ value: UInt32 = 7) { release?.resume(returning: value); release = nil }
}
@main enum CustomCommandFeedbackTests {
    @MainActor static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ name: String) { precondition(value, name); checks += 1 }
        let suite = "HChatInertCustomSound-" + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let first = CustomCommandSound.Identity(name: "First", executable: "/bin/echo", arguments: [], workingDirectory: "")
        let second = CustomCommandSound.Identity(name: "Second", executable: "/bin/echo", arguments: [], workingDirectory: "")
        var players: [FeedbackSounds.Cue: Player] = [:], generated: [Player] = []
        var requests: [String] = []
        let owner = FeedbackSounds(locate: { URL(fileURLWithPath: "/nonexistent/" + $0.rawValue) }, createPlayer: { url in
            let cue = FeedbackSounds.Cue(rawValue: url.lastPathComponent)!, player = Player()
            players[cue] = player; return player
        }, createCustomPlayer: { _ in let player = Player(); generated.append(player); return player },
        resolveCustom: { $0.name == "First" ? 1 : 2 }, defaults: preferences,
        record: { event, _, fields in if event == "feedback.requested" { requests.append(fields["cue"]!) } })
        await owner.play(custom: first).value
        check(generated.count == 1 && generated[0].plays == 1 && requests == ["CustomScript:1"], "Accepted named command requests its generated default once")
        await owner.play(custom: first).value
        check(generated.count == 1 && generated[0].plays == 2, "The same command reuses the one cached player")
        await owner.play(custom: second).value
        check(generated.count == 2 && generated[1].plays == 1 && generated[0].stops > 0, "A different command replaces the bounded cache")
        preferences.set(0.23, forKey: FeedbackVolume.defaultsKey)
        await owner.play(custom: second).value
        check(abs(generated[1].volume - 0.23) < 0.001, "Saved app cue gain stays separate from system volume")
        let key = FeedbackSounds.preferenceKey(first.control)
        preferences.set("Wake", forKey: key)
        await owner.play(custom: first).value
        check(players[.wake]!.plays == 1 && generated.count == 2, "Per-name explicit legacy cue overrides survive")
        preferences.set("off", forKey: key)
        let before = requests.count
        await owner.play(custom: first).value
        check(requests.count == before, "Per-name explicit Off remains silent")
        preferences.set("default", forKey: key); preferences.set(false, forKey: "soundEffects")
        await owner.play(custom: first).value
        check(requests.count == before, "Global sound Off remains silent")
        preferences.set(true, forKey: "soundEffects")
        await owner.play(custom: first, valid: { false }).value
        check(requests.count == before, "An invalidated command cannot request a cue")
        check(FeedbackSounds.customChoice(nil) == .generated && FeedbackSounds.customChoice("default") == .generated && FeedbackSounds.customChoice("unknown") == .generated, "Existing Default values acquire their named cue without preference writes")
        check(FeedbackSounds.customChoice("CustomScript") == .cue(.customScript), "An explicitly selected shared legacy sound stays selected")
        for mode in ["newer", "off", "override", "disabled", "invalid"] {
            let paused = PausedResolution()
            var delayedRequests = 0, valid = true
            let delayed = FeedbackSounds(locate: { _ in nil }, createCustomPlayer: { _ in Player() },
                resolveCustom: { _ in try await paused.resolve() }, defaults: preferences,
                record: { event, _, _ in if event == "feedback.requested" { delayedRequests += 1 } })
            preferences.set("default", forKey: key); preferences.set(true, forKey: "soundEffects")
            let pending = delayed.play(custom: first, valid: { valid })
            await paused.waiting()
            switch mode {
            case "newer": delayed.play(.wake)
            case "off": preferences.set("off", forKey: key)
            case "override": preferences.set("Wake", forKey: key)
            case "disabled": preferences.set(false, forKey: "soundEffects")
            default: valid = false
            }
            await paused.finish(); await pending.value
            check(delayedRequests == 0, "A delayed custom cue cannot outlive \(mode)")
        }
        preferences.set(true, forKey: "soundEffects")
        owner.play(command: .speakerOutput)
        check(players[.speakerOutput]!.plays == 1, "The dedicated output cue still follows its static path")
        print("Custom command feedback: \(checks) checks passed; fake players only, no audio.")
    }
}

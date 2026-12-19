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
        resolveCustom: { $0.name == "First" ? 1 : 2 }, defaults: preferences, playbackExecutor: FeedbackPlaybackExecutor(submit: { $0() }),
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
                resolveCustom: { _ in try await paused.resolve() }, defaults: preferences, playbackExecutor: FeedbackPlaybackExecutor(submit: { $0() }),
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

        // Actual preference precedence and draft save boundaries, using only a private defaults
        // suite and temporary JSON file. The executable paths are never launched. — GPT-6.1 Sol
        let sharedA = CustomCommandSound.Identity(name: "Shared", executable: "/never-run/a", arguments: [], workingDirectory: "")
        let sharedB = CustomCommandSound.Identity(name: "Shared", executable: "/never-run/b", arguments: [], workingDirectory: "")
        let legacyShared = FeedbackSounds.preferenceKey(sharedA.control)
        let identityA = FeedbackSounds.preferenceKey(try sharedA.preferenceControl())
        let identityB = FeedbackSounds.preferenceKey(try sharedB.preferenceControl())
        preferences.set("Wake", forKey: legacyShared)
        let inheritedBefore = preferences.persistentDomain(forName: suite)!
        check(FeedbackSounds.customValue(for: sharedA, defaults: preferences) == "Wake"
              && FeedbackSounds.customValue(for: sharedB, defaults: preferences) == "Wake", "Same-name commands inherit their old explicit choice until independently configured")
        check(preferences.persistentDomain(forName: suite)! as NSDictionary == inheritedBefore as NSDictionary, "Resolving legacy choices never migrates preferences")
        try FeedbackSounds.CustomSoundEdit(identity: sharedA, value: "off").commit(to: preferences)
        check(FeedbackSounds.customValue(for: sharedA, defaults: preferences) == "off"
              && FeedbackSounds.customValue(for: sharedB, defaults: preferences) == "Wake", "Identity-specific Off affects only its exact definition")
        let offRequests = requests.count
        await owner.play(custom: sharedA).value
        check(requests.count == offRequests, "Identity-specific Off is respected by actual playback owner")
        try FeedbackSounds.CustomSoundEdit(identity: sharedA, value: "default").commit(to: preferences)
        let beforeDefault = generated.reduce(0) { $0 + $1.plays }
        await owner.play(custom: sharedA).value
        check(generated.reduce(0) { $0 + $1.plays } == beforeDefault + 1, "Explicit identity Default shadows the inherited legacy cue")
        check(preferences.string(forKey: identityA) == "default" && preferences.string(forKey: legacyShared) == "Wake"
              && preferences.object(forKey: identityB) == nil, "Default is a saved override, not deletion or a destructive legacy migration")
        try FeedbackSounds.CustomSoundEdit(identity: sharedB, value: "CustomScript").commit(to: preferences)
        await owner.play(custom: sharedB).value
        check(players[.customScript]!.plays == 1, "An identity-specific explicit legacy asset remains playable")
        check(FeedbackSounds.customValue(for: sharedA, defaults: preferences) == "default", "Configuring a second definition never changes the first")
        let legacyOnly = CustomCommandSound.Identity(name: "Legacy selections", executable: "/never-run/legacy", arguments: [], workingDirectory: "")
        let legacyOnlyKey = FeedbackSounds.preferenceKey(legacyOnly.control)
        for value in ["off", "default", "unknown"] + FeedbackSounds.Cue.allCases.map(\.rawValue) {
            preferences.set(value, forKey: legacyOnlyKey)
            let beforeRead = preferences.persistentDomain(forName: suite)!
            let loaded = FeedbackSounds.CustomSoundDraft(identity: legacyOnly, defaults: preferences)
            check(FeedbackSounds.customChoice(loaded.value) == FeedbackSounds.customChoice(value), "Every valid legacy asset/Off and generated fallback survives draft loading")
            check(preferences.persistentDomain(forName: suite)! as NSDictionary == beforeRead as NSDictionary, "Loading an old choice cannot rewrite it")
        }
        let newOverridePaused = PausedResolution()
        var staleGenerated = 0
        let changingChoice = FeedbackSounds(locate: { _ in nil }, createCustomPlayer: { _ in Player() },
            resolveCustom: { _ in try await newOverridePaused.resolve() }, defaults: preferences, playbackExecutor: FeedbackPlaybackExecutor(submit: { $0() }),
            record: { event, _, _ in if event == "feedback.requested" { staleGenerated += 1 } })
        let pendingGenerated = changingChoice.play(custom: sharedA)
        await newOverridePaused.waiting()
        preferences.set("off", forKey: identityA)
        await newOverridePaused.finish(); await pendingGenerated.value
        check(staleGenerated == 0, "A new identity-specific Off invalidates an already resolving command cue")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HChatSoundDraft-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("CustomPhrases.json")
        let command = CustomScriptPhrases.Command(name: "Draft fixture", phrases: ["Fixture sound"], executable: "/never-run/fixture", arguments: nil, workingDirectory: nil)
        try CustomScriptPhrases(entries: [command]).save(replacing: [], to: file)
        let originalBytes = try Data(contentsOf: file)
        let legacyDraft = FeedbackSounds.preferenceKey(command.soundIdentity.control)
        let savedDraft = FeedbackSounds.preferenceKey(try command.soundIdentity.preferenceControl())
        preferences.set("Wake", forKey: legacyDraft)
        let draftBefore = preferences.persistentDomain(forName: suite)!
        func checkDraftUnchanged(_ message: String) throws {
            let bytes = try Data(contentsOf: file)
            check(preferences.persistentDomain(forName: suite)! as NSDictionary == draftBefore as NSDictionary
                  && bytes == originalBytes, message)
        }
        var draft = FeedbackSounds.CustomSoundDraft(identity: command.soundIdentity, defaults: preferences)
        let openedEdit = try draft.preparedEdit(identity: command.soundIdentity)
        check(draft.value == "Wake" && openedEdit == nil, "Opening the editor inherits the existing choice without an edit")
        draft.select("off")
        _ = try draft.preparedEdit(identity: command.soundIdentity)
        try checkDraftUnchanged("Preparing or discarding a sound draft cannot save preferences or command bytes")
        enum SaveFailure: Error { case refused }
        do {
            try draft.save(command: command, defaults: preferences) { _ in throw SaveFailure.refused }
            preconditionFailure("A rejected command save must throw")
        } catch SaveFailure.refused {}
        try checkDraftUnchanged("A failed command save cannot persist its sound draft")
        do {
            try draft.save(command: command, defaults: preferences) { try CustomScriptPhrases(entries: [$0]).save(replacing: [], to: file) }
            preconditionFailure("A stale command save must throw")
        } catch CustomScriptPhrases.ConfigError.changed {}
        try checkDraftUnchanged("A stale file refusal also leaves both stores unchanged")
        var savedCommands = 0
        try draft.save(command: command, defaults: preferences) {
            check(preferences.object(forKey: savedDraft) == nil, "The sound write cannot precede the command file save")
            try CustomScriptPhrases(entries: [$0]).save(replacing: [command], to: file)
            savedCommands += 1
        }
        check(savedCommands == 1 && preferences.string(forKey: savedDraft) == "off"
              && preferences.string(forKey: legacyDraft) == "Wake", "Done saves only the explicit identity choice after one successful command save")
        check(try Data(contentsOf: file) == originalBytes, "A sound-only edit preserves an unchanged command file byte-for-byte")
        var untouched = FeedbackSounds.CustomSoundDraft(identity: command.soundIdentity, defaults: preferences)
        preferences.set("Rewind", forKey: savedDraft)
        try untouched.save(command: command, defaults: preferences) { _ in }
        check(preferences.string(forKey: savedDraft) == "Rewind", "An untouched sound draft cannot overwrite a newer saved choice")
        untouched.update(identity: command.soundIdentity, defaults: preferences)
        check(untouched.value == "Rewind", "Untouched drafts can refresh their current inherited choice")
        untouched.select("off"); untouched.select("Rewind")
        check(try untouched.preparedEdit(identity: command.soundIdentity) == nil, "Returning to the inherited choice is an unchanged draft")
        untouched.select("default")
        let finalCommand = CustomScriptPhrases.Command(name: "Renamed fixture", phrases: ["Other fixture"], executable: "/never-run/final", arguments: ["literal"], workingDirectory: nil)
        untouched.update(identity: finalCommand.soundIdentity, defaults: preferences)
        let finalEdit = try untouched.preparedEdit(identity: finalCommand.soundIdentity)
        check(untouched.value == "default" && finalEdit?.identity == finalCommand.soundIdentity,
              "An explicit draft choice follows the final saved identity without writing intermediate definitions")

        // Preview bypasses saved command Off, but still uses gain/master controls and the same
        // generation/cancellation guards. All players below are fakes. — GPT-6.1 Sol
        preferences.set("off", forKey: identityA)
        let previewPreferences = preferences.persistentDomain(forName: suite)!
        let beforePreview = generated.reduce(0) { $0 + $1.plays }
        await owner.sample(custom: sharedA).value
        check(generated.reduce(0) { $0 + $1.plays } == beforePreview + 1, "Explicit Default preview does not reread the saved command's Off choice")
        check(preferences.persistentDomain(forName: suite)! as NSDictionary == previewPreferences as NSDictionary, "Preview cannot save a sound selection")
        preferences.set(false, forKey: "soundEffects")
        let mutedPreview = requests.count
        await owner.sample(custom: sharedA).value
        check(requests.count == mutedPreview, "Global sound Off also suppresses explicit custom preview")
        preferences.set(true, forKey: "soundEffects")
        for mode in ["cancelled", "newer", "disabled", "invalid"] {
            let paused = PausedResolution()
            var previewRequests = 0, valid = true
            let delayed = FeedbackSounds(locate: { _ in nil }, createCustomPlayer: { _ in Player() },
                resolveCustom: { _ in try await paused.resolve() }, defaults: preferences, playbackExecutor: FeedbackPlaybackExecutor(submit: { $0() }),
                record: { event, _, _ in if event == "feedback.requested" { previewRequests += 1 } })
            preferences.set(true, forKey: "soundEffects")
            let pending = delayed.sample(custom: sharedA, valid: { valid })
            await paused.waiting()
            switch mode {
            case "cancelled": pending.cancel()
            case "newer": delayed.sample(.wake)
            case "disabled": preferences.set(false, forKey: "soundEffects")
            default: valid = false
            }
            await paused.finish(); await pending.value
            check(previewRequests == 0, "An unresolved custom preview cannot outlive \(mode)")
        }
        preferences.set(true, forKey: "soundEffects")
        let paused = PausedResolution(), newerPlayer = Player()
        var previewAfterNewer = 0
        let superseded = FeedbackSounds(locate: { $0 == .wake ? URL(fileURLWithPath: "/never-read/Wake") : nil },
            createPlayer: { _ in newerPlayer }, createCustomPlayer: { _ in Player() },
            resolveCustom: { _ in try await paused.resolve() }, defaults: preferences, playbackExecutor: FeedbackPlaybackExecutor(submit: { $0() }),
            record: { event, _, _ in if event == "feedback.requested" { previewAfterNewer += 1 } })
        let pendingPreview = superseded.sample(custom: sharedA)
        await paused.waiting()
        superseded.play(.wake)
        let newerStops = newerPlayer.stops
        pendingPreview.cancel()
        await paused.finish(); await pendingPreview.value
        check(previewAfterNewer == 1 && newerPlayer.plays == 1 && newerPlayer.stops == newerStops,
              "Cancelling an older sheet preview cannot stop, replace or replay a newer accepted cue")
        // No real output. Exercise the shared player with an imported clip and fake audio.
        let importedSoundsFolder = FileManager.default.temporaryDirectory.appendingPathComponent("Feedback-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: importedSoundsFolder) }
        let soundFiles = FeedbackSoundLibrary(imported: importedSoundsFolder)
        let id = try soundFiles.add(URL(fileURLWithPath: "Resources/Sounds/Back.wav"))
        let fixturePlayer = Player()
        var fileLabels: [String] = []
        let localSounds = FeedbackSounds(locate: { _ in nil }, createFilePlayer: { _ in fixturePlayer },
            defaults: preferences, library: soundFiles, playbackExecutor: FeedbackPlaybackExecutor(submit: { $0() }),
            record: { name, _, fields in if name == "feedback.requested" { fileLabels.append(fields["cue"]!) } })
        preferences.set(true, forKey: "soundEffects")
        preferences.set(0.31, forKey: FeedbackVolume.defaultsKey)
        var edited = FeedbackSounds.CustomSoundDraft(identity: sharedA, defaults: preferences)
        edited.select(id)
        check(FeedbackSounds.customValue(for: sharedA, defaults: preferences) != id, "A draft alone cannot assign a sound")
        try edited.preparedEdit(identity: sharedA)?.commit(to: preferences)
        check(FeedbackSounds.CustomSoundDraft(identity: sharedA, defaults: preferences).value == id, "Reopen the saved choice")
        await localSounds.play(custom: sharedA).value
        check(fixturePlayer.plays == 1 && abs(fixturePlayer.volume - 0.31) < 0.001, "Apply the normal cue gain to imports")
        preferences.set(id, forKey: FeedbackSounds.preferenceKey("Wake"))
        await localSounds.play(control: "Wake", default: .wake)?.value
        preferences.set(id, forKey: FeedbackSounds.preferenceKey(FeedbackSounds.DedicatedCommand.notificationEnd.rawValue))
        await localSounds.play(control: FeedbackSounds.DedicatedCommand.notificationEnd.rawValue, default: .notificationReplyEnded)?.value
        check(fileLabels == ["Library", "Library", "Library"], "Shared playback for scripts, built-in and notification commands with private labels")
        let stale = localSounds.play(custom: sharedA)
        localSounds.play(.ended)
        await stale.value
        preferences.set(false, forKey: "soundEffects")
        await localSounds.play(custom: sharedA).value
        check(fixturePlayer.plays == 3, "No stale or disabled clip is played")
        print("Custom command feedback: \(checks) checks passed; fake players only, no audio.")
    }
}

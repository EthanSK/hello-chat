// Run using scripts/test-control-integration.sh, which gives H Chat a fresh private home before any settings are loaded.
import Foundation
import AppKit
import Sparkle
import XCTest
@testable import HelloChat

final class AgentControlIntegrationTests: XCTestCase {
    @MainActor func testAgentFlowRecordingIntervalPersistsAndChecksRevision() async throws {
        try requireIsolatedHome()
        let key = AgentFlowRecording.intervalKey
        let old = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(old, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments])))
        }
        let read = try await perform("settings.read")
        let before = try XCTUnwrap(read.result as? [String: Any])
        let revision = try XCTUnwrap(before["revision"] as? String)
        let settings = try XCTUnwrap(before["settings"] as? [String: Any])
        XCTAssertEqual(settings[key] as? Int, 450)
        for value in [-1, 1001] {
            do { _ = try await perform("settings." + key, ["value": value, "revision": revision]); XCTFail("Bad interval accepted") }
            catch HControlFailure.invalid {}
        }
        let saved = try await perform("settings." + key, ["value": 0, "revision": revision])
        XCTAssertEqual(saved.state, .confirmed)
        XCTAssertEqual(model.agentFlowRecordingIntervalMilliseconds, 0)
        XCTAssertEqual(GateModel(enableSpotifyControl: false).agentFlowRecordingIntervalMilliseconds, 0)
        do { _ = try await perform("settings." + key, ["value": 500, "revision": revision]); XCTFail("Stale edit accepted") }
        catch HControlFailure.conflict {}
        model.agentFlowRecordingIntervalMilliseconds = 1000
        XCTAssertEqual(AgentFlowRecording.savedInterval(), 1000)
        UserDefaults.standard.set(-1, forKey: key)
        XCTAssertEqual(AgentFlowRecording.savedInterval(), 450)
    }

    @MainActor func testStopSkydiveBeforeVoiceUsesTheSavedOptIn() async throws {
        try requireIsolatedHome()
        let key = "stopSkydiveBeforeVoice"
        let old = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(old, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments])))
        }
        let read = try await perform("settings.read")
        let before = try XCTUnwrap(read.result as? [String: Any])
        let revision = try XCTUnwrap(before["revision"] as? String)
        let settings = try XCTUnwrap(before["settings"] as? [String: Any])
        XCTAssertEqual(settings[key] as? Bool, false)
        XCTAssertEqual(settings["skydiveStopConfigured"] as? Bool, false)
        let saved = try await perform("settings." + key, ["value": true, "revision": revision])
        XCTAssertEqual(saved.state, .confirmed)
        XCTAssertTrue(model.stopSkydiveBeforeVoice)
        XCTAssertTrue(GateModel(enableSpotifyControl: false).stopSkydiveBeforeVoice)
        do { _ = try await perform("settings." + key, ["value": false, "revision": revision]); XCTFail("Stale edit accepted") }
        catch HControlFailure.conflict {}
    }

    @MainActor func testAppNameExclusionsUseRevisionedSettingsAndPrivateInventory() async throws {
        try requireIsolatedHome()
        let keys = [AppNameSpellings.defaultsKey, AppNameSpellings.exclusionsDefaultsKey]
        let old = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, old) { UserDefaults.standard.set(value, forKey: key) } }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        let app = AppCandidate(id: "com.ableton.live", names: ["Live"], url: URL(fileURLWithPath: "/fixture/Live.app"))
        let model = GateModel(enableSpotifyControl: false)
        var environment = DesktopCommands.Environment()
        environment.session = { .interactive }
        environment.running = { [] }
        environment.installed = { [app] }
        environment.open = { _ in XCTFail("A settings test must not open an app"); return false }
        environment.activate = { _ in XCTFail("A settings test must not activate an app"); return false }
        model.desktopCommands = DesktopCommands(environment: environment)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments])))
        }
        let beforeOutcome = try await perform("settings.read")
        let before = try XCTUnwrap(beforeOutcome.result as? [String: Any])
        let revision = try XCTUnwrap(before["revision"] as? String)
        let settings = try XCTUnwrap(before["settings"] as? [String: Any])
        XCTAssertEqual((settings["effectiveAppNameExclusions"] as? [String: [String]])?[app.id], ["Live"])
        XCTAssertEqual(settings["appNameExclusions"] as? [String: [String]], [:])
        let appsOutcome = try await perform("desktop.apps")
        let apps = try XCTUnwrap(appsOutcome.result as? [[String: Any]])
        let installed = try XCTUnwrap(apps.first { $0["id"] as? String == app.id })
        XCTAssertEqual(installed["excludedNames"] as? [String], ["Live"])
        XCTAssertFalse((installed["effectiveNames"] as? [String] ?? []).contains("Live"))
        let privateName = "Private excluded studio"
        let saved = try await perform("settings.appNameExclusions", ["bundleId": app.id, "text": "Live\n\(privateName)", "revision": revision])
        XCTAssertEqual(saved.state, .confirmed)
        let next = try XCTUnwrap((saved.result as? [String: Any])?["revision"] as? String)
        XCTAssertNotEqual(next, revision)
        XCTAssertEqual(AppNameSpellings.load(from: .standard).excludedNames(for: app.id), ["Live", privateName])
        do { _ = try await perform("settings.appNameExclusions", ["bundleId": app.id, "text": "", "revision": revision]); XCTFail("Stale edit accepted") }
        catch HControlFailure.conflict {}
        do { _ = try await perform("settings.appNameExclusions", ["bundleId": app.id, "text": "one two three four five", "revision": next]); XCTFail("Invalid entry accepted") }
        catch HControlFailure.invalid {}
        do { _ = try await perform("settings.appNameExclusions", ["bundleId": "missing.app", "text": "Live", "revision": next]); XCTFail("Unknown app accepted") }
        catch HControlFailure.unavailable {}
        let inventory = model.commandInventory(settingsRevision: next)
        let appRow = try XCTUnwrap(inventory.rows.first { $0.id == PhraseSlot.openAppPhrase.rawValue })
        XCTAssertTrue(appRow.targets.contains { $0.excludedNames.contains(privateName) && $0.exclusionSource == "saved" })
        let shared = try inventory.result(profile: .shareable, view: .json, cursor: nil)
        XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: shared), as: UTF8.self).contains(privateName))
        let clear = try await perform("settings.appNameExclusions", ["bundleId": app.id, "text": "", "revision": next])
        XCTAssertEqual(clear.state, .confirmed)
        XCTAssertTrue(model.desktopCommands.commandNames(spellings: model.appNameSpellings) {}.contains("Live"))
        let cleared = try XCTUnwrap((clear.result as? [String: Any])?["revision"] as? String)
        let restored = try await perform("settings.appNameExclusions.restore", ["bundleId": app.id, "revision": cleared])
        XCTAssertEqual(restored.state, .confirmed)
        XCTAssertEqual(model.appNameSpellings.excludedNames(for: app.id), ["Live"])
        XCTAssertFalse(model.desktopCommands.commandNames(spellings: model.appNameSpellings) {}.contains("Live"))
        await model.notificationReplies.shutdown()
    }
    @MainActor func testRejectionWordsUseOneRevisionGuardedStoreAndPrivateInventory() async throws {
        try requireIsolatedHome()
        let sentenceKey = CommandRejectionWords.sentencePreferenceKey
        let previous = UserDefaults.standard.object(forKey: sentenceKey)
        defer { UserDefaults.standard.set(previous, forKey: sentenceKey) }
        UserDefaults.standard.removeObject(forKey: sentenceKey)
        let old = UserDefaults.standard.object(forKey: CommandRejectionWords.preferenceKey)
        defer { UserDefaults.standard.set(old, forKey: CommandRejectionWords.preferenceKey) }
        UserDefaults.standard.removeObject(forKey: CommandRejectionWords.preferenceKey)
        let model = GateModel(enableSpotifyControl: false)
        let controller = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await controller.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments])))
        }
        let before = try await perform("settings.read")
        let revision = try XCTUnwrap((before.result as? [String: Any])?["revision"] as? String)
        let key = PhraseSlot.backPhrase.rawValue
        XCTAssertEqual(model.commandRejectionWords.entry(for: key).before, ["to"])
        let saved = try await perform("settings.commandRejectionWords", ["command": key, "before": "TO, not", "after": "example", "revision": revision])
        XCTAssertEqual(saved.state, .confirmed)
        XCTAssertEqual(model.commandRejectionWords.entry(for: key), .init(before: ["to", "not"], after: ["example"], sentence: CommandRejectionWords.defaults[key]!.sentence))
        do { _ = try await perform("settings.commandRejectionWords", ["command": key, "before": "", "after": "", "revision": revision]); XCTFail("Stale words overwrote the current choice") }
        catch HControlFailure.conflict {}
        let next = try XCTUnwrap((saved.result as? [String: Any])?["revision"] as? String)
        for bad in ["go back", String(repeating: "a", count: 65)] {
            do { _ = try await perform("settings.commandRejectionWords", ["command": key, "before": bad, "after": "", "revision": next]); XCTFail("Malformed list accepted") }
            catch HControlFailure.invalid {}
        }
        let loaded = CommandRejectionWords(defaults: .standard)
        XCTAssertEqual(loaded.entry(for: key), model.commandRejectionWords.entry(for: key))
        let inventory = model.commandInventory(settingsRevision: next)
        let row = try XCTUnwrap(inventory.rows.first { $0.id == key })
        XCTAssertEqual(row.rejectionWords?.before, ["to", "not"])
        let shareable = try inventory.result(profile: .shareable, view: .json, cursor: nil)
        let publicRows = try XCTUnwrap(shareable["commands"] as? [[String: Any]])
        XCTAssertTrue(publicRows.allSatisfy { $0["rejectionWords"] == nil && $0["rejectionWordsKey"] == nil })
        let clear = try await perform("settings.commandRejectionWords", ["command": key, "before": "", "after": "", "revision": next])
        XCTAssertEqual(clear.state, .confirmed)
        let cleared = CommandRejectionWords(defaults: .standard).entry(for: key)
        XCTAssertTrue(cleared.before.isEmpty && cleared.after.isEmpty)
        XCTAssertEqual(cleared.sentence.mode, .on)
        XCTAssertTrue(publicRows.allSatisfy { $0["sentenceDetection"] == nil })
        XCTAssertEqual(row.sentenceDetection?.mode, "on")
        let current = try XCTUnwrap((clear.result as? [String: Any])?["revision"] as? String)
        var args = ["command": key, "mode": "trial", "before": "You CAN, you can", "after": "to school", "revision": next]
        do { _ = try await perform("settings.commandSentenceDetection", args); XCTFail("Stale edit") }
        catch HControlFailure.conflict {}
        args["revision"] = current
        let trial = try await perform("settings.commandSentenceDetection", args)
        XCTAssertEqual(trial.state, .confirmed)
        let restored = CommandRejectionWords(defaults: .standard).entry(for: key)
        XCTAssertEqual(restored.sentence, .init(mode: .trial, before: ["you can"], after: ["to school"]))
        XCTAssertTrue(restored.before.isEmpty)
        let history = try await perform("commands.sentenceTrials")
        XCTAssertEqual(history.state, .confirmed)
        await model.notificationReplies.shutdown()
    }
    @MainActor func testWordHintsClearAndFollowEditsOnlyWhenEnabled() async throws {
        try requireIsolatedHome()
        let defaults = UserDefaults.standard
        let keys = ["wordHintsEnabled", "pauseVideoPhrase", "nemotronEnglish", "includeOtherPhrases"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        defaults.removeObject(forKey: "wordHintsEnabled")
        defaults.removeObject(forKey: "includeOtherPhrases")
        defaults.set("invalid", forKey: "nemotronEnglish")
        let model = GateModel(enableSpotifyControl: false)
        let controller = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await controller.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments])))
        }
        let original = model.recognitionWordHintsFixture
        XCTAssertTrue(model.wordHintsEnabled)
        XCTAssertEqual(model.englishPromptFixture, .british)
        XCTAssertFalse(model.includeOtherPhrases)
        XCTAssertEqual(model.wordHintCount, original.count)
        XCTAssertTrue(original.contains(model.pauseVideoPhrase))
        let before = try await perform("settings.read")
        let revision = try XCTUnwrap((before.result as? [String: Any])?["revision"] as? String)
        let disabled = try await perform("settings.wordHintsEnabled", ["value": false, "revision": revision])
        XCTAssertEqual(disabled.state, .confirmed)
        XCTAssertFalse(model.wordHintsEnabled)
        XCTAssertTrue(model.recognitionWordHintsFixture.isEmpty)
        let after = try await perform("settings.read")
        let result = try XCTUnwrap(after.result as? [String: Any])
        XCTAssertEqual((result["settings"] as? [String: Any])?["wordHintsEnabled"] as? Bool, false)
        XCTAssertNotEqual(result["revision"] as? String, revision)
        do {
            _ = try await perform("settings.wordHintsEnabled", ["value": true, "revision": revision])
            XCTFail("Stale request restored hints")
        } catch HControlFailure.conflict {}
        let language = try await perform("settings.nemotronEnglish", ["value": "en-US", "revision": try XCTUnwrap(result["revision"])])
        XCTAssertEqual(language.state, .confirmed)
        XCTAssertEqual(model.englishPromptFixture, .american)
        XCTAssertTrue(model.recognitionWordHintsFixture.isEmpty)
        let latest = try XCTUnwrap((language.result as? [String: Any])?["revision"])
        let extras = try await perform("settings.includeOtherPhrases", ["value": true, "revision": latest])
        XCTAssertEqual(extras.state, .confirmed)
        let reloaded = GateModel(enableSpotifyControl: false)
        XCTAssertEqual(reloaded.englishPromptFixture, .american)
        XCTAssertTrue(reloaded.includeOtherPhrases)
        XCTAssertFalse(reloaded.wordHintsEnabled)
        XCTAssertTrue(reloaded.recognitionWordHintsFixture.isEmpty)
        let previousPhrase = reloaded.pauseVideoPhrase
        reloaded.pauseVideoPhrase = "Fixture new main phrase"
        XCTAssertTrue(reloaded.recognitionWordHintsFixture.isEmpty)
        reloaded.wordHintsEnabled = true
        XCTAssertTrue(reloaded.recognitionWordHintsFixture.contains(reloaded.pauseVideoPhrase))
        XCTAssertFalse(reloaded.recognitionWordHintsFixture.contains(previousPhrase))
        let expanded = reloaded.recognitionWordHintsFixture
        reloaded.includeOtherPhrases = false
        XCTAssertTrue(Set(expanded).isSuperset(of: reloaded.recognitionWordHintsFixture))
        XCTAssertGreaterThan(expanded.count, reloaded.wordHintCount)
        XCTAssertEqual(reloaded.englishPromptFixture, .american)
        XCTAssertTrue(defaults.bool(forKey: "wordHintsEnabled"))
        await model.notificationReplies.shutdown()
        await reloaded.notificationReplies.shutdown()
    }
    @MainActor func testSentenceTimingUsesOneRevisionGuardedSettingsOwner() async throws {
        try requireIsolatedHome()
        UserDefaults.standard.removeObject(forKey: CommandTimingSettings.enabledPreferenceKey)
        UserDefaults.standard.removeObject(forKey: CommandTimingSettings.preferenceKey)
        let model = GateModel(enableSpotifyControl: false)
        let controller = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await controller.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments])))
        }
        XCTAssertTrue(model.commandTimingEnabled, "An unset preference uses the requested default-on timing")
        let before = try await perform("settings.read")
        let revision = try XCTUnwrap((before.result as? [String: Any])?["revision"] as? String)
        let snapshot = try XCTUnwrap((before.result as? [String: Any])?["settings"] as? [String: Any])
        let effective = try XCTUnwrap(snapshot["commandTimingEffectiveModes"] as? [String:String])
        XCTAssertEqual(effective[PhraseSlot.backPhrase.rawValue], "both")
        XCTAssertEqual(effective[PhraseSlot.zoomInPhrase.rawValue], "both")
        XCTAssertEqual(effective[PhraseSlot.pauseMusicPhrase.rawValue], "timed")
        let key = PhraseSlot.pauseMusicPhrase.rawValue
        let saved = try await perform("settings.commandTiming", ["command": key, "mode": "literal", "revision": revision])
        XCTAssertEqual(saved.state, .confirmed)
        XCTAssertEqual(model.commandTiming.mode(for: key), .literal)
        XCTAssertEqual(UserDefaults.standard.dictionary(forKey: CommandTimingSettings.preferenceKey)?[key] as? String, "literal")
        do { _ = try await perform("settings.commandTiming", ["command": key, "mode": "timed", "revision": revision]); XCTFail("Stale settings overwrote a saved command choice") }
        catch HControlFailure.conflict {}
        let next = try XCTUnwrap((saved.result as? [String: Any])?["revision"] as? String)
        do { _ = try await perform("settings.commandTiming", ["command": "unknown", "mode": "timed", "revision": next]); XCTFail("Unknown command accepted") }
        catch HControlFailure.invalid {}
        let disabled = try await perform("settings.commandTimingEnabled", ["value": false, "revision": next])
        XCTAssertEqual(disabled.state, .confirmed)
        XCTAssertFalse(model.commandTimingEnabled)
        XCTAssertEqual(model.commandTiming.mode(for: key), .literal, "The app setting does not overwrite per-command overrides")
        let newRevision = try XCTUnwrap((disabled.result as? [String: Any])?["revision"] as? String)
        let customMode = try await perform("settings.commandTiming", ["command": PhraseSlot.pauseVideoPhrase.rawValue,
            "mode": "both", "revision": newRevision])
        XCTAssertEqual(customMode.state, .confirmed)
        let reloaded = GateModel(enableSpotifyControl: false)
        XCTAssertFalse(reloaded.commandTimingEnabled)
        XCTAssertEqual(reloaded.commandTiming.mode(for: key), .literal)
        XCTAssertEqual(reloaded.commandTiming.effectiveMode(for: PhraseSlot.pauseVideoPhrase.rawValue, enabled: false), .both)
        XCTAssertEqual(reloaded.commandTiming.effectiveMode(for: PhraseSlot.backPhrase.rawValue, enabled: false), .literal)
        await model.notificationReplies.shutdown()
        await reloaded.notificationReplies.shutdown()
    }
    @MainActor func testNewVolumeAndDesktopOperationsRefuseInvalidInputBeforeEffects() async throws {
        try requireIsolatedHome()
        let model = GateModel(enableSpotifyControl: false)
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        for name in ["output.volume.read", "output.volume", "spotify.volume.preset", "music.nextTrack", "desktop.navigate", "video.volume"] {
            XCTAssertNotNil(control.operations[name])
        }
        for (name, arguments) in [("output.volume", ["value": -1, "uid": "fixture"] as [String: Any]),
            ("output.volume", ["value": 30]), ("spotify.volume.preset", ["preset": "maximum"]),
            ("desktop.navigate", ["direction": "previous-track"]), ("video.volume", ["value": -1]), ("video.volume", ["value": 101]), ("video.volume", ["value": true]), ("video.volume", ["value": 2.5]),
            ("video.control", ["command": "rewind", "seconds": true]), ("video.control", ["command": "rewind", "seconds": 0]),
            ("video.control", ["command": "rewind", "seconds": 3601]), ("video.control", ["command": "pause", "seconds": 20]),
            ("shortcut.muteChat", [:]), ("shortcut.unmuteChat", [:])] {
            let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": name, "arguments": arguments]))
            do { _ = try await control.handle(request); XCTFail("Invalid input reached an effect") }
            catch HControlFailure.invalid {}
        }
        do { _ = try await model.spotifyVolume.setPreset(.normal); XCTFail("No active configured Voice owner") }
        catch let failure as SpotifyVolumeOperationFailure { XCTAssertTrue(failure.beforeDispatch) }
        await model.notificationReplies.shutdown()
    }
    @MainActor func testNotificationSpellingsUseSharedStoreAndRevision() async throws {
        try requireIsolatedHome()
        let keys = [NotificationReplyCore.Commands.replySpellingKey, NotificationReplyCore.Commands.endReplySpellingKey, NotificationReplyCore.Commands.cancelReplySpellingKey, NotificationReplyCore.Commands.stopSpeakingSpellingKey]
        let saved = UserDefaults.standard.object(forKey: "phraseDictionaries")
        let similar = UserDefaults.standard.object(forKey: "similarPhrases")
        defer {
            UserDefaults.standard.set(saved, forKey: "phraseDictionaries")
            UserDefaults.standard.set(similar, forKey: "similarPhrases")
        }
        let model = GateModel(enableSpotifyControl: false)
        model.similarPhrases = true
        for key in keys { model.phraseDictionaries[key] = nil }
        XCTAssertTrue(model.notificationReplies.commandForms().endReplyForms.contains(["and", "reply"]))
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func read() async throws -> [String: Any] {
            let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": "settings.read", "arguments": [:]]))
            let outcome = try await control.handle(request)
            return try XCTUnwrap(outcome.result as? [String: Any])
        }
        let before = try await read()
        model.phraseDictionaries[keys[1]] = []
        XCTAssertEqual(model.notificationReplies.commandForms().endReplyForms, [["end", "reply"]])
        let restarted = GateModel(enableSpotifyControl: false)
        XCTAssertEqual(restarted.phraseDictionaries[keys[1]], [], "An empty override stays canonical-only after restart")
        XCTAssertEqual(restarted.notificationReplies.commandForms().endReplyForms, [["end", "reply"]])
        model.phraseDictionaries[keys[0]] = ["Respond"]
        model.phraseDictionaries[keys[1]] = ["Finish response"]
        model.phraseDictionaries[keys[2]] = ["Discard response"]
        model.phraseDictionaries[keys[3]] = ["Quiet please"]
        XCTAssertTrue(model.notificationReplies.commandForms().replyForms.contains(["respond"]))
        XCTAssertTrue(model.notificationReplies.commandForms().endReplyForms.contains(["finish", "response"]))
        XCTAssertTrue(model.notificationReplies.commandForms().cancelReplyForms.contains(["discard", "response"]))
        XCTAssertTrue(model.notificationReplies.commandForms().stopSpeakingForms.contains(["quiet", "please"]))
        let after = try await read()
        XCTAssertNotEqual(before["revision"] as? String, after["revision"] as? String)
        let settings = try XCTUnwrap(after["settings"] as? [String: Any])
        XCTAssertEqual(settings["notificationEndReplySpellings"] as? [String], ["Finish response"])
        XCTAssertEqual(settings["notificationCancelReplySpellings"] as? [String], ["Discard response"])
        XCTAssertEqual(settings["notificationStopSpeakingSpellings"] as? [String], ["Quiet please"])
        model.similarPhrases = false
        XCTAssertEqual(model.notificationReplies.commandForms().replyForms, [["reply"]])
        XCTAssertEqual(model.notificationReplies.commandForms().endReplyForms, [["end", "reply"]])
        XCTAssertEqual(model.notificationReplies.commandForms().stopSpeakingForms, [["shut", "up"]])
        XCTAssertEqual(model.phraseDictionaries[keys[1]], ["Finish response"], "Disabling alternatives preserves the editable list")
        model.similarPhrases = true
        model.phraseDictionaries[keys[1]] = nil
        XCTAssertTrue(model.notificationReplies.commandForms().endReplyForms.contains(["and", "reply"]))
    }
#if DEBUG
    @MainActor func testDarkThemeIsLocalPersistsAndUpdatesExistingWindows() async throws {
        try requireIsolatedHome()
        let app = NSApplication.shared
        let appearance = app.appearance
        let saved = UserDefaults.standard.object(forKey: "darkTheme")
        defer {
            UserDefaults.standard.set(saved, forKey: "darkTheme")
            app.appearance = appearance
        }
        UserDefaults.standard.removeObject(forKey: "darkTheme")
        app.appearance = NSAppearance(named: .darkAqua)
        let model = GateModel(enableSpotifyControl: false)
        XCTAssertFalse(model.darkTheme)
        model.applyTheme()
        let window = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 480, height: 500),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments])))
        }
        for dark in [true, false] {
            XCTAssertEqual(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), dark ? .aqua : .darkAqua)
            let snapshot = try await perform("settings.read")
            let data = try XCTUnwrap(snapshot.result as? [String: Any])
            XCTAssertEqual((data["settings"] as? [String: Any])?["darkTheme"] as? Bool, !dark)
            let revision = try XCTUnwrap(data["revision"] as? String)
            let change = try await perform("settings.darkTheme", ["value": dark, "revision": revision])
            XCTAssertEqual(change.state, .confirmed)
            XCTAssertEqual(model.darkTheme, dark)
            XCTAssertEqual(GateModel(enableSpotifyControl: false).darkTheme, dark)
            XCTAssertEqual(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), dark ? .darkAqua : .aqua)
            XCTAssertFalse(window.isVisible)
            do { _ = try await perform("settings.darkTheme", ["value": !dark, "revision": revision]); XCTFail("Stale change") }
            catch HControlFailure.conflict {}
        }
    }

    @MainActor func testPhraseWindowUsesSharedDefaultAndPreservesOffChoice() async throws {
        try requireIsolatedHome()
        _ = NSApplication.shared
        UserDefaults.standard.removeObject(forKey: "bringHomeForward")
        let feedback = FeedbackSounds(locate: { _ in nil }, createPlayer: { _ in
            XCTFail("No cue playback belongs in the Home fixture"); throw CancellationError()
        }, record: { _, _, _ in })
        let model = GateModel(enableSpotifyControl: false, feedback: feedback)
        var dispatched: [String] = []
        XCTAssertTrue(model.recordCommandFixtureDispatch { action, _, _ in dispatched.append(action) })
        XCTAssertNotNil(model.armCommandFixtureIsolation(), "Every future fixture action must remain inert")
        XCTAssertTrue(model.bringHomeForward)
        let window = PhraseTestWindow(contentRect: NSRect(x: -20000, y: -20000, width: 100, height: 100),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        model.phraseWindow.attach(window)
        // The original test had no recognized context. Seed seven actual, noncommand words so
        // every reserved range below is inside this one measured frame. Nonces cannot name a
        // configured command, and the armed sink prevents any effect fallback. — GPT-6.1 Sol
        let words = (0..<7).map { _ in "fixture" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
        let spans = words.enumerated().map { i, word -> SpeechOccurrenceTimings.Span in
            let start = 0.1 + Double(i) * 0.1
            return (word, start, start + 0.08)
        }
        let capture = Diagnostics.now
        XCTAssertTrue(model.commandFixtureFrame(words.joined(separator: " "), reset: true, timings: spans,
            capturedAt: capture, inputAudioTime: try XCTUnwrap(spans.last?.end) + 0.1, liveDeadline: capture + 2))
        XCTAssertEqual(window.raises, 0)
        XCTAssertTrue(dispatched.isEmpty)
        XCTAssertNil(model.reserveSpeech("zoomInPhrase", range: 0..<2, repeatAction: { _ in XCTFail("No real desktop action belongs in this fixture") }))
        XCTAssertEqual(window.raises, 1)
        XCTAssertEqual(dispatched, ["zoomInPhrase"], "Only the armed sink receives this accepted occurrence")
        XCTAssertFalse(window.isKeyWindow)
        _ = model.reserveSpeech("zoomInPhrase", range: nil, repeatAction: { _ in XCTFail() })
        XCTAssertEqual(window.raises, 1, "A rejected phrase cannot raise Home")
        let now = Date().timeIntervalSince1970
        XCTAssertEqual(try SpokenCommandJournal.shared.decide(action: "future-fixture", target: "", session: "fixture", frame: UUID(),
            from: now - 1, through: now + 1, allowFallback: true), "fallbackGranted")
        XCTAssertNil(model.reserveSpeech("future-fixture", range: 0..<2, repeatAction: { _ in XCTFail() }))
        XCTAssertEqual(window.raises, 1, "The same words already belong to Zoom, so a different owner cannot raise Home")
        XCTAssertNil(model.reserveSpeech("future-fixture", range: 2..<4, repeatAction: { _ in XCTFail() }))
        XCTAssertEqual(window.raises, 2, "A distinct in-context covered occurrence keeps detected-phrase feedback")
        XCTAssertEqual(dispatched, ["zoomInPhrase"], "A durable fallback claim cannot be replayed by the sink")
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await control.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments])))
        }
        let read = try await perform("settings.read")
        let revision = try XCTUnwrap((read.result as? [String: Any])?["revision"] as? String)
        let changed = try await perform("settings.bringHomeForward", ["value": false, "revision": revision])
        XCTAssertEqual(changed.state, .confirmed)
        XCTAssertFalse(model.bringHomeForward)
        XCTAssertFalse(GateModel(enableSpotifyControl: false).bringHomeForward, "Restart preserves a saved off choice")
        XCTAssertNil(model.reserveSpeech("speakerOutput", range: 4..<7, repeatAction: { _ in XCTFail() }))
        XCTAssertEqual(window.raises, 2)
        XCTAssertEqual(dispatched, ["zoomInPhrase", "speakerOutput"], "The saved-off choice changes presentation, not this inert accepted sink")
        do { _ = try await perform("settings.bringHomeForward", ["value": true, "revision": revision]); XCTFail("Stale settings applied") }
        catch HControlFailure.conflict {}
        UserDefaults.standard.removeObject(forKey: "bringHomeForward")
        _ = await model.commandFixtureTeardown()
    }
#endif

    @MainActor func testNavigationRetainsNonactivatingHomePreference() throws {
        try requireIsolatedHome()
        _ = NSApplication.shared
        let prior = UserDefaults.standard.object(forKey: "bringHomeForward")
        defer { UserDefaults.standard.set(prior, forKey: "bringHomeForward") }
        UserDefaults.standard.set(true, forKey: "bringHomeForward")
        let model = GateModel(enableSpotifyControl: false)
        let window = PhraseTestWindow(contentRect: NSRect(x: -20000, y: -20000, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        model.phraseWindow.attach(window)
        _ = model.reserveSpeech(PhraseSlot.backPhrase.rawValue, range: 0..<1, repeatAction: { _ in XCTFail("No navigation belongs in this fixture") })
        XCTAssertEqual(window.raises, 1)
        XCTAssertFalse(window.isKeyWindow)
    }

    @MainActor private final class PhraseTestWindow: NSWindow {
        var raises = 0
        override func orderFrontRegardless() { raises += 1 }
    }

    @MainActor func testNativePhraseWindowRaisesWithoutActivationOrRepositioning() throws {
        try requireIsolatedHome()
        _ = NSApplication.shared
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // The real window starts where AppKit already keeps it, so any move is the presenter's. AppKit put
        // the old -20000 origin at y 800, then lowered that title bar below the menu bar of the hosted 768pt
        // display on first show. Transparent and click-through: nothing appears or takes a click. Found and fixed by Claude Opus 5.5.
        let screen = try XCTUnwrap(NSScreen.screens.first, "No native display")
        let frame = NSRect(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.minY + 40, width: 200, height: 120)
        let home = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        home.isReleasedWhenClosed = false; home.alphaValue = 0; home.ignoresMouseEvents = true
        defer { home.close() }
        let presenter = PhraseWindowPresentation()
        XCTAssertFalse(presenter.show(), "A missing window must not open another app or window")
        presenter.attach(home)
        let originalFrame = home.frame
        XCTAssertEqual(home.constrainFrameRect(originalFrame, to: screen), originalFrame, "The fixture starts where AppKit keeps it")
        XCTAssertTrue(presenter.show())
        XCTAssertTrue(home.isVisible)
        XCTAssertFalse(home.isKeyWindow)
        XCTAssertEqual(home.frame, originalFrame)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
        home.close()
        XCTAssertFalse(home.isVisible)
        XCTAssertTrue(presenter.show())
        XCTAssertTrue(home.isVisible, "The same retained Home window reopens")
        XCTAssertEqual(home.frame, originalFrame)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, foreground)
    }

    @MainActor func testNotificationSettingsUseRevisionGuardedSharedStore() async throws {
        try requireIsolatedHome()
        let model = GateModel(enableSpotifyControl: false)
        let controller = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        func perform(_ operation: String, _ arguments: [String: Any] = [:]) async throws -> HControlOutcome {
            try await controller.handle(HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": operation, "arguments": arguments])))
        }
        let initial = try await perform("settings.read")
        var revision = try XCTUnwrap((initial.result as? [String: Any])?["revision"] as? String)
        let enabled = !model.notificationReplies.settings.enabled
        let idle = model.notificationReplies.settings.idleSeconds == 30 ? 31 : 30
        let seconds = model.notificationReplies.settings.replySeconds == 180 ? 179 : 180
        for (name, value) in [("notificationRepliesEnabled", enabled as Any), ("notificationReplyIdleSeconds", idle as Any), ("notificationReplySeconds", seconds as Any)] {
            let previous = revision
            let changed = try await perform("settings." + name, ["value": value, "revision": revision])
            XCTAssertEqual(changed.state, .confirmed)
            revision = try XCTUnwrap((changed.result as? [String: Any])?["revision"] as? String)
            XCTAssertNotEqual(revision, previous)
            do { _ = try await perform("settings." + name, ["value": value, "revision": previous]); XCTFail("A stale edit overwrote the shared setting") }
            catch HControlFailure.conflict {}
        }
        XCTAssertEqual(model.notificationReplies.settings.enabled, enabled)
        XCTAssertEqual(model.notificationReplies.settings.idleSeconds, idle)
        XCTAssertEqual(model.notificationReplies.settings.replySeconds, seconds)
        XCTAssertEqual(UserDefaults.standard.bool(forKey: NotificationReplySettings.enabledKey), enabled)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: "notificationReplySeconds"), seconds)
        do { _ = try await perform("settings.notificationReplySeconds", ["value": 181, "revision": revision]); XCTFail("An out-of-range setting was accepted") }
        catch HControlFailure.invalid {}
        await model.notificationReplies.shutdown()
    }
    private func requireIsolatedHome() throws {
        guard let expected = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              expected == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: expected).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: URL(fileURLWithPath: expected).appendingPathComponent("control-fixture-owner").path)
        else { throw XCTSkip("Run scripts/test-control-integration.sh to supply an isolated home.") }
    }
    @MainActor func testOwnedStartCancellation() async throws {
        try requireIsolatedHome()
        UserDefaults.standard.set(false, forKey: "soundEffects")
        enum Boundary: CaseIterable { case scanning, sending, reusing }
        for boundary in Boundary.allCases {
            var waiting: CheckedContinuation<Void, Never>?
            var sent = [String]()
            var ends = 0
            var callExists = boundary == .reusing
            let transport = NativeVoice.Transport(snapshot: {
                if boundary == .scanning {
                    await withCheckedContinuation { waiting = $0 }
                    callExists = true // An unrelated call appears while the original scan is suspended.
                }
                return VoiceSnapshot(pid: boundary == .scanning ? 456 : 123, inputRunning: callExists,
                                     recorderRunning: false, microphone: callExists ? .listening : nil, accessibilityAllowed: true)
            }, send: { command, pid in
                sent.append(command)
                XCTAssertEqual(pid, 123)
                if boundary == .sending {
                    await withCheckedContinuation { waiting = $0 }
                    callExists = true
                }
            }, activate: { _ in XCTFail("Unexpected activation") },
            requestEnd: { ends += 1; return nil }, unmute: { _ in XCTFail("Unexpected unmute") },
            finishLaunchDefaults: { _, _ in
                if boundary == .reusing { await withCheckedContinuation { waiting = $0 } }
            })
            let model = GateModel(enableSpotifyControl: false, voice: NativeVoice(transport: transport))
            let controller = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
            let startID = UUID()
            func perform(_ name: String, id: UUID = UUID(), _ args: [String: Any] = [:]) async throws -> HControlOutcome {
                let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": id.uuidString,
                    "expiresAt": Date().timeIntervalSince1970 + 20, "operation": name, "arguments": args]))
                return try await controller.handle(request)
            }
            let start = Task { try await perform("shortcut.start", id: startID) }
            let deadline = ContinuousClock.now + .seconds(8)
            while waiting == nil && ContinuousClock.now < deadline { await Task.yield() }
            let pending = try XCTUnwrap(waiting, "Fixture did not reach \(boundary)")
            do { _ = try await perform("voice.cancelStart", ["startRequestId": UUID().uuidString]); XCTFail("A different Start was cancelled") }
            catch HControlFailure.conflict {}
            do { _ = try await perform("shortcut.start"); XCTFail("The first Start lost its reservation") }
            catch HControlFailure.unavailable {}
            if boundary == .scanning {
                let cancelled = try await perform("voice.cancelStart", ["startRequestId": startID.uuidString])
                XCTAssertEqual(cancelled.state, .confirmed)
            } else {
                do { _ = try await perform("voice.cancelStart", ["startRequestId": startID.uuidString]); XCTFail("Native operation accepted a blind cancellation") }
                catch HControlFailure.unavailable {}
            }
            pending.resume()
            if boundary == .scanning {
                do { _ = try await start.value; XCTFail("Withdrawn Start reported success") }
                catch HControlFailure.unavailable {}
            } else {
                let outcome = try await start.value
                XCTAssertEqual(outcome.state, .confirmed)
            }
            XCTAssertEqual(sent, boundary == .sending ? [VoiceBridge.startCommand] : [])
            XCTAssertEqual(ends, 0)
            XCTAssertFalse(model.busy)
            do { _ = try await perform("voice.cancelStart", ["startRequestId": startID.uuidString]); XCTFail("Stale Start was cancelled") }
            catch HControlFailure.conflict {}
        }
    }

    @MainActor func testAutomaticRestartsOptOutBetweenSparkleCallbacks() async throws {
        try requireIsolatedHome()
        // Only inject delegate events into an inert test host. — GPT-6.3 Astra
        guard Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") == nil else {
            throw XCTSkip("This test needs an unconfigured host.")
        }
        let domain = "AutomaticUpdateTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let updater = AppUpdater(defaults: defaults)
        let model = GateModel(enableSpotifyControl: false)
        var preparations = 0, installations = 0
        updater.start(model: model, prepareToQuit: { preparations += 1; return true },
                      restoreAfterAbort: { XCTFail("Unexpected abort") })
        let controller = SPUStandardUpdaterController(startingUpdater: false,
            updaterDelegate: nil, userDriverDelegate: nil)
        let item = try AutomaticUpdateTests.makeItem()
        XCTAssertTrue(updater.updater(controller.updater, willInstallUpdateOnQuit: item,
            immediateInstallationBlock: {}))
        updater.automaticRestarts = false
        XCTAssertTrue(updater.updater(controller.updater, shouldPostponeRelaunchForUpdate: item,
            untilInvokingBlock: { installations += 1 }))
        let waitingDeadline = Date().addingTimeInterval(2)
        while !updater.waitingToInstall, Date() < waitingDeadline { await Task.yield() }
        updater.resumeIfIdle()
        await Task.yield()
        XCTAssertTrue(updater.waitingToInstall)
        XCTAssertEqual(preparations, 0)
        updater.restartToUpdate()
        let deadline = Date().addingTimeInterval(2)
        while installations == 0, Date() < deadline { await Task.yield() }
        XCTAssertEqual(preparations, 1)
        XCTAssertEqual(installations, 1)
        XCTAssertFalse(updater.waitingToInstall)
        XCTAssertFalse(updater.automaticRestarts)
        await model.notificationReplies.shutdown()
    }

    @MainActor func testAutomaticRestartsHaveAnIndependentSettingsRevision() async throws {
        try requireIsolatedHome()
        let domain = "AutomaticUpdateTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let updater = AppUpdater(defaults: defaults)
        let model = GateModel(enableSpotifyControl: false)
        let controller = HAgentControl(model, zoom: InterfaceZoom(), updater: updater)
        func perform(_ name: String, _ args: [String: Any] = [:]) async throws -> HControlOutcome {
            let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": name, "arguments": args]))
            return try await controller.handle(request)
        }
        let read = try await perform("settings.read")
        let before = try XCTUnwrap(read.result as? [String: Any])
        let revision = try XCTUnwrap(before["revision"] as? String)
        let original = try XCTUnwrap(before["settings"] as? [String: Any])
        XCTAssertEqual(original["automaticRestarts"] as? Bool, true)
        let operation = "settings.update.automaticRestarts"
        let saved = try await perform(operation, ["revision": revision, "value": false])
        XCTAssertEqual(saved.state, .confirmed)
        let readback = try await perform("settings.read")
        let after = try XCTUnwrap(readback.result as? [String: Any])
        let settings = try XCTUnwrap(after["settings"] as? [String: Any])
        XCTAssertNotEqual(after["revision"] as? String, revision)
        XCTAssertEqual(settings["automaticRestarts"] as? Bool, false)
        for key in ["automaticChecks", "automaticDownloads"] {
            XCTAssertEqual(settings[key] as? Bool, original[key] as? Bool)
        }
        do { _ = try await perform(operation, ["revision": revision, "value": true]); XCTFail("Stale edit accepted") }
        catch HControlFailure.conflict {}
        XCTAssertFalse(updater.automaticRestarts)
        XCTAssertFalse(AppUpdater(defaults: defaults).automaticRestarts)
        await model.notificationReplies.shutdown()
    }

    @MainActor func testCatalogueAndLiveSettingsConflict() async throws {
        try requireIsolatedHome()
        let model = GateModel(enableSpotifyControl: false)
        let controller = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater(), openWindow: { _ in XCTFail("Unexpected window action") })
        func perform(_ name: String, _ args: [String: Any] = [:]) async throws -> HControlOutcome {
            let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": name, "arguments": args]))
            return try await controller.handle(request)
        }
        let discovery = try await perform("capabilities")
        let catalog = try XCTUnwrap((discovery.result as? [String: Any])?["operations"] as? [String: [String: Any]])
        XCTAssertEqual(Set(catalog.keys), Set(controller.operations.keys))
        XCTAssertEqual(HChatShortcutAction.allCases.filter { catalog["shortcut." + $0.rawValue] != nil }.count, HChatShortcutAction.allCases.count)
        for (name, description) in catalog {
            let arguments = try XCTUnwrap(description["arguments"] as? [String: Any], name)
            XCTAssertEqual(arguments["additionalProperties"] as? Bool, false)
            XCTAssertNotNil(arguments["properties"], name)
            XCTAssertTrue(["available","conditional","unavailable"].contains(description["availability"] as? String ?? ""), name)
            if description["availability"] as? String != "available" { XCTAssertNotNil(description["reason"], name) }
        }
        if let catalogueOutput = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_CATALOGUE"] {
            try discovery.receipt(for: UUID()).write(to: URL(fileURLWithPath: catalogueOutput), options: .atomic)
        }
        let read = try await perform("settings.read")
        let original = try XCTUnwrap((read.result as? [String: Any])?["revision"] as? String)
        for _ in 0..<8 {
            let repeated = try await perform("settings.read")
            XCTAssertEqual((repeated.result as? [String: Any])?["revision"] as? String, original,
                           "Equivalent spelling display forms cannot invalidate an unchanged settings revision")
        }
        let newSeconds = model.rewindVideoSeconds == 37 ? 38 : 37
        let stored = try await perform("settings.rewindVideoSeconds", ["value": newSeconds, "revision": original])
        XCTAssertEqual(stored.state, .confirmed)
        XCTAssertEqual(model.rewindVideoSeconds, newSeconds)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: VideoCommand.rewindSecondsPreference), newSeconds)
        let revision = try XCTUnwrap((stored.result as? [String: Any])?["revision"] as? String)
        XCTAssertNotEqual(revision, original)
        do { _ = try await perform("settings.rewindVideoSeconds", ["value": 4,"revision": original]); XCTFail("Stale settings applied") }
        catch HControlFailure.conflict {}
        do { _ = try await perform("settings.rewindVideoSeconds", ["value": true,"revision": revision]); XCTFail("Boolean accepted as seconds") }
        catch HControlFailure.invalid {}
        do { _ = try await perform("settings.rewindVideoSeconds", ["value": 4, "revision": revision, "extra": 1]); XCTFail("Unknown argument accepted") }
        catch HControlFailure.invalid {}
        do { _ = try await perform("unknown.command"); XCTFail("Unknown operation accepted") }
        catch HControlFailure.unavailable {}
        XCTAssertEqual(model.rewindVideoSeconds, newSeconds)
        let row = try await perform("settings.phrase.write", ["slot": PhraseSlot.rewindVideoPhrase.rawValue, "row": "new", "text": "the offline sample","revision": revision])
        XCTAssertEqual(row.state, .confirmed)
        let id = try XCTUnwrap(model.phraseAliases[.rewindVideoPhrase]?.last?.id)
        let next = try XCTUnwrap((row.result as? [String: Any])?["revision"] as? String)
        let removed = try await perform("settings.phrase.remove", ["slot": PhraseSlot.rewindVideoPhrase.rawValue, "row": id.uuidString,"revision": next])
        XCTAssertEqual(removed.state, .confirmed)
        XCTAssertFalse(model.phraseAliases[.rewindVideoPhrase]?.contains(where: { $0.id == id }) ?? false)
        func restore(_ name: String, _ fields: [String: Any]) async throws {
            let current = try await perform("settings.read")
            var arguments = fields
            arguments["revision"] = try XCTUnwrap((current.result as? [String: Any])?["revision"])
            let result = try await perform(name, arguments)
            XCTAssertEqual(result.state, .confirmed)
        }
        let app = "com.google.Chrome"
        let stockAppSpellings = AppNameSpellings().spellings(for: app)
        model.appNameSpellings.overrides[app] = ["offline fixture alias"]
        XCTAssertNotEqual(model.appNameSpellings.spellings(for: app), stockAppSpellings)
        try await restore("settings.appSpellings.restore", ["bundleId": app])
        XCTAssertNil(model.appNameSpellings.overrides[app])
        XCTAssertEqual(model.appNameSpellings.spellings(for: app), stockAppSpellings)

        let slot = PhraseSlot.rewindVideoPhrase
        model.renamePhrase(slot, id: nil, old: model.rewindVideoPhrase, new: "a different offline phrase")
        try await restore("settings.phrase.restore", ["slot": slot.rawValue])
        XCTAssertEqual(model.rewindVideoPhrase, slot.defaultText)
        let phrase = slot.defaultText, key = slot.spellingKey(for: phrase)
        model.phraseDictionaries[key] = ["different offline spelling"]
        try await restore("settings.spellings.restore", ["slot": slot.rawValue,"row": "main"])
        XCTAssertNil(model.phraseDictionaries[key])
        let restoredSnapshot = try await perform("settings.read")
        let settings = try XCTUnwrap((restoredSnapshot.result as? [String: Any])?["settings"] as? [String: Any])
        let phrases = try XCTUnwrap(settings["phrases"] as? [String: [[String: Any]]])
        XCTAssertEqual(phrases[slot.rawValue]?.first?["spellings"] as? [String], slot.stockSpellings(for: phrase))

        var speaker = model.speakerOutputSettings
        speaker.prefixes = "select my fixture output"
        XCTAssertTrue(model.saveSpeakerOutputSettings(speaker))
        try await restore("settings.speakerPrefixes.restore", [:])
        XCTAssertEqual(model.speakerOutputSettings.prefixes, SpeakerOutputSettings.defaultPrefixes)
        let prefix = try XCTUnwrap(SpeakerOutputSettings.lines(SpeakerOutputSettings.defaultPrefixes).first)
        let prefixKey = PhraseList.key(prefix)
        speaker = model.speakerOutputSettings
        speaker.prefixSpellings = [prefixKey: ["fixture speaker spelling"]]
        XCTAssertTrue(model.saveSpeakerOutputSettings(speaker))
        try await restore("settings.speakerPrefixSpellings.restore", ["prefix": prefix])
        XCTAssertNil(model.speakerOutputSettings.prefixSpellings?[prefixKey])
        let finalSnapshot = try await perform("settings.read")
        let finalSettings = try XCTUnwrap((finalSnapshot.result as? [String: Any])?["settings"] as? [String: Any])
        XCTAssertEqual((finalSettings["effectiveSpeakerPrefixSpellings"] as? [String: [String]])?[prefixKey], SpeakerOutputSettings.builtInSpellings(for: prefix))
        XCTAssertFalse(model.enabled)
    }
}

// A real GateModel with inert profile data. Do not open the GUI, probe a target or run a script.
// Enumeration is not the command-admission path. — GPT-6.2 Astra
extension AgentControlIntegrationTests {
    @MainActor func testLoadedCommandsInventoryAndPrivacy() async throws {
        try requireIsolatedHome()
        let file = CustomScriptPhrases.file
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let previous = fm.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        if previous != nil { try fm.removeItem(at: file) }
        defer {
            if let previous { try? previous.write(to: file) }
            else { try? fm.removeItem(at: file) }
        }
        let model = GateModel(enableSpotifyControl: false)
        model.openHome = { XCTFail("Enumeration opened Home") }
        let control = HAgentControl(model, zoom: InterfaceZoom(), updater: AppUpdater())
        typealias Object = [String: Any]
        @MainActor func page(_ arguments: Object, _ name: String) async throws -> Object {
            let request = try HControlRequest(JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString,
                "expiresAt": Date().timeIntervalSince1970 + 20, "operation": name, "arguments": arguments]))
            let outcome = try await control.handle(request)
            XCTAssertEqual(outcome.state.rawValue, "confirmed")
            XCTAssertLessThan(try outcome.receipt(for: request.id).count, HControlOutcome.receiptLimit)
            return try XCTUnwrap(outcome.result as? Object)
        }
        // A stock vocabulary can span multiple pages. Exercise the same cursor contract as a
        // real consumer and refuse missing rows, replayed cursors and changing revisions.
        @MainActor func read(_ arguments: Object = [:], _ name: String = "commands.list") async throws -> Object {
            var result = try await page(arguments, name)
            guard name == "commands.list" else { return result }
            let voice = arguments["view"] as? String == "voice"
            let counts = try XCTUnwrap(result["counts"] as? [String: Int])
            let expected = try XCTUnwrap(counts[voice ? "active" : "rows"])
            let revision = try XCTUnwrap(result["commandRevision"] as? String)
            var rows: [Object] = [], lines: [String] = [], seen = Set<String>()
            while true {
                XCTAssertEqual(result["commandRevision"] as? String, revision)
                XCTAssertEqual(result["privacyScope"] as? String, arguments["profile"] as? String ?? "local-private")
                XCTAssertEqual(result["view"] as? String, arguments["view"] as? String ?? "json")
                XCTAssertEqual(result["counts"] as? [String: Int], counts)
                XCTAssertFalse(try XCTUnwrap(result["omittedFields"] as? [String]).contains { $0.hasPrefix("oversizedRow") })
                if voice {
                    lines += try XCTUnwrap(result["text"] as? String).split(separator: "\n").map(String.init)
                } else {
                    rows += try XCTUnwrap(result["commands"] as? [Object])
                }
                guard let cursor = result["nextCursor"] as? String else { break }
                XCTAssertEqual(result["truncated"] as? Bool, true)
                guard seen.insert(cursor).inserted, seen.count <= expected else { throw HControlFailure.unavailable("Repeated page") }
                var next = arguments
                next["cursor"] = cursor
                result = try await page(next, name)
            }
            XCTAssertEqual(result["truncated"] as? Bool, false)
            XCTAssertTrue(result["nextCursor"] is NSNull)
            XCTAssertEqual(voice ? lines.count : rows.count, expected)
            if voice { result["text"] = lines.joined(separator: "\n") }
            else { result["commands"] = rows }
            return result
        }
        func serialized(_ object: Object) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        }
        let baseline = try await read()
        let settings = try await read([:], "settings.read")
        XCTAssertEqual(baseline["customLoadStatus"] as? String, "absent")
        XCTAssertEqual(baseline["settingsRevision"] as? String, settings["revision"] as? String)
        XCTAssertEqual(baseline["privacyScope"] as? String, "local-private")
        XCTAssertEqual(baseline["configComplete"] as? Bool, true)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        let catalog = try await read([:], "capabilities")
        let operations = try XCTUnwrap(catalog["operations"] as? [String: Object])
        XCTAssertEqual(operations["commands.list"]?["kind"] as? String, "read")
        // Compare every advertised name with the registered handlers. A stale total
        // missed the new Agent Flow interval and blocked publication. — GPT-6.3 Astra
        XCTAssertEqual(Set(operations.keys), Set(control.operations.keys))
        XCTAssertEqual(operations["settings.agentFlowRecordingIntervalMilliseconds"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["settings.stopSkydiveBeforeVoice"]?["kind"] as? String, "settings")
        for operation in ["lumaBeat.status","lumaBeat.rooms","micLight.status","micLight.rooms"] {
            XCTAssertEqual(operations[operation]?["kind"] as? String, "read")
        }
        for operation in ["lumaBeat.set","lumaBeat.stop","micLight.set"] {
            XCTAssertEqual(operations[operation]?["kind"] as? String, "action")
        }
        XCTAssertEqual(operations["settings.darkTheme"]?["kind"] as? String, "settings")
        XCTAssertNil(operations["shortcut.callDot"])
        XCTAssertNil(operations["shortcut.hangUpDot"])
        XCTAssertEqual(operations["settings.voiceDefaults"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["voice.startup"]?["kind"] as? String, "read")
        XCTAssertEqual(operations["voice.claimStartup"]?["kind"] as? String, "action")
        let persisted = try XCTUnwrap(settings["settings"] as? Object)
        XCTAssertEqual(persisted["voiceDefaults"] as? [String: String], model.newVoiceDefaults.fields)
        XCTAssertEqual(operations["settings.commandSentenceDetection"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["commands.sentenceTrials"]?["kind"] as? String, "read")
        XCTAssertEqual(operations["video.playback"]?["kind"] as? String, "read")
        XCTAssertEqual(operations["settings.commandTiming"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["settings.wordHintsEnabled"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["settings.nemotronEnglish"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["settings.includeOtherPhrases"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["settings.commandTimingEnabled"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["settings.commandPluralsEnabled"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["settings.inheritCommandPlurals"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["settings.commandRejectionWords"]?["kind"] as? String, "settings")
        XCTAssertEqual(operations["shortcut.muteChat"]?["kind"] as? String, "action")
        XCTAssertEqual(operations["shortcut.unmuteChat"]?["kind"] as? String, "action")
        XCTAssertEqual(operations["notification.dismiss"]?["kind"] as? String, "action")
        for retired in ["verification.read", "verification.test", "settings.commandVerificationEnabled", "settings.commandVerificationKeyFromClipboard"] {
            XCTAssertNil(operations[retired])
        }
        XCTAssertEqual(operations["agentFlow.status"]?["kind"] as? String, "read")
        XCTAssertEqual(operations["agentFlow.stop"]?["kind"] as? String, "action")
        XCTAssertEqual(operations["agentFlow.start"]?["kind"] as? String, "action")
        for bad: Object in [["profile": "Shareable"], ["profile": NSNull()], ["profile": 1], ["view": NSNull()],
                            ["view": "html"], ["extra": true], ["profile": "shareable", "view": "voice"],
                            ["cursor": NSNull()], ["cursor": ""], ["cursor": "malformed"]] {
            do { _ = try await read(bad); XCTFail("Invalid arguments yielded an inventory") }
            catch HControlFailure.invalid {}
        }
        let oldNamed = model.switchInputNamedMicrophones, oldSpeaker = model.speakerOutputSettings
        let oldApps = model.appNameSpellings, oldReply = model.notificationReplies.settings.enabled
        let oldSimilar = model.similarPhrases, oldSpellings = model.phraseDictionaries
        let endGroup = try XCTUnwrap(HomeCommand.containing(.sleepPhrase))
        let oldEndEnabled = model.commandAvailability.isEnabled(endGroup), oldEnd = model.sleepPhrase
        let group = try XCTUnwrap(HomeCommand.containing(.zoomInPhrase))
        let oldEnabled = model.commandAvailability.isEnabled(group)
        let alias = model.addPhraseRow(.zoomInPhrase)
        var currentAlias = alias
        let conflict = model.addPhraseRow(.zoomOutPhrase)
        defer {
            model.removePhraseRow(.zoomInPhrase, id: currentAlias)
            model.removePhraseRow(.zoomOutPhrase, id: conflict)
            model.setCommandEnabled(oldEnabled, command: group)
            model.setCommandEnabled(oldEndEnabled, command: endGroup)
            model.sleepPhrase = oldEnd
            model.notificationReplies.settings.enabled = oldReply
            model.appNameSpellings = oldApps
            model.switchInputNamedMicrophones = oldNamed
            model.similarPhrases = oldSimilar
            _ = model.saveSpeakerOutputSettings(oldSpeaker)
            model.phraseDictionaries = oldSpellings
        }
        model.similarPhrases = true
        model.setCommandEnabled(true, command: group)
        model.setCommandEnabled(true, command: endGroup)
        model.sleepPhrase = PhraseSlot.sleepPhrase.defaultText
        model.setPhraseRow(.zoomInPhrase, id: alias, text: "Zelora lens")
        model.setPhraseRow(.zoomOutPhrase, id: conflict, text: "Zelora lens")
        model.notificationReplies.settings.enabled = true
        model.phraseDictionaries[NotificationReplyCore.Commands.replySpellingKey] = ["Zelora reply"]
        model.appNameSpellings.overrides["example.Zelora"] = ["Zelora app"]
        let microphone = SwitchInputMicrophone(names: ["Zelora microphone"], uid: "FORBIDDEN_UID", deviceName: "Zelora input")
        model.switchInputNamedMicrophones = .init(microphones: [microphone])
        var speaker = SpeakerOutputSettings()
        let destination = SpeakerDestination(names: "Zelora speaker", output: "Zelora output",
            command: .init(executable: "/FORBIDDEN_OUTPUT", arguments: ["FORBIDDEN_ARGS"], workingDirectory: "/FORBIDDEN_CWD"))
        speaker.destinations = [destination]
        XCTAssertTrue(model.saveSpeakerOutputSettings(speaker))
        let first = try await read()
        model.removePhraseRow(.zoomInPhrase, id: alias)
        currentAlias = model.addPhraseRow(.zoomInPhrase)
        model.setPhraseRow(.zoomInPhrase, id: currentAlias, text: "Zelora lens")
        let replacedAlias = try await read()
        XCTAssertNotEqual(first["settingsRevision"] as? String, replacedAlias["settingsRevision"] as? String)
        XCTAssertEqual(first["commandRevision"] as? String, replacedAlias["commandRevision"] as? String)
        XCTAssertNotEqual(first["commandRevision"] as? String, baseline["commandRevision"] as? String)
        func definitions(_ hidden: String) throws -> Data {
            try JSONEncoder().encode([
                CustomScriptPhrases.Command(name: "Zelora one", phrases: ["Zelora twilight", "Zelora coast"],
                    executable: "/FORBIDDEN_BIN", arguments: ["FORBIDDEN_ENV=" + hidden], workingDirectory: "/FORBIDDEN_DIR"),
                CustomScriptPhrases.Command(name: "Zelora one", phrases: ["Zelora ember"],
                    executable: "/FORBIDDEN_SECOND", arguments: nil, workingDirectory: nil)])
        }
        let originalFile = try definitions("first")
        try originalFile.write(to: file)
        let unloaded = try await read()
        XCTAssertEqual(unloaded["commandRevision"] as? String, first["commandRevision"] as? String)
        XCTAssertEqual(unloaded["diskSyncStatus"] as? String, "unknown")
        model.loadCustomScriptPhrases()
        let inventory = try await read()
        model.loadCustomScriptPhrases()
        let same = try await read()
        XCTAssertEqual(inventory["commandRevision"] as? String, same["commandRevision"] as? String)
        XCTAssertEqual(inventory["loadedGeneration"] as? UInt64, same["loadedGeneration"] as? UInt64)
        XCTAssertNotEqual(inventory["commandRevision"] as? String, first["commandRevision"] as? String)
        let voice = try await read(["view": "voice"])
        let shared = try await read(["profile": "shareable"])
        let text = try XCTUnwrap(voice["text"] as? String)
        XCTAssertEqual(voice["commandRevision"] as? String, inventory["commandRevision"] as? String)
        XCTAssertTrue(text.contains("Zelora coast") && text.contains("Zelora lens"))
        XCTAssertTrue(text.contains("Zelora speaker") && text.contains("Zelora microphone"))
        XCTAssertTrue(text.contains("Zelora app") && text.lowercased().contains("zelora reply"))
        for result in [inventory, voice, shared] {
            XCTAssertFalse(try serialized(result).contains("FORBIDDEN"))
        }
        let sharedBytes = try serialized(shared)
        for sentinel in ["zelora", microphone.id.uuidString.lowercased(), destination.id.uuidString.lowercased(),
                         try XCTUnwrap(inventory["settingsRevision"] as? String), try XCTUnwrap(inventory["commandRevision"] as? String)] {
            XCTAssertFalse(sharedBytes.lowercased().contains(sentinel))
        }
        XCTAssertNil(shared["settingsRevision"])
        let rows = try XCTUnwrap(inventory["commands"] as? [Object])
        XCTAssertEqual(Set(rows.compactMap { $0["id"] as? String }).count, rows.count)
        XCTAssertEqual(rows.filter { $0["kind"] as? String == "independent" }.count, 5)
        XCTAssertEqual(rows.filter { $0["recognition"] as? String == "retired" }.count, 2)
        XCTAssertEqual(rows.filter { $0["kind"] as? String == "custom" }.count, 2)
        XCTAssertEqual(Set(rows.compactMap { $0["groupID"] as? String }), Set(HomeCommand.all.map(\.id)))
        for row in rows {
            for operation in row["operationRefs"] as? [String] ?? [] { XCTAssertNotNil(operations[operation], operation) }
        }
        func row(_ id: String) throws -> Object { try XCTUnwrap(rows.first { $0["id"] as? String == id }) }
        let conditional = try XCTUnwrap(row("sleepPhrase")["conditionalSpellings"] as? [[String: String]])
        XCTAssertEqual(conditional.first?["text"], FinalizedEndSpelling.spelling)
        let lines = try text.split(separator: "\n").map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? Object) }
        let endLine = try XCTUnwrap(lines.first { $0["owner"] as? String == "sleepPhrase" })
        XCTAssertEqual(endLine["conditional"] as? [[String: String]], conditional)
        XCTAssertFalse(try XCTUnwrap(endLine["say"] as? [[String]]).joined().contains(FinalizedEndSpelling.spelling))
        for scope in ["currentNotification", "nextNotificationReply"] {
            XCTAssertTrue(rows.contains { $0["scope"] as? String == scope })
            XCTAssertTrue(lines.contains { $0["scope"] as? String == scope })
        }
        XCTAssertTrue(try serialized(row("zoomOutPhrase")).contains("conflict"))
        XCTAssertTrue(try serialized(row("rewindVideoPhrase")).contains("3600"))
        XCTAssertTrue(try serialized(row("outputVolumePhrase")).contains("percentage points"))
        XCTAssertEqual(try (row("spotifyVolumePhrase")["repeats"] as? Object)?["requiresTimes"] as? Bool, true)
        XCTAssertEqual(try (row("zoomInPhrase")["repeats"] as? Object)?["maximum"] as? Int, CommandRepetition.maximum)
        XCTAssertFalse(model.runningCustomScript)
        XCTAssertFalse(model.enabled)
        XCTAssertEqual(try Data(contentsOf: file), originalFile)
        try definitions("second").write(to: file)
        model.loadCustomScriptPhrases()
        let updated = try await read()
        XCTAssertNotEqual(updated["commandRevision"] as? String, inventory["commandRevision"] as? String)
        let updatedShared = try await read(["profile": "shareable"])
        XCTAssertEqual(updatedShared["commandRevision"] as? String, shared["commandRevision"] as? String)
        model.setCommandEnabled(false, command: group)
        let disabled = try await read(["view": "voice"])
        XCTAssertFalse(try XCTUnwrap(disabled["text"] as? String).contains("Zelora lens"))
        model.similarPhrases = false
        let exactOnly = try await read()
        XCTAssertFalse(try serialized(exactOnly).contains("conditionalSpellings"))
        model.similarPhrases = true
        try JSONEncoder().encode([CustomScriptPhrases.Command(name: "Zelora owner", phrases: [FinalizedEndSpelling.spelling],
            executable: "/FORBIDDEN_RESERVED", arguments: nil, workingDirectory: nil)]).write(to: file)
        model.loadCustomScriptPhrases()
        let claimed = try await read()
        XCTAssertEqual(claimed["customLoadStatus"] as? String, "loaded")
        XCTAssertFalse(try serialized(claimed).contains("conditionalSpellings"))
        try Data("[FORBIDDEN_LOAD_ERROR".utf8).write(to: file)
        model.loadCustomScriptPhrases()
        let failed = try await read()
        XCTAssertEqual(failed["customLoadStatus"] as? String, "invalid")
        XCTAssertEqual(failed["configComplete"] as? Bool, false)
        let after = try XCTUnwrap(failed["commands"] as? [Object])
        XCTAssertTrue(after.contains { $0["id"] as? String == "showVoicePhrase" })
        XCTAssertFalse(after.contains { $0["kind"] as? String == "custom" })
        XCTAssertFalse(try serialized(failed).contains("FORBIDDEN"))
        try Data("[]".utf8).write(to: file)
        model.loadCustomScriptPhrases()
        let recovered = try await read()
        XCTAssertEqual(recovered["customLoadStatus"] as? String, "loaded")
        XCTAssertEqual(recovered["configComplete"] as? Bool, true)
        await model.notificationReplies.shutdown()
    }
}

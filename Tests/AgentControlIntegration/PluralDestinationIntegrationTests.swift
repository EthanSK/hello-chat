// The 5 December miss: “Switch audio headsets” was recognised, but no saved name matched the
// plural, so nothing ran. These cases send it through the actual listener callbacks, GateModel
// admission and durable receipts in the owned isolated profile. Every destination is absent,
// so each accepted command ends before dispatch; no output, input, Voice or window changes.
// Authored in the plural audit by Claude Opus 5.5; executed through the actual app by GPT-6.1 Sol.
import AppKit
import XCTest
@testable import HelloChat

#if DEBUG
@MainActor final class PluralDestinationIntegrationTests: XCTestCase {
    func testPluralSpeakerNameRunsOnceWithPluralsOn() async throws {
        try await withModel { model, output in
            let before = Set(try self.entries().map(\.id))
            XCTAssertTrue(self.frame(model, "Switch audio headsets", reset: true))
            await self.finishSpeaker(model)
            let fresh = try self.newEntries(before)
            XCTAssertEqual(fresh.count, 1, "The archived plural utterance is one Switch audio command")
            XCTAssertEqual(fresh.first?.action, HomeCommand.speakerOutput.id)
            XCTAssertEqual(fresh.first?.target, output.lowercased())
            XCTAssertEqual(fresh.first?.phase, .failedBeforeDispatch, "The fixture output is absent; never select a real output")
            XCTAssertTrue(self.frame(model, "Switch audio headsets."))
            await self.finishSpeaker(model)
            XCTAssertEqual(try self.newEntries(before).count, 1, "A revision of the same words is not a second command")
            XCTAssertEqual(model.speakerOutputSettings.destinations.first?.names, "Headset", "The derived plural is never saved")
        }
    }

    func testPluralSpeakerNameFollowsPluralsAlternateSpellingsAndNegation() async throws {
        for setting in ["pluralsOff", "alternateSpellingsOff", "negated"] {
            try await withModel { model, _ in
                if setting == "pluralsOff" { model.setCommandPlurals(false, command: .speakerOutput) }
                if setting == "alternateSpellingsOff" { model.similarPhrases = false }
                let before = Set(try self.entries().map(\.id))
                XCTAssertTrue(self.frame(model, setting == "negated" ? "Don't switch audio to headsets" : "Switch audio to headsets", reset: true))
                await self.finishSpeaker(model)
                let first = try self.newEntries(before)
                XCTAssertEqual(first.count, setting == "negated" ? 1 : 0, setting)
                if setting == "negated" {
                    XCTAssertEqual(first.first?.action, "speakerOutput")
                    XCTAssertEqual(first.first?.phase, .failedBeforeDispatch, "An accepted absent output still cannot select another device")
                }
                if setting == "pluralsOff" {
                    XCTAssertTrue(self.frame(model, "Switch audio to headset", reset: true))
                    await self.finishSpeaker(model)
                    XCTAssertEqual(try self.newEntries(before).count, 1, "The saved name still works with Plurals off")
                }
            }
        }
    }

    func testPluralMicrophoneNameRunsOnceAndFollowsItsOwnPlurals() async throws {
        for pluralsOn in [true, false] {
            try await withModel { model, _ in
                let command = try XCTUnwrap(HomeCommand.containing(.switchInputPhrase))
                if !pluralsOn { model.setCommandPlurals(false, command: command) }
                XCTAssertTrue(model.commandPlurals.isEnabled(.speakerOutput), "Switch input's choice leaves Switch audio's alone")
                let pair = try XCTUnwrap(model.switchInputNamedMicrophones.microphones.first)
                let before = Set(try self.entries().map(\.id))
                XCTAssertTrue(self.frame(model, "Switch input to headsets", reset: true))
                XCTAssertTrue(self.frame(model, "Switch input to headsets."))
                let fresh = try self.newEntries(before)
                XCTAssertEqual(fresh.count, pluralsOn ? 1 : 0)
                if pluralsOn {
                    XCTAssertEqual(fresh.first?.action, PhraseSlot.switchInputPhrase.rawValue)
                    XCTAssertEqual(fresh.first?.target.lowercased(), pair.id.uuidString.lowercased())
                    XCTAssertEqual(fresh.first?.phase, .failedBeforeDispatch, "The fixture microphone is absent")
                }
                XCTAssertEqual(model.switchInputNamedMicrophones.microphones.first?.names, ["Headset"], "The derived plural is never saved")
            }
        }
    }

    // Save through the real Home/Agent Control owner. Generated recognition forms yield
    // to a newly saved script, while literal built-in/device phrases retain their claims.
    // No script is executed. — GPT-6.1 Sol
    func testNewCustomCommandCanClaimOnlyGeneratedPlurals() async throws {
        try await withModel { model, _ in
            let file = CustomScriptPhrases.file, savedData = try? Data(contentsOf: file)
            defer {
                if let savedData { try? savedData.write(to: file) }
                else { try? FileManager.default.removeItem(at: file) }
                model.loadCustomScriptPhrases()
            }
            let stockSwitch = CustomScriptPhrases.Command(name: "Switch audio headsets", phrases: ["Switch audio headsets"],
                executable: "/usr/bin/true", arguments: [], workingDirectory: nil)
            XCTAssertThrowsError(try model.saveCustomCommand(stockSwitch, at: nil, replacing: try XCTUnwrap(model.customCommands)),
                "The explicit generic Switch app prefix already owns Switch; generated names must not weaken it")
            var speakers = model.speakerOutputSettings
            speakers.prefixes = "Route audio"
            XCTAssertTrue(model.saveSpeakerOutputSettings(speakers))
            for phrase in ["Route audio headsets", "Pause videos"] {
                let before = try XCTUnwrap(model.customCommands)
                let command = CustomScriptPhrases.Command(name: phrase, phrases: [phrase], executable: "/usr/bin/true",
                    arguments: [], workingDirectory: nil)
                XCTAssertNoThrow(try model.saveCustomCommand(command, at: nil, replacing: before), phrase)
                XCTAssertTrue(model.customCommands?.contains(command) == true, phrase)
                XCTAssertFalse(model.reservesCustomPhrase(phrase), "The saved script retains its generated-form ownership")
            }
            for phrase in ["Route audio headset", "Pause video", "Switch input headset"] {
                let before = try XCTUnwrap(model.customCommands)
                let command = CustomScriptPhrases.Command(name: phrase, phrases: [phrase], executable: "/usr/bin/true",
                    arguments: [], workingDirectory: nil)
                XCTAssertThrowsError(try model.saveCustomCommand(command, at: nil, replacing: before), phrase)
                XCTAssertEqual(model.customCommands, before, "A conflicting save never rewrites the file")
            }
        }
    }

    private func frame(_ model: GateModel, _ text: String, reset: Bool = false) -> Bool {
        let spans = PhraseMatcher.words(text).enumerated().map { (word: $0.element, start: 0.3 + Double($0.offset) * 0.3,
                                                                  end: 0.55 + Double($0.offset) * 0.3) }
        let capture = Diagnostics.now
        return model.commandFixtureFrame(text, reset: reset, timings: spans, capturedAt: capture,
                                         inputAudioTime: (spans.last?.end ?? 0) + 0.1, liveDeadline: capture + 2)
    }
    private func entries() throws -> [SpokenCommandJournal.Entry] {
        let file = AppPaths.support.appendingPathComponent("CommandReceipts/recent.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([SpokenCommandJournal.Entry].self, from: Data(contentsOf: file))
    }
    private func newEntries(_ old: Set<UUID>) throws -> [SpokenCommandJournal.Entry] {
        try entries().filter { !old.contains($0.id) }
    }
    private func finishSpeaker(_ model: GateModel) async {
        let deadline = Diagnostics.now + 2
        while model.switchingSpeakerOutput, Diagnostics.now < deadline {
            await Task.yield()
        }
        XCTAssertFalse(model.switchingSpeakerOutput, "Await only this fixture's finite unavailable-output result")
    }
    // PauseContinuationIntegrationTests' owned-profile fixture, with Plurals at their missing
    // (default-on) value and alternate spellings on, as in Ethan's settings. — Claude Opus 5.5
    private func withModel(_ body: (GateModel, String) async throws -> Void) async throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Needs the owned isolated app profile") }
        let defaults = UserDefaults.standard
        let keys = [CommandTimingSettings.enabledPreferenceKey, CommandTimingSettings.preferenceKey, SpeakerOutputSettings.defaultsKey, SwitchInputNamedMicrophones.defaultsKey, CommandAvailability.preferenceKey,
                    CommandPlurals.preferenceKey, "soundEffects", "bringHomeForward", "similarPhrases"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        defaults.removeObject(forKey: CommandAvailability.preferenceKey)
        defaults.removeObject(forKey: CommandPlurals.preferenceKey)
        // These parser/rollover witnesses explicitly select the supported literal mode.
        defaults.set(false, forKey: CommandTimingSettings.enabledPreferenceKey)
        defaults.removeObject(forKey: CommandTimingSettings.preferenceKey)
        defaults.set(false, forKey: "soundEffects")
        let voice = NativeVoice(transport: .init(snapshot: {
            VoiceSnapshot(pid: nil, inputRunning: false, recorderRunning: false, microphone: nil, accessibilityAllowed: true)
        },
            send: { _, _ in XCTFail("No Voice shortcut"); throw CancellationError() },
            activate: { _ in XCTFail("No activation"); throw CancellationError() },
            requestEnd: { XCTFail("No End"); throw CancellationError() },
            startSession: { .interactive }, audioTargetPID: { nil }, physicalInput: { [0] }))
        // The input owner rechecks this independent guard. Supplying a fake DesktopCommands
        // session does not replace GateModel's desktop reader. — GPT-6.1 Sol
        var owners = GateModelOwners()
        owners.desktopState = { .interactive }
        let model = GateModel(enableSpotifyControl: false, voice: voice, owners: owners)
        model.bringHomeForward = false; model.openHome = { XCTFail("No window action") }
        model.similarPhrases = true
        XCTAssertTrue(model.commandPlurals.isEnabled(.speakerOutput), "A missing Plurals choice is on")
        var desktop = DesktopCommands.Environment()
        desktop.session = { .interactive }; desktop.running = { [] }
        desktop.isFrontmost = { _ in false }; desktop.reveal = { _ in false }
        desktop.activate = { _ in XCTFail("No activation"); return false }
        desktop.open = { _ in XCTFail("No app launch"); return false }
        model.desktopCommands = DesktopCommands(environment: desktop)
        let output = "HChat unavailable fixture " + UUID().uuidString
        XCTAssertFalse(SpeakerOutput.helperInstalled, "No real helper exists in this private profile")
        XCTAssertFalse(SpeakerOutput.available().contains(output))
        var speaker = SpeakerOutputSettings()
        speaker.destinations = [.init(names: "Headset", output: output)]
        XCTAssertTrue(model.saveSpeakerOutputSettings(speaker))
        let uid = "hchat-absent-fixture-" + UUID().uuidString
        XCTAssertFalse(MicrophoneInputs.available().contains { $0.uid == uid })
        model.switchInputNamedMicrophones = .init(microphones: [.init(names: ["Headset"], uid: uid, deviceName: "Absent fixture")])
        do { try await body(model, output) }
        catch { await model.notificationReplies.shutdown(); throw error }
        await model.notificationReplies.shutdown()
    }
}
#endif

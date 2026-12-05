// Exercise the actual listener reset, GateModel admission and durable receipts in an owned
// test profile. All destinations are deliberately absent; no audio, route, Voice or window
// change is permitted. Run through the existing app integration fixture. — GPT-6.1 Sol
import AppKit
import XCTest
@testable import HelloChat

#if DEBUG
@MainActor final class PauseContinuationIntegrationTests: XCTestCase {
    // Exercise the real listener → GateModel → receipt path with Spotify writes
    // disabled by withModel. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    func testSpotifyPrefixSurvivesOnlyContinuousRolloverOnce() async throws {
        for continuous in [false, true] {
            try await withModel { model in
                let before = Set(try self.entries().map(\.id)), now = Diagnostics.now
                XCTAssertTrue(model.commandFixtureFrame("Spotify", reset: true,
                    timings: [(word: "spotify", start: 2.3, end: 2.6)],
                    capturedAt: now - 1.2, inputAudioTime: 2.7, liveDeadline: now + 2))
                XCTAssertTrue(model.commandFixtureBoundary(pause: nil, capturedAt: now - 1.2,
                    inputAudioTime: 2.7, continuousRollover: continuous))
                let text = "Volume plus ten"
                let spans: [(word: String, start: Double, end: Double)] = [
                    ("volume", 1, 1.2), ("plus", 1.3, 1.5), ("ten", 1.6, 1.8)]
                XCTAssertTrue(model.commandFixtureFrame(text, timings: spans,
                    capturedAt: now, inputAudioTime: 1.9, liveDeadline: now + 2))
                let fresh = try self.newEntries(before)
                XCTAssertEqual(fresh.count, continuous ? 1 : 0)
                if continuous {
                    XCTAssertEqual(fresh.first?.action, PhraseSlot.spotifyVolumePhrase.rawValue)
                    XCTAssertEqual(fresh.first?.target, "relative:10")
                    XCTAssertEqual(fresh.first?.phase, .failedBeforeDispatch, "Spotify control is deliberately disabled")
                }
                XCTAssertEqual(model.transcript, text, "Keep the actual transcript fragment unchanged")
                XCTAssertTrue(model.commandFixtureFrame(text + ".", timings: spans,
                    capturedAt: now, inputAudioTime: 1.9, liveDeadline: now + 2))
                XCTAssertEqual(try self.newEntries(before).count, continuous ? 1 : 0)
            }
        }
    }
    func testSplitSpeakerUsesActualBoundaryAndFreshFragmentReceiptOnce() async throws {
        try await withModel { model in
            let before = Set(try self.entries().map(\.id))
            let now = Diagnostics.now
            XCTAssertTrue(model.commandFixtureFrame("Switch audio", reset: true,
                timings: self.prefixSpans("Switch audio"), capturedAt: now - 2.5,
                inputAudioTime: 3, liveDeadline: now + 2))
            XCTAssertTrue(try self.newEntries(before).isEmpty)
            XCTAssertTrue(model.commandFixtureBoundary(pause: 2, capturedAt: now - 0.1, inputAudioTime: 5.4))
            let capture = Diagnostics.now
            XCTAssertTrue(model.commandFixtureFrame("Computer", timings: [(word: "computer", start: 1.3, end: 1.5)],
                capturedAt: capture, inputAudioTime: 1.6, liveDeadline: capture + 2))
            await self.finishSpeaker(model)
            let fresh = try self.newEntries(before)
            XCTAssertEqual(fresh.count, 1)
            let receipt = try XCTUnwrap(fresh.first)
            XCTAssertEqual(receipt.action, "speakerOutput")
            XCTAssertEqual(receipt.phase, .failedBeforeDispatch, "The fixture output is absent; never select a real output")
            let expected = SpeechFrameFreshness.spokenAt(capturedAt: capture, hostNow: Diagnostics.now,
                wallNow: Date().timeIntervalSince1970, modelAge: 0.1)
            XCTAssertEqual(receipt.at, expected, accuracy: 0.05, "Receipt belongs to Computer, not the old prefix")
            XCTAssertEqual(model.transcript, "Computer", "The display/archive keeps the actual new context")
            XCTAssertTrue(model.commandFixtureFrame("Computer.", timings: [(word: "computer", start: 1.3, end: 1.5)],
                capturedAt: capture, inputAudioTime: 1.6, liveDeadline: capture + 2))
            XCTAssertEqual(try self.newEntries(before).count, 1)
        }
    }

    func testNamedInputUsesActualBoundaryWithoutWritingAnUnavailableDevice() async throws {
        try await withModel { model in
            let before = Set(try self.entries().map(\.id)), now = Diagnostics.now
            let pair = try XCTUnwrap(model.switchInputNamedMicrophones.microphones.first)
            XCTAssertTrue(model.commandFixtureFrame("Switch input to", reset: true,
                timings: self.prefixSpans("Switch input to"), capturedAt: now - 2.5,
                inputAudioTime: 3.4, liveDeadline: now + 2))
            XCTAssertTrue(model.commandFixtureBoundary(pause: 2, capturedAt: now - 0.1, inputAudioTime: 5.8))
            let capture = Diagnostics.now
            XCTAssertTrue(model.commandFixtureFrame("Scarlett", timings: [(word: "scarlett", start: 1.3, end: 1.5)],
                capturedAt: capture, inputAudioTime: 1.6, liveDeadline: capture + 2))
            let fresh = try self.newEntries(before)
            XCTAssertEqual(fresh.count, 1)
            XCTAssertEqual(fresh.first?.action, PhraseSlot.switchInputPhrase.rawValue)
            XCTAssertEqual(fresh.first?.target.lowercased(), pair.id.uuidString.lowercased())
            XCTAssertEqual(fresh.first?.phase, .failedBeforeDispatch)
            XCTAssertTrue(model.commandFixtureFrame("Scarlett.", timings: [(word: "scarlett", start: 1.3, end: 1.5)],
                capturedAt: capture, inputAudioTime: 1.6, liveDeadline: capture + 2))
            XCTAssertEqual(try self.newEntries(before).count, 1)
        }
    }

    func testRealResetReplyResetAndDisabledSettingsDiscardThePrefix() async throws {
        for boundary in ["discontinuity", "reply", "disabled"] {
            try await withModel { model in
                let before = Set(try self.entries().map(\.id)), now = Diagnostics.now
                XCTAssertTrue(model.commandFixtureFrame("Switch audio", reset: true,
                    timings: self.prefixSpans("Switch audio"), capturedAt: now - 2.5,
                    inputAudioTime: 3, liveDeadline: now + 2))
                XCTAssertTrue(model.commandFixtureBoundary(pause: boundary == "discontinuity" ? nil : 2,
                    capturedAt: now - 0.1, inputAudioTime: 5.4))
                if boundary == "reply" { model.notificationReplies.resetRecognition?() }
                if boundary == "disabled" { model.setCommandEnabled(false, command: .speakerOutput) }
                XCTAssertTrue(model.commandFixtureFrame("Computer", timings: [(word: "computer", start: 1.3, end: 1.5)],
                    capturedAt: Diagnostics.now, inputAudioTime: 1.6, liveDeadline: Diagnostics.now + 2))
                await self.finishSpeaker(model)
                XCTAssertTrue(try self.newEntries(before).isEmpty, boundary)
            }
        }
    }

    private func prefixSpans(_ text: String) -> [(word: String, start: Double, end: Double)] {
        PhraseMatcher.words(text).enumerated().map { (word: $0.element, start: 2.3 + Double($0.offset) * 0.36,
                                                     end: 2.6 + Double($0.offset) * 0.36) }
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
    private func withModel(_ body: (GateModel) async throws -> Void) async throws {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Needs the owned isolated app profile") }
        let defaults = UserDefaults.standard
        let keys = [SpeakerOutputSettings.defaultsKey, SwitchInputNamedMicrophones.defaultsKey,
                    CommandAvailability.preferenceKey, "soundEffects", "bringHomeForward", "similarPhrases"]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        defaults.removeObject(forKey: CommandAvailability.preferenceKey)
        defaults.set(false, forKey: "soundEffects")
        let voice = NativeVoice(transport: .init(snapshot: {
            VoiceSnapshot(pid: nil, inputRunning: false, recorderRunning: false, microphone: nil, accessibilityAllowed: true)
        },
            send: { _, _ in XCTFail("No Voice shortcut"); throw CancellationError() },
            activate: { _ in XCTFail("No activation"); throw CancellationError() },
            requestEnd: { XCTFail("No End"); throw CancellationError() },
            startSession: { .interactive }, audioTargetPID: { nil }, physicalInput: { [0] }))
        let model = GateModel(enableSpotifyControl: false, voice: voice)
        model.bringHomeForward = false; model.openHome = { XCTFail("No window action") }
        model.similarPhrases = false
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
        speaker.destinations = [.init(names: "Computer", output: output)]
        XCTAssertTrue(model.saveSpeakerOutputSettings(speaker))
        let uid = "hchat-absent-fixture-" + UUID().uuidString
        XCTAssertFalse(MicrophoneInputs.available().contains { $0.uid == uid })
        model.switchInputNamedMicrophones = .init(microphones: [.init(names: ["Scarlett", "Scarlet"], uid: uid, deviceName: "Absent fixture")])
        do { try await body(model) }
        catch { await model.notificationReplies.shutdown(); throw error }
        await model.notificationReplies.shutdown()
    }
}
#endif

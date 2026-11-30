// Feed the actual SpeechListener callbacks through GateModel's admission, durable receipt,
// injected event sender and injected cue player. No microphone, window or native input. — GPT-6.1 Sol
import AppKit
import XCTest
@testable import HelloChat

#if DEBUG

@MainActor final class CommandAdmissionIntegrationTests: XCTestCase {
    private final class Player: FeedbackPlayback {
        var currentTime = 0.0
        var volume: Float = 0
        var duration = 0.2
        let played: () -> Void
        init(_ played: @escaping () -> Void) { self.played = played }
        func play() -> Bool { played(); return true }
        func stop() {}
    }
    private final class Effects {
        var buttons: [Int64] = []
        var cues: [String] = []
        var mediaPairs = 0
        var allowTarget = true
    }
    private func model(_ effects: Effects) throws -> GateModel {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Needs isolated app profile") }
        UserDefaults.standard.set(true, forKey: "soundEffects")
        UserDefaults.standard.set(0.4, forKey: "soundEffectsVolume")
        UserDefaults.standard.removeObject(forKey: "disabledCommands")
        let feedback = FeedbackSounds(locate: { URL(fileURLWithPath: "/fixture/" + $0.rawValue) },
            createPlayer: { url in Player { effects.cues.append(url.lastPathComponent) } }, record: { _, _, _ in })
        let model = GateModel(enableSpotifyControl: false, feedback: feedback)
        model.bringHomeForward = false
        let pid = try XCTUnwrap(NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let target = AppCandidate(id: "fixture.active", names: ["Fixture"], url: nil, pid: pid)
        var environment = DesktopCommands.Environment()
        environment.session = { .interactive }; environment.running = { [target] }; environment.isFrontmost = { _ in true }
        environment.reveal = { _ in effects.allowTarget }
        environment.activate = { _ in XCTFail("No activation"); return false }
        environment.open = { _ in XCTFail("No launch"); return false }
        environment.mediaNextTrack = MediaPlayPauseShortcut(session: { .interactive }, accessibilityTrusted: { true },
            makeEvents: MediaPlayPauseShortcut.nextTrackEvents, post: { _ in effects.mediaPairs += 1 })
        environment.mediaPlayPause = MediaPlayPauseShortcut(session: { .interactive }, accessibilityTrusted: { true },
            post: { _ in effects.mediaPairs += 1 })
        model.desktopCommands = DesktopCommands(environment: environment)
        model.historyNavigation.session = { .interactive }; model.historyNavigation.trusted = { true }
        model.historyNavigation.frontmost = { pid }
        model.historyNavigation.post = { pair, _ in effects.buttons.append(pair[0].getIntegerValueField(.mouseEventButtonNumber)) }
        return model
    }
    func testArchivedPrefixTraversesSpeechReceiptMouseAndCueOncePerOccurrence() async throws {
        for timed in [false, true] {
            let effects = Effects(), model = try model(effects)
            for (index, text) in ["Go back,", "Go back, go forth,", "Go back, go forth, go forward."].enumerated() {
                let spans = timed ? PhraseMatcher.words(text).enumerated().map { (word: $0.element, start: Double($0.offset) * 0.1, end: Double($0.offset) * 0.1 + 0.08) } : []
                XCTAssertTrue(model.commandFixtureFrame(text, reset: index == 0, timings: spans))
                XCTAssertEqual(effects.buttons.count, index + 1)
                XCTAssertEqual(effects.cues.count, index + 1)
                XCTAssertTrue(model.lastCommandMessage?.contains(index == 0 ? "Back" : "Forward") == true)
                XCTAssertTrue(model.lastCommandMessage?.contains("Sent") == true)
                XCTAssertTrue(model.commandFixtureFrame(text, timings: spans))
                XCTAssertEqual(effects.buttons.count, index + 1, "Repeated callback cannot replay an occurrence")
            }
            XCTAssertEqual(effects.buttons, [3, 4, 4]); XCTAssertEqual(effects.cues, ["Back", "Forward", "Forward"])
            await model.notificationReplies.shutdown()
        }
    }
    func testCoalescedCommandsAndBlockedOrMentionedRequestsKeepTheirGuards() async throws {
        let effects = Effects(), model = try model(effects)
        XCTAssertTrue(model.commandFixtureFrame("Go back, go forth, go forward.", reset: true))
        XCTAssertEqual(effects.buttons, [3, 4, 4]); XCTAssertEqual(effects.cues, ["Back", "Forward", "Forward"])
        for text in ["I said go back, go forward", "don't go back, go forward", "Go back with the plan, go forward"] {
            XCTAssertTrue(model.commandFixtureFrame(text, reset: true))
            XCTAssertEqual(effects.buttons.count, 3); XCTAssertEqual(effects.cues.count, 3)
        }
        effects.allowTarget = false
        XCTAssertTrue(model.commandFixtureFrame("Go forward", reset: true))
        XCTAssertEqual(effects.buttons.count, 3); XCTAssertEqual(effects.cues.count, 3)
        XCTAssertFalse(model.lastCommandMessage?.contains("Sent") == true)
        effects.allowTarget = true
        UserDefaults.standard.set(false, forKey: "soundEffects")
        XCTAssertTrue(model.commandFixtureFrame("Go forward", reset: true))
        XCTAssertEqual(effects.buttons.count, 4); XCTAssertEqual(effects.cues.count, 3, "Saved sound-off is preserved")
        XCTAssertTrue(model.commandFixtureFrame("Go back", reset: true, enabled: false))
        XCTAssertEqual(effects.buttons.count, 4, "Listening-off cannot dispatch")
        await model.notificationReplies.shutdown()
    }
    func testCoalescedNextTrackAndMusicUseAllActualCallerOccurrences() async throws {
        let effects = Effects(), model = try model(effects)
        XCTAssertTrue(model.commandFixtureFrame("Next track. Next track.", reset: true))
        XCTAssertEqual(effects.mediaPairs, 2); XCTAssertEqual(effects.cues, ["NextTrack", "NextTrack"])
        XCTAssertTrue(model.commandFixtureFrame("Next track. Next track."))
        XCTAssertEqual(effects.mediaPairs, 2)
        XCTAssertTrue(model.commandFixtureFrame("Pause music. Play music.", reset: true))
        XCTAssertEqual(effects.mediaPairs, 4); XCTAssertEqual(effects.cues.suffix(2), ["MusicPause", "MusicPlay"])
        await model.notificationReplies.shutdown()
    }
    func testForwardRepeatKeepsOneCueAndDisabledCommandsStaySilent() async throws {
        let effects = Effects(), model = try model(effects)
        XCTAssertTrue(model.commandFixtureFrame("Go forward two times", reset: true))
        for _ in 0..<200 where effects.buttons.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(effects.buttons, [4, 4]); XCTAssertEqual(effects.cues, ["Forward"])
        model.setCommandEnabled(false, command: try XCTUnwrap(HomeCommand.containing(.forwardPhrase)))
        XCTAssertTrue(model.commandFixtureFrame("Go forward", reset: true))
        XCTAssertEqual(effects.buttons, [4, 4]); XCTAssertEqual(effects.cues, ["Forward"])
        model.setCommandEnabled(true, command: try XCTUnwrap(HomeCommand.containing(.forwardPhrase)))
        await model.notificationReplies.shutdown()
    }
    func testConfiguredPriorCommandCannotPoisonLaterHesitation() async throws {
        let effects = Effects(), model = try model(effects)
        let original = model.nextTrackPhrase
        defer { model.nextTrackPhrase = original }
        model.nextTrackPhrase = "Say next"
        XCTAssertTrue(model.commandFixtureFrame("Say next, um go forward", reset: true))
        XCTAssertEqual(effects.mediaPairs, 1); XCTAssertEqual(effects.buttons, [4])
        XCTAssertEqual(effects.cues, ["NextTrack", "Forward"])
        XCTAssertTrue(model.commandFixtureFrame("I said um go forward", reset: true))
        XCTAssertEqual(effects.buttons, [4]); XCTAssertEqual(effects.cues, ["NextTrack", "Forward"])
        await model.notificationReplies.shutdown()
    }
}
#endif

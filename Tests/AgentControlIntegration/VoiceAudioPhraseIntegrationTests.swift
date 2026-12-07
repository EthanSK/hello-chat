// Actual timed speech → highlighting → audio handler → receipt/Last Command with an
// injected key transport. No microphone, native keys, call, routing or playback. — GPT-6.1 Sol
import Foundation
import XCTest
@testable import HelloChat

#if DEBUG
@MainActor final class VoiceAudioPhraseIntegrationTests: XCTestCase {
    private final class Sends { var commands: [String] = [] }

    private func fixture() throws -> (GateModel, Sends) {
        guard let home = ProcessInfo.processInfo.environment["HCHAT_CONTROL_FIXTURE_HOME"],
              home == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: home + "/control-fixture-owner") else { throw XCTSkip("Needs the owned isolated profile") }
        let sends = Sends()
        let voice = NativeVoice(transport: .init(snapshot: {
            XCTFail("Explicit audio retains the no-read shortcut policy")
            return VoiceSnapshot(pid: 123, inputRunning: false, recorderRunning: false, microphone: nil, accessibilityAllowed: true)
        }, send: { command, pid in
            XCTAssertEqual(pid, 123)
            sends.commands.append(command)
        }, activate: { _ in XCTFail("No activation") }, requestEnd: { XCTFail("No End"); return nil },
            launch: { XCTFail("No launch") }, startSession: { .interactive },
            wait: { _ in XCTFail("No confirmation wait") }, audioTargetPID: { 123 }, physicalInput: { [0] }))
        let model = GateModel(enableSpotifyControl: false, voice: voice)
        model.soundEffects = false
        model.bringHomeForward = false
        model.openHome = { XCTFail("No window action") }
        return (model, sends)
    }

    private func frame(_ model: GateModel, _ text: String, reset: Bool = true, stale: Bool = false) -> Bool {
        let words = PhraseMatcher.words(text)
        let timings = words.enumerated().map { (word: $0.element, start: 0.1 + Double($0.offset) * 0.2,
                                               end: 0.25 + Double($0.offset) * 0.2) }
        let now = Diagnostics.now
        return model.commandFixtureFrame(text, reset: reset, timings: timings, finalized: true,
            capturedAt: stale ? now - 3 : now, inputAudioTime: (timings.last?.end ?? 0) + 0.1,
            liveDeadline: stale ? now - 1 : now + 2)
    }

    private func entries() throws -> [SpokenCommandJournal.Entry] {
        let file = AppPaths.support.appendingPathComponent("CommandReceipts/recent.json")
        return FileManager.default.fileExists(atPath: file.path)
            ? try JSONDecoder().decode([SpokenCommandJournal.Entry].self, from: Data(contentsOf: file)) : []
    }

    private func finish(_ model: GateModel) async {
        let limit = Diagnostics.now + 3
        while model.busy && Diagnostics.now < limit { await Task.yield() }
        XCTAssertFalse(model.busy, "The injected dispatch must finish")
    }

    func testEveryConfiguredVoiceAudioPhraseAndSpellingHasOneRealHandlerAndStatus() async throws {
        let (model, sends) = try fixture()
        var checked = 0
        for action in VoiceAudioAction.allCases {
            for slot in action.slots {
                let rows = model.phraseConfiguration.phrases(for: slot)
                for phrase in rows {
                    var seen = Set<String>()
                    let forms = ([phrase] + (model.phraseDictionaries[slot.spellingKey(for: phrase)] ?? slot.stockSpellings(for: phrase)))
                        .filter { seen.insert(PhraseList.key($0)).inserted }
                    for text in forms {
                        let before = Set(try entries().map(\.id)), count = sends.commands.count
                        let patterns = model.patterns(for: slot)
                        XCTAssertTrue(PhraseHighlights.runs(in: text, phrase: "", similar: true, patterns: patterns).contains { $0.kind != nil }, text)
                        XCTAssertTrue(frame(model, text))
                        await finish(model)
                        XCTAssertEqual(sends.commands.count, count + 1, text)
                        XCTAssertEqual(sends.commands.last, action.controlsSpeakers ? VoiceBridge.outputMuteCommand : VoiceBridge.muteCommand, text)
                        let fresh = try entries().filter { !before.contains($0.id) }
                        XCTAssertEqual(fresh.count, 1, text)
                        XCTAssertEqual(fresh.first?.action, action.rawValue, text)
                        XCTAssertEqual(fresh.first?.phase, .submitted, text)
                        XCTAssertEqual(model.lastCommandMessage, action.slots[0].settingsTitle + " · Sent", text)
                        XCTAssertTrue(frame(model, text + ".", reset: false))
                        await finish(model)
                        XCTAssertEqual(sends.commands.count, count + 1, "A revised highlight never sends a duplicate")
                        checked += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 100, "Execute the full configured audio spelling surface")
        print("Actual highlighted Voice audio forms checked: \(checked); no native keys/audio/calls")
        await model.notificationReplies.shutdown()
    }

    func testTimedUnmuteMultiCommandStaleAndMentionStatus() async throws {
        let (model, sends) = try fixture()
        XCTAssertTrue(frame(model, "Unmute speaker then mute mic"))
        await finish(model)
        XCTAssertEqual(sends.commands, [VoiceBridge.outputMuteCommand, VoiceBridge.muteCommand])
        XCTAssertEqual(model.lastCommandMessage, PhraseSlot.mutePhrase.settingsTitle + " · Sent")
        let previous = model.lastCommandMessage, count = sends.commands.count
        for text in ["I said unmute speaker", "Don't unmute speaker", "Unmute the TV"] {
            XCTAssertTrue(frame(model, text))
            await finish(model)
            XCTAssertEqual(sends.commands.count, count, text)
            XCTAssertEqual(model.lastCommandMessage, previous, "Discussion cannot invent a command result")
        }
        let before = Set(try entries().map(\.id))
        XCTAssertTrue(frame(model, "Unmute speaker", stale: true))
        await finish(model)
        XCTAssertEqual(sends.commands.count, count)
        XCTAssertEqual(try entries().filter { !before.contains($0.id) }.map(\.phase), [.failedBeforeDispatch])
        XCTAssertEqual(model.lastCommandMessage, previous, "Expiry before transfer cannot replace the last attempt")
        await model.notificationReplies.shutdown()
    }
}
#endif

// Actual timed speech → highlighting → audio handler → receipt/Last Command with an
// injected key transport. No microphone, native keys, call, routing or playback. — GPT-6.1 Sol
import Foundation
import XCTest
@testable import HelloChat

#if DEBUG
@MainActor final class VoiceAudioPhraseIntegrationTests: CommandFixtureTestCase {
    private final class Sends {
        var commands: [String] = []
        var expectedTasks = 0
        var manualLookups = 0
    }
    private var journal: URL?
    private func fixture(_ id: String) throws -> (GateModel, Sends) {
        let sends = Sends()
        let (model, file) = try makeSingleChannelFixture(id, expectedTasks: { sends.expectedTasks }, manualLookups: { sends.manualLookups },
                                                        post: { sends.commands.append($0) })
        journal = file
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
        let file = try XCTUnwrap(journal)
        return FileManager.default.fileExists(atPath: file.path)
            ? try JSONDecoder().decode([SpokenCommandJournal.Entry].self, from: Data(contentsOf: file)) : []
    }

    private func finish(_ model: GateModel) async {
        let limit = Diagnostics.now + 3
        while model.busy && Diagnostics.now < limit { await Task.yield() }
        XCTAssertFalse(model.busy, "The injected dispatch must finish")
    }

    func testSyntheticRestartsStayInsideTheArmedSingleChannelBoundary() async throws {
        let (model, sends) = try fixture("single-channel-capture-refusal")
        let isolation = try XCTUnwrap(model.commandFixtureArmedBoundary)
        XCTAssertTrue(isolation.armedAtConstruction)
        XCTAssertTrue(frame(model, "inert fixture"))
        let before = isolation.refusedCaptureStarts
        XCTAssertTrue(model.commandFixtureAttemptRestarts())
        XCTAssertGreaterThanOrEqual(isolation.refusedCaptureStarts - before, 3)
        XCTAssertEqual(model.commandFixtureListenerStarts, 0)
        XCTAssertTrue(sends.commands.isEmpty)
    }

    func testEveryConfiguredVoiceAudioPhraseAndSpellingHasOneRealHandlerAndStatus() async throws {
        let (model, sends) = try fixture("single-channel-all-forms")
        var checked = 0
        // Since 8 December 2026 spoken “Mute mic”/“Unmute mic” are directional and owned by the
        // reading owner (CommandRegressionIntegrationTests.testSpokenMicSetsOnlyTheMicrophone...).
        // This raw owner refuses them, so only the two speaker-only toggles remain raw here.
        // — Claude Opus 5.5
        let execution = CommandFixtureExecution.singleChannelOwner(post: { _ in })
        for action in VoiceAudioAction.allCases {
            XCTAssertEqual(execution.ownsVoiceAudio(action.rawValue), action.controlsSpeakers)
        }
        for action in VoiceAudioAction.allCases where action.controlsSpeakers {
            // The older per-row defaults repeated some forms across rows of this same action.
            // Verify their complete union is still reachable, then check each actual owner.
            var previousForms = Set<String>()
            var currentForms = Set<String>()
            for slot in action.slots {
                let rows = model.phraseConfiguration.phrases(for: slot)
                for phrase in rows {
                    var seen = Set<String>()
                    let saved = model.phraseDictionaries[slot.spellingKey(for: phrase)]
                    previousForms.formUnion(([phrase] + (saved ?? slot.stockSpellings(for: phrase))).map(PhraseList.key))
                    let forms = ([phrase] + (saved ?? slot.stockSpellings(for: phrase, in: model.phraseConfiguration)))
                        .filter { seen.insert(PhraseList.key($0)).inserted }
                    for text in forms {
                        currentForms.insert(PhraseList.key(text))
                        let before = Set(try entries().map(\.id)), count = sends.commands.count
                        let patterns = model.patterns(for: slot)
                        XCTAssertTrue(PhraseHighlights.runs(in: text, phrase: "", similar: true, patterns: patterns).contains { $0.kind != nil }, text)
                        XCTAssertTrue(frame(model, text))
                        await finish(model)
                        XCTAssertEqual(sends.commands.count, count + 1, text)
                        XCTAssertEqual(sends.commands.last, VoiceBridge.outputMuteCommand, text)
                        let fresh = try entries().filter { !before.contains($0.id) }
                        XCTAssertEqual(fresh.count, 1, text)
                        XCTAssertEqual(fresh.first?.action, action.rawValue, text)
                        XCTAssertEqual(fresh.first?.phase, .submitted, text)
                        XCTAssertEqual(model.lastCommandMessage, action.slots[0].settingsTitle + " · Sent", text)
                        XCTAssertTrue(frame(model, text + ".", reset: false))
                        await finish(model)
                        XCTAssertEqual(sends.commands.count, count + 1, "A revised highlight never sends a duplicate")
                        sends.expectedTasks += 1
                        checked += 1
                    }
                }
            }
            XCTAssertEqual(currentForms, previousForms, "A stock spelling cleanup cannot remove a spoken command")
        }
        XCTAssertGreaterThan(checked, 100, "Execute the full configured audio spelling surface")
        print("Actual highlighted Voice audio forms checked: \(checked); no native keys/audio/calls")
    }

    // Fable audit row 18: manual shortcuts, App Shortcuts and Agent Control shortcut.* keep the
    // raw toggle and “Sent” after spoken mic became directional (8 December 2026). Each call
    // posts exactly one raw mic key through the same guarded transport. — Claude Opus 5.5
    func testManualMicShortcutsStayOneRawToggle() async throws {
        let (model, sends) = try fixture("single-channel-manual-mic")
        for action in [HChatShortcutAction.muteMicrophone, .unmuteMicrophone] {
            let count = sends.commands.count
            let message = try await model.performShortcut(action, playFeedback: false)
            sends.manualLookups += 1
            XCTAssertEqual(message, VoiceAudioAction.muteMicrophone.shortcutSentMessage)
            XCTAssertEqual(Array(sends.commands.dropFirst(count)), [VoiceBridge.muteCommand], action.rawValue)
        }
    }

    func testTimedUnmuteMultiCommandLiteralAndStaleStatus() async throws {
        let (model, sends) = try fixture("single-channel-chain")
        // The second step was “mute mic” until 8 December 2026; spoken mic is now directional and
        // leaves this raw owner, so the chain uses the other raw speaker toggle. — Claude Opus 5.5
        XCTAssertTrue(frame(model, "Unmute speaker then Silence Voice"))
        await finish(model)
        XCTAssertEqual(sends.commands, [VoiceBridge.outputMuteCommand, VoiceBridge.outputMuteCommand])
        XCTAssertEqual(model.lastCommandMessage, PhraseSlot.silentPhrase.settingsTitle + " · Sent")
        sends.expectedTasks += 1 // The two steps share one Voice task. — GPT-6.2 Astra
        let initial = sends.commands.count
        // Unmute itself is also a configured speaker alias. These are literal commands,
        // including the complete bare alias before 'the TV', not TV-targeted actions.
        // Source: PhraseList's codexVoiceSpeakerRestorePhrases20261124 migration. — GPT-6.1 Sol
        for (index, text) in ["I said unmute speaker", "Don't unmute speaker", "Unmute the TV"].enumerated() {
            XCTAssertTrue(frame(model, text))
            await finish(model)
            sends.expectedTasks += 1
            XCTAssertEqual(sends.commands.count, initial + index + 1, text)
            XCTAssertEqual(sends.commands.last, VoiceBridge.outputMuteCommand)
            XCTAssertEqual(model.lastCommandMessage, PhraseSlot.unsilencePhrase.settingsTitle + " · Sent")
            XCTAssertTrue(frame(model, text + ".", reset: false))
            await finish(model)
            XCTAssertEqual(sends.commands.count, initial + index + 1, "The same audio never toggles twice")
        }
        let previous = model.lastCommandMessage, count = sends.commands.count
        XCTAssertTrue(frame(model, "The television is audible"))
        await finish(model)
        XCTAssertEqual(sends.commands.count, count, "Genuinely nonmatching text stays inert")
        XCTAssertEqual(model.lastCommandMessage, previous)
        let before = Set(try entries().map(\.id))
        XCTAssertTrue(frame(model, "Unmute speaker", stale: true))
        await finish(model)
        XCTAssertEqual(sends.commands.count, count)
        XCTAssertEqual(try entries().filter { !before.contains($0.id) }.map(\.phase), [.failedBeforeDispatch])
        XCTAssertTrue(model.lastCommandMessage?.hasSuffix("but didn’t run because it came too late.") == true,
                      "A deliberate expiry gives the reason without another shortcut or cue")
    }
}
#endif

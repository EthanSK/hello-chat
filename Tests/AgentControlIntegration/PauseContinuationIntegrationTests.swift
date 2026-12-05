// Exercise the actual listener reset, GateModel admission and durable receipts in an owned
// test profile. All destinations are deliberately absent; no audio, route, Voice or window
// change is permitted. Run through the existing app integration fixture. — GPT-6.1 Sol
import AppKit
import XCTest
import FluidAudio
@testable import HelloChat

#if DEBUG
@MainActor final class PauseContinuationIntegrationTests: XCTestCase {
    // Exercise the real listener → GateModel → receipt path with an injected
    // unavailable player, never real Spotify. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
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
                if continuous {
                    let deadline = Diagnostics.now + 2
                    while try self.newEntries(before).first?.phase != .failedBeforeDispatch, Diagnostics.now < deadline {
                        await Task.yield()
                    }
                }
                let fresh = try self.newEntries(before)
                XCTAssertEqual(fresh.count, continuous ? 1 : 0)
                if continuous {
                    XCTAssertEqual(fresh.first?.action, PhraseSlot.spotifyVolumePhrase.rawValue)
                    XCTAssertEqual(fresh.first?.target, "relative:10")
                    XCTAssertEqual(fresh.first?.phase, .failedBeforeDispatch, "The injected player is unavailable")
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

    // Exercise every spoken Home slot using the real listener callbacks, detection,
    // reservation and repeat scheduler. The owned fixture takes each scheduled step
    // before native app, audio, Voice, media or input effects can run.
    func testEveryHomeCommandAcrossInternalLineAndModelBoundaries() async throws {
        try await withModel { model in
            var actions: [String] = []
            XCTAssertTrue(model.recordCommandFixtureDispatch { action, _, _ in actions.append(action) })
            var desktop = DesktopCommands.Environment()
            desktop.session = { .interactive }
            desktop.running = { [AppCandidate(id: "fixture.editor", names: ["Fixture Editor"], url: nil, pid: 123)] }
            desktop.installed = { [] }
            desktop.activate = { _ in XCTFail("No activation"); return false }
            desktop.open = { _ in XCTFail("No launch"); return false }
            model.desktopCommands = DesktopCommands(environment: desktop)
            let slots = HomeCommand.all.flatMap(\.slots)
            XCTAssertEqual(Set(slots), Set(PhraseSlot.allCases.filter { !$0.isRetiredWindowPreset }))
            var utterances = slots.map { slot -> (String, String) in
                var text = slot.defaultText, action = slot.rawValue
                if let audio = VoiceAudioAction.allCases.first(where: { $0.slots.contains(slot) }) { action = audio.rawValue }
                switch slot {
                case .switchAppPhrase, .openAppPhrase: text += " Fixture Editor"; action = "app"
                case .spotifyVolumePhrase, .outputVolumePhrase, .youtubeVolumePhrase: text += " plus ten"
                case .setSpeedPhrase: text += " fast"
                case .showChatPhrase: text += " project notes"
                default: break
                }
                return (text, action)
            }
            utterances.append(("Switch audio Computer", HomeCommand.speakerOutput.id))
            utterances.append(("Switch input to Scarlett", PhraseSlot.switchInputPhrase.rawValue))
            _ = model.commandFixtureFrame("", reset: true)
            @MainActor func run(_ parts: [String], newline: Bool, action: String) async {
                let now = Diagnostics.now
                _ = model.commandFixtureBoundary(pause: nil, capturedAt: now, inputAudioTime: 0)
                let before = actions.count
                let text = parts.joined(separator: newline ? "\n" : " ")
                if parts.count == 1 || newline {
                    let spans = self.prefixSpans(text)
                    _ = model.commandFixtureFrame(text, timings: spans, finalized: true,
                        capturedAt: now, inputAudioTime: spans.last!.end, liveDeadline: now + 5)
                } else {
                    let left = self.prefixSpans(parts[0]), right = self.prefixSpans(parts[1])
                    let leftEnd = left.last!.end, rightEnd = right.last!.end
                    let capture = now - (rightEnd - right[0].start) - 0.08
                    _ = model.commandFixtureFrame(parts[0], timings: left, capturedAt: capture,
                        inputAudioTime: leftEnd, liveDeadline: now + 5)
                    _ = model.commandFixtureBoundary(pause: nil, capturedAt: capture, inputAudioTime: leftEnd, continuousRollover: true)
                    _ = model.commandFixtureFrame(parts[1], timings: right, finalized: true,
                        capturedAt: now, inputAudioTime: rightEnd, liveDeadline: now + 5)
                    _ = model.commandFixtureFrame(parts[1] + ".", timings: right, finalized: true,
                        capturedAt: now, inputAudioTime: rightEnd, liveDeadline: now + 5)
                }
                // Voice audio retires its busy flag asynchronously even when its sink already finished.
                let readyBy = Diagnostics.now + 2
                while model.busy, Diagnostics.now < readyBy { await Task.yield() }
                XCTAssertFalse(model.busy)
                XCTAssertEqual(Array(actions.dropFirst(before)), [action], "\(parts) / newline=\(newline)")
            }
            for (utterance, action) in utterances {
                let words = utterance.split(separator: " ").map(String.init)
                await run([utterance], newline: false, action: action)
                for at in 1..<words.count {
                    let parts = [words[..<at].joined(separator: " "), words[at...].joined(separator: " ")]
                    await run(parts, newline: true, action: action)
                    await run(parts, newline: false, action: action)
                }
            }
        }
    }

    func testRepeatedRelativeAndFixedActionsKeepOneRoot() async throws {
        try await withModel { model in
            var runs: [(String, String, UUID)] = []
            XCTAssertTrue(model.recordCommandFixtureDispatch { runs.append(($0, $1, $2)) })
            self.frames(model, ["Next track", "three times"])
            XCTAssertEqual(runs.map(\.0), Array(repeating: PhraseSlot.nextTrackPhrase.rawValue, count: 3))
            XCTAssertEqual(Set(runs.map(\.2)).count, 1)
            runs.removeAll()
            self.frames(model, ["Spotify", "volume plus", "ten"])
            XCTAssertEqual(runs.map(\.1), ["relative:10"])
            runs.removeAll()
            self.frames(model, ["Spot- Spotify", "volume plus ten"])
            XCTAssertEqual(runs.map(\.1), ["relative:10"])
            runs.removeAll()
            self.frames(model, ["Spotify volume plus ten", "volume plus ten"])
            XCTAssertEqual(runs.map(\.1), ["relative:10"])
            runs.removeAll()
            self.frames(model, ["volume plus ten"])
            XCTAssertTrue(runs.isEmpty)
        }
    }

    func testMentionsLongClausesTitlesAndCustomProviderFinalsKeepTheirOwners() async throws {
        try await withModel { model in
            var runs: [(String, String)] = []
            XCTAssertTrue(model.recordCommandFixtureDispatch { action, target, _ in runs.append((action, target)) })
            for protected in [["do not", "next track"], ["I said", "next track"],
                              ["do not\r\nnext track"], ["the phrase\nnext track"],
                              [Array(repeating: "word", count: 85).joined(separator: " ") + " and I said", "next track"]] {
                self.frames(model, protected)
                XCTAssertTrue(runs.isEmpty, protected.joined(separator: " | "))
            }
            self.frames(model, ["show chat project", "next track"])
            XCTAssertEqual(runs.map(\.0), [PhraseSlot.showChatPhrase.rawValue])
            XCTAssertEqual(runs.map(\.1), ["project next track"])
            runs.removeAll()
            let original = try XCTUnwrap(model.customCommands)
            let file = CustomScriptPhrases.Command(name: "Fixture canvas", phrases: ["Fixture canvas wide", "Canvas broad"],
                executable: "/usr/bin/true", arguments: [], workingDirectory: nil)
            try model.saveCustomCommand(file, at: nil, replacing: original)
            defer { if let current = model.customCommands, let index = current.firstIndex(of: file) { try? model.removeCustomCommand(at: index, replacing: current) } }
            for timed in [false, true] {
                for parts in [["Fixture canvas", "wide"], ["Canvas\r\nbroad"], ["Canvas", "broad"]] {
                    self.frames(model, parts, customGrouping: timed)
                    XCTAssertEqual(runs.map(\.0), ["customScript"], "timed=\(timed), \(parts)")
                    runs.removeAll()
                }
                self.frames(model, ["I said", "Canvas broad"], customGrouping: timed)
                XCTAssertTrue(runs.isEmpty)
            }
        }
    }

    func testRawCommandClocksIndependentSpeechAndSettledAppName() async throws {
        try await withModel { model in
            var runs: [(String, String, UUID)] = []
            XCTAssertTrue(model.recordCommandFixtureDispatch { runs.append(($0, $1, $2)) })
            self.frames(model, ["Next track", "three times"], gap: 0.9, quiet: 0.8)
            XCTAssertEqual(runs.map(\.0), [PhraseSlot.nextTrackPhrase.rawValue], "Separate speech cannot attach a count")
            runs.removeAll()
            self.frames(model, ["Spotify volume", "Next track"])
            XCTAssertEqual(runs.map(\.0), [PhraseSlot.nextTrackPhrase.rawValue], "An abandoned value cannot swallow a fresh command")
            runs.removeAll()
            self.frames(model, ["Next", "track"], gap: 4, quiet: 2)
            XCTAssertTrue(runs.isEmpty, "Measured quiet cannot erase excess separation for an ordinary command")
            self.frames(model, ["Next.", "track"])
            XCTAssertTrue(runs.isEmpty, "A genuine sentence boundary still applies")
            self.frames(model, ["Open Safari", "thanks"], gap: 0.95, quiet: 0.8)
            XCTAssertEqual(runs.map(\.0), ["app"])
            XCTAssertEqual(runs.map(\.1), ["safari"], "Settling the old name must not absorb the new words")
            runs.removeAll()
            self.frames(model, [Array(repeating: "word", count: 85).joined(separator: " ") + " and I said", "next track. Next track"])
            XCTAssertEqual(runs.map(\.0), [PhraseSlot.nextTrackPhrase.rawValue], "Only the genuine new sentence can dispatch")
            runs.removeAll()
            self.frames(model, ["Spot- Spotify volume plus ten"])
            XCTAssertEqual(runs.map(\.1), ["relative:10"])
            runs.removeAll()
            self.frames(model, ["Spotify", "Volume plus ten. Oh my god, it went Spotify on a new line and it didn’t trigger just now."], gap: 1)
            XCTAssertEqual(runs.map(\.1), ["relative:10"], "The revised archive fragment has one complete command")
        }
    }

    func testScheduledNeuralDrainPublishesRealFinalWordsAndPreservesInputClock() async throws {
        let modelFamilies: [SpeechModel] = [.parakeet160, .parakeet320, .nemotron560, .nemotron35Latin560]
        for model in modelFamilies {
            for genuineEnd in [false, true] {
                let samples = 16_001, realEnd = Double(samples) / 16_000
                let current = SpeechUpdate(text: "old", audioTime: 0.56, utteranceEnded: genuineEnd)
                var clock = SpeechRollover(), events: [String] = []
                let decoded: NeuralRolloverDrain.Decode = ("old words", [("old", 0.3, 0.5), ("words", 0.91, 1.1)])
                func decoder() -> NeuralRolloverDrain {
                    events.append("selected")
                    if model.hasNativeUtteranceEnd {
                        let chunk: StreamingChunkSize = model == .parakeet160 ? .ms160 : .ms320
                        return .overlapping(chunk: chunk.chunkSamples, shift: chunk.shiftSamples, padAndProcess: { padding in
                            var remainder = samples
                            while remainder >= chunk.chunkSamples { remainder -= chunk.shiftSamples }
                            XCTAssertEqual(remainder + padding, chunk.chunkSamples)
                            events.append("drained")
                        }, read: { events.append("read"); return decoded })
                    }
                    return .timedFinish { events.append("drained"); return decoded }
                }
                clock.consumed(seconds: 119.9, quiet: false)
                let before = try await NeuralRolloverDrain.publishIfDue(clock, current: current, realSamples: samples, decoder: decoder)
                XCTAssertNil(before); XCTAssertTrue(events.isEmpty)
                clock.consumed(seconds: 0.11, quiet: false)
                let result = try await NeuralRolloverDrain.publishIfDue(clock, current: current, realSamples: samples, decoder: decoder)
                let publication = try XCTUnwrap(result), published = publication.update
                let readback = try XCTUnwrap(publication.notificationFinal(through: realEnd))
                XCTAssertTrue(readback.utteranceEnded); XCTAssertEqual(readback.text, decoded.text)
                XCTAssertEqual(readback.finalizedWordCount, decoded.timings.count)
                XCTAssertNil(try publication.notificationFinal(through: realEnd + 0.1))
                XCTAssertEqual(publication.update.utteranceEnded, genuineEnd)
                XCTAssertEqual(events, model.hasNativeUtteranceEnd ? ["selected", "drained", "read"] : ["selected", "drained"])
                XCTAssertEqual(published.text, decoded.text); XCTAssertFalse(published.reset)
                XCTAssertEqual(published.wordTimings?.last?.end, realEnd)
                XCTAssertEqual(published.inputAudioTime, realEnd); XCTAssertEqual(published.audioTime, realEnd)
                XCTAssertEqual(published.utteranceEnded, genuineEnd)
                XCTAssertEqual(published.completedCommandUtterances.map(\.text), genuineEnd ? [decoded.text] : [])
            }
        }
    }

    func testAlreadyDrainedRecordingFinishIsIdempotentForAppleAndNeural() async {
        var decodes = 0
        func finish() -> String { decodes += 1; return "native final" }
        let first = await DrainedSpeechRollover.finish(nil, or: finish)
        let update = SpeechUpdate(text: nil, audioTime: 120)
        let cached = DrainedSpeechRollover(quiet: 0, text: first, update: update)
        for _ in 0..<2 {
            let eof = await DrainedSpeechRollover.finish(cached, or: finish)
            XCTAssertEqual(eof, "native final")
        }
        XCTAssertEqual(decodes, 1, "An unchanged final hypothesis at EOF still belongs to the original generation")
    }

    func testRecordingListenerClearsTimedCustomGroupingOnItsOwnProviderBoundary() {
        let listener = SpeechListener()
        for words in ["canvas wide", "canvas narrow"] {
            listener.commandFixtureClock(capturedAt: 1, deadline: nil, inputAudioTime: 1, reset: true) { }
            let result = SpeechUpdate(text: words, audioTime: 2, utteranceEnded: true,
                completedCommandUtterances: [CustomCommandUtterance(words)])
            let matches: (String) -> Bool = { ["canvas wide", "canvas narrow"].contains($0) }
            XCTAssertEqual(listener.completedCommandUtterances(result, usesTimedGrouping: true, matches: matches).map(\.text), [words])
            XCTAssertTrue(listener.completedCommandUtterances(result, usesTimedGrouping: true, matches: matches).isEmpty)
        }
    }

    private func frames(_ model: GateModel, _ parts: [String], customGrouping: Bool? = nil, gap: Double = 0.08, quiet: Double? = nil) {
        let now = Diagnostics.now
        let spans = parts.map { text in
            if PhraseMatcher.words(text).count <= 14 { return prefixSpans(text) }
            return PhraseMatcher.words(text).enumerated().map { (word: $0.element, start: 2.3 + Double($0.offset) * 0.16,
                end: 2.43 + Double($0.offset) * 0.16) }
        }
        let durations = spans.map { $0.last!.end - $0.first!.start }
        var hostEnd = now - durations.reduce(0, +) - Double(parts.count - 1) * gap
        _ = model.commandFixtureFrame("", reset: true)
        for index in parts.indices {
            let words = spans[index], localEnd = words.last!.end
            hostEnd += durations[index]
            let final = index == parts.count - 1
            let native = final && customGrouping != nil ? [CustomCommandUtterance(parts[index])] : []
            _ = model.commandFixtureFrame(parts[index], timings: words, finalized: final,
                capturedAt: hostEnd, inputAudioTime: localEnd, liveDeadline: now + 5,
                completedCustom: native, nativeCustomGrouping: customGrouping)
            if !final {
                _ = model.commandFixtureBoundary(pause: quiet, capturedAt: hostEnd, inputAudioTime: localEnd, continuousRollover: true)
                hostEnd += gap
            } else {
                _ = model.commandFixtureFrame(parts[index] + ".", timings: words, finalized: true,
                    capturedAt: hostEnd, inputAudioTime: localEnd, liveDeadline: now + 5,
                    completedCustom: [], nativeCustomGrouping: customGrouping)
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
        let model = GateModel(enableSpotifyControl: false, voice: voice,
            spotifyVolumeAccess: .init(read: { throw SpotifyControlError.unavailable },
                write: { _, _, _ in XCTFail("No real Spotify write"); throw SpotifyControlError.unavailable },
                load: { nil }, save: { _ in }),
            spotifyAuthorization: { XCTFail("No Spotify authorization") })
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

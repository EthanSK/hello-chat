// Ethan, 29 November 2026: “I should also be able to say video volume … similar to how we have the
// Spotify volume rules. The volume rules should be like a reusable component.” Production grammar,
// detectors, PhraseList seeding and VideoBridge with an injected transport and an in-memory
// defaults store only. No Chrome, bridge notification, player, audio, key event or preference
// write. — Claude Opus 5.5
import Foundation

private final class DeltaTransport: VideoBridgeTransport {
    var onReply: (@MainActor (VideoBridgeReply) -> Void)?
    var carriesVolumeDelta: Bool { true }
    var posts: [(id: String, action: String, value: Int?, delta: Int?)] = []
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?) {
        posts.append((requestId, action, volumePercent, nil))
    }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?, volumeDeltaPercent: Int?) {
        posts.append((requestId, action, volumePercent, volumeDeltaPercent))
    }
}
// An older conformance: only the original post. It must never be handed a relative request.
private final class LegacyTransport: VideoBridgeTransport {
    var onReply: (@MainActor (VideoBridgeReply) -> Void)?
    var posts: [(id: String, action: String, value: Int?)] = []
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?) { posts.append((requestId, action, volumePercent)) }
}
// Every accessor PhraseList uses, kept in memory. Nothing reaches a real preferences domain.
private final class MemoryDefaults: UserDefaults {
    var store: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { store[key] }
    override func string(forKey key: String) -> String? { store[key] as? String }
    override func bool(forKey key: String) -> Bool { (store[key] as? Bool) ?? false }
    override func integer(forKey key: String) -> Int { (store[key] as? Int) ?? 0 }
    override func array(forKey key: String) -> [Any]? { store[key] as? [Any] }
    override func stringArray(forKey key: String) -> [String]? { store[key] as? [String] }
    override func dictionary(forKey key: String) -> [String: Any]? { store[key] as? [String: Any] }
    override func data(forKey key: String) -> Data? { store[key] as? Data }
    override func set(_ value: Any?, forKey key: String) { store[key] = value }
    override func set(_ value: Bool, forKey key: String) { store[key] = value }
    override func set(_ value: Int, forKey key: String) { store[key] = value }
    override func set(_ value: Double, forKey key: String) { store[key] = value }
    override func set(_ value: Float, forKey key: String) { store[key] = value }
    override func set(_ url: URL?, forKey key: String) { store[key] = url }
    override func removeObject(forKey key: String) { store[key] = nil }
    override func register(defaults registrationDictionary: [String: Any]) { preconditionFailure("No registration") }
    override func synchronize() -> Bool { true }
}

@main enum VideoVolumeCommandTests {
    @MainActor static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }

        // MARK: Grammar shared by YouTube/Video, Output and Spotify volume.
        let stock = PhraseSlot.youtubeVolumePhrase
        let config = PhraseConfiguration(rows: [.youtubeVolumePhrase: ["YouTube volume", "Video volume"], .spotifyVolumePhrase: ["Spotify volume"], .outputVolumePhrase: ["Set volume"]])
        let dictionary = PhraseDictionaries(savedByTrigger: [:], active: config)
        let video = config.phrases(for: .youtubeVolumePhrase).map { PhrasePattern(slot: .youtubeVolumePhrase, text: $0, similar: true, dictionaries: dictionary) }
        let output = PhrasePattern(slot: .outputVolumePhrase, text: "Set volume", similar: true, dictionaries: dictionary)
        let spotify = PhrasePattern(slot: .spotifyVolumePhrase, text: "Spotify volume", similar: true, dictionaries: dictionary)
        func commands(_ text: String, _ prefixes: [PhrasePattern]) -> [VolumeCommandPhrase.Command] {
            var parser = VolumeCommandPhrase(); parser.audio(level: 0.2, seconds: 0.1, at: 0)
            parser.update(text, at: 1, timings: nil)
            return parser.poll(at: 1, prefixes: prefixes)
        }
        func parse(_ text: String) -> [VolumeAdjustment] { commands(text, video).map(\.value) }
        func mac(_ text: String) -> [VolumeAdjustment] { commands(text, [output]).map(\.value) }
        func player(_ text: String) -> [SpotifyVolumeChoice] {
            var parser = SpotifyCommandVolumePhrase(); parser.audio(level: 0.2, seconds: 0.1, at: 0)
            parser.update(text, at: 1, timings: nil)
            return parser.poll(at: 1, prefixes: [spotify]).map(\.value)
        }
        check(stock.isDefault("YouTube volume") && !stock.isDefault("Video volume"), "YouTube volume keeps its primary and cue identity")
        for prefix in ["YouTube volume", "Video volume"] {
            for n in 0...100 {
                check(parse("\(prefix) \(n) percent") == [.absolute(n)], "Absolute 0–100: \(prefix)")
                check(parse("\(prefix) plus \(n)") == [.relative(n)] && parse("\(prefix) minus \(n)") == [.relative(-n)], "Plus/minus percentage points")
                check(parse("\(prefix) up \(n)") == [.relative(n)] && parse("\(prefix) down \(n) percent") == [.relative(-n)], "Up/down synonyms with an explicit amount")
            }
            check(parse("\(prefix) thirty") == [.absolute(30)] && parse("\(prefix) to forty five") == [.absolute(45)], "Spoken absolute numbers")
            check(parse("\(prefix) to plus ten") == [.relative(10)] && parse("\(prefix) up by ten") == [.relative(10)] && parse("\(prefix) down by twenty") == [.relative(-20)], "Optional to/by forms")
            check(parse("\(prefix) up two") == [.relative(2)], "Up two is +2, like plus two")
            for tail in ["up", "down", "up to fifty", "down to ten", "up too fifty", "up by", "down by to ten", "plus 101", "up 101", "down one hundred five",
                         "minus minus ten", "up -10", "down ten decibels", "plus thirty point five", "normal", "lower", "lowered", "101", "2.5", "up up ten"] {
                check(parse("\(prefix) \(tail)").isEmpty, "Refuse ambiguous, unbounded or Spotify-only form: \(prefix) \(tail)")
            }
            // Ethan's literal policy keeps a completed amount inside surrounding words, while
            // numeric grammar still rejects mixed signs and unsupported units. Stale test
            // expectations found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            for (text,expected) in [("Don't \(prefix) plus ten",VolumeAdjustment.relative(10)), ("I said \(prefix) up ten",.relative(10)),
                                    ("The phrase \(prefix) thirty",.absolute(30)), ("Add \(prefix) down ten",.relative(-10)),
                                    ("\(prefix) up ten tomorrow",.relative(10))] {
                var literal=VolumeCommandPhrase();literal.audio(level:0.2,seconds:0.1,at:0);literal.update(text,at:1,timings:nil)
                check(literal.poll(at:1,prefixes:video).map(\.value)==[expected], "The literal browser amount retains its value and direction: \(text)")
                check(literal.poll(at:2,prefixes:video).isEmpty,"The same literal browser amount never replays")
            }
            for (amount,expected) in [("-1",VolumeAdjustment.relative(-1)),("+10",.relative(10)),("− 10",.relative(-10))] {
                check(parse("\(prefix) \(amount)")==[expected],"The current shared grammar treats one written sign as a relative amount")
            }
            let repeated = commands("\(prefix) plus ten three times", video)
            check(repeated.map(\.value) == [.relative(10)] && repeated.first?.count == 3, "Trailing times is a count, never the amount")
        }
        check(parse("Set YouTube volume to thirty") == [.absolute(30)] && parse("Set video volume to thirty") == [.absolute(30)], "Stock video spellings reach the same slot")
        check(parse("Set the video volume up ten") == [.relative(10)], "Stock video spelling with relative amount")
        check(parse("Set volume thirty").isEmpty && parse("Spotify volume up ten").isEmpty && mac("Video volume up ten").isEmpty && player("Video volume thirty").isEmpty, "Browser, Mac output and Spotify routes never steal each other")
        check(mac("Set volume up ten") == [.relative(10)] && mac("Set volume down by five") == [.relative(-5)], "Output volume shares the up/down synonyms")
        check(player("Spotify volume up ten") == [.relative(10)] && player("Spotify volume normal") == [.preset(.normal)] && player("Spotify volume lower") == [.preset(.lowered)], "Spotify keeps presets on top of the shared grammar")
        check(mac("Set volume up").isEmpty && player("Spotify volume down").isEmpty, "No invented step for a bare up/down on any target")

        let savedScriptPhrases = ["Video volume fifty", "Video volume forty and save", "Set video volume thirty"]
        let guardedVideo = video.map { $0.reservingCustomVolumePhrases(savedScriptPhrases) }
        for text in ["Video volume fifty", "Video volume forty", "Video volume forty and save", "Set video volume thirty"] {
            check(commands(text, guardedVideo).isEmpty, "A saved script or its unfinished prefix cannot change player volume: \(text)")
        }
        check(commands("Video volume sixty", guardedVideo).map(\.value) == [.absolute(60)], "An unrelated value keeps the new Video volume alias")
        check(commands("YouTube volume fifty", guardedVideo).map(\.value) == [.absolute(50)], "Existing YouTube wording keeps its original owner")
        check(guardedVideo.allSatisfy { $0.matches(in: PhraseMatcher.words("Video volume fifty"), forReservation: true).isEmpty },
              "The saved script is not blocked later by the built-in reservation guard")

        let politeOwners = video.map { $0.reservingCustomVolumePhrases(["Please video volume twenty and save"]) }
        check(commands("Please video volume twenty", politeOwners).isEmpty && commands("Please video volume twenty and save", politeOwners).isEmpty,
              "A saved whole-utterance script with polite leading words owns both its partial numeric prefix and final text")
        check(commands("Video volume twenty", politeOwners).map(\.value) == [.absolute(20)], "An unrelated direct video-volume request remains available")

        // The original unsigned/plus/minus grammar remains the oracle for its accepted forms.
        // The shared grammar also added explicit up/down and one written sign; those additions
        // must retain their exact relative meaning. Stale oracle expectation found and fixed by
        // GPT-6.1 Sol. — Claude Opus 5.5; GPT-6.1 Sol
        func legacy(_ text: String, _ words: [String], _ start: Int) -> (value: VolumeAdjustment, end: Int)? {
            var at = start
            if ["to", "two", "too"].contains(words[safe: at] ?? ""), ["plus", "minus"].contains(words[safe: at + 1] ?? "") { at += 1 }
            if let direction = words[safe: at], ["plus", "minus"].contains(direction) {
                guard CommandNumber.read(words, at: at + 1) != nil, let parsed = VolumeCommandGrammar.absolute(text, words, at + 1) else { return nil }
                return (.relative(direction == "minus" ? -parsed.value : parsed.value), parsed.end)
            }
            guard let parsed = VolumeCommandGrammar.absolute(text, words, start) else { return nil }
            return (.absolute(parsed.value), parsed.end)
        }
        let tokens = ["to", "two", "too", "plus", "minus", "up", "down", "by", "ten", "10", "forty", "five", "percent", "per", "cent", "times", "three", "point", "hundred", "-10"]
        var tails: [[String]] = [[]]
        for _ in 0..<3 { tails = tails + tails.filter { $0.count == tails.map(\.count).max() }.flatMap { tail in tokens.map { tail + [$0] } } }
        var compared = 0, added = 0, refusedMalformedSigns = 0
        for tail in tails where !tail.isEmpty {
            let text = "Video volume " + tail.joined(separator: " ")
            let words = PhraseMatcher.words(text)
            let old = legacy(text, words, 2), new = VolumeCommandGrammar.parse(text, words, 2)
            if let old {
                // The old oracle discarded a sign on a pending/repeated count after the value.
                // The current operator guard correctly refuses both “ten percent -10” and
                // “ten -10 times”; neither is a second valid volume or repeat. Stale oracle
                // expectation found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
                let malformedSignedSuffix = tail.count == 3 && (tail[1] == "percent" && tail[2] == "-10"
                    || tail[1] == "-10" && tail[2] == "times")
                if malformedSignedSuffix {
                    check(new == nil, "A malformed signed suffix never becomes a volume or repeat: \(text)")
                    refusedMalformedSigns += 1
                } else {
                    check(new?.value == old.value && new?.end == old.end, "Legacy acceptance unchanged: \(text)")
                    compared += 1
                }
            }
            else if let new {
                if !["up", "down"].contains(words[2]) {
                    let amount = ["to", "two", "too"].contains(tail[0]) ? 1 : 0
                    check(tail.indices.contains(amount) && tail[amount] == "-10" && new.value == .relative(-10),
                          "A new non-up/down form must be the explicit signed amount, never absolute +10: \(text)")
                }
                added += 1
            }
        }
        check(compared > 100 && added > 10 && refusedMalformedSigns > 0, "Oracle covered preserved, new and malformed-suffix forms")

        // Revisions: the shared rule retires any changed relative amount.
        var revised = VolumeCommandPhrase(); revised.audio(level: 0.2, seconds: 0.1, at: 0)
        revised.update("Video volume plus ten", at: 1, timings: nil); let first = revised.poll(at: 1, prefixes: video)
        check(revised.poll(at: 2, prefixes: video).isEmpty, "Unchanged recognition cannot replay")
        revised.update("Video volume plus twenty", at: 3, timings: nil); let next = revised.poll(at: 3, prefixes: video)
        check(next.first?.id == first.first?.id && next.first?.revised == true && next.first?.value == .relative(20), "Revised amount stays on the same occurrence")
        check(VolumeAdjustment.revisionRetires(.relative(10), .relative(20)) && VolumeAdjustment.revisionRetires(.absolute(30), .relative(30))
              && VolumeAdjustment.revisionRetires(.relative(10), .absolute(10)) && !VolumeAdjustment.revisionRetires(.absolute(30), .absolute(40))
              && !VolumeAdjustment.revisionRetires(.relative(10), .relative(10)), "Relative revisions retire; absolute corrections stay idempotent")
        check(VolumeAdjustment.receipt(VolumeAdjustment.relative(-10).receiptTarget) == .relative(-10) && VolumeAdjustment.absolute(40).receiptTarget == "40", "Receipts match Output volume; absolute receipt unchanged")

        // MARK: Video volume row: added once, respecting deletion, custom primaries and conflicts.
        let fresh = MemoryDefaults()
        PhraseList.seedDefaults(in: fresh)
        check(PhraseList.decode(fresh.object(forKey: PhraseList.defaultsKey))[.youtubeVolumePhrase] == ["Video volume"] && fresh.bool(forKey: "videoVolumePhrase20261129"), "New install gets an editable Video volume row")
        check(stock.stockSpellings(for: "Video volume").contains("Set video volume to") && stock.stockSpellings(for: "YouTube volume").contains("Set YouTube volume"), "Both rows keep stock spellings")
        var rows = PhraseList.decode(fresh.object(forKey: PhraseList.defaultsKey)); rows[.youtubeVolumePhrase] = []
        fresh.set(PhraseList.encode(rows, preserving: fresh.object(forKey: PhraseList.defaultsKey)), forKey: PhraseList.defaultsKey)
        PhraseList.seedDefaults(in: fresh)
        check(PhraseList.decode(fresh.object(forKey: PhraseList.defaultsKey))[.youtubeVolumePhrase]?.isEmpty != false, "A deleted Video volume row stays deleted")
        let custom = MemoryDefaults()
        custom.set("Tube level", forKey: PhraseSlot.youtubeVolumePhrase.rawValue)
        PhraseList.seedDefaults(in: custom)
        check(PhraseList.decode(custom.object(forKey: PhraseList.defaultsKey))[.youtubeVolumePhrase] == nil && custom.string(forKey: PhraseSlot.youtubeVolumePhrase.rawValue) == "Tube level", "A custom primary phrase is never given an extra row")
        let claimed = MemoryDefaults()
        claimed.set(["outputVolumePhrase": ["Video volume"]], forKey: PhraseList.defaultsKey)
        PhraseList.seedDefaults(in: claimed)
        let claimedRows = PhraseList.decode(claimed.object(forKey: PhraseList.defaultsKey))
        // The new editable Volume default may join this output slot; it does not take
        // the existing Video volume row away or give that exact phrase to YouTube.
        check(PhraseSlot.outputVolumePhrase.savedValue(in: claimed) == "Volume"
            && claimedRows[.outputVolumePhrase] == ["Video volume", "Set volume"] && claimedRows[.youtubeVolumePhrase] == nil, "An existing exact phrase keeps its owner alongside the promoted Volume primary")

        let historyCapabilities = ["youtubeAbsoluteVolume", "youtubeVolumeHistoryV1", "relayYouTubeVolumeHistoryV1"]
        for step in [AdjustmentStep.undo, .redo] {
            for omitted in historyCapabilities {
                let transport = DeltaTransport()
                let bridge = VideoBridge(transport: transport, schedule: { _, _ in {} })
                var outcome: VideoCommandOutcome?
                bridge.stepYouTubeVolume(step, shouldSend: { false }) { outcome = $0 }
                bridge.receive(.init(requestId: transport.posts[0].id, action: "status", state: "available",
                                     protocolVersion: 1, capabilities: historyCapabilities.filter { $0 != omitted }))
                check(transport.posts.count == 1 && outcome == .unsupported, "Partial history support must not touch a player")
            }
            for mode in ["changed", "cancelled", "empty", "missing-before", "unchanged"] {
                let transport = DeltaTransport()
                let bridge = VideoBridge(transport: transport, schedule: { _, _ in {} })
                var outcomes: [VideoCommandOutcome] = []
                bridge.stepYouTubeVolume(step, shouldSend: { mode != "cancelled" }) { outcomes.append($0) }
                bridge.receive(.init(requestId: transport.posts[0].id, action: "status", state: "available",
                                     protocolVersion: 1, capabilities: historyCapabilities))
                if mode == "cancelled" {
                    check(transport.posts.count == 1 && outcomes == [.rejected], "Stale steps stop after the capability check")
                    continue
                }
                let action = step == .undo ? "undoVolume" : "redoVolume"
                check(transport.posts.count == 2 && transport.posts[1].action == action
                      && transport.posts[1].delta == nil && transport.posts[1].value == nil, "Only the named step can run")
                let after = step == .undo ? 0 : 37
                let before = mode == "unchanged" ? after : 37 - after
                let empty = mode == "empty"
                let reply = VideoBridgeReply(requestId: transport.posts[1].id, action: action, state: "done",
                    changed: !empty, reason: empty ? "volume-history-empty" : nil, protocolVersion: 1,
                    volumePercent: after, playing: true, paused: false, muted: false, confirmed: !empty,
                    previousVolumePercent: mode == "missing-before" ? nil : before)
                bridge.receive(reply)
                bridge.receive(reply)
                let wanted: VideoCommandOutcome = empty ? .unchanged("volume-history-empty")
                    : mode == "changed" ? .volume(after) : .unconfirmed
                check(outcomes == [wanted], "Only one verified player transition counts")
            }
        }

        // MARK: Bridge negotiation: relative only with extension, relay and transport support.
        let relative: Set<String> = ["youtubeAbsoluteVolume", "youtubeRelativeVolume", "relayYouTubeRelativeVolume"]
        for capabilities in [nil, [], ["youtubeAbsoluteVolume"], ["youtubeAbsoluteVolume", "youtubeRelativeVolume"], ["youtubeAbsoluteVolume", "relayYouTubeRelativeVolume"],
                             ["youtubeRelativeVolume", "relayYouTubeRelativeVolume"], ["youtuberelativevolume", "youtubeAbsoluteVolume", "relayYouTubeRelativeVolume"], Array(relative)] as [[String]?] {
            let transport = DeltaTransport(); let bridge = VideoBridge(transport: transport, schedule: { _, _ in {} }); var outcome: VideoCommandOutcome?
            bridge.setYouTubeVolume(.relative(10)) { outcome = $0 }
            check(transport.posts.count == 1 && transport.posts[0].action == "status", "Fresh status first")
            bridge.receive(.init(requestId: transport.posts[0].id, action: "status", state: "available", protocolVersion: 1, capabilities: capabilities))
            if Set(capabilities ?? []) != relative {
                check(transport.posts.count == 1 && outcome == .unsupported, "Old or partial bridge never receives a relative change")
                check(YouTubeVolumeReply.summary(outcome!) == "Update Agent Flow Bridge to change YouTube volume", "Unsupported says update, not unavailable")
                continue
            }
            check(transport.posts.count == 2 && transport.posts[1].action == "adjustVolume" && transport.posts[1].delta == 10 && transport.posts[1].value == nil, "One adjustVolume carrying only the delta")
        }
        for capabilities in [["youtubeAbsoluteVolume"], Array(relative)] {
            let transport = DeltaTransport(); let bridge = VideoBridge(transport: transport, schedule: { _, _ in {} }); var outcome: VideoCommandOutcome?
            bridge.setYouTubeVolume(.absolute(30)) { outcome = $0 }
            bridge.receive(.init(requestId: transport.posts[0].id, action: "status", state: "available", protocolVersion: 1, capabilities: capabilities))
            check(transport.posts.count == 2 && transport.posts[1].action == "setVolume" && transport.posts[1].value == 30 && transport.posts[1].delta == nil, "Absolute keeps the original setVolume contract")
            bridge.receive(.init(requestId: transport.posts[1].id, action: "setVolume", state: "done", changed: true, protocolVersion: 1, volumePercent: 30, playing: true, paused: false, muted: false, confirmed: true))
            check(outcome == .volume(30), "Absolute confirmation unchanged")
        }
        do {
            let legacyTransport = LegacyTransport(); let bridge = VideoBridge(transport: legacyTransport, schedule: { _, _ in {} }); var outcome: VideoCommandOutcome?
            bridge.setYouTubeVolume(.relative(10)) { outcome = $0 }
            bridge.receive(.init(requestId: legacyTransport.posts[0].id, action: "status", state: "available", protocolVersion: 1, capabilities: Array(relative)))
            check(legacyTransport.posts.count == 1 && outcome == .unsupported, "A transport that can't carry a delta never sends a relative change")
            bridge.setYouTubeVolume(40) { outcome = $0 }
            bridge.receive(.init(requestId: legacyTransport.posts[1].id, action: "status", state: "available", protocolVersion: 1, capabilities: ["youtubeAbsoluteVolume"]))
            check(legacyTransport.posts.count == 3 && legacyTransport.posts[2].action == "setVolume" && legacyTransport.posts[2].value == 40, "The Int overload (Agent control) still sends absolute")
        }
        do {
            let transport = DeltaTransport(); let bridge = VideoBridge(transport: transport, schedule: { _, _ in {} }); var outcome: VideoCommandOutcome?
            bridge.setYouTubeVolume(.relative(10)) { outcome = $0 }
            bridge.receive(.init(requestId: transport.posts[0].id, action: "status", state: "available", protocolVersion: 2, capabilities: Array(relative)))
            check(transport.posts.count == 1 && outcome == .unavailable, "Incompatible protocol never sends")
            bridge.setYouTubeVolume(.relative(10), shouldSend: { false }) { outcome = $0 }
            bridge.receive(.init(requestId: transport.posts[1].id, action: "status", state: "available", protocolVersion: 1, capabilities: Array(relative)))
            check(transport.posts.count == 2 && outcome == .rejected, "Cancelled or revised before send: nothing sent")
            for invalid in [VolumeAdjustment.relative(101), .relative(-101), .absolute(-1), .absolute(101)] {
                bridge.setYouTubeVolume(invalid) { outcome = $0 }
                check(transport.posts.count == 2 && outcome == .rejected, "Out-of-range request sends nothing")
            }
        }

        // MARK: Target-specific readback: previous + delta, clamped, must equal the level read back.
        func relativeReply(_ delta: Int, _ edit: (inout VideoBridgeReply) -> Void) -> (VideoCommandOutcome?, Int) {
            let transport = DeltaTransport(); let bridge = VideoBridge(transport: transport, schedule: { _, _ in {} }); var outcome: VideoCommandOutcome?
            bridge.setYouTubeVolume(.relative(delta)) { outcome = $0 }
            bridge.receive(.init(requestId: transport.posts[0].id, action: "status", state: "available", protocolVersion: 1, capabilities: Array(relative)))
            var reply = VideoBridgeReply(requestId: transport.posts[1].id, action: "adjustVolume", state: "done", changed: true, protocolVersion: 1,
                                         volumePercent: nil, playing: true, paused: false, muted: false, confirmed: true)
            edit(&reply)
            bridge.receive(reply)
            bridge.receive(reply) // A duplicate reply cannot change the result or cause a resend.
            return (outcome, transport.posts.count)
        }
        for (before, delta) in [(40, 10), (95, 10), (100, 10), (3, -10), (0, -10), (50, 0), (37, -100), (0, 100)] {
            let after = min(100, max(0, before + delta))
            let (outcome, posts) = relativeReply(delta) { $0.previousVolumePercent = before; $0.volumePercent = after; $0.changed = after != before }
            check(outcome == .volume(after) && posts == 2, "Relative confirmed from readback: \(before)\(delta >= 0 ? "+" : "")\(delta) → \(after)")
        }
        let (mutedPaused, _) = relativeReply(10) { $0.previousVolumePercent = 20; $0.volumePercent = 30; $0.playing = false; $0.paused = true; $0.muted = true }
        check(mutedPaused == .volume(30), "A paused, muted player is confirmed without unmuting")
        let strict: [(String, (inout VideoBridgeReply) -> Void)] = [
            ("missing previous", { $0.volumePercent = 50 }),
            ("missing after", { $0.previousVolumePercent = 40 }),
            ("wrong after", { $0.previousVolumePercent = 40; $0.volumePercent = 51 }),
            ("absolute echo", { $0.volumePercent = 10 }),
            ("missing playing", { $0.previousVolumePercent = 40; $0.volumePercent = 50; $0.playing = nil }),
            ("missing paused", { $0.previousVolumePercent = 40; $0.volumePercent = 50; $0.paused = nil }),
            ("missing muted", { $0.previousVolumePercent = 40; $0.volumePercent = 50; $0.muted = nil }),
            ("playing and paused", { $0.previousVolumePercent = 40; $0.volumePercent = 50; $0.paused = true }),
            ("unconfirmed", { $0.previousVolumePercent = 40; $0.volumePercent = 50; $0.confirmed = nil }),
            ("wrong protocol", { $0.previousVolumePercent = 40; $0.volumePercent = 50; $0.protocolVersion = 2 }),
            ("unknown failure", { $0.confirmed = false; $0.changed = false; $0.reason = "volume-unconfirmed" }),
            ("refusal after a change", { $0.confirmed = false; $0.changed = true; $0.reason = "no-youtube-target" }),
            ("browser error", { $0.confirmed = false; $0.changed = false; $0.reason = "Could not establish connection. Receiving end does not exist." }),
            ("wrong action", { $0.action = "setVolume"; $0.previousVolumePercent = 40; $0.volumePercent = 50 }),
        ]
        for (name, edit) in strict {
            let (outcome, posts) = relativeReply(10, edit)
            if case .volume = outcome { check(false, "Strict readback: \(name)") }
            check(outcome != .unchanged("volume-unconfirmed") && posts == 2, "Unknown stays unknown and is never retried: \(name)")
            if name != "wrong action" && name != "wrong protocol" { check(outcome == .unconfirmed, "Unconfirmed: \(name)") }
        }
        for reason in ["no-youtube-target", "ambiguous-youtube-target", "pause-owner-changed", "stale-player-or-volume", "playback-command-expired", "volume-unsupported", "volume-unreadable", "invalid-or-stale-request", "stale-request", "discovery-unconfirmed"] {
            let (outcome, posts) = relativeReply(10) { $0.confirmed = false; $0.changed = false; $0.reason = reason }
            check(outcome == .unchanged(reason) && posts == 2, "Definite refusal before any write: \(reason)")
            check(!YouTubeVolumeReply.summary(outcome!).contains("·"), "A refusal never shows a level: \(reason)")
        }
        check(YouTubeVolumeReply.summary(.unchanged("volume-unreadable")) == "Couldn’t read the YouTube volume, so nothing changed", "Unreadable is reported as unreadable")
        check(YouTubeVolumeReply.summary(.unchanged("no-youtube-target")) == "No YouTube video found", "No target is reported")
        check(YouTubeVolumeReply.summary(.unconfirmed) == "Couldn’t confirm YouTube volume. Check Agent Flow Bridge.", "Unknown keeps the original wording")
        for (state, protocolVersion, changed) in [("unavailable", 1, false), ("unknown-state", 1, false),
                                                 ("done", 2, false), ("rejected", 2, false), ("rejected", 1, true)] {
            let transport = DeltaTransport()
            let bridge = VideoBridge(transport: transport, schedule: { _, _ in {} })
            var outcome: VideoCommandOutcome?
            bridge.setYouTubeVolume(.relative(10)) { outcome = $0 }
            bridge.receive(.init(requestId: transport.posts[0].id, action: "status", state: "available", protocolVersion: 1, capabilities: Array(relative)))
            bridge.receive(.init(requestId: transport.posts[1].id, action: "adjustVolume", state: state,
                                 changed: changed, protocolVersion: protocolVersion))
            check(outcome == .unconfirmed && transport.posts.count == 2,
                  "An uncertain response after dispatch cannot authorize another relative write: \(state)")
        }
        check(YouTubeVolumeReply.summary(.volume(55)) == "YouTube volume · 55%", "Confirmed wording unchanged")
        check(VideoCommandOutcome.unsupported.diagnostic == "unsupported" && !VideoCommandOutcome.unsupported.confirms(.pause), "Unsupported never confirms a video command")
        print("Video volume: \(checks) grammar/oracle(\(compared) preserved, \(added) new)/seed/negotiation/readback checks passed; no bridge, browser, player or preference write.")
    }
}

// The enforced command regression gate (pure owner). Tests/Fixtures/CommandRegressions.json is
// the one editable inventory of synthetic speech fixtures, and every case carries a typed,
// executable expectation. This runner:
//  1. validates the schema and owner rules, and proves coverage of every active registered
//     command (a positive with its action, a refusing negative without it), each value family's
//     edge tags and every required incident;
//  2. checks every expected highlight through the production renderer and the stock registry;
//  3. executes each "video" and "fixed" case through the detector types and parameters
//     GateModel's checkStandaloneWake uses, polled in its family order and started through the
//     production SpokenStartQueue in shared word order (R9), comparing the exact ordered
//     dispatch keys, accepted word ranges, held-amount credit and zero replays across 50
//     unchanged frames;
//  4. accounts for the "integration" cases it defers (all cases, including these, also run
//     at the GateModel owner in AgentControlIntegration/CommandRegressionIntegrationTests);
//  5. mutates its own inventory (removes RW-05's expected outcome; changes its amount to an
//     invalid one, keeping ID and tags) and fails unless both mutations are detected.
// Pure text and synthetic clocks only: no app, capture, browser, Voice call or native key.
// Found by GPT-6.2 Astra (R12); implemented by Claude Opus 5.5. — Claude Opus 5.5
import Foundation

struct CommandRegressionInventory: Decodable {
    struct Speaker: Decodable { var names: String; var output: String }
    struct Input: Decodable { var names: [String]; var uid: String; var device: String }
    struct Setup: Decodable {
        var dictionaries: [String: [String]]?
        var speakers: [Speaker]?
        var inputs: [Input]?
        var custom: [String]?
    }
    struct Expect: Decodable {
        var owner: String
        var dispatch: [String]
        var ranges: [String]?
        var refusal: String?
        var repeats: Int?
        var progress: Double?
        var credit: Double?
    }
    struct Case: Decodable {
        var id: String
        var slot: String
        var polarity: String
        var text: String
        var frames: [String]?
        var untimed: Bool?
        var final: Bool?
        var highlight: [String]?
        // OI-196: the exact words shown in the shared argument role (amounts, units, counts).
        var arguments: [String]?
        var tags: [String]?
        var incident: Bool?
        var note: String?
        var setup: Setup?
        var expect: Expect?
    }
    var schema: Int
    var requiredIncidents: [String]
    var valueSlots: [String: [String]]
    var cases: [Case]
}

// The fixture conventions shared with the GateModel runner (kept identical there).
enum RegressionSpeech {
    typealias Spans = [(word: String, start: Double, end: Double)]
    static func plain(_ marked: String) -> String {
        marked.replacingOccurrences(of: " | ", with: " ").replacingOccurrences(of: "|", with: " ")
    }
    // 0.15 s words, 0.2 s apart, from 1 s; each “|” is a further 1.5 s measured pause.
    static func spans(_ marked: String) -> Spans {
        var clock = 1.0, spans: Spans = []
        for (index, piece) in marked.components(separatedBy: "|").enumerated() {
            if index > 0 { clock += 1.5 }
            for word in PhraseMatcher.words(piece) { spans.append((word, clock, clock + 0.15)); clock += 0.2 }
        }
        return spans
    }
    static func range(_ text: String) -> Range<Int>? {
        let parts = text.components(separatedBy: "..<")
        guard parts.count == 2, let low = Int(parts[0]), let high = Int(parts[1]), low <= high else { return nil }
        return low..<high
    }
    // “action:*” accepts any target the disposable environment supplies.
    static func matches(_ expected: [String], _ actual: [String]) -> Bool {
        expected.count == actual.count && zip(expected, actual).allSatisfy { want, got in
            guard want.hasSuffix(":*") else { return want == got }
            let action = String(want.dropLast(2))
            return got == action || got.hasPrefix(action + ":")
        }
    }
    static func action(of key: String) -> String { key.components(separatedBy: ":").first ?? key }
    // GateModel's reservation key for a case's slot.
    static func actionKey(_ slot: String) -> String {
        guard let phrase = PhraseSlot(rawValue: slot) else { return slot }
        if let audio = VoiceAudioPhrase.allCases.first(where: { $0.slots.contains(phrase) }) { return audio.rawValue }
        if phrase == .switchAppPhrase || phrase == .openAppPhrase { return "app" }
        return phrase.rawValue
    }
}

// Generic two-command detector, standing in for history, Dot and zoom's own enums.
enum RegressionPair: CaseIterable, Hashable { case first, second }

struct RegressionOwners {
    let all: [PhrasePattern]
    let slots: [PhraseSlot: [PhrasePattern]]
    func of(_ slot: PhraseSlot) -> [PhrasePattern] { slots[slot] ?? [] }
    func pair(_ first: PhraseSlot, _ second: PhraseSlot) -> [RegressionPair: [PhrasePattern]] { [.first: of(first), .second: of(second)] }
    var video: [VideoCommand: [PhrasePattern]] { Dictionary(uniqueKeysWithValues: VideoCommand.allCases.map { ($0, of($0.slot)) }) }
    var music: [(slot: PhraseSlot, pattern: PhrasePattern)] {
        [PhraseSlot.pauseMusicPhrase, .playMusicPhrase].flatMap { slot in of(slot).map { (slot, $0) } }
    }
}

// The pure command families of GateModel.checkStandaloneWake, polled in its order and with its
// detector parameters, then started in word order (`started`). Values, apps, inputs, outputs,
// Show chat and custom scripts belong to the GateModel runner. — Claude Opus 5.5
struct RegressionPipeline {
    let owners: RegressionOwners
    var end = StandaloneWake(), wake = StandaloneWake(), next = StandaloneWake(), music = StandaloneWake()
    var showVoice = StandaloneWake(), transcription = StandaloneWake()
    // OI-187: every spoken Voice audio owner, including the combined Mute Chat / Unmute Chat.
    var audio = Dictionary(uniqueKeysWithValues: VoiceAudioPhrase.allCases.map { ($0, StandaloneWake()) })
    var video = VideoPhraseDetectors()
    var history = CommandPhraseDetectors<RegressionPair>(), dot = CommandPhraseDetectors<RegressionPair>(), zoom = CommandPhraseDetectors<RegressionPair>()
    var credits: [Double] = []
    init(owners: RegressionOwners) { self.owners = owners }

    mutating func level(_ level: Double, seconds: Double, at time: Double) {
        end.audio(level: level, seconds: seconds, at: time); wake.audio(level: level, seconds: seconds, at: time)
        next.audio(level: level, seconds: seconds, at: time); music.audio(level: level, seconds: seconds, at: time)
        showVoice.audio(level: level, seconds: seconds, at: time); transcription.audio(level: level, seconds: seconds, at: time)
        for action in VoiceAudioPhrase.allCases { audio[action, default: StandaloneWake()].audio(level: level, seconds: seconds, at: time) }
        video.audio(level: level, seconds: seconds, at: time); history.audio(level: level, seconds: seconds, at: time)
        dot.audio(level: level, seconds: seconds, at: time); zoom.audio(level: level, seconds: seconds, at: time)
    }
    mutating func update(_ text: String, at time: Double, timings: RegressionSpeech.Spans?) {
        // LITERAL POLICY: like GateModel, every owner (End, wake and Voice audio included) shares one
        // sequence built from the whole registry, which also resolves span ownership. — Claude Opus 5.5
        let sequence = DirectCommandSequence(text: text, timings: timings, patterns: owners.all)
        let clock = timings.map { SpeechOccurrenceTimings(spans: $0) }
        end.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
        wake.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
        for action in VoiceAudioPhrase.allCases { audio[action, default: StandaloneWake()].update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock) }
        video.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
        zoom.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
        music.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
        next.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
        history.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
        showVoice.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
        transcription.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
        dot.update(text, at: time, timings: timings, commandSequence: sequence, occurrenceTimings: clock)
    }
    private mutating func consumedWake(by slots: [PhraseSlot]) {
        wake.cancelPending(patterns: owners.of(.wakePhrase), endPatterns: slots.flatMap { owners.of($0) })
    }
    mutating func poll(at time: Double, ended: Bool, words: [String]) -> [(key: String, range: Range<Int>)] {
        var out: [(key: String, range: Range<Int>)] = []
        let endPatterns = owners.of(.sleepPhrase)
        if let first = endPatterns.first,
           end.poll(at: time, phrase: first.text, similar: first.similar, rejectNegated: true, ending: true, patterns: endPatterns, utteranceEnded: ended),
           let range = end.acceptedRange {
            for action in VoiceAudioPhrase.allCases {
                let entries = action.slots.flatMap { owners.of($0) }
                if !entries.isEmpty { audio[action, default: StandaloneWake()].cancelPending(patterns: entries, endPatterns: endPatterns) }
            }
            video.cancelPending(aliases: owners.video, endPatterns: endPatterns)
            zoom.cancelPending(aliases: owners.pair(.zoomInPhrase, .zoomOutPhrase), endPatterns: endPatterns)
            music.cancelPending(patterns: owners.music.map(\.pattern), endPatterns: endPatterns)
            next.cancelPending(patterns: owners.of(.nextTrackPhrase), endPatterns: endPatterns)
            history.cancelPending(aliases: owners.pair(.backPhrase, .forwardPhrase), endPatterns: endPatterns)
            showVoice.cancelPending(patterns: owners.of(.showVoicePhrase), endPatterns: endPatterns)
            transcription.cancelPending(patterns: owners.of(.showTranscriptionPhrase), endPatterns: endPatterns)
            dot.cancelPending(aliases: owners.pair(.callDotPhrase, .hangUpDotPhrase), endPatterns: endPatterns)
            wake.cancelPending(patterns: owners.of(.wakePhrase), endPatterns: endPatterns)
            return [("sleepPhrase", range)]
        }
        for accepted in video.poll(at: time, aliases: owners.video, directOnly: true, embeddedCommands: [.pause, .play], utteranceEnded: ended) {
            var key = accepted.command.slot.rawValue
            if accepted.command == .rewind {
                let seconds = owners.of(.rewindVideoPhrase).compactMap { pattern -> Int? in
                    if case .seconds(let value, _, _) = pattern.rewindArgument(in: words, range: accepted.range) { return value }
                    return nil
                }.first ?? 10 // A fresh profile's saved bare-phrase default.
                key += ":\(seconds)"
                credits.append(video.finalizationWait(.rewind, range: accepted.range))
            }
            consumedWake(by: [accepted.command.slot])
            out.append((key, accepted.range))
        }
        let nextPatterns = owners.of(.nextTrackPhrase)
        if let first = nextPatterns.first, next.poll(at: time, phrase: first.text, similar: first.similar, rejectNegated: true,
                                                     patterns: nextPatterns, directOnly: true, collectOccurrences: true, utteranceEnded: ended) {
            consumedWake(by: [.nextTrackPhrase])
            for occurrence in next.occurrences { out.append((PhraseSlot.nextTrackPhrase.rawValue, occurrence.words)) }
        }
        for accepted in history.poll(at: time, aliases: owners.pair(.backPhrase, .forwardPhrase), directOnly: true, utteranceEnded: ended) {
            let slot: PhraseSlot = accepted.command == .first ? .backPhrase : .forwardPhrase
            consumedWake(by: [slot]); out.append((slot.rawValue, accepted.range))
        }
        let musicPatterns = owners.music
        if let first = musicPatterns.first, music.poll(at: time, phrase: first.pattern.text, similar: first.pattern.similar,
                                                       patterns: musicPatterns.map(\.pattern), collectOccurrences: true, utteranceEnded: ended) {
            consumedWake(by: [.pauseMusicPhrase, .playMusicPhrase])
            for occurrence in music.occurrences {
                if let index = occurrence.patternIndex, musicPatterns.indices.contains(index) { out.append((musicPatterns[index].slot.rawValue, occurrence.words)) }
            }
        }
        for accepted in dot.poll(at: time, aliases: owners.pair(.callDotPhrase, .hangUpDotPhrase), directOnly: true, utteranceEnded: ended) {
            let slot: PhraseSlot = accepted.command == .first ? .callDotPhrase : .hangUpDotPhrase
            consumedWake(by: [slot]); out.append((slot.rawValue, accepted.range))
        }
        let voicePatterns = owners.of(.showVoicePhrase)
        if let first = voicePatterns.first, showVoice.poll(at: time, phrase: first.text, similar: first.similar, rejectNegated: true,
                                                           patterns: voicePatterns, directOnly: true, collectOccurrences: true, utteranceEnded: ended) {
            consumedWake(by: [.showVoicePhrase])
            for occurrence in showVoice.occurrences { out.append((PhraseSlot.showVoicePhrase.rawValue, occurrence.words)) }
        }
        let transcriptionPatterns = owners.of(.showTranscriptionPhrase)
        if let first = transcriptionPatterns.first, transcription.poll(at: time, phrase: first.text, similar: first.similar, rejectNegated: true,
                                                                       patterns: transcriptionPatterns, directOnly: true, collectOccurrences: true, utteranceEnded: ended) {
            consumedWake(by: [.showTranscriptionPhrase])
            for occurrence in transcription.occurrences { out.append((PhraseSlot.showTranscriptionPhrase.rawValue, occurrence.words)) }
        }
        for accepted in zoom.poll(at: time, aliases: owners.pair(.zoomInPhrase, .zoomOutPhrase), directOnly: true, utteranceEnded: ended) {
            let slot: PhraseSlot = accepted.command == .first ? .zoomInPhrase : .zoomOutPhrase
            consumedWake(by: [slot]); out.append((slot.rawValue, accepted.range))
        }
        // Every occurrence of every Voice audio action, in spoken order, as GateModel now reserves.
        var actions: [(action: VoiceAudioPhrase, range: Range<Int>)] = []
        for action in VoiceAudioPhrase.allCases {
            let entries = action.slots.flatMap { owners.of($0) }
            guard let first = entries.first,
                  audio[action, default: StandaloneWake()].poll(at: time, phrase: first.text, similar: true,
                                                                patterns: entries, collectOccurrences: true, utteranceEnded: ended) else { continue }
            for occurrence in audio[action]?.occurrences ?? [] { actions.append((action, occurrence.words)) }
        }
        if !actions.isEmpty {
            consumedWake(by: PhraseSlot.allCases.dropFirst(2).filter { !$0.controlsDesktop })
            for item in actions.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) { out.append((key: item.action.rawValue, range: item.range)) }
            return Self.started(out)
        }
        // As in GateModel, the wake is checked only after this frame's queued starts have run.
        var result = Self.started(out)
        let wakePatterns = owners.of(.wakePhrase)
        if let first = wakePatterns.first, wake.poll(at: time, phrase: first.text, similar: first.similar, patterns: wakePatterns, utteranceEnded: ended),
           let range = wake.acceptedRange { result.append((PhraseSlot.wakePhrase.rawValue, range)) }
        return result
    }
    // ORDER-R9 (Astra finding 4): GateModel polls each family in this order but starts every accepted
    // occurrence through the production SpokenStartQueue, in shared word order. The pipeline records
    // starts through the same queue type. UNRUN. — Claude Opus 5.5
    static func started(_ polled: [(key: String, range: Range<Int>)]) -> [(key: String, range: Range<Int>)] {
        var starts = SpokenStartQueue(), out: [(key: String, range: Range<Int>)] = []
        for item in polled { starts.add(at: item.range.lowerBound) { out.append(item) } }
        starts.drain()
        return out
    }
}

@main enum CommandRegressionTests {
    static let pureActions: Set<String> = Set([PhraseSlot.wakePhrase, .sleepPhrase, .pauseVideoPhrase, .playVideoPhrase,
        .rewindVideoPhrase, .rewindFivePhrase, .rewindTenPhrase, .pauseMusicPhrase, .playMusicPhrase, .nextTrackPhrase,
        .backPhrase, .forwardPhrase, .callDotPhrase, .hangUpDotPhrase, .showVoicePhrase, .showTranscriptionPhrase,
        .zoomInPhrase, .zoomOutPhrase].map(\.rawValue) + VoiceAudioPhrase.allCases.map(\.rawValue))
    static let knownActions: Set<String> = Set(PhraseSlot.allCases.filter { !$0.isRetiredWindowPreset }.map { RegressionSpeech.actionKey($0.rawValue) })
        .union(["customScript", "speakerOutput"])

    struct Result { var failures: [String] = []; var checks = 0; var executed = 0; var deferred = 0 }

    static func main() {
        let arguments = CommandLine.arguments
        let path = arguments.count > 1 ? arguments[1] : "Tests/Fixtures/CommandRegressions.json"
        let inventory: CommandRegressionInventory
        do { inventory = try JSONDecoder().decode(CommandRegressionInventory.self, from: Data(contentsOf: URL(fileURLWithPath: path))) }
        catch { fatalError("CommandRegressions.json is unreadable: \(error)") }

        // The shipped stock registry exactly as a fresh profile seeds it.
        let suite = "hchat.command-regressions.\(ProcessInfo.processInfo.processIdentifier)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        PhraseList.seedDefaults(in: defaults)
        let aliases = PhraseList.decode(defaults.object(forKey: PhraseList.defaultsKey))
        let configuration = PhraseConfiguration(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map {
            ($0, [$0.savedValue(in: defaults)] + (aliases[$0] ?? []))
        }))
        defaults.removePersistentDomain(forName: suite)
        let active = PhraseSlot.allCases.filter { !$0.isRetiredWindowPreset }
        func owners(_ saved: [String: [String]]) -> RegressionOwners {
            let dictionaries = PhraseDictionaries(savedByTrigger: saved, active: configuration)
            let slots = Dictionary(uniqueKeysWithValues: active.map { slot in
                (slot, configuration.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: dictionaries) })
            })
            return RegressionOwners(all: active.flatMap { slots[$0] ?? [] }, slots: slots)
        }
        let stock = owners([:])

        let result = evaluate(inventory, active: active, owners: owners, stock: stock)
        var failures = result.failures

        // 5. Mutation self-test: the same gate must reject a removed outcome and an amount made
        // invalid without changing the case's ID or tags.
        if let index = inventory.cases.firstIndex(where: { $0.id == "RW-05" }) {
            var dropped = inventory; dropped.cases[index].expect = nil
            var invalid = inventory; invalid.cases[index].text = "Rewind video by 4000 seconds"
            for (label, mutated) in [("removed expected outcome", dropped), ("invalid amount, same ID and tags", invalid)] {
                let detected = evaluate(mutated, active: active, owners: owners, stock: stock).failures.contains { $0.hasPrefix("RW-05") }
                if !detected { failures.append("Mutation self-test: the gate accepted RW-05 with a \(label)") }
            }
        } else { failures.append("Mutation self-test: RW-05 is missing") }

        if !failures.isEmpty {
            for failure in failures { print("FAIL " + failure) }
            fflush(stdout)
            fatalError("\(failures.count) command regression failures across \(result.checks) checks")
        }
        print("Command regressions: \(inventory.cases.count) fixtures; \(result.executed) executed here and \(result.deferred) deferred to the GateModel runner; \(result.checks) checks passed; mutation self-test detected 2 of 2; no live action")
    }

    static func evaluate(_ inventory: CommandRegressionInventory, active: [PhraseSlot],
                         owners: ([String: [String]]) -> RegressionOwners, stock: RegressionOwners) -> Result {
        var result = Result()
        func check(_ condition: Bool, _ message: @autoclosure () -> String) {
            result.checks += 1
            if !condition { result.failures.append(message()) }
        }
        check(inventory.schema == 2, "Inventory: schema must be 2")

        // 1. Schema, owner rules and coverage.
        var ids = Set<String>()
        for item in inventory.cases {
            let id = item.id
            check(ids.insert(id).inserted, "\(id): duplicate regression id")
            check(PhraseSlot(rawValue: item.slot) != nil || ["customScript", "speakerOutput"].contains(item.slot), "\(id): unknown slot \(item.slot)")
            check(["positive", "negative"].contains(item.polarity), "\(id): polarity must be positive or negative")
            check(!PhraseMatcher.words(item.text).isEmpty, "\(id): empty text")
            guard let expect = item.expect else { check(false, "\(id): every fixture needs an executable expect"); continue }
            check(["video", "fixed", "integration"].contains(expect.owner), "\(id): unknown owner \(expect.owner)")
            let actions = expect.dispatch.map(RegressionSpeech.action(of:))
            for action in actions { check(knownActions.contains(action), "\(id): unknown dispatch action \(action)") }
            let slotAction = RegressionSpeech.actionKey(item.slot)
            if item.polarity == "positive" {
                check(actions.contains(slotAction), "\(id): a positive must dispatch its own action \(slotAction)")
            } else {
                check(!actions.contains(slotAction), "\(id): a negative must not dispatch \(slotAction)")
                check(!(expect.refusal ?? "").isEmpty, "\(id): a negative needs a refusal reason")
            }
            if expect.dispatch.isEmpty { check(!(expect.refusal ?? "").isEmpty, "\(id): a zero-action fixture needs a refusal reason") }
            if let repeats = expect.repeats { check((2...100).contains(repeats), "\(id): repeats must be 2–100") }
            if let progress = expect.progress { check(progress > 0 && (expect.owner == "video" || expect.owner == "integration"), "\(id): progress belongs to a video or isolated admission case") }
            if expect.credit != nil { check(expect.progress != nil, "\(id): credit needs progress") }
            let pure = expect.owner != "integration"
            if pure {
                check(actions.allSatisfy { pureActions.contains($0) },"\(id): \(expect.owner) cases can only expect pure command actions")
                check(item.setup?.speakers == nil && item.setup?.inputs == nil && item.setup?.custom == nil, "\(id): device/custom setup needs the GateModel runner")
                let ranges = (expect.ranges ?? []).compactMap(RegressionSpeech.range)
                check(ranges.count == (expect.ranges ?? []).count, "\(id): malformed range")
                check(ranges.count == expect.dispatch.count, "\(id): \(expect.owner) cases need one exact range per dispatch")
                check(!expect.dispatch.contains { $0.hasSuffix(":*") }, "\(id): pure cases expect exact targets")
            }
        }
        let coverage = active.map(\.rawValue) + ["customScript", "speakerOutput"]
        for slot in coverage {
            let owned = inventory.cases.filter { $0.slot == slot && $0.expect != nil }
            let action = RegressionSpeech.actionKey(slot)
            check(owned.contains { $0.polarity == "positive" && $0.expect!.dispatch.map(RegressionSpeech.action(of:)).contains(action) },
                  "Coverage: \(slot) has no positive fixture dispatching \(action)")
            check(owned.contains { $0.polarity == "negative" && !($0.expect!.refusal ?? "").isEmpty },
                  "Coverage: \(slot) has no refusing negative fixture")
        }
        for (slot, tags) in inventory.valueSlots {
            let owned = inventory.cases.filter { $0.slot == slot }.flatMap { $0.tags ?? [] }
            for tag in tags { check(owned.contains(tag), "Coverage: value command \(slot) lacks a “\(tag)” fixture") }
        }
        for incident in inventory.requiredIncidents {
            check(inventory.cases.contains { $0.id == incident && $0.expect != nil }, "Coverage: required incident fixture \(incident) is missing or has no expect")
        }

        for item in inventory.cases {
            guard let expect = item.expect else { continue }
            let id = item.id, text = RegressionSpeech.plain(item.text), words = PhraseMatcher.words(text)
            let saved = item.setup?.dictionaries ?? [:]
            let caseOwners = saved.isEmpty ? stock : owners(saved)
            // 2. Highlight, through the production renderer.
            if let highlight = item.highlight {
                let runs = PhraseHighlights.runs(in: text, phrase: "", similar: true, patterns: caseOwners.all)
                let coloured = runs.filter { $0.kind != nil }.map(\.text)
                check(coloured == highlight, "\(id) highlight: expected \(highlight), got \(coloured) for “\(text)”")
                if let arguments = item.arguments {
                    let shown = runs.filter(\.argument).map(\.text)
                    check(shown == arguments, "\(id) arguments: expected \(arguments), got \(shown) for “\(text)”")
                }
            }
            // 4. GateModel-only families are deferred, never silently dropped.
            guard expect.owner != "integration" else { result.deferred += 1; continue }
            // 3. Execute through GateModel's pure detector configuration.
            let spans = RegressionSpeech.spans(item.text)
            check(spans.map(\.word) == words, "\(id): fixture tokenization")
            let untimed = item.untimed == true, final = item.final == true
            var pipeline = RegressionPipeline(owners: caseOwners)
            var dispatched: [(key: String, range: Range<Int>)] = [], time = 1.0
            // Earlier partial hypotheses, then the case text, each as one GateModel frame.
            for frame in (item.frames ?? []) + [item.text] {
                let frameText = RegressionSpeech.plain(frame), frameSpans = RegressionSpeech.spans(frame)
                pipeline.level(0.2, seconds: 0.1, at: untimed ? 0 : (frameSpans.last?.end ?? 1))
                pipeline.update(frameText, at: time, timings: untimed ? nil : frameSpans)
                dispatched += pipeline.poll(at: time, ended: false, words: PhraseMatcher.words(frameText))
                time += 1
            }
            if let progress = expect.progress {
                check(dispatched.isEmpty, "\(id): the amount must be held before decoded progress, got \(dispatched.map(\.key))")
                pipeline.level(0.2, seconds: 0.1, at: (spans.last?.end ?? 1) + progress)
                dispatched += pipeline.poll(at: time, ended: false, words: words)
            } else if final {
                dispatched += pipeline.poll(at: time, ended: true, words: words)
            }
            var replays = 0
            for frame in 1...50 { replays += pipeline.poll(at: time + Double(frame), ended: final, words: words).count }
            result.executed += 1
            let keys = dispatched.map(\.key)
            check(RegressionSpeech.matches(expect.dispatch, keys), "\(id) dispatch: expected \(expect.dispatch), got \(keys) for “\(text)”")
            let ranges = dispatched.map { "\($0.range.lowerBound)..<\($0.range.upperBound)" }
            check(ranges == (expect.ranges ?? []), "\(id) ranges: expected \(expect.ranges ?? []), got \(ranges)")
            check(replays == 0, "\(id): \(replays) replays across 50 unchanged frames")
            if let credit = expect.credit {
                let actual = pipeline.credits.first ?? -1
                check(abs(actual - credit) < 1e-6, "\(id) credit: expected \(credit) s, got \(actual) s")
            }
        }
        check(result.executed + result.deferred == inventory.cases.filter { $0.expect != nil }.count, "Inventory: every case is executed or deferred")
        return result
    }
}

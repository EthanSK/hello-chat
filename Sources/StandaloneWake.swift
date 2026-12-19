import Foundation

// Ethan's successive "Go back, go forth, go forward" requests can share one ASR
// context. Derive complete command chains once per text update. Found by
// GPT-6.1 Sol and Claude Opus 5.5; fixed by GPT-6.1 Sol. — GPT-6.1 Sol
//
// LITERAL POLICY (Ethan, 6 December 2026, app-wide): every complete enabled phrase counts
// where it occurs in the recognized stream, in spoken order. Quotation, negation, reports,
// surrounding conversation, filler lists, punctuation and acoustic sentence boundaries no
// longer decide whether a command counts. This sequence therefore only (1) records completed
// command and argument ranges, so a unitless amount or a repeat count can be closed by a
// following complete command, and (2) resolves competing owners of the same words once for
// every detector: exact before approximate on the same span, a longer complete target over
// a shorter one it contains, and zero effects plus a visible conflict for a real tie between
// different actions, independent of enumeration order. The former sentence-root walk,
// protected-lead governor, copula/opener lists and cropped-lead flag are removed, not renamed.
// Consequence: quoted, negated, reported or played-back phrases can now act. — Claude Opus 5.5
struct DirectCommandSequence {
    // Argument grammar only: words that may separate a unitless amount or a repeat count from
    // the following complete command (“Rewind video twenty and play video”). They never decide
    // whether a command counts. Formerly the courtesy-opener and hesitation lists. — Claude Opus 5.5
    static let argumentJoiners: Set<String> = ["please", "can", "could", "would", "will", "you", "kindly", "just",
        "okay", "ok", "now", "and", "then", "um", "uh", "erm", "er", "well"]

    enum Ownership: Equatable { case owned, elsewhere, conflict }
    // R9 (Astra finding 2): a complete parsed value as its own parser reports it: the full span,
    // the trigger words that started it, the registered owner of that trigger and whether the
    // trigger is the registered wording (exact) or an approximate spelling. — Claude Opus 5.5
    struct Argument: Equatable {
        let range: Range<Int>
        let trigger: Range<Int>
        let owner: String
        let exact: Bool
    }
    private enum State { case won, lost, conflicted }
    private struct Candidate { let range: Range<Int>; let owner: String; let rank: Int; var state = State.won }

    private(set) var repeatBoundaries = Set<Int>()
    private(set) var ending = CommandEnding()
    private(set) var timingCandidates: [CommandTimingCandidate] = []
    private(set) var savedRewindCandidates: [CommandTimingCandidate] = []
    private let completedRanges: Set<Range<Int>>
    private let starts: [Int]
    private let resolved: [Candidate]
    private let unfinishedLongerRanges: Set<Range<Int>>
    private let refusedArguments: [Argument]
    // `completeArguments` are untyped ranges (older callers and tests); `arguments` carry their
    // parser's real owner. GateModel supplies only typed arguments. — Claude Opus 5.5
    init(text: String, timings: [(word: String, start: Double, end: Double)]? = nil, patterns: [PhrasePattern],
         completeArguments: [Range<Int>] = [], arguments: [Argument] = [], refusing: [Argument] = [], timing: Set<String> = [], additional: [Range<Int>] = [], counts: Set<String> = [],
         utteranceStart: Int? = nil, rejectionWords: CommandRejectionWords? = nil, utteranceEnded: Bool = false) {
        let words = StandaloneWake.tokenize(text).0
        var delimiters: [Range<Int>: Set<String>] = [:]
        var matches: [Int: Int] = [:]
        var timingOwners: [Range<Int>: [String: (key: String, exact: Bool)]] = [:]
        func rememberTimingOwner(_ pattern: PhrasePattern, range: Range<Int>) {
            let exact = words[range].elementsEqual(PhraseMatcher.words(pattern.text))
            if let previous = timingOwners[range]?[pattern.ownerKey], previous.exact || !exact { return }
            timingOwners[range, default: [:]][pattern.ownerKey] = (pattern.endKey, exact)
        }
        func valid(_ range: Range<Int>) -> Bool { range.lowerBound >= 0 && range.upperBound <= words.count && !range.isEmpty }
        let typedArguments = arguments.filter { valid($0.range) && valid($0.trigger) && $0.range.lowerBound == $0.trigger.lowerBound
            && $0.trigger.upperBound <= $0.range.upperBound && !$0.owner.isEmpty }
        refusedArguments = refusing.filter { typedArguments.contains($0) }
        let untypedArguments = completeArguments.filter(valid)
        let validArguments = untypedArguments + typedArguments.map(\.range)
        for range in validArguments {
            matches[range.lowerBound] = max(matches[range.lowerBound] ?? 0, range.upperBound)
        }
        var followingCommandCandidates: [Range<Int>: Set<String>] = [:]
        var savedRewinds: [Range<Int>: Set<String>] = [:]
        var shortTargets: [Range<Int>: String] = [:]
        var targetPrefixes: [Range<Int>: String] = [:]
        let gaps = Set(DesktopSpeechBoundaries.indices(words: words, timings: timings, gap: DesktopSpeechBoundaries.commandGapSeconds))
        // Resolve ownership and chain boundaries from a single scan of this exact
        // recognition frame. Only rewind has a second, stricter duration grammar.
        // No candidate, word time or decision is shared with the next frame.
        var occurrences: [(pattern: PhrasePattern, range: Range<Int>)] = []
        for pattern in patterns {
            let potential = pattern.matches(in: words, timings: timings, commandContinuation: { _ in true })
            for hit in potential { occurrences.append((pattern, hit.start..<hit.end)) }
            guard pattern.separatesDirectCommands else { continue }
            if pattern.isWidthPreset {
                for match in potential {
                    let range = match.start..<match.end
                    followingCommandCandidates[range, default: []].insert(pattern.ownerKey)
                    rememberTimingOwner(pattern, range: range)
                }
            }
            if pattern.isRewindArgumentOwner {
                // REGRESSION RW-02/RW-03: a unitless amount closed only by the validated next
                // command joins the chain, resolved backwards like width presets. A bare
                // rewind is never closed this way. — Claude Opus 5.5
                for match in potential {
                    let range = match.start..<match.end
                    if case .seconds(_, let end, false) = pattern.rewindArgument(in: words, range: range),
                       end < words.count, !RewindDuration.invalidPunctuation(text, words: words, range: range,
                        amountStart: pattern.rewindAmountStart(in: words, range: range)) {
                        followingCommandCandidates[range, default: []].insert(pattern.ownerKey)
                        rememberTimingOwner(pattern, range: range)
                    }
                }
            }
            let standalone = pattern.isRewindArgumentOwner ? pattern.matches(in: words, timings: timings) : potential
            for match in standalone {
                // A spoken duration is complete with its unit or a genuine measured word gap.
                // A saved-distance rewind can also be closed by the full snapshot's next owner.
                // Retain it separately until that owner and adjacency are known. — GPT-6.2 Sol
                let range = match.start..<match.end
                if let argument = pattern.rewindArgument(in: words, range: range) {
                    switch argument {
                    case .seconds(_, let end, let unit) where unit || gaps.contains(end): break
                    case .bare where timing.contains(pattern.endKey)
                        && !pattern.awaitsCustomRewindContinuation(words, range: range)
                        && !RewindDuration.invalidPunctuation(text, words: words, range: range,
                            amountStart: pattern.rewindAmountStart(in: words, range: range)):
                        savedRewinds[range, default: []].insert(pattern.ownerKey)
                        rememberTimingOwner(pattern, range: range)
                        continue
                    default: continue
                    }
                }
                matches[match.start] = max(matches[match.start] ?? 0, match.end)
                if pattern.acceptsSpecificTarget { targetPrefixes[range] = pattern.ownerKey }
                if range.upperBound == words.count, timing.contains(pattern.endKey),
                   pattern.acceptsSpecificTarget || pattern.isBareSpeakerRestore(words[range]) {
                    shortTargets[range] = pattern.ownerKey
                    rememberTimingOwner(pattern, range: range)
                }
                if (!timing.isEmpty || rejectionWords != nil), pattern.registeredSlot != .switchInputPhrase,
                   !pattern.isBareSpeakerRestore(words[match.start..<match.end]),
                   !(pattern.isRewindCommand && RewindDuration.invalidPunctuation(text, words: words,
                        range: match.start..<match.end, amountStart: pattern.rewindAmountStart(in: words, range: match.start..<match.end))) {
                    delimiters[match.start..<match.end, default: []].insert(pattern.ownerKey)
                    rememberTimingOwner(pattern, range: match.start..<match.end)
                }
            }
        }
        // A complete next command ends a unitless argument; resolve backwards so two
        // adjacent presets work without treating “half baked” as a command. — GPT-6.1 Sol
        var followingCommandStarts: [Range<Int>: Int] = [:]
        for candidate in followingCommandCandidates.keys.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            var next = candidate.upperBound
            if case .value(_, let used) = CommandRepetition.count(in: words, after: next) { next += used }
            while next < words.count && Self.argumentJoiners.contains(words[next]) { next += 1 }
            if matches[next] != nil {
                matches[candidate.lowerBound] = max(matches[candidate.lowerBound] ?? 0, candidate.upperBound)
                followingCommandStarts[candidate] = next
            }
        }
        // Every complete match is a completed range wherever it occurs; no sentence root,
        // opener or governor decides it. A bare count after a command is that command's
        // repeat only when a complete next command closes it. — Claude Opus 5.5
        var found = Set<Range<Int>>()
        for (start, end) in matches where end > start {
            found.insert(start..<end)
            if case .value(_, let used) = CommandRepetition.count(in: words, after: end, followedByCommand: { offset in
                var next = offset
                while next < words.count && Self.argumentJoiners.contains(words[next]) { next += 1 }
                return matches[next] != nil
            }) {
                repeatBoundaries.insert(end + used)
            }
        }
        completedRanges = found
        starts = found.map(\.lowerBound).sorted()
        let candidates = Self.resolve(words: words, occurrences: occurrences,
                                      arguments: untypedArguments, typed: typedArguments)
        resolved = candidates
        // F2: an enabled longer literal can still own a currently complete shorter prefix.
        // Use the registry's real spellings and articulation clock, never an opener/target list
        // or a new timer. A final or an incompatible next word releases the shorter command.
        // Found by Claude Fable 5.2. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        // Usually there is no complete trigger at all. Only construct longer
        // spelling candidates if a winning, timely partial actually needs them.
        var forms: [(owner: String, compact: String, span: Int)]?
        unfinishedLongerRanges = Set(candidates.compactMap { candidate in
            guard !utteranceEnded, case .won = candidate.state,
                  PhraseMatcher.closeInTime(start: candidate.range.lowerBound, end: words.count, tokens: words, timings: timings) else { return nil }
            // Alternative spellings are one occurrence. Wait for a different
            // action or an explicit target like the Codex in “Stop mic light Codex”.
            if forms == nil {
                forms = patterns.flatMap { pattern in
                    PhraseMatcher.knownSpellings(for: pattern.text, similar: pattern.similar,
                        ending: pattern.ending, dictionaries: pattern.dictionaries).map { form in
                        let tokens = PhraseMatcher.words(form)
                        return (pattern.ownerKey, tokens.joined(), PhraseMatcher.maximumMatchSpan(
                            expected: tokens, similar: false, ending: false, dictionaries: .init()))
                    }
                }
            }
            let mayExtend = targetPrefixes[candidate.range] == candidate.owner
            let literal = (forms ?? []).contains { (mayExtend || $0.owner != candidate.owner) && PhraseMatcher.literalPrefix(words[candidate.range.lowerBound...],
                compact: $0.compact, maximumSpan: $0.span) == .partial }
            guard literal else { return nil }
            return candidate.range
        })
        ending = CommandEnding(enabled: timing, counts: counts, words: words,
                               utteranceStart: utteranceStart, rejectionWords: rejectionWords)
        if !timing.isEmpty || rejectionWords != nil {
            for item in typedArguments { delimiters[item.range, default: []].insert(item.owner) }
            var completeStarts = Set<Int>()
            var completedOwners: [Range<Int>: Set<String>] = [:]
            for candidate in candidates.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
                guard case .won = candidate.state,
                      !unfinishedLongerRanges.contains(candidate.range),
                      !refusedArguments.contains(where: { $0.owner == candidate.owner && $0.range == candidate.range })
                else { continue }
                let closesOnNext = followingCommandCandidates[candidate.range]?.contains(candidate.owner) == true
                    && followingCommandStarts[candidate.range].map(completeStarts.contains) == true
                guard delimiters[candidate.range]?.contains(candidate.owner) == true || closesOnNext else { continue }
                completeStarts.insert(candidate.range.lowerBound)
                completedOwners[candidate.range, default: []].insert(candidate.owner)
            }
            timingCandidates = candidates.compactMap { candidate in
                guard completedOwners[candidate.range]?.contains(candidate.owner) == true else { return nil }
                // Play and Pause music can share an effect owner while keeping their own
                // settings and phrases. Match the same slot as the detector for these words.
                // Found and fixed by GPT-6.2 Sol.
                guard let key = timingOwners[candidate.range]?[candidate.owner]?.key
                    ?? patterns.first(where: { $0.ownerKey == candidate.owner })?.endKey else { return nil }
                return CommandTimingCandidate(key: key, range: candidate.range)
            }
            savedRewindCandidates = candidates.compactMap { candidate in
                guard case .won = candidate.state, !unfinishedLongerRanges.contains(candidate.range),
                      savedRewinds[candidate.range]?.contains(candidate.owner) == true,
                      let owner = timingOwners[candidate.range]?[candidate.owner] else { return nil }
                return CommandTimingCandidate(key: owner.key, range: candidate.range)
            }
            let full = timingCandidates + additional.filter(valid).map { CommandTimingCandidate(key: "", range: $0) }
            let repetitionText = CommandRepetition.tokens(text)
            ending = CommandEnding(enabled: timing, counts: counts, words: repetitionText.words,
                starts: Set(full.map { $0.range.lowerBound }), completed: full,
                repeatBoundaries: repetitionText.boundaries.union(repeatBoundaries), invalidCounts: repetitionText.invalidCounts,
                utteranceStart: utteranceStart, rejectionWords: rejectionWords)
            // A short command waiting for a possible target still needs the
            // ordinary quiet-tail timer if no more words arrive.
            ending.shortTarget = candidates.compactMap { candidate -> CommandTimingCandidate? in
                guard case .won = candidate.state, shortTargets[candidate.range] == candidate.owner,
                      let key = timingOwners[candidate.range]?[candidate.owner]?.key else { return nil }
                return CommandTimingCandidate(key: key, range: candidate.range)
            }.first
        }
    }
    func awaitsLongerPhrase(over range: Range<Int>) -> Bool { unfinishedLongerRanges.contains(range) }
    mutating func setEnding(_ value: CommandEnding) { ending = value }

    // Collect every enabled candidate once, then decide ownership without depending on the
    // order of patterns or detectors. Rank: 2 exact phrase, 1 exact trigger with a parsed
    // argument, 0 approximate (dictionary, split or fuzzy) spelling. — Claude Opus 5.5
    private static func resolve(words: [String], occurrences: [(pattern: PhrasePattern, range: Range<Int>)],
                                arguments: [Range<Int>], typed: [Argument]) -> [Candidate] {
        var candidates: [Candidate] = []
        func add(_ range: Range<Int>, _ owner: String, _ rank: Int) {
            if let index = candidates.firstIndex(where: { $0.range == range && $0.owner == owner }) {
                if candidates[index].rank < rank { candidates[index] = Candidate(range: range, owner: owner, rank: rank) }
            } else { candidates.append(Candidate(range: range, owner: owner, rank: rank)) }
        }
        func rank(_ phrase: [String], _ range: Range<Int>) -> Int {
            guard !phrase.isEmpty, range.count >= phrase.count,
                  words[range.lowerBound..<(range.lowerBound + phrase.count)].elementsEqual(phrase) else { return 0 }
            return range.count == phrase.count ? 2 : 1
        }
        var triggers: [(range: Range<Int>, owner: String, phrase: [String])] = []
        for (pattern, range) in occurrences {
            let phrase = PhraseMatcher.words(pattern.text)
            guard !phrase.isEmpty else { continue }
            add(range, pattern.ownerKey, rank(phrase, range))
            triggers.append((range, pattern.ownerKey, phrase))
        }
        // R9 (Astra finding 2): a complete value belongs to the owner its own parser reports,
        // never to whichever same-start trigger happened to be enumerated first (a Pause video
        // alias “Set” must not inherit “Set volume 40”). Exact registered trigger wording ranks 1,
        // a dictionary spelling 0. Found by GPT-6.2 Astra; fixed by Claude Opus 5.5. — Claude Opus 5.5
        for argument in typed { add(argument.range, argument.owner, argument.exact ? 1 : 0) }
        // Untyped ranges (older callers): the longest registered trigger starting there, every
        // owner of that length, so the result never depends on pattern order. An equal claim
        // stays an honest conflict.
        for range in arguments {
            let fitting = triggers.filter { $0.range.lowerBound == range.lowerBound && $0.range.upperBound <= range.upperBound }
            guard let longest = fitting.map(\.range.upperBound).max() else { continue }
            for trigger in fitting where trigger.range.upperBound == longest {
                add(range, trigger.owner, rank(trigger.phrase, range) > 0 ? 1 : 0)
            }
        }
        func contains(_ outer: Range<Int>, _ inner: Range<Int>) -> Bool {
            outer.lowerBound <= inner.lowerBound && inner.upperBound <= outer.upperBound
        }
        func beats(_ a: Candidate, _ b: Candidate) -> Bool {
            if a.range == b.range { return a.rank > b.rank }
            if contains(a.range, b.range) { return true }   // A longer complete target owns its prefix.
            if contains(b.range, a.range) { return false }
            return a.rank > b.rank                          // Partial overlap: exact beats approximate.
        }
        func competes(_ i: Int, _ j: Int) -> Bool {
            i != j && candidates[i].owner != candidates[j].owner && candidates[i].range.overlaps(candidates[j].range)
        }
        // REGRESSION G2 (R12; Gemini 4 Neon, reproduced in all six orders by GPT-6.2 Astra's R10
        // witness; owning tests Tests/ValueOwnershipTests.swift OI197, OI197-E and G2-*). One shared
        // decision over every enabled candidate, as before; only how losses propagate changed.
        //
        // History. OI197 (Astra post-delivery trace and r10 01:32 finding): containment first,
        // then rank, can form a cycle on one span (a dictionary spelling contains an exact alias,
        // that alias outranks a parsed value, and the value outranks the spelling where they
        // partly overlap), so every candidate lost and ownership answered “owned” for all of
        // them. R10 turned every loss not settled by a direct survivor into a conflict. That also
        // blocked two acyclic shapes: (1) a chain where A beats B by containment and E beats A
        // by rank: B's only defeater A has itself lost to a real winner, yet B became a
        // conflict; (2) an action X whose same-action neighbour X' ties a different action Y on
        // other words: X' and Y are a real tie, but X's own words are uncontested, yet X read
        // the neighbour's conflict.
        //
        // Rule now (grounded labelling of the “attacks” graph, order independent):
        //   • j attacks i when they compete (different actions, overlapping words) and i does not
        //     beat j: either j beats i, or the two tie (a tie attacks both ways).
        //   • A candidate on a genuine cycle of attacks (its strongly connected component has
        //     more than one member; every tie is such a cycle) can never win. It is lost when a
        //     winner attacks it, and otherwise stays a conflict. An outside winner that defeats
        //     one member does NOT free the rest of the cycle (OI197-E stays blocked).
        //   • Any other candidate wins once every attacker has lost, and loses as soon as one
        //     attacker wins. Whatever is still undecided (attacked only by conflicts) is a
        //     conflict: zero effects for its words, reported as rejected_conflict.
        // So two different actions whose candidates overlap can never both win; a defeated
        // acyclic bridge no longer suppresses an uncontested action; a range with no registered
        // overlap stays owned. Cost: O(n²) to build the graph, O(n + e) for the components
        // (Tarjan) and at most n passes of the labelling, O(n³) worst case for n candidates in one
        // context; not profiled (performance remains unmeasured). Found by Gemini 4 Neon (G2) and
        // GPT-6.2 Astra; fixed by Claude Opus 5.5. UNRUN. — Claude Opus 5.5
        let indices = candidates.indices
        var attackers = Array(repeating: [Int](), count: candidates.count)
        var attacks = Array(repeating: [Int](), count: candidates.count)
        for i in indices {
            for j in indices where competes(i, j) && !beats(candidates[i], candidates[j]) {
                attackers[i].append(j); attacks[j].append(i)
            }
        }
        // Tarjan's strongly connected components; a member of a component of size > 1 is cyclic.
        var cyclic = Array(repeating: false, count: candidates.count)
        var order = Array(repeating: -1, count: candidates.count), low = Array(repeating: 0, count: candidates.count)
        var onStack = Array(repeating: false, count: candidates.count), stack: [Int] = [], counter = 0
        func visit(_ v: Int) {
            order[v] = counter; low[v] = counter; counter += 1
            stack.append(v); onStack[v] = true
            for w in attacks[v] {
                if order[w] < 0 { visit(w); low[v] = min(low[v], low[w]) }
                else if onStack[w] { low[v] = min(low[v], order[w]) }
            }
            guard low[v] == order[v] else { return }
            var component: [Int] = []
            while let w = stack.popLast() {
                onStack[w] = false; component.append(w)
                if w == v { break }
            }
            if component.count > 1 { component.forEach { cyclic[$0] = true } }
        }
        for v in indices where order[v] < 0 { visit(v) }
        enum Label { case undecided, won, lost }
        var label = Array(repeating: Label.undecided, count: candidates.count)
        var changed = true
        while changed {
            changed = false
            for i in indices where label[i] == .undecided {
                if attackers[i].contains(where: { label[$0] == .won }) { label[i] = .lost; changed = true }
                else if !cyclic[i], attackers[i].allSatisfy({ label[$0] == .lost }) { label[i] = .won; changed = true }
            }
        }
        for i in indices {
            switch label[i] {
            case .won: candidates[i].state = .won
            case .lost: candidates[i].state = .lost
            case .undecided: candidates[i].state = .conflicted
            }
        }
        return candidates
    }

    // One detector's candidate under the shared decision. A range that no registered
    // candidate overlaps (for example a test-local pattern) stays owned; a loss that no
    // surviving candidate on the same words settles is a conflict (resolve, OI197). — Claude Opus 5.5
    // R12 G2: a registered candidate answers with its own decision, so a same-action neighbour's
    // tie on other words no longer turns this candidate's uncontested words into a conflict. Any
    // other range (an unregistered probe, a relocated repeat) keeps the overlap rule below.
    // — Claude Opus 5.5
    func ownership(of range: Range<Int>, owner: String) -> Ownership {
        if refusedArguments.contains(where: { $0.owner == owner && $0.range == range }) { return .conflict }
        if let own = resolved.first(where: { $0.range == range && $0.owner == owner }) {
            switch own.state {
            case .won: return .owned
            case .lost: return .elsewhere
            case .conflicted: return .conflict
            }
        }
        var conflict = false
        for candidate in resolved where candidate.range.overlaps(range) {
            if candidate.state == .won && candidate.owner != owner { return .elsewhere }
            if candidate.state == .conflicted { conflict = true }
        }
        return conflict ? .conflict : .owned
    }
    func contains(_ range: Range<Int>) -> Bool { completedRanges.contains(range) }
    // First completed command starting at or after `end`.
    func after(_ end: Int) -> Int? {
        var lower = 0, upper = starts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if starts[middle] < end { lower = middle + 1 } else { upper = middle }
        }
        return lower < starts.count ? starts[lower] : nil
    }
}

// R9 (GPT-6.2 Astra finding 4): one recognition frame's accepted command starts. Each family's
// detector is polled first (detector state only); every reservation and handler start is then run
// here in shared word order, stable for equal positions (polling order), so “Pause music next
// track” and “Next track pause music” start in opposite orders. It neither waits nor retries, and
// owns no sender, target, receipt or lifecycle rule. — Claude Opus 5.5
struct SpokenStartQueue {
    private var items: [(position: Int, order: Int, run: () -> Void)] = []
    // R12 F3-ORDER: the words of each built-in start queued with its range. A saved-phrase
    // occurrence overlapping one of them keeps the existing precedence (the built-in claimed those
    // words first when customs ran after the frame), now decided before the one drain instead of by
    // running later. — Claude Opus 5.5
    private(set) var coveredRanges: [Range<Int>] = []
    var isEmpty: Bool { items.isEmpty }
    var positions: [Int] { items.sorted { ($0.position, $0.order) < ($1.position, $1.order) }.map { $0.position } }
    mutating func add(at position: Int, _ run: @escaping () -> Void) {
        items.append((position, items.count, run))
    }
    mutating func add(covering range: Range<Int>, _ run: @escaping () -> Void) {
        coveredRanges.append(range)
        add(at: range.lowerBound, run)
    }
    func overlapsQueued(_ range: Range<Int>) -> Bool { coveredRanges.contains { $0.overlaps(range) } }
    // One pass in word order. The queue is emptied first, so a start can never run twice.
    mutating func drain() {
        let ordered = items.sorted { ($0.position, $0.order) < ($1.position, $1.order) }
        items.removeAll(); coveredRanges.removeAll()
        for item in ordered { item.run() }
    }
}

// Fixed-phrase commands outside Voice (browser video, zoom) share these rules: one occurrence
// counter per command, shared literal ownership, and consumption independent of the action.
struct CommandPhraseDetectors<Command: CaseIterable & Hashable> {
    private var detectors = Dictionary(uniqueKeysWithValues: Command.allCases.map { ($0, StandaloneWake()) })
    // Different keyword spellings can be a revision of the same audio ("five" becoming "ten").
    private var usedOccurrences: [(Command, StandaloneWake.Occurrence)] = []
    mutating func reset() {
        usedOccurrences.removeAll()
        for command in Command.allCases { detectors[command] = StandaloneWake() }
    }
    mutating func audio(level: Double, seconds: Double, at time: Double? = nil) {
        for command in Command.allCases { detectors[command, default: StandaloneWake()].audio(level: level, seconds: seconds, at: time) }
    }
    mutating func update(_ text: String, at time: Double, timings: [(word: String, start: Double, end: Double)]? = nil,
                         commandSequence: DirectCommandSequence? = nil, occurrenceTimings: SpeechOccurrenceTimings? = nil) {
        for command in Command.allCases { detectors[command, default: StandaloneWake()].update(text, at: time, timings: timings, commandSequence: commandSequence, occurrenceTimings: occurrenceTimings) }
    }
    func permitsRepeat(_ command: Command, in range: Range<Int>) -> Bool {
        detectors[command]?.permitsFixedRepeat(in: range) == true
    }
    // The decoded-progress wait that closed this just-polled occurrence (RW-04).
    func finalizationWait(_ command: Command, range: Range<Int>) -> Double {
        detectors[command]?.occurrences.first { $0.words == range }?.finalizationWait ?? 0
    }
    // End wins over these commands in the same transcript, as it does over audio commands.
    mutating func cancelPending(patterns: [Command: PhrasePattern], endPattern: PhrasePattern) {
        cancelPending(aliases: patterns.mapValues { [$0] }, endPatterns: [endPattern])
    }
    // Every phrase listed for a command shares that command's one occurrence count.
    mutating func cancelPending(aliases: [Command: [PhrasePattern]], endPatterns: [PhrasePattern]) {
        for (command, list) in aliases {
            let usable = list.filter { !PhraseMatcher.words($0.text).isEmpty }
            if !usable.isEmpty { detectors[command, default: StandaloneWake()].cancelPending(patterns: usable, endPatterns: endPatterns) }
        }
    }
    // Accepted commands in spoken order. Each occurrence is consumed once.
    mutating func poll(at time: Double, patterns: [Command: PhrasePattern], directOnly: Bool = false, utteranceEnded: Bool = false,
                       onDecision: ((Command, String) -> Void)? = nil) -> [(command: Command, range: Range<Int>)] {
        poll(at: time, aliases: patterns.mapValues { [$0] }, directOnly: directOnly, utteranceEnded: utteranceEnded, onDecision: onDecision)
    }
    // `directOnly`, `directCommands` and `embeddedCommands` no longer decide admission. They
    // remain only for call-site compatibility; their removal is the next churn-only slice.
    mutating func poll(at time: Double, aliases: [Command: [PhrasePattern]], directOnly: Bool = false, directCommands: Set<Command> = [], embeddedCommands: Set<Command> = [], utteranceEnded: Bool = false,
                       onDecision: ((Command, String) -> Void)? = nil) -> [(command: Command, range: Range<Int>)] {
        var matches: [(command: Command, range: Range<Int>)] = []
        for command in Command.allCases {
            guard let list = aliases[command]?.filter({ !PhraseMatcher.words($0.text).isEmpty }), let pattern = list.first,
                  detectors[command, default: StandaloneWake()].poll(at: time, phrase: pattern.text, similar: pattern.similar,
                      ending: pattern.ending, patterns: list, directOnly: true,
                      collectOccurrences: true, utteranceEnded: utteranceEnded, sequencePatterns: aliases.values.flatMap { $0 }, onDecision: { decision, _, _ in onDecision?(command, decision) })
            else { continue }
            // Shared ownership has already separated different actions on one span. This
            // only keeps one action for a revision of the same audio (“five” to “ten”).
            for occurrence in detectors[command]?.occurrences ?? [] {
                if usedOccurrences.contains(where: { $0.0 != command && $0.1.overlaps(occurrence) }) { continue }
                usedOccurrences.append((command, occurrence))
                matches.append((command, occurrence.words))
            }
        }
        return matches.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}

// Ethan removed the command pause: YouTube keeps supplying words, so waiting for
// silence prevents commands during playback (reaffirmed 17 November 2026).
// Explain that reason before proposing a delay again. Model utterance/reset timing is separate.
struct StandaloneWake {
    static let commandPauseSeconds = 0.0
    private let requiredPause: TimeInterval
    private let speakerRoute: Bool
    init(requiredPause: TimeInterval = Self.commandPauseSeconds, speakerRoute: Bool = false) {
        self.requiredPause = requiredPause
        self.speakerRoute = speakerRoute
    }
    // Keep the model's existing utterance boundary independent of command gating.
    static let endSilenceSeconds = 0.6
    static let microphonePhrases = PhraseMatcher.microphonePhrases

    mutating func pollMicrophone(at time: Double, phrases: [String] = Self.microphonePhrases, similar: Bool = false) -> Bool {
        guard let first = phrases.first else { return false }
        return poll(at: time, phrase: first, similar: similar, alternatives: Array(phrases.dropFirst()))
    }
    // End matches literally, like every other phrase. B Chat is only a safe
    // discussion name, never an extra command alias. FinalizedEndSpelling stays a
    // separate exact-final exception, never a general substring alias.
    mutating func pollEnd(at time: Double, phrase: String, similar: Bool, dictionaries: PhraseDictionaries = .init()) -> Bool {
        poll(at: time, phrase: phrase, similar: similar, ending: true, dictionaries: dictionaries)
    }
    private static let tokenizer = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]+|[.!?;\\n]+")
    static func tokenize(_ text: String) -> ([String], [Int]) {
        var words: [String] = [], starts: [Int] = []
        let source = text.lowercased() as NSString
        for match in tokenizer.matches(in: source as String, range: NSRange(location: 0, length: source.length)) {
            let token = source.substring(with: match.range)
            if token.rangeOfCharacter(from: .alphanumerics) != nil { words.append(token) }
            else { starts.append(words.count) }
        }
        return (words, starts)
    }
    private var context: [String] = []
    private var sourceText = ""
    private var wordTimings: [(word: String, start: Double, end: Double)]?
    // Written stops remain available to argument and grouping owners; no command uses them as intent.
    private(set) var sentenceStarts: [Int] = []
    private var desktopBoundaries: [Int] = []
    private var quiet = 1.0
    var quietSeconds: Double { quiet } // Existing processed-audio counter, read only; no extra capture or delay.
    var hasTranscriptWords: Bool { !context.isEmpty }
    var latestWordAudioEnd: Double? { wordTimings?.last?.end }
    private var audioTime: Double?
    private var changedAt = 0.0
    private var consumed = 0
    private var consumedUntimed = 0
    private var consumedAudioRanges: [ClosedRange<Double>] = []
    // Siblings still waiting for their argument or pause at the last poll. A measured span
    // identifies a measured sibling; an unmeasured one keeps the existing index identity.
    // `since` is the decoded command-clock time at which this detector first held it.
    private typealias PendingSibling = (index: Int, words: Range<Int>, audio: ClosedRange<Double>?, measured: Bool, owner: String?, since: Double?, longerSince: Double?, longerPending: Bool)
    private var pendingSiblings: [PendingSibling] = []
    var hasPendingLongerPhrase: Bool { pendingSiblings.contains { $0.longerPending } }
    private var occurrenceClock = SpeechOccurrenceTimings()
    private var heardSpeech = false
    private var revision = 0
    private var checkedRevision = -1
    private var waitingForPause = false
    private var configuration: [PhrasePattern] = []
    // The pattern that admitted the original occurrence. A revised count rechecks the
    // same owner, so a newer alias can never change this receipt's policy. — GPT-6.2 Astra
    typealias Admission = PhrasePattern
    private(set) var admitted: Admission?
    private var reportedDecisionRevision = -1
    private var reportedDecision: String?
    private var suppliedSequence: DirectCommandSequence?
    private var commandSequence = DirectCommandSequence(text: "", patterns: [])
    struct Occurrence {
        let words: Range<Int>
        let audio: ClosedRange<Double>?
        var timed = true
        var patternIndex: Int? = nil
        // Decoded model progress already waited after the last word (RW-04), credited by admission.
        var finalizationWait = 0.0
        func overlaps(_ other: Self) -> Bool {
            if timed && other.timed, let audio, let compared = other.audio { return SpeechOccurrenceTimings.overlaps(audio, compared) }
            return words.overlaps(other.words)
        }
    }
    private(set) var occurrences: [Occurrence] = []
    private(set) var acceptedRange: Range<Int>?
    private(set) var acceptedPatternIndex: Int?
    func finalizationWait(over range: Range<Int>) -> Double {
        occurrences.first { $0.words == range }?.finalizationWait ?? 0
    }

    mutating func reset() { self = StandaloneWake(requiredPause: requiredPause, speakerRoute: speakerRoute) }
    mutating func resetContext() {
        context = []; sourceText = ""; sentenceStarts = []; desktopBoundaries = []
        suppliedSequence = nil; commandSequence = DirectCommandSequence(text: "", patterns: [])
        wordTimings = nil; occurrenceClock = .init()
        consumed = 0; revision += 1; quiet = 0
        consumedUntimed = 0
        consumedAudioRanges.removeAll()
        pendingSiblings.removeAll()
        waitingForPause = false
        audioTime = nil
        occurrences.removeAll()
        acceptedRange = nil
        acceptedPatternIndex = nil; admitted = nil
    }
    mutating func audio(level: Double, seconds: Double, at time: Double? = nil) {
        audioTime = time
        if level < 0.02 { quiet += seconds }
        else { heardSpeech = true; quiet = 0 }
    }
    mutating func update(_ text: String, at time: Double,
                         timings: [(word: String, start: Double, end: Double)]? = nil,
                         commandSequence: DirectCommandSequence? = nil, occurrenceTimings: SpeechOccurrenceTimings? = nil) {
        occurrences.removeAll(keepingCapacity: true)
        let (words, starts) = Self.tokenize(text)
        occurrenceClock = (occurrenceTimings ?? .init(spans: timings ?? [])).aligned(with: words)
        suppliedSequence = commandSequence
        self.commandSequence = commandSequence ?? DirectCommandSequence(text: "", patterns: [])
        wordTimings = timings
        let boundaries = DesktopSpeechBoundaries.indices(words: words, timings: timings, gap: DesktopSpeechBoundaries.commandGapSeconds)
        let sourceChanged = sourceText != text
        sourceText = text
        guard words != context || starts != sentenceStarts || boundaries != desktopBoundaries || sourceChanged else { return }
        context = words; sentenceStarts = starts; desktopBoundaries = boundaries; changedAt = time; revision += 1
    }
    // `rejectNegated`, `directOnly` and `embeddedCommand` never decide admission under the literal
    // policy. They remain only for call-site compatibility; `directOnly` still builds this family's
    // own command sequence when no shared one was supplied. — Claude Opus 5.5
    mutating func poll(at time: Double, phrase: String, similar: Bool, alternatives: [String] = [], rejectNegated: Bool = false, ending: Bool = false, dictionaries: PhraseDictionaries = .init(), patterns: [PhrasePattern]? = nil, directOnly: Bool = false, embeddedCommand: Bool = false, collectOccurrences: Bool = false, utteranceEnded: Bool = false, sequencePatterns: [PhrasePattern]? = nil,
                       onDecision: ((String, Double, Double) -> Void)? = nil,
                       allows: ((Range<Int>) -> Bool)? = nil) -> Bool {
        // Results belong only to this poll; admission cannot borrow an older occurrence's wait.
        occurrences.removeAll(keepingCapacity: true)
        let patterns = patterns ?? ([phrase] + alternatives).map { PhrasePattern(text: $0, similar: similar, ending: ending, dictionaries: dictionaries) }
        if configuration != patterns {
            configuration = patterns; checkedRevision = -1
            reportedDecisionRevision = -1
        }
        guard heardSpeech, checkedRevision != revision || waitingForPause else { return false }
        if directOnly, suppliedSequence == nil {
            commandSequence = DirectCommandSequence(text: sourceText, timings: wordTimings, patterns: sequencePatterns ?? patterns)
        }
        // Alternative command wording shares one occurrence count, so a revised
        // hypothesis from "mute chat" to "silent chat" cannot toggle twice.
        var patternByRange: [Range<Int>: (index: Int, exact: Bool)] = [:]
        for (index, pattern) in patterns.enumerated() {
            let phraseWords = PhraseMatcher.words(pattern.text)
            for match in pattern.matches(in: context, timings: wordTimings,
                commandContinuation: { commandSequence.contains($0) }) {
                let range = match.start..<match.end
                let exact = context[range].elementsEqual(phraseWords)
                // Keep one occurrence for a shared action. The exact wording
                // owns its sound when another slot's dictionary also matches.
                if let previous = patternByRange[range], previous.exact || !exact { continue }
                patternByRange[range] = (index, exact)
            }
        }
        var candidates = patternByRange.keys.map { (start: $0.lowerBound, end: $0.upperBound) }
        candidates.sort { left, right in left.start == right.start ? left.end < right.end : left.start < right.start }
        if speakerRoute {
            // "Kitchen speakers" may extend "Kitchen" in a streaming revision. Nested names
            // at one start refer to the same output by SpeakerOutputSettings validation.
            var starts = Set<Int>()
            candidates = candidates.reversed().filter { starts.insert($0.start).inserted }.reversed()
        }
        // SAME-R9: overlapping fixed phrases of one owner are one occurrence (see sameOwnerOccurrences).
        let distinct = Self.sameOwnerOccurrences(candidates.map { $0.start..<$0.end }) { range in
            patternByRange[range].map { patterns[$0.index] }
        }
        candidates = candidates.filter { distinct.contains($0.start..<$0.end) }
        // A timed “Unmute speaker” also contains the short “Unmute”. Rejecting that
        // short prefix for its trailing word used to consume the same audio span and
        // suppress the complete request. Let the known complete restore own the span.
        // This never revives audio already consumed by an earlier recognition update.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        var completeRestoreEnds: [Int: Int] = [:]
        for match in candidates {
            let range = match.start..<match.end
            guard let index = patternByRange[range]?.index else { continue }
            let pattern = patterns[index]
            if pattern.isSpeakerRestore && !pattern.isBareSpeakerRestore(context[range]) {
                completeRestoreEnds[match.start] = max(completeRestoreEnds[match.start] ?? 0, match.end)
            }
        }
        let audioRanges = candidates.map { occurrenceClock.audioRange(in: $0.start..<$0.end) }
        // REGRESSION RW-N7 corrected start, by evidence rather than restatement wording: a bare
        // rewind that nothing has closed yet (no amount, “now”, “times” count, decoded progress or
        // final) is uncommitted. When this same detector already hears another rewind after it,
        // with no other complete command between them, that later rewind replaces the bare start,
        // so “Rewind video, sorry, rewind video thirty seconds” seeks 30 s once. A bare rewind
        // that was already closed was accepted on an earlier poll and is not revisited. Formerly
        // a filler/“I mean” word list. Found by GPT-6.2 Astra; fixed by Claude Opus 5.5. — Claude Opus 5.5
        var restartedStarts = Set<Int>()
        let rewindStarts = Set(candidates.filter { candidate in
            patternByRange[candidate.start..<candidate.end].map({ patterns[$0.index].isRewindCommand }) == true
        }.map(\.start))
        for (index, match) in candidates.enumerated() {
            let range = match.start..<match.end
            guard let pattern = patternByRange[range].map({ patterns[$0.index] }),
                  pattern.rewindArgument(in: context, range: range) == .bare,
                  !closesBareRewind(range, key: pattern.endKey, rewindStarts: rewindStarts) else { continue }
            guard let next = candidates[(index + 1)...].first(where: { candidate in
                candidate.start >= match.end
                    && patternByRange[candidate.start..<candidate.end].map({ patterns[$0.index].isRewindCommand }) == true
            }) else { continue }
            if let between = commandSequence.after(match.end), between < next.start { continue }
            restartedStarts.insert(match.start)
        }
        waitingForPause = false
        occurrences.removeAll(keepingCapacity: true)
        var accepted: (start: Int, end: Int)?
        var acceptedIndices: [Int] = []
        var pending: [PendingSibling] = []
        let previouslyPending = pendingSiblings
        var evaluatedFreshOccurrence = false
        var rejection = "rejected_owned"
        // The first held occurrence's concrete gate, word-free and from a fixed vocabulary, so a
        // later real refusal shows which rule held it. Formerly every hold logged one collapsed
        // "waiting_for_pause". An argument or required-pause wait keeps that name. — Claude Opus 5.5
        var waitReason: String?
        var backAdmission: String?
        for (index, match) in candidates.enumerated() {
            let range = match.start..<match.end
            let pattern = patternByRange[range].map { patterns[$0.index] }
            if pattern?.isBareSpeakerRestore(context[range]) == true,
               (completeRestoreEnds[match.start] ?? 0) > match.end { continue }
            let measured = occurrenceClock.hasMeasuredWords(in: range)
            // A measured pending sibling is the same occurrence when its measured span overlaps.
            // Arrival estimates share one timestamp per hypothesis, so they and missing timings
            // keep the existing index identity, as does any change of provenance.
            let heldSibling = previouslyPending.first { sibling in
                guard sibling.owner == pattern?.ownerKey else { return false }
                if sibling.measured, measured, let audio = sibling.audio, let current = audioRanges[index] {
                    // End-timed adjacent siblings can touch to sub-sample precision. Keep the
                    // exact still-present measured sibling bound to its own words. Otherwise
                    // a pending second copy exempts the consumed first copy too. — GPT-6.2 Astra
                    if let pattern, commandSequence.ending.enabled.contains(pattern.endKey),
                       sibling.words != range, let held = patternByRange[sibling.words],
                       patterns[held.index].ownerKey == sibling.owner,
                       occurrenceClock.audioRange(in: sibling.words) == audio { return false }
                    return SpeechOccurrenceTimings.overlaps(audio, current)
                }
                return sibling.index == index
            }
            let samePhysicalHold = measured && heldSibling?.measured == true
            var pendingEntry: PendingSibling = (index, range, audioRanges[index], measured, pattern?.ownerKey,
                samePhysicalHold ? heldSibling?.since : audioTime,
                samePhysicalHold ? heldSibling?.longerSince : nil, false)
            var closingWait = 0.0
            // F2 uses the existing measured sibling and decoder clock. Only time actually held
            // for this same physical occurrence is credited, including a genuine final or an
            // incompatible next word. Admission still caps it and retains the frame deadline.
            // Found by GPT-6.2 Astra; fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            if measured, heldSibling?.measured == true, let since = heldSibling?.longerSince,
               let audioTime, audioTime.isFinite, since.isFinite, let end = range.last,
               let wordTimings, end < wordTimings.count {
                closingWait = max(0, min(audioTime - since, audioTime - wordTimings[end].end))
            }
            if heldSibling == nil {
                if index < consumedUntimed { continue }
                if let range = audioRanges[index] {
                    if consumedAudioRanges.contains(where: { SpeechOccurrenceTimings.overlaps($0, range) }) {
                        rememberConsumed(range)
                        continue
                    }
                } else if index + 1 <= consumed { continue }
            }
            evaluatedFreshOccurrence = true
            // A malformed amount is numeric grammar, not intent: it never becomes a default seek.
            if pattern?.isRewindCommand == true, RewindDuration.invalidPunctuation(sourceText, words: context, range: range,
                                                                                amountStart: pattern?.rewindAmountStart(in: context, range: range)) {
                rejection = "rejected_argument"
                consumed = max(consumed, index + 1); rememberConsumed(audioRanges[index]); continue
            }
            if restartedStarts.contains(match.start) {
                // Arrival estimates share one point per hypothesis; only a measured span is an identity.
                rejection = "rejected_restart"
                consumed = max(consumed, index + 1); if measured { rememberConsumed(audioRanges[index]) }; continue
            }
            // Shared literal ownership: the same words cannot run two different actions. A
            // longer complete target or an exact spelling of another action owns them; a real tie
            // between different actions runs neither and is reported. — Claude Opus 5.5
            if let pattern {
                let ownership = commandSequence.ownership(of: range, owner: pattern.ownerKey)
                if ownership != .owned {
                    rejection = ownership == .conflict ? "rejected_conflict" : "rejected_owned"
                    consumed = max(consumed, index + 1)
                    rememberConsumed(audioRanges[index])
                    continue
                }
            }
            // An editable partial can trail decoder progress by a whole pause.
            // Wait for the prefix to stay unchanged for the gap, real quiet
            // or the existing one-shot tail check. Never spend both actions.
            // This extra proof only matters when a different command can still win.
            let endedTarget = pattern.map { pattern in
                let candidate = CommandTimingCandidate(key: pattern.endKey, range: range)
                let tail = commandSequence.ending.tailPause
                return commandSequence.ending.shortTarget == candidate
                    && (time - changedAt + 1e-9 >= CommandEnding.threshold
                        || quiet + 1e-9 >= CommandEnding.threshold
                        || (tail?.candidate == candidate && tail?.elapsed == true))
                    && endingDecision(pattern.endKey, range: range, valueCountWords: nil) == .quietTail
            } ?? false
            if !utteranceEnded, !endedTarget, commandSequence.awaitsLongerPhrase(over: range), decodedWait(after: context.count) == nil {
                pendingEntry.longerPending = true
                if pendingEntry.longerSince == nil, measured, let audioTime, audioTime.isFinite {
                    pendingEntry.longerSince = audioTime
                }
                waitReason = waitReason ?? "waiting_for_longer_phrase"
                waitingForPause = true; pending.append(pendingEntry); continue
            }
            if let rewind = pattern?.rewindArgument(in: context, range: range) {
                // Seconds or the existing real word-time boundary close a duration.
                // An unfinished bare phrase/number still uses the model's final signal;
                // no post-keyword timer or whole-room silence gate is added.
                // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
                // REGRESSION RW-04: during playback no recognizer final arrives, so a trailing
                // “twenty” waited until its captured frame expired. Decoded model progress (never
                // capture or wall time) more than the 2 s phrase-gap limit past the last measured
                // word, with no new word, closes it. Only the part of that progress during which
                // this detector actually held the amount is credited, so a late first hypothesis,
                // a fixed or unit-complete seek and every other command keep zero credit, and the
                // captured frame's deadline still holds. A following validated command also closes
                // it (RW-02). Owning fixtures: Tests/RewindCommandTests.swift. Found by GPT-6.2
                // Astra, Claude Fable 5.2 and Gemini 4 Neon; fixed by Claude Opus 5.5. — Claude Opus 5.5
                let ready: Bool
                func closedByProgress(after end: Int) -> Bool {
                    guard let wait = decodedWait(after: end) else { return false }
                    if let since = heldSibling?.since, let audioTime { closingWait = max(closingWait, min(wait, max(0, audioTime - since))) }
                    return true
                }
                switch rewind {
                case .seconds(_, let end, let hasUnit):
                    ready = hasUnit || desktopBoundaries.contains(end) || commandSequence.contains(range)
                        || closedByProgress(after: end)
                case .bare:
                    ready = pattern.map { closesBareRewind(range, key: $0.endKey, rewindStarts: rewindStarts) } == true
                        || closedByProgress(after: range.upperBound)
                case .invalid: ready = false
                }
                if !utteranceEnded && (!ready || pattern?.awaitsCustomRewindContinuation(context, range: range) == true) {
                    waitingForPause = true; pending.append(pendingEntry); continue
                }
            }
            let externallyAllowed = allows?(range) != false
            let ending = pattern.flatMap { $0.separatesDirectCommands ? endingDecision($0.endKey, range: range, valueCountWords: nil) : nil }
            if !externallyAllowed || ending?.allows == false {
                waitReason = waitReason ?? (externallyAllowed ? ending.map(Self.waitReason) : "waiting_for_owner")
                waitingForPause = true; pending.append(pendingEntry); continue
            }
            if requiredPause > 0, match.end < context.count {
                // A late transcript can already contain words after the pause.
                // Never infer that gap from punctuation or ASR arrival time.
                guard let timings = wordTimings, timings.map(\.word) == context,
                      timings[match.end].start.isFinite,
                      timings[match.end].start - timings[match.end - 1].end + 1e-9 >= requiredPause else { // Avoid rounding an exact configured gap below the boundary.
                    rejection = "rejected_pause"
                    consumed = max(consumed, index + 1)
                    rememberConsumed(audioRanges[index])
                    continue
                }
            } else if requiredPause > 0 {
                let elapsed: Double
                if let audioTime, let timings = wordTimings, timings.map(\.word) == context {
                    elapsed = audioTime - timings[match.end - 1].end
                } else {
                    elapsed = quiet // Text-only diagnostics have no model clock; live backends supply it for every frame.
                }
                if !elapsed.isFinite || elapsed + 1e-9 < requiredPause {
                    waitingForPause = true; pending.append(pendingEntry)
                    break // Keep this occurrence pending; another audio frame can satisfy its pause.
                }
            }
            if pattern?.endKey == PhraseSlot.backPhrase.rawValue {
                // The legacy pause alone cannot explain the sentence timing gate.
                switch ending {
                case .measuredGap?, .quietTail?: backAdmission = "accepted_after_trailing_gap"
                case .nextCommand?, .chainedTail?: backAdmission = "accepted_command_chain"
                default: backAdmission = nil
                }
            }
            accepted = match
            acceptedIndices.append(index)
            // acceptedRange is the latest accepted occurrence; collecting callers receive every one in order.
            occurrences.append(Occurrence(words: match.start..<match.end, audio: audioRanges[index],
                timed: occurrenceClock.hasMeasuredWords(in: match.start..<match.end), patternIndex: patternByRange[match.start..<match.end]?.index,
                finalizationWait: closingWait))
            if !speakerRoute && !collectOccurrences { break }
        }
        acceptedRange = accepted.map { $0.start..<$0.end }
        acceptedPatternIndex = acceptedRange.flatMap { patternByRange[$0]?.index }
        if let index = acceptedPatternIndex { admitted = patterns[index] }
        let directAddress = accepted != nil
        checkedRevision = revision
        // Monotonic occurrence counts prevent corrections to an old hypothesis
        // from replaying either a refused or an accepted occurrence.
        if !waitingForPause {
            consumed = max(consumed, candidates.count)
            for (index, match) in candidates.enumerated() where !occurrenceClock.hasMeasuredWords(in: match.start..<match.end) {
                consumedUntimed = max(consumedUntimed, index + 1)
            }
            audioRanges.forEach { rememberConsumed($0) }
            pendingSiblings.removeAll()
        } else {
            // REGRESSION RW-N7: a complete rewind beside a still-pending sibling was offered again
            // on every audio frame, so one spoken request produced dozens of expired receipts.
            // Consume each accepted occurrence with the same index, untimed and audio claims used
            // above, and exempt only the genuinely pending siblings, so a transcript gaining or
            // losing word timings cannot replay it and a later new request is still evaluated.
            // Found by GPT-6.2 Astra; implemented by Claude Opus 5.5. — Claude Opus 5.5
            for index in acceptedIndices {
                let words = candidates[index].start..<candidates[index].end
                consumed = max(consumed, index + 1)
                if occurrenceClock.hasMeasuredWords(in: words) { rememberConsumed(audioRanges[index]) }
                else { consumedUntimed = max(consumedUntimed, index + 1) }
            }
            pendingSiblings = pending
        }
        if evaluatedFreshOccurrence, let onDecision {
            let decision = directAddress ? (backAdmission ?? (requiredPause > 0 ? "accepted_after_pause" : "accepted_without_pause")) : (waitingForPause ? waitReason ?? "waiting_for_pause" : rejection)
            // A pending value can be polled on every audio frame. Keep changed
            // decisions, without repeating the same diagnostic hundreds of times.
            // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            if reportedDecisionRevision != revision || reportedDecision != decision {
                onDecision(decision, quiet, time - changedAt)
                reportedDecisionRevision = revision; reportedDecision = decision
            }
        }
        return directAddress
    }

    // REGRESSION SAME-R9 (Astra R9 same-owner alias review): the shared resolver makes only
    // different owners compete, so a stock “Pause music” and a user's “Pause music now” alias
    // (one action) both reached requestMusic for one spoken occurrence: two toggles, and an
    // extra one when unmeasured words grew by a word. Overlapping fixed phrases of one owner
    // are one occurrence. The earliest, then longest, complete target is kept, so a count
    // attaches after the whole target; nonoverlapping repeats stay separate. A trigger that
    // takes a spoken argument (value, title, app or rewind) is never collapsed here: its own
    // argument decides its extent. Different owners are left to the shared resolver.
    // Found by GPT-6.2 Astra; fixed by Claude Opus 5.5. — Claude Opus 5.5
    private static func sameOwnerOccurrences(_ ranges: [Range<Int>], pattern: (Range<Int>) -> PhrasePattern?) -> Set<Range<Int>> {
        var kept: [String: [Range<Int>]] = [:], result = Set<Range<Int>>()
        let ordered = ranges.sorted { $0.lowerBound == $1.lowerBound ? $0.upperBound > $1.upperBound : $0.lowerBound < $1.lowerBound }
        for range in ordered {
            guard let owner = pattern(range), !owner.takesSpokenArgument else { result.insert(range); continue }
            if kept[owner.ownerKey]?.contains(where: { $0.overlaps(range) }) == true { continue }
            kept[owner.ownerKey, default: []].append(range)
            result.insert(range)
        }
        return result
    }

    // Spoken grammar that closes a bare rewind without waiting for the model final: a lone
    // trailing “now”, or an explicit repeat count ending in “times”. — GPT-6.1 Sol
    //
    // R11 (Astra r9 rewind disposition, reproduced on frozen source): “Rewind video now rewind
    // video thirty seconds” in one frame lost the first saved-amount request (the bare start was
    // treated as an uncommitted restart, because “now” closed it only as the whole remaining
    // suffix), yet the same words delivered first through “now” sought the saved amount and then
    // 30 s. The same explicit “now” now also closes the bare request at its own argument boundary
    // when the very next word starts a validated complete command in the shared sequence, so both
    // deliveries give the same result. No other word, punctuation or sentence start closes it, and
    // a following bare or incomplete rewind is not a validated command. — Claude Opus 5.5
    //
    // REGRESSION RW-NOW2 (R12; GPT-6.2 Astra r11 OI-186): “Rewind video now rewind video” in one
    // frame still lost the closed first request (the second, bare, rewind is not a completed
    // command, so the first was consumed as an uncommitted restart), while the same words delivered
    // first through “now” sought the saved amount and then judged the second on its own. The
    // explicit “now” now also closes the bare request when the very next word starts another
    // rewind occurrence of this detector, complete or not: an amount can never begin with a rewind
    // phrase. The second keeps its own open argument, finality, count grammar and malformed-number
    // refusal; no timer or sentence rule is added. Without “now”, the uncommitted-restart rule is
    // unchanged. Owning tests: RewindCommandTests RW-NOW2. UNRUN. — Claude Opus 5.5
    private func closesBareRewind(_ range: Range<Int>, key: String, rewindStarts: Set<Int>) -> Bool {
        let ending = commandSequence.ending
        if ending.enabled.contains(key),
           ending.chainBoundary(.init(key: key, range: range), clock: occurrenceClock) == .nextCommand { return true }
        let end = range.upperBound
        if Array(context.dropFirst(end)) == ["now"] { return true }
        if end + 1 < context.count, context[end] == "now",
           commandSequence.after(end + 1) == end + 1 || rewindStarts.contains(end + 1) { return true }
        if case .value(_, let used) = CommandRepetition.count(in: context, after: end) { return context[end + used - 1] == "times" }
        return false
    }

    // Decoded model audio after the last word with no newer word, only when that word has a
    // measured span and the wait exceeds the existing 2 s phrase-gap limit (a word arriving at
    // exactly 2 s still extends the amount). `audioTime` and `wordTimings` are both on the
    // command clock, which subtracts the same rollover credit; the physical occurrence clock
    // only proves that the word was measured. — Claude Opus 5.5
    private func decodedWait(after end: Int) -> Double? {
        let last = (end - 1)..<end
        guard end == context.count, end > 0, let audioTime, let wordTimings, wordTimings.map(\.word) == context,
              occurrenceClock.hasMeasuredWords(in: last),
              DesktopSpeechBoundaries.hasAudioSpans(wordTimings, in: last, nativePoints: occurrenceClock.nativePoints) else { return nil }
        let wait = audioTime - wordTimings[end - 1].end
        return wait.isFinite && wait > CommandPhraseTiming.maximumPhraseWordGap ? wait : nil
    }

    func endingAllows(_ key: String, range: Range<Int>, valueCountWords: Int?) -> Bool {
        endingDecision(key, range: range, valueCountWords: valueCountWords).allows
    }
    func endingDecision(_ key: String, range: Range<Int>, valueCountWords: Int?) -> CommandEnding.Decision {
        commandSequence.ending.decision(key, range: range, valueCountWords: valueCountWords,
            clock: occurrenceClock, logical: wordTimings, progress: audioTime, quiet: quiet)
    }
    // Diagnostic vocabulary for a held sentence-timing decision. No words, ranges or IDs.
    static func waitReason(_ decision: CommandEnding.Decision) -> String {
        switch decision {
        case .missingStart: return "missing_leading_gap"
        case .continued: return "waiting_for_trailing_gap"
        case .rejectionWord: return "held_by_rejection_word"
        case .pending, .literal, .nextCommand, .chainedTail, .measuredGap, .quietTail: return "waiting_for_ending"
        }
    }
    private mutating func rememberConsumed(_ range: ClosedRange<Double>?) {
        guard let range else { return }
        // ASR can delete earlier words and renumber every later match. Audio
        // spans retain occurrence identity without replaying a corrected word.
        if let index = consumedAudioRanges.firstIndex(where: { SpeechOccurrenceTimings.overlaps($0, range) }) {
            let old = consumedAudioRanges[index]
            consumedAudioRanges[index] = min(old.lowerBound, range.lowerBound)...max(old.upperBound, range.upperBound)
        } else { consumedAudioRanges.append(range) }
    }

    mutating func cancelPending(phrase: String, endPhrase: String, similar: Bool, alternatives: [String] = [], dictionaries: PhraseDictionaries = .init()) {
        cancelPending(patterns: ([phrase] + alternatives).map { PhrasePattern(text: $0, similar: similar, dictionaries: dictionaries) },
            endPattern: PhrasePattern(text: endPhrase, similar: similar, ending: true, dictionaries: dictionaries))
    }
    mutating func cancelPending(patterns: [PhrasePattern], endPattern: PhrasePattern) {
        cancelPending(patterns: patterns, endPatterns: [endPattern])
    }
    mutating func cancelPending(patterns: [PhrasePattern], endPatterns: [PhrasePattern]) {
        // End and audio commands consume earlier wakes using the same slot rules that accepted them.
        // With several phrases for one command, the latest heard one bounds the consumed wakes.
        guard let end = endPatterns.compactMap({ $0.matches(in: context, timings: wordTimings).last?.end }).max() else { return }
        // End withdraws earlier occurrences from this recognition context.
        // Count the same ranges as poll when two spellings share one action, including poll's
        // exact-wording choice per range and its same-owner collapse (SAME-R9). — Claude Opus 5.5
        var ownerByRange: [Range<Int>: (pattern: PhrasePattern, exact: Bool)] = [:]
        for pattern in patterns {
            let phraseWords = PhraseMatcher.words(pattern.text)
            for match in pattern.matches(in: context, timings: wordTimings) where match.end <= end {
                let range = match.start..<match.end, exact = context[range].elementsEqual(phraseWords)
                if let previous = ownerByRange[range], previous.exact || !exact { continue }
                ownerByRange[range] = (pattern, exact)
            }
        }
        let earlier = Array(Self.sameOwnerOccurrences(Array(ownerByRange.keys)) { ownerByRange[$0]?.pattern })
        consumed = max(consumed, earlier.count)
        if earlier.contains(where: { !occurrenceClock.hasMeasuredWords(in: $0) }) {
            consumedUntimed = max(consumedUntimed, earlier.count)
        }
        for match in earlier { rememberConsumed(occurrenceClock.audioRange(in: match)) }
        // REGRESSION RW-N7 held-then-End: a sibling already held pending (a bare “Rewind video”
        // waiting for its amount) is exempt from the claims above, so End must also withdraw the
        // hold itself. A request that starts after End's phrase is unaffected. — Claude Opus 5.5
        pendingSiblings.removeAll { $0.words.lowerBound < end }
        checkedRevision = -1
    }

    // Recheck a revised count on the same occurrence without consuming it again: the
    // scheduler has relocated these same words, and the original owner must still own them
    // under the shared resolution. No surrounding word decides it. — Claude Opus 5.5
    func permitsFixedRepeat(in range: Range<Int>, original: Admission? = nil) -> Bool {
        guard let admitted = original ?? admitted, range.lowerBound >= 0, range.upperBound <= context.count, !range.isEmpty else { return false }
        return commandSequence.ownership(of: range, owner: admitted.ownerKey) == .owned
    }
}

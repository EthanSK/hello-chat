import Foundation

// Ethan's successive "Go back, go forth, go forward" requests can share one ASR
// context. Derive complete direct-command chains once per text update; commas
// alone never erase negation, quoted examples or unfinished arguments. Found by
// GPT-6.1 Sol and Claude Opus 5.5; fixed by GPT-6.1 Sol. — GPT-6.1 Sol
struct DirectCommandSequence {
    // Courtesy words allowed before a direct command. "kindly", "will" and "just" were added
    // after a live "Would you kindly show voice?" was highlighted but rejected as context, so
    // nothing ran (3 December 2026). Subjects ("I", "it"), negation, mention and plan words
    // stay outside this list, so "I will show voice later" remains closed. One shared list
    // serves every direct command and the command-sequence parser. — Claude Opus 5.5
    static let polite: Set<String> = ["please", "can", "could", "would", "will", "you", "kindly", "just",
                                      "okay", "ok", "now", "and", "then"]
    static let hesitations: Set<String> = ["um", "uh", "erm", "er"]
    static let referenceWords: Set<String> = ["say", "says", "said", "saying", "mention", "mentions", "mentioned",
        "mentioning", "called", "named", "phrase", "word", "words", "spell", "spelling", "spelled", "detect", "detects",
        "detected", "detecting", "recognize", "recognise", "recognizing", "recognising", "match", "matches", "matched",
        "matching", "register", "registers", "registered", "registering"]
    // Extraction of the existing mention vocabulary; hesitation and sequence roots
    // use the same words rather than maintaining another editable policy. — GPT-6.1 Sol
    static let protectedLead = referenceWords.union(["not", "never", "don", "dont", "t", "stop", "command", "configured", "literal"])
    private let completedRanges: Set<Range<Int>>
    private let starts: [Int]
    private let ends: [Int]
    init(text: String, timings: [(word: String, start: Double, end: Double)]? = nil, patterns: [PhrasePattern],
         completeArguments: [Range<Int>] = []) {
        let (words, sentences) = StandaloneWake.tokenize(text)
        let boundaries = Set([0] + sentences + DesktopSpeechBoundaries.indices(words: words, timings: timings,
            gap: DesktopSpeechBoundaries.commandGapSeconds))
        var matches: [Int: Int] = [:]
        for range in completeArguments where range.lowerBound >= 0 && range.upperBound <= words.count && !range.isEmpty {
            matches[range.lowerBound] = max(matches[range.lowerBound] ?? 0, range.upperBound)
        }
        var widthCandidates = Set<Range<Int>>()
        for pattern in patterns where pattern.separatesDirectCommands {
            if pattern.isWidthPreset {
                widthCandidates.formUnion(pattern.matches(in: words, timings: timings, commandContinuation: { _ in true }).map { $0.start..<$0.end })
            }
            for match in pattern.matches(in: words, timings: timings) {
                // A spoken duration is complete only with its unit. Bare rewind
                // keeps its existing final-frame/argument policy. — GPT-6.1 Sol
                if let argument = pattern.rewindArgument(in: words, range: match.start..<match.end) {
                    guard case .seconds(_, _, true) = argument else { continue }
                }
                matches[match.start] = max(matches[match.start] ?? 0, match.end)
            }
        }
        // Width formerly accepted only an utterance ending or a conjunction. A
        // complete next command also ends its argument; resolve backwards so two
        // adjacent presets work without treating “half baked” as a command. — GPT-6.1 Sol
        for candidate in widthCandidates.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            var next = candidate.upperBound
            if case .value(_, let used) = CommandRepetition.count(in: words, after: next) { next += used }
            while next < words.count && Self.polite.contains(words[next]) { next += 1 }
            if matches[next] != nil { matches[candidate.lowerBound] = max(matches[candidate.lowerBound] ?? 0, candidate.upperBound) }
        }
        var found = Set<Range<Int>>()
        var commandEnds = Set<Int>()
        var visited = Set<Int>() // Many sentence/gap roots must not rescan the same long chain.
        var protectedCounts = [0]
        for word in words { protectedCounts.append(protectedCounts.last! + (Self.protectedLead.contains(word) ? 1 : 0)) }
        var sentenceIndex = 0, written = 0
        for beginning in boundaries.sorted() where beginning < words.count {
            while sentenceIndex < sentences.count, sentences[sentenceIndex] <= beginning {
                written = sentences[sentenceIndex]; sentenceIndex += 1
            }
            // An acoustic root cannot turn a quoted/rejected earlier command
            // into authority for the next one. Prefix counts keep this linear.
            guard protectedCounts[written] == protectedCounts[beginning] else { continue }
            var cursor = beginning
            while cursor < words.count {
                guard visited.insert(cursor).inserted else { break }
                if Self.polite.contains(words[cursor]) || Self.hesitations.contains(words[cursor]) { cursor += 1; continue }
                guard let end = matches[cursor], end > cursor else { break }
                found.insert(cursor..<end)
                cursor = end
                if case .value(_, let used) = CommandRepetition.count(in: words, after: cursor) { cursor += used }
                // The next request starts after this command's validated repeat
                // count, not before “two times”. No extra pause. — GPT-6.1 Sol
                commandEnds.insert(cursor)
            }
        }
        completedRanges = found
        starts = found.map(\.lowerBound).sorted(); ends = commandEnds.sorted()
    }
    func contains(_ range: Range<Int>) -> Bool { completedRanges.contains(range) }
    private func insertion(_ value: Int, in values: [Int], afterEqual: Bool) -> Int {
        var lower = 0, upper = values.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if values[middle] < value || (afterEqual && values[middle] == value) { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }
    func before(_ start: Int) -> Int {
        let index = insertion(start, in: ends, afterEqual: true)
        return index > 0 ? ends[index - 1] : 0
    }
    func after(_ end: Int) -> Int? {
        let index = insertion(end, in: starts, afterEqual: false)
        return index < starts.count ? starts[index] : nil
    }
}

// Fixed-phrase commands outside Voice (browser video, zoom) share these rules: one occurrence
// counter per command, mention/negation rejection, and consumption independent of the action.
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
                         commandSequence: DirectCommandSequence? = nil) {
        for command in Command.allCases { detectors[command, default: StandaloneWake()].update(text, at: time, timings: timings, commandSequence: commandSequence) }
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
    mutating func poll(at time: Double, aliases: [Command: [PhrasePattern]], directOnly: Bool = false, directCommands: Set<Command> = [], embeddedCommands: Set<Command> = [], utteranceEnded: Bool = false,
                       onDecision: ((Command, String) -> Void)? = nil) -> [(command: Command, range: Range<Int>)] {
        var matches: [(command: Command, range: Range<Int>)] = []
        for command in Command.allCases {
            guard let list = aliases[command]?.filter({ !PhraseMatcher.words($0.text).isEmpty }), let pattern = list.first,
                  detectors[command, default: StandaloneWake()].poll(at: time, phrase: pattern.text, similar: pattern.similar,
                      rejectNegated: true, ending: pattern.ending, patterns: list, directOnly: directOnly || directCommands.contains(command), embeddedCommand: embeddedCommands.contains(command),
                      collectOccurrences: true, utteranceEnded: utteranceEnded, sequencePatterns: aliases.values.flatMap { $0 }, onDecision: { decision, _, _ in onDecision?(command, decision) })
            else { continue }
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
        return poll(at: time, phrase: first, similar: similar,
             alternatives: Array(phrases.dropFirst()), rejectNegated: true)
    }
    // End uses the same direct-address filter as wake and mute. B Chat is
    // only a safe discussion name, never an extra command alias.
    mutating func pollEnd(at time: Double, phrase: String, similar: Bool, dictionaries: PhraseDictionaries = .init()) -> Bool {
        poll(at: time, phrase: phrase, similar: similar, rejectNegated: true, ending: true, dictionaries: dictionaries)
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
    private(set) var sentenceStarts: [Int] = []
    private var desktopBoundaries: [Int] = []
    private var audioBoundary = 0
    private var directAudioBoundaries: [Int] = []
    private var quiet = 1.0
    var quietSeconds: Double { quiet } // Existing processed-audio counter, read only; no extra capture or delay.
    var hasTranscriptWords: Bool { !context.isEmpty }
    var latestWordAudioEnd: Double? { wordTimings?.last?.end }
    private var audioTime: Double?
    private var changedAt = 0.0
    private var consumed = 0
    private var consumedUntimed = 0
    private var consumedAudioRanges: [Range<Double>] = []
    private var heardSpeech = false
    private var revision = 0
    private var checkedRevision = -1
    private var waitingForPause = false
    private var configuration: [PhrasePattern] = []
    private var rejectsNegated = false
    private var reportedDecisionRevision = -1
    private var reportedDecision: String?
    private var suppliedSequence: DirectCommandSequence?
    private var commandSequence = DirectCommandSequence(text: "", patterns: [])
    // An unfinished command carried across the recognizer's own pause re-prime
    // (see PauseContinuation). `carriedWords` leads `context` only while this
    // fragment's own words have real aligned spans. — Claude Opus 5.5
    private var continuation: PauseContinuation?
    private(set) var carriedWords = 0
    private(set) var acceptedAcrossPause = false
    private var pauseJunction: PauseJunction? {
        carriedWords > 0 ? PauseJunction(index: carriedWords, quietSeconds: continuation?.pause ?? 0) : nil
    }
    struct Occurrence {
        let words: Range<Int>
        let audio: Range<Double>?
        var timed = true
        var patternIndex: Int? = nil
        func overlaps(_ other: Self) -> Bool {
            if timed && other.timed, let audio, let compared = other.audio { return audio.overlaps(compared) }
            return words.overlaps(other.words)
        }
    }
    private(set) var occurrences: [Occurrence] = []
    private(set) var acceptedRange: Range<Int>?
    private(set) var acceptedPatternIndex: Int?

    mutating func reset() { self = StandaloneWake(requiredPause: requiredPause, speakerRoute: speakerRoute) }
    mutating func resetContext() {
        context = []; sourceText = ""; sentenceStarts = []; desktopBoundaries = []; audioBoundary = 0
        directAudioBoundaries = []
        suppliedSequence = nil; commandSequence = DirectCommandSequence(text: "", patterns: [])
        wordTimings = nil
        consumed = 0; revision += 1; quiet = 0
        consumedUntimed = 0
        consumedAudioRanges.removeAll()
        waitingForPause = false
        audioTime = nil
        occurrences.removeAll()
        acceptedRange = nil
        acceptedPatternIndex = nil
        continuation = nil; carriedWords = 0; acceptedAcrossPause = false
    }
    mutating func audio(level: Double, seconds: Double, at time: Double? = nil) {
        audioTime = time
        if level < 0.02 { quiet += seconds }
        else {
            if quiet >= DesktopSpeechBoundaries.commandGapSeconds, heardSpeech {
                audioBoundary = context.count
                if directAudioBoundaries.last != context.count {
                    directAudioBoundaries.append(context.count)
                    if directAudioBoundaries.count > 64 { directAudioBoundaries.removeFirst() }
                }
            }
            heardSpeech = true; quiet = 0
        }
    }
    mutating func update(_ text: String, at time: Double,
                         timings: [(word: String, start: Double, end: Double)]? = nil,
                         commandSequence: DirectCommandSequence? = nil) {
        var text = text, timings = timings, commandSequence = commandSequence
        carriedWords = 0
        // A carried prefix needs this fragment's real aligned spans: without them neither the
        // pause nor the phrase duration can be checked. Its line break keeps a command that lies
        // wholly in this fragment judged by this fragment's own words. — Claude Opus 5.5
        if let carried = continuation, let spoken = timings, spoken.map(\.word) == Self.tokenize(text).0 {
            carriedWords = carried.timings.count
            text = carried.words.joined(separator: " ") + "\n" + text
            timings = carried.timings + spoken
            commandSequence = nil // Its indices describe the uncarried fragment.
        }
        let (words, starts) = Self.tokenize(text)
        suppliedSequence = commandSequence
        self.commandSequence = commandSequence ?? DirectCommandSequence(text: "", patterns: [])
        wordTimings = timings
        let boundaries = DesktopSpeechBoundaries.indices(words: words, timings: timings, gap: DesktopSpeechBoundaries.commandGapSeconds)
        let sourceChanged = sourceText != text
        sourceText = text
        guard words != context || starts != sentenceStarts || boundaries != desktopBoundaries || sourceChanged else { return }
        if audioBoundary > 0 {
            let common = zip(context, words).prefix { $0 == $1 }.count
            audioBoundary = min(audioBoundary, common)
            var clamped: [Int] = []
            for boundary in directAudioBoundaries.map({ min($0, common) }) where clamped.last != boundary { clamped.append(boundary) }
            directAudioBoundaries = clamped
        }
        context = words; sentenceStarts = starts; desktopBoundaries = boundaries; changedAt = time; revision += 1
    }
    mutating func poll(at time: Double, phrase: String, similar: Bool, alternatives: [String] = [], rejectNegated: Bool = false, ending: Bool = false, dictionaries: PhraseDictionaries = .init(), patterns: [PhrasePattern]? = nil, directOnly: Bool = false, embeddedCommand: Bool = false, collectOccurrences: Bool = false, utteranceEnded: Bool = false, sequencePatterns: [PhrasePattern]? = nil,
                       onDecision: ((String, Double, Double) -> Void)? = nil) -> Bool {
        let patterns = patterns ?? ([phrase] + alternatives).map { PhrasePattern(text: $0, similar: similar, ending: ending, dictionaries: dictionaries) }
        if configuration != patterns || rejectsNegated != rejectNegated {
            configuration = patterns; rejectsNegated = rejectNegated; checkedRevision = -1
            reportedDecisionRevision = -1
        }
        guard heardSpeech, checkedRevision != revision || waitingForPause else { return false }
        if directOnly, suppliedSequence == nil {
            commandSequence = DirectCommandSequence(text: sourceText, timings: wordTimings, patterns: sequencePatterns ?? patterns)
        }
        // Alternative command wording shares one occurrence count, so a revised
        // hypothesis from "mute chat" to "silent chat" cannot toggle twice.
        var patternByRange: [Range<Int>: (index: Int, exact: Bool)] = [:]
        let junction = pauseJunction
        let continues = continuation?.configuration == patterns
        for (index, pattern) in patterns.enumerated() {
            let phraseWords = PhraseMatcher.words(pattern.text)
            for match in pattern.matches(in: context, timings: wordTimings,
                commandContinuation: { commandSequence.contains($0) }, pauseJunction: junction) {
                // Carried words can only begin one command of the same configuration that
                // ends in this fragment; they never act alone or replay. — Claude Opus 5.5
                if let junction, match.start < junction.index,
                   !(continues && match.start == 0 && match.end > junction.index) { continue }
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
        // A timed “Unmute speaker” also contains the short “Unmute”. Rejecting that
        // short prefix for its trailing word used to consume the same audio span and
        // suppress the complete request. Let the known complete restore own the span;
        // its normal mention/negation/freshness checks still decide acceptance. This
        // never revives audio already consumed by an earlier recognition update.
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
        let alignedTimings = wordTimings.flatMap { $0.map(\.word) == context ? $0 : nil }
        let audioRanges: [Range<Double>?] = candidates.map { match in
            guard let alignedTimings else { return nil }
            let start = alignedTimings[match.start].start, end = alignedTimings[match.end - 1].end
            return start.isFinite && end.isFinite && start <= end ? start..<max(end, start.nextUp) : nil // Fallback words may share one instant; keep their consumed identity.
        }
        waitingForPause = false
        occurrences.removeAll(keepingCapacity: true)
        var accepted: (start: Int, end: Int)?
        var evaluatedFreshOccurrence = false
        var rejection = "rejected_context"
        for (index, match) in candidates.enumerated() {
            let range = match.start..<match.end
            let pattern = patternByRange[range].map { patterns[$0.index] }
            if pattern?.isBareSpeakerRestore(context[range]) == true,
               (completeRestoreEnds[match.start] ?? 0) > match.end { continue }
            if index < consumedUntimed { continue }
            if let range = audioRanges[index] {
                if consumedAudioRanges.contains(where: { $0.overlaps(range) }) {
                    rememberConsumed(range)
                    continue
                }
            } else if index + 1 <= consumed { continue }
            evaluatedFreshOccurrence = true
            let weakSplit = patterns.contains { !$0.ending && $0.similar && PhraseMatcher.words($0.text) == ["hello", "chat"]
                && $0.dictionaries[PhraseMatcher.words($0.text).joined()] == nil }
                && PhraseMatcher.isWeakWakeVariant(context[match.start..<match.end].joined())
                && sentenceStarts.contains { $0 > match.start && $0 < match.end }
            if pattern?.isRewindCommand == true, RewindDuration.invalidPunctuation(sourceText, words: context, range: range) {
                consumed = index + 1; rememberConsumed(audioRanges[index]); continue
            }
            if let rewind = pattern?.rewindArgument(in: context, range: range) {
                // Seconds or the existing real word-time boundary close a duration.
                // An unfinished bare phrase/number still uses the model's final signal;
                // no post-keyword timer or whole-room silence gate is added.
                // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
                let ready: Bool
                switch rewind {
                case .seconds(_, let end, let hasUnit): ready = hasUnit || desktopBoundaries.contains(end)
                case .bare:
                    if Array(context.dropFirst(range.upperBound)) == ["now"] { ready = true }
                    else if case .value(_, let used) = CommandRepetition.count(in: context, after: range.upperBound) {
                        ready = context[range.upperBound + used - 1] == "times"
                    } else { ready = false }
                case .invalid: ready = false
                }
                if !utteranceEnded && (!ready || pattern?.awaitsCustomRewindContinuation(context, range: range) == true) {
                    waitingForPause = true; continue
                }
            }
            let bareSpeakerRestore = pattern?.isBareSpeakerRestore(context[range]) ?? false
            let bareSpeakerHush = pattern?.isBareSpeakerHush ?? false
            let bareNavigation = pattern?.isBareNavigation ?? false
            if bareSpeakerRestore || bareSpeakerHush || bareNavigation || pattern?.needsStandaloneUnsilence(context[range]) == true {
                let (_, end) = contextBounds(start: match.start, end: match.end, directOnly: true)
                var trailing = Array(context[match.end..<(bareSpeakerRestore ? context.count : end)])
                // Shush and Unshush stay immediate, including the existing explicit repeat syntax; unlike
                // bare restore it never waits for an utterance-end signal. — GPT-6.1 Sol
                if bareSpeakerHush || bareNavigation, case .value(_, let used) = CommandRepetition.count(in: trailing, after: 0) {
                    trailing.removeFirst(used)
                }
                if !isDirectCommand(start: match.start, end: match.end, allowEmbedded: embeddedCommand,
                                    allowLeadingHesitation: pattern?.hasLeadingHesitationSupport == true) || !trailing.allSatisfy({ $0 == "please" || $0 == "now" }) {
                    consumed = index + 1
                    rememberConsumed(audioRanges[index])
                    continue
                }
            }
            if directOnly && !isDirectCommand(start: match.start, end: match.end, allowEmbedded: embeddedCommand,
                                              allowLeadingHesitation: pattern?.hasLeadingHesitationSupport == true) {
                rejection = "rejected_context"
                consumed = index + 1
                rememberConsumed(audioRanges[index])
                continue
            }
            // A bare "unmute" may still become "unmute chat" in the next recognition update.
            // Use the existing utterance boundary only for these short speaker commands. — GPT-6.2 Sol
            if bareSpeakerRestore && !utteranceEnded {
                waitingForPause = true
                break
            }
            // The actual 4 December call ended when “Sent by ChatGPT” matched the
            // stock End homophone. Its preceding verb already proves attribution,
            // even in the partial text before “GPT” arrives; no extra delay is needed.
            // Keep standalone End spellings and other commands unchanged.
            // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            let attributionEnd = ending && isAttributionEnd(start: match.start)
            if attributionEnd || isMention(start: match.start, end: match.end, rejectNegated: rejectNegated, directOnly: directOnly) || weakSplit {
                rejection = "rejected_mention"
                consumed = index + 1
                rememberConsumed(audioRanges[index])
                continue
            }
            if requiredPause > 0, match.end < context.count {
                // A late transcript can already contain words after the pause.
                // Never infer that gap from punctuation or ASR arrival time.
                guard let timings = wordTimings, timings.map(\.word) == context,
                      timings[match.end].start.isFinite,
                      timings[match.end].start - timings[match.end - 1].end + 1e-9 >= requiredPause else { // Avoid rounding an exact configured gap below the boundary.
                    rejection = "rejected_pause"
                    consumed = index + 1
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
                    waitingForPause = true
                    break // Keep this occurrence pending; another audio frame can satisfy its pause.
                }
            }
            accepted = match
            // If one delayed hypothesis contains two physical output requests, the last destination wins.
            if collectOccurrences { occurrences.append(Occurrence(words: match.start..<match.end, audio: audioRanges[index],
                timed: DesktopSpeechBoundaries.hasAudioSpans(alignedTimings, in: match.start..<match.end), patternIndex: patternByRange[match.start..<match.end]?.index)) }
            if !speakerRoute && !collectOccurrences { break }
        }
        acceptedRange = accepted.map { $0.start..<$0.end }
        acceptedPatternIndex = acceptedRange.flatMap { patternByRange[$0]?.index }
        acceptedAcrossPause = junction.map { junction in acceptedRange.map { $0.lowerBound < junction.index } ?? false } ?? false
        let directAddress = accepted != nil
        checkedRevision = revision
        // Monotonic occurrence counts prevent corrections to an old sentence
        // from replaying either a rejected mention or an accepted address.
        if !waitingForPause {
            consumed = max(consumed, candidates.count)
            for (index, match) in candidates.enumerated() where !DesktopSpeechBoundaries.hasAudioSpans(alignedTimings, in: match.start..<match.end) {
                consumedUntimed = max(consumedUntimed, index + 1)
            }
            audioRanges.forEach { rememberConsumed($0) }
        }
        if evaluatedFreshOccurrence, let onDecision {
            let decision = directAddress ? (requiredPause > 0 ? "accepted_after_pause" : "accepted_without_pause") : (waitingForPause ? "waiting_for_pause" : rejection)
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

    private mutating func rememberConsumed(_ range: Range<Double>?) {
        guard let range else { return }
        // ASR can delete earlier words and renumber every later match. Audio
        // spans retain occurrence identity without replaying a corrected word.
        if let index = consumedAudioRanges.firstIndex(where: { $0.overlaps(range) }) {
            let old = consumedAudioRanges[index]
            consumedAudioRanges[index] = min(old.lowerBound, range.lowerBound)..<max(old.upperBound, range.upperBound)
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
        // A carried command is withdrawn by a later End exactly as one heard in a single context.
        let earlier = Array(Set(patterns.flatMap { $0.matches(in: context, timings: wordTimings, pauseJunction: pauseJunction) }.filter { $0.end <= end }.map { $0.start..<$0.end })) // Count the same ranges as poll when two spellings share one action.
        consumed = max(consumed, earlier.count)
        let alignedTimings = wordTimings.flatMap { $0.map(\.word) == context ? $0 : nil }
        if earlier.contains(where: { !DesktopSpeechBoundaries.hasAudioSpans(alignedTimings, in: $0) }) {
            consumedUntimed = max(consumedUntimed, earlier.count)
        }
        if let wordTimings, wordTimings.map(\.word) == context {
            for match in earlier {
                let start = wordTimings[match.lowerBound].start, finish = wordTimings[match.upperBound - 1].end
                if start.isFinite, finish.isFinite, start <= finish { rememberConsumed(start..<max(finish, start.nextUp)) }
            }
        }
        checkedRevision = -1
    }

    private func contextBounds(start: Int, end: Int, directOnly: Bool) -> (Int, Int) {
        // Only desktop direct commands use timed context slicing. Preserve the
        // tuned wake, End, audio and browser rules verbatim.
        let boundaries = directOnly ? (sentenceStarts + desktopBoundaries).sorted() : sentenceStarts
        let beginning = boundaries.last(where: { $0 <= start }) ?? 0
        let finish = boundaries.first(where: { $0 >= end }) ?? context.count
        return directOnly ? (max(beginning, commandSequence.before(start)), min(finish, commandSequence.after(end) ?? context.count)) : (beginning, finish)
    }
    private func isAttributionEnd(start: Int) -> Bool {
        guard context.indices.contains(start), ["by", "buy", "bye", "byte"].contains(context[start]) else { return false }
        // Use written context, not an acoustic gap: a gap inside “sent … by” does
        // not turn a label into a command addressed to Voice. — GPT-6.1 Sol
        let sentence = sentenceStarts.last(where: { $0 <= start }) ?? 0
        guard start > sentence else { return false }
        return ["sent", "send", "written", "created", "generated", "powered", "made",
                "provided", "received", "produced", "signed"].contains(context[start - 1])
    }

    private func isMention(start: Int, end: Int, rejectNegated: Bool, directOnly: Bool) -> Bool {
        if DesktopSpeechBoundaries.introducesQuotation(words: context, before: start, sentences: sentenceStarts) { return true }
        // A local duration boundary cannot erase a written negation before this
        // relative seek. Keep other command families' existing scope unchanged.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        if rejectNegated, configuration.contains(where: \.isRewindCommand) {
            let prefix = context[(sentenceStarts.last(where: { $0 <= start }) ?? 0)..<start].suffix(3)
            if prefix.contains(where: { ["not", "never", "don", "dont", "don’t", "stop"].contains($0) }) { return true }
            if end < context.count, Self.deferredOrQualified.contains(context[end]) { return true }
        }
        let (sentenceStart, sentenceEnd) = contextBounds(start: start, end: end, directOnly: directOnly)
        let boundary = directOnly ? (directAudioBoundaries.last(where: { $0 <= start }) ?? 0) : min(audioBoundary, start)
        let left = Array(context[max(boundary, sentenceStart)..<start].suffix(3))
        let right = Array(context[end..<sentenceEnd].prefix(3))
        // Mute requests are reversible toggles, so "don't mute chat" is not a
        // command. Leave the already-tuned wake behavior unchanged.
        if rejectNegated, left.contains(where: { ["not", "never", "don", "dont", "don’t", "stop"].contains($0) }) { return true }
        let referenceWords = DirectCommandSequence.referenceWords
        if left.contains(where: referenceWords.contains) { return true }
        if left.contains(where: { ["does", "doesn", "doesnt"].contains($0) }) { return true }
        if let last = left.last, ["about", "the", "your", "my", "configured", "literal"].contains(last) { return true }
        // These describe the wake feature, rather than addressing Chat. Leave
        // requests such as "Hello Chat, can you help?" deliberately permissive.
        if let first = right.first, ["is", "was", "does"].contains(first), right.count > 1,
           ["it", "there", "this", "that"].contains(right[1]) { return false }
        if let first = right.first, ["phrase", "detection", "detector", "trigger", "keyword", "command",
            "setting", "settings", "button", "feature", "app", "works", "worked", "working", "fails", "failed",
            "opens", "starts", "closes", "ends", "activates", "triggers", "detects", "hears", "listens", "uses",
            "is", "isn", "isnt", "was", "wasn", "does", "doesn", "doesnt"].contains(first) { return true }
        if right.first == "should", right.dropFirst().first == "work" { return true }
        return false
    }

    // Extraction of isDirectCommand's existing deferred wording; relative rewinds
    // also preserve it across a local acoustic boundary. — GPT-6.1 Sol
    private static let deferredOrQualified: Set<String> = ["later", "tomorrow", "tonight", "after", "when", "if", "unless", "on", "into"]

    private func isDirectCommand(start: Int, end: Int, allowEmbedded: Bool = false,
                                 allowLeadingHesitation: Bool = false) -> Bool {
        let (sentenceStart, sentenceEnd) = contextBounds(start: start, end: end, directOnly: true)
        // A hesitation inside a command cannot erase its preceding negation/reference.
        // Preserve the established non-direct wake/End rules. Found by Claude Opus 5.5.
        // Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        let boundary = directAudioBoundaries.last(where: { $0 <= start }) ?? 0
        let left = context[max(boundary, sentenceStart)..<start]
        let right = context[end..<sentenceEnd].drop(while: { $0 == "please" || $0 == "now" })
        let politeOpeners = DirectCommandSequence.polite
        // A fixed command is complete at its last keyword. Requiring an empty tail made
        // continued playback act like a silence gate. Preserve explicit plans and zoom's
        // target-taking prose; ordinary mention/negation checks still run in isMention.
        guard !(right.first.map(Self.deferredOrQualified.contains) ?? false) else { return false }
        if allowEmbedded, let first = right.first,
           ["never", "did", "didn", "didnt", "won", "wont"].contains(first) { return false }
        // The incident's “um Forward” is still a direct navigation request. Use the
        // written prefix after any validated earlier command, so a timed/audio gap
        // cannot erase “I said” or “don't” or let a custom phrase poison the next request.
        // Complete playback/view/navigation controls share this check; wake, End, speaker
        // silence and value prefixes keep their existing policy. — GPT-6.1 Sol
        if allowLeadingHesitation {
            let prefix = context[max(sentenceStarts.last(where: { $0 <= start }) ?? 0, commandSequence.before(start))..<start]
            let hesitations = DirectCommandSequence.hesitations
            // Keep the old anti-quotation/negation protection across a hesitation,
            // without letting an unrelated earlier "uh" poison this request.
            // Found by Claude Opus 5.5; fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            if prefix.contains(where: hesitations.contains),
               prefix.contains(where: DirectCommandSequence.protectedLead.contains) { return false }
            if left.allSatisfy({ politeOpeners.contains($0) || hesitations.contains($0) }) { return true }
        }
        if left.allSatisfy(politeOpeners.contains) { return true }
        // Ethan's "also switch speaker kitchen" and "but switch audio kitchen" arrived
        // inside a single recognition segment with other speech. A conjunction can start a
        // fresh imperative. Keep the ordinary quote, negation and qualified-command guards.
        if speakerRoute, let conjunction = left.lastIndex(where: { $0 == "also" || $0 == "but" }),
           left[left.index(after: conjunction)...].allSatisfy(politeOpeners.contains) {
            let previous = left[..<conjunction].last
            let governed: Set<String> = ["i", "we", "you", "they", "he", "she", "it", "ll", "can", "could", "may",
                                         "might", "must", "should", "will", "would", "to", "not", "never", "t",
                                         "anything", "nothing", "all", "everything", "only"]
            return previous.map { !governed.contains($0) } ?? true
        }
        // Exact absolute playback and configured speaker requests can interrupt narration.
        // Preserve the contrast rule above (“anything but…”), plus plans and mention checks;
        // no silence gap or post-keyword wait is added. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        if allowEmbedded {
            let governed: Set<String> = ["i", "we", "you", "they", "he", "she", "it", "ll", "will", "would", "should",
                "can", "could", "might", "may", "must", "to", "want", "wanna", "need", "try", "trying",
                "think", "thinking", "thought", "mean", "means", "meant", "pressed", "pressing", "clicked", "clicking",
                "except", "avoid", "without", "rather", "instead", "because", "cause", "why", "how", "come",
                "command", "typing", "typed", "type", "didn", "didnt", "won", "wont", "wouldn", "couldn",
                "shouldn", "isn", "wasn", "aren", "wouldnt", "couldnt", "shouldnt", "isnt", "wasnt", "arent"]
            if !left.suffix(3).contains(where: governed.contains) { return true }
        }
        return false
    }

    // Value commands retain their prefix's occurrence while ASR completes the
    // argument. Recheck the same context rules for the whole revised value.
    func permitsDirectCommand(in range: Range<Int>, allowEmbedded: Bool = false) -> Bool {
        guard range.lowerBound >= 0, range.upperBound <= context.count, !range.isEmpty else { return false }
        return isDirectCommand(start: range.lowerBound, end: range.upperBound, allowEmbedded: allowEmbedded)
            && !isMention(start: range.lowerBound, end: range.upperBound, rejectNegated: true, directOnly: true)
    }

    // Settings must reject a control that could fire before a destination arrives.
    // Preserve punctuation/leading context, but do not let later words hide that
    // partial-command conflict. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    func permitsDirectCommandPrefix(in range: Range<Int>, allowEmbedded: Bool = false) -> Bool {
        guard range.lowerBound >= 0, range.upperBound <= context.count, !range.isEmpty else { return false }
        var prefix = self
        prefix.context = Array(context.prefix(range.upperBound))
        prefix.sentenceStarts.removeAll { $0 >= range.upperBound }
        prefix.desktopBoundaries.removeAll { $0 >= range.upperBound }
        prefix.directAudioBoundaries.removeAll { $0 >= range.upperBound }
        return prefix.permitsDirectCommand(in: range, allowEmbedded: allowEmbedded)
    }

    // Ethan said “Switch audio”, paused, then “Computer” (4 December 2026). Nemotron re-primes
    // after about 2 s of quiet, H Chat reset every detector at that new context, and neither
    // half matched. Only the configured command's unfinished words at the very end of the
    // interrupted context continue, on their real spans moved to the shared capture clock.
    // They must be direct (the family's own quote, negation and mention rules), not yet
    // evaluated or claimed, and they reach only the next fragment's detector. The phrase's
    // existing total duration still applies across the pause. Source, device, model, gap,
    // stale, reply and setting boundaries never carry anything. Found by Codex (model unverified).
    // Fixed by Claude Opus 5.5. — Claude Opus 5.5; GPT-6.1 Sol
    struct PauseContinuation {
        // Words an earlier command already owns in the interrupted context, by index and model time.
        struct Claim {
            let words: Range<Int>
            let audio: Range<Double>?
        }
        private(set) var timings: [(word: String, start: Double, end: Double)]
        let pause: Double
        let configuration: [PhrasePattern]
        var words: [String] { timings.map(\.word) }

        // `capturedAt`/`inputAudioTime` are the interrupted context's last processed frame:
        // the same host mapping SpeechFrameFreshness uses for receipts.
        init?(interrupting detector: StandaloneWake, commands: [PhrasePattern], claimed: [Claim] = [], pause: Double,
              capturedAt: Double?, inputAudioTime: Double?, allowEmbedded: Bool = true) {
            guard pause.isFinite, pause >= 0, let capturedAt, let inputAudioTime, capturedAt.isFinite, inputAudioTime.isFinite,
                  let tail = detector.unfinishedCommand(commands, allowEmbedded: allowEmbedded),
                  let first = tail.timings.first, let last = tail.timings.last else { return nil }
            let audio = first.start..<max(last.end, first.start.nextUp)
            let spoken = detector.transcriptRange(tail.range) // Claims use the visible transcript's indices.
            guard !claimed.contains(where: { $0.words.overlaps(spoken) || $0.audio?.overlaps(audio) == true }) else { return nil }
            let host = capturedAt - inputAudioTime
            timings = tail.timings.map { (word: $0.word, start: $0.start + host, end: $0.end + host) }
            self.pause = pause
            configuration = commands
        }
        // The same words on the next context's model clock, from its own current frame.
        func resumed(capturedAt: Double?, inputAudioTime: Double?) -> Self? {
            guard let capturedAt, let inputAudioTime, capturedAt.isFinite, inputAudioTime.isFinite else { return nil }
            var next = self
            let model = inputAudioTime - capturedAt
            next.timings = timings.map { (word: $0.word, start: $0.start + model, end: $0.end + model) }
            return next
        }
        // Update handoff must protect only a prefix that can still finish under
        // the REAL command timing policy. Project the earliest future suffix
        // on this same clock; an expired prefix must not hold updates forever.
        // The existing measured pause credit remains unchanged. — Codex
        func canFinish(at time: Double, commands: [PhrasePattern]) -> Bool {
            guard time.isFinite, commands == configuration, let last = timings.last else { return false }
            let earliest = max(time, last.end)
            for command in commands {
                let tokens = PhraseMatcher.words(command.text)
                guard tokens.count > words.count, tokens.starts(with: words) else { continue }
                let future = tokens.dropFirst(words.count).map { (word: $0, start: earliest, end: earliest) }
                if PhraseMatcher.closeInTime(start: 0, end: tokens.count, tokens: tokens, timings: timings + future,
                    pauseJunction: PauseJunction(index: words.count, quietSeconds: pause)) { return true }
            }
            return false
        }
    }

    // The longest configured command prefix (at least two words) ending this context, if it
    // is still unfinished, unconsumed and directly addressed. A failed check never falls back
    // to a shorter tail. Carried words never chain into another boundary. — Claude Opus 5.5
    fileprivate func unfinishedCommand(_ patterns: [PhrasePattern], allowEmbedded: Bool)
        -> (range: Range<Int>, timings: [(word: String, start: Double, end: Double)])? {
        guard !patterns.isEmpty, configuration == patterns, checkedRevision == revision, !waitingForPause,
              let timings = wordTimings, timings.map(\.word) == context else { return nil }
        let longest = patterns.map { PhraseMatcher.words($0.text).count - 1 }.max() ?? 0
        for length in stride(from: min(longest, context.count - carriedWords), through: 2, by: -1) {
            let range = (context.count - length)..<context.count
            guard patterns.contains(where: {
                let expected = PhraseMatcher.words($0.text)
                return expected.count > length && expected.starts(with: context[range])
            }) else { continue }
            let spans = Array(timings[range])
            guard PhraseMatcher.closeInTime(start: range.lowerBound, end: range.upperBound, tokens: context, timings: timings),
                  let first = spans.first, let last = spans.last,
                  !consumedAudioRanges.contains(where: { $0.overlaps(first.start..<max(last.end, first.start.nextUp)) }),
                  permitsDirectCommandPrefix(in: range, allowEmbedded: allowEmbedded) else { return nil }
            return (range, spans)
        }
        return nil
    }

    // Installed only into a freshly reset detector, before its first words. — Claude Opus 5.5
    mutating func continueAfterPause(_ carried: PauseContinuation?) {
        guard let carried, !carried.timings.isEmpty, context.isEmpty, sourceText.isEmpty else { return }
        continuation = carried
    }

    // Dispatch, receipts and repeat counts use this fragment's own words: carried
    // words lead the detector's indices but not the visible transcript. — Claude Opus 5.5
    func transcriptRange(_ range: Range<Int>) -> Range<Int> {
        max(0, range.lowerBound - carriedWords)..<max(0, range.upperBound - carriedWords)
    }
}

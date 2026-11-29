import Foundation

// Ethan, 29 November 2026: “The volume rules should be like a reusable component that gets reused
// across all these different things that use volume.” This is the one editable owner of the spoken
// volume grammar shared by Spotify volume, Output volume and YouTube/Video volume: the 0–100
// absolute range, “to” before a value, percent units, plus/minus (and up/down) percentage points,
// the numeric-boundary guards and the trailing “times” rule. It has no device, player, receipt or
// persistence authority; each target keeps its own read/write and readback. Spotify adds its named
// presets on top. Extracted from SpotifyVolumePhrase's parseVolume/parseAdjustment without changing
// their accepted forms; up/down are new synonyms that still need an explicit amount. — Claude Opus 5.5
enum VolumeCommandGrammar {
    static let percentRange = VolumeAdjustment.percentRange
    // One original for the help sentence that explains relative changes on every volume command.
    static let relativeHelp = "Say plus ten or minus ten to raise or lower it by ten percentage points."
    static let raiseWords: Set<String> = ["plus", "up"]
    static let lowerWords: Set<String> = ["minus", "down"]
    // “Up to fifty” or “down to ten” could mean an absolute level or a change, so neither runs.
    // “Up two” stays +2, as “plus two” always has. A bare “up”/“down” has no amount; this grammar
    // never invents a step size.
    private static let ambiguousAfterDirection: Set<String> = ["to", "too"]
    private static let invalidUnits: Set<String> = ["hundred", "thousand", "point", "times", "percent", "per", "of", "second", "seconds", "sec", "secs", "minute", "minutes", "hour", "hours", "dollars", "pounds", "euros", "decibels", "db"]

    // Absolute or relative volume after a matched command prefix. `start` is the first word after it.
    static func parse(_ text: String, _ words: [String], _ start: Int) -> (value: VolumeAdjustment, end: Int)? {
        var at = start
        // The original optional “to” before plus/minus (“Set volume to plus ten”).
        if ["to", "two", "too"].contains(words[safe: at] ?? ""), ["plus", "minus"].contains(words[safe: at + 1] ?? "") { at += 1 }
        if let direction = words[safe: at], raiseWords.contains(direction) || lowerWords.contains(direction) {
            var amountStart = at + 1
            let synonym = direction == "up" || direction == "down"
            // Plus/minus keep their exact original form; “up by ten” and “down by ten” read naturally.
            if synonym, words[safe: amountStart] == "by" { amountStart += 1 }
            guard !(synonym && ambiguousAfterDirection.contains(words[safe: amountStart] ?? "")),
                  CommandNumber.read(words, at: amountStart) != nil,
                  let parsed = absolute(text, words, amountStart) else { return nil }
            return (.relative(lowerWords.contains(direction) ? -parsed.value : parsed.value), parsed.end)
        }
        guard let parsed = absolute(text, words, start) else { return nil }
        return (.absolute(parsed.value), parsed.end)
    }

    // The original Spotify numeric/unit/sign validation, unchanged.
    static func absolute(_ text: String, _ words: [String], _ start: Int) -> (value: Int, end: Int)? {
        let source = text as NSString
        let raw = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}]+")
        let spans = raw.matches(in: text, range: NSRange(location: 0, length: source.length)).map(\.range)
        guard spans.count == words.count else { return nil }
        var valueStart = start
        if ["to", "two", "too"].contains(words[safe: valueStart] ?? ""), CommandNumber.read(words, at: valueStart + 1) != nil { valueStart += 1 }
        guard let number = CommandNumber.read(words, at: valueStart), percentRange.contains(number.value) else { return nil }
        var end = valueStart + number.words
        // Minus signs are discarded by the shared word tokenizer; inspect
        // the original value boundary rather than accidentally setting +5.
        let start = spans[valueStart].location
        if start > 0, ["-", "−", "+"].contains(source.substring(with: NSRange(location: start - 1, length: 1))) { return nil }
        var hasUnit = false
        if words[safe: end] == "percent" { end += 1; hasUnit = true }
        else if words[safe: end] == "per", words[safe: end + 1] == "cent" { end += 2; hasUnit = true }
        else if words[safe: end] == "per", end + 1 == words.count { end += 1 }
        if end < words.count {
            let repeated: Bool
            if case .value(_, let used) = CommandRepetition.count(in: words, after: end) {
                repeated = words[end + used - 1] == "times"
            } else { repeated = false }
            // Do not turn “forty point five”, “one hundred five”, a planned
            // action, or an unsupported unit into a different volume.
            let pendingCount = hasUnit && CommandNumber.read(words, at: end).map { end + $0.words == words.count } == true
            guard repeated || pendingCount || (CommandNumber.read(words, at: end) == nil && !invalidUnits.contains(words[end])) else { return nil }
        }
        return (number.value, end)
    }
}

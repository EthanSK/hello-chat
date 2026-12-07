// OI-196 (Ethan, 7 December 2026): the transcript's typed argument evidence, composed once from the
// real parsers: Spotify, Output and YouTube/Video volume (absolute, signed or spoken relative
// amounts, units and Spotify's Normal/Lowered presets), named speed, and the Show Chat title.
// GateModel installs it as PhraseHighlights.argumentSpans; PhraseHighlightTests installs the same
// function. Rewind amounts, destination names, app names and repeat counts come from their own
// owners inside PhraseHighlights. Presentation only: admission never reads it. — Claude Opus 5.5
enum CommandArgumentPresentation {
    static func spans(in text: String, patterns: [PhrasePattern], excluding appNames: [Range<Int>] = []) -> [CommandArgumentSpan] {
        let titles = patterns.filter { $0.registeredSlot == .showChatPhrase }
        let title = titles.isEmpty ? nil : ShowChatPhrase.presentedTitle(in: text, patterns: titles, excluding: appNames)
        return ValueArgumentEvidence.presented(in: text, patterns: patterns) + (title.map { [$0] } ?? [])
    }
}

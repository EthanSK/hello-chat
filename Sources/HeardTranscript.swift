import SwiftUI

// Extraction of existing highlighted text rendering from HelloChatApp.swift.
// Shared by the live transcript panel and isolated visual previews.
struct HeardTranscript: View, Equatable {
    var text = ""
    var segments: [String]? = nil
    let phrase: String
    let endPhrase: String
    let similar: Bool
    let enabled: Bool
    var controlPhrases: [String] = PhraseMatcher.controlPhrases
    var patterns: [PhrasePattern]? = nil
    @State private var highlights = HighlightCache()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.segments == rhs.segments && lhs.phrase == rhs.phrase
            && lhs.endPhrase == rhs.endPhrase && lhs.similar == rhs.similar
            && lhs.enabled == rhs.enabled && lhs.controlPhrases == rhs.controlPhrases && lhs.patterns == rhs.patterns
    }
    var body: some View {
        let values = segments ?? (text.isEmpty ? [] : [text])
        if values.isEmpty {
            Text(enabled ? "Nothing heard yet" : "Start listening to see what's heard")
        } else {
            Text(highlights.render(values, configuration: .init(phrase: phrase, endPhrase: endPhrase, similar: similar, controlPhrases: controlPhrases, patterns: patterns)))
        }
    }

    // One Text preserves selection across recognition boundaries. Cache each
    // segment's expensive matching so a new word does not re-scan old speech.
    final class HighlightCache {
        struct Configuration: Equatable {
            let phrase: String
            let endPhrase: String
            let similar: Bool
            let controlPhrases: [String]
            var patterns: [PhrasePattern]? = nil
            var accepted: [PhraseHighlights.Accepted] = []
            var commandPrefix = ""
        }
        private var configuration: Configuration?
        private var sources: [String] = []
        private var rendered: [AttributedString] = []
        private var matchCaches: [PhraseHighlights.Cache] = []

        func render(_ segments: [String], configuration: Configuration) -> AttributedString {
            let configurationChanged = self.configuration != configuration || sources.count != segments.count
            self.configuration = configuration
            for (index, text) in segments.enumerated() {
                if index < sources.count, sources[index] == text, !configurationChanged { continue }
                if index >= matchCaches.count { matchCaches.append(PhraseHighlights.Cache()) }
                // Refusals and hidden continuation words belong only to the live document,
                // never an identical phrase in a previous transcript segment.
                var local = configuration
                if index != segments.count - 1 { local.accepted = []; local.commandPrefix = "" }
                let value = style(text, configuration: local, cache: matchCaches[index])
                if index < sources.count { sources[index] = text; rendered[index] = value }
                else { sources.append(text); rendered.append(value) }
            }
            if sources.count > segments.count {
                sources.removeLast(sources.count - segments.count)
                rendered.removeLast(rendered.count - segments.count)
                matchCaches.removeLast(matchCaches.count - segments.count)
            }
            var result = AttributedString()
            for (index, value) in rendered.enumerated() {
                if index > 0 { result.append(AttributedString("\n")) }
                result.append(value)
            }
            return result
        }
        private func style(_ text: String, configuration: Configuration, cache: PhraseHighlights.Cache) -> AttributedString {
            var result = AttributedString()
            let patterns = configuration.patterns ?? PhraseHighlights.configuredPatterns(phrase: configuration.phrase,
                endPhrase: configuration.endPhrase, similar: configuration.similar, controlPhrases: configuration.controlPhrases)
            for run in cache.runs(in: text, patterns: patterns, accepted: configuration.accepted,
                                  commandPrefix: configuration.commandPrefix) {
                var part = AttributedString(run.text)
                if let role = TranscriptHighlightStyle.Role(run) {
                    part.foregroundColor = role.color
                    part.backgroundColor = role.background
                    part.inlinePresentationIntent = .stronglyEmphasized
                    if role == .confirmed { part.underlineStyle = .single }
                    if let reason = run.reason { part[TranscriptHighlightStyle.ReasonAttribute.self] = reason }
                    part[TranscriptHighlightStyle.RoleAttribute.self] = role.rawValue
                }
                result.append(part)
            }
            return result
        }
    }
}

// Ethan's Live transcription legend. Deliberate skips use an orange outline
// without a fill. Only actual confirmation adds an
// underline. AppKit, SwiftUI and the legend share these roles. — GPT-6.3 Astra
enum TranscriptHighlightStyle {
    enum Role: String, CaseIterable {
        case heard, argument, sent, confirmed, skipped, failed
        init?(_ run: PhraseHighlights.Run) {
            if run.argument { self = .argument; return }
            guard run.kind != nil else { return nil }
            switch run.outcome {
            case .sent: self = .sent
            case .confirmed: self = .confirmed
            case .failed: self = .failed
            case .skipped: self = .skipped
            case nil: self = run.skipped ? .skipped : .heard
            }
        }
        var color: Color { Color(nsColor: nativeText) }
        var background: Color { Color(nsColor: nativeBackground) }
        var nativeText: NSColor {
            switch self {
            case .heard: return heardText
            case .argument: return argumentText
            case .sent: return srgb(0x130D21)
            case .confirmed: return srgb(0x051B12)
            case .skipped: return skippedOrange
            case .failed: return srgb(0x25040B)
            }
        }
        var nativeBackground: NSColor {
            switch self {
            case .heard: return .clear
            case .argument: return argumentBackground
            case .sent: return srgb(0xBF89FF)
            case .confirmed: return srgb(0x39E889)
            case .skipped: return .clear
            case .failed: return srgb(0xFF5866)
            }
        }
        func attributes(font: NSFont) -> [NSAttributedString.Key: Any] {
            var result: [NSAttributedString.Key: Any] = [.foregroundColor: nativeText, .backgroundColor: nativeBackground,
                .font: NSFont.boldSystemFont(ofSize: font.pointSize)]
            if self == .skipped { result[outlineKey] = skippedOrange }
            if self == .confirmed { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            return result
        }
    }
    static let outlineKey = NSAttributedString.Key("HChatSkippedOutline")
    static let skippedOrange = NSColor(name: "HChatTranscriptSkippedOrange") { appearance in
        switch appearance.bestMatch(from: appearances) {
        case .darkAqua: return srgb(0xFF962F)
        case .accessibilityHighContrastDarkAqua: return srgb(0xFFBD74)
        case .accessibilityHighContrastAqua: return srgb(0x763000)
        default: return srgb(0x9D4100)
        }
    }
    static let heardText = NSColor(name: "HChatTranscriptHeardText") { appearance in
        switch appearance.bestMatch(from: appearances) {
        case .darkAqua: return srgb(0xD5A4FF)
        case .accessibilityHighContrastDarkAqua: return srgb(0xE6C6FF)
        case .accessibilityHighContrastAqua: return srgb(0x4C087D)
        default: return srgb(0x6815A5)
        }
    }
    struct ReasonAttribute: AttributedStringKey {
        typealias Value = String
        static let name = "HChatTranscriptReason"
    }
    // Carries the semantic role through AttributedString, so the native renderer never infers a
    // role back from a colour value.
    enum RoleAttribute: AttributedStringKey {
        typealias Value = String
        static let name = "HChatTranscriptHighlightRole"
    }
    static let appearances: [NSAppearance.Name] = [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
    private static func srgb(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
    // The argument palette for each supported appearance. The dynamic colours below pick from it
    // with the appearance's best match; TranscriptRenderingTests checks every entry directly, as an
    // offscreen view cannot be given the system's Increase contrast appearance.
    static func argumentPalette(_ name: NSAppearance.Name?) -> (text: NSColor, background: NSColor) {
        switch name {
        case .darkAqua?: return (srgb(0xA6DBFF), srgb(0x8AD0FF, alpha: 0.18))
        case .accessibilityHighContrastDarkAqua?: return (srgb(0xB5E2FF), srgb(0x8AD0FF, alpha: 0.18))
        case .accessibilityHighContrastAqua?: return (srgb(0x004A99), srgb(0x5AC8FA, alpha: 0.30))
        default: return (srgb(0x0A56A6), srgb(0x5AC8FA, alpha: 0.22))
        }
    }
    static let argumentText = NSColor(name: "HChatTranscriptArgumentText") { appearance in
        TranscriptHighlightStyle.argumentPalette(appearance.bestMatch(from: TranscriptHighlightStyle.appearances)).text
    }
    static let argumentBackground = NSColor(name: "HChatTranscriptArgumentBackground") { appearance in
        TranscriptHighlightStyle.argumentPalette(appearance.bestMatch(from: TranscriptHighlightStyle.appearances)).background
    }
    // The native Home transcript's attributes, from the same roles. — Claude Opus 5.5
    static func native(_ styled: AttributedString, font: NSFont) -> NSAttributedString {
        let native = NSMutableAttributedString(string: String(styled.characters), attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        var location = 0
        for run in styled.runs {
            let length = String(styled.characters[run.range]).utf16.count
            if let raw = run[RoleAttribute.self], let role = Role(rawValue: raw) {
                var attributes = role.attributes(font: font)
                if let reason = run[ReasonAttribute.self] { attributes[.toolTip] = reason }
                native.addAttributes(attributes, range: NSRange(location: location, length: length))
            }
            location += length
        }
        return native
    }
}

// Draw one unfilled box per line of the skipped phrase, behind the native
// glyphs. Keep native selection, wrapping, copying and reason tooltips intact.
final class TranscriptLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        guard glyphs.length > 0, let storage = textStorage else { return }
        let visible = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(TranscriptHighlightStyle.outlineKey, in: visible) { value, range, _ in
            guard let color = value as? NSColor else { return }
            // A redraw can cover only the middle of a phrase. Expand to the
            // whole attribute before clipping its geometry at line breaks.
            var whole = NSRange()
            _ = storage.attribute(TranscriptHighlightStyle.outlineKey, at: range.location,
                                  longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
            let marked = self.glyphRange(forCharacterRange: whole, actualCharacterRange: nil)
            color.setStroke()
            self.enumerateLineFragments(forGlyphRange: marked) { _, used, container, line, _ in
                let span = NSIntersectionRange(marked, line)
                guard span.length > 0 else { return }
                let bounds = self.boundingRect(forGlyphRange: span, in: container)
                let left = max(0, bounds.minX - 2.25)
                let right = min(container.containerSize.width, bounds.maxX + 2.25)
                let box = NSRect(x: left + origin.x, y: used.minY + origin.y,
                                 width: right - left, height: used.height).insetBy(dx: 0.5, dy: 0.5)
                guard box.width > 0, box.height > 0 else { return }
                let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
                path.lineWidth = 1
                path.stroke()
            }
        }
    }
}

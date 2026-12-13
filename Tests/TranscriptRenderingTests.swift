// Check current-batch transcript styling without a window, microphone or Voice keys.
import SwiftUI
import AppKit

@main enum TranscriptRenderingTests {
    static func main() {
        let cache = HeardTranscript.HighlightCache()
        let configuration = HeardTranscript.HighlightCache.Configuration(phrase: "Hello Chat", endPhrase: "Bye Chat", similar: true, controlPhrases: PhraseMatcher.controlPhrases)
        let longBatch = "CURRENT BATCH " + String(repeating: "recognised words stay scrollable ", count: 100)
        precondition(String(cache.render([longBatch], configuration: configuration).characters) == longBatch, "A long current batch must not be cut back to the old 600-character suffix")
        let nextBatch = "NEXT BATCH ONLY"
        precondition(String(cache.render([nextBatch], configuration: configuration).characters) == nextBatch, "A new batch replaces the earlier batch without accumulating it")
        let separate = cache.render(["Hello", "Chat"], configuration: configuration)
        precondition(String(separate.characters) == "Hello\nChat")
        precondition(separate.runs.allSatisfy { $0.foregroundColor == nil }, "Separate contexts must not invent a highlighted command")
        let revised = cache.render(["Hello", "Chat is open. Mute Chat"], configuration: configuration)
        precondition(String(revised.characters) == "Hello\nChat is open. Mute Chat", "Revising the current segment preserves completed words")
        precondition(revised.runs.contains { $0.foregroundColor == TranscriptHighlightStyle.Role.heard.color }, "The current segment still highlights its complete exact command")
        let shortened = cache.render(["Earlier words"], configuration: configuration)
        precondition(String(shortened.characters) == "Earlier words", "A shorter new session cannot retain stale segments")
        precondition(cache.render([], configuration: configuration).characters.isEmpty)
        let custom = HeardTranscript.HighlightCache.Configuration(phrase: "Start Lantern", endPhrase: "End Lantern", similar: false, controlPhrases: [])
        let changed = cache.render(["Start Lantern"], configuration: custom)
        precondition(changed.runs.contains { $0.foregroundColor == TranscriptHighlightStyle.Role.heard.color }, "Changed phrase settings replace cached highlighting")
        let speech = "I said Finger Bought. Finger Bought!"
        let match = PhraseHighlights.Accepted(phrase: "finger bought", range: 4..<6, in: speech)!
        let plain = cache.render([speech], configuration: custom)
        precondition(plain.runs.allSatisfy { $0.foregroundColor == nil })
        var accepted = custom
        accepted.accepted = [match]
        let styled = cache.render([speech], configuration: accepted)
        let colored = styled.runs.filter { $0.foregroundColor != nil }
        precondition(colored.count == 1 && colored.first?.foregroundColor == TranscriptHighlightStyle.Role.heard.color
                     && colored.first.map { String(styled.characters[$0.range]) } == "Finger Bought",
                     "A newly accepted custom range restyles unchanged text in the heard colour")
        refusalChecks(cache: cache)
        argumentRoleChecks(cache: cache, configuration: configuration)
        print("Transcript rendering: full text, separate-context highlights, revisions, resets and changed phrases passed")
    }

    // The same retained transcript must restyle without new speech. An ordinary match never
    // inherits another occurrence's refusal, even inside a title or a corrected value.
    static func refusalChecks(cache: HeardTranscript.HighlightCache) {
        let text = "zum in then zoom in and zoom in"
        var config = HeardTranscript.HighlightCache.Configuration(phrase: "Hello Chat", endPhrase: "Bye Chat", similar: true, controlPhrases: [])
        config.patterns = [PhrasePattern(slot: .zoomInPhrase, text: "Zoom in", similar: true,
                                        dictionaries: PhraseDictionaries(["zoomin": ["zum in"]]))]
        func roles(_ accepted: [PhraseHighlights.Accepted]) -> [String] {
            config.accepted = accepted
            let styled = cache.render([text], configuration: config)
            return styled.runs.compactMap { run in
                run[TranscriptHighlightStyle.RoleAttribute.self].map { $0 + ":" + String(styled.characters[run.range]) }
            }
        }
        let all = ["heard:zum in", "heard:zoom in", "heard:zoom in"]
        precondition(roles([]) == all)
        func mark(_ range: Range<Int>, owner: String = "zoomInPhrase") -> PhraseHighlights.Accepted {
            PhraseHighlights.Accepted(occurrence: PhraseMatcher.words(text)[range].joined(separator: " "),
                range: range, in: text, action: owner)!.withSkipped(true)
        }
        precondition(roles([mark(3..<5)]) == ["heard:zum in", "skipped:zoom in", "heard:zoom in"])
        let two = cache.render([text, text], configuration: config)
        precondition(two.runs.filter { $0.foregroundColor == TranscriptHighlightStyle.Role.skipped.color }.count == 1)
        precondition(roles([mark(0..<2), mark(6..<8)]) == ["skipped:zum in", "heard:zoom in", "skipped:zoom in"])
        precondition(roles([mark(3..<5, owner: "customScript"), mark(2..<5)]) == all)
        for (state, role) in [(PhraseHighlights.Outcome.confirmed, TranscriptHighlightStyle.Role.confirmed),
                              (.sent, .sent), (.skipped, .skipped), (.failed, .failed)] {
            config.accepted = [mark(3..<5).withOutcome(state, reason: state == .skipped ? "fixture" : nil)]
            let current = cache.render([text], configuration: config)
            let native = TranscriptHighlightStyle.native(current, font: .systemFont(ofSize: 13))
            let attrs = native.attributes(at: (text as NSString).range(of: "zoom in").location, effectiveRange: nil)
            precondition(attrs[.backgroundColor] as? NSColor == role.nativeBackground)
            precondition(role.nativeBackground.alphaComponent == (state == .skipped ? 0 : 1))
            precondition((attrs[TranscriptHighlightStyle.outlineKey] as? NSColor) ==
                (state == .skipped ? TranscriptHighlightStyle.skippedOrange : nil))
            precondition(native.attribute(TranscriptHighlightStyle.outlineKey, at: 0, effectiveRange: nil) == nil)
            precondition((attrs[.underlineStyle] != nil) == (state == .confirmed))
            precondition((attrs[.toolTip] != nil) == (state == .skipped))
            precondition(native.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor.clear)
        }
        let wrong = PhraseHighlights.Accepted(occurrence: "zoom in", range: 3..<5, in: "an earlier document zoom in",
                                              action: "zoomInPhrase")!.withSkipped(true)
        precondition(roles([wrong]) == all)
        let custom = "Fixture light"
        let matched = PhraseHighlights.Accepted(phrase: custom, range: 0..<2, in: custom)!
        let skip = PhraseHighlights.Accepted(occurrence: custom, range: 0..<2, in: custom, action: "customScript")!.withSkipped(true)
        config.accepted = [matched, skip]
        precondition(cache.render([custom], configuration: config).runs.first?.foregroundColor == TranscriptHighlightStyle.Role.skipped.color)
        let signed = "Volume +10"
        let typed = PhraseHighlights.Accepted(occurrence: "Volume 10", range: 0..<2, in: signed, action: "customScript")!.withSkipped(true)
        let amount = PhraseHighlights.Accepted(phrase: "Volume 10", range: 0..<2, in: signed)!
        config.accepted = [typed, amount]
        precondition(cache.render([signed], configuration: config).runs.first?.foregroundColor == TranscriptHighlightStyle.Role.skipped.color)
        precondition(cache.render(["Volume −10"], configuration: config).runs.first?.foregroundColor == TranscriptHighlightStyle.Role.heard.color)
        let ending = PhraseHighlights.Accepted(occurrence: "pie chart", range: 0..<2, in: "pie chart",
                                              action: PhraseSlot.sleepPhrase.rawValue, finalEnd: true)!
        config.accepted = [ending]
        precondition(cache.render(["pie chart"], configuration: config).runs.first?.foregroundColor == TranscriptHighlightStyle.Role.heard.color)
        config.accepted = []
        precondition(cache.render(["pie chart"], configuration: config).runs.first?.foregroundColor == nil)
        for kind in [PhraseMatcher.MatchKind.exact, .dictionary, .fuzzy] {
            let heard = TranscriptHighlightStyle.Role(.init(text: "fixture", kind: kind))
            precondition(heard?.color == TranscriptHighlightStyle.Role.heard.color && heard?.nativeText == TranscriptHighlightStyle.Role.heard.nativeText)
            let refused = TranscriptHighlightStyle.Role(.init(text: "fixture", kind: kind, skipped: true))
            precondition(refused?.color == TranscriptHighlightStyle.Role.skipped.color && refused?.nativeText == TranscriptHighlightStyle.Role.skipped.nativeText)
        }
        print("Transcript refusals: spelling, occurrence, owner, raw sign, final End and cached restyle passed")
    }

    // OI-196 (Ethan, 7 December 2026): one light-blue argument role, separate from the command
    // colours, readable in every supported appearance. Checked through the real HighlightCache and
    // the native Home attributes, by WCAG contrast against the resolved system backgrounds, and by
    // an offscreen NSTextView render (no window, no screen capture). An optional first argument is
    // a directory for the rendered PNGs. — Claude Opus 5.5
    static func argumentRoleChecks(cache: HeardTranscript.HighlightCache, configuration: HeardTranscript.HighlightCache.Configuration) {
        PhraseHighlights.repeatCountsEnabled = { _ in true }
        var withArguments = configuration
        withArguments.patterns = [PhrasePattern(slot: .rewindVideoPhrase, text: "Rewind video", similar: true, dictionaries: .init()),
                                  PhrasePattern(slot: .zoomInPhrase, text: "Zoom in", similar: true, dictionaries: .init())]
        let sample = "Rewind video twenty seconds, then zoom in three times."
        let styled = cache.render([sample], configuration: withArguments)
        let roles = styled.runs.compactMap { run in
            run[TranscriptHighlightStyle.RoleAttribute.self].map { $0 + ":" + String(styled.characters[run.range]) }
        }
        precondition(String(styled.characters) == sample, "The argument role keeps the transcript's characters")
        precondition(roles == ["heard:Rewind video", "argument:twenty seconds", "heard:zoom in", "argument:three times"],
                     "Command words and their arguments carry separate roles: \(roles)")
        precondition(styled.runs.filter { $0[TranscriptHighlightStyle.RoleAttribute.self] == "argument" }.allSatisfy {
            $0.foregroundColor != nil && $0.foregroundColor != .green && $0.foregroundColor != .orange && $0.foregroundColor != .purple
        }, "The argument role never reuses a command colour")

        let font = NSFont.systemFont(ofSize: 13)
        let native = TranscriptHighlightStyle.native(styled, font: font)
        let source = native.string as NSString
        func attributes(of text: String) -> [NSAttributedString.Key: Any] {
            native.attributes(at: source.range(of: text).location, effectiveRange: nil)
        }
        precondition(native.string == sample, "The native transcript keeps the same characters")
        precondition(attributes(of: "Rewind")[.foregroundColor] as? NSColor == TranscriptHighlightStyle.Role.heard.nativeText, "Native command words use the heard colour")
        precondition(attributes(of: "twenty")[.foregroundColor] as? NSColor == TranscriptHighlightStyle.argumentText
                     && attributes(of: "twenty")[.backgroundColor] as? NSColor == TranscriptHighlightStyle.argumentBackground
                     && (attributes(of: "twenty")[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true,
                     "Native argument words use the shared argument palette")
        precondition(attributes(of: "then")[.foregroundColor] as? NSColor == NSColor.labelColor, "Neutral words keep the label colour")

        typealias RGBA = (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)
        func resolved(_ color: NSColor, _ appearance: NSAppearance) -> RGBA {
            var value: RGBA = (0, 0, 0, 0)
            appearance.performAsCurrentDrawingAppearance {
                guard let srgb = color.usingColorSpace(.sRGB) else { preconditionFailure("\(color) has no sRGB value") }
                value = (srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent)
            }
            return value
        }
        func over(_ top: RGBA, _ base: RGBA) -> RGBA {
            (top.a * top.r + (1 - top.a) * base.r, top.a * top.g + (1 - top.a) * base.g, top.a * top.b + (1 - top.a) * base.b, 1)
        }
        func luminance(_ c: RGBA) -> CGFloat {
            func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        }
        func contrast(_ a: RGBA, _ b: RGBA) -> CGFloat {
            let (x, y) = (luminance(a), luminance(b))
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        func hue(_ c: RGBA) -> (hue: CGFloat, saturation: CGFloat) {
            let color = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
            return (color.hueComponent * 360, color.saturationComponent)
        }
        func distance(_ a: CGFloat, _ b: CGFloat) -> CGFloat { min(abs(a - b), 360 - abs(a - b)) }
        var report: [String] = []
        // Each palette entry is checked directly. An offscreen view cannot be given the system's
        // Increase contrast appearance (NSAppearance(named:) falls back to its base appearance), so
        // the high-contrast palettes are checked on their base appearance's surfaces and on pure
        // white or black, and the report says whether the dynamic colour itself reached them.
        for name in TranscriptHighlightStyle.appearances {
            guard let appearance = NSAppearance(named: name) else { preconditionFailure("No \(name.rawValue) appearance") }
            let palette = TranscriptHighlightStyle.argumentPalette(name)
            let text = resolved(palette.text, appearance)
            let tint = resolved(palette.background, appearance)
            let light = [.aqua, .accessibilityHighContrastAqua].contains(name)
            let highContrast = [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua].contains(name)
            let reached = appearance.bestMatch(from: TranscriptHighlightStyle.appearances) == name
            precondition(reached || highContrast, "The \(name.rawValue) appearance resolves offscreen")
            if reached {
                let dynamicText = resolved(TranscriptHighlightStyle.argumentText, appearance)
                let dynamicTint = resolved(TranscriptHighlightStyle.argumentBackground, appearance)
                precondition([text.r - dynamicText.r, text.g - dynamicText.g, text.b - dynamicText.b, tint.a - dynamicTint.a].allSatisfy { abs($0) < 0.002 },
                             "The dynamic argument colours use the \(name.rawValue) palette")
            }
            report.append("\(name.rawValue) dynamic colour \(reached ? "resolved offscreen" : "not reachable offscreen, palette checked directly")")
            precondition(text.a == 1, "Argument text is opaque in \(name.rawValue)")
            // Home draws the transcript without its own background inside a grouped Form section,
            // so also bound the surface: pure white or black, and a section grey darker (light) or
            // lighter (dark) than the system's grouped surfaces.
            let extreme = light ? NSColor.white : NSColor.black
            let section = light ? NSColor(srgbRed: 0xE5 / 255.0, green: 0xE5 / 255.0, blue: 0xE5 / 255.0, alpha: 1)
                : NSColor(srgbRed: 0x3A / 255.0, green: 0x3A / 255.0, blue: 0x3A / 255.0, alpha: 1)
            for (label, base) in [("text", NSColor.textBackgroundColor), ("window", .windowBackgroundColor), ("control", .controlBackgroundColor),
                                  (light ? "white" : "black", extreme), (light ? "section #E5E5E5" : "section #3A3A3A", section)] {
                let surface = resolved(base, appearance)
                let highlighted = over(tint, surface)
                let ratio = contrast(text, highlighted)
                report.append("\(name.rawValue) \(label): \(String(format: "%.2f", ratio)):1")
                precondition(ratio >= 4.5, "Argument text is readable on its highlight over the \(label) background in \(name.rawValue): \(ratio)")
                precondition(max(abs(highlighted.r - surface.r), abs(highlighted.g - surface.g), abs(highlighted.b - surface.b)) >= 0.04,
                             "The argument highlight is visible over the \(label) background in \(name.rawValue)")
                if highContrast {
                    let standard = TranscriptHighlightStyle.argumentPalette(light ? .aqua : .darkAqua)
                    let standardRatio = contrast(resolved(standard.text, appearance), over(resolved(standard.background, appearance), surface))
                    precondition(ratio > standardRatio, "Increase contrast raises the argument contrast over the \(label) background: \(ratio) vs \(standardRatio)")
                }
            }
            let argumentHue = hue(text)
            precondition(argumentHue.saturation >= 0.25 && (180...235).contains(argumentHue.hue),
                         "Argument text reads as blue in \(name.rawValue): \(argumentHue)")
            for (label, command) in [("green", NSColor.systemGreen), ("orange", .systemOrange), ("purple", .systemPurple)] {
                let separation = distance(argumentHue.hue, hue(resolved(command, appearance)).hue)
                precondition(separation >= 40, "Argument blue is distinct from command \(label) in \(name.rawValue): \(separation)°")
            }
            // This palette's colours in place of the dynamic ones, so every entry is drawn.
            let drawnText = NSMutableAttributedString(attributedString: native)
            drawnText.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: drawnText.length)) { value, range, _ in
                guard value as? NSColor == TranscriptHighlightStyle.argumentBackground else { return }
                drawnText.addAttributes([.foregroundColor: palette.text, .backgroundColor: palette.background], range: range)
            }

            // Offscreen render on the bounding section grey: the highlight and text colour actually
            // reach pixels in the argument, and the drawn highlight keeps readable contrast.
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 36))
            view.appearance = appearance
            view.drawsBackground = true
            view.backgroundColor = section
            view.textStorage?.setAttributedString(drawnText)
            guard let layout = view.layoutManager, let container = view.textContainer,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { preconditionFailure("Offscreen text view") }
            layout.ensureLayout(for: container)
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let glyphs = layout.glyphRange(forCharacterRange: source.range(of: "twenty seconds"), actualCharacterRange: nil)
            var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            rect.origin.x += view.textContainerOrigin.x; rect.origin.y += view.textContainerOrigin.y
            let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
            func pixel(_ x: Int, _ y: Int) -> RGBA? {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
                return (color.redComponent, color.greenComponent, color.blueComponent, 1)
            }
            func delta(_ a: RGBA, _ b: RGBA) -> CGFloat { max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) }
            // The highlight as actually drawn is the most common colour inside the argument's
            // rectangle (AppKit may blend in another colour space than this sRGB estimate).
            var counts: [String: (color: RGBA, count: Int)] = [:]
            var nearestText: CGFloat = 1
            for y in Int((rect.minY + 1) * scale)..<Int((rect.maxY - 1) * scale) {
                for x in Int((rect.minX + 1) * scale)..<Int((rect.maxX - 1) * scale) {
                    guard let p = pixel(x, y) else { continue }
                    let key = String(format: "%.3f %.3f %.3f", p.r, p.g, p.b)
                    counts[key] = (p, (counts[key]?.count ?? 0) + 1)
                    nearestText = min(nearestText, delta(p, text))
                }
            }
            guard let drawn = counts.values.max(by: { $0.count < $1.count })?.color,
                  let surface = pixel(bitmap.pixelsWide - 2, bitmap.pixelsHigh - 2) else { preconditionFailure("Rendered pixels") }
            let estimate = over(tint, resolved(section, appearance))
            let drawnRatio = contrast(text, drawn)
            report.append("\(name.rawValue) render: \(String(format: "%.2f", drawnRatio)):1 on the drawn highlight (Δ\(String(format: "%.3f", delta(drawn, estimate))) from estimate), text Δ\(String(format: "%.3f", nearestText))")
            precondition(drawnRatio >= 4.5 && delta(drawn, surface) >= 0.04 && delta(drawn, estimate) <= 0.08 && nearestText <= 0.12,
                         "The rendered argument shows a visible highlight with readable text in \(name.rawValue): \(drawnRatio), \(delta(drawn, surface)), \(delta(drawn, estimate)), \(nearestText)")
            if CommandLine.arguments.count > 1, let png = bitmap.representation(using: .png, properties: [:]) {
                let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
                try? png.write(to: directory.appendingPathComponent("transcript-argument-\(name.rawValue).png"))
            }
        }
        print("Transcript argument role: " + report.joined(separator: "; "))
    }
}

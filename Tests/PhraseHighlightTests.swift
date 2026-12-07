import Foundation

@main enum PhraseHighlightTests {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        func runs(_ text: String, _ phrase: String = "Hello Chat", _ similar: Bool = true, end: String = "", limit: Int? = nil) -> [PhraseHighlights.Run] {
            PhraseHighlights.runs(in: text, phrase: phrase, endPhrase: end, similar: similar, limit: limit)
        }
        let original = "🎙️ Café: Hello, CHAT! As well chat. HelloChad — ordinary words."
        let longTranscript = "Hello Chat. " + String(repeating: "Earlier speech. ", count: 100) + "Unsilenced Chat."
        check(runs(longTranscript).map(\.text).joined() == longTranscript, "The live transcript never drops its earlier characters")
        check(runs(longTranscript).first?.kind == .exact, "Earlier text remains highlighted beyond 600 characters")
        check(runs("Unsilenced Voice.").filter { $0.kind != nil }.map(\.kind) == [.dictionary], "The renamed stock Voice phrase uses dictionary orange")
        check(runs("Unsilenced Voice", "Hello Chat", false).allSatisfy { $0.kind == nil }, "Exact-only mode does not accept added audio variants")
        let microphoneText = "Mute, CHAT! Silence Voice. Silence Chat. mute charts."
        let microphoneRuns = runs(microphoneText)
        check(microphoneRuns.map(\.text).joined() == microphoneText, "Microphone highlighting preserves the exact transcript")
        check(microphoneRuns.filter { $0.kind != nil }.map(\.text) == ["Mute, CHAT", "Silence Voice", "Silence Chat"], "All stock controls highlight without fuzzy lookalikes")
        check(microphoneRuns.filter { $0.kind != nil }.allSatisfy { $0.kind == .exact }, "Microphone commands use the existing exact-match green classification")
        check(runs("Silence Voice", "Start Lantern", false, end: "End Lantern").first?.kind == .exact, "Voice controls are independent of custom wake/end phrases and similar-word mode")
        check(runs("Mute Chad. Silenced Voice. Silence Chad.").filter { $0.kind != nil }.map(\.kind) == [.dictionary, .dictionary, .dictionary], "Controlled audio mishearings use dictionary orange")
        check(runs("Mute Chad", "Hello Chat", false).allSatisfy { $0.kind == nil }, "Exact-only mode disables the microphone dictionary")
        check(runs("mute charts. silent cat.").allSatisfy { $0.kind == nil }, "The microphone dictionary does not accept other actions or broad lookalikes")
        let customMicrophone = PhraseHighlights.runs(in: "Quiet Lantern. Mute Chat.", phrase: "Hello Chat", similar: true, controlPhrases: ["Quiet Lantern"])
        check(customMicrophone.filter { $0.kind != nil }.map(\.text) == ["Quiet Lantern"], "Custom microphone phrases replace defaults in highlighting")
        let styled = runs(original)
        check(styled.map(\.text).joined() == original, "Never rewrite recognized text, punctuation or emoji")
        check(styled.filter { $0.kind == .exact }.map(\.text) == ["Hello, CHAT"], "Exact normalized match has original source range")
        check(styled.filter { $0.kind == .dictionary }.map(\.text) == ["As well chat", "HelloChad"], "Dictionary ranges share the detector")
        check(runs("Hey Chatt", "Hey Chat").allSatisfy { $0.kind == nil }, "Custom phrase no longer gets fuzzy highlights")
        check(runs("Hey Chat", "Hey Chat").first?.kind == .exact, "Custom exact phrase wins")
        check(runs("H E L L O C H A T").map(\.text).joined() == "H E L L O C H A T", "Spelled letters preserve text around the detector's accepted span")
        check(runs("Hello Chat / Harlow Chat", "Hello Chat", false).filter { $0.kind != nil }.count == 1, "Exact-only preference excludes aliases")
        check(runs("My phrase", "My phrase").first?.kind == .exact, "Uses saved custom phrase")
        check(runs("Hello Chat", "Different phrase").allSatisfy { $0.kind == nil }, "No hardcoded default highlighting")
        check(runs("Hello Chat", limit: 5).map(\.text).joined() == " Chat", "Bounded suffix remains identical")
        check(runs("Hello Chat", limit: 5).allSatisfy { $0.kind == nil }, "No highlighting an incomplete clipped command")
        check(runs("hello chat").first?.kind == .exact, "Complete phrase at both boundaries")
        check(runs("hello chat hello chad hello chat").filter { $0.kind != nil }.count == 3, "All occurrences highlighted once")
        check(runs("hello chance").first?.kind == .dictionary, "Wake prefix uses the shared dictionary highlight")
        check(runs("hello chance", "Hello Chat", false).allSatisfy { $0.kind == nil }, "Exact mode does not highlight the new alias")
        check(runs("I said Hello Chat").contains { $0.kind == .exact }, "Textual highlight does not claim context accepted activation")
        check(runs("pie charts and by that").allSatisfy { $0.kind == nil }, "Unmatched text remains neutral")
        check(runs("it's too high at low speed").allSatisfy { $0.kind == nil }, "Ordinary high at cannot highlight as a wake")
        check(runs("high at. Hi Chat. High Chat").allSatisfy { $0.kind == nil }, "Hi/High are not default Hello aliases")
        check(runs("high chat. Hello Chat").filter { $0.kind != nil }.map(\.text) == ["Hello Chat"], "A later real Hello still highlights")
        check(runs("Hi Chat", "Hi Chat").first?.kind == .exact, "Explicit custom Hi phrase still highlights")
        check(runs("High At", "High At", false).first?.kind == .exact, "An exact custom phrase remains available")
        check(runs("").isEmpty && runs("Hello Chat", limit: 0).isEmpty, "Empty and zero viewport")
        check(runs("... 👋").map(\.text).joined() == "... 👋", "No token input preserved")
        let screenshot = "Hello, this is a test. What's going on? Hello chat. Bye chat by chat why does the end voice end phrase not highlight"
        let both = runs(screenshot, end: "Bye Chat")
        check(both.map(\.text).joined() == screenshot, "Both command highlights preserve the exact screenshot transcript")
        let commands = both.filter { $0.kind != nil }
        check(commands.map(\.text) == ["Hello chat", "Bye chat", "by chat"], "Wake, exact end and misheard end all highlight")
        check(commands.map(\.kind) == [.exact, .exact, .dictionary], "Closing aliases use the detector's end-only dictionary")
        check(runs("Bye, CHAT! ByteChat. by charts.", end: "Bye Chat").filter { $0.kind != nil }.map(\.kind) == [.exact, .dictionary, .dictionary], "End variants share exact and dictionary colours")
        check(runs("Bye Chat by chat", "Hello Chat", false, end: "Bye Chat").filter { $0.kind != nil }.map(\.text) == ["Bye Chat"], "Exact-only mode excludes end aliases")
        check(runs("pie charts and by that", end: "Bye Chat").allSatisfy { $0.kind == nil }, "Ordinary end lookalikes stay neutral")
        check(runs("Start Lantern. End Lantern. Hello Chat. Bye Chat.", "Start Lantern", end: "End Lantern").filter { $0.kind != nil }.map(\.text) == ["Start Lantern", "End Lantern"], "Both saved custom phrases replace defaults")
        check(runs("Bye Chat", end: "Different phrase").allSatisfy { $0.kind == nil }, "Changing the saved end phrase removes its old highlight")
        check(runs("Bye Chat", end: "Bye Chat", limit: 5).allSatisfy { $0.kind == nil }, "A clipped end phrase is never highlighted as complete")
        for text in ["UI Chat", "UIChat", "U I C H A T", "B Chat", "BChat", "be chat", "bee chat", "H Chat", "by H chat", "handled by H chats", "B Y H C H A T"] {
            check(runs(text, end: "Bye Chat").allSatisfy { $0.kind == nil }, "Safe discussion aliases stay unhighlighted")
        }
        for text in ["Unmute Chat", "Unsilence Voice"] {
            check(runs(text).filter { $0.kind != nil }.map(\.text) == [text], "Inverse commands highlight as their complete phrases")
        }
        // Former primaries are explicit retained rows after the name migration.
        // Use the runtime's configured-pattern path rather than pretending they
        // are still the no-settings fallback's current primary names.
        let legacyConfiguration = PhraseConfiguration(rows: [.silentPhrase: ["Silent Chat"], .unsilencePhrase: ["Unsilence Chat"]])
        let legacyDictionaries = PhraseDictionaries(savedByTrigger: [:], active: legacyConfiguration)
        let legacyPatterns = [PhrasePattern(slot: .silentPhrase, text: "Silent Chat", similar: true, dictionaries: legacyDictionaries),
                              PhrasePattern(slot: .unsilencePhrase, text: "Unsilence Chat", similar: true, dictionaries: legacyDictionaries)]
        let legacy = PhraseHighlights.runs(in: "Silent Chat. Unsilenced Chat. Unsilenced Chad.", phrase: "Hello Chat", similar: true,
                                          patterns: legacyPatterns).filter { $0.kind != nil }
        check(legacy.map(\.text) == ["Silent Chat", "Unsilenced Chat", "Unsilenced Chad"], "Configured legacy rows retain exact transcript spans")
        check(legacy.map(\.kind) == [.exact, .dictionary, .dictionary], "Legacy rows retain exact/dictionary colors")
        let overlap = runs("Bye Chat", "Bye Chatt", end: "Bye Chat")
        check(overlap.map(\.text).joined() == "Bye Chat" && overlap.count == 1 && overlap.first?.kind == .exact, "Exact end wins an overlapping fuzzy wake without duplicating text")
        check(runs("Hello Chat", end: "Hello Chat").filter { $0.kind != nil }.count == 1, "Identical temporary field values highlight once")
        check(runs("Hello Chat", "Hello", false, end: "Hello Chat").filter { $0.kind != nil }.map(\.text) == ["Hello Chat"], "Longer exact custom phrase wins a shared prefix")
        // Extra rows (14 November 2026): every listed phrase is in the pattern list the detector uses.
        let listed = [PhraseSlot.wakePhrase: ["Hello Chat", "Hey Lantern"], .sleepPhrase: ["Bye Chat", "Goodnight Chat"], .zoomInPhrase: ["Zoom in", "Bigger"]]
        let configuration = PhraseConfiguration(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map { ($0, listed[$0] ?? [$0.defaultText]) }))
        let listedPatterns = PhraseSlot.allCases.flatMap { slot in
            configuration.phrases(for: slot).map { PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: .init()) }
        }
        let extra = PhraseHighlights.runs(in: "Hey Lantern, bigger. Goodnight chat. Hey lanterns.", phrase: "Hello Chat", endPhrase: "Bye Chat",
                                          similar: true, patterns: listedPatterns).filter { $0.kind != nil }
        check(extra.map(\.text) == ["Hey Lantern", "bigger", "Goodnight chat"] && extra.allSatisfy { $0.kind == .exact },
              "Extra wake, End and command phrases highlight green; near misses stay neutral")
        let transcript = "I said finger bought. Now testing. Finger Bought!"
        let mark = PhraseHighlights.Accepted(phrase: "finger bought", range: 6..<8, in: transcript)!
        func custom(_ text: String, accepted: [PhraseHighlights.Accepted]) -> [PhraseHighlights.Run] {
            PhraseHighlights.runs(in: text, phrase: "", similar: false, patterns: [], accepted: accepted)
        }
        let highlighted = custom(transcript + " Later words.", accepted: [mark, mark])
        check(highlighted.map(\.text).joined() == transcript + " Later words.", "Accepted marks preserve transcript text")
        check(highlighted.filter { $0.kind != nil } == [.init(text: "Finger Bought", kind: .exact)],
              "Only the accepted occurrence highlights with exact color, even if the earlier speech contains the same alias")
        check(custom(transcript, accepted: []).allSatisfy { $0.kind == nil }, "Mention text alone cannot highlight as a custom command")
        check(custom("We said finger bought. Now testing. Finger Bought!", accepted: [mark]).allSatisfy { $0.kind == nil },
              "A changed transcript cannot inherit a mark from another occurrence")
        // Incremental display matching must be identical to a fresh full scan,
        // including greedy aliases, following-word filters and ASR rewrites. — GPT-6.1 Sol
        let incremental = PhraseHighlights.Cache()
        let longDictionary = PhraseDictionaries(["startlantern": ["one two three four five six seven eight nine ten eleven twelve"]])
        let contextual = [
            PhrasePattern(slot: .rewindVideoPhrase, text: "Rewind video", similar: true, dictionaries: .init()).reservingCustomRewinds(["Rewind video twenty seconds lantern"]),
            PhrasePattern(slot: .codexWidthHalfPhrase, text: "Codex width half", similar: true, dictionaries: .init()),
            PhrasePattern(slot: .showVoicePhrase, text: "Show voice", similar: true, dictionaries: .init()),
            PhrasePattern(text: "Start lantern", similar: true, dictionaries: longDictionary),
            PhrasePattern(text: "hello", similar: false), PhrasePattern(text: "hello chat", similar: false)
        ] + listedPatterns
        var texts = ["", "Hello", "Hello chat", "Hello chat un mute", "Hello chat un mute chat",
                     "Hello chat mute chat", "Hello chat MUTE, CHAT! 🎙️ Café.", "hello hello chat hello",
                     "H E L L O C H A T", "one two three four five six seven eight nine ten eleven twelve",
                     "Codex width half", "Codex width half please", "Codex width half ordinary prose",
                     "Rewind video twenty seconds lantern", "Rewind video twenty seconds",
                     "Show voice", "Show voice settings", "Show voice memos", "Show voice again"]
        let baseWords = Array(repeating: "ordinary", count: 180) + ["hello", "chat", "un", "mute", "chat"]
        for index in 0...baseWords.count { texts.append(baseWords.prefix(index).joined(separator: " ")) }
        for index in stride(from: baseWords.count, through: 0, by: -3) { texts.append(baseWords.prefix(index).joined(separator: " ")) }
        var seed: UInt64 = 41
        let pieces = ["hello", "chat", "chad", "un", "mute", "show", "voice", "settings", "memos", "rewind", "video", "twenty", "seconds", "codex", "width", "half", "please", "ordinary", "café", "🎙️"]
        var words: [String] = []
        for _ in 0..<500 {
            seed = seed &* 6364136223846793005 &+ 1
            let at = Int(seed % UInt64(max(1, words.count)))
            switch seed % 4 {
            case 0 where !words.isEmpty: words.removeSubrange(at...)
            case 1 where !words.isEmpty: words[at] = pieces[Int((seed >> 8) % UInt64(pieces.count))]
            default: words.append(pieces[Int((seed >> 8) % UInt64(pieces.count))])
            }
            texts.append(words.joined(separator: seed % 2 == 0 ? " / " : " "))
        }
        for text in texts {
            check(incremental.runs(in: text, patterns: contextual) == PhraseHighlights.runs(in: text, phrase: "", similar: true, patterns: contextual),
                  "Incremental append/rewrite/source boundaries equal a full rescan: \(text)")
        }
        let efficient = PhraseHighlights.Cache()
        let efficientPatterns = listedPatterns.filter { $0.highlightContextWords != nil }
        let first = String(repeating: "ordinary words ", count: 256) + " Hello chat"
        _ = efficient.runs(in: first, patterns: efficientPatterns)
        let fullCost = efficient.scannedTokenCount
        _ = efficient.runs(in: first + " another word", patterns: efficientPatterns)
        check(efficient.scannedTokenCount < fullCost / 4, "A short append scans bounded phrase context, not the old transcript")
        let acceptedText = "Finger Bought " + first
        _ = efficient.runs(in: acceptedText, patterns: efficientPatterns)
        let acceptedMark = PhraseHighlights.Accepted(phrase: "Finger Bought", range: 0..<2, in: acceptedText)!
        check(efficient.runs(in: acceptedText, patterns: efficientPatterns, accepted: [acceptedMark]) == PhraseHighlights.runs(in: acceptedText, phrase: "", similar: true, patterns: efficientPatterns, accepted: [acceptedMark]),
              "Accepted marks reuse text matches and retain full-rescan colours")
        check(efficient.scannedTokenCount == 0, "Accepted-mark-only updates do zero phrase scans")
        let changedPatterns = [PhrasePattern(text: "ordinary words", similar: false)]
        check(efficient.runs(in: first, patterns: changedPatterns) == PhraseHighlights.runs(in: first, phrase: "", similar: false, patterns: changedPatterns),
              "Pattern changes invalidate old matches immediately")
        // REGRESSION RW-HL (“Rewind video twenty” not highlighted). Explicit expected spans and
        // kinds, through both the full renderer and the incremental cache, so two renderers cannot
        // agree on the same omission. Found by GPT-6.2 Astra, Claude Fable 5.2 and Gemini 4 Neon;
        // fixed by Claude Opus 5.5. — Claude Opus 5.5
        let rewindPatterns = [PhraseSlot.rewindVideoPhrase, .rewindFivePhrase, .rewindTenPhrase, .playVideoPhrase, .pauseVideoPhrase]
            .map { PhrasePattern(slot: $0, text: $0.defaultText, similar: true, dictionaries: .init()) }
        func coloured(_ text: String) -> [String] {
            PhraseHighlights.runs(in: text, phrase: "", similar: true, patterns: rewindPatterns).filter { $0.kind != nil }.map(\.text)
        }
        for (text, expected) in [
            ("Rewind video twenty", ["Rewind video twenty"]),
            ("Rewind video 20 seconds", ["Rewind video 20 seconds"]),
            ("Rewind video for twenty seconds", ["Rewind video for twenty seconds"]),
            ("Rewind video 20s", ["Rewind video 20s"]),
            ("Rewind video", ["Rewind video"]),
            ("Rewind video five seconds", ["Rewind video five seconds"]),
            ("Rewind video twenty play video", ["Rewind video twenty", "play video"]),
            ("Rewind video twenty. Rewind video twenty. Play video.", ["Rewind video twenty", "Rewind video twenty", "Play video"]),
            ("Rewind video twenty bananas", []),
            ("Rewind video twenty minutes", []),
            ("Rewind video 3601 seconds", []) ] {
            let full = coloured(text)
            check(full == expected, "RW-HL expected spans for “\(text)”: \(full)")
            let cache = PhraseHighlights.Cache()
            check(cache.runs(in: text, patterns: rewindPatterns).filter { $0.kind != nil }.map(\.text) == expected, "RW-HL cache agrees: \(text)")
        }
        check(PhraseHighlights.runs(in: "Rewind video twenty", phrase: "", similar: true, patterns: rewindPatterns).first { $0.kind != nil }?.kind == .exact,
              "RW-HL the trigger owns the exact colour")
        print("\(checks) phrase highlight checks passed")
    }
}

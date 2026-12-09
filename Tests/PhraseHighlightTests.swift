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
        var transcriptionRows = configuration.rows
        transcriptionRows[.openAppPhrase] = ["Show"]
        let transcriptionConfiguration = PhraseConfiguration(rows: transcriptionRows)
        let transcriptionDictionaries = PhraseDictionaries(savedByTrigger: [:], active: transcriptionConfiguration)
        let transcriptionPatterns = [PhraseSlot.openAppPhrase, .showTranscriptionPhrase].flatMap { slot in
            transcriptionConfiguration.phrases(for: slot).map {
                PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: transcriptionDictionaries)
            }
        }
        for text in ["Show life transcription", "Show the life transcription", "Show the live transcription"] {
            let full = PhraseHighlights.runs(in: text, phrase: "", similar: true, patterns: transcriptionPatterns)
            check(full.filter { $0.kind != nil }.map(\.text) == [text], "A complete transcription spelling owns the bare Show prefix: \(text)")
            check(PhraseHighlights.Cache().runs(in: text, patterns: transcriptionPatterns) == full,
                  "Cached transcription spelling has the same complete span")
        }
        let noTranscriptionSpellings = PhraseDictionaries(savedByTrigger: [PhraseSlot.showTranscriptionPhrase.rawValue: []], active: transcriptionConfiguration)
        let noTranscriptionPatterns = [PhraseSlot.openAppPhrase, .showTranscriptionPhrase].flatMap { slot in
            transcriptionConfiguration.phrases(for: slot).map {
                PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: noTranscriptionSpellings)
            }
        }
        check(PhraseHighlights.runs(in: "Show life transcription", phrase: "", similar: true, patterns: noTranscriptionPatterns)
            .filter { $0.kind != nil }.map(\.text) == ["Show"], "An explicit empty spelling list still removes Life")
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
        // OI-196: explicit original-text roles. [x] exact command words, [~x] an alternate spelling,
        // {x} the shared argument role, everything else neutral. Every expectation also checks that
        // the runs rebuild the transcript exactly. — Claude Opus 5.5
        func marked(_ runs: [PhraseHighlights.Run]) -> String {
            runs.map { run in
                if run.argument { return "{" + run.text + "}" }
                switch run.kind {
                case .exact?: return "[" + run.text + "]"
                case .dictionary?: return "[~" + run.text + "]"
                case .fuzzy?: return "[?" + run.text + "]"
                case nil: return run.text
                }
            }.joined()
        }
        // REGRESSION RW-HL (“Rewind video twenty” not highlighted). Explicit expected spans and
        // kinds, through both the full renderer and the incremental cache, so two renderers cannot
        // agree on the same omission. Found by GPT-6.2 Astra, Claude Fable 5.2 and Gemini 4 Neon;
        // fixed by Claude Opus 5.5. OI-196 (intentional change): the trigger words keep the
        // command colour and the amount takes the argument role; “by”/“for” stay neutral and the
        // fixed literal “Rewind video five seconds” stays one phrase. — Claude Opus 5.5
        PhraseHighlights.repeatCountsEnabled = { _ in true }
        let rewindPatterns = [PhraseSlot.rewindVideoPhrase, .rewindFivePhrase, .rewindTenPhrase, .playVideoPhrase, .pauseVideoPhrase]
            .map { PhrasePattern(slot: $0, text: $0.defaultText, similar: true, dictionaries: .init()) }
        for (text, expected) in [
            ("Rewind video twenty", "[Rewind video] {twenty}"),
            ("Rewind video 20 seconds", "[Rewind video] {20 seconds}"),
            ("Rewind video for twenty seconds", "[Rewind video] for {twenty seconds}"),
            ("Rewind video by 20 seconds", "[Rewind video] by {20 seconds}"),
            ("Rewind video 20s", "[Rewind video] {20s}"),
            ("Rewind video", "[Rewind video]"),
            ("Rewind video five seconds", "[Rewind video five seconds]"),
            ("Rewind video twenty play video", "[Rewind video] {twenty} [play video]"),
            ("Rewind video twenty. Rewind video twenty. Play video.", "[Rewind video] {twenty}. [Rewind video] {twenty}. [Play video]."),
            ("Rewind video thirty seconds three times", "[Rewind video] {thirty seconds} {three times}"),
            ("Rewind video three times", "[Rewind video] {three times}"),
            ("Rewind video -5", "[Rewind video] -5"),
            ("Rewind video twenty bananas", "Rewind video twenty bananas"),
            ("Rewind video twenty minutes", "Rewind video twenty minutes"),
            ("Rewind video 3601 seconds", "Rewind video 3601 seconds") ] {
            let full = PhraseHighlights.runs(in: text, phrase: "", similar: true, patterns: rewindPatterns)
            check(full.map(\.text).joined() == text && marked(full) == expected, "RW-HL expected roles for “\(text)”: \(marked(full))")
            check(marked(PhraseHighlights.Cache().runs(in: text, patterns: rewindPatterns)) == expected, "RW-HL cache agrees: \(text)")
        }
        check(PhraseHighlights.runs(in: "Rewind video twenty", phrase: "", similar: true, patterns: rewindPatterns).first { $0.kind != nil }?.kind == .exact,
              "RW-HL the trigger owns the exact colour")

        // OI-196: every existing parameter family through the production evidence that GateModel
        // installs (the real volume, speed and Show Chat parsers), the rewind grammar, destination
        // builders, accepted app names and the scheduler's repeat-count rule. Ethan's live “plus
        // ten” / “minus ten”, streaming prefix → sign → amount, ASR corrections, all three written
        // signs, words, digits, units, presets, neighbours, title ownership and non-arguments. The
        // full render and one incremental cache fed the same revisions must both equal the explicit
        // expectation. Colour means heard; none of this admits or runs a command. — Claude Opus 5.5
        PhraseHighlights.valueArguments = { text, patterns in ValueArgumentEvidence.arguments(in: text, patterns: patterns) }
        PhraseHighlights.argumentSpans = CommandArgumentPresentation.spans
        let speaker = PhrasePattern(text: "Switch audio headset", similar: false, targetOwner: "speaker:Headset")
            .presentingDestination(prefix: "Switch audio", connector: "")
        let speakerTo = PhrasePattern(text: "Switch audio to headset", similar: false, targetOwner: "speaker:Headset")
            .presentingDestination(prefix: "Switch audio", connector: " to")
        let microphone = PhrasePattern(text: "Switch input to the desk mic", similar: false, targetOwner: "input:desk")
            .presentingDestination(prefix: "Switch input", connector: " to the")
        let argumentPatterns = [PhraseSlot.spotifyVolumePhrase, .outputVolumePhrase, .youtubeVolumePhrase, .setSpeedPhrase, .setZoomPhrase,
                                .showChatPhrase, .rewindVideoPhrase, .rewindFivePhrase, .playVideoPhrase, .zoomInPhrase,
                                .muteChatPhrase, .switchAppPhrase, .openAppPhrase, .switchInputPhrase]
            .flatMap { slot in
                // Include the retained legacy output row, as the migrated app configuration does.
                ([slot.defaultText] + (slot.previousVoiceDefault.map { [$0] } ?? [])).map {
                    PhrasePattern(slot: slot, text: $0, similar: true, dictionaries: .init())
                }
            } + [speaker, speakerTo, microphone]
        let streamed: [(String, String)] = [
            // Ethan's 7 December Spotify requests, streamed and revised through one cache.
            ("Spotify volume", "[Spotify volume]"),
            ("Spotify volume plus", "[Spotify volume] plus"),
            ("Spotify volume plus ten", "[Spotify volume] {plus ten}"),
            ("Spotify volume plus two", "[Spotify volume] {plus two}"),
            ("Spotify volume, plus ten.", "[Spotify volume], {plus ten}."),
            ("Spotify volume minus ten", "[Spotify volume] {minus ten}"),
            ("Spotify volume minus ten percent", "[Spotify volume] {minus ten percent}"),
            // The promoted primary shares those same exact argument roles.
            ("Volume", "[Volume]"),
            ("Volume +", "[Volume] +"),
            ("Volume +10", "[Volume] {+10}"),
            ("Volume - 5", "[Volume] {- 5}"),
            ("Volume to fifty percent", "[Volume] to {fifty percent}"),
            ("Volume plus ten", "[Volume] {plus ten}"),
            ("Volume minus ten", "[Volume] {minus ten}"),
            // Streaming prefix → written sign → amount, then punctuation-only corrections.
            ("Set volume", "[Set volume]"),
            ("Set volume +", "[Set volume] +"),
            ("Set volume +10", "[Set volume] {+10}"),
            ("Set volume 10", "[Set volume] {10}"),
            ("Set volume - 5", "[Set volume] {- 5}"),
            ("Set volume −5", "[Set volume] {−5}"),
            ("Set volume to +10", "[Set volume] to {+10}"),
            ("Set volume 10 +", "[Set volume] 10 +"),
            ("Set volume - plus ten", "[Set volume] - plus ten"),
            ("Set volume 20 - minus 5", "[Set volume] 20 - minus 5"),
            // Absolute words, digits and units; spoken directions; a value never becomes a count.
            ("Set volume to fifty percent", "[Set volume] to {fifty percent}"),
            ("Set volume 40 per cent", "[Set volume] {40 per cent}"),
            ("Set volume twenty-five", "[Set volume] {twenty-five}"),
            ("Set volume two", "[Set volume] {two}"),
            ("YouTube volume down by ten", "[YouTube volume] {down by ten}"),
            ("YouTube volume up to fifty", "[YouTube volume] up to fifty"),
            ("Set volume plus ten three times", "[Set volume] {plus ten} {three times}"),
            ("Set volume fifty percent two times", "[Set volume] {fifty percent} {two times}"),
            ("Set volume fifty two times", "[Set volume] fifty two times"),
            // Spotify presets exist only on Spotify; named speed.
            ("Spotify volume normal", "[Spotify volume] {normal}"),
            ("Spotify volume lowered", "[Spotify volume] {lowered}"),
            ("Spotify volume + normal", "[Spotify volume] + normal"),
            ("Set volume normal", "[Set volume] normal"),
            ("Set speed to ultra fast", "[Set speed] to {ultra fast}"),
            ("Set speed fast", "[Set speed] {fast}"),
            ("Set speed banana", "[Set speed] banana"),
            // OI-178/OI-186: absolute Set zoom's amount (and unit) is its argument; “to” stays
            // neutral, and no value (zero, a sign) colours nothing. — Claude Opus 5.5
            ("Set zoom", "[Set zoom]"),
            ("Set zoom 150", "[Set zoom] {150}"),
            ("Set zoom to one hundred fifty percent", "[Set zoom] to {one hundred fifty percent}"),
            ("Set zoom 150 three times", "[Set zoom] {150} {three times}"),
            ("Set zoom zero", "[Set zoom] zero"),
            ("Set zoom -5", "[Set zoom] -5"),
            // Neighbouring commands keep their own words; a later operator is never borrowed.
            ("Set volume fifty play video", "[Set volume] {fifty} [play video]"),
            ("Set volume fifty - play video", "[Set volume] {fifty} - [play video]"),
            ("Rewind video twenty set volume fifty", "[Rewind video] {twenty} [set volume] {fifty}"),
            // Show Chat's title is data: commands inside it are not shown as commands.
            ("Show chat", "[Show chat]"),
            ("Show chat budget notes", "[Show chat] {budget notes}"),
            ("Show chat mute chat", "[Show chat] {mute chat}"),
            ("Mute chat. Show chat notes", "[Mute chat]. [Show chat] {notes}"),
            // Destination names come from their builders; connectors stay neutral.
            ("Switch audio headset", "[Switch audio] {headset}"),
            ("Switch audio to headset", "[Switch audio] to {headset}"),
            ("Switch input to the desk mic", "[Switch input] to the {desk mic}"),
            ("Switch audio headset two times", "[Switch audio] {headset} {two times}"),
            // Scheduler-owned repeat counts on a fixed command, and their refusals.
            ("Zoom in three times", "[Zoom in] {three times}"),
            ("Zoom in three", "[Zoom in] {three}"),
            // Literal policy (8 December 2026): a complete Zoom amount counts amid other words. — Claude Opus 5.5
            ("Zoom in three ideas", "[Zoom in] {three} ideas"),
            ("Zoom in one hundred fifty percent", "[Zoom in] {one hundred fifty percent}"),
            ("Zoom in three play video", "[Zoom in] {three} [play video]"),
            ("Zoom in -3", "[Zoom in] -3"),
            // OI-178/OI-186: Zoom's percentage is its own argument. — Claude Opus 5.5
            ("Zoom in 20 percent", "[Zoom in] {20 percent}"),
            ("Zoom in twenty please", "[Zoom in] {twenty} please"),
            // Non-arguments: a fixed literal with a number, and a prefix awaiting its argument.
            ("Rewind video five seconds", "[Rewind video five seconds]"),
            ("Switch app Chrome two times", "[Switch app] Chrome two times") ]
        let streaming = PhraseHighlights.Cache()
        for (text, expected) in streamed {
            let full = PhraseHighlights.runs(in: text, phrase: "", similar: true, patterns: argumentPatterns)
            check(full.map(\.text).joined() == text, "OI-196 preserves the transcript: \(text)")
            check(marked(full) == expected, "OI-196 roles for “\(text)”: expected \(expected), got \(marked(full))")
            check(marked(streaming.runs(in: text, patterns: argumentPatterns)) == expected, "OI-196 incremental cache agrees: \(text)")
            check(marked(PhraseHighlights.Cache().runs(in: text, patterns: argumentPatterns)) == expected, "OI-196 fresh cache agrees: \(text)")
        }
        let longTitle = "Show chat " + Array(repeating: "word", count: 33).joined(separator: " ")
        check(!PhraseHighlights.runs(in: longTitle, phrase: "", similar: true, patterns: argumentPatterns).contains(where: \.argument),
              "OI-196: a title beyond the detector's 32-word limit takes no argument role")
        // The per-command repeat-count choice: off means the words stay neutral.
        let zoomCommand = HomeCommand.containing(.zoomInPhrase)!.id
        PhraseHighlights.repeatCountsEnabled = { $0 != zoomCommand }
        check(marked(PhraseHighlights.runs(in: "Zoom in three times", phrase: "", similar: true, patterns: argumentPatterns)) == "[Zoom in] three times",
              "OI-196: a disabled repeat count takes no argument role")
        PhraseHighlights.repeatCountsEnabled = { _ in true }
        // App names: only the app detector's accepted name, checked against the visible words.
        let appText = "Switch app Chrome two times please"
        let appMark = PhraseHighlights.Accepted(argument: "chrome", range: 2..<3, in: appText, action: "app")!
        check(marked(PhraseHighlights.runs(in: appText, phrase: "", similar: true, patterns: argumentPatterns, accepted: [appMark]))
              == "[Switch app] {Chrome} {two times} please", "OI-196: an accepted app name and its count take the argument role")
        check(marked(PhraseHighlights.Cache().runs(in: appText, patterns: argumentPatterns, accepted: [appMark]))
              == "[Switch app] {Chrome} {two times} please", "OI-196: the cache shows the same accepted app name")
        check(marked(PhraseHighlights.runs(in: "Switch app Chromium two times please", phrase: "", similar: true, patterns: argumentPatterns, accepted: [appMark]))
              == "[Switch app] Chromium two times please", "OI-196: a revised name cannot inherit an earlier accepted app name")
        let nestedText = "Open app Show chat"
        let nested = PhraseHighlights.Accepted(argument: "show chat", range: 2..<4, in: nestedText, action: "app")!
        check(marked(PhraseHighlights.runs(in: nestedText, phrase: "", similar: true, patterns: argumentPatterns, accepted: [nested]))
              == "[Open app] {Show chat}", "OI-196: an accepted app name owns command words inside it")
        let straddlingText = "Open app Rewind video twenty"
        let appWords = PhraseHighlights.Accepted(argument: "rewind video", range: 2..<4, in: straddlingText, action: "app")!
        let straddling = marked(PhraseHighlights.runs(in: straddlingText, phrase: "", similar: true, patterns: argumentPatterns, accepted: [appWords]))
        check(straddling == "[Open app] {Rewind video} {twenty}", "OI-196: an owned app name cannot become a nested command that crosses its end: \(straddling)")
        check(marked(PhraseHighlights.Cache().runs(in: straddlingText, patterns: argumentPatterns, accepted: [appWords]))
              == "[Open app] {Rewind video} {twenty}", "OI-196: cached app-name ownership also protects the trailing count")
        // OI-196: mixed command names and recognition rollover must retain the visible role,
        // source glyphs and later commands in the incremental and full paths.
        // Found and fixed by GPT-6.2 Astra. — GPT-6.2 Astra
        let projectionCache = PhraseHighlights.Cache()
        func projected(_ prefix: String, _ text: String, _ expected: String, marks: [PhraseHighlights.Accepted] = []) {
            let full = PhraseHighlights.runs(in: text, phrase: "", similar: true, patterns: argumentPatterns,
                                             accepted: marks, commandPrefix: prefix)
            let cached = projectionCache.runs(in: text, patterns: argumentPatterns, accepted: marks, commandPrefix: prefix)
            check(marked(full) == expected && cached == full && cached.map(\.text).joined() == text,
                  "OI-196: \(prefix) | \(text) should be \(expected), got \(marked(full)) / \(marked(cached))")
        }
        projected("", "Open app Show chat Zoom in", "[Open app] [Show chat] {Zoom in}")
        projected("", "Open app Show chat Zoom in", "[Open app] {Show chat} [Zoom in]", marks: [nested])
        check(projectionCache.scannedTokenCount == 0, "A newly accepted app mark must reuse the unchanged scan")
        projected("", "Open app Show chat Show chat budget", "[Open app] {Show chat} [Show chat] {budget}", marks: [nested])
        projected("Spotify volume", "plus", "plus")
        projected("Spotify volume", "plus ten", "{plus ten}")
        projected("Spotify volume plus", "ten percent.", "{ten percent}.")
        projected("Spotify volume", "−10", "{−10}")
        projected("Spotify volume", "+10", "{+10}")
        projected("Spotify volume", "10", "{10}")
        projected("", "10", "10")
        projected("Set volume", "to - 5", "to {- 5}")
        projected("Set volume", "- plus ten", "- plus ten")
        projected("YouTube volume", "down by ten", "{down by ten}")
        projected("Set speed", "ultra fast", "{ultra fast}")
        projected("Set speed", "banana", "banana")
        projected("Rewind video", "twenty seconds", "{twenty seconds}")
        projected("Rewind video", "-20", "-20")
        projected("Show chat", "Mute chat notes", "{Mute chat notes}")
        projected("Show chat notes", "more details", "{more details}")
        projected("Switch audio", "to headset", "to {headset}")
        projected("Switch input to the desk", "mic", "{mic}")
        projected("Spotify", "volume plus ten", "[volume] {plus ten}")
        projected("Spotify volume", "plus ten\nplay video", "{plus ten}\n[play video]")
        let editorMark = PhraseHighlights.Accepted(argument: "Editor", range: 0..<1, in: "Editor", action: "app")!
        projected("Open app Fixture", "Editor", "{Editor}", marks: [editorMark])
        projected("Open app Fixture", "Entry", "Entry", marks: [editorMark])
        // A partially hidden app name still owns the command words in its hidden portion.
        // Root source-derived witness; runtime outcome is recorded separately. — GPT-6.1 Sol
        let carriedNameSuffix = "Yellow Show chat budget"
        let carriedNameMark = PhraseHighlights.Accepted(argument: "Yellow", range: 0..<1, in: carriedNameSuffix, action: "app", leadingWords: ["show", "chat"])!
        projected("Open app Show chat", carriedNameSuffix, "{Yellow} [Show chat] {budget}", marks: [carriedNameMark])
        projected("Open app Something else", carriedNameSuffix, "Yellow [Show chat] {budget}", marks: [carriedNameMark])
        projected("Open app Show chat", "Yellow Zoom in", "{Yellow} [Zoom in]", marks: [carriedNameMark])
        let hiddenApp = PhraseHighlights.Accepted(argument: "", range: 0..<0, in: "Show chat budget", action: "app",
            leadingWords: ["show", "chat", "yellow"])!
        projected("Open app Show chat Yellow", "Show chat budget", "[Show chat] {budget}", marks: [hiddenApp])
        check(PhraseHighlights.runs(in: "Show chat budget", phrase: "", similar: true, patterns: argumentPatterns,
            accepted: [hiddenApp]).map(\.text).joined() == "Show chat budget", "An untranslated empty mark is ignored safely")
        check(PhraseHighlights.runs(in: "", phrase: "", similar: true, patterns: [], accepted: [hiddenApp]).isEmpty,
            "An empty document with a hidden mark is safe")
        check(PhraseHighlights.Accepted(argument: "Yellow", range: 1..<2, in: "Hello Yellow", action: "app",
            leadingWords: ["show"]) == nil, "A hidden lead must end at the visible document's start")
        let partialCustom = PhraseHighlights.Accepted(phrase: "to 50", range: 0..<2, in: "to 50", leadingWords: ["fixture", "lights"])!
        projected("Fixture lights", "to 50", "[to 50]", marks: [partialCustom])
        projected("Other words", "to 50", "to 50", marks: [partialCustom])
        projected("", "to 50", "to 50", marks: [partialCustom])
        projected("", carriedNameSuffix, "Yellow [Show chat] {budget}", marks: [carriedNameMark])
        // A custom literal script keeps its accepted exact colour; its number is not an argument.
        let customText = "Lights to 50"
        let custom = PhraseHighlights.Accepted(phrase: "lights to 50", range: 0..<3, in: customText)!
        check(marked(PhraseHighlights.runs(in: customText, phrase: "", similar: false, patterns: [], accepted: [custom])) == "[Lights to 50]",
              "OI-196: a custom literal phrase never infers an argument from its number")
        // Without the installed parsers (a pure target), no value or title is ever invented.
        PhraseHighlights.argumentSpans = { _, _, _ in [] }
        check(marked(PhraseHighlights.runs(in: "Set volume +10", phrase: "", similar: true, patterns: argumentPatterns)) == "[Set volume] +10",
              "OI-196: no installed parser, no argument role")
        PhraseHighlights.argumentSpans = CommandArgumentPresentation.spans
        print("\(checks) phrase highlight checks passed")
    }
}

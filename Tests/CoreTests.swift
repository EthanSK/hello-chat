// Core phrase, Voice-state and shortcut-ownership regressions with injected inputs only. — GPT-6.1 Sol
import Foundation
import CoreGraphics

@main enum CoreTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
        checks += 1
        guard try condition() else { fatalError(message) }
    }
    static func main() throws {
        // Reproduce the first-attempt End failure: activation replaces AXRole while the
        // same unique native call remains active. No native event is emitted here. — GPT-6.1 Sol
        var endActivations = 0, endSends = 0
        try check(VoiceBridge.revalidateEnd(initial: .active, activate: { endActivations += 1 },
            read: { .replaced }, sameCall: { true }, send: { _ in endSends += 1 }), "Same-call AX replacement permits one dedicated End")
        check(endActivations == 1 && endSends == 1, "No retry loop or second End send")
        for evidence in [VoiceBridge.EndEvidence.active, .replaced, .unavailable] {
            let before = endSends
            do {
                _ = try VoiceBridge.revalidateEnd(initial: .active, activate: {}, read: { evidence },
                    sameCall: { false }, send: { _ in endSends += 1 })
                preconditionFailure("A replacement call must survive")
            } catch {}
            check(endSends == before, "Changed-call evidence cannot send End")
        }
        let beforeEnd = endSends
        try check(!VoiceBridge.revalidateEnd(initial: .inactive, activate: { preconditionFailure("Inactive Voice must not activate") },
            read: { .active }, sameCall: nil, send: { _ in endSends += 1 }), "No-call End stays inactive")
        try check(!VoiceBridge.revalidateEnd(initial: .active, activate: {}, read: { .inactive },
            sameCall: { true }, send: { _ in endSends += 1 }), "Fresh complete absence never falls back to saved membership")
        do {
            _ = try VoiceBridge.revalidateEnd(initial: .active, activate: {}, read: { .replaced },
                sameCall: nil, send: { _ in endSends += 1 })
            preconditionFailure("A replaced AX node alone cannot send End")
        } catch {}
        check(endSends == beforeEnd, "Unavailable membership does not infer Voice from process input")
        // Finding 7 (GPT-6.2 Astra, root-qualified 8 December 2026): a spoken End's occurrence binds
        // the call its first step saw, and its permission is claimed at the send itself. Pure
        // decision checks; the GateModel owner tests drive the same function. — Claude Opus 5.5
        var spokenNow = 0.0
        let absentRequest = SpokenEndRequest(permission: SpokenDispatchPermission(expires: 1, clock: { spokenNow }), binding: SpokenCallBinding())
        try check(!VoiceBridge.revalidateEnd(initial: .inactive, activate: { preconditionFailure("No call must not activate") },
            read: { .active }, sameCall: nil, request: absentRequest, identity: { "B" }, send: { _ in endSends += 1 }), "A spoken End with no call observes")
        check(absentRequest.binding.state == .none && absentRequest.permission?.deadline == 1, "No call binds “no call” and keeps the deadline")
        do {
            _ = try VoiceBridge.revalidateEnd(initial: .active, activate: { preconditionFailure("Refused before activation") },
                read: { .active }, sameCall: nil, request: absentRequest, identity: { "B" }, send: { _ in endSends += 1 })
            preconditionFailure("A later count can't end a call that appeared after a no-call observation")
        } catch is SpokenCallReplaced {}
        let expiring = SpokenEndRequest(permission: SpokenDispatchPermission(expires: 1, clock: { spokenNow }), binding: SpokenCallBinding())
        do {
            _ = try VoiceBridge.revalidateEnd(initial: .active, activate: { spokenNow = 2 }, read: { .active },
                sameCall: nil, request: expiring, identity: { "A" }, send: { _ in endSends += 1 })
            preconditionFailure("Expiry during activation refuses at the send")
        } catch is CancellationError {}
        check(endSends == beforeEnd, "No spoken End was sent by a refused occurrence")
        spokenNow = 0
        let bound = SpokenEndRequest(permission: SpokenDispatchPermission(expires: 1, clock: { spokenNow }), binding: SpokenCallBinding())
        try check(VoiceBridge.revalidateEnd(initial: .active, activate: {}, read: { .active }, sameCall: nil, request: bound,
            identity: { "A" }, send: { _ in endSends += 1 }), "The first step ends its call")
        check(bound.permission?.deadline == nil && endSends == beforeEnd + 1, "The real send claims the permission")
        spokenNow = 5
        try check(VoiceBridge.revalidateEnd(initial: .active, activate: {}, read: { .active }, sameCall: nil, request: bound,
            identity: { "A" }, send: { _ in endSends += 1 }), "A later count may still end the SAME call")
        do {
            _ = try VoiceBridge.revalidateEnd(initial: .active, activate: { preconditionFailure("Refused before activation") },
                read: { .active }, sameCall: nil, request: bound, identity: { "B" }, send: { _ in endSends += 1 })
            preconditionFailure("A later count can't end a replacement call")
        } catch is SpokenCallReplaced {}
        let unidentified = SpokenEndRequest(permission: SpokenDispatchPermission(expires: nil, clock: { spokenNow }), binding: SpokenCallBinding())
        try check(VoiceBridge.revalidateEnd(initial: .active, activate: {}, read: { .active }, sameCall: nil, request: unidentified,
            identity: { nil }, send: { _ in endSends += 1 }), "An unidentifiable call can still be ended by the first step")
        check(!unidentified.binding.admit(nil) && !unidentified.binding.admit("A"), "…but never by a later count")
        check(endSends == beforeEnd + 3, "Exactly the three admitted spoken Ends were sent")
        // Finding 7 residual: the automatic End retry's guard. `bound` ended call A above (claimed,
        // so expiry no longer applies); only A, still owned, may get the retry press. — Claude Opus 5.5
        spokenNow = 50
        try VoiceBridge.admitEndRetry(bound, identity: { "A" })
        for (identity, why) in [("B" as String?, "a replacement call"), (nil, "an unreadable identity")] {
            do { try VoiceBridge.admitEndRetry(bound, identity: { identity }); preconditionFailure("Retry admitted \(why)") }
            catch is SpokenCallReplaced {}
        }
        spokenNow = 0 // Inside every deadline, so these refusals isolate the binding, not expiry.
        for (request, why) in [(unidentified, "an unidentified occurrence"), (absentRequest, "a no-call occurrence"),
                               (SpokenEndRequest(permission: SpokenDispatchPermission(expires: nil, clock: { 0 }), binding: SpokenCallBinding()), "an unbound occurrence")] {
            do { try VoiceBridge.admitEndRetry(request, identity: { "A" }); preconditionFailure("Retry admitted \(why)") }
            catch is SpokenCallReplaced {}
        }
        check(bound.binding.state == .call("A"), "A refused retry never rebinds the occurrence")
        bound.permission?.invalidate()
        do { try VoiceBridge.admitEndRetry(bound, identity: { "A" }); preconditionFailure("Retry admitted after cancellation") }
        catch is CancellationError {}
        do {
            try VoiceBridge.admitEndRetry(SpokenEndRequest(permission: nil, binding: bound.binding), identity: { "A" })
            preconditionFailure("Retry admitted without a permission")
        } catch is CancellationError {}
        for (phrase, ending) in [("Hello Chat", false), ("Bye Chat", true), ("Mute Chat", false),
                                 ("Unmute Chat", false), ("Silent Chat", false), ("Silence Chat", false),
                                 ("Unsilence Chat", false), ("Hey Lantern", false), ("Stop Lantern", true)] {
            let spellings = PhraseMatcher.knownSpellings(for: phrase, similar: true, ending: ending)
            check(spellings.first == phrase && spellings.count == Set(spellings).count, "Dictionary starts with the saved phrase without duplicate entries")
            check(spellings.allSatisfy { PhraseMatcher.equivalent($0, to: phrase, similar: true, allowEndAddressEdit: ending) }, "Every displayed spelling must be accepted by the canonical matcher")
            check(PhraseMatcher.knownSpellings(for: phrase, similar: false, ending: ending) == [phrase], "Exact-only dictionary shows only the saved phrase")
        }
        check(PhraseMatcher.knownSpellings(for: "", similar: true, ending: false).isEmpty, "Empty phrase has no dictionary")
        check(!PhraseMatcher.hasOpenEndedWakeVariants("Hello Chat", similar: true, ending: false), "Default wake is a finite real-word dictionary")
        check(!PhraseMatcher.hasOpenEndedWakeVariants("Hey Lantern", similar: true, ending: false), "Custom phrase does not claim the default wake rule")
        check(PhraseMatcher.knownSpellings(for: "Unsilence Chat", similar: true, ending: false).contains("unsilenced chat"), "Dictionary includes the archived ending-D variant")
        check(!PhraseMatcher.knownSpellings(for: "Mute Chat", similar: true, ending: false).contains { PhraseList.key($0) == "unmutechat" }, "Dictionary cannot cross audio directions")
        check(PhraseMatcher.knownSpellings(for: "Bye Lantern", similar: true, ending: true) == ["Bye Lantern"], "Custom End phrases no longer generate homophones")
        for (positive, inverse, variants) in [("Mute Chat", "Unmute Chat", ["un mute chat", "un-mute chat"]),
                                               ("Silence Chat", "Unsilence Chat", ["un silence chat", "un-silence chat"])] {
            for text in variants {
                let tokens = PhraseMatcher.words(text)
                check(PhraseMatcher.matches(in: tokens, phrase: positive, similar: true).isEmpty, "Split inverse must not also match its opposite")
                check(PhraseMatcher.matches(in: tokens, phrase: inverse, similar: true).count == 1, "Split inverse keeps its intended direction")
            }
        }
        for (text, command) in [("hello chat", PhraseCommand.wake), ("by charts", .sleep)] {
            let words = PhraseMatcher.words(text)
            let close = [(word: words[0], start: 1.0, end: 1.4), (word: words[1], start: 1.8, end: 2.2)]
            let distant = [(word: words[0], start: 1.0, end: 1.4), (word: words[1], start: 20.0, end: 20.4)]
            var matcher = PhraseMatcher()
            check(matcher.consume(text, wake: "Hello Chat", sleep: "Bye Chat", similar: true, timings: distant) == nil, "Separate speech must not combine into either command")
            matcher.reset()
            check(matcher.consume(text, wake: "Hello Chat", sleep: "Bye Chat", similar: true, timings: close) == command, "Natural speech timing still works")
        }
        check(PhraseMatcher.matches(in: PhraseMatcher.words("by charts"), phrase: "Bye Chat", similar: true, ending: true,
            timings: [("by", 0, 0.2), ("charts", 10, 10.3)]).isEmpty, "Dictation stop cannot cross a long gap")
        var joined = PhraseMatcher()
        check(joined.consume("hellochat", wake: "Hello Chat", sleep: "Bye Chat", similar: true,
            timings: [("hellochat", 0, 20)]) == nil, "Joined decoder token must not conceal a long phrase duration")
        var custom = PhraseMatcher()
        check(custom.consume("start voice now", wake: "Start Voice Now", sleep: "Stop Voice", timings:
            [("start", 1, 1.3), ("voice", 1.7, 2), ("now", 2.3, 2.6)]) == .wake, "Custom phrases retain natural timing")
        for phrase in ["Bye Chat", "ByteChat", "B-Y chat", "by chat, by chat", "ByteChat. Bye charts!"] {
            check(!PhraseMatcher.matches(in: PhraseMatcher.words(phrase), phrase: "Bye Chat", similar: true, ending: true).isEmpty,
                  "Configured End spellings use the shared literal matcher: \(phrase)")
        }
        // Ethan's 6 December literal policy counts a complete End spelling even in a report,
        // negation or quotation; the same recorded occurrence still cannot replay.
        // Stale expectation found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        for phrase in ["ByteChat didn't dismiss it", "the app should close with ByteChat", "I said by chat",
                       "bye chat thanks", "Don't bye chat", "The words \"bye chat\""] {
            check(!PhraseMatcher.matches(in: PhraseMatcher.words(phrase), phrase: "Bye Chat", similar: true, ending: true).isEmpty,
                  "A complete literal End is not vetoed by surrounding words: \(phrase)")
            var literal = PhraseMatcher()
            check(literal.consume(phrase, wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .sleep,
                  "The literal End occurrence reaches its configured action")
            check(literal.consume(phrase, wake: "Hello Chat", sleep: "Bye Chat", similar: true) == nil,
                  "An unchanged literal End occurrence never replays")
        }
        for phrase in ["", "hello chat", "bye charity", "bye"] {
            check(PhraseMatcher.matches(in: PhraseMatcher.words(phrase), phrase: "Bye Chat", similar: true, ending: true).isEmpty,
                  "Absent or incomplete End phrases stay unmatched: \(phrase)")
        }
        check(PhraseMatcher.matches(in: PhraseMatcher.words("ByteChat"), phrase: "Bye Chat", similar: false, ending: true).isEmpty,
              "Exact mode remains exact while dictating")
        check(PhraseMatcher.matches(in: PhraseMatcher.words("stop listening stop listening"), phrase: "Stop Listening", similar: false, ending: true).count == 2,
              "Two distinct custom End phrases retain both occurrences")
        for phrase in ["Bye Chat", "ByeChat", "bye chad", "by chat", "bychat", "Byte Chat", "ByteChat", "B-Y Chat", "B Y Chat", "B.Y. Chat", "buy chat", "by charts", "Bye Charts", "Buy Charts", "ByteCharts", "by chats", "bye chart"] {
            var endMatcher = PhraseMatcher()
            check(endMatcher.consume(phrase, wake: "Hey Chat", sleep: "Bye Chat", similar: true) == .sleep, "Configured Bye Chat end phrase: \(phrase)")
        }
        for phrase in ["byte charity", "by charity", "he chat"] {
            var endMatcher = PhraseMatcher()
            check(endMatcher.consume(phrase, wake: "Hey Chat", sleep: "Bye Chat", similar: true) == nil, "End homophone support keeps wake and name boundaries: \(phrase)")
        }
        for phrase in ["UI Chat", "UIChat", "U-I Chat", "U I C H A T", "B Chat", "BChat", "B. Chat", "bee chat", "be chat", "H Chat",
                       "the existing Notion UI chat", "refer to the end command as B Chat"] {
            var safe = PhraseMatcher()
            check(safe.consume(phrase, wake: "Hello Chat", sleep: "Bye Chat", similar: true) == nil,
                  "Discussion names never trigger either default command")
            check(PhraseMatcher.matches(in: PhraseMatcher.words(phrase), phrase: "Bye Chat", similar: true, ending: true).isEmpty,
                  "Unconfigured discussion names are not literal End commands")
        }
        check(!PhraseMatcher.equivalent("Byte Chat", to: "Bye Chat", similar: false, allowEndAddressEdit: true), "Exact mode still excludes homophones")
        check(!PhraseMatcher.equivalent("Byte Chat", to: "Bye Chat", similar: true), "End homophones must not broaden wake matching")
        for phrase in ["by chad", "boy chat", "good bye chat", "goodbye chad", "good buy charts", "B Y E C H A T", "Bye bye Chat"] {
            var end = PhraseMatcher()
            let accepted = phrase != "boy chat"
            check((end.consume(phrase, wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .sleep) == accepted, "Curated End spelling: \(phrase)")
            check(end.consume(phrase, wake: "Hello Chat", sleep: "Bye Chat", similar: true) == nil, "No repeated end from same words")
        }
        for phrase in ["Hallo Chad", "Hullo Chart", "Hello chats", "Halo Chat", "Yellow Chat", "HelloChat", "H E L L O C H A T"] {
            var wake = PhraseMatcher()
            check(wake.consume(phrase, wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .wake, "Curated wake spelling: \(phrase)")
        }
        for phrase in ["Helo Chat", "Helloo Chatt", "Hlelo Chta", "Yello Chad", "Ello Chat", "hey low chat", "bai charts", "byee chat", "bye chaz", "gudbuychat", "azwellchat", "unsilense chad"] {
            check(!PhraseMatcher.equivalent(phrase, to: "Hello Chat", similar: true)
                  && !PhraseMatcher.equivalent(phrase, to: "Bye Chat", similar: true, allowEndAddressEdit: true)
                  && !PhraseMatcher.equivalent(phrase, to: "Unsilence Chat", similar: true), "Generated/nonword spellings removed: \(phrase)")
        }
        for text in ["Hi Chat", "High Chat", "Hi Chad", "High charts", "H I Chat", "H I G H C H A T", "Oh hi chat"] {
            check(!PhraseMatcher.equivalent(text, to: "Hello Chat", similar: true), "Hi/High must not substitute for Hello: \(text)")
        }
        for phrase in ["Hi Chat", "High Chat"] {
            check(PhraseMatcher.equivalent(phrase, to: phrase, similar: true), "Explicit custom greeting still works")
            check(PhraseMatcher.equivalent(phrase, to: phrase, similar: false), "Exact custom greeting still works")
        }
        for phrase in ["Oh hello Chat", "Hello charts", "Hello chance", "HelloChance", "As well chat", "aswellchat"] {
            var wake = PhraseMatcher()
            check(wake.consume(phrase, wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .wake, "Observed real-word wake spelling: \(phrase)")
        }
        for phrase in ["Bite Chat", "good bye chat", "B Y E C H A T", "by the charts"] {
            var end = PhraseMatcher()
            check(end.consume(phrase, wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .sleep, "Curated real-word end: \(phrase)")
        }
        for phrase in ["hello charity", "hello chatter", "Hello chocolate", "hello ch", "Pie Chat", "Good boy charts", "Buoy Chat"] {
            check(!PhraseMatcher.equivalent(phrase, to: "Hello Chat", similar: true)
                  && !PhraseMatcher.equivalent(phrase, to: "Bye Chat", similar: true, allowEndAddressEdit: true), "Unlisted real words aren't arbitrary aliases: \(phrase)")
        }
        var contextual = PhraseMatcher()
        check(contextual.consume("as well chat", wake: "", sleep: "Bye Chat", similar: true) == nil,
              "The screenshot phrase must never accidentally end a request")
        check(contextual.consume("do that as well chat", wake: "", sleep: "Bye Chat", similar: true) == nil,
              "An ordinary as well Chat request cannot end Voice")
        var customEnd = PhraseMatcher()
        check(customEnd.consume("as well chat", wake: "Computer Listen", sleep: "As Well Chat") == .sleep,
              "An exact custom end remains explicit even when its words are a contextual default alias")
        check(!PhraseMatcher.equivalent("hello that", to: "Hello Chat", similar: false), "Exact mode stays exact")
        check(!PhraseMatcher.equivalent("hello chance", to: "Hello Chat", similar: false), "Exact mode excludes the new prefix")
        check(!PhraseMatcher.equivalent("hello chance", to: "Hey Chat", similar: true), "The prefix is limited to the default wake phrase")
        check(!PhraseMatcher.equivalent("bye chance", to: "Bye Chat", similar: true, allowEndAddressEdit: true), "Chance cannot end Voice")
        check(PhraseMatcher.matchKind("hello chance", to: "Hello Chat", similar: true) == .dictionary, "The observed wake uses dictionary highlighting")
        check(!PhraseMatcher.equivalent("as well chat", to: "Computer Listen", similar: true), "Custom phrases keep their scope")
        check(!PhraseMatcher.isWeakWakeVariant("aswellthat"), "Ordinary as well that must not become a weak command")
        let variants = PhraseMatcher.defaultVariantCounts
        check(variants.wake < 100 && variants.end < 100, "Default dictionaries stay small instead of generating letter permutations")
        check(!PhraseMatcher.defaultVariantsOverlap, "Wake and end dictionaries must be disjoint")
        print("Default dictionary: \(variants.wake) wake, \(variants.end) end, \(variants.weakWake) weak-wake compact spellings")
        for phrase in ["he'll chat", "he’ll chat", "hell chat", "hellchat", "he'll chats", "he'll chad", "he'll chart",
                       "help chat", "yellow chair", "yellow chance", "hello Janet", "make a pie chart",
                       "bar charts", "why chat", "by that", "bye that", "buy that", "my chat", "we chat",
                       "be that", "you don't need to be that good at what you do",
                       "allow chat", "hi hat", "high hat", "high at", "highat", "hi ghat",
                       "it's too high at low speed", "was it high at or what", "yellow hats", "buy hats",
                       "how are you", "buy a chart", "by chance", "bye chance", "UI settings", "just chat",
                       // Ethan's 1 Nov cleanup: "Hey Chat" is his name for the app, and
                       // non-ch names made ordinary speech match (orange "UI shit").
                       "Hey Chat", "hey chat", "HeyChat", "hay chat", "Hello hat", "Hello that",
                       "Hello shat", "Hello shut", "Hellow shot", "UI shit", "some UI shit sends a key",
                       "why is UI shit coming up", "bye what", "by what", "hi what", "Bye shad", "bye hat", "buy cats"] {
            var none = PhraseMatcher()
            check(none.consume(phrase, wake: "Hello Chat", sleep: "Bye Chat", similar: true) == nil, "Keep two recognizable command parts: \(phrase)")
        }
        // Ethan explicitly restored this exact dictionary spelling on 25 November. — GPT-6.1 Sol
        var cat = PhraseMatcher()
        check(cat.consume("Hello cat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .wake,
              "The requested hello cat spelling wakes with alternate spellings enabled")
        var exactOnly = PhraseMatcher()
        check(exactOnly.consume("Hello cat", wake: "Hello Chat", sleep: "Bye Chat", similar: false) == nil,
              "Turning alternate spellings off still requires the configured wake phrase")
        check(PhraseMatcher.equivalent("high at", to: "High At", similar: false),
              "Ordinary-word exclusions must not override an exact custom wake phrase")
        var nested = PhraseMatcher()
        check(nested.consume("good bye chat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .sleep, "Good bye is one end")
        check(nested.consume("goodbye chat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == nil, "Joined revision must not replay")
        check(nested.consume("goodbye chat bye chat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .sleep, "Nested alias must not swallow the next genuine end")
        check(PhraseMatcher.matches(in: PhraseMatcher.words("good bye chat"), phrase: "Bye Chat", similar: true, ending: true).count == 1, "No overlapping command occurrences")
        var revised = PhraseMatcher()
        check(revised.consume("hello chance", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .wake, "Observed mishearing wakes")
        check(revised.consume("hello chad", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == nil, "A dictionary revision must not replay the wake")
        check(revised.consume("hello chad hello charts", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .wake, "A later dictionary greeting remains a new wake")
        revised.reset()
        check(revised.consume("ok hello chat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .wake, "Initial progressive wake")
        check(revised.consume("okay hello chat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == nil, "A revised prefix must not replay wake")
        check(revised.consume("okay hello chat hello chat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .wake, "A later repeated wake remains a new command")
        revised.reset()
        check(revised.consume("ok hello chat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .wake, "Initial before combined revision and append")
        check(revised.consume("okay hello chat hello chat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == .wake, "Prefix revision plus a new repeated wake must emit the later wake")
        check(revised.consume("okay hello chat hello chat", wake: "Hello Chat", sleep: "Bye Chat", similar: true) == nil, "Repeated revised transcript cannot replay")
        var matcher = PhraseMatcher()
        check(matcher.consume("Hey, CHAT!", wake: "Hey Chat", sleep: "Thanks Chat") == .wake, "Wake punctuation and case")
        check(matcher.consume("Hey Chat tell me", wake: "Hey Chat", sleep: "Thanks Chat") == nil, "Repeated partial does not repeat command")
        check(matcher.consume("Hey Chat tell me thanks chat", wake: "Hey Chat", sleep: "Thanks Chat") == .sleep, "Later mute in same transcript")
        matcher.reset()
        check(matcher.consume("hey chatter", wake: "Hey Chat", sleep: "Thanks Chat") == nil, "No substring wake")
        check(matcher.consume("hey chat thanks chat", wake: "Hey Chat", sleep: "Thanks Chat") == .sleep, "Latest command wins")
        matcher.reset()
        check(matcher.consume("hey chat", wake: "Hey Chat", sleep: "Thanks Chat") == .wake, "New speech session can wake again")
        matcher.reset()
        check(matcher.consume("HeyChat", wake: "Hey Chat", sleep: "Thanks Chat") == .wake, "Joined wake phrase")
        check(matcher.consume("Hey Chat", wake: "Hey Chat", sleep: "Thanks Chat", similar: true) == nil, "Spacing revision cannot repeat a command")
        check(matcher.consume("Hey Chat thankschat", wake: "Hey Chat", sleep: "Thanks Chat", similar: true) == .sleep, "Joined end phrase after wake")
        check(PhraseMatcher.equivalent("hey c hat", to: "Hey Chat", similar: true), "Spacing normalization still accepts exact saved letters")
        for positive in ["hey chad", "hey chatt", "hey chta", "Hey, CHAD!", "hi chat", "HiChat", "hay chat"] {
            matcher.reset()
            check(matcher.consume(positive, wake: "Hey Chat", sleep: "Thanks Chat", similar: true) == nil, "Custom phrase rejects spelling difference: \(positive)")
        }
        for negative in ["hi Charles", "hi chad", "hay cat", "HR", "hey that", "hey cat", "hey Janet", "hey chatter", "chat", "thanks that", "the chat", "hey charity"] {
            matcher.reset()
            check(matcher.consume(negative, wake: "Hey Chat", sleep: "Thanks Chat", similar: true) == nil, "Reject unrelated speech: \(negative)")
        }
        matcher.reset()
        check(PhraseMatcher.equivalent("hi chat", to: "Hey Chat", similar: false) == false, "Exact mode rejects alternate address")
        check(matcher.consume("Hey Chad", wake: "Hey Chat", sleep: "Thanks Chat", similar: false) == nil, "Exact mode remains available")
        check(matcher.consume("Hey Chad", wake: "Hey Chat", sleep: "Thanks Chat", similar: true) == nil, "Custom phrase remains exact with alternatives on")
        check(matcher.consume("Hey Chatt", wake: "Hey Chat", sleep: "Thanks Chat", similar: true) == nil, "A revised spelling at the same start cannot trigger twice")
        check(matcher.consume("Hey Chatt tell me thanks chad", wake: "Hey Chat", sleep: "Thanks Chat", similar: true) == nil, "Custom end remains exact with alternatives on")
        check(GateDecision.set(.muted, current: nil) == .unavailable, "Unknown state never toggles")
        check(GateDecision.set(.listening, current: nil) == .unavailable, "Unknown wake never toggles")
        check(GateDecision.set(.muted, current: .muted) == .unchanged, "Already muted stays muted")
        check(GateDecision.set(.listening, current: .muted) == .toggle, "Known muted can unmute")
        check(MicrophoneState.accessibilityLabel("Unmute microphone") == .muted, "Muted desktop Voice control")
        check(MicrophoneState.accessibilityLabel("Mute microphone") == .listening, "Listening desktop Voice control")
        check(MicrophoneState.accessibilityLabel("Turn on microphone") == .muted, "Muted integrated Voice control")
        check(MicrophoneState.accessibilityLabel("Turn off microphone") == .listening, "Listening integrated Voice control")
        check(MicrophoneState.accessibilityLabel("  TURN ON MICROPHONE\n") == .muted, "Normalize accessibility labels")
        check(MicrophoneState.accessibilityLabel("Unmute speakers") == nil, "Speaker control cannot authorize microphone toggle")
        check(MicrophoneState.accessibilityLabel("Turn on microphone for this app") == nil, "Unrelated text cannot authorize microphone toggle")
        check(VoiceBridge.isEndVoiceLabel("End Voice"), "Native integrated end action")
        check(VoiceBridge.isEndVoiceLabel("End voice chat"), "Native composer end action")
        check(VoiceBridge.isEndVoiceLabel("Stop voice chat"), "Native floating end action")
        check(!VoiceBridge.isEndVoiceLabel("Start voice chat"), "An end action must never start Voice")
        var ownership = MicrophoneOwnership()
        ownership.confirmed(.listening)
        check(!ownership.ownsUnmute, "A pre-existing listening call does not belong to Hey Chat")
        ownership.willToggle(to: .muted)
        check(!ownership.ownsUnmute, "A failed initial mute does not claim the user's call")
        ownership.willToggle(to: .listening)
        check(ownership.ownsUnmute, "An unmute attempt retains cleanup ownership until confirmed muted")
        ownership.confirmed(.muted)
        check(!ownership.ownsUnmute, "A confirmed mute releases unmute ownership")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("HeyChatTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bindings = root.appendingPathComponent("keybindings.json")
        let recovery = root.appendingPathComponent("recovery.json")
        let previous: [[String: String]] = [
            ["command": VoiceBridge.startCommand, "key": "Command+Control+Option+Shift+F17"],
            ["command": VoiceBridge.muteCommand, "key": "Command+Control+Option+Shift+F20"],
            ["command": "unrelated", "key": "Command+J"]
        ]
        func write(_ value: [[String: String]]) throws { try JSONSerialization.data(withJSONObject: value).write(to: bindings) }
        func read() throws -> [[String: String]] { try JSONSerialization.jsonObject(with: Data(contentsOf: bindings)) as! [[String: String]] }
        try write(previous)
        let lease = ShortcutLease(bindingsURL: bindings, recoveryURL: recovery)
        try lease.acquire()
        check(lease.deliveryKey == previous[1]["key"], "Keep the desktop's registered shortcut while leasing the file")
        var current = try read()
        check(current.contains(["command": VoiceBridge.muteCommand, "key": VoiceBridge.privateMuteKey]), "Reserve private shortcut")
        check(!current.contains(previous[1]), "Agent Flow binding absent during ownership")
        current.append(["command": "userAdded", "key": "Command+K"])
        try write(current)
        try ShortcutLease(bindingsURL: bindings, recoveryURL: recovery).restore()
        current = try read()
        check(current.contains(previous[1]), "Crash recovery restores previous mute binding")
        check(current.contains(["command": "userAdded", "key": "Command+K"]), "Preserve unrelated user edits")
        check(!FileManager.default.fileExists(atPath: recovery.path), "Recovery receipt cleared")
        try lease.acquire()
        current = try read().map { $0["command"] == VoiceBridge.muteCommand ? ["command": VoiceBridge.muteCommand, "key": "Command+M"] : $0 }
        try write(current)
        try lease.restore()
        check(lease.deliveryKey == nil, "Release the registered shortcut after restoration")
        current = try read()
        check(current.contains(["command": VoiceBridge.muteCommand, "key": "Command+M"]), "Respect edited mute binding")
        try write(previous + [["command": "userReserved", "key": VoiceBridge.privateMuteKey]])
        let before = try Data(contentsOf: bindings)
        do { try lease.acquire(); fatalError("Must reject shortcut collision") } catch is BridgeError { checks += 1 }
        let afterCollision = try Data(contentsOf: bindings)
        check(afterCollision == before, "Collision leaves user file unchanged")
        let setupURL = root.appendingPathComponent("fresh/settings/keybindings.json")
        let setup = VoiceShortcutConfiguration(bindingsURL: setupURL)
        check(VoiceBridge.startCommand == "realtimeVoice", "Start is Voice chat hotkey, never Toggle voice chat")
        let added = try setup.ensureDefaults()
        check(added == VoiceShortcutConfiguration.defaults.map(\.command), "Fresh setup adds Start, End, microphone and Voice audio bindings")
        var configured = try setup.read()
        check(configured.count == 4, "Setup adds four distinct Voice actions, never the start/stop Toggle")
        check(configured[0]["key"] as? String == "Command+Control+Shift+V", "Global Start uses the approved chord without Option")
        check(configured[1]["key"] as? String == "Ctrl+Alt+Shift+V", "End uses Ethan's main Mac default")
        check(configured[2]["key"] as? String == "Command+Control+Shift+M", "Microphone default is distinct from Start and End")
        check(configured[3]["key"] as? String == "Command+Control+Shift+O", "Voice audio has its own output shortcut")
        let installed = try Data(contentsOf: setupURL)
        try check(try setup.ensureDefaults().isEmpty, "Repeated setup is a no-op")
        try check(try Data(contentsOf: setupURL) == installed, "Repeated setup preserves exact bytes")
        check(!configured.contains { $0["command"] as? String == "composer.startVoiceMode" }, "A reset Toggle stays at Codex's own default")
        check(VoiceBridge.virtualKey(for: "T") != nil && VoiceBridge.virtualKey(for: "F17") != nil,
              "Custom global T and F17 can be delivered without rewriting settings")
        check(VoiceBridge.virtualKey(for: "unsupported") == nil, "Unknown keys are not silently translated")
        let grave = try VoiceKeyCombination("Ctrl+Shift+`")
        check(grave.keyCode == 50 && grave.flags == [.maskControl, .maskShift], "Preserve the user's exact Control-Shift-grave shortcut")
        let aliases = try VoiceKeyCombination("cmdorctrl + option + shift + f17")
        check(aliases.keyCode == 64 && aliases.flags == [.maskCommand, .maskAlternate, .maskShift], "Function shortcuts retain their complete case-insensitive modifier combination")
        for binding in ["Command+Plus", "Command++", "Command+Shift+="] {
            let plus = try VoiceKeyCombination(binding)
            check(plus.keyCode == 24 && plus.flags == [.maskCommand, .maskShift], "Equivalent plus-key spellings produce the same complete chord")
        }
        try check(try VoiceKeyCombination("Control+Tilde").keyCode == 50, "Tilde resolves to the shifted grave key")
        for binding in ["Ctrl+PageDown", "Cmd+Left", "Control+2", "Alt+;", "Shift+Backspace", "Ctrl+Space"] {
            _ = try VoiceKeyCombination(binding); checks += 1
        }
        for binding in ["Ctrl+V+F8", "Ctrl+K Ctrl+V", "Cmd+", "Command"] {
            do { _ = try VoiceKeyCombination(binding); fatalError("Invalid chords must not dispatch a partial key") }
            catch is BridgeError { checks += 1 }
        }
        let dvorak: [CGKeyCode: String] = [9: "k", 47: "v", 41: "s", 6: ";", 50: "`"]
        for binding in ["Command+Control+Shift+V", "Ctrl+Alt+Shift+V"] {
            let chord = try VoiceKeyCombination(binding)
            check(chord.resolvedKeyCode(characters: dvorak) == 47, "Native base-key lookup respects Dvorak while retaining each chord's complete modifiers")
        }
        try check(try VoiceKeyCombination("Ctrl+Shift+:").resolvedKeyCode(characters: dvorak) == 6,
              "The user's colon binding maps to Dvorak's semicolon key, not QWERTY S")
        try check(try VoiceKeyCombination("Ctrl+Shift+`").resolvedKeyCode(characters: dvorak) == 50,
              "The user's grave binding stays at its mapped key")
        try check(try VoiceKeyCombination("Cmd+Ctrl+Shift+F17").resolvedKeyCode(characters: dvorak) == 64,
              "Named function keys are independent of letter layouts")
        let timestamp = Double(VoiceBridge.eventTimestamp()) / 1_000_000_000
        check(abs(timestamp - ProcessInfo.processInfo.systemUptime) < 1, "Event timestamps use nanoseconds, not raw CPU ticks")
        let launchedAt = Date(timeIntervalSince1970: 123)
        let activation = VoiceShortcutActivation(pid: 123, launchedAt: launchedAt, bindings: [VoiceBridge.startCommand: "F17"])
        let pendingBinding: [[String: Any]] = [["command": VoiceBridge.startCommand, "key": "F17"]]
        check(activation.requiresRestart(pid: 123, launchedAt: launchedAt, current: pendingBinding), "A saved key remains pending in the process that predated it")
        check(!activation.requiresRestart(pid: 124, launchedAt: launchedAt, current: pendingBinding), "A restarted process can load the saved key")
        check(!activation.requiresRestart(pid: 123, launchedAt: launchedAt.addingTimeInterval(1), current: pendingBinding), "PID reuse does not retain a stale activation warning")
        check(!activation.requiresRestart(pid: 123, launchedAt: launchedAt, current: []), "User reset invalidates our pending binding")
        func writeSetup(_ value: [[String: Any]]) throws {
            try JSONSerialization.data(withJSONObject: value).write(to: setupURL)
        }
        try writeSetup([["command": VoiceBridge.startCommand, "key": "Control+Shift+V", "custom": "kept"],
                        ["command": "composer.startVoiceMode", "key": "F19"]])
        try check(try setup.ensureDefaults() == [VoiceBridge.endCommand, VoiceBridge.muteCommand, VoiceBridge.outputMuteCommand], "Only missing Voice bindings are added")
        configured = try setup.read()
        check(configured[0]["key"] as? String == "Control+Shift+V" && configured[0]["custom"] as? String == "kept", "Preserve an existing Start choice and unknown fields")
        check(configured[1]["command"] as? String == "composer.startVoiceMode" && configured[1]["key"] as? String == "F19", "Preserve the separate user Toggle binding")
        try writeSetup([["command": "hotkeyWindow", "key": "Alt+Shift+Space"],
                        ["command": VoiceBridge.startCommand, "key": "Ctrl+Alt+Shift+T"],
                        ["command": VoiceBridge.endCommand, "key": "Ctrl+Alt+Shift+V"],
                        ["command": VoiceBridge.muteCommand, "key": "Command+Control+Option+Shift+F20", "custom": "kept"],
                        ["command": VoiceBridge.outputMuteCommand, "key": "Command+Control+Shift+P"]])
        let userSettings = try Data(contentsOf: setupURL)
        try check(try setup.ensureDefaults().isEmpty, "Upgrade keeps the user's actual Voice chat hotkey")
        try check(try Data(contentsOf: setupURL) == userSettings, "Upgrade does not re-add the reset Toggle binding or rewrite custom choices")
        try writeSetup([["command": "composer.startVoiceMode", "key": "Command+Control+Shift+V"]])
        let occupiedToggle = try Data(contentsOf: setupURL)
        do { _ = try setup.ensureDefaults(); fatalError("A custom Toggle collision must be explained, not overwritten") }
        catch is BridgeError { checks += 1 }
        try check(try Data(contentsOf: setupURL) == occupiedToggle, "Other users' custom Toggle stays intact on collision")
        try writeSetup([["command": VoiceBridge.startCommand, "key": NSNull()],
                        ["command": VoiceBridge.endCommand, "key": ""]])
        try check(try setup.ensureDefaults() == VoiceShortcutConfiguration.defaults.map(\.command), "Fill null/blank keys and missing microphone/output shortcuts")
        configured = try setup.read()
        check(configured.count == 4 && configured[1]["key"] as? String == "Ctrl+Alt+Shift+V", "Filling an unset key does not append a duplicate command")
        for conflictingKey in ["Shift+Option+Control+V", "Ctrl+Alt+Shift+V", "Shift+Control+Command+V", "Super+Ctrl+Shift+V", "Meta+Control+Shift+V", "Ctrl+Cmd+Shift+M", "Shift+Meta+Control+O"] {
            try writeSetup([["command": "other.command", "key": conflictingKey]])
            let beforeSetup = try Data(contentsOf: setupURL)
            do { try setup.ensureDefaults(); fatalError("Must reject a default collision") } catch is BridgeError { checks += 1 }
            try check(try Data(contentsOf: setupURL) == beforeSetup, "A collision causes no partial Start or End write")
        }
        for malformed in ["{}", "[1]", "not json", "[{\"command\":\"composer.startVoiceMode\",\"key\":123}]", "[{\"key\":\"V\"}]"] {
            try Data(malformed.utf8).write(to: setupURL)
            do { try setup.ensureDefaults(); fatalError("Must reject malformed settings") } catch { checks += 1 }
            try check(try String(contentsOf: setupURL, encoding: .utf8) == malformed, "Malformed settings stay untouched")
        }
        try writeSetup([["command": VoiceBridge.startCommand, "key": "F19"],
                        ["command": VoiceBridge.endCommand, "key": "F20"]])
        try check(try setup.read().first?["key"] as? String == "F19", "Reads use a newly edited setting")
        try writeSetup([["command": VoiceBridge.startCommand, "key": "F17"],
                        ["command": VoiceBridge.endCommand, "key": "F20"]])
        try check(try setup.read().first?["key"] as? String == "F17", "Later reads do not cache a previous shortcut")
        let blockedParent = root.appendingPathComponent("not-a-directory")
        try Data("keep".utf8).write(to: blockedParent)
        do {
            try VoiceShortcutConfiguration(bindingsURL: blockedParent.appendingPathComponent("keybindings.json")).ensureDefaults()
            fatalError("Must surface an unwritable settings location")
        } catch { checks += 1 }
        try check(try String(contentsOf: blockedParent, encoding: .utf8) == "keep", "Write failure preserves existing content")
        print("Passed \(checks) checks: phrase boundaries, duplicate recognition, safe mute decisions, shortcut ownership and recovery.")
    }
}

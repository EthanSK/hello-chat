// Inert actual End matcher: no Voice process, key, sound or control. — GPT-6.1 Sol
import Foundation
@main enum FinalizedEndSpellingTests {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ name: String) { precondition(value, name); checks += 1 }
        let canonical = [PhrasePattern(slot: .sleepPhrase, text: PhraseSlot.sleepPhrase.defaultText, similar: false, dictionaries: .init())]
        func accepted(_ text: String, final: Bool = true, active: Bool = true, presence: VoiceCallPresence? = nil,
                      identity: Bool = true, eligible: Bool = true, similar: Bool = true,
                      ends: [PhrasePattern]? = nil, owned: Bool = false) -> Bool {
            var detector = StandaloneWake();detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1)
            var patterns = ends ?? canonical
            if let extra = FinalizedEndSpelling.pattern(in: text, finalized: final,
                presence: presence ?? (active ? .active : .inactive), hasCallIdentity: identity, eligible: eligible,
                alternativesEnabled: similar, endPatterns: patterns, ownedElsewhere: owned) { patterns.append(extra) }
            guard let first = patterns.first else { return false }
            return detector.poll(at: 1, phrase: first.text, similar: false, rejectNegated: true, ending: true, patterns: patterns)
        }
        check(accepted("pie chart"), "A finalized standalone misrecognition reaches the existing End matcher")
        check(accepted("Pie chart."), "Normal capitalization and sentence punctuation")
        check(!accepted("pie chart", presence: .unknown), "Unreadable call evidence cannot grant End")
        check(!accepted("pie chart", identity: false), "Active evidence without exact call identity stays closed")
        check(!accepted("pie chart", eligible: false), "An existing busy or ending transition stays closed")
        for text in ["pie chart", "Pie chart."] {
            check(!accepted(text, final: false), "Never consume a partial prefix")
            check(!accepted(text, active: false), "No active call means no alias")
            check(!accepted(text, similar: false), "Alternate spellings Off remains respected")
            check(!accepted(text, ends: []), "Disabled/empty End remains disabled")
            check(!accepted(text, owned: true), "A configured command owner wins")
        }
        for text in ["make a pie chart", "give me a pie chart", "a pie chart", "the pie chart", "pie charts", "pie chart of the results", "pie chart please", "pie chart shows the total", "say pie chart", "the phrase pie chart", "not pie chart", "don't pie chart", "\"pie chart\"", "“pie chart”", "pie chat"] {
            check(!accepted(text), "Chart/reference/negation/unsupported variant stays ordinary speech: \(text)")
        }
        check(accepted(PhraseSlot.sleepPhrase.defaultText, final: false), "Canonical End keeps its existing immediate route")
        let custom = [PhrasePattern(slot: .sleepPhrase, text: "Finish now", similar: false, dictionaries: .init())]
        check(!accepted("pie chart", ends: custom), "A replaced custom End does not acquire a new alias")
        check(accepted("Finish now", final: false, ends: custom), "Custom canonical End is unchanged")
        var detector = StandaloneWake();detector.audio(level:0.2,seconds:0.1,at:0);detector.update("pie chart",at:1)
        let extra = FinalizedEndSpelling.pattern(in:"pie chart",finalized:true,presence:.active,hasCallIdentity:true,alternativesEnabled:true,endPatterns:canonical,ownedElsewhere:false)!
        let patterns = canonical + [extra]
        check(detector.poll(at:1,phrase:canonical[0].text,similar:false,rejectNegated:true,ending:true,patterns:patterns),"Final alias accepted once")
        check(!detector.poll(at:2,phrase:canonical[0].text,similar:false,rejectNegated:true,ending:true,patterns:patterns),"Repeated final cannot send another End")
        detector.update(PhraseSlot.sleepPhrase.defaultText,at:3)
        check(!detector.poll(at:3,phrase:canonical[0].text,similar:false,rejectNegated:true,ending:true,patterns:canonical),"A revision to canonical End cannot replay the same occurrence")
        var ownershipReads = 0
        func owner() -> Bool { ownershipReads += 1; return false }
        _ = FinalizedEndSpelling.pattern(in:"ordinary streaming words",finalized:false,presence:.active,hasCallIdentity:true,alternativesEnabled:true,endPatterns:canonical,ownedElsewhere:owner())
        check(ownershipReads == 0, "Ordinary/partial frames do not scan all command owners")
        _ = FinalizedEndSpelling.pattern(in:"pie chart",finalized:true,presence:.active,hasCallIdentity:true,alternativesEnabled:true,endPatterns:canonical,ownedElsewhere:owner())
        check(ownershipReads == 1, "Only an eligible exact final asks command ownership")
        print("Finalized End spelling: \(checks) checks passed; no live call/control.")
    }
}

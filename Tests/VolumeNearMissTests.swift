// Near-miss volume feedback: the real value detectors and grammar over recorded text only.
// No audio, device, receipt or dispatch. Uses H Chat's actual 4 December recognition.
// Found and fixed by Claude Opus 5.5. — Claude Opus 5.5
import Foundation

@main enum VolumeNearMissTests {
    @MainActor static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        let config = PhraseConfiguration(rows: [.outputVolumePhrase: ["Set volume"], .spotifyVolumePhrase: ["Spotify volume"],
            .youtubeVolumePhrase: ["YouTube volume", "Video volume"]])
        let dictionaries = PhraseDictionaries(savedByTrigger: [:], active: config)
        let output = [PhrasePattern(slot: .outputVolumePhrase, text: "Set volume", similar: true, dictionaries: dictionaries)]
        let spotify = [PhrasePattern(slot: .spotifyVolumePhrase, text: "Spotify volume", similar: true, dictionaries: dictionaries)]
        let video = ["YouTube volume", "Video volume"].map {
            PhrasePattern(slot: .youtubeVolumePhrase, text: $0, similar: true, dictionaries: dictionaries)
        }
        // The same finalized frame GateModel sees: every configured detector polls first; only
        // then is an unclaimed amount reported, and it never adds a command.
        func frame(_ text: String, keywords: Set<String> = ["volume"]) -> (commands: Int, miss: Range<Int>?, claimed: [Range<Int>]) {
            var o = OutputCommandVolumePhrase(), s = SpotifyCommandVolumePhrase(), v = VolumeCommandPhrase()
            o.audio(level: 0.2, seconds: 0.1, at: 0); s.audio(level: 0.2, seconds: 0.1, at: 0); v.audio(level: 0.2, seconds: 0.1, at: 0)
            o.update(text, at: 1, timings: nil); s.update(text, at: 1, timings: nil); v.update(text, at: 1, timings: nil)
            let commands = o.poll(at: 1, prefixes: output).count + s.poll(at: 1, prefixes: spotify).count + v.poll(at: 1, prefixes: video).count
            let claimed = o.completeArgumentRanges(in: text, timings: nil, prefixes: output)
                + s.completeArgumentRanges(in: text, timings: nil, prefixes: spotify)
                + v.completeArgumentRanges(in: text, timings: nil, prefixes: video)
            check(o.poll(at: 2, prefixes: output).isEmpty && s.poll(at: 2, prefixes: spotify).isEmpty && v.poll(at: 2, prefixes: video).isEmpty,
                  "An unchanged claimed command never replays as another command")
            return (commands, VolumeCommandGrammar.unclaimedAmount(text, PhraseMatcher.words(text), keywords: keywords, claimed: claimed), claimed)
        }

        // H Chat's actual saved recognition at 02:17:40–43: no configured prefix, so no command.
        let incident = frame("So yeah, I got volume plus fifteen")
        check(incident.commands == 0, "The missing prefix is never invented")
        check(incident.miss == 4..<7, "The unclaimed amount is reported for feedback")
        // Codex's transcript contains the complete configured Set volume prefix and amount.
        // Ethan's literal policy makes that an actual owned command, not prefix-less feedback.
        // Stale expectations found and fixed by GPT-6.1 Sol. — Claude Opus 5.5; GPT-6.1 Sol
        let frontend = frame("So I can't hear you. I set volume plus fifteen")
        check(frontend.commands == 1 && frontend.miss == nil && frontend.claimed == [7..<11],
              "The embedded complete Set volume command owns its exact argument range")
        let reported = frame("So yeah, I set volume plus fifteen")
        check(reported.commands == 1 && reported.miss == nil && reported.claimed == [3..<7],
              "Surrounding reported speech does not invent or erase the actual prefix")

        for (text, commands) in [("Set volume plus fifteen", 1), ("Set the volume plus fifteen", 1), ("Set volume to fifty", 1),
                                 ("Spotify volume plus fifteen", 1), ("Video volume fifty", 1), ("YouTube volume minus ten", 1)] {
            let result = frame(text)
            check(result.commands == commands && result.miss == nil, "A configured command owns its amount: " + text)
        }
        for (text, range) in [("Volume plus fifteen", 0..<3), ("Volume plus fifteen two times", 0..<5), ("Volume up by ten please", 0..<5),
                              ("I got volume to fifty", 2..<5), ("Got volume forty percent", 1..<4)] {
            let result = frame(text)
            check(result.commands == 0 && result.miss == range, "Near miss reported, nothing run: " + text)
        }
        for text in ["Turn the volume up by ten", "The volume plus fifteen was too loud", "Did the volume increase work",
                     "Volume fifteen point five", "My volume plus fifteen", "Volume plus fifteen tomorrow", "Volume plus",
                     "Volume", "Volume up", "Volume up to fifty", "What volume fifty", "Volume plus fifteen decibels",
                     "Volume one hundred five", "Volume 101", "Set volume plus fifteen and then volume"] {
            let result = frame(text)
            check(result.miss == nil, "Description, incomplete or invalid amounts are not near misses: " + text)
        }
        // A missing prefix after an executed command is still its own occurrence.
        let both = frame("Set volume fifty and volume plus fifteen")
        check(both.commands == 1 && both.miss == 4..<7, "Only the unclaimed amount is reported")
        // The keyword comes from configured main phrases, not a hard-coded word.
        check(frame("I got loudness plus ten", keywords: ["loudness"]).miss == 2..<5, "Configured keyword")
        check(frame("I got loudness plus ten").miss == nil, "Unconfigured keyword")
        check(frame("So yeah, I got volume plus fifteen", keywords: []).miss == nil, "Disabled volume commands report nothing")
        print("Volume near miss: \(checks) checks passed; no audio, receipt or dispatch")
    }
}

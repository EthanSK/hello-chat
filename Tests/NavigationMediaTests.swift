// Verify actual native event objects and injected submission; never post events to the user’s apps. — GPT-6.1 Sol
import AppKit
import ApplicationServices
import Foundation

@main enum NavigationMediaTests {
    @MainActor static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        check(PhraseSlot.nextTrackPhrase.settingsTitle == "Next track", "Next Track has its own Home title")
        let play = MediaPlayPauseShortcut.events()!.map { NSEvent(cgEvent: $0)! }
        let next = MediaPlayPauseShortcut.nextTrackEvents()!.map { NSEvent(cgEvent: $0)! }
        check(play.count == 2 && play[0].data1 >> 16 == 16 && play[1].data1 >> 16 == 16, "Existing Play/Pause stays16")
        check(next.count == 2 && next[0].data1 >> 16 == 17 && next[1].data1 >> 16 == 17, "Next Track is17, never Fast Forward19")
        check((next[0].data1 >> 8) & 0xff == 0x0A && (next[1].data1 >> 8) & 0xff == 0x0B, "One immediate key down/up pair")
        var mediaPosts = 0
        var media = MediaPlayPauseShortcut(session: { .interactive }, accessibilityTrusted: { true },
            makeEvents: MediaPlayPauseShortcut.nextTrackEvents, post: { mediaPosts += $0.count })
        if case .failure = media.perform() { fatalError("Expected injected submit") }
        check(mediaPosts == 2, "Exactly two events, no repeat or sleep")
        media.accessibilityTrusted = { false }; _ = media.perform()
        check(mediaPosts == 2, "Permission refusal posts nothing")
        for direction in HistoryNavigation.Direction.allCases {
            let events = HistoryNavigation.events(direction)!
            check(events.map(\.type) == [.otherMouseDown, .otherMouseUp], "Ordinary auxiliary mouse button pair")
            check(events.allSatisfy { $0.getIntegerValueField(.mouseEventButtonNumber) == Int64(direction.button) }, "Back3/Forward4 native buttons")
            check(events[0].location == events[1].location, "Cursor position is preserved")
            var posts: [String] = []
            var action = HistoryNavigation(session: { .interactive }, trusted: { true }, frontmost: { 42 }, makeEvents: { _ in events }, post: { pair, destination in
                precondition(pair.count == 2); posts.append(String(describing: destination))
            })
            let hid = String(describing: CGEventTapLocation.cghidEventTap)
            check(action.perform(direction, expectedPID: 42) && posts == [hid], "Use the same HID event tap as Agentic Mouse, not a process queue")
            check(!action.perform(direction, expectedPID: 43) && posts == [hid], "A focus change cannot retarget a repeat")
            action.trusted = { false }; check(!action.perform(direction, expectedPID: 42), "No Accessibility grant means no input")
        }
        var nativeHistoryPosts = 0
        var codexHistory = HistoryNavigation(session: { .interactive }, trusted: { true }, frontmost: { 42 },
            makeEvents: { _ in fatalError("Codex history has a shortcut, no pointer pair") },
            prepareTarget: { _ in fatalError("Codex shortcut needs no Home/AX exposure") },
            post: { _, _ in fatalError("No mouse fallback") }, codexShortcut: { _, pid, valid in
                precondition(pid == 42 && valid()); nativeHistoryPosts += 1; return true
            })
        check(codexHistory.perform(.back, expectedPID: 42) && nativeHistoryPosts == 1, "One direct Codex history shortcut")
        codexHistory.codexShortcut = { _, _, _ in false }
        check(!codexHistory.perform(.forward, expectedPID: 42) && nativeHistoryPosts == 1, "A refused native binding does not fall back to pointer input")
        check(!codexHistory.perform(.back, expectedPID: 42, valid: { false }) && nativeHistoryPosts == 1, "Expired history occurrence posts nothing")
        // Home must yield before the pointer-based Mouse event. A rejected reveal or
        // changed foreground cannot send a pair, and cannot activate another app. — GPT-6.1 Sol
        var homeCoversPointer = true, targetPrepares = 0, historyPosts = 0, focusedPID: Int32 = 42
        var history = HistoryNavigation(session: { .interactive }, trusted: { true }, frontmost: { focusedPID },
            makeEvents: HistoryNavigation.events, prepareTarget: { pid in
                check(pid == 42, "Reveal remains bound to the expected active PID")
                targetPrepares += 1; homeCoversPointer = false; return true
            }, post: { _, _ in
                check(!homeCoversPointer, "Yield our Home before posting the auxiliary button")
                historyPosts += 1
            })
        check(history.perform(.back, expectedPID: 42) && targetPrepares == 1 && historyPosts == 1,
              "The target preparation runs once before one native pair")
        homeCoversPointer = true
        history.prepareTarget = { _ in false }
        check(!history.perform(.forward, expectedPID: 42) && historyPosts == 1 && homeCoversPointer,
              "An unconfirmed reveal posts nothing")
        history.prepareTarget = { _ in focusedPID = 43; return true }
        check(!history.perform(.back, expectedPID: 42) && historyPosts == 1,
              "A foreground change during Home yield posts nothing")
        focusedPID = 42
        history.trusted = { false }; targetPrepares = 0
        history.prepareTarget = { _ in targetPrepares += 1; return true }
        check(!history.perform(.forward, expectedPID: 42) && targetPrepares == 0 && historyPosts == 1,
              "Permission refusal happens before Home ordering or input")
        history.trusted = { true }
        var beforeDeadline = true
        history.prepareTarget = { _ in homeCoversPointer = false; beforeDeadline = false; return true }
        check(!history.perform(.back, expectedPID: 42, valid: { beforeDeadline }) && historyPosts == 1,
              "Home preparation crossing the immutable deadline cannot dispatch")
        targetPrepares = 0
        history.prepareTarget = { _ in targetPrepares += 1; return true }
        check(!history.perform(.forward, expectedPID: 42, valid: { false }) && targetPrepares == 0 && historyPosts == 1,
              "Already expired permission cannot reorder Home or send input")
        let revealTarget = AppCandidate(id: "fixture.active", names: ["Fixture"], url: nil, pid: 42)
        var sameFront = true, revealAllowed = true, reveals = 0
        var revealEnvironment = DesktopCommands.Environment()
        revealEnvironment.session = { .interactive }; revealEnvironment.running = { [revealTarget] }
        revealEnvironment.isFrontmost = { _ in sameFront }
        revealEnvironment.reveal = { app in check(app == revealTarget, "Reveal keeps the bound app identity"); reveals += 1; return revealAllowed }
        revealEnvironment.activate = { _ in preconditionFailure("History never activates an app") }
        revealEnvironment.open = { _ in preconditionFailure("History never launches an app") }
        let revealer = DesktopCommands(environment: revealEnvironment)
        check(revealer.revealActiveApp(expectedPID: 42) && reveals == 1, "Reuse existing own-window reveal owner")
        check(!revealer.revealActiveApp(expectedPID: 43) && reveals == 1, "A missing PID cannot select another running app")
        sameFront = false
        check(!revealer.revealActiveApp(expectedPID: 42) && reveals == 1, "No reveal after active app changed")
        sameFront = true; revealAllowed = false
        check(!revealer.revealActiveApp(expectedPID: 42) && reveals == 2, "A refused reveal stays refused")
        let fixtureURL = URL(fileURLWithPath: "/Applications/Fixture.app")
        let namedApp = AppCandidate(id: "fixture.app", names: ["Fixture"], url: fixtureURL, pid: 42)
        let pidApp = AppCandidate(id: "pid:42", names: ["Standalone"], url: nil, pid: 42)
        func nativeTarget(_ app: AppCandidate, _ pid: Int32 = 42, _ bundle: String? = nil, _ url: URL? = nil) -> Bool {
            PhraseWindowPresentation.matchesFrontmost(app, pid: pid, bundleID: bundle, bundleURL: url)
        }
        check(nativeTarget(pidApp), "An ordinary process-only app retains exact-PID history ownership")
        check(!nativeTarget(pidApp, 43), "Another process cannot claim the PID fallback")
        check(!nativeTarget(pidApp, 42, "fixture.app"), "A present different bundle identity cannot claim a process-only row")
        check(!nativeTarget(.init(id: "pid:43", names: [], url: nil, pid: 42)), "The fallback string must match the exact native PID")
        check(!nativeTarget(.init(id: "pid:42", names: [], url: nil, pid: nil)), "A fallback string without an expected process is not proof")
        check(!nativeTarget(.init(id: "fixture.app", names: [], url: nil, pid: 42)), "A named app cannot become process-only after its bundle is missing")
        check(nativeTarget(namedApp, 42, "fixture.app", fixtureURL), "Normal bundle/PID/URL identity is unchanged")
        check(!nativeTarget(namedApp, 43, "fixture.app", fixtureURL), "A changed process refuses even for the same bundle")
        check(!nativeTarget(namedApp, 42, "other.app", fixtureURL), "A different bundle refuses")
        check(!nativeTarget(namedApp, 42, "fixture.app", URL(fileURLWithPath: "/Applications/Other.app")), "A changed bundle URL refuses")
        check(!nativeTarget(namedApp, 42, "fixture.app"), "A missing required URL refuses")
        check(!nativeTarget(pidApp, 0) && !nativeTarget(pidApp, -1), "A nonpositive native process is never an app target")
        check(nativeTarget(.init(id: "fixture.app", names: [], url: fixtureURL, pid: nil), 42, "fixture.app", fixtureURL), "Existing installed-app bundle/URL identity still works without a frozen PID")
        func row(_ id: Int, pid: Int32 = 42, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
             kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha]
        }
        let upper = row(10), lower = row(20), home = row(99, pid: 100), unrelated = row(30, pid: 200)
        let targetNumbers = PhraseWindowPresentation.targetWindowNumbers
        let belowAll = PhraseWindowPresentation.isBelowAllTargets
        check(PhraseWindowPresentation.backmostTargetWindow(in: [upper, home, lower], pid: 42) == 20, "Home must yield below the backmost target-app window")
        check(!belowAll(99, 42, [upper, home, lower]), "Home between two target windows is not cleared from the pointer")
        check(belowAll(99, 42, [upper, lower, home]), "Home below both target windows is ready")
        check(!belowAll(99, 42, [home, upper, lower]), "Home above both target windows is not ready")
        check(belowAll(99, 42, [upper, unrelated, home]), "An unrelated app does not become a target")
        check(belowAll(99, 42, [upper, lower]), "An off-screen Home cannot cover either target")
        check(!belowAll(99, 42, [home, unrelated]), "Missing target windows refuse")
        check(!belowAll(99, 100, [home]), "Home cannot yield relative to itself")
        check(targetNumbers([row(1, layer: 3), row(2, alpha: 0), row(3, pid: 200), row(0), row(-1), upper], 42) == [10], "Only visible normal positive-ID windows of the exact app qualify")
        check(targetNumbers([[kCGWindowOwnerPID as String: Int32(42), kCGWindowLayer as String: 0]], 42).isEmpty, "A target row without a window ID refuses")
        check(targetNumbers([upper], 0).isEmpty && targetNumbers([upper], -1).isEmpty, "A nonpositive process cannot supply target windows")
        check(!belowAll(99, 42, [upper, home, row(40)]), "A newly appeared target below Home blocks dispatch")
        check(belowAll(99, 42, [upper, home, row(40, layer: 3)]), "A different window level does not change normal-window order")
        for slot in [PhraseSlot.nextTrackPhrase, .backPhrase, .forwardPhrase] {
            let config = PhraseConfiguration(rows: [slot: [slot.defaultText]])
            let pattern = PhrasePattern(slot: slot, text: slot.defaultText, similar: true,
                dictionaries: PhraseDictionaries(savedByTrigger: [:], active: config))
            for text in [slot.defaultText] + slot.stockSpellings(for: slot.defaultText) {
                var detector = StandaloneWake(); detector.audio(level: 0.2, seconds: 0.1); detector.update(text, at: 1)
                check(detector.poll(at: 1, phrase: pattern.text, similar: true, rejectNegated: true, patterns: [pattern], directOnly: true), "Shipped navigation/media form: " + text)
                check(!detector.poll(at: 2, phrase: pattern.text, similar: true, rejectNegated: true, patterns: [pattern], directOnly: true), "One admitted occurrence")
            }
            // LITERAL POLICY (Ethan, 6 December 2026): formerly NEXT-N1/BACK-N1/FWD-N1. — Claude Opus 5.5
            for text in ["Don't " + slot.defaultText, "I said " + slot.defaultText, "The command " + slot.defaultText, slot.defaultText + " tomorrow"] {
                var detector = StandaloneWake(); detector.audio(level: 0.2, seconds: 0.1); detector.update(text, at: 1)
                check(detector.poll(at: 1, phrase: pattern.text, similar: true, rejectNegated: true, patterns: [pattern], directOnly: true), "LITERAL: mention, negation or a plan no longer refuses: " + text)
            }
        }
        let navConfig = PhraseConfiguration(rows: [.backPhrase: ["Go back"], .forwardPhrase: ["Go forward"]])
        let navDictionary = PhraseDictionaries(savedByTrigger: [:], active: navConfig)
        let navPatterns = [PhraseSlot.backPhrase, .forwardPhrase].map {
            PhrasePattern(slot: $0, text: $0.defaultText, similar: true, dictionaries: navDictionary)
        }
        // The incident archive contained “um forward”. A hesitation may lead a direct
        // navigation request, but cannot erase a preceding quotation or negation. — GPT-6.1 Sol
        for pattern in navPatterns {
            func heard(_ text: String, gapBeforeHesitation: Bool = false, gapAfterHesitation: Bool = false) -> Bool {
                let words = PhraseMatcher.words(text)
                let hesitation = words.firstIndex(of: "um")
                let split = gapBeforeHesitation ? hesitation : gapAfterHesitation ? hesitation.map { $0 + 1 } : nil
                let timings = words.enumerated().map { index, word in
                    let start = Double(index) * 0.1 + (split.map { index >= $0 ? 1.0 : 0.0 } ?? 0)
                    return (word: word, start: start, end: start + 0.08)
                }
                var detector = StandaloneWake()
                detector.audio(level: 0.2, seconds: 0.1)
                detector.update(text, at: 3, timings: timings)
                let result = detector.poll(at: 3, phrase: pattern.text, similar: true,
                    rejectNegated: true, patterns: [pattern], directOnly: true)
                check(!detector.poll(at: 4, phrase: pattern.text, similar: true,
                    rejectNegated: true, patterns: [pattern], directOnly: true), "A hesitation never replays navigation")
                return result
            }
            for prefix in ["um ", "uh ", "erm ", "er ", "please um ", "okay uh "] {
                check(heard(prefix + pattern.text), "Direct navigation accepts a leading hesitation: " + prefix)
            }
            for text in ["I said um " + pattern.text, "Don't um " + pattern.text,
                         "do not um " + pattern.text, "the command um " + pattern.text,
                         "when I say um " + pattern.text, "um " + pattern.text + " home you can continue",
                         "um " + pattern.text + " tomorrow"] {
                check(heard(text), "LITERAL: navigation counts in any sentence: " + text)
                check(heard(text, gapBeforeHesitation: true), "LITERAL: with a timed gap before the hesitation: " + text)
                check(heard(text, gapAfterHesitation: true), "LITERAL: with a gap after the hesitation: " + text)
            }
            check(heard("um " + pattern.text, gapBeforeHesitation: true), "The real hesitation has no post-keyword wait")
            check(heard("um " + pattern.text, gapAfterHesitation: true), "A direct hesitation can include a real speech gap")
        }
        for text in ["Back", "Forward", "Forth", "Navigate back", "Navigate forward"] {
            for pattern in navPatterns {
                var detector = StandaloneWake(); detector.audio(level: 0.2, seconds: 0.1); detector.update(text, at: 1)
                check(!detector.poll(at: 1, phrase: pattern.text, similar: true, rejectNegated: true,
                      patterns: [pattern], directOnly: true), "Stock navigation requires its complete go phrase: " + text)
            }
        }
        for (text, index) in [("Go back home you can continue", 0), ("Go forward with the plan", 1)] {
            var detector = StandaloneWake(); detector.audio(level: 0.2, seconds: 0.1); detector.update(text, at: 1)
            check(detector.poll(at: 1, phrase: navPatterns[index].text, similar: true, rejectNegated: true,
                  patterns: [navPatterns[index]], directOnly: true), "LITERAL: following words no longer refuse: " + text)
        }
        let migrationSuite = "HChatNavigationMigration-" + UUID().uuidString
        let navigationDefaults = UserDefaults(suiteName: migrationSuite)!
        defer { navigationDefaults.removePersistentDomain(forName: migrationSuite) }
        navigationDefaults.set("Back", forKey: "backPhrase"); navigationDefaults.set("Forward", forKey: "forwardPhrase")
        navigationDefaults.set(["backPhrase": ["Navigate back", "Return to previous"], "forwardPhrase": ["Forth", "Custom onward"], "futurePhrase": ["Keep"]], forKey: PhraseList.defaultsKey)
        navigationDefaults.set(["forwardPhrase": ["Go forward", "Forth", "Go forth", "Navigate forward", "Go onward"], "futurePhrase": ["Keep spelling"]], forKey: "phraseDictionaries")
        navigationDefaults.set(false, forKey: "commandRepeat.backPhrase")
        navigationDefaults.set("off", forKey: "commandSound.backPhrase")
        PhraseList.seedDefaults(in: navigationDefaults)
        check(PhraseSlot.backPhrase.savedValue(in: navigationDefaults) == "Go back" && PhraseSlot.forwardPhrase.savedValue(in: navigationDefaults) == "Go forward", "Installed factory phrases migrate to go forms")
        let navigationRows = PhraseList.decode(navigationDefaults.object(forKey: PhraseList.defaultsKey))
        check(navigationRows[.backPhrase] == ["Return to previous"] && navigationRows[.forwardPhrase] == ["Custom onward"], "Remove only retired factory alternatives, preserving custom row order")
        check((navigationDefaults.dictionary(forKey: "phraseDictionaries")?["forwardPhrase"] as? [String]) == ["Go forward", "Go forth", "Go onward"], "Drop bare factory spellings, retain the requested forth spelling and custom entries")
        check(navigationDefaults.string(forKey: "commandSound.backPhrase") == "off" && !navigationDefaults.bool(forKey: "commandRepeat.backPhrase"), "Sound and repeat settings remain unchanged")
        check((navigationDefaults.dictionary(forKey: PhraseList.defaultsKey)?["futurePhrase"] as? [String]) == ["Keep"] && (navigationDefaults.dictionary(forKey: "phraseDictionaries")?["futurePhrase"] as? [String]) == ["Keep spelling"], "Unknown future settings survive")
        navigationDefaults.set("History previous", forKey: "backPhrase")
        PhraseList.seedDefaults(in: navigationDefaults)
        check(navigationDefaults.string(forKey: "backPhrase") == "History previous", "No repeated migration overrides an edited primary")
        navigationDefaults.removePersistentDomain(forName: migrationSuite)
        navigationDefaults.set("Custom previous", forKey: "backPhrase")
        navigationDefaults.set("Custom next", forKey: "forwardPhrase")
        PhraseList.seedDefaults(in: navigationDefaults)
        check(navigationDefaults.string(forKey: "backPhrase") == "Custom previous" && navigationDefaults.string(forKey: "forwardPhrase") == "Custom next", "An existing custom primary is preserved on upgrade")
        navigationDefaults.removePersistentDomain(forName: migrationSuite)
        navigationDefaults.set("Go back", forKey: "zoomInPhrase")
        PhraseList.seedDefaults(in: navigationDefaults)
        check(navigationDefaults.string(forKey: "zoomInPhrase") == "Go back" && navigationDefaults.string(forKey: "backPhrase") == "", "An existing exact owner wins; migration never restores bare Back on collision")
        var sharedNavigation = CommandPhraseDetectors<HistoryNavigation.Direction>()
        sharedNavigation.audio(level: 0.2, seconds: 0.1)
        sharedNavigation.update("um Go back. uh Go forward", at: 1)
        let sharedPatterns = Dictionary(uniqueKeysWithValues: HistoryNavigation.Direction.allCases.map { direction in
            (direction, [navPatterns[direction == .back ? 0 : 1]])
        })
        check(sharedNavigation.poll(at: 1, aliases: sharedPatterns, directOnly: true).map(\.command) == [.back, .forward],
              "The normal shared command path accepts both directions in spoken order")
        check(sharedNavigation.poll(at: 2, aliases: sharedPatterns, directOnly: true).isEmpty,
              "The shared occurrence owner never repeats the same navigation")
        // The observed text prefix is real; frame splits and times below are synthetic.
        // Exercise admission, not merely highlighting or the native sender. — GPT-6.1 Sol
        for timed in [false, true] {
            for together in [false, true] {
                var detector = CommandPhraseDetectors<HistoryNavigation.Direction>()
                detector.audio(level: 0.2, seconds: 0.1)
                let frames = together ? ["Go back, go forth, go forward."] : ["Go back,", "Go back, go forth,", "Go back, go forth, go forward."]
                var commands: [HistoryNavigation.Direction] = []
                for (index, frame) in frames.enumerated() {
                    let spans = timed ? PhraseMatcher.words(frame).enumerated().map { (word: $0.element, start: Double($0.offset) * 0.1, end: Double($0.offset) * 0.1 + 0.08) } : nil
                    detector.update(frame, at: Double(index + 1), timings: spans)
                    commands += detector.poll(at: Double(index + 1), aliases: sharedPatterns, directOnly: true).map(\.command)
                    check(detector.poll(at: Double(index + 1), aliases: sharedPatterns, directOnly: true).isEmpty, "One ASR revision never runs twice")
                }
                check(commands == [.back, .forward, .forward], "Comma-separated Go requests each run once, streamed or coalesced, with or without word spans")
            }
        }
        for text in ["I said go back, go forward", "don't go back, go forward", "please don't go back, go forth", "go back with the plan, go forward"] {
            var detector = CommandPhraseDetectors<HistoryNavigation.Direction>(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(text, at: 1)
            check(detector.poll(at: 1, aliases: sharedPatterns, directOnly: true).map(\.command) == [.back, .forward],
                  "LITERAL: both navigation phrases count in quoted, negated or qualified speech: \(text)")
        }
        for text in ["I said go back go forward", "I said um go back uh go forward", "the command um go back go forward"] {
            let words = PhraseMatcher.words(text), firstGo = PhraseMatcher.words(text).firstIndex(of: "go")!
            let spans = words.enumerated().map { (word: $0.element, start: Double($0.offset) * 0.1 + ($0.offset >= firstGo ? 1 : 0), end: Double($0.offset) * 0.1 + 0.08 + ($0.offset >= firstGo ? 1 : 0)) }
            var detector = CommandPhraseDetectors<HistoryNavigation.Direction>(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(text, at: 1, timings: spans)
            check(detector.poll(at: 1, aliases: sharedPatterns, directOnly: true).map(\.command) == [.back, .forward],
                  "LITERAL: both occurrences count in spoken order across a gap: \(text)")
        }
        for text in ["um go back uh go forward", "uh that looks right go forward", "I said um go forward", "don't uh go forward"] {
            let words = PhraseMatcher.words(text)
            let finalGo = words.lastIndex(of: "go")!
            let spans = words.enumerated().map { (word: $0.element, start: Double($0.offset) * 0.1 + ($0.offset >= finalGo ? 1 : 0), end: Double($0.offset) * 0.1 + 0.08 + ($0.offset >= finalGo ? 1 : 0)) }
            var detector = CommandPhraseDetectors<HistoryNavigation.Direction>(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(text, at: 1, timings: spans)
            let got = detector.poll(at: 1, aliases: sharedPatterns, directOnly: true).map(\.command)
            check(got.contains(.forward), "LITERAL: forward counts after a hesitation, quotation or negation: \(text)")
        }
        let sequenceSlots: [PhraseSlot] = [.nextTrackPhrase, .showVoicePhrase, .showTranscriptionPhrase, .pauseMusicPhrase, .playMusicPhrase, .zoomInPhrase, .zoomOutPhrase, .rewindVideoPhrase, .callDotPhrase, .hangUpDotPhrase]
        let sequencePatterns = sequenceSlots.map { PhrasePattern(slot: $0, text: $0.defaultText, similar: false, dictionaries: .init()) } + navPatterns
        let customSequence: [PhraseSlot: [PhrasePattern]] = [
            .nextTrackPhrase: [.init(slot: .nextTrackPhrase, text: "Say next", similar: false, dictionaries: .init())],
            .forwardPhrase: [navPatterns[1]]]
        for text in ["Say next, um go forward", "Say next, go forward", "I said um go forward"] {
            var detector = CommandPhraseDetectors<PhraseSlot>(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(text, at: 1)
            let expected: [PhraseSlot] = text.hasPrefix("I") ? [.forwardPhrase] : [.nextTrackPhrase, .forwardPhrase]
            check(detector.poll(at: 1, aliases: customSequence, directOnly: true).map(\.command) == expected,
                  "LITERAL: a custom phrase and a quoted navigation phrase each count where spoken")
        }
        for slot in sequenceSlots {
            let pattern = sequencePatterns.first { $0.text == slot.defaultText }!
            let prefix = slot == .rewindVideoPhrase ? "Rewind video twenty seconds" : slot.defaultText
            let text = "Go back, " + prefix + ", go forward."
            let sequence = DirectCommandSequence(text: text, patterns: sequencePatterns)
            var detector = StandaloneWake(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(text, at: 1, commandSequence: sequence)
            check(detector.poll(at: 1, phrase: pattern.text, similar: false, rejectNegated: true, patterns: [pattern], directOnly: true, collectOccurrences: true, utteranceEnded: true), "A complete preceding command permits the next family: \(slot.rawValue)")
            var navigation = CommandPhraseDetectors<HistoryNavigation.Direction>(); navigation.audio(level: 0.2, seconds: 0.1)
            navigation.update(text, at: 1, commandSequence: sequence)
            check(navigation.poll(at: 1, aliases: sharedPatterns, directOnly: true).map(\.command) == [.back, .forward], "A complete different command separates later history navigation")
        }
        for slot in [PhraseSlot.nextTrackPhrase, .showVoicePhrase, .showTranscriptionPhrase, .pauseMusicPhrase, .playMusicPhrase] {
            let pattern = PhrasePattern(slot: slot, text: slot.defaultText, similar: true, dictionaries: .init())
            var detector = StandaloneWake(); detector.audio(level: 0.2, seconds: 0.1)
            detector.update(pattern.text + ", " + pattern.text + ".", at: 1)
            check(detector.poll(at: 1, phrase: pattern.text, similar: true, rejectNegated: true, patterns: [pattern], directOnly: true, collectOccurrences: true) && detector.occurrences.count == 2, "Coalesced singleton callers must use both collected occurrences")
            check(!detector.poll(at: 2, phrase: pattern.text, similar: true, rejectNegated: true, patterns: [pattern], directOnly: true, collectOccurrences: true), "No replay on a repeated poll")
        }
        var otherCommand = StandaloneWake()
        otherCommand.audio(level: 0.2, seconds: 0.1); otherCommand.update("um Next track", at: 1)
        let nextPattern = PhrasePattern(slot: .nextTrackPhrase, text: "Next track", similar: true, dictionaries: .init())
        // The 4 December music report intentionally extends the same protected opener
        // to complete playback controls; no native event is posted here. — GPT-6.1 Sol
        check(otherCommand.poll(at: 1, phrase: nextPattern.text, similar: true, rejectNegated: true,
              patterns: [nextPattern], directOnly: true), "A direct hesitation reaches Next track too")
        var speaker = SpeakerOutputSettings(); speaker.destinations = [.init(names: "Kitchen", output: "Fixture")]
        check(speaker.conflictingPhrase(with: navPatterns) == nil, "Back cannot disable existing Switch back speaker routes")
        for prefix in ["Go back", "Please go back", "Go forward"] {
            speaker.prefixes = prefix
            check(speaker.conflictingPhrase(with: navPatterns) != nil, "A genuine navigation prefix remains a conflict")
        }
        let suite = "HChatHeadsetDefault-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let fresh = SpeakerOutputSettings()
        check(fresh.addingHeadsetDefault(in: defaults, avoiding: []) == nil && defaults.data(forKey: SpeakerOutputSettings.defaultsKey) == nil,
              "A fresh profile never saves a personal JLab destination")
        check(!defaults.bool(forKey: "speakerHeadsetDefault20261128"), "A missing mapping does not consume its alias upgrade")
        var configured = fresh
        configured.destinations = [.init(names: "Desk headset", output: "JLab GO Work Pop")]
        let seeded = configured.addingHeadsetDefault(in: defaults, avoiding: [])!
        check(seeded.receiptTarget("headset") == "jlab go work pop" && seeded.receiptTarget("headphones") == "jlab go work pop", "Headset aliases upgrade the configured JLab destination")
        var deleted = seeded; deleted.destinations = []
        check(deleted.addingHeadsetDefault(in: defaults, avoiding: []) == nil, "A later deletion stays effective")
        defaults.removePersistentDomain(forName: suite)
        var custom = SpeakerOutputSettings(); custom.destinations = [.init(names: "Headset", output: "User’s other headset")]
        let merged = custom.addingHeadsetDefault(in: defaults, avoiding: []) ?? custom
        check(merged.receiptTarget("Headset") == "user’s other headset" && merged == custom,
              "Another user's headset remains exact without an extra JLab row")
        print("Passed \(checks) native navigation, Next Track and shipped-default checks; no event posted")
    }
}

// Exercise Codex width planning, exact ownership and uncertain native writes with inert senders.
// No live app, Accessibility control, display change or window resize is performed. — GPT-6.1 Sol
import Foundation
import CoreGraphics

@main struct CodexWindowWidthTests {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ label: String) {
        checks += 1; if !value() { fatalError(label) }
    }
    static func target(frame: CGRect = CGRect(x: 1453, y: 149, width: 1987, height: 1183),
                       usable: CGRect = CGRect(x: 0, y: 30, width: 3440, height: 1410),
                       pid: Int32 = 7, window: UInt32 = 8, input: [UInt32] = [0]) -> CodexWindowWidth.Target {
        .init(pid: pid, window: window, display: "fixture-display", usable: usable, frame: frame, interaction: input)
    }
    static func main() {
        let displayID = "7294E0B1-6F88-4D73-A458-2F19B1798130"
        let absolute = CodexWindowWidth.FrameCommand(arguments: ["1542", "76", "1875", "1229", displayID])
        check(absolute?.frame == CGRect(x: 1542, y: 76, width: 1875, height: 1229)
            && absolute?.display == displayID, "Standard preset retains position, width, height and exact display")
        for arguments in [["0", "0", "100", "200"], ["0", "0", "0", "200", displayID],
                          ["0", "0", "100", "-1", displayID], ["nan", "0", "100", "200", displayID],
                          ["0", "0", "100", "200", "unknown"]] {
            check(CodexWindowWidth.FrameCommand(arguments: arguments) == nil, "Malformed standard preset refuses before a window read")
        }
        do {
            var observed = target(), writes: [String] = []
            let plan = CGRect(x: 1300, y: 120, width: 1700, height: 1000)
            let standard = CodexWindowWidth(environment: .init(read: { observed }, resize: { size in
                writes.append("size"); observed = target(frame: CGRect(origin: observed.frame.origin, size: size)); return true
            }, position: { point in
                writes.append("position"); observed = target(frame: CGRect(origin: point, size: observed.frame.size)); return true
            }))
            check(standard.perform(frame: plan) == .confirmed && observed.frame == plan,
                  "Standard restores both dimensions and position through the existing guarded controller")
            check(writes == ["size", "position"], "Each native setter runs once")
            check(standard.perform(frame: plan) == .unchanged && writes.count == 2,
                  "Repeated standard at the saved frame is a verified no-op")
            check(standard.perform(frame: CGRect(x: 3500, y: 120, width: 1700, height: 1000)) == .unavailable
                  && writes.count == 2, "A saved frame outside the bound display never moves another window")
        }
        check(CodexWindowWidth.PhysicalInput(buttonsDown: [false, false], modifiers: [[], .maskAlphaShift]).isClear,
              "No held input and persistent Caps Lock permit the operation")
        for index in 0..<6 {
            var buttons = Array(repeating: false, count: 6); buttons[index] = true
            check(!CodexWindowWidth.PhysicalInput(buttonsDown: buttons, modifiers: [[], []]).isClear,
                  "Every physical/session button level vetoes before counters advance")
        }
        for flag: CGEventFlags in [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn] {
            for state in 0..<2 {
                var flags: [CGEventFlags] = [[], []]; flags[state] = flag
                check(!CodexWindowWidth.PhysicalInput(buttonsDown: [false], modifiers: flags).isClear,
                      "Held modifiers veto in either native state")
            }
        }
        let before = target(), half = CodexWindowWidth.frame(fraction: 0.5, target: before)!
        check(half == CGRect(x: 1720, y: 149, width: 1720, height: 1183), "Half uses usable width and preserves vertical frame")
        check(CodexWindowWidth.frame(fraction: 1987.0 / 3440, target: before) == before.frame, "Captured Wide retains the exact observed 1987-point width")
        let left = target(frame: CGRect(x: -1700, y: 660, width: 1000, height: 700), usable: CGRect(x: -1728, y: 644, width: 1728, height: 1085))
        check(CodexWindowWidth.frame(fraction: 0.5, target: left) == CGRect(x: -864, y: 660, width: 864, height: 700), "Negative display coordinates retain the usable right edge")
        for fraction in [0, -0.1, 1.1, .infinity, .nan] {
            check(CodexWindowWidth.frame(fraction: fraction, target: before) == nil, "Invalid fraction refuses")
        }
        check(CodexWindowWidth.frame(fraction: 0.5, target: target(frame: CGRect(x: 0, y: 0, width: 1000, height: 1100))) == CGRect(x: 1720, y: 30, width: 1720, height: 1100), "Vertical position is fitted only when the original top cannot fit")
        check(CodexWindowWidth.frame(fraction: 0.5, target: target(frame: CGRect(x: 4000, y: 200, width: 1200, height: 900))) == CGRect(x: 1720, y: 200, width: 1720, height: 900), "A verified Codex window can reach the saved display from another monitor")
        check(CodexWindowWidth.frame(fraction: 0.5, target: target(frame: CGRect(x: 4000, y: -900, width: 1200, height: 1700))) == CGRect(x: 1720, y: 30, width: 1720, height: 1410), "A taller source window fits the target usable area")
        check(CodexWindowWidth.frame(fraction: 0.5, target: target(usable: .zero)) == nil, "Missing usable display refuses")

        // The actual native attempt accepted 1987 but stopped at the available 1722
        // points to the right of x1718. Model that constraint without moving a live app. — GPT-6.1 Sol
        var constrained = target(frame: CGRect(x: 1718, y: 169, width: 1709, height: 1176))
        let constrainedPlan = CodexWindowWidth.frame(fraction: 1987.0 / 3440, target: constrained)!
        var constraintWrites: [String] = [], constraintClock = 0.0
        let nativeConstraint = CodexWindowWidth(environment: .init(read: { constrained }, resize: { size in
            constraintWrites.append("resize")
            let fitted = CGSize(width: min(size.width, constrained.usable.maxX - constrained.frame.minX), height: size.height)
            constrained = target(frame: CGRect(origin: constrained.frame.origin, size: fitted))
            return true
        }, position: { point in
            constraintWrites.append("position")
            constrained = target(frame: CGRect(origin: point, size: constrained.frame.size))
            return true
        }, now: { constraintClock }, pause: { constraintClock += $0 }))
        check(nativeConstraint.perform(fraction: 1987.0 / 3440) == .confirmed && constrained.frame == constrainedPlan,
              "A growing window is anchored before native sizing can cap it at the screen edge")
        check(constraintWrites == ["position", "resize"], "Growing uses exactly one position then one size write")

        let growing = target(frame: CGRect(x: 1718, y: 169, width: 1709, height: 1176))
        // Reproduce continuation-004: the move settles and counters stay equal,
        // but the physical button goes down at the final read before sizing.
        var clickFrame = growing, clickDown = false, clickReads = 0, clickMoves = 0, clickSizes = 0
        let clickBeforeSize = CodexWindowWidth(environment: .init(read: {
            clickReads += 1
            if clickReads == 4 { clickDown = true }
            return clickFrame
        }, resize: { _ in clickSizes += 1; return true }, position: { point in
            clickMoves += 1; clickFrame = target(frame: CGRect(origin: point, size: clickFrame.frame.size)); return true
        }, permitted: { !clickDown }))
        check(clickBeforeSize.perform(fraction: 1987.0 / 3440) == .unconfirmed && clickMoves == 1 && clickSizes == 0,
              "Physical button-down after the last read vetoes size despite unchanged event counters")
        var positionClock = 0.0, growSizes = 0, growPositions = 0
        let neverPositioned = CodexWindowWidth(environment: .init(read: { growing }, resize: { _ in growSizes += 1; return true },
            position: { _ in growPositions += 1; return true }, now: { positionClock }, pause: { positionClock += $0 }))
        check(neverPositioned.perform(fraction: 1987.0 / 3440) == .unconfirmed && growPositions == 1 && growSizes == 0 && positionClock <= 2.02,
              "Unsettled pre-position never grows or repeats the write")
        for changed in [target(pid: 9), target(window: 9), target(input: [1])] {
            var frame = growing, sizeWrites = 0, positionWrites = 0
            let takenOver = CodexWindowWidth(environment: .init(read: { frame }, resize: { _ in sizeWrites += 1; return true },
                position: { _ in positionWrites += 1; frame = changed; return true }))
            check(takenOver.perform(fraction: 1987.0 / 3440) == .unconfirmed && positionWrites == 1 && sizeWrites == 0,
                  "Takeover after pre-position prevents resize")
        }
        var refitted = growing, refitSizes = 0, refitPositions = 0
        let nativeRefitsAfterGrowth = CodexWindowWidth(environment: .init(read: { refitted }, resize: { size in
            refitSizes += 1
            refitted = target(frame: CGRect(x: refitted.frame.minX + 3, y: refitted.frame.minY, width: size.width, height: size.height))
            return true
        }, position: { point in
            refitPositions += 1; refitted = target(frame: CGRect(origin: point, size: refitted.frame.size)); return true
        }))
        check(nativeRefitsAfterGrowth.perform(fraction: 1987.0 / 3440) == .unconfirmed && refitSizes == 1 && refitPositions == 1,
              "A refit after growing cannot cause a second position write")

        var current = before, sizes = 0, positions = 0
        func controller() -> CodexWindowWidth {
            .init(environment: .init(read: { current }, resize: { size in
                sizes += 1; current = target(frame: CGRect(origin: current.frame.origin, size: size)); return true
            }, position: { point in
                positions += 1; current = target(frame: CGRect(origin: point, size: current.frame.size)); return true
            }))
        }
        check(controller().perform(fraction: 0.5) == .confirmed && sizes == 1 && positions == 1, "One size and one position write confirm exact Half")
        check(current.frame == half, "Final frame equals the requested plan")
        check(controller().perform(fraction: 0.5) == .unchanged && sizes == 1 && positions == 1, "Already-target never writes again")

        // A native move can refit the old half-width before the requested absolute
        // grow. Match the reported partial frame without touching a live window.
        // Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        let halfBeforeGrow = CGRect(x: 1720, y: 253, width: 1720, height: 1097)
        var moveRefitFrame = target(frame: halfBeforeGrow), moveRefitSizes = 0, moveRefitMoves = 0, moveRefitClock = 0.0
        let growAfterRefit = CodexWindowWidth(environment: .init(read: { moveRefitFrame }, resize: { size in
            moveRefitSizes += 1; moveRefitFrame = target(frame: CGRect(origin: moveRefitFrame.frame.origin, size: size)); return true
        }, position: { point in
            moveRefitMoves += 1; moveRefitFrame = target(frame: CGRect(origin: point, size: CGSize(width: 1710, height: 1097))); return true
        }, now: { moveRefitClock }, pause: { moveRefitClock += $0 }))
        check(growAfterRefit.perform(fraction: 1987.0 / 3440) == .confirmed && moveRefitMoves == 1 && moveRefitSizes == 1
              && moveRefitFrame.frame == CGRect(x: 1453, y: 253, width: 1987, height: 1097),
              "Native move refitting the old width still reaches ONE absolute grow and the exact right edge")

        // Native setters can accept once before AX publishes the updated bounds.
        // Exercise that sequence through the actual controller, never a live window. — GPT-6.1 Sol
        var delayed = before, requestedSize: CGSize?, delayedReads = 0, delayedSizes = 0, delayedPositions = 0
        let asynchronousBounds = CodexWindowWidth(environment: .init(read: {
            delayedReads += 1
            if delayedReads >= 4, let requestedSize {
                var origin = delayed.frame.origin
                if delayedReads == 5 { origin.x -= 13 } // Native resizing may also refit the origin.
                delayed = target(frame: CGRect(origin: origin, size: requestedSize))
            }
            return delayed
        }, resize: { value in delayedSizes += 1; requestedSize = value; return true },
        position: { value in delayedPositions += 1; delayed = target(frame: CGRect(origin: value, size: delayed.frame.size)); return true }))
        check(asynchronousBounds.perform(fraction: 0.5) == .confirmed && delayed.frame == half && delayedSizes == 1 && delayedPositions == 1,
              "Accepted size settles before the single right-edge position write")
        // A temporary AX cannot-complete sample after one accepted size must not
        // strand Half at its old x. No live native controls are exercised. — GPT-6.1 Sol
        for unreadableAt in [3, 4] {
            var transientFrame = before, transientReads = 0, transientSizes = 0, transientPositions = 0, transientClock = 0.0
            let temporaryAX = CodexWindowWidth(environment: .init(read: {
                transientReads += 1
                return transientReads == unreadableAt ? nil : transientFrame
            }, resize: { size in
                transientSizes += 1; transientFrame = target(frame: CGRect(origin: transientFrame.frame.origin, size: size)); return true
            }, position: { point in
                transientPositions += 1; transientFrame = target(frame: CGRect(origin: point, size: transientFrame.frame.size)); return true
            }, now: { transientClock }, pause: { transientClock += $0 }, readTemporarilyUnavailable: { transientReads == unreadableAt }))
            check(temporaryAX.perform(fraction: 0.5) == .confirmed && transientFrame.frame == half && transientSizes == 1 && transientPositions == 1,
                  "Temporary unreadable AX sample stays within the original settle boundary and still positions Half once")
        }
        var unreadableReads = 0, unreadableSizes = 0, unreadablePositions = 0, unreadableClock = 0.0
        let alwaysUnreadable = CodexWindowWidth(environment: .init(read: {
            unreadableReads += 1; return unreadableReads <= 2 ? before : nil
        }, resize: { _ in unreadableSizes += 1; return true }, position: { _ in unreadablePositions += 1; return true },
        now: { unreadableClock }, pause: { unreadableClock += $0 }, readTemporarilyUnavailable: { true }))
        check(alwaysUnreadable.perform(fraction: 0.5) == .unconfirmed && unreadableSizes == 1 && unreadablePositions == 0 && unreadableClock <= 2.02,
              "AX unavailable throughout the original bound never causes a blind move or another size write")
        var unknownReads = 0, unknownPositions = 0, unknownClock = 0.0
        let unknownRead = CodexWindowWidth(environment: .init(read: {
            unknownReads += 1; return unknownReads <= 2 ? before : nil
        }, resize: { _ in true }, position: { _ in unknownPositions += 1; return true },
        now: { unknownClock }, pause: { unknownClock += $0 }))
        check(unknownRead.perform(fraction: 0.5) == .unconfirmed && unknownPositions == 0 && unknownClock == 0,
              "Unclassified missing reads retain the immediate refusal")
        var budgetClock = 0.0, budgetReads = 0, budgetPositions = 0, publishedSize = false
        let sharedBudget = CodexWindowWidth(environment: .init(read: {
            budgetReads += 1
            if budgetReads <= 2 || budgetClock < 1.98 { return before }
            if !publishedSize { publishedSize = true; return target(frame: CGRect(origin: before.frame.origin, size: half.size)) }
            return nil
        }, resize: { _ in true }, position: { _ in budgetPositions += 1; return true },
        now: { budgetClock }, pause: { budgetClock += $0 }, readTemporarilyUnavailable: { true }))
        check(sharedBudget.perform(fraction: 0.5) == .unconfirmed && budgetPositions == 0 && budgetClock <= 2.02,
              "The fresh pre-position read shares the original budget rather than starting another two seconds")
        var lateReadCount = 0, lateReadClock = 0.0, latePositions = 0
        let slowPositiveRead = CodexWindowWidth(environment: .init(read: {
            lateReadCount += 1
            if lateReadCount <= 2 { return before }
            lateReadClock = max(lateReadClock, 3)
            return target(frame: CGRect(origin: before.frame.origin, size: half.size))
        }, resize: { _ in true }, position: { _ in latePositions += 1; return true },
        now: { lateReadClock }, pause: { lateReadClock += $0 }))
        check(slowPositiveRead.perform(fraction: 0.5) == .unconfirmed && latePositions == 0,
              "A native read returning after the original deadline cannot authorize a late position write")
        for replacement in [target(pid: 9), target(window: 9), target(input: [1])] {
            var reads = 0, sizes = 0, positions = 0, clock = 0.0
            let takeoverAfterUnreadable = CodexWindowWidth(environment: .init(read: {
                reads += 1; return reads <= 2 ? before : (reads == 3 ? nil : replacement)
            }, resize: { _ in sizes += 1; return true }, position: { _ in positions += 1; return true },
            now: { clock }, pause: { clock += $0 }, readTemporarilyUnavailable: { true }))
            check(takeoverAfterUnreadable.perform(fraction: 0.5) == .unconfirmed && sizes == 1 && positions == 0 && clock < 0.1,
                  "Positive owner/input change after unreadable AX still stops immediately")
        }
        var clock = 0.0, pendingWrites = 0, pendingPositions = 0
        let neverSettled = CodexWindowWidth(environment: .init(read: { before }, resize: { _ in pendingWrites += 1; return true },
            position: { _ in pendingPositions += 1; return true }, now: { clock }, pause: { clock += $0 }))
        check(neverSettled.perform(fraction: 0.5) == .unconfirmed && pendingWrites == 1 && pendingPositions == 0 && clock <= 2.02,
              "Missing size readback is bounded, never followed by a position or a second size write")
        for replacement in [target(pid: 9), target(window: 9), target(input: [1])] {
            var reads = 0, writes = 0, positions = 0, time = 0.0
            let controller = CodexWindowWidth(environment: .init(read: {
                reads += 1; return reads < 4 ? before : replacement
            }, resize: { _ in writes += 1; return true }, position: { _ in positions += 1; return true },
            now: { time }, pause: { time += $0 }))
            check(controller.perform(fraction: 0.5) == .unconfirmed && writes == 1 && positions == 0 && time < 1,
                  "Takeover while size is settling stops immediately without another write")
        }

        for replacement in [target(pid: 9), target(window: 9), target(input: [1])] {
            var reads = 0, writes = 0
            let controller = CodexWindowWidth(environment: .init(read: {
                reads += 1; return reads == 1 ? before : replacement
            }, resize: { _ in writes += 1; return true }, position: { _ in writes += 1; return true }))
            check(controller.perform(fraction: 0.5) == .unavailable && writes == 0, "Owner or physical input change before dispatch prevents every write")
        }
        for replacement in [target(frame: half, pid: 9), target(frame: half, window: 9), target(frame: half, input: [1])] {
            var reads = 0, writes = 0
            let controller = CodexWindowWidth(environment: .init(read: {
                reads += 1; return reads <= 2 ? before : replacement
            }, resize: { _ in writes += 1; return true }, position: { _ in writes += 1; return true }))
            check(controller.perform(fraction: 0.5) == .unconfirmed && writes == 1, "Takeover after size prevents position and any retry")
        }
        var writes = 0
        let refused = CodexWindowWidth(environment: .init(read: { before }, resize: { _ in writes += 1; return false }, position: { _ in writes += 1; return true }))
        check(refused.perform(fraction: 0.5) == .unconfirmed && writes == 1, "Rejected size never posts a position or retry")
        let forbidden = CodexWindowWidth(environment: .init(read: { fatalError("read without permission") }, resize: { _ in fatalError("resize without permission") }, position: { _ in fatalError("position without permission") }, permitted: { false }))
        check(forbidden.perform(fraction: 0.5) == .unavailable, "Unavailable desktop and permissions do no native work")
        let fresh = CodexWidthSettings()
        check(fresh.fraction(for: .half) == 0.5 && fresh.fraction(for: .wide) == nil && fresh.display.isEmpty, "Fresh profiles have Half, with no invented Wide size or personal display")
        let captured = CodexWidthSettings.capturing(before)!
        check(captured.display == before.display && captured.fraction(for: .wide) == 1987.0 / 3440, "Capture retains exact display and observed ratio")
        let suite = "width-fixture-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("untouched", forKey: "wakePhrase")
        captured.save(to: defaults)
        check(CodexWidthSettings.load(from: defaults) == captured && defaults.string(forKey: "wakePhrase") == "untouched", "Saved preset survives a new reader without replacing other settings")
        defaults.set(Data("{}".utf8), forKey: CodexWidthSettings.defaultsKey)
        check(CodexWidthSettings.load(from: defaults) == fresh, "Invalid saved record safely uses unconfigured defaults")
        check(CodexWidthSettings(display: "fixture", wideFraction: .infinity).fraction(for: .wide) == nil, "Invalid saved Wide never dispatches")

        let configuration = PhraseConfiguration(rows: Dictionary(uniqueKeysWithValues: PhraseSlot.allCases.map { ($0, [$0.defaultText]) }))
        check(configuration.issues.isEmpty, "New shipped defaults have no phrase-owner conflict")
        check(HomeCommand.containing(.codexWidthHalfPhrase) == nil && HomeCommand.containing(.codexWidePhrase) == nil,
              "Personal width commands do not ship as a built-in Home row")
        PhraseList.seedDefaults(in: defaults)
        let extra = PhraseList.decode(defaults.object(forKey: PhraseList.defaultsKey))
        check(extra[.codexWidePhrase] == nil, "Fresh users receive no personal Wide alias")
        let patterns = Dictionary(uniqueKeysWithValues: CodexWidthPreset.allCases.map { preset in
            (preset, (configuration.phrases(for: preset.slot) + (preset == .wide ? ["Codex width wide"] : [])).map { PhrasePattern(slot: preset.slot, text: $0, similar: false, dictionaries: .init()) })
        })
        func detected(_ text: String) -> [CodexWidthPreset] {
            var detector = CommandPhraseDetectors<CodexWidthPreset>()
            detector.audio(level: 0.2, seconds: 0.1, at: 0)
            detector.update(text, at: 1)
            return detector.poll(at: 1, aliases: patterns, directOnly: true, embeddedCommands: Set(CodexWidthPreset.allCases)).map(\.command)
        }
        check(detected("Codex width half") == [.half], "Stock Half matches with alternate spellings disabled")
        check(detected("Codex wide") == [.wide], "Stock Wide matches with alternate spellings disabled")
        check(detected("Codex width wide") == [.wide], "The longer Wide wording shares its original preset without alternate spellings")
        check(detected("Please Codex width half") == [.half], "Direct polite request")
        check(detected("That looks fine Codex wide") == [.wide], "A clear terminal command works inside ordinary speech")
        check(detected("That looks fine Codex wide and then keep working") == [.wide], "A command can be followed by the next clause")
        check(detected("That looks fine Codex width half") == [.half], "Both presets share embedded recognition")
        for (text, expected) in [("don't Codex wide", CodexWidthPreset.wide), ("do not Codex width half", .half),
                                 ("say Codex wide", .wide), ("add the phrase Codex width half", .half),
                                 ("the command Codex wide", .wide), ("Codex width half baked", .half),
                                 ("I said Codex wide", .wide), ("Codex wide thing", .wide),
                                 ("Codex wide later", .wide), ("If I say Codex wide and then keep working", .wide)] {
            check(detected(text) == [expected], "An explicitly supplied width phrase follows literal matching without re-registering a built-in: \(text)")
        }
        for text in ["Codex width", "Codex widely"] {
            check(detected(text).isEmpty, "Incomplete words or a substring do not form the supplied width phrase: \(text)")
        }
        var once = CommandPhraseDetectors<CodexWidthPreset>()
        once.audio(level: 0.2, seconds: 0.1, at: 0); once.update("Codex wide", at: 1)
        check(once.poll(at: 1, aliases: patterns, directOnly: true).count == 1 && once.poll(at: 2, aliases: patterns, directOnly: true).isEmpty, "Streaming re-poll dispatches only once")
        var now = 1.0
        let permission = SpokenDispatchPermission(expires: 2, clock: { now })
        current = before; sizes = 0; positions = 0
        let owned = CodexWindowWidth(environment: .init(read: { current }, resize: { size in
            sizes += 1; current = target(frame: CGRect(origin: current.frame.origin, size: size)); now = 3; return true
        }, position: { point in
            positions += 1; current = target(frame: CGRect(origin: point, size: current.frame.size)); return true
        }, permitted: { permission.permits() }, didDispatch: { permission.didDispatch() }))
        check(owned.perform(fraction: 0.5) == .confirmed && sizes == 1 && positions == 1, "The first real effect owns bounded completion past capture expiry")
        permission.invalidate()
        check(owned.perform(fraction: 0.5) == .unavailable && sizes == 1 && positions == 1, "Cancellation still prevents every later write")
        let tall = CodexWindowWidth.frame(fraction: 0.75, target: before, dimension: .height)!
        check(tall.height == (before.usable.height * 0.75).rounded() && tall.minX == before.frame.minX && tall.width == before.frame.width,
              "Tall uses three quarters of usable height and preserves horizontal geometry")
        let full = CodexWindowWidth.frame(fraction: 1, target: before, dimension: .height)!
        check(full.minY == before.usable.minY && full.height == before.usable.height && full.width == before.frame.width,
              "Full height excludes menu bar and Dock without changing width")
        current = before; sizes = 0; positions = 0
        let heightController = CodexWindowWidth(environment: .init(read: { current }, resize: { size in
            sizes += 1; current = target(frame: CGRect(origin: current.frame.origin, size: size)); return true
        }, position: { point in
            positions += 1; current = target(frame: CGRect(origin: point, size: current.frame.size)); return true
        }))
        check(heightController.perform(fraction: 1, dimension: .height) == .confirmed && current.frame == full,
              "Full height completes through the same guarded native write sequence")
        check(sizes == 1 && positions == 1, "Height uses one size and one position write")
        check(heightController.perform(fraction: 1, dimension: .height) == .unchanged && sizes == 1 && positions == 1,
              "Repeated full height does not write again")
        check(CodexWindowWidth.Command(arguments: ["height", "0.75"])?.dimension == .height,
              "Personal script arguments accept a valid height fraction")
        for invalid in [["height"], ["height", "0"], ["height", "1.1"], ["height", "nan"], ["height", "inf"],
                        ["depth", "0.5"], ["width", "0.5", "not-a-display"], ["width", "0.5", "", "extra"]] {
            check(CodexWindowWidth.Command(arguments: invalid) == nil, "Invalid utility arguments do not reach native writes")
        }
        // Native AX acknowledged the left move before the visible window completed it. A
        // resize at the intermediate x=1508 was capped to1932,55 short of1987. Model both
        // measured frame channels, not an arbitrary sleep or extra size write. — GPT-6.1 Sol
        for paintFinishes in [true, false] {
            let small = CGRect(x: 1718, y: 169, width: 1722, height: 1176)
            var ax = small, painted = small, clock = 0.0, moved = false, counts = (moves: 0, sizes: 0)
            let controller = CodexWindowWidth(environment: .init(read: {
                var value = target(frame: ax); value.paintedFrame = painted; return value
            }, resize: { size in
                counts.sizes += 1
                let width = min(size.width, 3440 - painted.minX)
                ax = CGRect(x: 3440 - width, y: ax.minY, width: width, height: size.height)
                painted = ax; return true
            }, position: { point in
                counts.moves += 1; ax = CGRect(origin: point, size: ax.size)
                painted = CGRect(x: 1508, y: ax.minY, width: ax.width, height: ax.height)
                moved = true; return true
            }, now: { clock }, pause: { seconds in
                clock += seconds
                if moved && paintFinishes && clock >= 0.3 { painted = ax }
            }))
            let result = controller.perform(fraction: 1987.0 / 3440)
            if paintFinishes {
                check(result == .confirmed && ax.width == 1987 && ax.maxX == 3440 && counts.moves == 1 && counts.sizes == 1,
                      "Wait for the same WindowServer move before growing; no repeated write")
            } else {
                check(result == .unconfirmed && counts.moves == 1 && counts.sizes == 0 && clock >= 2,
                      "An unpainted move stops at the existing bound without a resize or retry")
            }
        }
        var onlyAX = target(frame: CGRect(x: 1453, y: 169, width: 1987, height: 1176))
        onlyAX.paintedFrame = CGRect(x: 1508, y: 169, width: 1932, height: 1176)
        let unsettled = CodexWindowWidth(environment: .init(read: { onlyAX }, resize: { _ in fatalError("No write to an unsettled existing frame") },
            position: { _ in fatalError("No write to an unsettled existing frame") }))
        check(unsettled.perform(fraction: 1987.0 / 3440) == .unconfirmed,
              "An AX-only match never claims that the painted window is already correct")
        print("Codex window width: \(checks) checks passed")
    }
}

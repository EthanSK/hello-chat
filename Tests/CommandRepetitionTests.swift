// Repetition scheduling uses simulated completions, never desktop input or live Voice. — GPT-6.1 Sol
import Foundation

@main enum CommandRepetitionTests {
    @MainActor static func main() {
        for (text, expected) in [("five", 5), ("5", 5), ("five times", 5), ("twenty five times", 25),
                                 ("one hundred", 100), ("100 times", 100)] {
            guard case .value(let count, _) = CommandRepetition.count(in: text.components(separatedBy: " "), after: 0) else { fatalError(text) }
            precondition(count == expected)
        }
        for text in ["zero", "0", "minus five", "101", "five percent", "two point five", "five tomorrow"] {
            precondition(CommandRepetition.count(in: text.components(separatedBy: " "), after: 0) == .invalid, text)
        }
        for text in ["please", "for", "to", "on the screen"] {
            precondition(CommandRepetition.count(in: text.components(separatedBy: " "), after: 0) == .absent)
        }
        // Visible finding 6: claimDispatch is check() + didDispatch() under one lock. A refused
        // claim changes nothing; a claim retires only the capture-age deadline. — Claude Opus 5.5
        do {
            var now = 1.0
            let timely = SpokenDispatchPermission(expires: 2, clock: { now })
            do { try timely.claimDispatch() } catch { preconditionFailure("A timely first write is permitted") }
            now = 5
            precondition(timely.deadline == nil && timely.permits(), "The real first write retires the deadline")
            timely.invalidate()
            do { try timely.claimDispatch(); preconditionFailure("Cancellation still refuses after a write") } catch {}
            let expired = SpokenDispatchPermission(expires: 2, clock: { now })
            do { try expired.claimDispatch(); preconditionFailure("Expired") } catch {}
            precondition(expired.deadline == 2 && !expired.permits(), "A refused claim keeps the original deadline")
            now = 1
            let cancelled = SpokenDispatchPermission(expires: 2, clock: { now })
            cancelled.invalidate()
            do { try cancelled.claimDispatch(); preconditionFailure("Cancelled") } catch {}
            precondition(cancelled.deadline == 2 && cancelled.isCancelled, "A cancelled claim changes nothing")
        }
        let defaults = UserDefaults(suiteName: "RepetitionTests.\(UUID())")!
        precondition(CommandRepetition.enabled("future-command", defaults: defaults))
        CommandRepetition.setEnabled(false, command: "future-command", defaults: defaults)
        precondition(!CommandRepetition.enabled("future-command", defaults: defaults))

        for action in ["zoom", "app", "speakers", "video", "music", "wake", "end", "mute", "showVoice", "future-action"] {
            let engine = RepeatedCommands(); var calls = 0
            engine.update([action, "5", "times"], timings: nil)
            precondition(engine.begin(id: UUID(), range: 0..<1, repeats: true) { id in
                calls += 1; engine.finish(id, .submitted)
            } != nil)
            precondition(calls == 5)
            engine.update([action, "five", "times"], timings: nil); engine.poll()
            precondition(calls == 5, "Revision must not repeat a completed total")
        }
        let partial = RepeatedCommands(); var calls = 0
        partial.update(["zoom", "in"], timings: nil)
        let id = UUID()
        partial.begin(id: id, range: 0..<2, repeats: true) { id in calls += 1; partial.finish(id, .confirmed) }
        precondition(calls == 1)
        partial.update(["zoom", "in", "five"], timings: nil)
        precondition(calls == 1, "Update cannot dispatch before End priority checks")
        partial.poll(); precondition(calls == 5)
        partial.update(["zoom", "in", "5", "times"], timings: nil); partial.poll(); precondition(calls == 5)
        partial.update(["zoom", "in", "two"], timings: nil); partial.poll(); precondition(calls == 5)

        let disabled = RepeatedCommands(); calls = 0
        disabled.update(["pause", "music", "five"], timings: nil)
        disabled.begin(id: UUID(), range: 0..<2, repeats: false) { id in calls += 1; disabled.finish(id, .submitted) }
        disabled.update(["pause", "music", "ten"], timings: nil); disabled.poll(); precondition(calls == 1)
        let invalid = RepeatedCommands(); var invalidCalls = 0
        invalid.update(["zoom", "zero"], timings: nil)
        precondition(invalid.begin(id: UUID(), range: 0..<1, repeats: true) { _ in invalidCalls += 1 } == nil)
        precondition(invalidCalls == 0, "An invalid initial count must fail before dispatch")

        let pending = RepeatedCommands(); calls = 0; let pendingID = UUID()
        pending.update(["switch", "speaker", "kitchen", "3"], timings: nil)
        var steps: [UUID] = []
        pending.begin(id: pendingID, range: 0..<3, repeats: true) { step in calls += 1; steps.append(step) }
        precondition(calls == 1)
        pending.finish(steps[0], .confirmed); precondition(calls == 2)
        pending.finish(steps[0], .unknown); precondition(calls == 2, "Duplicate teardown cannot complete the next step")
        pending.cancelPending(); pending.finish(pendingID, .confirmed); precondition(calls == 2)

        let scoped = RepeatedCommands(); var scopedCalls: [String] = []; var inFlight: UUID?
        var scopedOutcomes: [RepeatedCommands.Outcome] = []
        scoped.onProgress = { if let outcome = $0.outcome { scopedOutcomes.append(outcome) } }
        scoped.update(["zoom", "in", "three"], timings: nil)
        scoped.begin(id: UUID(), range: 0..<2, repeats: true, command: "zoomInPhrase") { step in
            scopedCalls.append("zoom"); inFlight = step
        }
        scoped.update(["pause", "music", "two"], timings: nil)
        scoped.begin(id: UUID(), range: 0..<2, repeats: true, command: "pauseMusicPhrase") { step in
            scopedCalls.append("pause"); scoped.finish(step, .submitted)
        }
        scoped.cancelPending(command: "zoomInPhrase")
        precondition(scopedCalls == ["zoom"], "Disabling a command cannot pretend its in-flight action was undone")
        scoped.finish(inFlight!, .submitted)
        precondition(scopedCalls == ["zoom", "pause", "pause"], "Only that command's remaining steps stop; another command keeps its order")
        precondition(!scopedOutcomes.contains(.failedBeforeDispatch), "An action already sent never becomes fallback permission")
        scoped.update(["zoom", "in", "ten"], timings: nil); scoped.poll()
        precondition(scopedCalls == ["zoom", "pause", "pause"], "A revised transcript cannot revive cancelled repeats")

        let failed = RepeatedCommands(); calls = 0
        failed.update(["rewind", "5", "seconds", "three", "times"], timings: nil)
        failed.begin(id: UUID(), range: 0..<3, repeats: true) { id in calls += 1; failed.finish(id, .unknown) }
        precondition(calls == 1, "An uncertain relative action cannot be replayed")
        let invalidInFlight = RepeatedCommands(); var phases: [RepeatedCommands.Outcome] = []; var active: UUID?
        invalidInFlight.onProgress = { if let outcome = $0.outcome { phases.append(outcome) } }
        invalidInFlight.update(["zoom", "in"], timings: nil)
        invalidInFlight.begin(id: UUID(), range: 0..<2, repeats: true) { active = $0 }
        invalidInFlight.update(["zoom", "in", "zero"], timings: nil)
        precondition(phases.isEmpty, "Invalid suffix cannot release an in-flight action for fallback")
        invalidInFlight.finish(active!, .submitted)
        precondition(!phases.contains(.failedBeforeDispatch))

        let ordered = RepeatedCommands(); var pendingSteps: [(UUID, String)] = []; var orderedCalls: [String] = []
        ordered.update(["rewind", "three", "times"], timings: nil)
        ordered.begin(id: UUID(), range: 0..<1, repeats: true) { step in orderedCalls.append("rewind"); pendingSteps.append((step, "rewind")) }
        ordered.update(["pause", "two", "times"], timings: nil)
        ordered.begin(id: UUID(), range: 0..<1, repeats: true) { step in orderedCalls.append("pause"); pendingSteps.append((step, "pause")) }
        precondition(orderedCalls == ["rewind"], "A later command waits for the preceding requested actions")
        while !pendingSteps.isEmpty { let step = pendingSteps.removeFirst(); ordered.finish(step.0, .confirmed) }
        precondition(orderedCalls == ["rewind", "rewind", "rewind", "pause", "pause"], "Every requested repetition runs in spoken order")

        do {
        let scripts = RepeatedCommands(); var scriptSteps: [UUID] = []; var scriptOrder: [String] = []
        scripts.update(["first"], timings: nil)
        scripts.begin(id: UUID(), range: 0..<1, repeats: false, serialGroup: "custom") {
            scriptSteps.append($0); scriptOrder.append("first")
        }
        scripts.update(["second"], timings: nil)
        let queued = scripts.begin(id: UUID(), range: 0..<1, repeats: false, serialGroup: "custom") {
            scriptSteps.append($0); scriptOrder.append("second")
        }
        precondition(queued == nil && scriptOrder == ["first"], "A distinct script waits on the existing owner")
        scripts.update(["navigation"], timings: nil)
        scripts.begin(id: UUID(), range: 0..<1, repeats: false) { step in
            scriptOrder.append("navigation"); scripts.finish(step, .submitted)
        }
        precondition(scriptOrder == ["first", "navigation"], "Unrelated single commands keep running")
        scripts.finish(scriptSteps[0], .submitted)
        precondition(scriptOrder == ["first", "navigation", "second"])
        scripts.finish(scriptSteps[0], .submitted)
        precondition(scriptSteps.count == 2, "Repeated teardown cannot replay the queued script")
        scripts.finish(scriptSteps[1], .submitted)

        let staleScripts = RepeatedCommands(); var now = 1.0; var heldScript: UUID?
        var physicalScripts = 0; var rejectedScripts = 0
        staleScripts.clock = { now }
        staleScripts.update(["first"], timings: nil)
        staleScripts.begin(id: UUID(), range: 0..<1, repeats: false, serialGroup: "custom", firstDispatchBefore: 2) { heldScript = $0 }
        staleScripts.didDispatch(heldScript!)
        staleScripts.update(["second"], timings: nil)
        staleScripts.begin(id: UUID(), range: 0..<1, repeats: false, serialGroup: "custom", firstDispatchBefore: 2) { step in
            if staleScripts.shouldRun(step) { physicalScripts += 1; staleScripts.finish(step, .submitted) }
            else { rejectedScripts += 1; staleScripts.finish(step, .failedBeforeDispatch) }
        }
        now = 3; staleScripts.finish(heldScript!, .submitted)
        precondition(physicalScripts == 0 && rejectedScripts == 1, "Queueing never extends the capture deadline")

        }
        let independent = RepeatedCommands(); var independentCalls: [UUID] = []
        independent.update(["speaker"], timings: nil)
        independent.begin(id: UUID(), range: 0..<1, repeats: true) { independentCalls.append($0) }
        independent.begin(id: UUID(), range: 0..<1, repeats: true) { independentCalls.append($0) }
        precondition(independentCalls.count == 2, "Single actions reach their own queues without waiting for Bluetooth")
        independentCalls.forEach { independent.finish($0, .confirmed) }

        for expected in [RepeatedCommands.Outcome.confirmed, .submitted, .unknown] {
            let cancelled = RepeatedCommands(); var result: RepeatedCommands.Progress?
            cancelled.onProgress = { result = $0 }
            cancelled.update(["speaker"], timings: nil)
            let active = cancelled.begin(id: UUID(), range: 0..<1, repeats: true) { _ in }!
            cancelled.cancelPending(); cancelled.finish(active, expected)
            precondition(result?.outcome == expected, "A cancelled queue preserves an in-flight result")
        }
        let discarded = RepeatedCommands(); var discardCalls = 0; var discardedProgress: RepeatedCommands.Progress?
        discarded.onProgress = { discardedProgress = $0 }
        discarded.update(["mute", "three"], timings: nil)
        precondition(discarded.begin(id: UUID(), range: 0..<1, repeats: true, discard: true) { _ in discardCalls += 1 } == nil)
        discarded.poll()
        precondition(discardCalls == 0 && discardedProgress?.requested == 3 && discardedProgress?.outcome == .superseded,
                     "Busy Voice requests stay discarded, rather than running later")
        for text in [["fixture", "zero"], ["fixture", "101"]] {
            let invalid = RepeatedCommands(); invalid.update(text, timings: nil)
            precondition(invalid.begin(id: UUID(), range: 0..<1, repeats: true) { _ in preconditionFailure("Invalid count dispatched") } == nil)
        }

        let rewind = RepeatedCommands(); calls = 0
        rewind.update(["rewind", "video", "five"], timings: nil)
        rewind.begin(id: UUID(), range: 0..<2, repeats: true, requiresTimes: true) { step in calls += 1; rewind.finish(step, .confirmed) }
        precondition(calls == 1, "A rewind distance cannot become a repeat count")
        rewind.update(["rewind", "video", "five", "times"], timings: nil); rewind.poll()
        precondition(calls == 5)

        let distant = RepeatedCommands(); calls = 0
        distant.update(["zoom", "in", "five"], timings: [("zoom",1,1.2),("in",1.2,1.4),("five",3,3.3)])
        distant.begin(id: UUID(), range: 0..<2, repeats: true) { step in calls += 1; distant.finish(step, .submitted) }
        precondition(calls == 1, "A later separate number is not this command's count")

        let app = RepeatedCommands(); calls = 0
        app.update(["open", "chrome", "five", "times"], timings: nil)
        let appStep = app.begin(id: UUID(), range: 0..<4, repeats: true) { _ in calls += 1 }!
        precondition(app.setArgumentRange(0..<2, for: appStep))
        app.finish(appStep, .confirmed)
        // Complete the asynchronous native runs by the tokens supplied by a real caller.
        precondition(calls == 2, "Resolving an app name can expose its trailing count before first dispatch completes")

        let idle = RepeatedCommands()
        for _ in 0..<256 {
            idle.update(["zoom", "in"], timings: nil)
            idle.begin(id: UUID(), range: 0..<2, repeats: true) { step in idle.finish(step, .submitted) }
        }
        let started = Date()
        let delayed = RepeatedCommands(); var now = 100.0
        delayed.clock = { now }; delayed.update(["next", "track"], timings: nil)
        let delayedStep = delayed.begin(id: UUID(), range: 0..<2, repeats: false, firstDispatchBefore: 102) { _ in }!
        precondition(delayed.shouldRun(delayedStep))
        now = 126
        precondition(!delayed.shouldRun(delayedStep), "A delayed first effect cannot use a fresh-looking receipt")
        delayed.finish(delayedStep, .superseded)
        let launched = RepeatedCommands(); launched.clock = { now }; launched.update(["fixture"], timings: nil)
        let launching = launched.begin(id: UUID(), range: 0..<1, repeats: false, firstDispatchBefore: 127) { _ in }!
        launched.didDispatch(launching); now = 150
        precondition(launched.shouldRun(launching), "A real accepted app launch retains its bounded subsequent readiness workflow")
        let nativePermit = launched.dispatchPermission(for: launching)!
        launched.cancelPending()
        precondition(!nativePermit.permits(), "The same thread-safe permit refuses native follow-up after cancellation")
        precondition(launched.hasPendingWork, "An update still waits for an already active native step after cancellation")
        launched.finish(launching, .submitted)
        precondition(!launched.hasPendingWork, "A drained cancelled step cannot hold updates forever")
        precondition(!idle.hasPendingWork, "Completed command history does not count as active work")
        now = 126
        let repeated = RepeatedCommands(); repeated.clock = { now }
        repeated.update(["next", "track", "two"], timings: nil)
        var repeatSteps: [UUID] = []
        let first = repeated.begin(id: UUID(), range: 0..<2, repeats: true, firstDispatchBefore: 127) { repeatSteps.append($0) }!
        precondition(repeated.shouldRun(first)); repeated.finish(first, .submitted)
        now = 150
        precondition(repeatSteps.count == 2 && repeated.shouldRun(repeatSteps[1]), "An already-started explicit repeat sequence retains its ordinary lifetime")
        repeated.finish(repeatSteps[1], .submitted)
        // G5: baseline acquisition belongs to a validated scheduler root, before a synchronous
        // callback or a queued first step, never to a refused range/count/discard. The fake device
        // changes while the second action waits; its captured value must stay at admission.
        // Found by Gemini 4 Neon. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        let admission = RepeatedCommands()
        admission.update(["first", "second"], timings: nil)
        var admissionOrder: [String] = [], capturedDevices: [UUID: String] = [:], currentDevice = "first-device"
        let firstRoot = UUID(), queuedRoot = UUID()
        let firstStep = admission.begin(id: firstRoot, range: 0..<1, repeats: false, serialGroup: "fixture-baselines",
            onAccepted: { root in capturedDevices[root] = currentDevice; admissionOrder.append("first baseline") }) { _ in
                admissionOrder.append("first run")
            }!
        let queuedStep = admission.begin(id: queuedRoot, range: 1..<2, repeats: false, serialGroup: "fixture-baselines",
            onAccepted: { root in capturedDevices[root] = currentDevice; admissionOrder.append("second baseline") }) { step in
                precondition(capturedDevices[queuedRoot] == "first-device")
                admissionOrder.append("second run")
                admission.finish(step, .submitted)
            }
        precondition(queuedStep == nil && admissionOrder == ["first baseline", "first run", "second baseline"])
        currentDevice = "new-device"
        admission.finish(firstStep, .submitted)
        precondition(admissionOrder == ["first baseline", "first run", "second baseline", "second run"])
        precondition(capturedDevices.count == 2 && !admission.hasPendingWork)
        for (words, range, discard) in [(["fixture", "zero"], 0..<1, false),
                                         (["fixture"], 0..<2, false), (["fixture"], 0..<1, true)] {
            let refused = RepeatedCommands(); var acquisitions = 0, effects = 0
            refused.update(words, timings: nil)
            let step = refused.begin(id: UUID(), range: range, repeats: true, discard: discard,
                onAccepted: { _ in acquisitions += 1 }) { _ in effects += 1 }
            precondition(step == nil && acquisitions == 0 && effects == 0)
        }
        for _ in 0..<100000 { idle.poll() }
        print("100000 idle repeat polls after 256 completed commands: \(Date().timeIntervalSince(started)) seconds")
        checkStartClaims()
        print("Repeat-count parsing, every-action scheduling, default-on settings, partial revisions, End priority, async ownership and uncertain-action stops passed; no live effects.")
    }

    // OI194/OI199: one start per spoken root, at its first real step, through the frozen start.
    // Simulated steps only; no cue, receipt or effect exists here. UNRUN. — Claude Opus 5.5
    @MainActor static func checkStartClaims() {
        var starts: [UUID] = []
        // Immediate first step: nothing starts at admission; the first claim starts it once.
        let immediate = RepeatedCommands(); var steps: [UUID] = []
        immediate.update(["pause", "video"], timings: nil)
        let root = UUID()
        let first = immediate.begin(id: root, range: 0..<2, repeats: true, onStart: { starts.append($0) }) { steps.append($0) }
        precondition(first != nil && starts.isEmpty, "Admission alone is not a start")
        precondition(immediate.claimStart(first!) && starts == [root] && immediate.attemptStarted(root: root))
        precondition(!immediate.claimStart(first!) && starts == [root], "A second claim never starts again")
        precondition(!immediate.claimStart(UUID()) && immediate.isFirst(UUID()), "An unknown ID never starts, unlike isFirst")
        // Repeats share their root's one start.
        let repeated = RepeatedCommands(); steps = []; starts = []
        repeated.update(["zoom", "in", "three", "times"], timings: nil)
        let zoom = UUID()
        _ = repeated.begin(id: zoom, range: 0..<2, repeats: true, onStart: { starts.append($0) }) { steps.append($0) }
        for index in 0..<3 {
            precondition(steps.count == index + 1 && repeated.transfer(steps[index]))
            precondition(!repeated.transfer(steps[index]), "A duplicate owner cannot transfer an active step twice")
            repeated.finish(steps[index], .submitted)
        }
        precondition(!repeated.hasPendingWork)
        precondition(starts == [zoom], "Three steps, one start")
        // A queued first step starts only when it actually runs; cancelled before transfer, never.
        for cancel in [false, true] {
            let queue = RepeatedCommands(); var runs: [(UUID, UUID)] = []; starts = []
            queue.update(["go", "forward", "two", "times", "show", "voice"], timings: nil)
            let forward = UUID(), show = UUID()
            _ = queue.begin(id: forward, range: 0..<2, repeats: true, onStart: { starts.append($0) }) { runs.append((forward, $0)) }
            let queued = queue.begin(id: show, range: 4..<6, repeats: true, onStart: { starts.append($0) }) { runs.append((show, $0)) }
            precondition(queued == nil && queue.contains(show) && !queue.attemptStarted(root: show), "Queued behind a multi-step request")
            precondition(queue.claimStart(runs[0].1))
            if cancel { queue.cancelPending(command: nil) }
            queue.finish(runs[0].1, .submitted)
            if !cancel { queue.finish(runs[1].1, .submitted) }
            if cancel {
                precondition(starts == [forward] && !queue.attemptStarted(root: show), "Cancelled before transfer: no start")
            } else {
                let delayed = runs.last!
                precondition(delayed.0 == show && queue.claimStart(delayed.1) && starts == [forward, show], "The delayed first step starts once")
            }
        }
        // Expired before transfer, discarded and value-revision steps never start.
        let expired = RepeatedCommands(); starts = []; steps = []
        expired.clock = { 100 }
        expired.update(["next", "track"], timings: nil)
        let late = expired.begin(id: UUID(), range: 0..<2, repeats: false, firstDispatchBefore: 50, onStart: { starts.append($0) }) { steps.append($0) }
        precondition(late != nil && !expired.claimStart(late!) && starts.isEmpty, "An expired root never starts")
        let discarded = RepeatedCommands(); starts = []
        discarded.update(["pause", "video"], timings: nil)
        precondition(discarded.begin(id: UUID(), range: 0..<2, repeats: false, discard: true, onStart: { starts.append($0) }) { _ in } == nil && starts.isEmpty)
        let value = RepeatedCommands(); starts = []; steps = []
        value.update(["volume", "forty"], timings: nil)
        let volume = UUID()
        var reopened: [UUID] = []
        value.onProgress = { if $0.reopened { reopened.append($0.id) } }
        _ = value.begin(id: volume, range: 0..<2, repeats: false, valueArgument: true, command: "fixtureVolume",
                        spokenAt: 123, onStart: { starts.append($0) }) { steps.append($0) }
        precondition(value.transfer(steps[0]))
        let attempt = value.attempt(root: volume)!
        precondition(attempt.startedAt > 123 && attempt.spokenAt == 123 && attempt.action == "fixtureVolume")
        value.finish(steps[0], .confirmed)
        value.update(["volume", "forty", "five"], timings: nil)
        precondition(value.reviseValue(volume, range: 0..<3) { true } && steps.count == 2)
        precondition(value.transfer(steps[1]) && starts == [volume] && reopened == [volume],
                     "A same-root correction reopens pending once without a second start")
        precondition(value.attempt(root: volume)?.startedAt == attempt.startedAt)
        value.finish(steps[1], .confirmed)
        precondition(!value.hasPendingWork && !value.transfer(UUID()))

        // The start itself does not retire capture age. Recheck it before the actual sender,
        // including a synchronous first owner. No live clock, command or cue. — GPT-6.2 Astra
        for expireAtStart in [false, true] {
            let owner = RepeatedCommands()
            var now = 1.0, sends = 0
            var phases: [RepeatedCommands.Outcome] = []
            owner.clock = { now }
            owner.update(["play", "music"], timings: nil)
            owner.onProgress = { progress in
                if let outcome = progress.outcome { phases.append(outcome) }
                else if !expireAtStart { now = 3 }
            }
            starts = []
            let id = UUID()
            let step = owner.begin(id: id, range: 0..<2, repeats: false, firstDispatchBefore: 2,
                                   onStart: { starts.append($0); now = 3 }) { _ in }!
            var expiryReports = 0
            if owner.transfer(step, onExpired: { expiryReports += 1 }) { sends += 1 }
            precondition(expiryReports == 1, "A live expired permit is reported as expiry, not a newer command")
            owner.finish(step, .superseded)
            precondition(sends == 0 && starts == (expireAtStart ? [id] : []))
            precondition(phases == [.superseded] && !owner.hasPendingWork)
        }
        let cancelledTransfer = RepeatedCommands()
        cancelledTransfer.update(["play", "music"], timings: nil)
        let cancelledStep = cancelledTransfer.begin(id: UUID(), range: 0..<2, repeats: false) { _ in }!
        cancelledTransfer.cancelPending(command: nil)
        var cancelledExpiry = false
        precondition(!cancelledTransfer.transfer(cancelledStep, onExpired: { cancelledExpiry = true }) && !cancelledExpiry,
                     "Actual cancellation is not relabelled as expiry")
        print("Start claims: once per root at the first real step; repeats, queued, cancelled, expired, discarded and value revisions checked.")
    }
}

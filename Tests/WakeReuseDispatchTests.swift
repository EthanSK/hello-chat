// Spoken wake + optional existing-chat reuse: the time H Chat spends navigating to the
// remembered chat and reading its picker must not expire the same accepted spoken Start
// before its ordinary new-chat fallback (or its reuse press) is dispatched.
//
// Observed live on 7 Dec 2026 (20:27:45, 21:06:18, 21:06:28, 22:26:16Z, build 1241):
// wake accepted -> voice.chat.navigation -> 2-4 s later voice.key.prepared (global Start)
// -> voice.open.failed CancellationError, no Start sent. The one success that day
// (20:28:05) reached its key in 1.24 s. This fixture reproduces that ordering with the
// real NativeVoice coordinator, the real SpokenDispatchPermission and the real
// CodexChatSpeed.reuseNavigation hook; time, navigation, picker and key posting are
// injected and inert. No Codex, AX press, key event, microphone, audio or call is used.
// It proves the mechanism, not which permission state the live wakes had.
import Foundation

@main enum WakeReuseDispatchTests {
    static var failures: [String] = []
    static func check(_ ok: Bool, _ name: String) {
        print((ok ? "PASS " : "FAIL ") + name)
        if !ok { failures.append(name) }
    }

    enum Decision { case declined, eligible, uncertainPress }
    struct Outcome { var navigations = 0, keyPrepared = 0, starts = 0, presses = 0, ends = 0, reads = 0; var error: Error? }

    // Ethan's manual Ctrl+Shift+V worked while spoken Start expired in repeated AX reads.
    // Reproduce the installed read timings without touching Codex or sending a real key.
    // Found and fixed by GPT-6.1 Sol.
    @MainActor static func runWithoutReuse(appearsOnRead: Int? = nil, cancelOnRead: Int? = nil,
                                         startAt: Double = 0) async -> Outcome {
        var now = startAt, out = Outcome(), active = false
        let permission = SpokenDispatchPermission(expires: 2, clock: { now })
        let context = VoiceStartContext()
        context.beforeRemoteDispatch = { try permission.check() }
        let native = NativeVoice(transport: .init(
            snapshot: {
                out.reads += 1
                if !active { now += 0.65 }
                if out.reads == appearsOnRead { active = true }
                if out.reads == cancelOnRead { permission.invalidate() }
                var result = VoiceSnapshot(pid: 123, inputRunning: active, recorderRunning: false,
                    microphone: active ? .listening : nil, accessibilityAllowed: true)
                result.controlsComplete = active
                return result
            },
            send: { _, _ in fatalError("The guarded shortcut must own Start") },
            activate: { _ in fatalError("No activation") },
            requestEnd: { out.ends += 1; return nil },
            guardedShortcut: { command, _, check in
                precondition(command == VoiceBridge.startCommand)
                out.keyPrepared += 1
                try check()
                out.starts += 1; active = true
            },
            prepareReuse: { _, _ in nil },
            physicalInput: { [1] }), confirmationTimeout: 0.3)
        do { _ = try await native.start(context: context) }
        catch { out.error = error; await native.recoverFromStartFailure(error, context: context) }
        return out
    }

    // nav/read: seconds the navigation and the bounded picker read take (injected clock).
    // startAt: clock when the reuse step begins. deadline: the spoken first-dispatch deadline
    // (nil = a manual/agent Start with no spoken receipt). hook: whether the opening has the
    // spoken receipt's first-effect handoff (GateModel sets it for spoken wakes only).
    @MainActor static func run(_ decision: Decision, startAt: Double = 0, nav: Double, read: Double,
                               deadline: Double? = 2.0, spoken: Bool = true, hook: Bool = true,
                               invalidateDuringRead: Bool = false) async -> Outcome {
        var now = startAt, out = Outcome(), active = false
        let permission = SpokenDispatchPermission(expires: deadline, clock: { now })
        let context = VoiceStartContext()
        if spoken {
            // Mirrors GateModel.beginVoice's receipt wiring for a spoken wake.
            context.beforeRemoteDispatch = { try permission.check() }
            if hook { context.didLaunchApplication = { permission.didDispatch() } }
        }
        let thread = UUID(), session = UUID()
        let url = URL(string: "codex://threads/" + thread.uuidString.lowercased())!
        // Inert stand-in for VoiceBridge.openChat(_:_:activate:beforeOpen:didOpen:): the same
        // beforeOpen gate and didOpen report around a simulated accepted link.
        let open: @MainActor (Int32?, URL, Bool, () -> Bool, () -> Void) async -> Bool = { _, _, _, beforeOpen, didOpen in
            guard beforeOpen() else { return false }
            out.navigations += 1; now += nav
            didOpen()
            return true
        }
        let prepare: (Int32, VoiceStartContext) async throws -> VoiceChatReuseTarget? = { pid, opening in
            guard try await CodexChatSpeed.reuseNavigation(pid, url, beforeNavigate: opening.beforeRemoteDispatch,
                                                            didNavigate: opening.didLaunchApplication, open: open) else { return nil }
            now += read
            if invalidateDuringRead { permission.invalidate() } // End / revision / stop during the read
            switch decision {
            case .declined: return nil // notPinned, pinUnknown, missing button or changed metadata
            case .eligible, .uncertainPress:
                return .init(thread: thread, press: { check in
                    try check()
                    if decision == .uncertainPress { throw VoiceChatReusePressAttempted(underlying: BridgeError.message("AX result unknown")) }
                    out.presses += 1; active = true
                })
            }
        }
        let native = NativeVoice(transport: .init(
            snapshot: { VoiceSnapshot(pid: 123, inputRunning: active, recorderRunning: false,
                                      microphone: active ? .listening : nil, accessibilityAllowed: true) },
            send: { _, _ in out.starts += 1; active = true },
            activate: { _ in fatalError("No activation") },
            requestEnd: { out.ends += 1; return nil },
            // Same order as VoiceBridge.post: key prepared, then beforePost, then the post.
            guardedShortcut: { _, _, beforePost in out.keyPrepared += 1; try beforePost(); out.starts += 1; active = true },
            prepareReuse: WakeReuseFixture.transportPrepare(context, prepare),
            currentCall: {
                .init(status: active ? .active : .inactive,
                      call: active ? VoicePeerCall(token: "\(thread.uuidString):\(session.uuidString):123") : nil,
                      startedAtMilliseconds: Int64(Date().timeIntervalSince1970 * 1000))
            },
            physicalInput: { [1] }), confirmationTimeout: 0.3)
        do { _ = try await native.start(context: context) }
        catch { out.error = error; await native.recoverFromStartFailure(error, context: context) }
        return out
    }

    @MainActor static func main() async {
        let noReuse = await runWithoutReuse()
        check(noReuse.starts == 1 && noReuse.keyPrepared == 1 && noReuse.error == nil,
              "reuse off: slow incomplete controls still send one guarded native Start before expiry")
        let appeared = await runWithoutReuse(appearsOnRead: 2)
        check(appeared.starts == 0 && appeared.error == nil,
              "reuse off: a call appearing during the final fresh read is adopted without a toggle")
        let cancelled = await runWithoutReuse(cancelOnRead: 2)
        check(cancelled.starts == 0 && cancelled.error is CancellationError,
              "reuse off: an explicit cancellation before dispatch still prevents Start")
        let expired = await runWithoutReuse(startAt: 2.1)
        check(expired.starts == 0 && expired.reads == 0 && expired.error is CancellationError,
              "reuse off: already expired speech never starts native preparation")

        // 1. Incident ordering: reuse declined after 0.5 s navigation + 2.5 s read (3 s > 2 s).
        let incident = await run(.declined, nav: 0.5, read: 2.5)
        check(incident.navigations == 1, "incident: H Chat navigated to the remembered chat once")
        check(incident.starts == 1 && incident.error == nil,
              "incident: declined reuse after a 3 s preparation still sends the ordinary new-chat Start once")
        check(incident.ends == 0 && incident.presses == 0, "incident: no press and no End")

        // 2. Control: a fast declined reuse (0.5 s total) worked before and still works.
        let fast = await run(.declined, nav: 0.2, read: 0.3)
        check(fast.starts == 1 && fast.navigations == 1 && fast.error == nil, "control: fast declined reuse sends one Start")

        // 3. Eligible reuse (pinned-only off or pinned) after a slow preparation presses once
        //    and never also uses the global shortcut.
        let reused = await run(.eligible, nav: 0.5, read: 2.5)
        check(reused.presses == 1 && reused.starts == 0 && reused.keyPrepared == 0,
              "eligible: slow preparation still allows exactly one existing-chat press, no global Start")

        // 4. A spoken Start already stale before reuse begins does not move Codex or start anything.
        let stale = await run(.declined, startAt: 2.5, nav: 0.2, read: 0.3)
        check(stale.navigations == 0, "stale: an expired spoken Start never navigates")
        check(stale.starts == 0 && stale.error is CancellationError, "stale: and never sends Start")

        // 5. End / revision / stop during the picker read still cancels after navigation.
        let withdrawn = await run(.declined, nav: 0.2, read: 0.3, invalidateDuringRead: true)
        check(withdrawn.starts == 0 && withdrawn.presses == 0 && withdrawn.error is CancellationError,
              "withdrawn: invalidation after navigation still refuses the fallback Start")
        let withdrawnEligible = await run(.eligible, nav: 0.2, read: 0.3, invalidateDuringRead: true)
        check(withdrawnEligible.presses == 0 && withdrawnEligible.starts == 0,
              "withdrawn: invalidation after navigation still refuses the reuse press")

        // 6. An uncertain native press never permits a second path or an automatic End.
        let uncertain = await run(.uncertainPress, nav: 0.5, read: 2.5)
        check(uncertain.starts == 0 && uncertain.keyPrepared == 0 && uncertain.ends == 0 && uncertain.error != nil,
              "uncertain press: no global Start, no End")

        // 7. A manual/button Start (no spoken receipt) is unaffected by time.
        let manual = await run(.declined, nav: 0.5, read: 2.5, deadline: nil, spoken: false)
        check(manual.starts == 1 && manual.error == nil, "manual: no spoken deadline, one Start as before")
        // No-handler regression (review, 7 Dec 2026): with no guard supplied, the navigation's own
        // beforeOpen gate must permit, so the remembered chat is still reached and pressed.
        check(manual.navigations == 1, "no handler: a caller with no guard still navigates")
        let manualReuse = await run(.eligible, nav: 0.5, read: 2.5, deadline: nil, spoken: false)
        check(manualReuse.navigations == 1 && manualReuse.presses == 1 && manualReuse.starts == 0,
              "no handler: an eligible reuse with no guard navigates and presses once, no global Start")

        // 8. Without the first-effect hook (e.g. an Agent Control request, whose own expiry is
        //    not converted), a slow preparation still refuses: this change is scoped to the
        //    spoken receipt's existing didDispatch handoff.
        let unhooked = await run(.declined, nav: 0.5, read: 2.5, hook: false)
        check(unhooked.starts == 0 && unhooked.error is CancellationError,
              "scope: a deadline with no first-effect hook keeps its expiry after navigation")

        print(failures.isEmpty ? "Wake reuse dispatch: all checks passed"
                               : "FAILED \(failures.count): \(failures.joined(separator: " | "))")
        exit(failures.isEmpty ? 0 : 1)
    }
}

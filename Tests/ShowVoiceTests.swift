// R6 Show Voice (finding by GPT-6.2 Astra, Claude Fable 5.2 and Gemini 4 Neon): ShowVoiceCommand on
// fake ports. No call is read, no URL is opened, nothing is focused and no AX is touched. The
// fake `open` follows VoiceBridge.openChat's order: pre-send refusals, beforeOpen, the URL,
// didOpen on acceptance, stillValid before any focus, then the foreground result.
// The former Show Voice cases from VoicePeerPriorityTests moved here onto the same ports.
// — Claude Opus 5.5
import AppKit
import Foundation

@main enum ShowVoiceTests {
    enum Delivery { case foreground, background, throwsAfterSend, refusedBeforeSend }
    // A detached-safe flag standing in for the AX-setter check's live reads.
    final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var stored = true
        var value: Bool { get { lock.lock(); defer { lock.unlock() }; return stored } set { lock.lock(); stored = newValue; lock.unlock() } }
    }

    @MainActor final class World {
        var statuses: [VoicePeerReceipt] = []
        var history: VoiceTimeline.RecentChat = .none
        var historyReads = 0
        var app: ShowVoiceCommand.App? = .init(pid: 42, launch: Date(timeIntervalSince1970: 1_000))
        var input: [UInt32] = [1, 2, 3, 4]
        var front: Int32? = 42
        let axAllowed = Flag()
        var beforeFocusCalls = 0
        var duringRevalidate: (Int) -> Void = { _ in }
        var titles: [UUID: String] = [:]
        var revalidations: [Bool] = []
        var revalidateCalls = 0
        var delivery = Delivery.foreground
        var urls: [URL] = []
        var openPIDs: [Int32?] = []
        var focusWrites = 0
        var stillValidAtReturn: Bool?
        var shown: [Bool] = []
        var confirmCalls = 0
        // Hooks that run at exact points, so a test can change the world mid-request.
        var afterTitle: () -> Void = {}
        var afterSend: () -> Void = {}
        var duringConfirm: () -> Void = {}

        var ports: ShowVoiceCommand.Ports {
            .init(
                resolve: { [unowned self] in statuses.isEmpty ? .init(status: .unknown) : statuses.removeFirst() },
                recent: { [unowned self] in historyReads += 1; return history },
                application: { [unowned self] in app },
                input: { [unowned self] in input },
                frontmost: { [unowned self] in front },
                title: { [unowned self] thread in defer { afterTitle() }; return titles[thread] },
                revalidate: { [unowned self] _ in
                    revalidateCalls += 1
                    await Task.yield()
                    duringRevalidate(revalidateCalls)
                    return revalidations.isEmpty ? true : revalidations.removeFirst()
                },
                open: { [unowned self] pid, link, beforeOpen, didOpen, stillValid, beforeFocus, axValid in
                    if delivery == .refusedBeforeSend { return false }
                    guard beforeOpen() else { return false }
                    urls.append(link); openPIDs.append(pid)
                    afterSend()
                    if delivery == .throwsAfterSend { return false }
                    didOpen()
                    stillValidAtReturn = stillValid()
                    guard stillValidAtReturn == true else { return false }
                    beforeFocusCalls += 1
                    guard await beforeFocus(), stillValid() else { return false }
                    // The real AX setter runs detached; its check is the caller's Sendable closure.
                    guard axValid() else { return false }
                    focusWrites += 1
                    return delivery == .foreground
                },
                processAndInputUnchanged: { [unowned self] _ in
                    let flag = axAllowed
                    return { @Sendable in flag.value }
                },
                confirm: { [unowned self] _, _, _ in
                    confirmCalls += 1
                    // A delayed positive readback: a few suspensions, never a second URL.
                    for _ in 0..<3 { await Task.yield() }
                    duringConfirm()
                    return shown.isEmpty ? false : shown.removeFirst()
                })
        }
    }

    nonisolated(unsafe) static var checks = 0
    nonisolated(unsafe) static var failures = 0
    static func check(_ condition: Bool, _ label: String) {
        checks += 1
        if !condition { failures += 1; print("FAILED: \(label)") }
    }

    @MainActor static func main() async {
        let thread = UUID(), session = UUID(), last = UUID()
        let call = VoicePeerCall(token: "\(thread):\(session):42")!
        let link = "codex://threads/" + thread.uuidString.lowercased()
        func active() -> VoicePeerReceipt { .init(status: .active, call: call) }
        func world(_ build: (World) -> Void = { _ in }) -> World {
            let w = World(); w.statuses = [active()]; w.titles = [thread: "Voice chat", last: "Earlier chat"]; build(w); return w
        }

        for expected in [CodexChatSpeed.ScrollRequest.sent, .attempted, .skipped] {
            let w = world()
            var ports = w.ports, scrolls = 0
            ports.confirmsSelection = false
            ports.scrollLatest = { target, app in
                scrolls += 1
                check(target.thread == thread && app == w.app && w.urls.count == 1, "scroll follows correct link")
                return expected
            }
            let result = await ShowVoiceCommand.perform(ports: ports)
            check(result.stage == .sent && result.scroll == expected && scrolls == 1, "single attempt, no replay or false confirmation")
        }
        for change in 0...3 {
            let w = world()
            var ports = w.ports
            ports.confirmsSelection = false
            ports.scrollLatest = { _,_ in check(false, "lost or historical target never scrolls"); return .sent }
            switch change {
            case 0: w.afterSend = { w.input[0] += 1 }
            case 1: w.afterSend = { w.front = 77 }
            case 2: w.revalidations = [true, true, false]
            default: w.history = .thread(last); w.statuses = Array(repeating: .init(status: .inactive), count: 2)
            }
            let result = await ShowVoiceCommand.perform(ports: ports)
            check(w.urls.count == 1 && result.scroll == .skipped, "navigation preserved on scroll refusal")
        }
        // Ported: a missing or ambiguous call never navigates; inactive with no history reports so.
        for status in [VoicePeerReceipt.Status.inactive, .unknown, .changed, .disabled, .ended, .active] {
            let w = world { $0.statuses = [.init(status: status), .init(status: status)] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .refused && r.refusal == (status == .inactive ? .inactive : .unknown) && w.urls.isEmpty, "no call → \(status) refuses, no URL")
            check(w.revalidateCalls == 0, "an unidentified status is never revalidated into a target")
        }

        // Positive readback in the same process: Confirmed, exactly one URL with the call's PID.
        do {
            let w = world { $0.shown = [true] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .confirmed && !r.previous && r.message == "Opened the current Voice chat.", "positive readback confirms")
            check(w.urls.map(\.absoluteString) == [link] && w.openPIDs == [42] && w.historyReads == 0, "one exact URL to the call's process")
        }
        // Ported: fresh same-call commands navigate again; no once-per-call suppression.
        do {
            let w = world { $0.statuses = Array(repeating: active(), count: 3); $0.shown = [true, true, true] }
            for _ in 0..<3 { _ = await ShowVoiceCommand.perform(ports: w.ports) }
            check(w.urls.count == 3, "fresh separate requests navigate again")
        }
        // Codex already frontmost on the wrong chat: accepted and frontmost, readback negative → Sent only.
        do {
            let w = world { $0.shown = [false] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .sent && r.accepted && r.message == "Requested the current Voice chat. Codex’s selected chat is unconfirmed.",
                  "wrong selected chat is Sent, not Confirmed")
            check(w.urls.count == 1, "no redispatch after an unconfirmed readback")
        }
        // Missing or duplicate title (the title port returns nil): no readback, Sent; title never a target.
        do {
            let w = world { $0.titles = [:]; $0.shown = [true] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .sent && w.confirmCalls == 0 && w.urls.map(\.absoluteString) == [link], "no unique title → Sent, no readback")
        }
        // Pre-send expiry: nothing sent, refused as expired.
        do {
            let w = world()
            let r = await ShowVoiceCommand.perform(ports: w.ports, authorize: { false })
            check(r.stage == .refused && r.refusal == .expired && w.urls.isEmpty && w.focusWrites == 0, "expired at the send edge → no URL")
        }
        // Pre-send cancellation, before resolution completes and at the edge.
        do {
            let w = world()
            let r = await ShowVoiceCommand.perform(ports: w.ports, valid: { false })
            check(r.stage == .refused && r.refusal == .cancelled && w.urls.isEmpty, "cancelled before the send → no URL")
            var live = true
            let w2 = world { w in w.afterTitle = { live = false } }
            let r2 = await ShowVoiceCommand.perform(ports: w2.ports, valid: { live })
            check(r2.stage == .refused && r2.refusal == .cancelled && w2.urls.isEmpty, "cancelled after preparation → no URL")
        }
        // Authorization is claimed exactly once, at the send edge, after every other check.
        do {
            var claims = 0
            let w = world { $0.input = [1, 2, 3, 4] }
            w.afterTitle = { w.input = [9, 9, 9, 9] }
            let r = await ShowVoiceCommand.perform(ports: w.ports, authorize: { claims += 1; return true })
            check(r.stage == .refused && r.refusal == .changed && claims == 0 && w.urls.isEmpty, "input change before the send refuses without claiming")
            let w2 = world { $0.shown = [true] }
            _ = await ShowVoiceCommand.perform(ports: w2.ports, authorize: { claims += 1; return true })
            check(claims == 1, "one claim for one send")
        }
        // A throw or cancellation after the send edge: possibly sent, never refused.
        do {
            let w = world { $0.delivery = .throwsAfterSend }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .attempted && r.mayHaveSent && r.message == "Codex didn’t confirm opening the chat.", "throw after send → attempted")
            check(w.urls.count == 1 && w.focusWrites == 0, "no second URL or focus after a throw")
            var live = true
            let w2 = world(); w2.afterSend = { live = false }
            let r2 = await ShowVoiceCommand.perform(ports: w2.ports, valid: { live })
            check(r2.stage == .attempted && w2.stillValidAtReturn == false && w2.focusWrites == 0, "cancelled after send → attempted, no focus write")
        }
        // Accepted but Codex never came to the front: attempted (unknown), not Sent and not refused.
        do {
            let w = world { $0.delivery = .background }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .attempted && w.urls.count == 1, "activation failure after acceptance → attempted")
        }
        // Newer human input after the send: the focus guard refuses, result attempted.
        do {
            let w = world(); w.afterSend = { w.input = [5, 5, 5, 5] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .attempted && w.stillValidAtReturn == false && w.focusWrites == 0, "input after send → no focus, attempted")
        }
        // Positive readback, but the call or input changed during it: never Confirmed.
        do {
            let w = world { $0.shown = [true]; $0.revalidations = [true, true, false] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .attempted && w.urls.count == 1, "call replaced during readback → attempted")
            let w2 = world { $0.shown = [true] }; w2.duringConfirm = { w2.input = [7, 7, 7, 7] }
            let r2 = await ShowVoiceCommand.perform(ports: w2.ports)
            check(r2.stage == .attempted, "input during readback → attempted")
        }
        // A process-present target with no title still gets a post-send session check.
        do {
            let w = world { $0.titles = [:]; $0.revalidations = [true, true, false] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .attempted && w.confirmCalls == 0, "no title + session replaced after send → attempted")
            // The final revalidation returns true, but input changes during that await: the sync
            // checks run after it, so this can't be Confirmed.
            let w2 = world { $0.shown = [true] }; w2.duringRevalidate = { if $0 == 3 { w2.input = [6, 6, 6, 6] } }
            let r2 = await ShowVoiceCommand.perform(ports: w2.ports)
            check(r2.stage == .attempted, "intervention during the final revalidation → attempted")
            let w3 = world { $0.shown = [true] }; w3.duringConfirm = { w3.front = 7 }
            let r3 = await ShowVoiceCommand.perform(ports: w3.ports)
            check(r3.stage == .attempted, "foreground lost after readback → attempted")
        }
        // A call replaced during NSWorkspace is caught before any focus write, and
        // a change after the AX task was scheduled is caught at the setter.
        do {
            let w = world { $0.revalidations = [true, false] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .attempted && w.beforeFocusCalls == 1 && w.focusWrites == 0 && w.urls.count == 1, "replaced during Workspace → no focus")
            let w2 = world(); w2.afterSend = { w2.axAllowed.value = false }
            let r2 = await ShowVoiceCommand.perform(ports: w2.ports)
            check(r2.stage == .attempted && w2.focusWrites == 0, "AX-setter check refuses → no focus write")
        }
        // Call replaced during resolution (revalidation fails), or owned by another process.
        do {
            let w = world { $0.revalidations = [false] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .refused && r.refusal == .changed && w.urls.isEmpty, "replaced before the send → refused, no URL")
            let w2 = world { $0.app = .init(pid: 77, launch: Date(timeIntervalSince1970: 1_000)) }
            let r2 = await ShowVoiceCommand.perform(ports: w2.ports)
            check(r2.stage == .refused && r2.refusal == .changed && w2.urls.isEmpty, "call from another process → refused")
            let w3 = world(); w3.afterTitle = { w3.app = .init(pid: 42, launch: Date(timeIntervalSince1970: 2_000)) }
            w3.revalidations = [true]
            let r3 = await ShowVoiceCommand.perform(ports: w3.ports)
            check(r3.stage == .refused && w3.urls.isEmpty, "relaunch before the send → refused")
        }
        // One counted root: its repeat acts only on the exact call and baseline it bound.
        do {
            let binding = SpokenCallBinding()
            let w = world { $0.statuses = [active(), active()]; $0.shown = [true, true] }
            let first = await ShowVoiceCommand.perform(ports: w.ports, binding: binding)
            let again = await ShowVoiceCommand.perform(ports: w.ports, binding: binding)
            check(first.stage == .confirmed && again.stage == .confirmed && w.urls.count == 2, "same root, same call → repeat navigates")
            let other = UUID(), replacement = VoicePeerCall(token: "\(other):\(UUID()):42")!
            w.statuses = [.init(status: .active, call: replacement)]
            let drifted = await ShowVoiceCommand.perform(ports: w.ports, binding: binding)
            check(drifted.stage == .refused && drifted.refusal == .changed && w.urls.count == 2, "repeat refuses a replacement call")
            w.statuses = [active()]; w.input = [8, 8, 8, 8]
            let intervened = await ShowVoiceCommand.perform(ports: w.ports, binding: binding)
            check(intervened.stage == .refused && w.urls.count == 2, "repeat after human input doesn't re-baseline")
            // A fresh, separate request is its own root.
            let fresh = SpokenCallBinding()
            // The new call's chat has its own unique title, so a positive readback can confirm it
            // (without one it would correctly stay Sent). — Claude Opus 5.5
            w.statuses = [.init(status: .active, call: replacement)]; w.shown = [true]; w.titles[other] = "New voice chat"
            let next = await ShowVoiceCommand.perform(ports: w.ports, binding: fresh)
            check(next.stage == .confirmed && w.urls.last?.lastPathComponent == other.uuidString.lowercased(), "a fresh request navigates to the new call")
        }
        // An unidentified first step binds as unidentified: no later count may act.
        do {
            let binding = SpokenCallBinding()
            let w = world { $0.statuses = [.init(status: .unknown), active()] }
            _ = await ShowVoiceCommand.perform(ports: w.ports, binding: binding)
            let later = await ShowVoiceCommand.perform(ports: w.ports, binding: binding)
            check(later.stage == .refused && w.urls.isEmpty, "unknown first step → no later count acts")
        }
        // History while inactive (ported), with readback in the same running process.
        do {
            let w = world { $0.statuses = [.init(status: .inactive), .init(status: .inactive)]; $0.history = .thread(last); $0.shown = [true] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .confirmed && r.previous && r.message == "Opened the last Voice chat.", "history confirmed")
            check(w.openPIDs == [42] && w.urls.last?.lastPathComponent == last.uuidString.lowercased(), "process-present history validates its baseline PID")
        }
        // Ported race: an identified call that starts during the history lookup wins.
        do {
            let w = world { $0.statuses = [.init(status: .inactive), active()]; $0.history = .thread(last); $0.shown = [true] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .confirmed && !r.previous && w.urls.map(\.absoluteString) == [link], "new call during history lookup wins")
        }
        // History, but a saved call appears before the send: refused, no URL.
        do {
            let w = world { $0.statuses = [.init(status: .inactive), .init(status: .inactive)]; $0.history = .thread(last); $0.revalidations = [false] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .refused && r.refusal == .changed && w.urls.isEmpty, "history refuses a call that appeared")
        }
        // Ported: unknown history never navigates.
        do {
            let w = world { $0.statuses = [.init(status: .inactive), .init(status: .inactive)]; $0.history = .unknown }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.stage == .refused && r.refusal == .unknown && w.urls.isEmpty, "unknown history → no URL")
        }
        // Absent-app history keeps the original launch; it is Sent (no baseline to read back), and
        // a later count can't treat the launched process as permission.
        do {
            let binding = SpokenCallBinding()
            let w = world { $0.app = nil; $0.statuses = [.init(status: .inactive), .init(status: .inactive)]; $0.history = .thread(last); $0.shown = [true] }
            w.afterSend = { w.app = .init(pid: 99, launch: Date(timeIntervalSince1970: 3_000)) }
            let r = await ShowVoiceCommand.perform(ports: w.ports, binding: binding)
            check(r.stage == .sent && r.previous && w.confirmCalls == 0 && w.urls.count == 1, "absent-app history launches, Sent")
            w.statuses = [.init(status: .inactive), .init(status: .inactive)]
            let repeated = await ShowVoiceCommand.perform(ports: w.ports, binding: binding)
            check(repeated.stage == .refused && w.urls.count == 1, "later count refuses the launched replacement process")
        }
        // Copy: every refusal message is an existing string. A changed target, including new
        // physical input alone, claims no cause it hasn't established. — Claude Opus 5.5
        check(ShowVoiceCommand.Result.refused(.changed).message == "Couldn’t open the Voice chat.", "changed wording")
        check(ShowVoiceCommand.Result.refused(.changed).diagnostic == "refused_changed", "changed diagnostic kept")
        do {
            let w = world { $0.input = [1, 2, 3, 4] }
            w.afterTitle = { w.input = [9, 9, 9, 9] }
            let r = await ShowVoiceCommand.perform(ports: w.ports)
            check(r.refusal == .changed && r.message == "Couldn’t open the Voice chat.", "input-only change shows the generic refusal")
        }
        check(ShowVoiceCommand.Result.refused(.expired).message == "Couldn’t open the Voice chat.", "expired wording")

        print(failures == 0 ? "Show Voice R6 checks passed (\(checks))" : "Show Voice R6 checks: \(failures) of \(checks) failed")
        if failures > 0 { exit(1) }
    }
}

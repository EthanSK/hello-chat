// "Show voice" opens the current local Voice chat, or the last one after a call.
//
// R6 (finding by GPT-6.2 Astra, Claude Fable 5.2 and Gemini 4 Neon; implemented by Claude Opus 5.5):
// the command used to turn one Boolean into "opened" or "failed". That said "opened" whenever Codex
// was merely frontmost, even on another chat, and said "failed" (never sent, so a later fallback
// claim could replay it) even after the exact deep link had already been handed to macOS. It also
// let a counted repeat navigate to a replacement call. It now reports four separate facts:
//
//   refused    — nothing was sent: the target was missing, unidentified, changed, expired or cancelled.
//   attempted  — the deep link may have been sent, but its acceptance, Codex's foreground or the
//                call/input afterwards couldn't be established. Never "not sent".
//   sent       — macOS accepted the link for the same Codex process and it is frontmost; the
//                selected chat itself isn't confirmed (no readable unique title, or no positive
//                readback).
//   confirmed  — the existing native selected-pane reader positively shows this exact chat (its
//                unique current title) in that same frontmost process, with the call/history and
//                physical input unchanged afterwards.
//
// One URL only: no second link, activation fallback, Start, End or runner-up. A title is only
// evidence for the readback, never an alternate target. Unknown or missing controls stay a safe
// refusal; native call identity is not relaxed. Owning tests: Tests/ShowVoiceTests.swift and
// CommandRegressionIntegrationTests.testShowVoice*. — Claude Opus 5.5
import AppKit
import Foundation

enum ShowVoiceCommand {
    struct Result: Equatable {
        enum Stage: String { case refused, attempted, sent, confirmed }
        // Why nothing was sent. `expired` and `cancelled` come from the caller's own `authorize`
        // and `valid` closures; the owner maps them to its receipt phases. — Claude Opus 5.5
        enum Refusal: String { case inactive, unknown, changed, expired, cancelled, failed }
        let stage: Stage
        let refusal: Refusal?
        let previous: Bool
        var scroll: CodexChatSpeed.ScrollRequest = .skipped
        // Anything past `refused` may have reached Codex, so it must never be replayed as a fallback.
        var mayHaveSent: Bool { stage != .refused }
        var accepted: Bool { stage == .sent || stage == .confirmed }
        var diagnostic: String { refusal.map { "refused_\($0.rawValue)" } ?? stage.rawValue }
        var message: String {
            switch stage {
            case .confirmed: return previous ? "Opened the last Voice chat." : "Opened the current Voice chat."
            // Same wording as Show chat's accepted-but-unconfirmed result (ShowChatCommand.perform).
            case .sent where scroll == .sent: return "Asked Codex to scroll to the latest message."
            case .sent: return previous ? "Requested the last Voice chat. Codex’s selected chat is unconfirmed."
                                        : "Requested the current Voice chat. Codex’s selected chat is unconfirmed."
            // Same wording as Show chat's possibly-sent result.
            case .attempted: return "Codex didn’t confirm opening the chat."
            case .refused:
                switch refusal ?? .failed {
                case .inactive: return "No previous Voice chat found."
                case .unknown: return "Couldn’t identify the Voice chat."
                // `changed` also covers new keyboard or mouse input and an unreadable recheck, so
                // the visible text claims no cause; the diagnostic keeps `refused_changed`.
                // — Claude Opus 5.5
                case .changed, .expired, .cancelled, .failed: return "Couldn’t open the Voice chat."
                }
            }
        }
        static func refused(_ reason: Refusal, previous: Bool = false) -> Self { .init(stage: .refused, refusal: reason, previous: previous) }
    }

    // What one request resolved and will act on. `app` is the Codex process that existed when the
    // request began (nil only for history while Codex isn't running, which the original allowed to
    // launch Codex). `input` is the physical-input baseline captured when the request began.
    struct Target: Equatable, Sendable {
        let thread: UUID
        let call: VoicePeerCall?
        let app: App?
        let input: [UInt32]
        var previous: Bool { call == nil }
        // The per-root SpokenCallBinding identity. It includes the launch and the input baseline,
        // so a counted repeat after Ethan intervened (or after this request launched Codex for an
        // absent-app history target) can't re-baseline and act again. — Claude Opus 5.5
        var bindingIdentity: String {
            let process = app.map { "\($0.pid)@\($0.launch.timeIntervalSince1970)" } ?? "absent"
            let input = self.input.map(String.init).joined(separator: ",")
            if let call { return "call:\(call.thread):\(call.session):\(call.pid)|\(process)|\(input)" }
            return "history:\(thread)|\(process)|\(input)"
        }
    }
    struct App: Equatable, Sendable { let pid: Int32; let launch: Date }

    // Every native edge, injectable so tests never read a call, open a URL or touch AX.
    struct Ports {
        var resolve: () async -> VoicePeerReceipt
        var recent: () async -> VoiceTimeline.RecentChat
        var application: () -> App?
        var input: () -> [UInt32]
        var frontmost: () -> Int32?
        // The exact thread's unique current title, or nil when missing or duplicated.
        var title: (UUID) async -> String?
        // Off-main recheck just before the send: the same active session in the same process
        // lifetime (VoicePeerControl.stillCurrent), or for history no saved active call in the same
        // process (or Codex still absent).
        var revalidate: (Target) async -> Bool
        // VoiceBridge.openChat's full route: beforeOpen is the last statement before the URL is
        // handed to macOS; didOpen means macOS returned the same Codex process; stillValid guards
        // every focus attempt after that; beforeFocus is the guarded session read after Workspace
        // returns and before any focus write; axValid is a detached-safe check run at the real
        // AX setter. Returns Codex's actual foreground.
        var open: (Int32?, URL, _ beforeOpen: () -> Bool, _ didOpen: () -> Void, _ stillValid: @escaping () -> Bool,
                   _ beforeFocus: @escaping () async -> Bool, _ axValid: @escaping @Sendable () -> Bool) async -> Bool
        // The detached-safe process and input check for one target, run off the main actor.
        var processAndInputUnchanged: (Target) -> @Sendable () -> Bool
        // The existing selected-pane reader (CodexChatSpeed.confirmsShownChat).
        var confirm: (Target, App, String) async -> Bool
        var confirmsSelection = true
        var scrollLatest: ((Target, App) async -> CodexChatSpeed.ScrollRequest)?

        @MainActor static var live: Ports {
            .init(
                resolve: { await Task.detached { VoicePeerControl.shortcutStatus() }.value },
                recent: { await Task.detached { VoiceTimeline.mostRecentChat(database: VoiceTimeline.databaseURL()) }.value },
                application: {
                    guard let app = VoiceBridge.currentApplication(), let launch = app.launchDate else { return nil }
                    return App(pid: app.processIdentifier, launch: launch)
                },
                input: { CodexChatSpeed.physicalInputCounters() },
                frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
                title: { thread in await Task.detached { try? CodexChatSpeed.uniqueTitle(thread: thread, database: VoiceTimeline.databaseURL()) }.value },
                revalidate: { target in await Task.detached { liveRevalidate(target) }.value },
                open: { pid, link, beforeOpen, didOpen, stillValid, beforeFocus, axValid in
                    await VoiceBridge.openChat(pid, link, activate: true, beforeOpen: beforeOpen, didOpen: didOpen,
                                               stillValid: stillValid, beforeFocus: beforeFocus, accessibilityValid: axValid)
                },
                processAndInputUnchanged: { target in
                    { @Sendable in
                        guard CodexChatSpeed.physicalInputCounters() == target.input else { return false }
                        guard let app = target.app else { return true } // Absent-app launch: no baseline process.
                        let current = VoiceBridge.currentApplication()
                        return current?.processIdentifier == app.pid && current?.launchDate == app.launch
                    }
                },
                confirm: { target, app, title in
                    await Task.detached {
                        CodexChatSpeed.confirmsShownChat(thread: target.thread, title: title, pid: app.pid, launched: app.launch, input: target.input)
                    }.value
                }, confirmsSelection: false, scrollLatest: { target, app in
                    let job = Task.detached {
                        CodexChatSpeed.requestLatest(thread: target.thread, pid: app.pid, launched: app.launch,
                                                    input: target.input, stillCurrent: { liveRevalidate(target) })
                    }
                    let outcome = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
                    Diagnostics.shared.record("show_voice.scroll", info: ["result": outcome.rawValue])
                    return outcome
                })
        }

        // Reuses the existing guarded session read; no extra AX scan. — Claude Opus 5.5
        static func liveRevalidate(_ target: Target) -> Bool {
            guard !Task.isCancelled, CodexChatSpeed.physicalInputCounters() == target.input else { return false }
            let current = VoiceBridge.currentApplication()
            // Absent-app history: Codex must still not be running at all (the original launch path).
            guard let app = target.app else {
                return NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").allSatisfy(\.isTerminated)
            }
            guard let current, current.processIdentifier == app.pid, current.launchDate == app.launch else { return false }
            if let call = target.call {
                return VoicePeerControl.stillCurrent(call, since: app.launch, expires: .infinity)
            }
            // History: verify Codex still has no saved active call, so history can't open over a new call.
            return VoiceTimeline.activeSessions(database: VoiceTimeline.databaseURL(), since: app.launch)?.isEmpty == true
        }
    }

    // `authorize` runs once, at the true send edge, after every other check: the speech owner
    // claims its first-effect permission there (atomic expiry check); Agent Control checks its
    // request expiry. `valid` is ownership/cancellation, checked throughout. `binding` is the
    // speech root's SpokenCallBinding (nil for manual, Agent Control and CLI requests).
    @MainActor static func perform(ports: Ports, binding: SpokenCallBinding? = nil,
                                   authorize: @escaping () -> Bool = { true },
                                   valid: @escaping () -> Bool = { true }) async -> Result {
        // Baseline before any resolution: an intervention during the lookup must refuse.
        let input = ports.input()
        let app = ports.application()
        var current = await ports.resolve()
        var previous: VoiceTimeline.RecentChat = .none
        if current.status == .inactive {
            previous = await ports.recent()
            // A call may have started while the saved history was being read; an identified
            // new call wins on this first lookup, exactly as before.
            current = await ports.resolve()
        }
        guard valid(), !Task.isCancelled else { return .refused(.cancelled) }
        let target: Target
        if current.status == .active, let call = current.call {
            // The call must belong to the same Codex process this request started with.
            guard let app, app.pid == call.pid else { _ = binding?.admit(nil); return .refused(.changed) }
            target = Target(thread: call.thread, call: call, app: app, input: input)
        } else if current.status == .inactive {
            switch previous {
            case .thread(let id): target = Target(thread: id, call: nil, app: app, input: input)
            case .none: binding?.observeAbsent(); return .refused(.inactive, previous: true)
            case .unknown: _ = binding?.admit(nil); return .refused(.unknown, previous: true)
            }
        } else {
            // Unknown, changed or missing controls: never navigate. The binding records an
            // unidentified first step, so later counts can't act on whatever appears next.
            _ = binding?.admit(nil)
            return .refused(.unknown)
        }
        // A counted repeat may act only on the exact target (and baseline) its first step bound.
        if let binding, !binding.admit(target.bindingIdentity) { return .refused(.changed, previous: target.previous) }
        let title = ports.confirmsSelection ? await ports.title(target.thread) : nil
        guard await ports.revalidate(target) else { return .refused(.changed, previous: target.previous) }
        guard valid(), !Task.isCancelled,
              let link = URL(string: "codex://threads/" + target.thread.uuidString.lowercased()) else {
            return .refused(.cancelled, previous: target.previous)
        }
        // Cheap synchronous recheck of process lifetime and physical input, also run after macOS
        // returns and before any focus write.
        // For absent-app history the launched process can't match a baseline, so only ownership,
        // cancellation and input are checked after macOS returns.
        func unchanged(afterLaunch: Bool = false) -> Bool {
            valid() && !Task.isCancelled && ports.input() == target.input
                && ((afterLaunch && target.app == nil) || ports.application() == target.app)
        }
        var attempted = false, accepted = false, edgeRefusal = Result.Refusal.failed
        // The process-present history target also passes its baseline PID, so the bridge refuses
        // a returned unrelated process as a focus target; only an absent-app launch passes nil.
        let foreground = await ports.open(target.app?.pid, link, {
            guard unchanged() else { edgeRefusal = valid() ? .changed : .cancelled; return false }
            guard authorize() else { edgeRefusal = .expired; return false }
            // Marked before NSWorkspace is awaited: a throw, cancellation or identity failure
            // after this point is a possible send, never "not sent". — Claude Opus 5.5
            attempted = true
            return true
        }, { accepted = true }, { unchanged(afterLaunch: true) }, {
            // After Workspace returns and before any focus write: the existing guarded session
            // read, so a call replaced during NSWorkspace can't be brought forward. Written as an
            // explicit if: the right side of || is a synchronous autoclosure, so it can't await.
            if target.app == nil { return true }
            return await ports.revalidate(target)
        }, ports.processAndInputUnchanged(target))
        guard attempted else { return .refused(edgeRefusal, previous: target.previous) }
        // Accepted and frontmost are separate facts; both are required for Sent.
        guard accepted, foreground, unchanged(afterLaunch: true) else { return .init(stage: .attempted, refusal: nil, previous: target.previous) }
        // Absent-app history launched Codex: there is no baseline process to check or read back,
        // so it stays Sent; nothing here can positively confirm the selected chat.
        guard let app = target.app else { return .init(stage: .sent, refusal: nil, previous: target.previous) }
        // Every process-present target gets a post-send session check, title or not. Its sync
        // checks run AFTER the final await, so a change during it can't yield Sent or Confirmed.
        func stillTheSame() async -> Bool {
            guard await ports.revalidate(target) else { return false }
            return unchanged() && ports.frontmost() == app.pid
        }
        // Ethan's “scroll down command once after” never gates the URL,
        // replays it or sends a key into the draft. — GPT-6.3 Astra
        if !target.previous, let scroll = ports.scrollLatest {
            guard await stillTheSame() else { return .init(stage: .attempted, refusal: nil, previous: false) }
            let request = await scroll(target, app)
            return .init(stage: unchanged() && ports.frontmost() == app.pid ? .sent : .attempted,
                         refusal: nil, previous: false, scroll: request)
        }
        guard let title else {
            return .init(stage: await stillTheSame() ? .sent : .attempted, refusal: nil, previous: target.previous)
        }
        let shown = await ports.confirm(target, app, title)
        // Final identity check after the readback: a changed call/process, lost foreground or
        // newer input after the send is unknown, never confirmed or "not sent".
        guard await stillTheSame() else { return .init(stage: .attempted, refusal: nil, previous: target.previous) }
        return .init(stage: shown ? .confirmed : .sent, refusal: nil, previous: target.previous)
    }

    // Manual and CLI callers: live ports, no speech binding or permission.
    @MainActor static func perform() async -> Result { await perform(ports: .live) }
}

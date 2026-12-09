// Exact Chrome tab zoom uses the existing Agent Flow Bridge tabZoom protocol 1.
// PID, launch date and input counters stay frozen; only a confirmed same-context result may
// grant a one-use successor. This client does not inspect pages, send keys or retry writes.
// Proof and DNC transport adapted from preserved Opus WIP fcd015b; strict lifecycle by GPT-6.1 Sol.
import AppKit
import CoreGraphics
import Foundation

struct TabZoomProof: Equatable {
    let pid: Int32
    let launchedAt: Double
    let counters: [UInt32]

    static let chromeBundleID = "com.google.Chrome"
    // nil when the PID is not a running Google Chrome with a launch date: no request is made.
    static func live(pid: pid_t) -> TabZoomProof? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.bundleIdentifier == chromeBundleID, let launched = app.launchDate else { return nil }
        let counters = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].map {
            CGEventSource.counterForEventType(.hidSystemState, eventType: $0)
        }
        return TabZoomProof(pid: app.processIdentifier, launchedAt: launched.timeIntervalSince1970, counters: counters)
    }
}

@MainActor protocol TabZoomTransport: AnyObject {
    var onReply: (@MainActor (String) -> Void)? { get set }
    func post(payload: String)
}

// Must match HelloChatTabZoom.request/.reply in Agent Flow Bridge's AgentFlowBridgeShared.swift.
final class DistributedTabZoomTransport: NSObject, TabZoomTransport {
    static let request = Notification.Name("com.ethansk.hellochat.tabZoom.request")
    static let reply = Notification.Name("com.ethansk.hellochat.tabZoom.reply")
    var onReply: (@MainActor (String) -> Void)?
    override init() {
        super.init()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(received(_:)),
            name: Self.reply, object: nil, suspensionBehavior: .deliverImmediately)
    }
    deinit { DistributedNotificationCenter.default().removeObserver(self) }
    func post(payload: String) {
        DistributedNotificationCenter.default().postNotificationName(Self.request, object: nil,
            userInfo: ["payload": payload], deliverImmediately: true)
    }
    @objc private func received(_ notification: Notification) {
        guard let payload = notification.userInfo?["payload"] as? String else { return }
        Task { @MainActor [weak self] in self?.onReply?(payload) }
    }
}

// This is the Bridge's integration range, not a claim of universal Chrome bounds. — GPT-6.1 Sol
enum TabZoomValues {
    static let supported = ZoomAmount.supportedChromeFactors
    static func equal(_ a: Double, _ b: Double) -> Bool {
        a.isFinite && b.isFinite && abs(a - b) <= 1e-9
    }
}

struct TabZoomReply {
    enum State: String { case ok, rejected, unavailable, uncertain }
    enum Stage: String { case inspect, prewrite, write, readback }
    let requestID: UUID
    let action: String
    let state: State
    let reason: String
    let stage: Stage
    let attempted: Bool
    let confirmed: Bool
    let changed: Bool
    let capabilities: Set<String>
    let providerBinding: UUID?
    let providerInstanceID: UUID?
    let windowID: Int?
    let tabID: Int?
    let factor: Double?
    let previousFactor: Double?
    let requestedFactor: Double?
    let mode: String?
    let scope: String?
    let defaultFactor: Double?
    let expiresAt: Int?

    init?(_ payload: String) {
        guard payload.utf8.count <= 8192,
              let raw = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return nil }
        func number(_ name: String) -> NSNumber? {
            guard let n = raw[name] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n
        }
        func integer(_ name: String) -> Int? {
            guard let n = number(name), n.doubleValue >= 0, n.doubleValue <= Double(Int32.max),
                  n.doubleValue.rounded() == n.doubleValue else { return nil }
            return n.intValue
        }
        func flag(_ name: String) -> Bool? {
            guard let n = raw[name] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
            return n.boolValue
        }
        func identifier(_ name: String) -> UUID? { (raw[name] as? String).flatMap(UUID.init(uuidString:)) }
        func code(_ name: String) -> String? {
            guard let s = raw[name] as? String, (1...64).contains(s.utf8.count),
                  s.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }) else { return nil }
            return s
        }
        guard number("protocolVersion")?.doubleValue == 1,
              let id = identifier("requestId"), let action = code("action"), ["inspect", "set"].contains(action),
              let state = (raw["state"] as? String).flatMap(State.init(rawValue:)),
              let reason = code("reason"), let stage = (raw["stage"] as? String).flatMap(Stage.init(rawValue:)),
              let attempted = flag("attempted"), let confirmed = flag("confirmed"), let changed = flag("changed"),
              let capabilities = raw["capabilities"] as? [String], capabilities.count <= 32,
              capabilities.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 64 }) else { return nil }
        self.requestID = id; self.action = action; self.state = state; self.reason = reason; self.stage = stage
        self.attempted = attempted; self.confirmed = confirmed; self.changed = changed
        self.capabilities = Set(capabilities)
        providerBinding = identifier("providerBinding"); providerInstanceID = identifier("providerInstanceID")
        windowID = integer("windowID"); tabID = integer("tabID")
        factor = number("factor")?.doubleValue; previousFactor = number("previousFactor")?.doubleValue
        requestedFactor = number("requestedFactor")?.doubleValue
        mode = code("mode"); scope = code("scope"); defaultFactor = number("defaultZoomFactor")?.doubleValue
        if let n = number("bindingExpiresAt"), n.doubleValue >= 0, n.doubleValue < Double(Int.max),
           n.doubleValue.rounded() == n.doubleValue { expiresAt = n.intValue } else { expiresAt = nil }
        // A malformed optional value must not silently become an absent field.
        for (key, valid) in [("providerBinding", providerBinding != nil), ("providerInstanceID", providerInstanceID != nil),
                            ("windowID", windowID != nil), ("tabID", tabID != nil), ("factor", factor != nil),
                            ("previousFactor", previousFactor != nil), ("requestedFactor", requestedFactor != nil),
                            ("mode", mode != nil), ("scope", scope != nil), ("defaultZoomFactor", defaultFactor != nil),
                            ("bindingExpiresAt", expiresAt != nil)] where raw[key] != nil && !valid { return nil }
    }
}

@MainActor final class TabZoomChain {
    let proof: TabZoomProof
    let originalFactor: Double
    // Optional actual Chrome data. Never replace absent default with an invented 100%.
    let defaultFactor: Double?
    let expiresAt: Int
    let providerInstanceID: UUID
    let windowID: Int
    let tabID: Int
    let mode: String
    let scope: String
    fileprivate(set) var lastConfirmedFactor: Double
    fileprivate(set) var binding: UUID?
    fileprivate(set) var writing = false
    fileprivate(set) var ended = false
    fileprivate var consumed = Set<UUID>()
    fileprivate init(proof: TabZoomProof, reply: TabZoomReply) {
        self.proof = proof; originalFactor = reply.factor!; defaultFactor = reply.defaultFactor
        expiresAt = reply.expiresAt!; providerInstanceID = reply.providerInstanceID!
        windowID = reply.windowID!; tabID = reply.tabID!; mode = reply.mode!; scope = reply.scope!
        lastConfirmedFactor = originalFactor; binding = reply.providerBinding
    }
}

@MainActor final class ChromeTabZoom {
    typealias Scheduler = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
    static let capabilities: Set<String> = ["tabZoomV1", "hostTabZoomV1", "relayTabZoomV1"]
    enum InspectResult { case ready(TabZoomChain), unavailable(String) }
    enum SetResult: Equatable { case confirmed(Double, changed: Bool), refused(String), uncertain(String) }
    private struct Pending {
        let action: String
        let issuedAt: Int
        let proof: TabZoomProof
        let chain: TabZoomChain?
        let requested: Double?
        let inspect: ((InspectResult) -> Void)?
        let set: ((SetResult) -> Void)?
        var cancel: () -> Void = {}
    }
    private let transport: TabZoomTransport
    private let now: () -> Int
    private let schedule: Scheduler
    private let makeID: () -> UUID
    private let currentProof: (pid_t) -> TabZoomProof?
    private let frontmost: () -> pid_t?
    private var pending: [UUID: Pending] = [:]
    // Do not evict a still-fresh request ID to make room for another write.
    private var used: [UUID: Int] = [:]
    var pendingCount: Int { pending.count }

    init(transport: TabZoomTransport, now: @escaping () -> Int,
         schedule: @escaping Scheduler, makeID: @escaping () -> UUID = UUID.init,
         frontmost: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         proof: @escaping (pid_t) -> TabZoomProof? = TabZoomProof.live) {
        self.transport = transport; self.now = now; self.schedule = schedule; self.makeID = makeID
        self.currentProof = proof; self.frontmost = frontmost
        transport.onReply = { [weak self] in self?.receive($0) }
    }
    func proof(for pid: pid_t) -> TabZoomProof? { currentProof(pid) }
    private func valid(_ proof: TabZoomProof) -> Bool {
        proof.pid > 0 && proof.launchedAt.isFinite && proof.launchedAt > 0 && proof.counters.count == 4
            && frontmost() == proof.pid && currentProof(proof.pid) == proof
    }
    private func id(at time: Int) -> UUID? {
        used = used.filter { $0.value >= time }
        let id = makeID()
        guard time >= 0, time <= Int.max - 2500, used.count < 64, pending.count < 64,
              used[id] == nil, pending[id] == nil else { return nil }
        used[id] = time + 2500
        return id
    }
    func inspect(_ proof: TabZoomProof, completion: @escaping (InspectResult) -> Void) {
        let time = now()
        guard valid(proof), let id = id(at: time) else { completion(.unavailable("caller-context")); return }
        let entry = Pending(action: "inspect", issuedAt: time, proof: proof, chain: nil, requested: nil, inspect: completion, set: nil)
        send(id, entry, extra: [:])
    }
    func set(_ chain: TabZoomChain, factor: Double, willAttempt: () -> Bool = { true }, completion: @escaping (SetResult) -> Void) {
        guard !chain.ended, !chain.writing, let binding = chain.binding else { completion(.refused("no-continuation")); return }
        let time = now()
        guard time <= chain.expiresAt, valid(chain.proof), factor.isFinite, TabZoomValues.supported.contains(factor),
              let id = id(at: time) else {
            chain.ended = true; chain.binding = nil; completion(.refused("caller-context")); return
        }
        // Full valid parameter and the original native proof are checked before the cue/attempt.
        // Found and fixed by GPT-6.1 Sol: an unsupported target must not sound like a dispatch.
        guard willAttempt() else {
            chain.ended = true; chain.binding = nil; completion(.refused("caller-admission")); return
        }
        chain.binding = nil; chain.consumed.insert(binding); chain.writing = true
        send(id, Pending(action: "set", issuedAt: time, proof: chain.proof, chain: chain, requested: factor,
                         inspect: nil, set: completion),
             extra: ["providerBinding": binding.uuidString, "expectedFactor": chain.lastConfirmedFactor, "factor": factor])
    }
    private func send(_ id: UUID, _ entry: Pending, extra: [String: Any]) {
        var fields: [String: Any] = ["protocolVersion": 1, "requestId": id.uuidString, "action": entry.action,
            "issuedAt": entry.issuedAt, "chromePID": Int(entry.proof.pid), "chromeLaunchedAt": entry.proof.launchedAt,
            "inputCounters": entry.proof.counters.map { NSNumber(value: $0) }]
        fields.merge(extra) { $1 }
        guard let data = try? JSONSerialization.data(withJSONObject: fields), let payload = String(data: data, encoding: .utf8) else {
            entry.chain?.ended = true; entry.chain?.writing = false
            entry.inspect?(.unavailable("encode")); entry.set?(.refused("encode")); return
        }
        // Register before posting: an injected or very fast reply must not disappear.
        pending[id] = entry
        let cancel = schedule(entry.action == "inspect" ? 1.5 : 5) { [weak self] in
            guard let entry = self?.pending.removeValue(forKey: id) else { return }
            entry.chain?.ended = true; entry.chain?.writing = false
            entry.inspect?(.unavailable("no-reply")); entry.set?(.uncertain("no-reply"))
        }
        if pending[id] != nil { pending[id]?.cancel = cancel; transport.post(payload: payload) } else { cancel() }
    }
    private func receive(_ payload: String) {
        guard let reply = TabZoomReply(payload), let entry = pending[reply.requestID], entry.action == reply.action else { return }
        pending[reply.requestID] = nil; entry.cancel()
        if let completion = entry.inspect {
            guard reply.state == .ok, reply.stage == .inspect, reply.confirmed, !reply.attempted, !reply.changed,
                  Self.capabilities.isSubset(of: reply.capabilities), reply.providerBinding != nil,
                  reply.providerInstanceID != nil, reply.windowID != nil, reply.tabID != nil,
                  let factor = reply.factor, TabZoomValues.supported.contains(factor), reply.mode == "automatic",
                  ["per-tab", "per-origin"].contains(reply.scope ?? ""), reply.expiresAt == entry.issuedAt + 2500,
                  now() <= entry.issuedAt + 2500, valid(entry.proof),
                  reply.defaultFactor.map({ $0 > 0 }) ?? true else { completion(.unavailable(reply.reason)); return }
            completion(.ready(TabZoomChain(proof: entry.proof, reply: reply))); return
        }
        guard let chain = entry.chain, let requested = entry.requested, let completion = entry.set else { return }
        chain.writing = false
        func uncertain(_ reason: String) { chain.ended = true; chain.binding = nil; completion(.uncertain(reason)) }
        if (reply.state == .rejected || reply.state == .unavailable), !reply.attempted, !reply.confirmed, !reply.changed,
           reply.stage == .prewrite { chain.ended = true; completion(.refused(reply.reason)); return }
        if reply.state == .uncertain || (reply.state != .ok && reply.attempted) {
            uncertain(reply.reason); return
        }
        guard reply.state == .ok, reply.confirmed,
              Self.capabilities.isSubset(of: reply.capabilities), reply.providerInstanceID == chain.providerInstanceID,
              reply.windowID == chain.windowID, reply.tabID == chain.tabID, reply.mode == chain.mode,
              reply.scope == chain.scope, reply.defaultFactor == chain.defaultFactor,
              reply.expiresAt == chain.expiresAt, now() <= chain.expiresAt, valid(chain.proof),
              let actual = reply.factor, TabZoomValues.equal(actual, requested),
              let successor = reply.providerBinding, !chain.consumed.contains(successor) else { uncertain("unverified-result"); return }
        if reply.changed {
            guard reply.attempted, reply.stage == .readback, let previous = reply.previousFactor,
                  TabZoomValues.equal(previous, chain.lastConfirmedFactor),
                  reply.requestedFactor.map({ TabZoomValues.equal($0, requested) }) == true else { uncertain("unverified-write"); return }
        } else {
            guard !reply.attempted, reply.stage == .prewrite,
                  TabZoomValues.equal(actual, chain.lastConfirmedFactor) else { uncertain("unverified-noop"); return }
        }
        chain.lastConfirmedFactor = actual; chain.binding = successor
        completion(.confirmed(actual, changed: reply.changed))
    }
}

// What one spoken zoom occurrence asks for. Every form is computed from the factor the occurrence
// first inspected (`originalFactor`), so a streaming revision (“Zoom in” → “Zoom in twenty” →
// “Zoom in twenty five”) re-targets from that original, never from its own last step.
// Ethan's contract (8 December 2026): relative “Zoom in N” = current × (1 + N/100), absolute
// “Set zoom N” / “Zoom N” = exactly N%, unnumbered = one normal step, “N times” = N normal steps.
// — Claude Opus 5.5
enum ZoomRequest: Equatable {
    case steps(ZoomDirection, Int)
    case percent(ZoomDirection, Int)
    case absolute(Int)

    // The receipt's target text: the argument as heard, never a computed result.
    var receiptTarget: String {
        switch self {
        // Steps keep the existing zoom receipt (no target; the scheduler shows “N of M”).
        case .steps: return ""
        case .percent(_, let value), .absolute(let value): return "\(value)%"
        }
    }
    // Only these forms need an exact read and set; an unnumbered step can fall back to the
    // native shortcut when the Bridge is unavailable before any write.
    var needsExactZoom: Bool { if case .steps = self { return false } else { return true } }
    // Diagnostics: the form only, never the spoken words.
    var diagnostic: String {
        switch self {
        case .steps: return "steps"
        case .percent: return "percent"
        case .absolute: return "absolute"
        }
    }
}

// Chrome's own zoom arithmetic, from Chromium's source (fetched 8 December 2026):
// third_party/blink/common/page/page_zoom.cc `kPresetBrowserZoomFactorsArray`,
// kMinimum/MaximumBrowserZoomFactor 0.25 / 5.0 (desktop), and `ZoomValuesEqual` (0.001 epsilon on
// zoom LEVELS, level = log(factor) / log(1.2)); components/zoom/page_zoom.cc `PageZoom::Zoom`
// steps to the next preset strictly beyond the current level, with the default level added to
// the presets. A step here therefore lands where Chrome's own Zoom In/Out menu step would.
// — Claude Opus 5.5
enum ChromeZoomMath {
    static let presets: [Double] = [0.25, 1 / 3.0, 0.5, 2 / 3.0, 0.75, 0.8, 0.9, 1.0, 1.1,
                                    1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0, 5.0]
    // The Bridge integration's explicit supported range (TAB_ZOOM.md), which matches desktop
    // Chrome's own limits. Not a claim about every Chrome API surface.
    static let range = ZoomAmount.supportedChromeFactors
    static func level(_ factor: Double) -> Double { log(factor) / log(1.2) }
    static func equal(_ a: Double, _ b: Double) -> Bool { abs(level(a) - level(b)) <= 0.001 }
    static func ladder(default defaultFactor: Double) -> [Double] {
        var values = presets
        if defaultFactor.isFinite, defaultFactor > 0, !values.contains(where: { equal($0, defaultFactor) }) { values.append(defaultFactor) }
        return values.sorted()
    }
    // nil: already at the end of the ladder (Chrome's own step does nothing there).
    static func step(from current: Double, _ direction: ZoomDirection, default defaultFactor: Double) -> Double? {
        let values = ladder(default: defaultFactor)
        switch direction {
        case .zoomIn: return values.first { $0 > current && !equal($0, current) }
        case .zoomOut: return values.last { $0 < current && !equal($0, current) }
        }
    }
    static func percent(_ factor: Double) -> Int { Int((factor * 100).rounded()) }
    // Report the actual proportional result, including e.g.125% ×1.03 =128.75%.
    // Rounding that to129% would hide the value the browser really confirmed. — GPT-6.1 Sol
    static func percentText(_ factor: Double) -> String {
        String(format: "%.6f", factor * 100)
            .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
    }

    enum Target: Equatable {
        case factor(Double)
        // The computed factor, as a whole percent, outside the supported range: never clamped.
        case outOfRange(Double)
        // An unnumbered step at the end of Chrome's ladder.
        case atLimit(ZoomDirection)
        case defaultUnavailable
    }
    static func target(_ request: ZoomRequest, original: Double, default defaultFactor: Double?) -> Target {
        let factor: Double
        switch request {
        case .steps(let direction, let count):
            guard let defaultFactor else { return .defaultUnavailable }
            var current = original
            for _ in 0 ..< max(count, 1) {
                // Like N presses of Chrome's own step: the remaining steps at the end do nothing.
                guard let next = step(from: current, direction, default: defaultFactor) else { break }
                current = next
            }
            return equal(current, original) ? .atLimit(direction) : .factor(current)
        case .percent(let direction, let value):
            factor = original * (1 + Double(direction == .zoomIn ? value : -value) / 100)
        case .absolute(let value):
            factor = Double(value) / 100
        }
        // Six decimals keep floating-point noise out of the wire value; Chrome compares levels to
        // 0.001 anyway. Never clamp: an unreachable request is refused truthfully.
        let rounded = (factor * 1_000_000).rounded() / 1_000_000
        guard rounded.isFinite, rounded >= range.lowerBound - 1e-9, rounded <= range.upperBound + 1e-9 else {
            return .outOfRange(rounded.isFinite ? max(rounded * 100, 0) : .infinity)
        }
        return .factor(min(max(rounded, range.lowerBound), range.upperBound))
    }
}


// User-visible results, one place. The wording follows the product-copy guide's status patterns.
// — Claude Opus 5.5
enum ChromeZoomWording {
    static func confirmed(_ factor: Double, changed: Bool) -> String {
        changed ? "Chrome zoom is now \(ChromeZoomMath.percentText(factor))%" : "Chrome zoom is already \(ChromeZoomMath.percentText(factor))%"
    }
    static func atLimit(_ direction: ZoomDirection) -> String {
        direction == .zoomIn ? "Chrome is already zoomed in as far as it goes." : "Chrome is already zoomed out as far as it goes."
    }
    static func outOfRange(_ percent: Double) -> String {
        "Chrome zoom can be 25% to 500%, so \(ChromeZoomMath.percentText(percent / 100))% wasn't set."
    }
    static func unavailable(_ request: ZoomRequest) -> String {
        "Can't read Chrome's zoom, so \(spoken(request)) wasn't sent."
    }
    static let refused = "Couldn’t verify the Chrome tab, so its zoom wasn’t changed."
    static let uncertain = "Chrome's zoom may have changed. Check the page."
    static let revisionRefused = "The first zoom changed. Couldn’t verify the tab for the new amount."
    static func spoken(_ request: ZoomRequest) -> String {
        switch request {
        case .steps(let direction, let count): return count > 1 ? "\(direction.title) \(count) times" : direction.title
        case .percent(let direction, let value): return "\(direction.title) \(value)%"
        case .absolute(let value): return "zoom \(value)%"
        }
    }
}

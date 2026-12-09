// Real wire client, manual clock/scheduler and recording transport. No DNC, browser, keys or audio.
// Covers the actual typed Bridge24 contract and unknown write outcomes. — GPT-6.1 Sol
import Foundation

@MainActor final class ZoomWireHarness {
    final class Transport: TabZoomTransport {
        var onReply: (@MainActor (String) -> Void)?
        var posted: [[String: Any]] = []
        var immediate: (([String: Any]) -> [String: Any])?
        func post(payload: String) {
            let request = try! JSONSerialization.jsonObject(with: Data(payload.utf8)) as! [String: Any]
            posted.append(request)
            if let immediate { reply(immediate(request)) }
        }
        func reply(_ fields: [String: Any]) {
            onReply?(String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self))
        }
    }
    var time = 10_000
    var front: pid_t? = 77
    var proof: TabZoomProof? = .init(pid: 77, launchedAt: 1234.5, counters: [1, 2, 3, 4])
    let transport = Transport()
    let provider = UUID()
    var timers: [UUID: @MainActor () -> Void] = [:]
    var id: UUID?
    lazy var client = ChromeTabZoom(transport: transport, now: { self.time }, schedule: { _, action in
        let id = UUID(); self.timers[id] = action
        return { self.timers[id] = nil }
    }, makeID: { self.id ?? UUID() }, frontmost: { self.front }, proof: { _ in self.proof })
    func fire() { let actions = Array(timers.values); timers.removeAll(); actions.forEach { $0() } }
    func response(_ request: [String: Any], changed: Bool = false, factor: Double = 1.25) -> [String: Any] {
        let action = request["action"] as! String
        var value: [String: Any] = ["protocolVersion": 1, "requestId": request["requestId"]!, "action": action,
            "state": "ok", "reason": "inspected", "stage": action == "inspect" ? "inspect" : changed ? "readback" : "prewrite",
            "attempted": changed, "confirmed": true, "changed": changed,
            "capabilities": Array(ChromeTabZoom.capabilities), "providerBinding": UUID().uuidString,
            "providerInstanceID": provider.uuidString, "windowID": 3, "tabID": 4, "factor": factor,
            "mode": "automatic", "scope": "per-origin", "bindingExpiresAt": 12_500]
        if changed { value["previousFactor"] = request["expectedFactor"]; value["requestedFactor"] = request["factor"] }
        return value
    }
    func chain(_ edits: ([String: Any]) -> [String: Any] = { $0 }) -> TabZoomChain? {
        var result: TabZoomChain?
        client.inspect(proof!) { if case .ready(let value) = $0 { result = value } }
        transport.reply(edits(response(transport.posted.last!)))
        return result
    }
}

@main enum ChromeTabZoomWireTests {
    @MainActor static func main() {
        var count = 0, failed = 0
        func check(_ value: @autoclosure () -> Bool, _ why: String) {
            count += 1; if !value() { failed += 1; print("FAIL: " + why) }
        }
        let h = ZoomWireHarness()
        guard let chain = h.chain() else { fatalError("Fixture inspection failed") }
        check(chain.originalFactor == 1.25 && chain.defaultFactor == nil, "Absent actual default is not invented")
        check(chain.providerInstanceID == h.provider && chain.windowID == 3 && chain.tabID == 4, "Actual provider/tab/window are bound")
        let inspect = h.transport.posted[0]
        check(Set(inspect.keys) == ["protocolVersion", "requestId", "action", "issuedAt", "chromePID", "chromeLaunchedAt", "inputCounters"], "Exact inspect schema")
        var outcomes: [ChromeTabZoom.SetResult] = []
        h.client.set(chain, factor: 1.5) { outcomes.append($0) }
        let set = h.transport.posted.last!
        check(Set(set.keys).count == 10 && set["expectedFactor"] as? Double == 1.25 && set["factor"] as? Double == 1.5, "Typed set and expected factor")
        check(set["chromePID"] as? Int == 77 && set["chromeLaunchedAt"] as? Double == 1234.5 && set["inputCounters"] as? [Int] == [1,2,3,4], "Original native proof unchanged")
        h.client.set(chain, factor: 1.75) { outcomes.append($0) }
        check(h.transport.posted.count == 2 && outcomes == [.refused("no-continuation")], "Unsettled write never posts twice")
        h.transport.reply(h.response(set, changed: true, factor: 1.5))
        check(outcomes.last == .confirmed(1.5, changed: true) && chain.originalFactor == 1.25, "Readback preserves original proportional baseline")
        h.time = 10_900
        h.client.set(chain, factor: 1) { outcomes.append($0) }
        let revised = h.transport.posted.last!
        check(revised["expectedFactor"] as? Double == 1.5 && revised["requestId"] as? String != set["requestId"] as? String, "Revision uses last own confirmation and new request")
        check(revised["providerBinding"] as? String != set["providerBinding"] as? String && chain.expiresAt == 12_500, "Successor is one-use under original expiry")
        h.transport.reply(h.response(revised, changed: true, factor: 1))
        h.transport.reply(h.response(revised, changed: true, factor: 1))
        check(outcomes.count == 3, "Duplicate result never completes twice")

        // A valid caller admission is the last boundary before an actual transport attempt.
        let denied = ZoomWireHarness(); let deniedChain = denied.chain()!; var deniedResult: ChromeTabZoom.SetResult?
        var admissions = 0
        denied.client.set(deniedChain, factor: 1.5, willAttempt: { admissions += 1; return false }) { deniedResult = $0 }
        check(admissions == 1 && denied.transport.posted.count == 1, "Rejected caller admission never posts a write")
        check(deniedResult == .refused("caller-admission") && deniedChain.ended, "Rejected admission ends continuation authority")
        let invalidAmount = ZoomWireHarness(); let invalidChain = invalidAmount.chain()!
        invalidAmount.client.set(invalidChain, factor: 6, willAttempt: { admissions += 1; return true }) { _ in }
        check(admissions == 1 && invalidAmount.transport.posted.count == 1, "Invalid amount never reaches cue admission")

        // Complete success must retain every provider identity and original deadline.
        let invalidInspect: [(String, Any?)] = [("providerInstanceID", nil), ("windowID", nil), ("tabID", true),
            ("bindingExpiresAt", 15_000), ("mode", "manual"), ("scope", "unknown"), ("factor", 6),
            ("confirmed", 1), ("stage", "readback"), ("attempted", true), ("changed", true),
            ("providerBinding", "invalid"), ("defaultZoomFactor", -1),
            ("capabilities", ["tabZoomV1", "hostTabZoomV1"])]
        for (key, value) in invalidInspect {
            let t = ZoomWireHarness(); let result = t.chain { input in var x=input; x[key]=value; return x }
            check(result == nil, "Invalid inspection authority: " + key); t.fire()
        }
        let invalidSet: [(String, Any?)] = [("providerInstanceID", UUID().uuidString), ("windowID", 5), ("tabID", 6),
            ("bindingExpiresAt", 13_000), ("mode", "manual"), ("scope", "per-tab"), ("defaultZoomFactor", 1),
            ("factor", 1.4), ("previousFactor", 1), ("requestedFactor", 1.4), ("providerBinding", nil),
            ("capabilities", ["tabZoomV1"]), ("stage", "prewrite"), ("attempted", false)]
        for (key, value) in invalidSet {
            let t = ZoomWireHarness(); let c = t.chain()!; var result: ChromeTabZoom.SetResult?
            t.client.set(c, factor: 1.5) { result = $0 }
            var reply = t.response(t.transport.posted.last!, changed: true, factor: 1.5); reply[key] = value
            t.transport.reply(reply); t.fire()
            if case .uncertain = result {} else { check(false, "Invalid set authority: " + key) }
            check(c.ended && c.binding == nil && t.client.pendingCount == 0, "Invalid write never leaves continuation: " + key)
        }
        do {
            let t = ZoomWireHarness(); let c=t.chain()!; var result: ChromeTabZoom.SetResult?
            t.client.set(c, factor: 1.25) { result=$0 }; t.transport.reply(t.response(t.transport.posted.last!))
            check(result == .confirmed(1.25, changed: false) && c.binding != nil, "Confirmed no-op can continue without write")
            t.time = 12_501; t.client.set(c, factor: 1.5) { result=$0 }
            check(t.transport.posted.count == 2 && c.ended, "Original expiry never extends on no-op")
        }
        do {
            let t=ZoomWireHarness();let c=t.chain()!;var result:ChromeTabZoom.SetResult?
            t.client.set(c, factor: 1.5) {result=$0};let request=t.transport.posted.last!
            t.fire();check(result == .uncertain("no-reply") && c.ended, "Missing set reply is uncertain")
            t.transport.reply(t.response(request,changed:true,factor:1.5));t.client.set(c,factor:1){result=$0}
            check(t.transport.posted.count == 2 && result == .refused("no-continuation"), "Late reply grants no retry")
        }
        for changedContext in [false, true] {
            let t=ZoomWireHarness();let c=t.chain()!;var result:ChromeTabZoom.SetResult?
            t.client.set(c,factor:1.5){result=$0};let request=t.transport.posted.last!
            if changedContext {t.proof = .init(pid:77,launchedAt:1234.5,counters:[1,3,3,4])}
            else {t.time=12_501}
            t.transport.reply(t.response(request,changed:true,factor:1.5))
            if case .uncertain = result {} else {check(false,"Post-write changed context stays uncertain")}
            check(c.ended && c.binding == nil,"Expired or input-changed confirmation grants no continuation")
        }
        for state in ["rejected", "unavailable", "uncertain"] {
            let t=ZoomWireHarness();let c=t.chain()!;var result:ChromeTabZoom.SetResult?
            t.client.set(c,factor:1.5){result=$0}
            var reply=t.response(t.transport.posted.last!);reply["state"]=state;reply["confirmed"]=false
            reply["attempted"]=state=="uncertain";reply["stage"]=state=="uncertain" ? "write":"prewrite"
            t.transport.reply(reply)
            if state=="uncertain" {check(result == .uncertain("inspected"),"Possibly written is uncertain")}
            else {check(result == .refused("inspected"),"Explicit prewrite refusal stays distinct")}
            check(c.ended && c.binding == nil,"No authority survives refusal or uncertainty")
        }
        for factor in [Double.nan, Double.infinity, 0.24, 5.01] {
            let t=ZoomWireHarness();let c=t.chain()!
            t.client.set(c,factor:factor){_ in}
            check(t.transport.posted.count==1 && c.ended,"Invalid desired factor never reaches native transport")
        }
        for change in 0..<3 {
            let t=ZoomWireHarness();let c=t.chain()!;var result:ChromeTabZoom.SetResult?
            if change==0 {t.front=78}
            if change==1 {t.proof = .init(pid:77,launchedAt:1235,counters:[1,2,3,4])}
            if change==2 {t.proof = .init(pid:77,launchedAt:1234.5,counters:[2,2,3,4])}
            t.client.set(c,factor:1.5){result=$0}
            check(t.transport.posted.count==1 && result == .refused("caller-context"), "Changed native proof refuses before post")
        }
        do {
            let t=ZoomWireHarness(); t.id=UUID(); var results=0
            for _ in 0..<2 {t.client.inspect(t.proof!){_ in results += 1}}
            check(t.transport.posted.count==1 && results==1, "Duplicate request ID is never reused")
            t.fire();check(results==2,"Original unresolved request finishes once")
        }
        do {
            let t=ZoomWireHarness();var results=0
            for _ in 0..<65 {t.client.inspect(t.proof!){_ in results += 1}}
            check(t.transport.posted.count==64 && results==1,"Fresh 64-request guard refuses overflow")
            t.fire();check(results==65 && t.client.pendingCount==0,"All finite requests settle")
        }
        do {
            let t=ZoomWireHarness(); t.transport.immediate={ t.response($0) }; var ready=false
            t.client.inspect(t.proof!){if case .ready=$0 {ready=true}}
            check(ready && t.client.pendingCount==0,"Synchronous reply is registered before post")
        }
        print("Passed \(count - failed) of \(count) tab-zoom wire checks")
        if failed > 0 {exit(1)}
    }
}

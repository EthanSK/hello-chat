// OI-178/OI-186 (Chrome Zoom): cross-contract check between H Chat's real tab-zoom client and
// Agent Flow Bridge's real wire types. It is compiled only by the qualification runner, beside a
// pinned copy of the Bridge's shared/AgentFlowBridgeShared.swift (plus the two files that file
// needs), because the Bridge source lives in another owner's repository and is never edited or
// vendored here. Requests that H Chat actually encodes go through the Bridge's own
// `HelloChatTabZoom.decodeRequest`; results that the Bridge's own `Result` encoder produces go
// through H Chat's strict `TabZoomReply`. No notification is posted, no Chrome is queried, no input
// is read. — Claude Opus 5.5
import AppKit
import Foundation

@MainActor final class CapturingTabZoomTransport: TabZoomTransport {
    var onReply: (@MainActor (String) -> Void)?
    var payloads: [String] = []
    func post(payload: String) { payloads.append(payload) }
}

@main enum ChromeTabZoomBridgeContract {
    @MainActor static func main() {
        var checks = 0
        func check(_ condition: Bool, _ label: String) {
            checks += 1
            if !condition { print("FAIL: \(label)"); exit(1) }
        }
        func bridgeDecode(_ payload: String) -> HelloChatTabZoom.Request? {
            HelloChatTabZoom.decodeRequest(Notification(name: HelloChatTabZoom.request, userInfo: ["payload": payload]))
        }
        func bridgeEncode(_ result: HelloChatTabZoom.Result) -> String {
            String(decoding: try! JSONEncoder().encode(result), as: UTF8.self)
        }
        check(HelloChatTabZoom.request.rawValue == DistributedTabZoomTransport.request.rawValue, "same request notification name")
        check(HelloChatTabZoom.reply.rawValue == DistributedTabZoomTransport.reply.rawValue, "same reply notification name")
        check(Set([HelloChatTabZoom.workerCapability, HelloChatTabZoom.hostCapability, HelloChatTabZoom.relayCapability])
              == ChromeTabZoom.capabilities, "same three required capabilities")
        check(HelloChatTabZoom.maximumAge == 2500, "the original 2500 ms binding window")

        let transport = CapturingTabZoomTransport()
        let proof = TabZoomProof(pid: 123, launchedAt: 1234.5, counters: [1, 2, 3, UInt32.max])
        let client = ChromeTabZoom(transport: transport, now: { 10_000 }, schedule: { _, _ in {} },
                                   frontmost: { 123 }, proof: { _ in proof })
        var chain: TabZoomChain?
        client.inspect(proof) { if case .ready(let ready) = $0 { chain = ready } }
        guard let inspect = transport.payloads.last.flatMap(bridgeDecode) else { print("FAIL: Bridge refused H Chat's inspect"); exit(1) }
        check(inspect.action == .inspect && inspect.isValid && inspect.isFresh(now: 10_000), "H Chat's inspect is a valid Bridge request")
        check(inspect.chromePID == 123 && inspect.chromeLaunchedAt == 1234.5 && inspect.inputCounters == [1, 2, 3, UInt32.max],
              "the frozen proof survives the wire exactly, including a full UInt32 counter")

        var reply = HelloChatTabZoom.Result(requestId: inspect.requestId, action: .inspect, state: .ok, reason: "ok", stage: .inspect)
        reply.confirmed = true
        reply.capabilities = [HelloChatTabZoom.workerCapability, HelloChatTabZoom.hostCapability, HelloChatTabZoom.relayCapability]
        reply.providerBinding = UUID().uuidString; reply.providerInstanceID = UUID().uuidString
        reply.windowID = 1; reply.tabID = 2; reply.factor = 1.25; reply.mode = "automatic"; reply.scope = "per-origin"
        reply.defaultZoomFactor = 1; reply.bindingExpiresAt = inspect.issuedAt + HelloChatTabZoom.maximumAge
        transport.onReply?(bridgeEncode(reply))
        guard let chain else { print("FAIL: H Chat refused the Bridge's inspect result"); exit(1) }
        check(chain.originalFactor == 1.25 && chain.expiresAt == 12_500, "the Bridge's inspect result is a ready chain")

        var settled: ChromeTabZoom.SetResult?
        client.set(chain, factor: 1.5) { settled = $0 }
        guard let set = transport.payloads.last.flatMap(bridgeDecode) else { print("FAIL: Bridge refused H Chat's set"); exit(1) }
        check(set.action == .set && set.isValid, "H Chat's set is a valid Bridge request")
        check(set.providerBinding == reply.providerBinding && set.expectedFactor == 1.25 && set.factor == 1.5,
              "binding, expected and requested factors as scale units")
        check(set.requestId != inspect.requestId && set.inputCounters == inspect.inputCounters, "new ID, same proof")

        var confirmed = HelloChatTabZoom.Result(requestId: set.requestId, action: .set, state: .ok, reason: "ok", stage: .readback)
        confirmed.attempted = true; confirmed.confirmed = true; confirmed.changed = true
        confirmed.capabilities = reply.capabilities; confirmed.factor = 1.5; confirmed.previousFactor = 1.25; confirmed.requestedFactor = 1.5
        // The released Bridge24 encoder returns the same provider/context and original expiry.
        confirmed.providerInstanceID = reply.providerInstanceID
        confirmed.windowID = reply.windowID; confirmed.tabID = reply.tabID
        confirmed.mode = reply.mode; confirmed.scope = reply.scope
        confirmed.defaultZoomFactor = reply.defaultZoomFactor
        confirmed.bindingExpiresAt = reply.bindingExpiresAt
        confirmed.providerBinding = UUID().uuidString
        transport.onReply?(bridgeEncode(confirmed))
        check(settled == .confirmed(1.5, changed: true), "the Bridge's confirmed set is H Chat's confirmed result")

        settled = nil
        client.set(chain, factor: 1.75) { settled = $0 }
        guard let revision = transport.payloads.last.flatMap(bridgeDecode) else { print("FAIL: Bridge refused the revision"); exit(1) }
        check(revision.providerBinding == confirmed.providerBinding && revision.expectedFactor == 1.5, "a revision uses the successor")
        let refusal = HelloChatTabZoom.Result.refusal(revision, "native-context-changed")
        transport.onReply?(bridgeEncode(refusal))
        check(settled == .refused("native-context-changed"), "the Bridge's prewrite refusal is H Chat's refusal")

        // Out-of-range values are refused by H Chat before any request; the Bridge agrees.
        var outside = set
        outside.factor = 5.01
        check(!outside.isValid, "the Bridge refuses beyond 500% too")
        print("ChromeTabZoomBridgeContract: \(checks) checks passed")
    }
}

// Production observer with inert native status/read/notification ports. No
// Automation, distributed registration, Spotify or browser action. — GPT-6.1 Sol
import Foundation

@main enum VideoMusicObservationTests {
    @MainActor final class Harness {
        var now = 10_000
        let bridge = VideoMusicBridgeIdentity(instance: UUID().uuidString, pid: 4242)!
        var live = true
        var probes: [@MainActor (VideoMusicBridgeIdentity?) -> Void] = []
        var reads: [(Int, @MainActor (VideoMusicObservation.Snapshot) -> Void)] = []
        var published: [[String: Any]] = []
        lazy var observer = VideoMusicObservation(observerPID: 4321, access: .init(now: { self.now }, probe: {
            self.probes.append($0)
        }, bridgeIsCurrent: { $0 == self.bridge && self.live }, read: {
            self.reads.append(($0, $1))
        }, publish: { self.published.append($0) }))
        func probe(_ identity: VideoMusicBridgeIdentity? = nil, available: Bool = true) {
            probes.removeFirst()(available ? identity ?? bridge : nil)
        }
        func read(state: VideoMusicObservation.State = .paused, fingerprint: String? = String(repeating: "a", count: 64), observedAt: Int? = nil) {
            reads.removeFirst().1(.init(state: state, fingerprint: fingerprint, observedAt: observedAt ?? now))
        }
        func request(id: UUID = UUID(), expires: Int = 12_500, purpose: String = "play") -> [AnyHashable: Any] {
            ["protocolVersion": 1, "requestId": id.uuidString, "bridgeInstanceId": bridge.instance.uuidString,
             "bridgePid": Int(bridge.pid), "issuedAt": 10_000, "expiresAt": expires,
             "purpose": purpose, "playRequestId": UUID().uuidString]
        }
        func seed() { observer.setEnabled(true); probe(); read() }
    }
    @MainActor static func main() {
        var checks = 0
        func check(_ result: Bool, _ reason: String) { precondition(result, reason); checks += 1 }
        let off = Harness()
        off.observer.receive(off.request()); off.observer.providerChanged()
        check(off.probes.isEmpty && off.reads.isEmpty, "Off has no status or provider read")
        off.observer.setEnabled(true); off.probe(available: false)
        check(off.reads.isEmpty && off.published.isEmpty, "Old/unavailable bridge never grants a Spotify read")

        let h = Harness(); h.seed()
        let seed = h.published[0]
        check(seed["state"] as? String == "paused" && seed["observationSequence"] as? Int == 0, "Initial bounded seed")
        check(seed["observerPid"] as? Int == 4321 && seed["bridgeInstanceId"] as? String == h.bridge.instance.uuidString, "Exact observer and bridge identity")
        check(seed["requestId"] == nil, "Proactive seed does not invent a request")
        check(Set(seed.keys) == ["protocolVersion", "bridgeInstanceId", "observerInstanceId", "observerPid", "observationSequence", "observedAt", "state", "spotifyFingerprint"], "Only anonymized schema fields leave the reader")
        let id = UUID(), request = h.request(id: id)
        h.observer.receive(request); h.observer.receive(request)
        check(h.probes.count == 1 && h.reads.isEmpty, "One fresh status for one nonce, duplicate ignored")
        h.probe(); check(h.reads.count == 1 && h.reads[0].0 == 12_500, "Original request expiry bounds the read")
        h.now = 10_020; h.read()
        check(h.published.last?["requestId"] as? String == id.uuidString, "Same request ID echoed")
        check(h.published.last?["observationSequence"] as? Int == 0, "A correlated read is not a provider change")
        check(h.published.last?["observedAt"] as? Int == 10_020, "Timestamp belongs to actual queued read")

        let burst = Harness(); burst.observer.setEnabled(true)
        for _ in 0..<10 { burst.observer.providerChanged() }
        check(burst.probes.count == 1, "A burst does not make ten concurrent status requests")
        burst.probe(); burst.read()
        check(burst.published.isEmpty && burst.probes.count == 1, "Changed-during-read proof is dropped, one follow-up remains")
        burst.probe(); burst.read()
        check(burst.published.count == 1 && burst.published[0]["observationSequence"] as? Int == 10, "Coalesced changes retain a visible sequence gap")

        let disabled = Harness(); disabled.observer.setEnabled(true); disabled.observer.setEnabled(false); disabled.probe()
        check(disabled.reads.isEmpty, "Turning off while status waits prevents provider read")
        disabled.observer.setEnabled(true); disabled.probe(); disabled.observer.setEnabled(false); disabled.read()
        check(disabled.published.isEmpty, "Turning off while reading prevents publication")
        disabled.seed()
        check(disabled.published.count == 1, "Re-enable performs one new lifetime seed")

        let stale = Harness(); stale.seed(); stale.observer.receive(stale.request(expires: 10_050)); stale.probe()
        stale.now = 10_050; stale.read()
        check(stale.published.count == 1, "No late correlated reply after original expiry")
        let changed = Harness(); changed.seed(); changed.observer.receive(changed.request())
        changed.probe(VideoMusicBridgeIdentity(instance: UUID().uuidString, pid: changed.bridge.pid)!)
        check(changed.reads.isEmpty, "Request's instance must match fresh status, not just its PID")
        let dead = Harness(); dead.observer.setEnabled(true); dead.live = false; dead.probe()
        check(dead.reads.isEmpty, "Dead bridge prevents the native provider read")
        let diesDuringRead = Harness(); diesDuringRead.observer.setEnabled(true); diesDuringRead.probe()
        diesDuringRead.live = false; diesDuringRead.read()
        check(diesDuringRead.published.isEmpty, "Dead/replaced bridge prevents later publication")

        let unknown = Harness(); unknown.observer.setEnabled(true); unknown.probe(); unknown.read(state: .unknown, fingerprint: nil)
        check(unknown.published[0]["state"] as? String == "unknown" && unknown.published[0]["spotifyFingerprint"] == nil, "Unreadable source is honestly unknown")
        let noIdentity = Harness(); noIdentity.observer.setEnabled(true); noIdentity.probe(); noIdentity.read(state: .playing, fingerprint: "bad")
        check(noIdentity.published[0]["state"] as? String == "unknown", "Known music state without an identity cannot become preference proof")
        let absent = Harness(); absent.observer.setEnabled(true); absent.probe(); absent.read(state: .notRunning, fingerprint: nil)
        check(absent.published[0]["state"] as? String == "notRunning", "Proven absence remains separate from read failure")
        let future = Harness(); future.observer.setEnabled(true); future.probe(); future.read(observedAt: 10_001)
        check(future.published.isEmpty, "Future read timestamp is rejected")

        let parser = Harness(); let valid = parser.request()
        check(VideoMusicObservationRequest(fields: valid, now: 10_000) != nil, "Strict actual wire is accepted")
        for (key, bad): (String, Any) in [("protocolVersion", true), ("bridgePid", true), ("bridgePid", 0), ("bridgePid", Int64(Int32.max) + 1), ("issuedAt", 10_001), ("expiresAt", 12_501), ("purpose", "pause"), ("playRequestId", "invalid"), ("requestId", "invalid")] {
            var fields = valid; fields[key] = bad
            check(VideoMusicObservationRequest(fields: fields, now: 10_000) == nil, "Reject malformed \(key)")
        }
        check(VideoMusicBridgeIdentity(instance: UUID().uuidString, pid: 1.25) == nil, "PID is an exact integer")
        print("Video/music passive observation: \(checks) checks passed; zero native actions")
    }
}

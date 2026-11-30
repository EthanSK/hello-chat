// Actual VideoBridge correlation/capability checks, using inert notifications and clock. — GPT-6.1 Sol
import Foundation

private final class MusicTransport: VideoBridgeTransport {
    var onReply: (@MainActor (VideoBridgeReply) -> Void)?
    var posts: [(id: String, action: String, issued: Int, preserve: Bool?)] = []
    var carriesMusicState = true
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?) {
        posts.append((requestId, action, issuedAt, nil))
    }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?, volumeDeltaPercent: Int?, preserveMusicState: Bool?) {
        posts.append((requestId, action, issuedAt, preserveMusicState))
    }
}

@main enum VideoMusicBridgeTests {
    @MainActor static func main() {
        var checks = 0
        func check(_ result: Bool, _ message: String) { precondition(result, message); checks += 1 }
        let transport = MusicTransport(); var now = 10_000
        let identity = VideoMusicBridgeIdentity(instance: UUID().uuidString, pid: 4242)!
        let fields: [AnyHashable: Any] = ["requestId": UUID().uuidString, "action": "status", "state": "available", "protocolVersion": 1,
            "capabilities": [VideoMusicResumeContext.capability], "bridgeInstanceId": identity.instance.uuidString, "bridgePid": Int(identity.pid)]
        check(VideoBridgeReply(notificationFields: fields)?.musicBridge == identity, "Actual distributed envelope decodes the bound bridge")
        for bad in [true, 1.5] as [Any] {
            var malformed = fields; malformed["protocolVersion"] = bad
            check(VideoBridgeReply(notificationFields: malformed)?.protocolVersion == nil, "Actual protocol version is an integer, not Bool or rounded number")
            malformed = fields; malformed["bridgePid"] = bad
            check(VideoBridgeReply(notificationFields: malformed)?.musicBridge == nil, "Actual bridge identity rejects malformed PID")
        }
        let bridge = VideoBridge(transport: transport, now: { now }, schedule: { _, _ in {} })
        let context = VideoMusicResumeContext(fields: ["version": 1, "videoContextId": UUID().uuidString,
            "contextId": UUID().uuidString, "policy": "pauseCurrentMusic", "spotifyFingerprint": String(repeating: "a", count: 64),
            "observationEpoch": 1, "observedAt": 9_000, "validUntil": 12_500])!
        var accepted: [(VideoMusicResumeContext, Int)] = [], outcomes: [VideoCommandOutcome] = []
        func request(_ command: VideoCommand = .play, statusCapability: Bool = true, enabled: Bool = true) -> String {
            bridge.sendIfAvailable(command, preserveMusicState: { enabled }, musicContext: { context, issued, binding in check(binding == identity, "Same bridge lifetime"); accepted.append((context, issued)) }, completion: { outcomes.append($0) })
            let status = transport.posts.last!
            check(status.action == "status", "Use the normal same bridge status path")
            bridge.receive(.init(requestId: status.id, action: "status", state: "available", protocolVersion: 1,
                capabilities: statusCapability ? [VideoMusicResumeContext.capability] : [], musicBridge: identity))
            check(transport.posts.last!.action == command.rawValue, "Dispatch the video direction once")
            check(transport.posts.last!.preserve == (command == .play && statusCapability && enabled && transport.carriesMusicState ? true : nil),
                  "Flag is present only for enabled, freshly supported Play on a capable transport")
            return transport.posts.last!.id
        }
        func reply(_ id: String, action: String = "play", capability: Bool = true, changed: Bool = true,
                   reason: String? = nil, value: VideoMusicResumeContext? = nil) {
            bridge.receive(.init(requestId: id, action: action, state: "done", changed: changed, reason: reason,
                protocolVersion: 1, capabilities: capability ? [VideoMusicResumeContext.capability] : [], musicResumeContext: value, musicBridge: identity))
        }
        let first = request(); reply(first, value: context)
        check(accepted.count == 1 && accepted[0].0 == context && accepted[0].1 == 10_000, "Context stays bound to original Play timestamp")
        check(outcomes.last == .changed, "Existing confirmed video result is unchanged")
        reply(first, value: context)
        check(accepted.count == 1, "Duplicate native reply cannot repeat music action")
        reply("unrelated", value: context)
        check(accepted.count == 1, "Unrelated reply cannot operate music")
        let noStatus = request(statusCapability: false); reply(noStatus, value: context)
        check(accepted.count == 1 && outcomes.last == .changed, "Older status cannot silently enable optional behavior")
        let noReplyCapability = request(); reply(noReplyCapability, capability: false, value: context)
        check(accepted.count == 1, "Both status and actual Play reply must carry the capability")
        let absent = request(); reply(absent)
        check(accepted.count == 1 && outcomes.last == .changed, "Legacy replies still play video and leave music alone")
        let expired = request(); now = 12_500; reply(expired, value: context)
        check(accepted.count == 1, "Five-second video timeout never extends 2500ms music action")
        now = 10_000
        let wrongAction = request(); reply(wrongAction, action: "pause", value: context)
        check(accepted.count == 1 && bridge.pendingCount == 1, "Action and request must both match")
        reply(wrongAction, value: context)
        check(accepted.count == 2, "Correct same-request reply can still complete")
        let oldPlay = request(); let pause = request(.pause)
        reply(oldPlay, value: context); reply(pause, action: "pause", value: context)
        check(accepted.count == 2, "A newer Pause supersedes older Play's music work")
        let already = request(); reply(already, changed: false, reason: "already-playing", value: context)
        check(accepted.count == 3, "Confirmed idempotent Play can restore its previous music choice")
        let missing = request(); reply(missing, changed: false, reason: "no-video", value: context)
        check(accepted.count == 3, "No video is not a confirmed Play")
        let stopped = request(); bridge.stop(); reply(stopped, value: context)
        check(accepted.count == 3 && bridge.pendingCount == 0, "Shutdown ignores old context")
        let off = request(enabled: false); reply(off, value: context)
        check(accepted.count == 3, "Explicit off cannot supersede AF's recording restore or act on a context")
        transport.carriesMusicState = false
        let legacy = request(); reply(legacy, value: context)
        check(accepted.count == 3, "Old transports cannot silently drop an enabling flag")
        transport.carriesMusicState = true
        var enabled = true
        bridge.sendIfAvailable(.play, preserveMusicState: { enabled }, musicContext: { context, issued, binding in check(binding == identity, "Same bridge lifetime"); accepted.append((context, issued)) }, completion: { outcomes.append($0) })
        enabled = false
        let lastStatus = transport.posts.last!
        bridge.receive(.init(requestId: lastStatus.id, action: "status", state: "available", protocolVersion: 1, capabilities: [VideoMusicResumeContext.capability], musicBridge: identity))
        check(transport.posts.last!.preserve == nil, "Re-read the current setting after status before irreversible Play")
        reply(transport.posts.last!.id, value: context)
        check(accepted.count == 3, "Turning off during status prevents music policy admission")
        let mismatched = request()
        bridge.receive(.init(requestId: mismatched, action: "play", state: "done", changed: true, protocolVersion: 1,
            capabilities: [VideoMusicResumeContext.capability], musicResumeContext: context,
            musicBridge: VideoMusicBridgeIdentity(instance: UUID().uuidString, pid: identity.pid)!))
        check(accepted.count == 3, "Confirmed Play from a different bridge lifetime never grants a music action")
        var probes: [VideoMusicBridgeIdentity?] = []
        bridge.probeMusicBridge { probes.append($0) }
        let noBinding = transport.posts.last!
        bridge.receive(.init(requestId: noBinding.id, action: "status", state: "available", protocolVersion: 1,
            capabilities: [VideoMusicResumeContext.capability]))
        check(probes.count == 1 && probes[0] == nil, "Capability without native identity cannot authorize a passive read")
        bridge.probeMusicBridge { probes.append($0) }; let oldStatus = transport.posts.last!
        bridge.probeMusicBridge { probes.append($0) }; let newStatus = transport.posts.last!
        bridge.receive(.init(requestId: newStatus.id, action: "status", state: "unavailable", protocolVersion: 1))
        bridge.receive(.init(requestId: oldStatus.id, action: "status", state: "available", protocolVersion: 1,
            capabilities: [VideoMusicResumeContext.capability], musicBridge: identity))
        check(probes.count == 3 && probes.allSatisfy { $0 == nil }, "An older late status cannot re-enable passive music after a newer disconnect")
        check(transport.posts.allSatisfy { ["status", "play", "pause"].contains($0.action) }, "No second selector, volume action or Play retry")
        print("Video/music bridge: \(checks) checks passed; zero native actions")
    }
}

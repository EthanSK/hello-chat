// Synthetic protocol/identity/transaction checks. No Apple Events, music or browser action. — GPT-6.1 Sol
import Foundation

@main enum VideoMusicResumeTests {
    static func main() throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String: Any]
        check(json["fixturesAreSynthetic"] as? Bool == true, "Use only the contract's synthetic identity vectors")
        for entry in json["goldenVectors"] as! [[String: Any]] {
            let facts = entry["facts"] as! [String: Any]
            let source = SpotifyMusicIdentity.Facts(bundleIdentifier: facts["bundleIdentifier"] as! String,
                pid: (facts["pid"] as! NSNumber).int32Value,
                launchUnixMicroseconds: (facts["launchUnixMicroseconds"] as! NSNumber).uint64Value,
                trackIdentifier: facts["trackIdentifier"] as! String)
            check(SpotifyMusicIdentity.bytes(source)?.map { String(format: "%02x", $0) }.joined() == entry["encodedHex"] as? String,
                  "Swift encoded bytes match the independent contract vector")
            check(SpotifyMusicIdentity.fingerprint(source) == entry["fingerprint"] as? String, "Swift fingerprint matches the independent contract vector")
        }
        let identity = SpotifyMusicIdentity.Facts(bundleIdentifier: "com.spotify.client", pid: 4242,
            launchUnixMicroseconds: 1_796_000_000_123_456, trackIdentifier: "spotify:track:0123456789ABCDEFGHIJKL")
        let fingerprint = SpotifyMusicIdentity.fingerprint(identity)!
        var fields: [String: Any] = ["version": 1, "videoContextId": UUID().uuidString, "contextId": UUID().uuidString,
            "policy": "pauseCurrentMusic", "spotifyFingerprint": fingerprint, "observationEpoch": 4,
            "observedAt": 1_000, "validUntil": 12_500]
        let context = VideoMusicResumeContext(fields: fields)!
        check(context.isCurrent(issuedAt: 10_000, now: 11_000), "Old persistent history is valid for a fresh action")
        check(!context.isCurrent(issuedAt: 10_000, now: 12_500), "Original exact action expiry is exclusive")
        check(!context.isCurrent(issuedAt: 9_999, now: 11_000), "A reply cannot extend the original action window")
        check(!context.isCurrent(issuedAt: 11_001, now: 11_000), "Future request is refused")
        let invalid: [(String, Any)] = [("version", true), ("version", 2), ("observationEpoch", -1),
            ("observationEpoch", 0.5), ("observationEpoch", true), ("observedAt", 0), ("validUntil", Double.infinity),
            ("videoContextId", "not-a-uuid"), ("contextId", "00000000000000000000000000000000"),
            ("policy", "playOldTrack"), ("spotifyFingerprint", fingerprint.uppercased()), ("spotifyFingerprint", 4)]
        for (key, value) in invalid {
            var bad = fields; bad[key] = value
            check(VideoMusicResumeContext(fields: bad) == nil, "Reject malformed \(key)")
        }
        var absent = fields; absent["spotifyFingerprint"] = nil
        check(VideoMusicResumeContext(fields: absent) == nil, "Known policy requires a source fingerprint")
        absent["policy"] = "unknown"
        check(VideoMusicResumeContext(fields: absent) != nil, "Unknown requires no invented source")
        check(SpotifyMusicIdentity.launchMicroseconds(.nan) == nil && SpotifyMusicIdentity.launchMicroseconds(.infinity) == nil,
              "Unresolved launch time cannot identify a source")
        check(SpotifyMusicIdentity.launchMicroseconds(0) == nil && SpotifyMusicIdentity.launchMicroseconds(-1) == nil,
              "Require a positive launch time")
        check(SpotifyMusicIdentity.launchMicroseconds(1.0000019) == 1_000_001, "Launch microseconds floor rather than round")
        check(SpotifyMusicIdentity.launchMicroseconds(9_007_199_255) == nil, "Unsafe integer launch rejected")
        for bad in ["", "Spotify:track:x", "spotify:track:a\nb", "spotify:" + String(repeating: "x", count: 256)] {
            check(!SpotifyMusicIdentity.validTrack(bad), "Existing bounded identifier rules remain exact")
        }
        for change in ["bundle", "pid", "launch", "track"] {
            var other = identity
            switch change {
            case "bundle": other.bundleIdentifier = "com.apple.Music"
            case "pid": other.pid = 0
            case "launch": other.launchUnixMicroseconds = 0
            default: other.trackIdentifier = ""
            }
            check(SpotifyMusicIdentity.fingerprint(other) == nil, "Invalid source facts never become an identity")
        }
        let gate = VideoMusicResumeGate(); var now = 11_000, reads = 0, writes = 0
        var state = SpotifyVideoMusicResume.State.playing
        var actual = identity, readChange = false, boundaryChange = false, unreadable = false, refusePause = false
        enum Failure: Error { case unavailable }
        let access = SpotifyVideoMusicResume.Access(now: { now }, read: { _ in
            reads += 1
            if unreadable { throw Failure.unavailable }
            if readChange { gate.invalidate() }
            return .init(identity: actual, state: state)
        }, pause: { expected, _, current in
            if boundaryChange { gate.invalidate() }
            guard current(), expected.identity == actual, !refusePause else { throw Failure.unavailable }
            writes += 1; state = .paused
        })
        func run(_ value: VideoMusicResumeContext = context) -> SpotifyVideoMusicResume.Outcome {
            SpotifyVideoMusicResume.perform(value, issuedAt: 10_000, gate: gate, ticket: gate.ticket(), access: access)
        }
        check(run() == .paused && writes == 1 && reads == 2, "One explicit Pause plus exact readback")
        check(run() == .unchanged && writes == 1, "Already paused never toggles or resumes")
        state = .playing; actual.pid += 1
        check(run() == .stale && writes == 1, "New source cannot be paused")
        actual = identity; readChange = true
        check(run() == .stale && writes == 1, "Observable music change during read invalidates the action")
        readChange = false; boundaryChange = true
        check(run() == .unconfirmed && writes == 1, "Native irreversible boundary checks invalidation again")
        boundaryChange = false; refusePause = true
        check(run() == .unconfirmed && writes == 1, "Dispatch error never retries")
        refusePause = false; unreadable = true
        check(run() == .unconfirmed && writes == 1, "Unreadable native source never falls back")
        unreadable = false; now = 12_500
        check(run() == .stale && writes == 1, "Expired action never pauses")
        now = 11_000
        for policy in ["allowCurrentMusic", "unknown"] {
            fields["policy"] = policy; let value = VideoMusicResumeContext(fields: fields)!, oldReads = reads
            check(run(value) == .unchanged && writes == 1 && reads == oldReads, "\(policy) does not read, pause or resurrect old music")
        }
        let oldTicket = gate.ticket(); gate.invalidate()
        check(SpotifyVideoMusicResume.perform(context, issuedAt: 10_000, gate: gate, ticket: oldTicket, access: access) == .stale,
              "New command or Quit invalidates queued work")
        let suite = "VideoMusicResumeTests-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        check(VideoMusicResumeContext.enabled(in: defaults), "Fresh profile defaults on without a preference write")
        check(defaults.object(forKey: VideoMusicResumeContext.preferenceKey) == nil, "Reading defaults does not migrate a profile")
        defaults.set(false, forKey: VideoMusicResumeContext.preferenceKey)
        check(!VideoMusicResumeContext.enabled(in: defaults), "Explicit off survives loading")
        print("Video music resume: \(checks) checks passed; zero live actions")
    }
}

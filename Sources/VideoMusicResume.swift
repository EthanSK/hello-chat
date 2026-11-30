import Foundation
import CryptoKit

// Ethan's correction: resume the video's previous music choice, rather than always
// pausing music. Agent Flow owns that exact player's history; H Chat only consumes
// a fresh correlated Play result and controls the already-running Spotify source.
// Wire owner: Agent Flow's videoMusicResumeContextV1 contract. — GPT-6.1 Sol
struct VideoMusicResumeContext: Equatable {
    enum Policy: String { case allowCurrentMusic, pauseCurrentMusic, unknown }
    static let capability = VideoMusicWireContract.capability
    static let preferenceKey = "restoreVideoMusicState"
    static let actionLifetime = VideoMusicWireContract.actionLifetime
    let videoContextId: UUID
    let contextId: UUID
    let policy: Policy
    let spotifyFingerprint: String?
    let observationEpoch: Int
    let observedAt: Int
    let validUntil: Int

    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: preferenceKey) as? Bool ?? true
    }

    init?(fields: [String: Any]) {
        guard Self.integer(fields["version"]) == 1,
              let video = Self.uuid(fields["videoContextId"]), let context = Self.uuid(fields["contextId"]),
              let text = fields["policy"] as? String, let policy = Policy(rawValue: text),
              let epoch = Self.integer(fields["observationEpoch"]),
              let observed = Self.integer(fields["observedAt"]), observed > 0,
              let until = Self.integer(fields["validUntil"]), until >= observed else { return nil }
        guard fields["spotifyFingerprint"] == nil || fields["spotifyFingerprint"] is String else { return nil }
        let fingerprint = fields["spotifyFingerprint"] as? String
        guard fingerprint == nil || SpotifyMusicIdentity.isFingerprint(fingerprint!),
              policy == .unknown || fingerprint != nil else { return nil }
        self.videoContextId = video; self.contextId = context; self.policy = policy
        self.spotifyFingerprint = fingerprint; self.observationEpoch = epoch
        self.observedAt = observed; self.validUntil = until
    }

    func isCurrent(issuedAt: Int, now: Int) -> Bool {
        let end = issuedAt.addingReportingOverflow(Self.actionLifetime)
        return issuedAt > 0 && !end.overflow && issuedAt <= now && observedAt <= now
            && validUntil <= end.partialValue && validUntil > now
    }

    static func uuid(_ value: Any?) -> UUID? {
        guard let text = value as? String, let id = UUID(uuidString: text),
              id.uuidString.caseInsensitiveCompare(text) == .orderedSame else { return nil }
        return id
    }
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue.rounded(.down) == number.doubleValue,
              (0...Double(SpotifyMusicIdentityContract.maximumSafeInteger)).contains(number.doubleValue) else { return nil }
        return number.intValue
    }
}

enum SpotifyMusicIdentity {
    struct Facts: Equatable {
        var bundleIdentifier: String
        var pid: Int32
        var launchUnixMicroseconds: UInt64
        var trackIdentifier: String
    }
    // Kept byte-compatible with Agent Flow's bounded Spotify source validator.
    // No normalization: provider track identifiers are case-sensitive. — GPT-6.1 Sol
    static func validTrack(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= SpotifyMusicIdentityContract.maximumTrackUTF8Bytes,
              value.hasPrefix(SpotifyMusicIdentityContract.trackPrefix) else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: SpotifyMusicIdentityContract.extraTrackCharacters))
        return value.unicodeScalars.allSatisfy(allowed.contains)
    }
    static func isFingerprint(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func launchMicroseconds(_ value: TimeInterval) -> UInt64? {
        let micros = floor(value * Double(SpotifyMusicIdentityContract.launchMultiplier))
        guard value.isFinite, value > 0, micros.isFinite,
              micros > 0, micros <= Double(SpotifyMusicIdentityContract.maximumSafeInteger) else { return nil }
        return UInt64(micros)
    }
    static func bytes(_ facts: Facts) -> Data? {
        guard facts.bundleIdentifier == SpotifyMusicIdentityContract.bundleIdentifier, facts.pid > 0,
              Int64(facts.pid) <= Int64(SpotifyMusicIdentityContract.maximumPID),
              facts.launchUnixMicroseconds > 0, facts.launchUnixMicroseconds <= UInt64(SpotifyMusicIdentityContract.maximumSafeInteger),
              validTrack(facts.trackIdentifier) else { return nil }
        var bytes = Data(SpotifyMusicIdentityContract.domain.utf8); bytes.append(0)
        func append<T: FixedWidthInteger>(_ value: T) {
            var big = value.bigEndian
            withUnsafeBytes(of: &big) { bytes.append(contentsOf: $0) }
        }
        let bundle = Data(facts.bundleIdentifier.utf8), track = Data(facts.trackIdentifier.utf8)
        append(UInt32(bundle.count)); bytes.append(bundle)
        append(UInt32(facts.pid)); append(facts.launchUnixMicroseconds)
        append(UInt32(track.count)); bytes.append(track)
        return bytes
    }
    static func fingerprint(_ facts: Facts) -> String? {
        bytes(facts).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
}

// Observation counters invalidate pending work; they are not compared with the
// bridge's independent counter and do not claim to prove manual intent. — GPT-6.1 Sol
final class VideoMusicResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    func invalidate() { lock.lock(); generation &+= 1; lock.unlock() }
    func ticket() -> UInt64 { lock.lock(); defer { lock.unlock() }; return generation }
    func isCurrent(_ ticket: UInt64) -> Bool { self.ticket() == ticket }
}

enum SpotifyVideoMusicResume {
    enum State { case playing, paused, stopped, other }
    struct Snapshot { let identity: SpotifyMusicIdentity.Facts; let state: State }
    enum Outcome: String { case unchanged, paused, stale, unconfirmed }
    struct Access {
        let now: () -> Int
        let read: (_ before: Int) throws -> Snapshot?
        let pause: (_ expected: Snapshot, _ before: Int, _ stillCurrent: () -> Bool) throws -> Void
    }
    static func perform(_ context: VideoMusicResumeContext, issuedAt: Int, gate: VideoMusicResumeGate,
                        ticket: UInt64, access: Access) -> Outcome {
        guard context.isCurrent(issuedAt: issuedAt, now: access.now()), gate.isCurrent(ticket) else { return .stale }
        guard context.policy == .pauseCurrentMusic else { return .unchanged }
        do {
            guard let current = try access.read(context.validUntil), gate.isCurrent(ticket),
                  context.isCurrent(issuedAt: issuedAt, now: access.now()),
                  SpotifyMusicIdentity.fingerprint(current.identity) == context.spotifyFingerprint else { return .stale }
            guard current.state == .playing else { return .unchanged }
            // One directional Pause. The native port rechecks the same process lifetime,
            // deadline and invalidation ticket at its irreversible event boundary.
            try access.pause(current, context.validUntil, {
                gate.isCurrent(ticket) && context.isCurrent(issuedAt: issuedAt, now: access.now())
            })
            guard let after = try access.read(context.validUntil), after.identity == current.identity,
                  after.state == .paused else { return .unconfirmed }
            return .paused
        } catch { return .unconfirmed }
    }
}

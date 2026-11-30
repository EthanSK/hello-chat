// When Codex Voice Clarity may process Voice audio. Pure decisions over snapshots, so every rule
// below is checked offline; VoiceClarity applies the result and VoiceClarityEngine owns the audio.
// Without current evidence the policy requests native audio. — Claude Opus 5.5
import Foundation
import CoreAudio

/// One decision: the route to process, or nil for native audio, and what Settings shows.
/// — Claude Opus 5.5
struct VoiceClarityDecision: Equatable {
    let route: VoiceClarityRoute?
    let status: VoiceClarityStatus
}

enum VoiceClarityPolicy {
    /// A read older than this can't describe the current call or music. — Claude Opus 5.5
    static let maximumReadAge: TimeInterval = 3

    static func decide(enabled: Bool, duringMusicOnly: Bool, call: VoiceClarityCallGate.Verdict,
                       reading: VoiceClarityReading?, now: TimeInterval,
                       otherAudio: VoiceClarityPlaybackReading? = nil) -> VoiceClarityDecision {
        guard enabled else { return VoiceClarityDecision(route: nil, status: .off) }
        guard call != .none else { return VoiceClarityDecision(route: nil, status: .waitingForCall) }
        guard let reading, now - reading.readAt <= maximumReadAge, reading.readAt <= now + 1 else {
            return VoiceClarityDecision(route: nil, status: .checking)
        }
        let route: VoiceClarityRoute
        switch reading.route {
        case .route(let found): route = found
        case .unavailable(.voiceAudioIdle): return VoiceClarityDecision(route: nil, status: .waitingForVoiceAudio)
        case .unavailable(.outputUnsupported): return VoiceClarityDecision(route: nil, status: .outputUnsupported)
        case .unavailable: return VoiceClarityDecision(route: nil, status: .voiceAudioUnidentified)
        }
        guard duringMusicOnly else { return VoiceClarityDecision(route: route, status: .engaging) }
        let music = VoiceClarityMusic.evaluate(reading.music, deviceUID: route.deviceUID)
        // Ethan's “audio playing on top of it” includes other players. A running
        // stream is insufficient: this separate unmuted check must have measured
        // nonzero samples on this exact output, excluding Codex and H Chat. — GPT-6.1 Sol
        if music != .playing, otherAudio?.confirms(route, now: now) == true {
            return VoiceClarityDecision(route: route, status: .engaging)
        }
        guard music == .playing else {
            return VoiceClarityDecision(route: nil, status: music == .permissionRequired ? .spotifyAccessNeeded : .waitingForMusic(music))
        }
        return VoiceClarityDecision(route: route, status: .engaging)
    }
}

/// Uses the shared observer's verified live call identity. A saved call boundary alone
/// can outlive its live controls, so it cannot take over the audio helper.
/// Found and fixed by GPT-6.2 Sol.
struct VoiceClarityCallGate: Equatable {
    enum Verdict: Equatable { case active, none }
    private(set) var callIdentifier: String?

    mutating func observe(_ state: VoiceCallObservation) {
        callIdentifier = state.presence == .active ? state.verifiedCallIdentifier : nil
    }

    var verdict: Verdict { callIdentifier == nil ? .none : .active }
}

/// Music playback, as far as it can be proven without private APIs or listening to content:
/// Spotify reports playing at a non-zero volume, and its own process is running output on the
/// same device as Voice. A Spotify Connect session on another device is not local playback.
/// — Claude Opus 5.5
enum VoiceClarityMusic: Equatable {
    case playing
    case spotifyClosed, permissionRequired, unreadable, paused, muted, otherOutput

    static func evaluate(_ read: VoiceClarityMusicRead?, deviceUID: String) -> VoiceClarityMusic {
        guard let read else { return .unreadable }
        switch read.playback {
        case .closed: return .spotifyClosed
        case .permissionRequired: return .permissionRequired
        case .unreadable: return .unreadable
        case .player(let state, let volume):
            guard state == .playing else { return .paused }
            guard volume > 0 else { return .muted }
            // A running output stream alone isn't proof of audible music; Spotify can keep one
            // open while paused. Both signals together are required.
            return read.outputDeviceUIDs.contains(deviceUID) ? .playing : .otherOutput
        }
    }
}

/// What Settings shows. Each case maps to one short line in VoiceClaritySettingsSection.
/// — Claude Opus 5.5
enum VoiceClarityStatus: Equatable {
    case off
    case waitingForCall
    case checking
    case waitingForVoiceAudio
    case voiceAudioUnidentified
    case outputUnsupported
    case waitingForMusic(VoiceClarityMusic)
    case spotifyAccessNeeded
    case otherAudioUnconfirmed(spotifyAccessNeeded: Bool)
    // The policy allows processing; the engine's state replaces this once it reports.
    case engaging
    case starting(waitingLong: Bool)
    case on(deviceName: String)
    case failed
    case stopping
    case cleanupPending

    /// Release status stays visible even if the switch is off. — Claude Opus 5.5; GPT-6.2 Sol
    static func combined(_ decision: VoiceClarityStatus, engine: VoiceClarityEngineState,
                         awaitingRelease: Bool = false,
                         otherAudioEngine: VoiceClarityEngineState = .idle, monitoringOtherAudio: Bool = false,
                         awaitingOtherAudioRelease: Bool = false) -> VoiceClarityStatus {
        // The controller's additional monitor feedback is composed here with the
        // original Voice release/permission status, rather than a second UI policy. — GPT-6.1 Sol
        if engine == .cleanupPending || otherAudioEngine == .cleanupPending { return .cleanupPending }
        if awaitingOtherAudioRelease { return .stopping }
        if monitoringOtherAudio, decision != .engaging {
            if otherAudioEngine == .failed { return .failed }
            if otherAudioEngine == .checking(waitingLong: true) {
                return .otherAudioUnconfirmed(spotifyAccessNeeded: decision == .spotifyAccessNeeded)
            }
        }
        if awaitingRelease && engine != .cleanupPending { return .stopping }
        if engine != .cleanupPending && decision != .engaging { return decision }
        switch engine {
        case .idle: return .starting(waitingLong: false)
        case .checking(let waitingLong): return .starting(waitingLong: waitingLong)
        case .processing(let name): return .on(deviceName: name)
        case .failed: return .failed
        case .cleanupPending: return .cleanupPending
        }
    }
}

/// One read-only snapshot taken away from the main thread. — Claude Opus 5.5
struct VoiceClarityReading: Equatable {
    let route: VoiceClarityRouteResult
    // Nil when music wasn't needed for this decision.
    let music: VoiceClarityMusicRead?
    let readAt: TimeInterval
    // Optional so older injected readers retain their explicit Spotify contract.
    // Native reads bind this to the same verified Voice route and our own PID. — GPT-6.1 Sol
    var otherAudioRoute: VoiceClarityRoute? = nil
}

/// Anonymous level evidence only; no samples, titles, tracks or app history. — GPT-6.1 Sol
struct VoiceClarityPlaybackReading: Equatable {
    static let maximumAge: TimeInterval = 0.5
    let deviceID: AudioObjectID
    let deviceUID: String
    let audibleAt: TimeInterval

    func confirms(_ route: VoiceClarityRoute, now: TimeInterval) -> Bool {
        deviceID == route.deviceID && deviceUID == route.deviceUID
            && now.isFinite && audibleAt.isFinite && audibleAt <= now
            && now - audibleAt <= Self.maximumAge
    }
}

struct VoiceClarityMusicRead: Equatable {
    let playback: SpotifyPlaybackRead
    let outputDeviceUIDs: Set<String>
}

enum SpotifyPlaybackRead: Equatable {
    case closed, permissionRequired, unreadable
    case player(SpotifyPlayerState, volume: Int)
}

enum SpotifyPlayerState: Equatable {
    case playing, paused, stopped, other

    /// Spotify's scripting dictionary: `player state` (pPlS) is kPSP, kPSp or kPSS.
    /// — Claude Opus 5.5
    init(code: OSType) {
        switch code {
        case 0x6b50_5350: self = .playing  // kPSP
        case 0x6b50_5370: self = .paused   // kPSp
        case 0x6b50_5353: self = .stopped  // kPSS
        default: self = .other
        }
    }
}

/// Takes one snapshot; `includeMusic` adds Spotify's state. — Claude Opus 5.5
struct VoiceClarityReader {
    var read: (_ includeMusic: Bool) -> VoiceClarityReading
}

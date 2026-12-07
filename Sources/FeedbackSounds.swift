// Native app-audio playback for short command cues. Keep system alert volume and device routing
// under macOS/user control; each cue has its own gain and a real completion receipt.
import AVFoundation
import Foundation

enum FeedbackVolume {
    static let defaultsKey = "soundEffectsVolume"
    static let defaultLevel: Float = 0.7 // The existing audible Wake level, now shared by all cues.
    static func level(_ saved: Any?) -> Float {
        guard let value = saved as? Double, value.isFinite else { return defaultLevel }
        return Float(min(1, max(0, value)))
    }
}

// Reuse the existing, verified native-call observer. Unknown reads and initial inactivity are not
// End events. A detection cue and a later confirmed End share one call epoch, without a timer.
struct VoiceEndFeedback {
    private var active = false
    private var identity: String?
    private var epoch = 0
    private var acknowledged: Int?
    private var endedEpoch: Int?
    var activeEpoch: Int? { active ? epoch : nil }
    mutating func observe(_ presence: VoiceCallPresence, callIdentifier: String?) -> Bool {
        switch presence {
        case .active:
            if !active || (identity != nil && callIdentifier != nil && identity != callIdentifier) {
                epoch += 1; acknowledged = nil
            }
            active = true
            if let callIdentifier { identity = callIdentifier }
            return false
        case .unknown: return false
        case .inactive:
            guard active else { return false }
            active = false; identity = nil; endedEpoch = epoch
            return claimConfirmedEnd(for: epoch)
        }
    }
    mutating func detectedEnd() { if active { acknowledged = epoch } }
    mutating func claimConfirmedEnd(for expected: Int?) -> Bool {
        // An asynchronous End for an older call must not acknowledge a newer call's eventual End.
        guard let expected else { return true }
        guard expected == epoch else { return false }
        guard let target = active ? epoch : endedEpoch else { return true }
        guard acknowledged != target else { return false }
        acknowledged = target
        return true
    }
}

// Playback is injected only by inert checks; production keeps AVAudioPlayer.
protocol FeedbackPlayback: AnyObject {
    var currentTime: TimeInterval { get set }
    var volume: Float { get set }
    var duration: TimeInterval { get }
    func play() -> Bool
    func stop()
}
extension AVAudioPlayer: FeedbackPlayback {}

@MainActor final class FeedbackSounds: NSObject, AVAudioPlayerDelegate {
    enum Cue: String, CaseIterable {
        case wake = "Wake", ended = "Ended"
        case microphoneDetected = "MicrophoneDetected", microphoneMuted = "MicrophoneMuted", microphoneUnmuted = "MicrophoneUnmuted"
        case speakersMuted = "SpeakersMuted", speakersUnmuted = "SpeakersUnmuted"
        case silent = "Silent"
        case notificationReplyAccepted = "NotificationReplyAccepted"
        case notificationReplyEnded = "NotificationReplyEnded", notificationReplyCancelled = "NotificationReplyCancelled"
        case notificationSpeakingStopped = "NotificationSpeakingStopped"
        case videoPaused = "VideoPaused", videoPlayed = "VideoPlayed", rewind = "Rewind", rewindFive = "RewindFive", rewindTen = "RewindTen"
        case musicPause = "MusicPause", musicPlay = "MusicPlay"
        case spotifyVolume = "SpotifyVolume"
        case setSpeed = "SetSpeed"
        case customScript = "CustomScript"
        case speakerOutput = "SpeakerOutput"
        case outputVolume = "OutputVolume", youtubeVolume = "YouTubeVolume"
        case nextTrack = "NextTrack", back = "Back", forward = "Forward"
        case callDot = "CallDot", hangUpDot = "HangUpDot"
        case codexWidthHalf = "CodexWidthHalf", codexWide = "CodexWide"
        case switchApp = "SwitchApp", openApp = "OpenApp", zoomIn = "ZoomIn", zoomOut = "ZoomOut", showVoice = "ShowVoice", showTranscription = "ShowTranscription"
        case showChat = "ShowChat"
        case switchInput = "SwitchInput"
        // OI-187: the combined Chat commands own new cue identities and preference keys, so a
        // microphone-only sound choice is never shared. Assets come from
        // scripts/make-feedback-sounds.py. — Claude Opus 5.5
        case chatMuted = "ChatMuted", chatUnmuted = "ChatUnmuted"
    }
    // Bundled non-slot defaults stay typed. Named custom actions instead own
    // stable recipes in CustomCommandSound.Store; the old CustomScript asset
    // remains available as an explicitly selected legacy sound.
    enum DedicatedCommand: String, CaseIterable {
        case speakerOutput
        // Reply keeps its existing preference key and asset. The other controls now own
        // distinct defaults under Ethan's every-command cue preference. — GPT-6.1 Sol
        case notificationReply = "NotificationReplyAccepted", notificationEnd = "NotificationReplyEnded"
        case notificationCancel = "NotificationReplyCancelled", notificationStop = "NotificationSpeakingStopped"
        var cue: Cue {
            switch self {
            case .speakerOutput: return .speakerOutput
            case .notificationReply: return .notificationReplyAccepted
            case .notificationEnd: return .notificationReplyEnded
            case .notificationCancel: return .notificationReplyCancelled
            case .notificationStop: return .notificationSpeakingStopped
            }
        }
    }
    private var sounds: [Cue: any FeedbackPlayback] = [:]
    private var customSound: (recipe: UInt32, player: any FeedbackPlayback)?
    private var requestGeneration = UUID()
    private var customLevel = 0.1
    private let defaults: UserDefaults
    private let createCustomPlayer: (Data) throws -> any FeedbackPlayback
    private let resolveCustom: @Sendable (CustomCommandSound.Identity) async throws -> UInt32
    private let record: (String, [String: Double], [String: String]) -> Void
    var loadedCues: Set<Cue> { Set(sounds.keys) }
    init(locate: (Cue) -> URL? = { Bundle.main.url(forResource: $0.rawValue, withExtension: "wav", subdirectory: "Sounds") },
         createPlayer: (URL) throws -> any FeedbackPlayback = { try AVAudioPlayer(contentsOf: $0) },
         createCustomPlayer: @escaping (Data) throws -> any FeedbackPlayback = { try AVAudioPlayer(data: $0) },
         resolveCustom: (@Sendable (CustomCommandSound.Identity) async throws -> UInt32)? = nil,
         defaults: UserDefaults = .standard,
         record: @escaping (String, [String: Double], [String: String]) -> Void = { Diagnostics.shared.record($0, numbers: $1, info: $2) }) {
        self.defaults = defaults; self.createCustomPlayer = createCustomPlayer; self.record = record
        let store = CustomCommandSound.Store()
        self.resolveCustom = resolveCustom ?? { identity in
            try await Task.detached(priority: .utility) { try store.recipe(for: identity) }.value
        }
        super.init()
        for cue in Cue.allCases {
            if let url = locate(cue) {
                if cue == .customScript { customLevel = CustomCommandSound.referenceLevel(try? Data(contentsOf: url)) }
                if let player = try? createPlayer(url) {
                    (player as? AVAudioPlayer)?.delegate = self
                    sounds[cue] = player
                }
            }
        }
    }
    nonisolated static func preferenceKey(_ control: String) -> String { "commandSound." + control }
    nonisolated static func selected(_ value: String?, default cue: Cue?) -> Cue? {
        if value == "off" { return nil }
        return value.flatMap(Cue.init(rawValue:)) ?? cue
    }
    enum CustomChoice: Equatable { case generated, cue(Cue), off }
    nonisolated static func customChoice(_ value: String?) -> CustomChoice {
        if value == "off" { return .off }
        return value.flatMap(Cue.init(rawValue:)).map(CustomChoice.cue) ?? .generated
    }
    private var enabled: Bool { defaults.object(forKey: "soundEffects") as? Bool ?? true }
    func play(_ cue: Cue) { play(control: cue.rawValue, default: cue) }
    func play(command: DedicatedCommand) { play(control: command.rawValue, default: command.cue) }
    func play(control: String, default cue: Cue?) {
        requestGeneration = UUID()
        guard let selected = Self.selected(defaults.string(forKey: Self.preferenceKey(control)), default: cue) else { return }
        sampleStatic(selected)
    }
    // The process was already accepted by GateModel. Resolve/render away from
    // recognition/UI; an older asynchronous cue cannot overtake a newer cue.
    // Aliases share this identity, and explicit choices/off keep their old key.
    @discardableResult func play(custom identity: CustomCommandSound.Identity,
                                valid: @escaping () -> Bool = { true }) -> Task<Void, Never> {
        let generation = UUID(); requestGeneration = generation
        guard valid() else { return Task {} }
        switch Self.customChoice(defaults.string(forKey: Self.preferenceKey(identity.control))) {
        case .off: return Task {}
        case .cue(let choice): sampleStatic(choice); return Task {}
        case .generated: break
        }
        guard enabled else {
            record("feedback.skipped", [:], ["cue": "CustomScript", "reason": "disabled"])
            return Task {}
        }
        let resolve = resolveCustom, level = customLevel
        return Task { [weak self] in
            do {
                let recipe = try await resolve(identity)
                guard let self, self.current(generation, identity: identity, valid: valid) else { return }
                if let cached = self.customSound, cached.recipe == recipe {
                    self.sample(cached.player, label: "CustomScript:\(recipe)")
                    return
                }
                let data = await Task.detached(priority: .utility) { CustomCommandSound.wave(recipe: recipe, level: level) }.value
                guard self.current(generation, identity: identity, valid: valid) else { return }
                let player = try self.createCustomPlayer(data)
                (player as? AVAudioPlayer)?.delegate = self
                self.customSound?.player.stop()
                self.customSound = (recipe, player)
                self.sample(player, label: "CustomScript:\(recipe)")
            } catch {
                guard let self, self.requestGeneration == generation else { return }
                self.record("feedback.skipped", [:], ["cue": "CustomScript", "reason": "custom_default_unavailable"])
            }
        }
    }
    private func current(_ generation: UUID, identity: CustomCommandSound.Identity, valid: () -> Bool) -> Bool {
        requestGeneration == generation && enabled && valid() &&
            Self.customChoice(defaults.string(forKey: Self.preferenceKey(identity.control))) == .generated
    }
    func sample(_ cue: Cue) {
        requestGeneration = UUID()
        sampleStatic(cue)
    }
    private func sampleStatic(_ cue: Cue) {
        guard enabled else {
            record("feedback.skipped", [:], ["cue": cue.rawValue, "reason": "disabled"])
            return
        }
        guard let sound = sounds[cue] else {
            record("feedback.skipped", [:], ["cue": cue.rawValue, "reason": "missing_resource"])
            return
        }
        sample(sound, label: cue.rawValue)
    }
    // Extraction of existing sample(Cue) playback: same stop/reset/gain/logging,
    // now also used by the new generated custom-command player.
    private func sample(_ sound: any FeedbackPlayback, label: String) {
        guard enabled else {
            record("feedback.skipped", [:], ["cue": label, "reason": "disabled"])
            return
        }
        let requestedAt = Diagnostics.now
        record("feedback.requested", ["uptime": requestedAt], ["cue": label])
        sounds.values.forEach { $0.stop() }
        customSound?.player.stop()
        // Preserve the existing one app-audio channel, reset and gain policy.
        sound.currentTime = 0
        sound.volume = FeedbackVolume.level(defaults.object(forKey: FeedbackVolume.defaultsKey))
        let played = sound.play()
        record("feedback.play", ["play_call_ms": (Diagnostics.now - requestedAt) * 1000,
            "volume": Double(sound.volume), "duration_s": sound.duration],
            ["cue": label, "started": String(played), "player": "AVAudioPlayer"])
    }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let label: String?
        if let cue = sounds.first(where: { $0.value === player })?.key { label = cue.rawValue }
        else if let customSound, customSound.player === player { label = "CustomScript:\(customSound.recipe)" }
        else { label = nil }
        guard let label else { return }
        record("feedback.finished", ["duration_s": player.duration],
            ["cue": label, "completed": String(flag), "player": "AVAudioPlayer"])
    }
}

extension NotificationReplyControl {
    var feedbackCommand: FeedbackSounds.DedicatedCommand {
        switch self {
        case .reply: return .notificationReply
        case .end: return .notificationEnd
        case .cancel: return .notificationCancel
        case .stop: return .notificationStop
        }
    }
}

// Every phrase has its own sound so Ethan can learn commands by ear. Deliberately exhaustive: a new
// phrase slot doesn't compile until it picks a cue, and FeedbackSoundTests checks its asset. The cue
// belongs to the slot, so edited phrase text and spoken app names never change it.
extension PhraseSlot {
    var cue: FeedbackSounds.Cue {
        switch self {
        case .wakePhrase: return .wake
        case .sleepPhrase: return .ended
        case .mutePhrase: return .microphoneMuted
        case .unmutePhrase: return .microphoneUnmuted
        case .silentPhrase: return .silent
        case .silencePhrase: return .speakersMuted
        case .unsilencePhrase: return .speakersUnmuted
        case .muteChatPhrase: return .chatMuted
        case .unmuteChatPhrase: return .chatUnmuted
        case .pauseVideoPhrase: return .videoPaused
        case .playVideoPhrase: return .videoPlayed
        case .rewindVideoPhrase: return .rewind
        case .rewindFivePhrase: return .rewindFive
        case .rewindTenPhrase: return .rewindTen
        case .pauseMusicPhrase: return .musicPause
        case .playMusicPhrase: return .musicPlay
        case .spotifyVolumePhrase: return .spotifyVolume
        case .setSpeedPhrase: return .setSpeed
        case .outputVolumePhrase: return .outputVolume
        case .youtubeVolumePhrase: return .youtubeVolume
        case .nextTrackPhrase: return .nextTrack
        case .backPhrase: return .back
        case .forwardPhrase: return .forward
        case .callDotPhrase: return .callDot
        case .hangUpDotPhrase: return .hangUpDot
        case .switchAppPhrase: return .switchApp
        case .openAppPhrase: return .openApp
        case .zoomInPhrase: return .zoomIn
        case .zoomOutPhrase: return .zoomOut
        case .showVoicePhrase: return .showVoice
        case .showChatPhrase: return .showChat
        case .switchInputPhrase: return .switchInput
        case .showTranscriptionPhrase: return .showTranscription
        case .codexWidthHalfPhrase: return .codexWidthHalf
        case .codexWidePhrase: return .codexWide
        }
    }
    var soundTitle: String {
        // The phrase editor groups these together; keep their existing sound choices distinct.
        switch self {
        case .mutePhrase, .unmutePhrase, .unsilencePhrase, .muteChatPhrase, .unmuteChatPhrase: return action.settingsTitle
        case .silentPhrase: return "Silent (Codex Voice speakers)"
        case .silencePhrase: return "Silence (Codex Voice speakers)"
        default: break
        }
        if self == .switchAppPhrase { return "Switch app" }
        if self == .openAppPhrase { return "Open app" }
        for suffix in [" phrase", " prefix"] where label.hasSuffix(suffix) { return String(label.dropLast(suffix.count)) }
        return label
    }
}

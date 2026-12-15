import Combine
import Foundation

// Browser video control through Agent Flow Bridge. Ethan asked for "pause the video" and
// "play video" to work with any browser video. This file never touches Codex Voice: a reply
// can only update availability or report one command's outcome.
enum VideoCommand: String, CaseIterable, Hashable {
    case pause, play, rewindFive, rewindTen, rewind
    static let rewindSecondsPreference = "rewindVideoSeconds"
    static func rewindSeconds(in defaults: UserDefaults = .standard) -> Int {
        let value = defaults.integer(forKey: rewindSecondsPreference)
        return durationRange.contains(value) ? value : 10
    }
    static let durationRange = RewindDuration.range
    func resolved(rewindSeconds: Int) -> Self {
        guard self == .rewind else { return self }
        switch rewindSeconds {
        case 5: return .rewindFive
        case 10: return .rewindTen
        default: return .rewind
        }
    }
    var slot: PhraseSlot {
        switch self {
        case .pause: return .pauseVideoPhrase
        case .play: return .playVideoPhrase
        case .rewind: return .rewindVideoPhrase
        case .rewindFive: return .rewindFivePhrase
        case .rewindTen: return .rewindTenPhrase
        }
    }
    var unchangedReason: String {
        switch self {
        case .pause: return "already-paused"
        case .play: return "already-playing"
        case .rewind, .rewindFive, .rewindTen: return "at-start"
        }
    }
    var successMessage: String {
        switch self {
        case .pause: return "Paused the browser video"
        case .play: return "Playing the browser video"
        case .rewind, .rewindFive, .rewindTen: return "Rewound the browser video"
        }
    }
}

enum VideoBridgeUnavailableReason: Equatable {
    case notConnected, noReply, incompatible
}

// Only a reply from a connected extension speaking this protocol counts as available.
enum VideoBridgeAvailability: Equatable {
    case checking
    case available
    case unavailable(VideoBridgeUnavailableReason)
    var isAvailable: Bool { self == .available }
    var detail: String {
        switch self {
        case .checking: return "Checking Agent Flow Bridge…"
        case .available: return "Agent Flow Bridge is connected to Chrome."
        case .unavailable(.notConnected): return "Agent Flow Bridge isn't connected to Chrome."
        case .unavailable(.noReply): return "Agent Flow Bridge didn't reply."
        case .unavailable(.incompatible): return "Update Agent Flow Bridge to control videos."
        }
    }
}

enum VideoCommandOutcome: Equatable {
    case volume(Int)       // The bound player's confirmed resulting level, absolute or relative.
    case changed
    case rewound(Double)
    case unchanged(String) // The extension's reason, such as already-paused or no-video.
    case unavailable
    case unsupported       // Connected, but this bridge can't run the requested volume form. Nothing ran.
    case rejected          // Too old or malformed; nothing ran in Chrome.
    case unconfirmed       // No reply in time. Never retried.
    // A paused/playing cue states a confirmed result, including an idempotent repeat. A timeout,
    // missing video or rejected play must not sound like success.
    func confirms(_ command: VideoCommand) -> Bool {
        switch self {
        case .changed, .rewound: return true
        case .unchanged(let reason): return reason == command.unchangedReason
        case .volume, .unavailable, .unsupported, .rejected, .unconfirmed: return false
        }
    }
    func summary(for command: VideoCommand) -> String {
        switch self {
        case .volume(let value): return "YouTube volume · \(value)%"
        case .rewound(let seconds): return "Rewound the video by \(seconds.formatted(.number.precision(.fractionLength(0...1)))) seconds"
        case .changed: return command.successMessage
        case .unchanged("at-start"): return "The video is already at the start"
        case .unchanged("already-paused"): return "Browser video is already paused"
        case .unchanged("already-playing"): return "Browser video is already playing"
        case .unchanged("play-blocked"): return "Chrome blocked video playback"
        case .unchanged("video-ended"): return "The browser video has ended"
        case .unchanged("no-video"): return "No browser video found"
        case .unchanged: return "Couldn't confirm the browser video changed"
        case .unavailable: return "Agent Flow Bridge isn't available"
        case .unsupported: return "Update Agent Flow Bridge to change YouTube volume"
        case .rejected: return "Video command arrived too late, so it was ignored"
        case .unconfirmed: return "No reply from Agent Flow Bridge"
        }
    }
    var diagnostic: String {
        switch self {
        case .volume(let value): return "volume:\(value)"
        case .rewound(let seconds): return "rewound:\(seconds)"
        case .changed: return "changed"
        case .unchanged(let reason): return "unchanged:\(reason)"
        case .unavailable: return "unavailable"
        case .unsupported: return "unsupported"
        case .rejected: return "rejected"
        case .unconfirmed: return "unconfirmed"
        }
    }
}

struct VideoBridgeReply: Equatable {
    var requestId: String
    var action: String
    var state: String
    var changed: Bool?
    var reason: String?
    var protocolVersion: Int?
    var movedSeconds: Double? = nil
    var capabilities: [String]? = nil
    var volumePercent: Int? = nil
    var playing: Bool? = nil
    var paused: Bool? = nil
    var muted: Bool? = nil
    var confirmed: Bool? = nil
    var previousVolumePercent: Int? = nil // Relative volume: the bound player's level read before the write.
    var musicResumeContext: VideoMusicResumeContext? = nil
    var musicBridge: VideoMusicBridgeIdentity? = nil
    var observedAt: Int? = nil // Actual isolated video read clock, never bridge-health time. — GPT-6.1 Sol
}

// Extracted from the distributed receiver so actual property-list decoding can
// be checked without registering a live notification listener. — GPT-6.1 Sol
extension VideoBridgeReply {
    init?(notificationFields info: [AnyHashable: Any]) {
        guard let requestId = info["requestId"] as? String, let action = info["action"] as? String,
              let state = info["state"] as? String else { return nil }
        let isRewind = VideoCommand(rawValue: action)?.slot.isRewind == true
        let changed = isRewind ? HControlNumber.boolean(info["changed"]) : (info["changed"] as? NSNumber)?.boolValue
        self.init(requestId: requestId, action: action, state: state,
            changed: changed, reason: info["reason"] as? String,
            protocolVersion: VideoMusicResumeContext.integer(info["protocolVersion"]),
            movedSeconds: (info["movedSeconds"] as? NSNumber).flatMap {
                CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue
            },
            capabilities: info["capabilities"] as? [String], volumePercent: HControlNumber.integer(info["volumePercent"]),
            playing: HControlNumber.boolean(info["playing"]), paused: HControlNumber.boolean(info["paused"]),
            muted: HControlNumber.boolean(info["muted"]), confirmed: HControlNumber.boolean(info["confirmed"]),
            previousVolumePercent: HControlNumber.integer(info["previousVolumePercent"]),
            musicResumeContext: (info["musicResumeContext"] as? [String: Any]).flatMap(VideoMusicResumeContext.init(fields:)),
            musicBridge: VideoMusicBridgeIdentity(instance: info["bridgeInstanceId"], pid: info["bridgePid"]),
            observedAt: VideoMusicResumeContext.integer(info["observedAt"]))
    }
}

// Volume replies that name a definite refusal before any write. Anything else unconfirmed
// stays unknown, so H Chat never retries or reports a level it didn't read back. — Claude Opus 5.5
enum YouTubeVolumeReply {
    static let refusedBeforeWrite: Set<String> = ["stale-request", "invalid-or-stale-request", "no-youtube-target",
        "ambiguous-youtube-target", "pause-owner-changed", "stale-player-or-volume", "playback-command-expired",
        "volume-unsupported", "volume-unreadable", "discovery-unconfirmed"]
    // The extension advertises the player write; the menu-bar relay advertises that it carries the
    // delta and previous level. Both are required, so an older relay can never drop the delta.
    static let relativeCapabilities: Set<String> = ["youtubeRelativeVolume", "relayYouTubeRelativeVolume"]
    static func summary(_ outcome: VideoCommandOutcome) -> String {
        switch outcome {
        case .volume(let value): return "YouTube volume · \(value)%"
        case .unchanged("volume-history-empty"): return "No saved volume change for this video"
        case .unchanged("no-youtube-target"): return "No YouTube video found"
        case .unchanged("discovery-unconfirmed"): return "Couldn’t reach the YouTube tab, so nothing changed"
        case .unchanged("ambiguous-youtube-target"): return "More than one YouTube video could be meant, so nothing changed"
        case .unchanged("volume-unreadable"): return "Couldn’t read the YouTube volume, so nothing changed"
        case .unchanged("volume-unsupported"): return "Reload the YouTube page to enable volume changes"
        case .unsupported: return "Update Agent Flow Bridge to change YouTube volume"
        case .unchanged("pause-owner-changed"), .unchanged("stale-player-or-volume"): return "The YouTube video changed, so nothing changed"
        case .unchanged("stale-request"), .unchanged("playback-command-expired"), .rejected: return "YouTube volume arrived too late, so nothing changed"
        case .unchanged: return "Agent Flow Bridge refused the YouTube volume request, so nothing changed"
        case .unavailable: return "Agent Flow Bridge isn’t available"
        default: return "Couldn’t confirm YouTube volume. Check Agent Flow Bridge."
        }
    }
}

// The existing Bridge reports player changes and a five-second state heartbeat for
// YouTube and generic video tabs. Decode no titles, URLs or page content. These are
// display hints only. Opening the badge still requires the normal playbackStatus proof. — GPT-6.3 Astra
struct VideoPlaybackNotice: Decodable {
    let type: String
    let nativeTimestamp: Int
    let tabId: Int?
    let playing: Bool?
    let contentTimestamp: Int?
    let extensionTimestamp: Int?

    static func decode(_ payload: String) -> Self? {
        guard payload.utf8.count <= 65536,
              let event = try? JSONDecoder().decode(Self.self, from: Data(payload.utf8)),
              ["youtube-state", "youtube-tab-closed", "bridge-disconnected", "extension-ready"].contains(event.type)
        else { return nil }
        return event
    }
}

protocol VideoBridgeTransport: AnyObject {
    func observePlayback(_ listener: (@MainActor (VideoPlaybackNotice) -> Void)?)
    var onReply: (@MainActor (VideoBridgeReply) -> Void)? { get set }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?)
    // Additive: a transport that can't carry a delta never receives a relative request.
    var carriesVolumeDelta: Bool { get }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?, volumeDeltaPercent: Int?)
    var carriesMusicState: Bool { get }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?, volumeDeltaPercent: Int?, preserveMusicState: Bool?)
}
extension VideoBridgeTransport {
    func observePlayback(_ listener: (@MainActor (VideoPlaybackNotice) -> Void)?) {}
    var carriesVolumeDelta: Bool { false }
    var carriesMusicState: Bool { false }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?, volumeDeltaPercent: Int?) {
        post(requestId: requestId, action: action, issuedAt: issuedAt, seconds: seconds, volumePercent: volumePercent)
    }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?, volumeDeltaPercent: Int?, preserveMusicState: Bool?) {
        post(requestId: requestId, action: action, issuedAt: issuedAt, seconds: seconds, volumePercent: volumePercent, volumeDeltaPercent: volumeDeltaPercent)
    }
}

// Must match HelloChatVideoNotification in Agent Flow Bridge's AgentFlowBridgeShared.swift.
final class DistributedVideoBridgeTransport: NSObject, VideoBridgeTransport {
    static let request = Notification.Name("com.ethansk.hellochat.video.request")
    static let reply = Notification.Name("com.ethansk.hellochat.video.reply")
    var onReply: (@MainActor (VideoBridgeReply) -> Void)?
    override init() {
        super.init()
        // AppKit suspends distributed delivery while H Chat is inactive, which is the usual case
        // while Ethan watches a video. Replies must still arrive immediately.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(received(_:)),
            name: Self.reply, object: nil, suspensionBehavior: .deliverImmediately)
    }
    private static let stateNotice = Notification.Name("com.ethan.youtubeSpotifyMediaKey.bridgeToApp")
    private var onPlayback: (@MainActor (VideoPlaybackNotice) -> Void)?
    func observePlayback(_ listener: (@MainActor (VideoPlaybackNotice) -> Void)?) {
        let center = DistributedNotificationCenter.default()
        if onPlayback != nil { center.removeObserver(self, name: Self.stateNotice, object: nil) }
        onPlayback = listener
        if listener != nil {
            center.addObserver(self, selector: #selector(playerChanged(_:)),
                               name: Self.stateNotice, object: nil, suspensionBehavior: .deliverImmediately)
        }
    }
    @objc private func playerChanged(_ notification: Notification) {
        guard let payload = notification.userInfo?["payload"] as? String,
              let event = VideoPlaybackNotice.decode(payload) else { return }
        Task { @MainActor [weak self] in self?.onPlayback?(event) }
    }
    deinit { DistributedNotificationCenter.default().removeObserver(self) }
    var carriesVolumeDelta: Bool { true }
    var carriesMusicState: Bool { true }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?) {
        post(requestId: requestId, action: action, issuedAt: issuedAt, seconds: seconds, volumePercent: volumePercent, volumeDeltaPercent: nil)
    }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?, volumeDeltaPercent: Int?) {
        post(requestId: requestId, action: action, issuedAt: issuedAt, seconds: seconds, volumePercent: volumePercent,
             volumeDeltaPercent: volumeDeltaPercent, preserveMusicState: nil)
    }
    func post(requestId: String, action: String, issuedAt: Int, seconds: Int?, volumePercent: Int?, volumeDeltaPercent: Int?, preserveMusicState: Bool?) {
        var fields: [String: Any] = ["requestId": requestId, "action": action, "issuedAt": issuedAt]
        if let seconds { fields["seekSeconds"] = -seconds }
        if let volumePercent { fields["volumePercent"] = volumePercent }
        if let volumeDeltaPercent { fields["volumeDeltaPercent"] = volumeDeltaPercent }
        if let preserveMusicState { fields["preserveMusicState"] = preserveMusicState }
        DistributedNotificationCenter.default().postNotificationName(Self.request, object: nil,
            userInfo: fields, deliverImmediately: true)
    }
    @objc private func received(_ notification: Notification) {
        guard let info = notification.userInfo, let reply = VideoBridgeReply(notificationFields: info) else { return }
        Task { @MainActor [weak self] in self?.onReply?(reply) }
    }
}

private enum HControlNumber {
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue.rounded() == number.doubleValue,
              (0...100).contains(number.doubleValue) else { return nil }
        return number.intValue
    }
    static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

@MainActor final class VideoBridge: ObservableObject {
    typealias Scheduler = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
    static let protocolVersion = 1
    // The bridge README's setup heading is "## Install"; there is no "Install and load the extension" heading.
    static let installURL = URL(string: "https://github.com/EthanSK/AgentFlow/tree/main/companions/youtube-bridge#install")!
    static let statusTimeout: TimeInterval = 1.5
    static let commandTimeout: TimeInterval = 5
    @Published private(set) var availability: VideoBridgeAvailability = .checking
    private let transport: VideoBridgeTransport
    private let now: () -> Int
    private let schedule: Scheduler
    private let makeID: () -> String
    private struct Pending {
        let action: String
        let sequence: Int
        let issuedAt: Int
        let volume: VolumeAdjustment?
        let seekSeconds: Int?
        let completion: (@MainActor (VideoCommandOutcome) -> Void)?
        let musicContext: (@MainActor (VideoMusicResumeContext, Int, VideoMusicBridgeIdentity) -> Void)?
        let musicBridge: VideoMusicBridgeIdentity?
        let musicProbe: (@MainActor (VideoMusicBridgeIdentity?) -> Void)?
        var playbackProbe: (@MainActor (Bool?) -> Void)? = nil
        var cancelTimer: () -> Void = {}
    }
    // Ethan's “chain of commands” posts each distinct video setter or seek in admission order.
    // Probes may finish in any order. Once the earlier probe settles, post without waiting for
    // an effect reply. The existing Bridge worker orders effects it receives. Found and fixed by GPT-6.2 Sol.
    private final class VideoCommandAdmission {
        let issuedAt: Int
        let attempt: @MainActor (Bool) -> Void
        var ready: Bool?

        init(issuedAt: Int, attempt: @escaping @MainActor (Bool) -> Void) {
            self.issuedAt = issuedAt
            self.attempt = attempt
        }
    }
    private var videoCommandAdmissions: [VideoCommandAdmission] = []
    private var drainingVideoCommandAdmissions = false
    private var pending: [String: Pending] = [:]
    private var sequence = 0
    private var appliedSequence = 0
    private var supportsYouTubeVolume = false
    private var supportsYouTubeHistory = false
    private var supportsRelativeYouTubeVolume = false
    private var supportsVideoMusicResume = false
    private var musicBridge: VideoMusicBridgeIdentity?
    private var latestPlaybackSequence = 0

    // Ethan's “Video playing” badge shares command and agent playback reads. No
    // repeating timer, media action, or permission to bypass command timing. — GPT-6.3 Astra
    @Published private(set) var showsVideoPlaying = false
    private var homeReadSequence: Int?
    private static let homeLifetime = 5000 + Int(statusTimeout * 1000)
    private var homeExpiry: (() -> Void)?
    private var homeObservation = 0
    private var tabStates: [Int: (playing: Bool, observedAt: Int)] = [:]
    private var hiddenThroughSequence = 0

    func setHomeVisible(_ visible: Bool) {
        guard visible != (homeReadSequence != nil) else { return }
        if visible {
            transport.observePlayback { [weak self] event in self?.playerChanged(event) }
            // An in-flight command read can also provide the initial view.
            if let latest = pending.values.filter({ $0.action == "playbackStatus" }).map(\.sequence).max(),
               latest > hiddenThroughSequence {
                homeReadSequence = latest
            } else {
                refreshHomePlayback()
            }
        } else {
            transport.observePlayback(nil)
            homeReadSequence = nil
            hiddenThroughSequence = sequence
            clearHomePlayback()
        }
    }

    private func clearHomePlayback(forgetTabs: Bool = true) {
        homeExpiry?()
        homeExpiry = nil
        homeObservation = 0
        if forgetTabs { tabStates.removeAll() }
        if showsVideoPlaying { showsVideoPlaying = false }
    }

    private func refreshHomePlayback() {
        homeReadSequence = sequence + 1
        readPlayback { _ in }
    }

    private func displayPlayback(observedAt: Int) {
        // Only live player observations keep the badge visible. If the next
        // normal report goes missing, expire once, without asking again.
        let remaining = Self.homeLifetime - (now() - observedAt)
        guard remaining > 0 else { clearHomePlayback(); return }
        homeObservation = observedAt
        homeExpiry?()
        homeExpiry = schedule(Double(remaining) / 1000) { [weak self] in
            guard self?.homeObservation == observedAt else { return }
            self?.clearHomePlayback()
        }
        if !showsVideoPlaying { showsVideoPlaying = true }
    }

    private func playerChanged(_ event: VideoPlaybackNotice) {
        guard homeReadSequence != nil else { return }
        let time = now()
        guard event.nativeTimestamp > 0, event.nativeTimestamp <= time,
              time - event.nativeTimestamp <= 2500 else { return }
        if event.type == "bridge-disconnected" {
            homeReadSequence = sequence + 1
            clearHomePlayback()
            return
        }
        if event.type == "youtube-state" {
            guard let tab = event.tabId, tab >= 0, let playing = event.playing,
                  let sample = event.contentTimestamp ?? event.extensionTimestamp, sample > 0,
                  sample <= time, time - sample <= 2500 else { return }
            let previous = tabStates[tab]
            guard sample >= (previous?.observedAt ?? 0) else { return }
            tabStates[tab] = (playing, sample)
            // A fresh heartbeat keeps a confirmed badge alive without another
            // all-tab scan. A paused background tab cannot extend that deadline.
            if playing && showsVideoPlaying {
                if sample > homeObservation { displayPlayback(observedAt: sample) }
                return
            }
            if previous?.playing == playing { return }
            if !playing {
                if previous == nil {
                    if tabStates.values.contains(where: { $0.playing && time - $0.observedAt <= Self.homeLifetime }) { return }
                    if !showsVideoPlaying && !pending.values.contains(where: { $0.sequence == homeReadSequence }) { return }
                }
                clearHomePlayback(forgetTabs: false)
            }
        } else if event.type == "youtube-tab-closed" {
            if let tab = event.tabId, tabStates.removeValue(forKey: tab)?.playing == false { return }
            clearHomePlayback(forgetTabs: false)
        } else {
            clearHomePlayback()
        }
        // A different tab may still be playing. Ask the existing all-tab reader
        // on a change, never infer the answer from a Play command or connection.
        refreshHomePlayback()
    }
    var pendingCount: Int { pending.count }

    init(transport: VideoBridgeTransport = DistributedVideoBridgeTransport(),
         now: @escaping () -> Int = { Int(Date().timeIntervalSince1970 * 1000) },
         schedule: @escaping Scheduler = VideoBridge.mainScheduler,
         makeID: @escaping () -> String = { UUID().uuidString }) {
        self.transport = transport; self.now = now; self.schedule = schedule; self.makeID = makeID
        transport.onReply = { [weak self] reply in self?.receive(reply) }
    }

    nonisolated static func mainScheduler(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        }
        return { task.cancel() }
    }

    // Status checks the live extension without operating a tab.
    func refresh() {
        guard !pending.values.contains(where: { $0.action == "status" }) else { return }
        start(action: "status", completion: nil, timeout: Self.statusTimeout)
    }

    // One actual browser read for one current candidate. This never plays, pauses, retries,
    // updates media ownership or treats a connected bridge as evidence of playback. — GPT-6.1 Sol
    func readPlayback(_ completion: @escaping @MainActor (Bool?) -> Void) {
        start(action: "playbackStatus", playbackProbe: completion, completion: nil, timeout: Self.statusTimeout)
    }

    static func playbackState(_ reply: VideoBridgeReply, issuedAt: Int, now: Int) -> Bool? {
        let capabilities: Set<String> = ["videoPlaybackStateV1", "hostVideoPlaybackStateV1", "relayVideoPlaybackStateV1"]
        guard reply.protocolVersion == protocolVersion, reply.state == "done", reply.confirmed == true,
              reply.changed == false, capabilities.isSubset(of: reply.capabilities ?? []),
              let playing = reply.playing, reply.paused == !playing, let observed = reply.observedAt,
              issuedAt >= 0, now >= issuedAt, now - issuedAt <= 2500,
              observed >= issuedAt, observed <= now else { return nil }
        return playing
    }

    // One request, one reply. A timeout reports unconfirmed and checks status; it never resends.
    func send(_ command: VideoCommand, completion: @escaping @MainActor (VideoCommandOutcome) -> Void = { _ in }) {
        send(command, preserveMusicState: false, musicContext: nil, completion: completion)
    }
    private func send(_ command: VideoCommand, preserveMusicState: Bool,
                      musicContext: (@MainActor (VideoMusicResumeContext, Int, VideoMusicBridgeIdentity) -> Void)?,
                      completion: @escaping @MainActor (VideoCommandOutcome) -> Void) {
        start(action: command.rawValue, preserveMusicState: preserveMusicState, musicContext: musicContext, completion: completion, timeout: Self.commandTimeout)
    }

    // Check the live extension immediately before sending an action. A disconnected
    // extension can never receive an old command after it reconnects.
    func sendIfAvailable(_ command: VideoCommand, seconds: Int = VideoCommand.rewindSeconds(), shouldSend: @escaping @MainActor () -> Bool = { true },
                         completion: @escaping @MainActor (VideoCommandOutcome) -> Void) {
        sendIfAvailable(command, seconds: seconds, shouldSend: shouldSend, preserveMusicState: { false }, musicContext: nil, completion: completion)
    }
    func sendIfAvailable(_ command: VideoCommand, seconds: Int = VideoCommand.rewindSeconds(), shouldSend: @escaping @MainActor () -> Bool = { true },
                         preserveMusicState: @escaping @MainActor () -> Bool,
                         musicContext: (@MainActor (VideoMusicResumeContext, Int, VideoMusicBridgeIdentity) -> Void)?,
                         completion: @escaping @MainActor (VideoCommandOutcome) -> Void) {
        guard command != .rewind || VideoCommand.durationRange.contains(seconds) else {
            completion(.rejected); return
        }
        let admission = VideoCommandAdmission(issuedAt: now()) { [weak self] ready in
            guard ready, let self else { completion(.unavailable); return }
            guard shouldSend() else { completion(.rejected); return }
            if command == .rewind {
                self.start(action: command.rawValue, seconds: seconds, completion: completion, timeout: Self.commandTimeout)
            } else {
                self.send(command, preserveMusicState: preserveMusicState(), musicContext: musicContext, completion: completion)
            }
        }
        videoCommandAdmissions.append(admission)
        let finishProbe: @MainActor (Bool) -> Void = { [weak self] ready in
            admission.ready = ready
            self?.drainVideoCommandAdmissions()
        }
        if command.slot.isRewind {
            probeRewind(custom: command == .rewind, completion: finishProbe)
        } else {
            start(action: "status", completion: { finishProbe($0 == .unchanged("connected")) }, timeout: Self.statusTimeout)
        }
    }

    private func drainVideoCommandAdmissions() {
        guard !drainingVideoCommandAdmissions else { return }
        drainingVideoCommandAdmissions = true
        defer { drainingVideoCommandAdmissions = false }
        while let admission = videoCommandAdmissions.first, let ready = admission.ready {
            videoCommandAdmissions.removeFirst()
            let age = now() - admission.issuedAt
            admission.attempt(ready && age >= 0 && age <= Int(Self.statusTimeout * 1000))
        }
    }

    // Only the Chrome side can bind a history to the exact page player.
    // Older bridges have no such identity. Never guess a tab or use Mac volume.
    func stepYouTubeVolume(_ step: AdjustmentStep, shouldSend: @escaping @MainActor () -> Bool,
                           completion: @escaping @MainActor (VideoCommandOutcome) -> Void) {
        start(action: "status", completion: { [weak self] status in
            guard let self, status == .unchanged("connected") else { completion(.unavailable); return }
            guard self.supportsYouTubeHistory else { completion(.unsupported); return }
            guard shouldSend() else { completion(.rejected); return }
            self.start(action: step == .undo ? "undoVolume" : "redoVolume",
                       completion: completion, timeout: Self.commandTimeout)
        }, timeout: Self.statusTimeout)
    }

    // Capability is read from this exact fresh status reply; older bridge versions
    // never receive an absolute-volume action. No fallback to a relative volume key. — GPT-6.1 Sol
    func setYouTubeVolume(_ percent: Int, shouldSend: @escaping @MainActor () -> Bool = { true },
                          completion: @escaping @MainActor (VideoCommandOutcome) -> Void) {
        setYouTubeVolume(.absolute(percent), shouldSend: shouldSend, completion: completion)
    }

    // “Plus ten” is one adjustVolume request: the extension reads the bound player's level, writes
    // clamp(level + delta) once and reads it back. It is never an Up/Down key and never two requests.
    // A missing capability on either the extension or the relay reports unsupported; nothing is sent. — Claude Opus 5.5
    func setYouTubeVolume(_ adjustment: VolumeAdjustment, shouldSend: @escaping @MainActor () -> Bool = { true },
                          completion: @escaping @MainActor (VideoCommandOutcome) -> Void) {
        guard adjustment.isValid else { completion(.rejected); return }
        start(action: "status", completion: { [weak self] status in
            guard let self, status == .unchanged("connected") else { completion(.unavailable); return }
            let supported = adjustment.isRelative ? self.supportsRelativeYouTubeVolume && self.transport.carriesVolumeDelta : self.supportsYouTubeVolume
            guard supported else { completion(.unsupported); return }
            guard shouldSend() else { completion(.rejected); return }
            self.start(action: adjustment.isRelative ? "adjustVolume" : "setVolume", volume: adjustment,
                       completion: completion, timeout: Self.commandTimeout)
        }, timeout: Self.statusTimeout)
    }

    func probeRewind(custom: Bool = false, completion: @escaping @MainActor (Bool) -> Void) {
        start(action: custom ? "seekStatus" : "rewindStatus", completion: { outcome in
            completion(outcome == .unchanged(custom ? "custom-seek-supported" : "rewind-supported"))
        }, timeout: Self.statusTimeout)
    }

    // Passive music reads must establish this exact native bridge afresh. A
    // snapshot request's own claimed identity never grants that capability. — GPT-6.1 Sol
    func probeMusicBridge(_ completion: @escaping @MainActor (VideoMusicBridgeIdentity?) -> Void) {
        start(action: "status", musicProbe: completion, completion: nil, timeout: Self.statusTimeout)
    }

    func stop() {
        setHomeVisible(false)
        videoCommandAdmissions.removeAll()
        let abandoned = Array(pending.values)
        pending.removeAll()
        for entry in abandoned { entry.cancelTimer(); entry.playbackProbe?(nil) }
        supportsVideoMusicResume = false; musicBridge = nil
    }

    func receive(_ reply: VideoBridgeReply) {
        // Unknown, expired or repeated ids are ignored, so a late reply can't replay anything.
        guard let entry = pending[reply.requestId], entry.action == reply.action else { return }
        pending[reply.requestId] = nil
        entry.cancelTimer()
        if entry.action == "playbackStatus" {
            let playing = Self.playbackState(reply, issuedAt: entry.issuedAt, now: now())
            if homeReadSequence == entry.sequence {
                if playing == true, let observed = reply.observedAt { displayPlayback(observedAt: observed) }
                else { clearHomePlayback() }
            }
            entry.playbackProbe?(playing)
            return
        }
        let compatible = reply.protocolVersion == Self.protocolVersion
        let currentStatus = entry.sequence >= appliedSequence
        switch (reply.state, entry.action == "status") {
        case ("available", true):
            apply(compatible ? .available : .unavailable(.incompatible), sequence: entry.sequence)
            supportsYouTubeVolume = compatible && reply.capabilities?.contains("youtubeAbsoluteVolume") == true
            supportsYouTubeHistory = compatible && supportsYouTubeVolume &&
                Set(["youtubeVolumeHistoryV1", "relayYouTubeVolumeHistoryV1"]).isSubset(of: reply.capabilities ?? [])
            supportsRelativeYouTubeVolume = compatible && supportsYouTubeVolume &&
                YouTubeVolumeReply.relativeCapabilities.isSubset(of: reply.capabilities ?? [])
            if currentStatus {
                supportsVideoMusicResume = compatible && reply.capabilities?.contains(VideoMusicResumeContext.capability) == true && reply.musicBridge != nil
                musicBridge = supportsVideoMusicResume ? reply.musicBridge : nil
            }
            entry.musicProbe?(currentStatus && supportsVideoMusicResume ? musicBridge : nil)
            entry.completion?(compatible ? .unchanged("connected") : .unavailable)
        case ("done", false) where compatible:
            apply(.available, sequence: entry.sequence)
            if entry.action == "undoVolume" || entry.action == "redoVolume" {
                if reply.changed == false, reply.confirmed != true, let reason = reply.reason,
                   reason == "volume-history-empty" || reason == "stale-player-or-volume" {
                    entry.completion?(.unchanged(reason))
                } else if reply.changed == true, let before = reply.previousVolumePercent,
                          let after = reply.volumePercent, before != after,
                          VolumeAdjustment.percentRange.contains(before), VolumeAdjustment.percentRange.contains(after) {
                    entry.completion?(Self.volumeOutcome(.absolute(after), reply))
                } else { entry.completion?(.unconfirmed) }
            } else if entry.action == "setVolume" || entry.action == "adjustVolume" {
                entry.completion?(Self.volumeOutcome(entry.volume, reply))
            } else if let command = VideoCommand(rawValue: entry.action), command.slot.isRewind,
                      reply.changed == true {
                // Validate reported movement against this request, never infer it
                // from the argument. A player near zero can rewind by much less.
                let limit = command == .rewindFive ? 5 : command == .rewindTen ? 10 : entry.seekSeconds ?? 0
                guard reply.reason == nil || reply.reason == "rewound",
                      let moved = reply.movedSeconds, moved.isFinite, moved > 0,
                      moved <= Double(limit) + 0.001 else {
                    entry.completion?(.unconfirmed)
                    return
                }
                entry.completion?(.rewound(moved))
            } else {
                let outcome: VideoCommandOutcome = reply.changed == true ? .changed : .unchanged(reply.reason ?? "no-video")
                entry.completion?(outcome)
                if entry.action == "play", entry.sequence == latestPlaybackSequence, outcome.confirms(.play),
                   reply.capabilities?.contains(VideoMusicResumeContext.capability) == true,
                   let boundBridge = entry.musicBridge, reply.musicBridge == boundBridge,
                   let context = reply.musicResumeContext, context.isCurrent(issuedAt: entry.issuedAt, now: now()) {
                    entry.musicContext?(context, entry.issuedAt, boundBridge)
                }
            }
        case ("unavailable", _):
            apply(.unavailable(.notConnected), sequence: entry.sequence)
            // A player request has already left H Chat. Losing the bridge cannot prove
            // that its write did not happen; never make a relative fallback eligible. — GPT-6.1 Sol
            entry.completion?(entry.volume == nil ? .unavailable : .unconfirmed)
        case ("rejected", true):
            apply(.unavailable(.noReply), sequence: entry.sequence)
            entry.completion?(.unavailable)
        case ("rejected", false):
            // A rejected volume request is definite: the relay or extension refused it before any write.
            entry.completion?(entry.volume != nil && (!compatible || reply.changed == true) ? .unconfirmed : .rejected)
        default:
            apply(.unavailable(.incompatible), sequence: entry.sequence)
            entry.completion?(entry.volume == nil ? .unavailable : .unconfirmed)
        }
        if entry.action == "status", reply.state != "available" {
            if currentStatus { supportsVideoMusicResume = false; musicBridge = nil }
            entry.musicProbe?(nil)
        }
    }

    // Absolute: exactly the requested level. Relative: the reply's previous level plus the delta,
    // clamped to 0–100, must equal the level read back. Play/pause/mute must all be reported. — Claude Opus 5.5
    static func volumeOutcome(_ requested: VolumeAdjustment?, _ reply: VideoBridgeReply) -> VideoCommandOutcome {
        guard let requested, requested.isValid else { return .unconfirmed }
        if reply.confirmed != true {
            guard reply.changed != true, let reason = reply.reason, YouTubeVolumeReply.refusedBeforeWrite.contains(reason) else { return .unconfirmed }
            return .unchanged(reason)
        }
        guard let after = reply.volumePercent, reply.playing != nil, reply.paused != nil, reply.muted != nil,
              !(reply.playing == true && reply.paused == true) else { return .unconfirmed }
        if requested.isRelative {
            guard let before = reply.previousVolumePercent, requested.target(from: before) == after else { return .unconfirmed }
        } else {
            guard after == requested.amount else { return .unconfirmed }
        }
        return .volume(after)
    }

    private func start(action: String, seconds: Int? = nil, volume: VolumeAdjustment? = nil,
                       preserveMusicState: Bool = false,
                       musicContext: (@MainActor (VideoMusicResumeContext, Int, VideoMusicBridgeIdentity) -> Void)? = nil,
                       musicProbe: (@MainActor (VideoMusicBridgeIdentity?) -> Void)? = nil,
                       playbackProbe: (@MainActor (Bool?) -> Void)? = nil,
                       completion: (@MainActor (VideoCommandOutcome) -> Void)?, timeout: TimeInterval) {
        let id = makeID()
        let issuedAt = now()
        sequence += 1
        if action == "play" || action == "pause" { latestPlaybackSequence = sequence }
        if action == "playbackStatus", homeReadSequence != nil { homeReadSequence = sequence }
        let preserve = action == "play" && preserveMusicState && supportsVideoMusicResume && transport.carriesMusicState
        pending[id] = Pending(action: action, sequence: sequence, issuedAt: issuedAt, volume: volume, seekSeconds: seconds, completion: completion,
                              musicContext: preserve ? musicContext : nil, musicBridge: preserve ? musicBridge : nil, musicProbe: musicProbe,
                              playbackProbe: playbackProbe)
        let cancel = schedule(timeout) { [weak self] in self?.expire(id) }
        if pending[id] != nil { pending[id]?.cancelTimer = cancel } else { cancel() }
        let absolute = volume.flatMap { $0.isRelative ? nil : $0.amount }
        let delta = volume.flatMap { $0.isRelative ? $0.amount : nil }
        transport.post(requestId: id, action: action, issuedAt: issuedAt, seconds: seconds, volumePercent: absolute,
                       volumeDeltaPercent: delta, preserveMusicState: preserve ? true : nil)
    }

    private func expire(_ id: String) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        if entry.action == "playbackStatus" {
            if homeReadSequence == entry.sequence { clearHomePlayback() }
            entry.playbackProbe?(nil)
            return
        }
        if entry.action == "status" {
            if entry.sequence >= appliedSequence { supportsVideoMusicResume = false; musicBridge = nil }
            entry.musicProbe?(nil)
            apply(.unavailable(.noReply), sequence: entry.sequence)
            entry.completion?(.unavailable)
        } else {
            entry.completion?(.unconfirmed)
            refresh()
        }
    }

    private func apply(_ value: VideoBridgeAvailability, sequence: Int) {
        guard sequence >= appliedSequence else { return } // An older request's late answer never overwrites a newer one.
        appliedSequence = sequence
        if case .unavailable = value, let read = homeReadSequence, sequence >= read {
            homeReadSequence = self.sequence + 1
            clearHomePlayback()
        }
        if availability != value { availability = value }
    }
}

// Consume the occurrence first. Dispatch checks the current extension connection,
// so a later reconnection cannot replay an ignored phrase.
typealias VideoPhraseDetectors = CommandPhraseDetectors<VideoCommand>

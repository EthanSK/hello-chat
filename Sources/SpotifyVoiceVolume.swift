// Connect the reversible volume lease to native Spotify Apple Events and the
// read-only call observer. All application events run away from the UI thread.
import AppKit
import ApplicationServices
import Carbon
import Combine
import Foundation

enum SpotifyVolumeControl {
    private static let volumeProperty: OSType = 0x70566f6c // Spotify's own pVol, never system output.
    private static let playerStateProperty: OSType = 0x70506c53 // pPlS, read only. — Claude Opus 5.5

    static func application() -> NSRunningApplication? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client")
            .filter { !$0.isTerminated }
        return apps.count == 1 ? apps[0] : nil
    }

    // Finding 9: one running Spotify's identity, process ID plus launch time, so a restarted
    // Spotify (even one reusing the PID) is a different player. nil when Spotify isn't running or
    // has no launch time. Read only; sends no Apple event. — Claude Opus 5.5
    static func identity() -> String? {
        guard let app = application(), let launch = app.launchDate else { return nil }
        return "\(app.processIdentifier):\(launch.timeIntervalSince1970)"
    }

    static func authorize(ask: Bool) throws {
        guard let app = application() else { throw SpotifyControlError.unavailable }
        let target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kAECoreSuite), typeWildCard, ask)
        if status == errAEEventNotPermitted || status == errAEEventWouldRequireUserConsent {
            throw SpotifyControlError.permissionRequired
        }
        guard status == noErr else { throw SpotifyControlError.appleEvent(status) }
    }

    static func read() throws -> Int? {
        guard application() != nil else { return nil }
        try authorize(ask: false)
        let reply = try send(eventID: AEEventID(kAEGetData))
        guard let value = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else {
            throw SpotifyControlError.invalidReply
        }
        let volume = Int(value.int32Value)
        guard (0...100).contains(volume) else { throw SpotifyControlError.invalidReply }
        return volume
    }

    static func write(_ volume: Int, expected: Int, exact: Bool) throws -> Int {
        guard (0...100).contains(volume) else { throw SpotifyControlError.invalidReply }
        guard let app = application() else { throw SpotifyControlError.unavailable }
        // The user can move the slider, or Spotify can restart, after the
        // original snapshot. Do not overwrite that intervening change.
        return try SpotifyVolumeWrite.perform(volume, expected: expected, read: {
            guard application()?.processIdentifier == app.processIdentifier else { throw SpotifyControlError.volumeChanged }
            return try read()
        }, exact: exact, set: { requested in
            _ = try send(eventID: AEEventID(kAESetData), volume: requested, processIdentifier: app.processIdentifier)
        })
    }

    /// Voice Clarity's music check: Spotify's `player state` (pPlS) and `sound volume`, from
    /// the same Spotify process, read without prompting. Read only. — Claude Opus 5.5
    static func readPlayback(processIdentifier: pid_t) throws -> (state: OSType, volume: Int)? {
        guard application()?.processIdentifier == processIdentifier else { return nil }
        try authorize(ask: false)
        let state = try send(eventID: AEEventID(kAEGetData), processIdentifier: processIdentifier, property: playerStateProperty, timeout: 0.5)
        guard let code = state.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.enumCodeValue else {
            throw SpotifyControlError.invalidReply
        }
        guard SpotifyPlayerState(code: code) == .playing else { return (code, 0) }
        let volume = try send(eventID: AEEventID(kAEGetData), processIdentifier: processIdentifier, timeout: 0.5)
        guard let level = volume.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)).map({ Int($0.int32Value) }),
              (0...100).contains(level) else { throw SpotifyControlError.invalidReply }
        return (code, level)
    }

    // Exact-source reads for Ethan's Play-video music policy. Only native facts are
    // returned in memory; no track identifiers enter diagnostics or preferences.
    // Reads and the single directional Pause share the existing serial controller. — GPT-6.1 Sol
    static func readMusicSource(before deadline: Int) throws -> SpotifyVideoMusicResume.Snapshot? {
        guard let app = application(), let launch = app.launchDate,
              let micros = SpotifyMusicIdentity.launchMicroseconds(launch.timeIntervalSince1970) else { return nil }
        try authorize(ask: false)
        func read(_ property: OSType, container: OSType? = nil) throws -> NSAppleEventDescriptor {
            let remaining = Double(deadline) / 1000 - Date().timeIntervalSince1970
            guard remaining > 0 else { throw SpotifyControlError.volumeChanged }
            return try send(eventID: AEEventID(kAEGetData), processIdentifier: app.processIdentifier,
                            property: property, containerProperty: container, timeout: min(0.35, remaining))
        }
        let trackProperty: OSType = 0x49442020 // Spotify track ID: 'ID  ', inside current track pTrk.
        let currentTrack: OSType = 0x7054726b
        guard let track = try read(trackProperty, container: currentTrack).paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              SpotifyMusicIdentity.validTrack(track),
              let state = try read(playerStateProperty).paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.enumCodeValue,
              try read(trackProperty, container: currentTrack).paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue == track,
              let after = application(), after.processIdentifier == app.processIdentifier, after.launchDate == launch else { return nil }
        let facts = SpotifyMusicIdentity.Facts(bundleIdentifier: "com.spotify.client", pid: app.processIdentifier,
                                             launchUnixMicroseconds: micros, trackIdentifier: track)
        let playing: SpotifyVideoMusicResume.State = state == 0x6b505350 ? .playing : state == 0x6b505370 ? .paused : state == 0x6b505353 ? .stopped : .other
        return .init(identity: facts, state: playing)
    }

    static func pauseMusicSource(_ expected: SpotifyVideoMusicResume.Snapshot, before deadline: Int,
                                 stillCurrent: () -> Bool) throws {
        guard let app = application(), app.processIdentifier == expected.identity.pid,
              let launch = app.launchDate,
              SpotifyMusicIdentity.launchMicroseconds(launch.timeIntervalSince1970) == expected.identity.launchUnixMicroseconds else {
            throw SpotifyControlError.volumeChanged
        }
        let event = NSAppleEventDescriptor(eventClass: 0x73706679, eventID: 0x50617573, // spfy / Paus, never playpause.
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: app.processIdentifier),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        let remaining = Double(deadline) / 1000 - Date().timeIntervalSince1970
        guard remaining > 0, stillCurrent(), !app.isTerminated else { throw SpotifyControlError.volumeChanged }
        let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: min(0.35, remaining))
        if let error = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber)), error.int32Value != 0 {
            throw SpotifyControlError.appleEvent(error.int32Value)
        }
    }

    private static func send(eventID: AEEventID, volume: Int? = nil, processIdentifier: pid_t? = nil,
                             property propertyCode: OSType = volumeProperty, containerProperty: OSType? = nil,
                             timeout: TimeInterval = 2) throws -> NSAppleEventDescriptor {
        // Address the existing process, so a quit race cannot launch Spotify.
        guard let app = application() else { throw SpotifyControlError.unavailable }
        guard processIdentifier == nil || processIdentifier == app.processIdentifier else { throw SpotifyControlError.volumeChanged }
        return try sendProperty(to: app, eventID: eventID, volume: volume, property: propertyCode,
                                containerProperty: containerProperty, timeout: timeout)
    }

    private static func getPlayerState(_ app: NSRunningApplication) throws -> NSAppleEventDescriptor {
        guard !app.isTerminated else { throw SpotifyControlError.unavailable }
        return try sendProperty(to: app, eventID: AEEventID(kAEGetData), volume: nil,
                                property: playerStateProperty, containerProperty: nil, timeout: 0.25)
    }

    private static func sendProperty(to app: NSRunningApplication, eventID: AEEventID, volume: Int?,
                                     property propertyCode: OSType, containerProperty: OSType?,
                                     timeout: TimeInterval) throws -> NSAppleEventDescriptor {
        // Shared native property construction; current-track ID nests one property
        // under pTrk while existing volume/state reads retain a null container. — GPT-6.1 Sol
        func property(_ code: OSType, in container: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
            let value = NSAppleEventDescriptor.record()
            value.setDescriptor(NSAppleEventDescriptor(typeCode: OSType(typeProperty)), forKeyword: AEKeyword(keyAEDesiredClass))
            value.setDescriptor(NSAppleEventDescriptor(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
            value.setDescriptor(NSAppleEventDescriptor(typeCode: code), forKeyword: AEKeyword(keyAEKeyData))
            value.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
            guard let object = value.coerce(toDescriptorType: OSType(typeObjectSpecifier)) else { throw SpotifyControlError.invalidReply }
            return object
        }
        let container = try containerProperty.map { try property($0, in: .null()) } ?? .null()
        let object = try property(propertyCode, in: container)
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kAECoreSuite), eventID: eventID,
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: app.processIdentifier),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(object, forKeyword: AEKeyword(keyDirectObject))
        if let volume { event.setParam(NSAppleEventDescriptor(int32: Int32(volume)), forKeyword: AEKeyword(keyAEData)) }
        let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout)
        if let error = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber)), error.int32Value != 0 {
            throw SpotifyControlError.appleEvent(error.int32Value)
        }
        return reply
    }
}

@MainActor final class SpotifyVoiceVolume: ObservableObject {
    @Published private(set) var permissionRequired = false
    @Published private(set) var message = ""
    private let monitor: VoiceCallMonitor
    private let queue = DispatchQueue(label: "HelloChat.spotify-volume", qos: .utility)
    private let session: SpotifyVolumeSession
    private let requestAuthorization: @Sendable () throws -> Void
    private var enabled = false
    private var presence: VoiceCallPresence = .unknown
    private var callIdentifier: String?
    private var microphoneMuted: Bool?
    private var outputSilenced: Bool?
    private var microphoneIntentAt = -Double.infinity
    private var outputIntentAt = -Double.infinity
    // Why the observer last changed presence: metadata only, for diagnostics.
    private var evidence: String?
    private(set) var callEpoch = 0
    private var generation = 0
    private var spotifyLaunchObserver: NSObjectProtocol?
    private var spotifyTerminationObserver: NSObjectProtocol?
    private var musicObservation: VideoMusicObservation?
    private var musicObservationRequests: DistributedVideoMusicObservationRequests?
    private var musicObservationEnabled = false
    let videoMusicGate = VideoMusicResumeGate()
    private let videoMusicAccess: SpotifyVideoMusicResume.Access
    private let musicBridgeCurrent: (VideoMusicBridgeIdentity) -> Bool

    init(monitor: VoiceCallMonitor, receiptURL: URL = AppPaths.support.appendingPathComponent("SpotifyVolume/restore.json"),
         access: SpotifyVolumeSession.Access? = nil,
         requestAuthorization: @escaping @Sendable () throws -> Void = { try SpotifyVolumeControl.authorize(ask: true) },
         videoMusicAccess: SpotifyVideoMusicResume.Access? = nil,
         musicBridgeCurrent: @escaping (VideoMusicBridgeIdentity) -> Bool = SpotifyVoiceVolume.musicBridgeIsCurrent) {
        self.monitor = monitor
        self.requestAuthorization = requestAuthorization
        self.musicBridgeCurrent = musicBridgeCurrent
        self.videoMusicAccess = videoMusicAccess ?? .init(now: { Int(Date().timeIntervalSince1970 * 1000) },
            read: SpotifyVolumeControl.readMusicSource, pause: SpotifyVolumeControl.pauseMusicSource)
        let receipt = SpotifyVolumeReceipt(url: receiptURL)
        session = SpotifyVolumeSession(access: access ?? .init(read: SpotifyVolumeControl.read, write: SpotifyVolumeControl.write,
            load: receipt.load, save: receipt.save, player: SpotifyVolumeControl.identity))
    }

    func observe(_ state: VoiceCallObservation) {
        guard enabled else { return }
        let nextIdentifier = state.presence == .inactive ? nil : state.callIdentifier ?? callIdentifier
        let replaced = callIdentifier != nil && nextIdentifier != callIdentifier
        if (state.presence == .inactive && presence != .inactive) || replaced {
            microphoneMuted = nil
            outputSilenced = nil; microphoneIntentAt = -.infinity; outputIntentAt = -.infinity
            callEpoch += 1
        }
        let boundAudio = state.verifiedCallIdentifier != nil && state.verifiedCallIdentifier == nextIdentifier
        let nativeMic = boundAudio && (state.observedAt ?? -.infinity) >= microphoneIntentAt ? state.microphoneMuted : nil
        let nativeOutput = boundAudio && (state.observedAt ?? -.infinity) >= outputIntentAt ? state.outputSilenced : nil
        guard state.presence != presence || nextIdentifier != callIdentifier
            || nativeMic.map({ $0 != microphoneMuted }) == true || nativeOutput.map({ $0 != outputSilenced }) == true else { return }
        presence = state.presence
        callIdentifier = nextIdentifier
        if let nativeMic { microphoneMuted = nativeMic }
        if let nativeOutput { outputSilenced = nativeOutput }
        evidence = state.evidence
        reconcile()
    }

    // Both native Voice controls and H Chat's admitted audio commands feed the same
    // reversible lease. A read started before an explicit command cannot undo it. — GPT-6.1 Sol
    func confirmMicrophoneMute(_ muted: Bool, in epoch: Int) {
        guard enabled, epoch == callEpoch else { return }
        microphoneMuted = muted
        microphoneIntentAt = Diagnostics.now
        if presence == .active { reconcile() }
        else { monitor.refresh() }
    }

    // Keep Ethan's phrase-to-Spotify behavior without making its native key wait
    // for Voice buttons. This is the requested phrase direction, not mute readback. — GPT-6.1 Sol
    func microphonePhraseSent(_ requestedMuted: Bool, in epoch: Int) {
        guard enabled, epoch == callEpoch, presence == .active else { return }
        microphoneMuted = requestedMuted
        microphoneIntentAt = Diagnostics.now
        reconcile()
    }
    func outputPhraseSent(_ requestedSilenced: Bool, in epoch: Int) {
        guard enabled, epoch == callEpoch, presence == .active else { return }
        outputSilenced = requestedSilenced; outputIntentAt = Diagnostics.now
        reconcile()
    }

    func setEnabled(_ value: Bool) {
        observeSpotifyLaunch()
        enabled = value; generation += 1; callEpoch += 1
        monitor.observesAudioState = value
        presence = value ? .unknown : .inactive
        callIdentifier = nil
        microphoneMuted = nil
        outputSilenced = nil; microphoneIntentAt = -.infinity; outputIntentAt = -.infinity
        evidence = nil
        if !value { reconcile() }
    }

    func requestPermission() {
        let generation = self.generation
        let requestAuthorization = self.requestAuthorization
        queue.async { [weak self] in
            let granted: Bool
            do { try requestAuthorization(); granted = true }
            catch { granted = false; Diagnostics.shared.failure("spotify.permission.failed", error) }
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                if granted { self.permissionRequired = false; self.musicObservation?.refresh() }
                self.reconcile(); self.monitor.refresh()
            }
        }
    }

    private func observeSpotifyLaunch() {
        guard spotifyLaunchObserver == nil else { return }
        spotifyLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == "com.spotify.client" else { return }
                // Even after the setting is disabled, a receipt can be waiting
                // for Spotify to reopen. Restore it without restarting H Chat.
                Task { @MainActor [weak self] in self?.reconcile(); self?.videoMusicProviderChanged() }
            }
        spotifyTerminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == "com.spotify.client" else { return }
                Task { @MainActor [weak self] in self?.videoMusicProviderChanged() }
            }
    }

    // Reuse the one native reader and serial queue. No bridge Automation grant,
    // new Spotify listener, timer or automatic consent prompt. — GPT-6.1 Sol
    func startVideoMusicObservation(enabled: Bool,
        probe: @escaping (@escaping @MainActor (VideoMusicBridgeIdentity?) -> Void) -> Void) {
        musicObservationEnabled = enabled
        guard musicObservation == nil else { musicObservation?.setEnabled(enabled); return }
        let access = videoMusicAccess
        musicObservation = VideoMusicObservation(access: .init(now: access.now, probe: probe,
            bridgeIsCurrent: musicBridgeCurrent, read: { [weak self] deadline, completion in
                guard let self else { return }
                self.queue.async {
                    let observedAt = access.now()
                    let snapshot: VideoMusicObservation.Snapshot
                    var permissionDenied = false
                    do {
                        if let source = try access.read(deadline) {
                            let state: VideoMusicObservation.State
                            switch source.state {
                            case .playing: state = .playing
                            case .paused: state = .paused
                            case .stopped: state = .stopped
                            case .other: state = .unknown
                            }
                            snapshot = .init(state: state, fingerprint: SpotifyMusicIdentity.fingerprint(source.identity), observedAt: observedAt)
                        } else {
                            let absent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").allSatisfy(\.isTerminated)
                            snapshot = .init(state: absent ? .notRunning : .unknown, fingerprint: nil, observedAt: observedAt)
                        }
                    } catch {
                        if case SpotifyControlError.permissionRequired = error { permissionDenied = true }
                        snapshot = .init(state: .unknown, fingerprint: nil, observedAt: observedAt)
                    }
                    Task { @MainActor [weak self] in
                        if permissionDenied, self?.musicObservationEnabled == true {
                            self?.permissionRequired = true
                            self?.message = "Allow Spotify control to use the video’s previous music state."
                        }
                        completion(snapshot)
                    }
                }
            }, publish: { fields in
                DistributedNotificationCenter.default().postNotificationName(Notification.Name(VideoMusicObservationRequest.response),
                    object: nil, userInfo: fields, deliverImmediately: true)
            }))
        musicObservationRequests = DistributedVideoMusicObservationRequests { [weak self] fields in self?.musicObservation?.receive(fields) }
        musicObservation?.setEnabled(enabled)
    }
    func setVideoMusicObservationEnabled(_ enabled: Bool) {
        musicObservationEnabled = enabled; musicObservation?.setEnabled(enabled)
    }
    func videoMusicProviderChanged() {
        videoMusicGate.invalidate()
        musicObservation?.providerChanged()
    }
    // Bind the claimed PID to the installed bridge's actual native application.
    // An absent/replaced process never permits a read or a music write. — GPT-6.1 Sol
    nonisolated static func musicBridgeIsCurrent(_ identity: VideoMusicBridgeIdentity) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: identity.pid), !app.isTerminated,
              app.bundleIdentifier == "com.ethan.youtubeSpotifyMediaKey", app.launchDate != nil,
              app.executableURL?.lastPathComponent == "AgentFlowBridge" else { return false }
        return true
    }

    func volumeLimitChanged() {
        if enabled, presence == .active { reconcile(limitEdited: true) }
    }

    // `spoken` (finding 9) is only for a spoken occurrence: its permit is claimed at the actual
    // player write and its player binding checked on the serial queue. — Claude Opus 5.5
    func setVolume(to volume: Int, beforeWrite: (() throws -> Void)? = nil,
                   spoken: SpotifyVolumeSession.SpokenWrite? = nil) async throws -> Int {
        try await changeVolume(.absolute(volume), beforeWrite: beforeWrite, spoken: spoken)
    }
    func adjustVolume(by delta: Int, beforeWrite: (() throws -> Void)? = nil,
                      spoken: SpotifyVolumeSession.SpokenWrite? = nil) async throws -> Int {
        try await changeVolume(.relative(delta), beforeWrite: beforeWrite, spoken: spoken)
    }
    // Extraction of existing setVolume dispatch; relative values now use the
    // same serial owner and permission result without changing automatic lowering.
    private func changeVolume(_ adjustment: VolumeAdjustment, beforeWrite: (() throws -> Void)?,
                              spoken: SpotifyVolumeSession.SpokenWrite?) async throws -> Int {
        videoMusicGate.invalidate()
        generation += 1 // Older automatic checks cannot replace this command's permission result.
        let generation = self.generation
        let session = self.session
        let preserve = enabled && presence != .inactive
        let identifier = callIdentifier
        do {
            let actual: Int = try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    do {
                        let actual: Int
                        switch adjustment {
                        case .absolute(let volume): actual = try session.setVolume(volume, preservingForCall: preserve, callIdentifier: identifier, beforeWrite: beforeWrite, spoken: spoken)
                        case .relative(let delta): actual = try session.adjustVolume(delta, preservingForCall: preserve, callIdentifier: identifier, beforeWrite: beforeWrite, spoken: spoken)
                        }
                        continuation.resume(returning: actual)
                    }
                    catch { continuation.resume(throwing: error) }
                }
            }
            if self.generation == generation { permissionRequired = false; message = "" }
            return actual
        } catch {
            let cause = (error as? SpotifyVolumeOperationFailure)?.underlying ?? error
            if self.generation == generation, case SpotifyControlError.permissionRequired = cause {
                permissionRequired = true
                message = "Allow Spotify control to set its volume."
            }
            throw error
        }
    }

    func setPreset(_ preset: SpotifyVolumePreset, beforeWrite: (() throws -> Void)? = nil,
                   spoken: SpotifyVolumeSession.SpokenWrite? = nil) async throws -> Int {
        videoMusicGate.invalidate()
        guard enabled, presence == .active else {
            throw SpotifyVolumeOperationFailure(underlying: SpotifyControlError.voiceUnavailable, beforeDispatch: true)
        }
        generation += 1
        let generation = self.generation, session = self.session, call = callIdentifier
        let microphoneMuted = self.microphoneMuted, outputSilenced = self.outputSilenced
        let limit = SpotifyVolumePolicy.limit()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                let result = Swift.Result { try session.setPreset(preset, callIdentifier: call,
                    microphoneMuted: microphoneMuted, outputSilenced: outputSilenced,
                    limit: limit, beforeWrite: beforeWrite, spoken: spoken) }
                Task { @MainActor [weak self] in
                    if let self, self.generation == generation {
                        if case .success(let volume) = result {
                            self.permissionRequired = false
                            self.message = "Spotify volume · \(volume)%"
                        }
                    }
                    continuation.resume(with: result)
                }
            }
        }
    }

    private func reconcile(limitEdited: Bool = false) {
        let limit = SpotifyVolumePolicy.limit()
        let state = enabled ? presence : .inactive
        let callIdentifier = self.callIdentifier
        let microphoneMuted = self.microphoneMuted
        let outputSilenced = self.outputSilenced
        let evidence = enabled ? self.evidence ?? "none" : "disabled"
        generation += 1
        let generation = self.generation
        let session = self.session
        queue.async { [weak self] in
            do {
                let result = try session.reconcile(state, callIdentifier: callIdentifier, microphoneMuted: microphoneMuted, outputSilenced: outputSilenced, limit: limit, limitEdited: limitEdited)
                Diagnostics.shared.record("spotify.volume.reconciled", info: [
                    "result": result.rawValue, "call": state.rawValue,
                    "microphone_volume_request": microphoneMuted.map { $0 ? "mute" : "unmute" } ?? "none",
                    "output_volume_request": outputSilenced.map { $0 ? "silence" : "audible" } ?? "none",
                    "evidence": evidence
                ])
                Task { @MainActor [weak self] in
                    guard let self, self.generation == generation else { return }
                    if [.lowered, .restored, .manualChange, .unchanged].contains(result) { self.permissionRequired = false }
                    switch result {
                    case .lowered: self.message = "Spotify volume during Voice is at most \(limit)%."
                    case .restored: self.message = "Spotify volume restored."
                    case .manualChange: self.message = "Spotify volume changed manually."
                    case .spotifyClosed: self.message = "Spotify is closed."
                    case .uncertain: self.message = "Checking chat status…"
                    case .idle, .unchanged: self.message = ""
                    }
                }
            } catch {
                Diagnostics.shared.failure("spotify.volume.failed", error)
                Task { @MainActor [weak self] in
                    guard let self, self.generation == generation else { return }
                    if case SpotifyControlError.permissionRequired = error {
                        self.permissionRequired = true
                        self.message = "Allow Spotify control to lower its volume."
                    } else { self.message = "Could not change Spotify volume." }
                }
            }
        }
    }
    func waitForPendingChanges() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    // Additive playback policy on this same queue; volume leases and automatic
    // call caps keep their existing owner and restoration behavior. — GPT-6.1 Sol
    func restoreVideoMusic(_ context: VideoMusicResumeContext, issuedAt: Int, ticket: UInt64,
                           bridge: VideoMusicBridgeIdentity) async -> SpotifyVideoMusicResume.Outcome {
        let gate = videoMusicGate, access = videoMusicAccess, bridgeCurrent = musicBridgeCurrent
        guard bridgeCurrent(bridge) else { return .stale }
        return await withCheckedContinuation { continuation in
            queue.async {
                let guardedAccess = SpotifyVideoMusicResume.Access(now: access.now, read: { before in
                    guard bridgeCurrent(bridge) else { return nil }
                    return try access.read(before)
                }, pause: { expected, before, current in
                    try access.pause(expected, before, { current() && bridgeCurrent(bridge) })
                })
                let result = SpotifyVideoMusicResume.perform(context, issuedAt: issuedAt, gate: gate, ticket: ticket,
                    access: guardedAccess)
                continuation.resume(returning: result)
            }
        }
    }

    func shutdown(preservingVolume: Bool) async {
        videoMusicGate.invalidate()
        musicObservation?.setEnabled(false); musicObservation = nil; musicObservationRequests = nil
        musicObservationEnabled = false
        generation += 1; callEpoch += 1
        if let spotifyLaunchObserver { NSWorkspace.shared.notificationCenter.removeObserver(spotifyLaunchObserver) }
        spotifyLaunchObserver = nil
        if let spotifyTerminationObserver { NSWorkspace.shared.notificationCenter.removeObserver(spotifyTerminationObserver) }
        spotifyTerminationObserver = nil
        let session = self.session
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                // A normal Quit restores promptly and leaves Codex Voice alone.
                // An updater transfers the saved lease to the replacement app.
                if !preservingVolume {
                    do { _ = try session.reconcile(.inactive, preservingManualOverride: true) }
                    catch { Diagnostics.shared.failure("spotify.restore_on_quit.failed", error) }
                }
                continuation.resume()
            }
        }
    }
}

// Read only already running, already authorised players. The Mac still decides where
// media keys go. A paused background app must never be started by a targeted command.
extension SpotifyVolumeControl {
    static func observeMusic(includeTrack: Bool) -> MusicPlayback? {
        if includeTrack {
            guard let sample = try? readMusicSource(before: Int(Date().timeIntervalSince1970 * 1000) + 400) else { return nil }
            return MusicPlayback(pid: sample.identity.pid, launch: sample.identity.launchUnixMicroseconds,
                                 playing: sample.state == .playing, track: sample.identity.trackIdentifier)
        }
        for bundle in ["com.spotify.client", "com.apple.Music"] {
            let matches = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).filter { !$0.isTerminated }
            guard matches.count == 1, let app = matches.first, let date = app.launchDate,
                  let launch = SpotifyMusicIdentity.launchMicroseconds(date.timeIntervalSince1970) else { continue }
            let target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
            guard AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kAECoreSuite), AEEventID(kAEGetData), false) == noErr,
                  let reply = try? getPlayerState(app),
                  let code = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.enumCodeValue,
                  SpotifyPlayerState(code: code) == .playing,
                  !app.isTerminated, app.launchDate == date else { continue }
            return MusicPlayback(pid: app.processIdentifier, launch: launch, playing: true, track: nil)
        }
        return nil
    }
}

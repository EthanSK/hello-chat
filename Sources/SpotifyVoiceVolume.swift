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

    private static func send(eventID: AEEventID, volume: Int? = nil, processIdentifier: pid_t? = nil,
                             property propertyCode: OSType = volumeProperty, timeout: TimeInterval = 2) throws -> NSAppleEventDescriptor {
        // Address the existing process, so a quit race cannot launch Spotify.
        guard let app = application() else { throw SpotifyControlError.unavailable }
        guard processIdentifier == nil || processIdentifier == app.processIdentifier else { throw SpotifyControlError.volumeChanged }
        let property = NSAppleEventDescriptor.record()
        property.setDescriptor(NSAppleEventDescriptor(typeCode: OSType(typeProperty)), forKeyword: AEKeyword(keyAEDesiredClass))
        property.setDescriptor(NSAppleEventDescriptor(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        property.setDescriptor(NSAppleEventDescriptor(typeCode: propertyCode), forKeyword: AEKeyword(keyAEKeyData))
        property.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: AEKeyword(keyAEContainer))
        guard let object = property.coerce(toDescriptorType: OSType(typeObjectSpecifier)) else {
            throw SpotifyControlError.invalidReply
        }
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

    init(monitor: VoiceCallMonitor, receiptURL: URL = AppPaths.support.appendingPathComponent("SpotifyVolume/restore.json"),
         access: SpotifyVolumeSession.Access? = nil) {
        self.monitor = monitor
        let receipt = SpotifyVolumeReceipt(url: receiptURL)
        session = SpotifyVolumeSession(access: access ?? .init(read: SpotifyVolumeControl.read, write: SpotifyVolumeControl.write,
            load: receipt.load, save: receipt.save))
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
        queue.async { [weak self] in
            let granted: Bool
            do { try SpotifyVolumeControl.authorize(ask: true); granted = true }
            catch { granted = false; Diagnostics.shared.failure("spotify.permission.failed", error) }
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation else { return }
                if granted { self.permissionRequired = false }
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
                Task { @MainActor [weak self] in self?.reconcile() }
            }
    }

    func volumeLimitChanged() {
        if enabled, presence == .active { reconcile(limitEdited: true) }
    }

    func setVolume(to volume: Int, beforeWrite: (() throws -> Void)? = nil) async throws -> Int {
        try await changeVolume(.absolute(volume), beforeWrite: beforeWrite)
    }
    func adjustVolume(by delta: Int, beforeWrite: (() throws -> Void)? = nil) async throws -> Int {
        try await changeVolume(.relative(delta), beforeWrite: beforeWrite)
    }
    // Extraction of existing setVolume dispatch; relative values now use the
    // same serial owner and permission result without changing automatic lowering.
    private func changeVolume(_ adjustment: VolumeAdjustment, beforeWrite: (() throws -> Void)?) async throws -> Int {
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
                        case .absolute(let volume): actual = try session.setVolume(volume, preservingForCall: preserve, callIdentifier: identifier, beforeWrite: beforeWrite)
                        case .relative(let delta): actual = try session.adjustVolume(delta, preservingForCall: preserve, callIdentifier: identifier, beforeWrite: beforeWrite)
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

    func setPreset(_ preset: SpotifyVolumePreset, beforeWrite: (() throws -> Void)? = nil) async throws -> Int {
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
                    limit: limit, beforeWrite: beforeWrite) }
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
                    case .lowered: self.message = "Spotify chat volume limit is \(limit)%."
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

    func shutdown(preservingVolume: Bool) async {
        generation += 1; callEpoch += 1
        if let spotifyLaunchObserver { NSWorkspace.shared.notificationCenter.removeObserver(spotifyLaunchObserver) }
        spotifyLaunchObserver = nil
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

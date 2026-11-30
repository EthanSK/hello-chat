// Codex Voice Clarity: an opt-in, gentle speech EQ on Codex Voice's own audio, by default only
// while Spotify is playing on the same output. The setting is a quick bypass: turning it off
// releases H Chat's audio path. Reads and native audio work stay off the main
// thread; this class only decides and shows status. — Claude Opus 5.5
import AppKit
import Combine
import SwiftUI

@MainActor final class VoiceClarity: ObservableObject {
    static let enabledKey = "voiceClarity"
    static let duringMusicKey = "voiceClarityDuringMusic"
    // Call presence is pushed by VoiceCallMonitor; this only paces the audio-route and music
    // reads while a call is live and the setting is on.
    static let readInterval: Duration = .milliseconds(1_500)

    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            defaults.set(enabled, forKey: Self.enabledKey)
            record("voice_clarity.setting", [:], ["enabled": String(enabled)])
            restartReads()
        }
    }
    @Published var duringMusicOnly: Bool {
        didSet {
            guard duringMusicOnly != oldValue else { return }
            defaults.set(duringMusicOnly, forKey: Self.duringMusicKey)
            record("voice_clarity.setting", [:], ["during_music": String(duringMusicOnly)])
            if duringMusicOnly { decide(reading: nil) }
            restartReads()
        }
    }
    @Published private(set) var status: VoiceClarityStatus = .off

    private let defaults: UserDefaults
    private let reader: VoiceClarityReader
    private let hardware: VoiceClarityHardware
    private let record: @Sendable (String, [String: Double], [String: String]) -> Void
    private let readQueue = DispatchQueue(label: "HelloChat.voice-clarity-read", qos: .utility)
    private lazy var engine = VoiceClarityEngine(hardware: hardware) { [weak self] state, revision in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.engineReported(state, revision: revision) } }
    }
    private var gate = VoiceClarityCallGate()
    private var started = false
    private var engaged: VoiceClarityRoute?
    // A report for an earlier route must not acknowledge a newer bypass or replacement.
    private var routeRevision = 0
    private var awaitingRelease = false
    private var decided: VoiceClarityStatus = .off
    private var engineState: VoiceClarityEngineState = .idle
    private var reads: Task<Void, Never>?
    private var generation = 0
    private var spotifyObserver: NSObjectProtocol?
    // The same payload-free Spotify event also invalidates pending video/music
    // policy. The recipient owns a thread-safe counter; no new polling loop. — GPT-6.1 Sol
    var onSpotifyPlaybackChange: @Sendable () -> Void = {}

    /// Production uses the defaults; checks inject every outside effect. — Claude Opus 5.5
    init(defaults: UserDefaults = .standard, reader: VoiceClarityReader = .live, hardware: VoiceClarityHardware? = nil,
         record: @escaping @Sendable (String, [String: Double], [String: String]) -> Void = { Diagnostics.shared.record($0, numbers: $1, info: $2) }) {
        self.defaults = defaults; self.reader = reader; self.record = record
        self.hardware = hardware ?? .native(record: record)
        enabled = defaults.bool(forKey: Self.enabledKey)
        duringMusicOnly = defaults.object(forKey: Self.duringMusicKey) as? Bool ?? true
    }

    /// Called once the normal app owns Voice observation, and after a failed update. CLI and
    /// headless diagnostics never call it, so they never create a tap. — Claude Opus 5.5
    func start() {
        guard !started else { refresh(); return }
        started = true
        observeSpotifyPlayback()
        refresh()
    }

    func observe(_ state: VoiceCallObservation) {
        let before = gate.verdict, previousCall = gate.callIdentifier
        gate.observe(state)
        let after = gate.verdict
        if before != after, enabled {
            record("voice_clarity.call", [:], ["verdict": "\(after)", "evidence": state.evidence ?? "none"])
        }
        if previousCall != gate.callIdentifier {
            decide(reading: nil)
            restartReads()
        } else {
            refresh()
        }
    }

    /// Begins release now; `shutdown` gives HAL a bounded wait to confirm it.
    /// — Claude Opus 5.5
    func stop() {
        started = false
        reads?.cancel(); generation += 1
        // A restart after a failed update waits for a fresh call observation.
        gate = VoiceClarityCallGate()
        if let spotifyObserver { DistributedNotificationCenter.default().removeObserver(spotifyObserver) }
        spotifyObserver = nil
        decide(reading: nil)
    }

    func shutdown() async {
        if started { stop() }
        if await engine.shutdown(revision: routeRevision) { return }
        engineState = .cleanupPending
        awaitingRelease = false
        publish()
        record("voice_clarity.engine.shutdown_unconfirmed", [:], [:])
    }

    func requestSpotifyAccess() {
        let record = self.record
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do { try SpotifyVolumeControl.authorize(ask: true) }
            catch { record("voice_clarity.spotify_permission.failed", [:], ["error": String(describing: error)]) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.restartReads() } }
        }
    }

    private func refresh() {
        guard started, enabled, gate.verdict != .none else {
            decide(reading: nil)
            return
        }
        if reads == nil { startReads() }
    }

    private func restartReads() {
        reads?.cancel(); generation += 1
        refresh()
    }

    private func startReads() {
        generation += 1
        let generation = self.generation, reader = self.reader, queue = readQueue
        reads = Task { [weak self] in
            // Keep ownership until an in-flight Apple Event returns. Playback notifications
            // can ask for a new read without building up a queue of stale work.
            // Found and fixed by GPT-6.2 Sol.
            defer {
                self?.reads = nil
                self?.refresh()
            }
            while !Task.isCancelled {
                guard let includeMusic = self?.duringMusicOnly else { return }
                let reading = await withCheckedContinuation { (continuation: CheckedContinuation<VoiceClarityReading, Never>) in
                    queue.async { continuation.resume(returning: reader.read(includeMusic)) }
                }
                guard let self, !Task.isCancelled, self.generation == generation else { return }
                self.decide(reading: reading)
                do { try await Task.sleep(for: Self.readInterval) } catch { return }
            }
        }
    }

    private func decide(reading: VoiceClarityReading?) {
        let now = Diagnostics.now, verdict = gate.verdict
        let decision = VoiceClarityPolicy.decide(enabled: started && enabled, duringMusicOnly: duringMusicOnly,
                                                 call: verdict, reading: reading, now: now)
        if decision.route != engaged {
            routeRevision += 1
            if engaged != nil {
                awaitingRelease = true
            } else if !awaitingRelease && engineState != .cleanupPending {
                engineState = .idle
            }
            engaged = decision.route
        }
        // Sent every time: the engine ignores an unchanged route and retries a failed one only
        // after its backoff.
        let deadline = reading.map { $0.readAt + VoiceClarityPolicy.maximumReadAge }
        engine.apply(decision.route, validUntil: deadline, revision: routeRevision)
        if decision.status != decided, enabled {
            record("voice_clarity.decision", [:], ["status": "\(decision.status)", "call": "\(verdict)"])
        }
        decided = decision.status
        publish()
        if verdict == .none || !started || !enabled { reads?.cancel() }
    }

    private func engineReported(_ state: VoiceClarityEngineState, revision: Int) {
        guard revision == routeRevision else { return }
        engineState = state
        awaitingRelease = false
        publish()
    }

    private func publish() {
        let next = VoiceClarityStatus.combined(decided, engine: engineState, awaitingRelease: awaitingRelease)
        if next != status { status = next }
    }

    // Spotify announces player changes; this only prompts an earlier read, and the
    // notification's contents (track details) are never used. — Claude Opus 5.5
    private func observeSpotifyPlayback() {
        guard spotifyObserver == nil else { return }
        let observedChange = onSpotifyPlaybackChange
        spotifyObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil, queue: nil) { [weak self] _ in
                observedChange()
                Task { @MainActor [weak self] in
                    guard let self, self.started, self.enabled, self.duringMusicOnly, self.reads != nil else { return }
                    self.restartReads()
                }
            }
    }
}

extension VoiceClarityReader {
    /// Production reads: the verified Codex app and the single running Spotify app. Spotify
    /// reads never prompt; Settings offers the existing Allow Spotify control step instead.
    /// — Claude Opus 5.5
    static let live = VoiceClarityReader.native(codex: {
        guard let app = VoiceBridge.currentApplication(), let path = app.bundleURL?.path else { return nil }
        return (app.processIdentifier, path)
    }, spotify: {
        guard let app = SpotifyVolumeControl.application(), let path = app.bundleURL?.path else { return nil }
        let playback: SpotifyPlaybackRead
        do {
            if let read = try SpotifyVolumeControl.readPlayback(processIdentifier: app.processIdentifier) {
                playback = .player(SpotifyPlayerState(code: read.state), volume: read.volume)
            } else { playback = .closed }
        } catch SpotifyControlError.permissionRequired { playback = .permissionRequired }
        catch SpotifyControlError.unavailable { playback = .closed }
        catch { playback = .unreadable }
        return (app.processIdentifier, path, playback)
    })
}

/// Settings near the top: the bypass toggle, the music condition and one status line.
/// — Claude Opus 5.5
struct VoiceClaritySettingsSection: View {
    @ObservedObject var clarity: VoiceClarity

    var body: some View {
        Section("Voice Clarity") {
            Toggle("Improve Codex Voice clarity", isOn: $clarity.enabled)
                .accessibilityIdentifier("voiceClarity")
            Toggle("Only during music playback", isOn: $clarity.duringMusicOnly)
                .disabled(!clarity.enabled).accessibilityIdentifier("voiceClarityDuringMusic")
            Text("Gently lifts speech frequencies during a Voice chat. Other Codex sounds can also be affected during the chat. Audio stays on this Mac and is never saved. macOS asks to allow system audio recording the first time.")
                .foregroundStyle(.secondary)
            if clarity.duringMusicOnly {
                Text("Music playback means Spotify playing on the same output as Voice. Other music apps aren't detected.")
                    .foregroundStyle(.secondary)
            }
            if let message = Self.message(clarity.status) {
                Text(message).foregroundStyle(clarity.status == .failed || clarity.status == .cleanupPending ? Color.red : Color.secondary)
                    .accessibilityIdentifier("voiceClarityStatus")
            }
            if clarity.enabled, clarity.status == .spotifyAccessNeeded {
                Button("Allow Spotify control") { clarity.requestSpotifyAccess() }
                    .accessibilityIdentifier("voiceClarityAllowSpotify")
            }
        }
    }

    static func message(_ status: VoiceClarityStatus) -> String? {
        switch status {
        case .off: nil
        case .waitingForCall: "Waiting for a Voice chat."
        case .checking, .engaging: "Checking Voice audio…"
        case .waitingForVoiceAudio: "Waiting for Voice audio."
        case .voiceAudioUnidentified: "Couldn't identify Voice audio, so it's unchanged."
        case .outputUnsupported: "This output isn't supported, so Voice audio is unchanged."
        case .waitingForMusic(.muted): "Spotify volume is 0, so Voice audio is unchanged."
        case .waitingForMusic(.otherOutput): "Spotify is playing on another output, so Voice audio is unchanged."
        case .waitingForMusic(.unreadable): "Couldn't read Spotify, so Voice audio is unchanged."
        case .waitingForMusic: "Waiting for Spotify playback."
        case .spotifyAccessNeeded: "Allow Spotify control so H Chat can see when music is playing."
        case .starting(false): "Starting…"
        case .starting(true): "Still starting. Allow H Chat in System Settings › Privacy & Security › Screen & System Audio Recording."
        case .on(let device): "On · \(device)"
        case .failed: "Couldn't start, so Voice audio is unchanged. H Chat will try again shortly."
        case .stopping: "Releasing Voice audio…"
        case .cleanupPending: "Couldn't confirm Voice audio has returned to normal. H Chat will try again."
        }
    }
}

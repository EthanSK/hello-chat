// Voice Clarity's main-actor owner with injected reads, hardware, settings storage and logging:
// defaults, the quick bypass, call and music gating, prompt timing, shutdown and every Settings
// line. Nothing here creates a tap, reads Spotify, prompts or writes real preferences or logs.
// — Claude Opus 5.5
import AppKit
import CoreAudio
import Foundation

@main enum VoiceClaritySettingsTests {
    nonisolated(unsafe) static var checks = 0
    static func check(_ value: Bool, _ name: String) { precondition(value, name); checks += 1 }

    /// Settings storage that never reaches cfprefsd.
    final class MemoryDefaults: UserDefaults {
        var values: [String: Any] = [:]
        override func object(forKey key: String) -> Any? { values[key] }
        override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
        override func set(_ value: Bool, forKey key: String) { values[key] = value }
        override func set(_ value: Any?, forKey key: String) { values[key] = value }
    }

    final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var operations: [String] = []
        private var stopFails = false
        private var nextObject: AudioObjectID = 40
        private var ownedObjects: Set<AudioObjectID> = []
        private var readAge: TimeInterval = 0
        var music: VoiceClarityMusicRead? = VoiceClarityMusicRead(playback: .player(.playing, volume: 50), outputDeviceUIDs: ["Scarlett-7"])
        var otherAudioRoute: VoiceClarityRoute?
        final class WeakRenderer { weak var value: VoiceClarityRenderer?; init(_ value: VoiceClarityRenderer) { self.value = value } }
        private var renderers: [WeakRenderer] = []
        private var currentRoute = VoiceClarityRoute(processObject: 2, processID: 200, deviceID: 7, deviceUID: "Scarlett-7", deviceName: "Scarlett 2i2",
                                      deviceTransport: "usb", sampleRate: 48_000, channels: 2, deviceInputStreams: 1)
        var route: VoiceClarityRoute { lock.lock(); defer { lock.unlock() }; return currentRoute }

        func log(_ operation: String) { lock.lock(); operations.append(operation); lock.unlock() }
        var log: [String] { lock.lock(); defer { lock.unlock() }; return operations }
        func clear() { lock.lock(); operations = []; lock.unlock() }
        func setMusic(_ value: VoiceClarityMusicRead?) { lock.lock(); music = value; lock.unlock() }
        func setStopFailure(_ value: Bool) { lock.lock(); stopFails = value; lock.unlock() }
        func setReadAge(_ value: TimeInterval) { lock.lock(); readAge = value; lock.unlock() }
        func setRoute(_ value: VoiceClarityRoute) {
            lock.lock(); defer { lock.unlock() }
            let exclusions = otherAudioRoute?.excludedProcesses
            currentRoute = value
            otherAudioRoute = value
            otherAudioRoute?.excludedProcesses = exclusions
        }

        var ownedCount: Int { lock.lock(); defer { lock.unlock() }; return ownedObjects.count }
        func allocate(_ kind: String) -> VoiceClarityObject {
            lock.lock(); defer { lock.unlock() }
            nextObject += 1; ownedObjects.insert(nextObject)
            return .init(id: nextObject, uid: "\(kind)-\(nextObject)")
        }
        func release(_ operation: String, object: VoiceClarityObject? = nil) -> VoiceClarityRelease {
            lock.lock(); defer { lock.unlock() }
            operations.append(operation)
            if operation == "stop" && stopFails { return .unconfirmed(-50) }
            if let object { precondition(ownedObjects.remove(object.id) != nil, "Release must keep the exact native owner") }
            return .released
        }

        var reader: VoiceClarityReader {
            VoiceClarityReader { includeMusic in
                self.lock.lock(); defer { self.lock.unlock() }
                self.operations.append(includeMusic ? "read with music" : "read")
                var reading = VoiceClarityReading(route: .route(self.currentRoute), music: includeMusic ? self.music : nil,
                                                 readAt: ProcessInfo.processInfo.systemUptime - self.readAge)
                reading.otherAudioRoute = includeMusic ? self.otherAudioRoute : nil
                return reading
            }
        }

        var hardware: VoiceClarityHardware {
            VoiceClarityHardware(
                now: { ProcessInfo.processInfo.systemUptime },
                createTap: { route, muted in
                    self.log(route.excludedProcesses == nil ? (muted ? "tap muted" : "tap unmuted") : "level tap unmuted")
                    self.log("tap route \(route.deviceUID)")
                    return self.allocate("tap")
                },
                validateTap: { _, _ in },
                destroyTap: { self.release("destroy tap", object: $0) },
                createAggregate: { _, _ in self.log("aggregate"); return self.allocate("aggregate") },
                validateAggregate: { _, _, _ in },
                destroyAggregate: { self.release("destroy aggregate", object: $0) },
                createIOProc: { _, renderer in
                    self.lock.lock(); self.renderers.append(WeakRenderer(renderer)); self.lock.unlock()
                    self.log("ioproc"); return { _, _, _, _, _, _, _ in noErr }
                },
                useOnlyTapInput: { _, _, _ in self.log("streams") },
                start: { _, _ in self.log("start") },
                stop: { _, _ in self.release("stop") },
                destroyIOProc: { _, _ in self.release("destroy ioproc") },
                sleep: { _ in },
                record: { _, _, _ in })
        }

        /// Synthetic input only. Weak callback references disappear after real
        /// engine cleanup; no native callback, device or microphone is involved. — GPT-6.1 Sol
        func pulse(audible: Bool) {
            lock.lock(); let active = renderers.compactMap(\.value); lock.unlock()
            for renderer in active {
                let count = 128 * renderer.channels
                let samples = UnsafeMutablePointer<Float>.allocate(capacity: count)
                samples.initialize(repeating: audible ? 0.1 : 0, count: count)
                let output = UnsafeMutablePointer<Float>.allocate(capacity: count)
                let inputs = AudioBufferList.allocate(maximumBuffers: renderer.inputBuffers)
                for index in 0..<renderer.inputBuffers {
                    inputs[index] = AudioBuffer(mNumberChannels: UInt32(renderer.channels), mDataByteSize: index == renderer.inputBuffers - 1 ? UInt32(count * 4) : 0,
                                                mData: index == renderer.inputBuffers - 1 ? samples : nil)
                }
                let outputs = AudioBufferList.allocate(maximumBuffers: 1)
                outputs[0] = AudioBuffer(mNumberChannels: UInt32(renderer.channels), mDataByteSize: UInt32(count * 4), mData: output)
                _ = renderer.render(input: inputs.unsafePointer, output: outputs.unsafeMutablePointer,
                                    capturedAt: ProcessInfo.processInfo.systemUptime)
                samples.deallocate(); output.deallocate(); free(inputs.unsafeMutablePointer); free(outputs.unsafeMutablePointer)
            }
        }
    }

    @MainActor static func main() async throws {
        messages()
        try await unavailableByDefault()
        let defaults = MemoryDefaults(suiteName: "VoiceClaritySettingsTests.inert")!
        let fake = Fake()
        let clarity = VoiceClarity(defaults: defaults, reader: fake.reader, hardware: fake.hardware, isAvailable: true, record: { _, _, _ in })
        check(!clarity.enabled && clarity.duringMusicOnly, "Off by default; music playback on by default")

        clarity.start()
        clarity.observe(VoiceCallObservation(presence: .active, callIdentifier: "call-1", verifiedCallIdentifier: "call-1"))
        try await settle()
        check(fake.log.isEmpty && clarity.status == .off, "Off: no reads and no audio work, even during a call")

        clarity.enabled = true
        check(defaults.values[VoiceClarity.enabledKey] as? Bool == true, "The setting is saved")
        try await until("Turning on in a call with music begins an unmuted check") {
            fake.log.contains("start") && clarity.status == .starting(waitingLong: false)
        }
        check(fake.log.first == "read with music", "Playback is verified before any Core Audio setup")
        check(fake.log.contains("tap unmuted") && !fake.log.contains("tap muted"), "The first engagement never mutes Voice")
        check(clarity.status == .starting(waitingLong: false), "Starting is shown")

        // A pause stops an already active route. Resuming rechecks unmuted.
        fake.clear()
        fake.setMusic(.init(playback: .player(.paused, volume: 50), outputDeviceUIDs: ["Scarlett-7"]))
        try await until("Pausing playback restores native audio", timeout: 3) {
            fake.log.contains("destroy tap") && clarity.status == .waitingForMusic(.paused)
        }
        check(clarity.status == .waitingForMusic(.paused), "Pausing shows the waiting state")
        fake.clear()
        fake.setMusic(.init(playback: .player(.playing, volume: 50), outputDeviceUIDs: ["Scarlett-7"]))
        try await until("Resuming playback checks capture again", timeout: 3) { fake.log.contains("start") }
        check(fake.log.contains("tap unmuted") && !fake.log.contains("tap muted"), "Resuming never starts muted")

        // The quick bypass.
        fake.clear()
        let began = Date()
        clarity.enabled = false
        check(clarity.status == .stopping, "Bypass waits for release confirmation")
        try await until("Turning off restores native audio") { fake.log.contains("destroy tap") && clarity.status == .off }
        check(Date().timeIntervalSince(began) < 0.5, "Bypass is prompt")
        check(fake.log.prefix(4) == ["stop", "destroy ioproc", "destroy aggregate", "destroy tap"], "Bypass stops IO first")
        check(clarity.status == .off, "Off is shown")

        // Music condition.
        fake.setMusic(VoiceClarityMusicRead(playback: .player(.paused, volume: 50), outputDeviceUIDs: ["Scarlett-7"]))
        fake.clear()
        clarity.enabled = true
        try await until("Paused music is read") { clarity.status == .waitingForMusic(.paused) }
        check(!fake.log.contains { $0.hasPrefix("tap") }, "Paused Spotify: Voice stays native")
        fake.setMusic(VoiceClarityMusicRead(playback: .permissionRequired, outputDeviceUIDs: []))
        try await until("Missing Spotify access is shown") { clarity.status == .spotifyAccessNeeded }
        clarity.duringMusicOnly = false
        check(defaults.values[VoiceClarity.duringMusicKey] as? Bool == false, "The music setting is saved")
        try await until("Without the music condition, a live call engages") { fake.log.contains("start") }
        check(fake.log.contains("read"), "Music isn't read when it isn't needed")

        // A failed stop remains visible even with the switch off or after rapid toggles.
        fake.setStopFailure(true)
        fake.clear()
        clarity.enabled = false
        check(clarity.status == .stopping, "A new bypass has not confirmed native playback")
        try await until("Settings shows the cleanup error while switched off") { clarity.status == .cleanupPending }
        clarity.enabled = true
        clarity.enabled = false
        check(clarity.status == .cleanupPending, "Rapid changes preserve the cleanup warning")
        try await until("The watchdog retries while the setting is off") { fake.log.filter { $0 == "stop" }.count > 1 }
        check(clarity.status == .cleanupPending && !fake.log.contains("start"), "No new session starts while release is uncertain")
        fake.setStopFailure(false)
        try await until("Settings shows Off only after recovery") { clarity.status == .off && fake.log.contains("destroy tap") }
        fake.clear()
        clarity.enabled = true
        try await until("The route can engage after cleanup") { fake.log.contains("start") }

        // The call ends.
        fake.clear()
        clarity.observe(VoiceCallObservation(presence: .inactive, callIdentifier: nil))
        try await until("An ended call restores native audio") { fake.log.contains("destroy tap") && clarity.status == .waitingForCall }
        check(clarity.status == .waitingForCall, "Waiting for a Voice chat is shown")
        fake.clear()
        try await settle(0.4)
        check(fake.log.isEmpty, "No reads between calls")

        // Quit gives the engine a bounded wait to confirm release.
        clarity.observe(VoiceCallObservation(presence: .active, callIdentifier: "call-2", verifiedCallIdentifier: "call-2"))
        try await until("A new call engages") { fake.log.contains("start") }
        fake.clear()
        clarity.stop()
        await clarity.shutdown()
        check(fake.log.prefix(4) == ["stop", "destroy ioproc", "destroy aggregate", "destroy tap"], "Quit restores native audio before returning")
        fake.clear()
        try await settle(0.4)
        check(fake.log.isEmpty, "Nothing runs after shutdown")

        // A saved setting waits for a fresh verified call after launch.
        let saved = MemoryDefaults(suiteName: "VoiceClaritySettingsTests.saved")!
        saved.values[VoiceClarity.enabledKey] = true
        let relaunch = Fake()
        let relaunched = VoiceClarity(defaults: saved, reader: relaunch.reader, hardware: relaunch.hardware, isAvailable: true, record: { _, _, _ in })
        relaunched.start()
        try await settle()
        check(relaunch.log.isEmpty, "A saved setting alone starts no native capture")
        relaunched.observe(VoiceCallObservation(presence: .active, callIdentifier: "call-3", verifiedCallIdentifier: "call-3"))
        try await until("A saved setting engages in a call") { relaunch.log.contains("start") }
        check(relaunch.log.contains("tap unmuted"), "The first verified call in a new launch checks unmuted")
        await relaunched.shutdown()
        try await broaderPlayback()
        print("VoiceClaritySettingsTests: \(checks) checks passed")
    }

    @MainActor static func unavailableByDefault() async throws {
        let defaults = MemoryDefaults(suiteName: "VoiceClaritySettingsTests.unavailable")!
        defaults.values[VoiceClarity.enabledKey] = true
        let fake = Fake()
        let clarity = VoiceClarity(defaults: defaults, reader: fake.reader, hardware: fake.hardware, record: { _, _, _ in })
        check(!VoiceClarity.isAvailableInThisBuild && !clarity.isAvailable, "Production availability is off")
        check(!clarity.enabled, "Unavailable: a saved true value cannot turn processing on")
        check(defaults.values[VoiceClarity.enabledKey] as? Bool == true, "Unavailable: the previous saved preference is retained")
        clarity.start()
        clarity.observe(.init(presence: .active, callIdentifier: "unavailable-call", verifiedCallIdentifier: "unavailable-call"))
        try await settle()
        check(fake.log.isEmpty && clarity.status == .off, "Unavailable: an active call starts no reads, taps, or audio work")
        clarity.enabled = true
        try await settle()
        check(!clarity.enabled && fake.log.isEmpty, "Unavailable: programmatic enable is refused")
        check(defaults.values[VoiceClarity.enabledKey] as? Bool == true, "Unavailable: refused enable does not erase the user's prior value")
        await clarity.shutdown()
        check(fake.ownedCount == 0, "Unavailable: shutdown owns no native objects")
    }

    @MainActor static func broaderPlayback() async throws {
        let defaults = MemoryDefaults(suiteName: "VoiceClaritySettingsTests.other-audio")!
        defaults.values[VoiceClarity.enabledKey] = true
        let fake = Fake()
        fake.music = .init(playback: .closed, outputDeviceUIDs: [])
        let own = VoiceClarityDiscovery.AudioProcess(object: 9, pid: 900, parent: 1, executable: "/fixture/HChat",
            arguments: nil, runningOutput: false, outputDevices: [])
        fake.otherAudioRoute = VoiceClarityDiscovery.otherAudioRoute(fake.route, observerPID: 900, processes: [own])
        let clarity = VoiceClarity(defaults: defaults, reader: fake.reader, hardware: fake.hardware, isAvailable: true, record: { _, _, _ in })
        clarity.start()
        try await settle()
        check(fake.log.isEmpty, "A saved setting alone never starts the broad audio check")
        clarity.observe(.init(presence: .active, callIdentifier: "other-audio", verifiedCallIdentifier: "other-audio"))
        try await until("A verified call starts only the unmuted level monitor") { fake.log.contains("level tap unmuted") }
        check(!fake.log.contains("tap unmuted") && !fake.log.contains("tap muted"), "No playback samples means Voice remains native")
        check(fake.ownedCount == 2, "The additional check owns its own tap and aggregate")
        try await until("Actual other-player samples permit the original Voice engine") {
            fake.pulse(audible: true)
            return fake.log.contains("tap unmuted")
        }
        try await until("Voice still requires its own unmuted sample proof before processing") {
            fake.pulse(audible: true)
            return clarity.status == .on(deviceName: fake.route.deviceName)
        }
        check(fake.ownedCount == 4, "The level monitor and Voice processing keep separate exact objects")
        fake.clear()
        try await until("Other-player silence returns Voice to its native path") {
            fake.pulse(audible: false)
            return fake.log.contains("destroy tap") && clarity.status == .waitingForMusic(.spotifyClosed)
        }
        check(!fake.log.contains("tap muted"), "Zero samples do not start another processing session")
        check(fake.ownedCount == 2, "Silence releases only the processing objects, keeping the passive check")
        // The second monitor uses exactly the existing cleanup truth while off.
        fake.setStopFailure(true); fake.clear()
        clarity.enabled = false
        try await until("Uncertain level-monitor release remains visible with the setting off") { clarity.status == .cleanupPending }
        fake.setStopFailure(false)
        try await until("Level-monitor cleanup recovers without a new call or tap") { clarity.status == .off }
        check(fake.ownedCount == 0, "A confirmed master bypass releases both native owners")
        fake.clear(); clarity.enabled = true
        try await until("Re-enabling starts a fresh level check") { fake.log.contains("level tap unmuted") && fake.ownedCount == 2 }
        try await until("Re-enabled processing still needs new samples") {
            fake.pulse(audible: true); return clarity.status == .on(deviceName: fake.route.deviceName)
        }
        fake.clear()
        let replacement = VoiceClarityRoute(processObject: 2, processID: 200, deviceID: 8, deviceUID: "Fixture-8", deviceName: "Fixture output",
            deviceTransport: "built_in", sampleRate: 48_000, channels: 2, deviceInputStreams: 1)
        fake.setRoute(replacement)
        try await until("Replacing the output releases both old owners before using new sample evidence", timeout: 3) {
            if fake.log.contains("tap route Fixture-8") { return fake.ownedCount == 2 }
            fake.pulse(audible: true); return false
        }
        check(clarity.status != .on(deviceName: replacement.deviceName), "Old-output samples never prove playback on a replacement device")
        try await until("The new output uses its own sample proof") {
            fake.pulse(audible: true); return clarity.status == .on(deviceName: replacement.deviceName)
        }
        fake.setReadAge(4)
        try await until("A stale route read releases both owners despite continuing sample callbacks", timeout: 3) {
            fake.pulse(audible: true); return clarity.status == .checking && fake.ownedCount == 0
        }
        fake.setReadAge(0); fake.clear()
        try await until("A fresh read restarts only the level check", timeout: 3) { fake.log.contains("level tap unmuted") && fake.ownedCount == 2 }
        fake.clear(); clarity.duringMusicOnly = false
        try await until("Disabling the music condition releases its monitor and uses the original unmuted Voice check", timeout: 3) {
            return fake.log.contains("read") && fake.log.contains("tap unmuted") && fake.ownedCount == 2
        }
        check(!fake.log.contains("level tap unmuted"), "The all-call mode creates no background-audio monitor")
        clarity.duringMusicOnly = true; fake.clear()
        try await until("Restoring the music condition clears the old processing proof", timeout: 3) {
            fake.log.contains("level tap unmuted") && fake.ownedCount == 2
        }
        clarity.observe(.init(presence: .active, callIdentifier: "replacement-call", verifiedCallIdentifier: "replacement-call"))
        try await settle()
        check(clarity.status != .on(deviceName: replacement.deviceName), "A replacement call cannot inherit the previous call's sample proof")
        clarity.observe(.init(presence: .unknown, callIdentifier: nil))
        try await until("Unknown call identity releases both owners") { clarity.status == .waitingForCall && fake.ownedCount == 0 }
        await clarity.shutdown()
        fake.clear(); fake.pulse(audible: true)
        try await settle()
        check(fake.log.isEmpty, "No late level callback restarts work after shutdown")
    }

    /// Every status has one short line, and no line says "whether". — Claude Opus 5.5
    static func messages() {
        let statuses: [VoiceClarityStatus] = [
            .waitingForCall, .checking, .waitingForVoiceAudio, .voiceAudioUnidentified, .outputUnsupported,
            .waitingForMusic(.spotifyClosed), .waitingForMusic(.paused), .waitingForMusic(.muted), .waitingForMusic(.otherOutput),
            .waitingForMusic(.unreadable), .waitingForMusic(.permissionRequired), .spotifyAccessNeeded, .engaging,
            .otherAudioUnconfirmed(spotifyAccessNeeded: false), .otherAudioUnconfirmed(spotifyAccessNeeded: true),
            .starting(waitingLong: false), .starting(waitingLong: true), .on(deviceName: "Scarlett 2i2"), .failed, .stopping, .cleanupPending
        ]
        check(VoiceClaritySettingsSection.message(.off) == nil, "Off shows only the toggle")
        for status in statuses {
            guard let message = VoiceClaritySettingsSection.message(status) else { check(false, "\(status) has a line"); continue }
            check(!message.lowercased().contains("whether"), "\(status) avoids 'whether'")
            check(message.count <= 120, "\(status) is short")
            check(message.hasSuffix(".") || message.hasSuffix("…") || status == .on(deviceName: "Scarlett 2i2"), "\(status) ends cleanly")
        }
        check(VoiceClaritySettingsSection.message(.on(deviceName: "Scarlett 2i2")) == "On · Scarlett 2i2", "On names the output")
        check(VoiceClaritySettingsSection.needsSpotifyAccess(.spotifyAccessNeeded)
            && VoiceClaritySettingsSection.needsSpotifyAccess(.otherAudioUnconfirmed(spotifyAccessNeeded: true)),
              "The optional Spotify permission action survives the background-audio hint")
        check(!VoiceClaritySettingsSection.needsSpotifyAccess(.otherAudioUnconfirmed(spotifyAccessNeeded: false)),
              "Other-player detection does not ask for unrelated Spotify access")
        check(VoiceClarityStatus.combined(.waitingForMusic(.spotifyClosed), engine: .idle,
            otherAudioEngine: .checking(waitingLong: true), monitoringOtherAudio: true)
            == .otherAudioUnconfirmed(spotifyAccessNeeded: false), "Background permission uncertainty is shown without claiming denied access")
        check(VoiceClarityStatus.combined(.spotifyAccessNeeded, engine: .idle,
            otherAudioEngine: .checking(waitingLong: true), monitoringOtherAudio: true)
            == .otherAudioUnconfirmed(spotifyAccessNeeded: true), "Spotify access is retained as an optional alternative")
        check(VoiceClarityStatus.combined(.waitingForMusic(.spotifyClosed), engine: .idle,
            otherAudioEngine: .failed, monitoringOtherAudio: true) == .failed, "An additional monitor setup failure is visible")
        check(VoiceClarityStatus.combined(.engaging, engine: .processing(deviceName: "Fixture"),
            otherAudioEngine: .checking(waitingLong: true), monitoringOtherAudio: true) == .on(deviceName: "Fixture"),
              "A background hint cannot hide confirmed Voice processing")
        check(VoiceClarityStatus.combined(.waitingForMusic(.spotifyClosed), engine: .cleanupPending,
            otherAudioEngine: .failed, monitoringOtherAudio: true) == .cleanupPending,
              "A secondary monitor failure never hides uncertain Voice cleanup")
    }

    @MainActor static func settle(_ seconds: Double = 0.2) async throws { try await Task.sleep(for: .milliseconds(Int(seconds * 1_000))) }

    @MainActor static func until(_ name: String, timeout: TimeInterval = 2, _ condition: () -> Bool) async throws {
        let began = Date()
        while !condition() {
            if Date().timeIntervalSince(began) > timeout { check(false, name) }
            try await Task.sleep(for: .milliseconds(10))
        }
        check(true, name)
    }
}

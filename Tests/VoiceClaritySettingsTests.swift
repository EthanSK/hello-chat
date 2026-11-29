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
        var music: VoiceClarityMusicRead? = VoiceClarityMusicRead(playback: .player(.playing, volume: 50), outputDeviceUIDs: ["Scarlett-7"])
        let route = VoiceClarityRoute(processObject: 2, processID: 200, deviceID: 7, deviceUID: "Scarlett-7", deviceName: "Scarlett 2i2",
                                      deviceTransport: "usb", sampleRate: 48_000, channels: 2, deviceInputStreams: 1)

        func log(_ operation: String) { lock.lock(); operations.append(operation); lock.unlock() }
        var log: [String] { lock.lock(); defer { lock.unlock() }; return operations }
        func clear() { lock.lock(); operations = []; lock.unlock() }
        func setMusic(_ value: VoiceClarityMusicRead?) { lock.lock(); music = value; lock.unlock() }
        func setStopFailure(_ value: Bool) { lock.lock(); stopFails = value; lock.unlock() }

        func release(_ operation: String) -> VoiceClarityRelease {
            lock.lock(); defer { lock.unlock() }
            operations.append(operation)
            return operation == "stop" && stopFails ? .unconfirmed(-50) : .released
        }

        var reader: VoiceClarityReader {
            VoiceClarityReader { includeMusic in
                self.lock.lock(); defer { self.lock.unlock() }
                self.operations.append(includeMusic ? "read with music" : "read")
                return VoiceClarityReading(route: .route(self.route), music: includeMusic ? self.music : nil,
                                           readAt: ProcessInfo.processInfo.systemUptime)
            }
        }

        var hardware: VoiceClarityHardware {
            VoiceClarityHardware(
                now: { ProcessInfo.processInfo.systemUptime },
                createTap: { _, muted in self.log(muted ? "tap muted" : "tap unmuted"); return .init(id: 41, uid: "tap-41") },
                validateTap: { _, _ in },
                destroyTap: { _ in self.release("destroy tap") },
                createAggregate: { _, _ in self.log("aggregate"); return .init(id: 42, uid: "aggregate-42") },
                validateAggregate: { _, _, _ in },
                destroyAggregate: { _ in self.release("destroy aggregate") },
                createIOProc: { _, _ in self.log("ioproc"); return { _, _, _, _, _, _, _ in noErr } },
                useOnlyTapInput: { _, _, _ in self.log("streams") },
                start: { _, _ in self.log("start") },
                stop: { _, _ in self.release("stop") },
                destroyIOProc: { _, _ in self.release("destroy ioproc") },
                sleep: { _ in },
                record: { _, _, _ in })
        }
    }

    @MainActor static func main() async throws {
        messages()
        let defaults = MemoryDefaults(suiteName: "VoiceClaritySettingsTests.inert")!
        let fake = Fake()
        let clarity = VoiceClarity(defaults: defaults, reader: fake.reader, hardware: fake.hardware, record: { _, _, _ in })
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
        let relaunched = VoiceClarity(defaults: saved, reader: relaunch.reader, hardware: relaunch.hardware, record: { _, _, _ in })
        relaunched.start()
        try await settle()
        check(relaunch.log.isEmpty, "A saved setting alone starts no native capture")
        relaunched.observe(VoiceCallObservation(presence: .active, callIdentifier: "call-3", verifiedCallIdentifier: "call-3"))
        try await until("A saved setting engages in a call") { relaunch.log.contains("start") }
        check(relaunch.log.contains("tap unmuted"), "The first verified call in a new launch checks unmuted")
        await relaunched.shutdown()
        print("VoiceClaritySettingsTests: \(checks) checks passed")
    }

    /// Every status has one short line, and no line says "whether". — Claude Opus 5.5
    static func messages() {
        let statuses: [VoiceClarityStatus] = [
            .waitingForCall, .checking, .waitingForVoiceAudio, .voiceAudioUnidentified, .outputUnsupported,
            .waitingForMusic(.spotifyClosed), .waitingForMusic(.paused), .waitingForMusic(.muted), .waitingForMusic(.otherOutput),
            .waitingForMusic(.unreadable), .waitingForMusic(.permissionRequired), .spotifyAccessNeeded, .engaging,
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

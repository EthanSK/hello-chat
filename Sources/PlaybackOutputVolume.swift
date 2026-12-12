// Resolve an explicitly configured relay's actual playback device for the existing volume
// writer. Reads CoreAudio metadata only; never starts audio, a relay or a route. — GPT-6.1 Sol
import AppKit
import CoreAudio
import Foundation

enum PlaybackOutputVolume {
    struct Relay: Equatable {
        let bundleID: String
        let process: AudioObjectID
        let pid: pid_t
        let launchedAt: Double
        let source: SystemOutputVolume.Device
        let destination: SystemOutputVolume.Device
    }
    struct Application: Equatable {
        let pid: pid_t
        let bundleID: String?
        let launchedAt: Double?
        let terminated: Bool
    }
    struct State: Equatable { let pid: pid_t; let input: UInt32; let output: UInt32 }
    struct Access {
        var applications: (String) -> [Application]
        var application: (pid_t) -> Application?
        var process: (pid_t) throws -> AudioObjectID
        var state: (AudioObjectID) throws -> State
        var devices: (AudioObjectID, AudioObjectPropertyScope) throws -> [AudioObjectID]
        var device: (AudioObjectID) throws -> SystemOutputVolume.Device
    }

    // Ethan's “Headset volume” means the EPOS receiving Scarlett's loopback, although Scarlett
    // remains the Mac default. Use only an enabled known provider and its unique active native
    // input/output route; a stopped relay leaves ordinary output volume unchanged. There is no
    // cached mode, command replay, helper launch, timer or second volume writer.
    // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    static func hardware(base: SystemOutputVolume.Hardware = .native,
                         providers: @escaping () -> Set<String>,
                         relays: @escaping (Set<String>, SystemOutputVolume.Device) throws -> [Relay] = { try nativeRelays($0, source: $1) }) -> SystemOutputVolume.Hardware {
        var result = base
        result.current = {
            let original = try base.current()
            let configured = providers()
            guard !configured.isEmpty else { return original }
            let observed: [Relay]
            do { observed = try relays(configured, original) }
            catch { throw SystemOutputVolume.Failure.relayUnavailable }
            let active = observed.filter { configured.contains($0.bundleID) && $0.source == original }
            guard try base.current() == original, providers() == configured else { throw SystemOutputVolume.Failure.outputChanged }
            guard !active.isEmpty else { return original }
            guard active.count == 1, let relay = active.first,
                  relay.source == original, relay.destination.id != original.id,
                  relay.process != kAudioObjectUnknown, relay.pid > 0,
                  relay.launchedAt.isFinite, relay.launchedAt > 0 else { throw SystemOutputVolume.Failure.relayUnavailable }
            var destination = relay.destination
            destination.relay = .init(process: relay.process, pid: relay.pid, launchedAt: relay.launchedAt,
                                      sourceID: original.id, sourceUID: original.uid, sourceName: original.name)
            return destination
        }
        return result
    }

    // Review F1: stopped/unrelated providers do not need an active-route lifetime. Filter
    // actual IO/source first, then require the complete identity only for a candidate.
    // Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    static func nativeRelays(_ providers: Set<String>, source: SystemOutputVolume.Device,
                             access: Access = nativeAccess) throws -> [Relay] {
        var result: [Relay] = []
        for bundleID in providers.sorted() {
            let applications = access.applications(bundleID)
            guard applications.count <= 16 else { throw SystemOutputVolume.Failure.relayUnavailable }
            for app in applications {
                guard !app.terminated else { continue }
                let pid = app.pid
                let process = try access.process(pid)
                guard process != kAudioObjectUnknown else { continue }
                let before = try access.state(process)
                guard before.pid == pid, before.input <= 1, before.output <= 1 else { throw SystemOutputVolume.Failure.invalidRead }
                guard before.output == 1 else { continue }
                let inputs = try access.devices(process, kAudioObjectPropertyScopeInput)
                guard inputs.contains(source.id) else { continue }
                guard inputs == [source.id], before.input == 1, app.bundleID == bundleID,
                      let launchedAt = app.launchedAt, launchedAt.isFinite, launchedAt > 0 else { throw SystemOutputVolume.Failure.relayUnavailable }
                let outputs = try access.devices(process, kAudioObjectPropertyScopeOutput)
                // Ethan's USB Headset route reports the duplex Scarlett in both lists.
                // Exclude only the proven source. Keep the full list for the second read.
                // Found and fixed by GPT-6.3 Astra.
                let destinations = outputs.filter { $0 != source.id }
                guard outputs.count <= 2, destinations.count == 1, let output = destinations.first,
                      output != kAudioObjectUnknown else { throw SystemOutputVolume.Failure.relayUnavailable }
                let actualSource = try access.device(inputs[0])
                let destination = try access.device(output)
                guard actualSource == source, destination.id == output,
                      try access.state(process) == before,
                      try access.devices(process, kAudioObjectPropertyScopeInput) == inputs,
                      try access.devices(process, kAudioObjectPropertyScopeOutput) == outputs,
                      access.application(pid) == app else { throw SystemOutputVolume.Failure.relayUnavailable }
                result.append(.init(bundleID: bundleID, process: process, pid: pid, launchedAt: launchedAt,
                                    source: source, destination: destination))
            }
        }
        return result
    }

    private static let nativeAccess = Access(
        applications: { NSRunningApplication.runningApplications(withBundleIdentifier: $0).map(application) },
        application: { NSRunningApplication(processIdentifier: $0).map(application) },
        process: process, state: state, devices: { try devices($0, scope: $1) }, device: SystemOutputVolume.Hardware.device)
    private static func application(_ app: NSRunningApplication) -> Application {
        .init(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
              launchedAt: app.launchDate?.timeIntervalSince1970, terminated: app.isTerminated)
    }
    private static func process(_ pid: pid_t) throws -> AudioObjectID {
        var process: AudioObjectID = 0, qualifier = pid
        var address = property(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &qualifier, &size, &process)
        guard status == noErr, size == MemoryLayout<AudioObjectID>.size else { throw SystemOutputVolume.Failure.read(status) }
        return process
    }
    private static func state(_ process: AudioObjectID) throws -> State {
        .init(pid: try value(process, kAudioProcessPropertyPID), input: try value(process, kAudioProcessPropertyIsRunningInput),
              output: try value(process, kAudioProcessPropertyIsRunningOutput))
    }
    private static func property(_ selector: AudioObjectPropertySelector,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> T {
        var address = property(selector), size = UInt32(MemoryLayout<T>.size)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { storage.deallocate() }
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, storage)
        guard status == noErr, size == MemoryLayout<T>.size else { throw SystemOutputVolume.Failure.read(status) }
        return storage.load(as: T.self)
    }
    private static func devices(_ process: AudioObjectID, scope: AudioObjectPropertyScope) throws -> [AudioObjectID] {
        var address = property(kAudioProcessPropertyDevices, scope: scope), size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(process, &address, 0, nil, &size)
        guard status == noErr, size <= 64 * MemoryLayout<AudioObjectID>.size,
              size % UInt32(MemoryLayout<AudioObjectID>.size) == 0 else { throw SystemOutputVolume.Failure.invalidRead }
        guard size > 0 else { return [] }
        let expected = size
        var result = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let read = AudioObjectGetPropertyData(process, &address, 0, nil, &size, &result)
        guard read == noErr, size == expected, !result.contains(kAudioObjectUnknown), Set(result).count == result.count else {
            throw SystemOutputVolume.Failure.invalidRead
        }
        return result
    }
}

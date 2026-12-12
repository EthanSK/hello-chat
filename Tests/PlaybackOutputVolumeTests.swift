// Exercise the real volume writer through inert relay metadata. No device selection,
// helper launch, audio IO or native property write is available here. — GPT-6.1 Sol
import CoreAudio
import Foundation

@main enum PlaybackOutputVolumeTests {
    static func main() throws {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message); checks += 1
        }
        final class Fixture {
            let source = SystemOutputVolume.Device(id: 10, uid: "scarlett", name: "Scarlett")
            let headset = SystemOutputVolume.Device(id: 20, uid: "epos", name: "EPOS")
            let kitchen = SystemOutputVolume.Device(id: 30, uid: "kitchen", name: "Kitchen")
            let provider = "fixture.known-relay"
            var currentID: AudioObjectID = 10
            var configured: Set<String> = ["fixture.known-relay"]
            var routes: [PlaybackOutputVolume.Relay] = []
            var levels: [AudioObjectID: Float] = [20: 0.6, 30: 0.2]
            var writes: [(AudioObjectID, Float)] = []
            var routeReads = 0
            var beforeRouteRead: ((Int) -> Void)?
            var ignoreWrite = false
            init() { routes = [route()] }
            func route(pid: pid_t = 100, birth: Double = 1, process: AudioObjectID = 90,
                       source: SystemOutputVolume.Device? = nil, destination: SystemOutputVolume.Device? = nil) -> PlaybackOutputVolume.Relay {
                .init(bundleID: provider, process: process, pid: pid, launchedAt: birth,
                      source: source ?? self.source, destination: destination ?? headset)
            }
            func base() -> SystemOutputVolume.Hardware {
                .init(current: {
                    switch self.currentID { case 10: return self.source; case 20: return self.headset; default: return self.kitchen }
                }, controls: { device in
                    self.levels[device.id].map { [.init(selector: kAudioDevicePropertyVolumeScalar, element: 0, value: $0)] } ?? []
                }, muted: { _ in true }, write: { device, _, value in
                    self.writes.append((device.id, value)); if !self.ignoreWrite { self.levels[device.id] = value }
                })
            }
            func control() -> SystemOutputVolume {
                .init(hardware: PlaybackOutputVolume.hardware(base: base(), providers: { self.configured }, relays: { _, _ in
                    self.routeReads += 1; self.beforeRouteRead?(self.routeReads); return self.routes
                }))
            }
        }
        let f = Fixture()
        let legacy = try SystemOutputVolume(hardware: f.base()).read()
        check(legacy.device == f.source && !legacy.adjustable, "Reproduce the old unsupported Scarlett target without a write")
        let current = try f.control().read()
        check(current.device.id == f.headset.id && current.percent == 60 && current.device.relay?.pid == 100, "Actual relay destination replaces only the volume target")
        let result = try f.control().set(.relative(-15), on: current.device)
        check(result.percent == 45 && result.wrote && result.muted == true, "Relative volume uses EPOS's own current level and keeps mute")
        check(f.writes.count == 1 && f.writes[0].0 == f.headset.id && f.currentID == 10, "Only EPOS volume is written; Scarlett remains selected")
        _ = try f.control().set(45, on: result.device)
        check(f.writes.count == 1, "Already requested level is a no-op")

        for ordinary in ["stopped", "disabled", "unbound", "other-source", "direct-headset", "kitchen"] {
            let x = Fixture()
            switch ordinary {
            case "stopped": x.routes = []
            case "disabled": x.configured = []
            case "unbound": x.configured = ["different-provider"]
            case "other-source": x.routes = [x.route(source: x.kitchen)]
            case "direct-headset": x.currentID = 20
            default: x.currentID = 30
            }
            let state = try x.control().read()
            check(state.device.relay == nil && state.device.id == x.currentID, "Ordinary route remains ordinary: \(ordinary)")
            if state.adjustable {
                _ = try x.control().set(35, on: state.device)
                check(x.writes.count == 1 && x.writes[0].0 == x.currentID, "Ordinary volume writer preserved: \(ordinary)")
            } else {
                do { _ = try x.control().set(35, on: state.device); preconditionFailure() }
                catch let failure as SystemOutputVolume.OperationFailure { check(failure.beforeDispatch && x.writes.isEmpty, "Unsupported source receives no substitute write") }
            }
        }
        for change in ["stop", "pid", "birth", "object", "source", "destination-uid", "default", "disabled", "ambiguous"] {
            let x = Fixture(), control = x.control()
            let expected = try control.read().device
            switch change {
            case "stop": x.routes = []
            case "pid": x.routes = [x.route(pid: 101)]
            case "birth": x.routes = [x.route(birth: 2)]
            case "object": x.routes = [x.route(process: 91)]
            case "source": x.routes = [x.route(source: x.kitchen)]
            case "destination-uid": x.routes = [x.route(destination: .init(id: 20, uid: "reconnected", name: "EPOS"))]
            case "default": x.currentID = 30
            case "disabled": x.configured = []
            default: x.routes.append(x.route(pid: 101))
            }
            do { _ = try control.set(35, on: expected); preconditionFailure() }
            catch let failure as SystemOutputVolume.OperationFailure {
                check(failure.beforeDispatch && x.writes.isEmpty, "Stale request cannot retarget: \(change)")
            }
        }
        for invalid in ["pid", "birth", "object", "loop", "ambiguous"] {
            let x = Fixture()
            switch invalid {
            case "pid": x.routes = [x.route(pid: 0)]
            case "birth": x.routes = [x.route(birth: .nan)]
            case "object": x.routes = [x.route(process: 0)]
            case "loop": x.routes = [x.route(destination: x.source)]
            default: x.routes.append(x.route(pid: 101))
            }
            do { _ = try x.control().read(); preconditionFailure() }
            catch { check(x.writes.isEmpty, "Incomplete/ambiguous route is unavailable: \(invalid)") }
        }
        let changedDuringRead = Fixture()
        changedDuringRead.beforeRouteRead = { _ in changedDuringRead.currentID = 30 }
        do { _ = try changedDuringRead.control().read(); preconditionFailure() }
        catch { check(changedDuringRead.writes.isEmpty, "Default changed during route read refuses") }

        let expiry = Fixture(), expiring = expiry.control()
        let expected = try expiring.read().device
        do { _ = try expiring.set(.absolute(35), on: expected, beforeFirstWrite: { throw CancellationError() }); preconditionFailure() }
        catch let failure as SystemOutputVolume.OperationFailure { check(failure.beforeDispatch && expiry.writes.isEmpty, "Original first-write permission is retained") }
        let ignored = Fixture(); ignored.ignoreWrite = true
        let unconfirmed = ignored.control(), ignoredDevice = try unconfirmed.read().device
        do { _ = try unconfirmed.set(35, on: ignoredDevice); preconditionFailure() }
        catch let failure as SystemOutputVolume.OperationFailure { check(!failure.beforeDispatch && ignored.writes.count == 1, "A sent but unconfirmed write is never retried or moved") }

        // F1/F2: run the actual native-reader decisions with inert OS access, not a second
        // implementation of their policy. Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        final class NativeFixture {
            let f = Fixture()
            var birth: Double? = 1
            var input: UInt32 = 1, output: UInt32 = 1
            var inputs: [AudioObjectID] = [10], outputs: [AudioObjectID] = [20]
            var object: AudioObjectID = 90
            var changedApp = false, changedState = false
            var laterOutputs: [AudioObjectID]?
            var states = 0, outputQueries = 0, lifetimeQueries = 0
            var access: PlaybackOutputVolume.Access {
                .init(applications: { _ in [.init(pid: 100, bundleID: self.f.provider, launchedAt: self.birth, terminated: false)] },
                    application: { _ in self.lifetimeQueries += 1; return .init(pid: 100, bundleID: self.f.provider,
                        launchedAt: self.changedApp ? 2 : self.birth, terminated: false) }, process: { _ in self.object },
                    state: { _ in self.states += 1; return .init(pid: 100, input: self.input,
                        output: self.changedState && self.states > 1 ? 0 : self.output) },
                    devices: { _, scope in
                        if scope == kAudioObjectPropertyScopeInput { return self.inputs }
                        self.outputQueries += 1
                        return self.outputQueries > 1 ? self.laterOutputs ?? self.outputs : self.outputs
                    }, device: { id in id == 10 ? self.f.source : self.f.headset })
            }
            func read() throws -> [PlaybackOutputVolume.Relay] {
                try PlaybackOutputVolume.nativeRelays([f.provider], source: f.source, access: access)
            }
        }
        let native = NativeFixture(), nativeRoute = try native.read()
        check(nativeRoute.count == 1 && nativeRoute.first?.source == native.f.source && nativeRoute.first?.destination == native.f.headset,
              "Actual native-reader workflow binds the scoped source and destination")
        // A duplex Scarlett can appear in both device lists alongside the actual USB headset.
        for devices: [AudioObjectID] in [[10, 20], [20, 10]] {
            let n = NativeFixture()
            n.outputs = devices
            let control = SystemOutputVolume(hardware: PlaybackOutputVolume.hardware(
                base: n.f.base(), providers: { n.f.configured }, relays: { _, _ in try n.read() }))
            let snapshot: SystemOutputVolume.Snapshot
            do { snapshot = try control.read() }
            catch {
                print("Duplex relay rejected:", error)
                exit(1)
            }
            check(snapshot.percent == 60 && snapshot.device.id == 20 && snapshot.device.relay?.sourceID == 10,
                  "Headset volume reads the sole non-source output")
            let result = try control.set(40, on: snapshot.device)
            check(result.percent == 40 && n.f.writes.count == 1 && n.f.writes[0].0 == 20,
                  "Only the USB headset gets a volume write")
            n.outputs = [10, 20, 30]
            do { _ = try control.set(70, on: snapshot.device); preconditionFailure() }
            catch let failure as SystemOutputVolume.OperationFailure {
                check(failure.beforeDispatch && n.f.writes.count == 1, "A second destination invalidates a pending write")
            }
        }
        for invalid: [AudioObjectID] in [[], [10], [10, 20, 30], [10, 20, 20], [10, 10, 20]] {
            let n = NativeFixture()
            n.outputs = invalid
            do { _ = try n.read(); preconditionFailure() }
            catch SystemOutputVolume.Failure.relayUnavailable { check(true, "Ambiguous or missing headset") }
        }
        let changed = NativeFixture()
        changed.outputs = [10, 20]
        changed.laterOutputs = [20]
        do { _ = try changed.read(); preconditionFailure() }
        catch SystemOutputVolume.Failure.relayUnavailable { check(true, "Recheck the original full output list") }
        for absent in ["stopped-without-date", "no-process", "unrelated-source"] {
            let n = NativeFixture(); n.birth = nil
            switch absent { case "stopped-without-date": n.output = 0; case "no-process": n.object = 0; default: n.inputs = [30] }
            let absentRoute = try n.read()
            check(absentRoute.isEmpty, "Irrelevant relay needs no launch proof: \(absent)")
            check(n.lifetimeQueries == 0 && n.outputQueries == 0, "Irrelevant relay never queries destination/lifetime")
        }
        for invalid in ["missing-date", "no-input", "multiple-inputs", "multiple-outputs", "new-app", "stopped-during-read"] {
            let n = NativeFixture()
            switch invalid {
            case "missing-date": n.birth = nil
            case "no-input": n.input = 0
            case "multiple-inputs": n.inputs = [10, 30]
            case "multiple-outputs": n.outputs = [20, 30]
            case "new-app": n.changedApp = true
            default: n.changedState = true
            }
            do { _ = try n.read(); preconditionFailure() }
            catch SystemOutputVolume.Failure.relayUnavailable { check(true, "Candidate native proof remains required: \(invalid)") }
        }
        let ambiguous = Fixture(); ambiguous.routes.append(ambiguous.route(pid: 101))
        do { _ = try ambiguous.control().read(); preconditionFailure() }
        catch SystemOutputVolume.Failure.relayUnavailable { check(true, "Ambiguity never invents an output-change event") }
        print("Passed \(checks) relay output-volume checks; no native write, route, microphone or audio action")
    }
}

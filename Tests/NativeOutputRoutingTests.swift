// Real routing owner with injected hardware; never selects a live output.
// Optional --native-read-only checks only the production inventory/getters. — GPT-6.1 Sol
import Foundation
@main enum NativeOutputRoutingTests {
    final class Fixture {
        let old = NativeOutputRouting.Device(id: 1, uid: "old", name: "Computer")
        let target = NativeOutputRouting.Device(id: 2, uid: "target", name: "Speaker")
        var devices: [NativeOutputRouting.Device] = []
        var state = NativeOutputRouting.Snapshot(output: .init(id: 1, uid: "old"), input: .init(id: 3, uid: "mic"), alerts: .init(id: 4, uid: "alerts"))
        var reads = 0, writes = 0, inventories = 0
        var clock = 10.0
        var onRead: ((Int) throws -> Void)?
        var onInventory: ((Int) throws -> Void)?
        var onWrite: (() throws -> Void)?
        init() { devices = [old, target] }
        var router: NativeOutputRouting {
            .init(hardware: .init(devices: { self.inventories += 1; try self.onInventory?(self.inventories); return self.devices },
                snapshot: { self.reads += 1; try self.onRead?(self.reads); return self.state },
                setOutput: { device in self.writes += 1; try self.onWrite?(); self.state = .init(output: .init(id: device.id, uid: device.uid), input: self.state.input, alerts: self.state.alerts) }),
                  now: { self.clock })
        }
    }
    static func main() throws {
        var checks = 0
        func check(_ value: Bool, _ name: String) { precondition(value, name); checks += 1 }
        let success = Fixture(), before = success.state
        check(success.router.switchTo("Speaker", dispatchBefore: 11).verified, "One fresh unique connected output")
        check(success.writes == 1 && success.state.input == before.input && success.state.alerts == before.alerts, "Only ordinary output changes")
        check(success.router.switchTo("Speaker", dispatchBefore: 11).verified && success.writes == 1, "Already-selected target is confirmed with no second write")
        for deadline in [9.0, Double.nan, Double.infinity] {
            let f = Fixture(); check(f.router.switchTo("Speaker", dispatchBefore: deadline).phase == .failedBeforeDispatch && f.writes == 0 && f.inventories == 0, "Expired/nonfinite request makes no hardware call")
        }
        let staleDuringRead = Fixture();staleDuringRead.onRead = { _ in staleDuringRead.clock = 12 }
        check(staleDuringRead.router.switchTo("Speaker", dispatchBefore: 11).phase == .failedBeforeDispatch && staleDuringRead.writes == 0, "Recheck expiry at actual write")
        let missing = Fixture();missing.devices = [missing.old]
        check(missing.router.switchTo("Speaker").phase == .failedBeforeDispatch && missing.writes == 0, "Disconnected outputs require user connection first")
        check(missing.router.switchTo("Speaker").message == SpeakerSwitchText.unavailable, "Absence is not duplicate-name evidence")
        let duplicate = Fixture();duplicate.devices.append(.init(id: 5, uid: "duplicate", name: "Speaker"))
        check(duplicate.router.switchTo("Speaker").phase == .failedBeforeDispatch && duplicate.writes == 0, "Duplicate names never pick a device")
        check(duplicate.router.switchTo("Speaker").message == SpeakerSwitchText.duplicate, "Only actual duplicate connected names get duplicate guidance")
        for takeover in 0..<4 {
            let f = Fixture()
            f.onInventory = { count in
                if count == 2 {
                    if takeover == 0 { f.devices = [f.old] }
                    if takeover == 1 { f.devices = [f.old, .init(id: 2, uid: "replacement", name: "Speaker")] }
                    if takeover == 2 { f.devices.append(.init(id: 8, uid: "new", name: "Speaker")) }
                    if takeover == 3 { f.state = .init(output: .init(id: 9, uid: "manual"), input: f.state.input, alerts: f.state.alerts) }
                }
            }
            check(f.router.switchTo("Speaker").phase == .failedBeforeDispatch && f.writes == 0, "Disconnection/replacement/duplicate/manual selection during preparation stays closed")
        }
        for changed in 0..<2 {
            let f = Fixture()
            f.onRead = { count in
                if count == 2 { f.state = .init(output: f.state.output,
                    input: changed == 0 ? .init(id: 9, uid: "new mic") : f.state.input,
                    alerts: changed == 1 ? .init(id: 9, uid: "new alerts") : f.state.alerts) }
            }
            check(f.router.switchTo("Speaker").phase == .failedBeforeDispatch && f.writes == 0, "Never overwrite new route choices during preparation")
        }
        let readFailure = Fixture();readFailure.onRead = { _ in throw NativeOutputRouting.Failure.unavailable }
        check(readFailure.router.switchTo("Speaker").phase == .failedBeforeDispatch && readFailure.writes == 0, "Missing protection snapshot prevents mutation")
        let writeFailure = Fixture();writeFailure.onWrite = { throw NativeOutputRouting.Failure.write(-1) }
        check(writeFailure.router.switchTo("Speaker").phase == .unknown && writeFailure.writes == 1, "An uncertain write is not retried")
        for changed in 0..<4 {
            let f = Fixture()
            f.onRead = { count in
                if count == 3 {
                    if changed == 0 { f.state = .init(output: f.oldIdentity, input: f.state.input, alerts: f.state.alerts) }
                    if changed == 1 { f.state = .init(output: f.state.output, input: .init(id: 9, uid: "new mic"), alerts: f.state.alerts) }
                    if changed == 2 { f.state = .init(output: f.state.output, input: f.state.input, alerts: .init(id: 9, uid: "new alerts")) }
                    if changed == 3 { throw NativeOutputRouting.Failure.unavailable }
                }
            }
            check(f.router.switchTo("Speaker").phase == .unknown && f.writes == 1, "Unconfirmed readback never restores or retries another user's choice")
        }
        let noInput = Fixture();noInput.state = .init(output: noInput.oldIdentity, input: nil, alerts: nil)
        check(noInput.router.switchTo("Speaker").verified && noInput.writes == 1, "A Mac without a default input is supported")
        let noHelper = AudioOutputHelper.resolve(environment: ["CODEX_HOME": FileManager.default.temporaryDirectory.appendingPathComponent("missing-codex-" + UUID().uuidString).path])
        let fallback = Fixture()
        check(SpeakerOutput.switchTo("Speaker", helper: noHelper, native: fallback.router).verified && fallback.writes == 1, "The actual speaker entry point supports a fresh install without a helper")
        check(SpeakerOutput.available(helper: noHelper, connected: { ["Speaker", "Computer", "Duplicate", "Duplicate"] }) == ["Computer", "Speaker"], "Fresh settings list connected unique outputs without Python or Homebrew")
        // The canonical Switch Audio Output layout in a disposable Codex home. Its settings name
        // "Speaker" as the default output, so the request is admitted and the helper runs once.
        // — Claude Opus 5.5
        let helperHome = FileManager.default.temporaryDirectory.appendingPathComponent("fake-codex-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: helperHome) }
        let helper = AudioOutputHelper.resolve(environment: ["CODEX_HOME": helperHome.path])
        try FileManager.default.createDirectory(at: helper.script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: helper.config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"devices":{"default":"Speaker"}}"#.write(to: helper.config, atomically: true, encoding: .utf8)
        try "import sys\nassert sys.argv[1:4] == ['--config', \(String(reflecting: helper.config.path)), '--'], sys.argv\nprint('{\"status\":\"error\",\"errors\":[\"fixture\"]}')\n".write(to: helper.script, atomically: true, encoding: .utf8)
        let notFallback = Fixture()
        let helperOutcome = SpeakerOutput.switchTo("Speaker", helper: helper, native: notFallback.router)
        // "fixture" is printed only when the helper received --config and the separator, so this
        // also proves the canonical script ran with its settings file. — Claude Opus 5.5
        check(helperOutcome.phase == .unknown && helperOutcome.message == "fixture" && notFallback.writes == 0,
              "The installed helper runs with its settings, and its uncertain result cannot trigger the native path")
        if CommandLine.arguments.contains("--native-read-only") {
            let hardware = NativeOutputRouting.Hardware.native
            let devices = try hardware.devices(), state = try hardware.snapshot()
            check(!devices.isEmpty && devices.contains { $0.id == state.output.id && $0.uid == state.output.uid }, "Actual native inventory contains the current output; no setter called")
            print("Native read-only inventory: \(devices.count) outputs; current output ID \(state.output.id). No live write.")
        }
        print("Native output routing: \(checks) checks passed with injected writes; no live route/volume/call action.")
    }
}
private extension NativeOutputRoutingTests.Fixture {
    var oldIdentity: NativeOutputRouting.Identity { .init(id: old.id, uid: old.uid) }
}

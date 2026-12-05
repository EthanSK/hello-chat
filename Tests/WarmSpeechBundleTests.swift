/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechBundleTests.swift.
 Moved 5 December 2026 into Tests for the canonical runtime components.
 These fixtures add no live app, microphone or installed-runtime action.
 — GPT-6.1 Sol
 ========================================
 */
// Native signing/catalogue proof against a disposable ad-hoc signed bundle,
// plus malformed/symlink candidates. No app is executed or installed. An explicit
// HCHAT_TEST_INSTALLED_BUNDLE opt-in instead reads that existing bundle only.
// Compile with the canonical catalogue and private warm bundle/lease files. — GPT-6.1 Sol
import Foundation
import Darwin

@main enum WarmSpeechBundleTests {
    static func main() throws {
        var count = 0
        func check(_ value: Bool, _ reason: String) { precondition(value, reason); count += 1 }
        func rejects(_ reason: String, _ operation: () throws -> Void) {
            do { try operation(); preconditionFailure(reason) }
            catch { count += 1 }
        }
        let root = URL(fileURLWithPath: "/private/tmp/hc-bundle-" + String(UUID().uuidString.prefix(10)) + ".noindex")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let installed: URL
        if let supplied = ProcessInfo.processInfo.environment["HCHAT_TEST_INSTALLED_BUNDLE"] {
            installed = URL(fileURLWithPath: supplied)
        } else {
            installed = root.appendingPathComponent("signed.app")
            let contents = installed.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("Helpers"), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]),
                to: contents.appendingPathComponent("MacOS/HelloChat"))
            let helper = contents.appendingPathComponent("Helpers/" + WarmSpeechProtocol.executableName)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: helper)
            let source = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HCHAT_TEST_SPEECH_CATALOG"]
                ?? FileManager.default.currentDirectoryPath + "/Resources/SpeechModels.json")
            try FileManager.default.copyItem(at: source, to: contents.appendingPathComponent("Resources/SpeechModels.json"))
            let values: [String: Any] = ["CFBundleIdentifier": "com.ethansk.HeyChat", "CFBundleExecutable": "HelloChat",
                          "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
                          "HChatSpeechProtocol": WarmSpeechProtocol.version, "HChatSpeechExecutable": WarmSpeechProtocol.executableName]
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            for path in [helper, installed] {
                let signer = Process()
                signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                signer.arguments = ["--force", "--sign", "-", "--identifier", "com.ethansk.HeyChat",
                    "--requirements", "=designated => identifier \"com.ethansk.HeyChat\"", path.path]
                signer.standardInput = FileHandle.nullDevice; signer.standardOutput = FileHandle.nullDevice
                try signer.run(); signer.waitUntilExit()
                guard signer.terminationReason == .exit, signer.terminationStatus == 0 else { throw WarmSpeechBundle.Failure.metadata }
            }
        }
        let trust = try WarmSpeechBundle.referenceRequirement(installed)
        let identity = try WarmSpeechBundle.inspect(installed, requirement: trust, identifier: "com.ethansk.HeyChat")
        check(identity.codeHash.count == 20 && identity.stillAtSameExecutable(), "signed actual executable identity")
        check(identity.build > 0 && !identity.version.isEmpty, "actual runtime bundle metadata")
        let worker = try identity.worker(requirement: trust)
        check(worker.stillAtSameExecutable() && worker.codeHash.count == 20, "nested worker has its own native identity")
        check(worker.executable.lastPathComponent == WarmSpeechProtocol.executableName, "recognisable worker executable")
        check(worker.codeHash != identity.codeHash, "main bundle and bare helper identities are distinct")
        if worker.executable.path.hasPrefix("/tmp/") {
            let native = URL(fileURLWithPath: "/private" + worker.executable.path)
            check(worker.matchesExecutable(native), "native /private/tmp and Foundation /tmp identify the same pinned file")
        }
        let selected = try identity.selection(model: "nemotron560")
        check(selected.model == "nemotron560" && selected.computePolicy == .cpuAndNeuralEngine, "same explicit model and compute policy")
        check(selected.modelFingerprint.count == 64, "pinned asset fingerprint")
        check(try identity.selection(model: "nemotron560") == selected, "deterministic catalogue fingerprint")
        check(try identity.selection(model: "parakeet160") != selected, "different selected model remains distinct")
        rejects("unknown model refused") { _ = try identity.selection(model: "arbitrary") }
        rejects("wrong owning bundle identifier refused") { _ = try WarmSpeechBundle.inspect(installed, requirement: trust, identifier: "unrelated.app") }
        rejects("unbundled directory refused") { _ = try WarmSpeechBundle.inspect(installed.appendingPathComponent("Contents"), requirement: trust, identifier: identity.identifier) }
        let linked = root.appendingPathComponent("linked.app")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: installed)
        rejects("symlink candidate refused") { _ = try WarmSpeechBundle.inspect(linked, requirement: trust, identifier: identity.identifier) }
        let fake = root.appendingPathComponent("fake.app"), contents = fake.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let info = contents.appendingPathComponent("Info.plist")
        func metadata(_ executable: String, build: String = "1") throws {
            let values = ["CFBundleIdentifier": identity.identifier, "CFBundleExecutable": executable,
                "CFBundleShortVersionString": "1.0", "CFBundleVersion": build]
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: info)
        }
        try metadata("../outside")
        rejects("escaping executable name refused") { _ = try WarmSpeechBundle.inspect(fake, requirement: trust, identifier: identity.identifier) }
        try metadata("worker", build: "1.2")
        rejects("malformed build refused") { _ = try WarmSpeechBundle.inspect(fake, requirement: trust, identifier: identity.identifier) }
        try metadata("worker")
        let fakeExecutable = contents.appendingPathComponent("MacOS/worker")
        try Data("not executable code".utf8).write(to: fakeExecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeExecutable.path)
        rejects("unsigned non-code candidate refused") { _ = try WarmSpeechBundle.inspect(fake, requirement: trust, identifier: identity.identifier) }
        try FileManager.default.removeItem(at: info)
        try FileManager.default.createSymbolicLink(at: info, withDestinationURL: installed.appendingPathComponent("Contents/Info.plist"))
        rejects("symlink metadata refused") { _ = try WarmSpeechBundle.inspect(fake, requirement: trust, identifier: identity.identifier) }
        if ProcessInfo.processInfo.environment["HCHAT_TEST_INSTALLED_BUNDLE"] == nil {
            let installedInfo = installed.appendingPathComponent("Contents/Info.plist")
            let original = try Data(contentsOf: installedInfo)
            var values = try PropertyListSerialization.propertyList(from: original, format: nil) as! [String: Any]
            values["HChatSpeechProtocol"] = WarmSpeechProtocol.version + 1
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: installedInfo)
            rejects("future helper ABI refused") { _ = try identity.worker(requirement: trust) }
            values["HChatSpeechProtocol"] = WarmSpeechProtocol.version
            values["HChatSpeechExecutable"] = "unrelated"
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: installedInfo)
            rejects("unrelated helper name refused") { _ = try identity.worker(requirement: trust) }
            try original.write(to: installedInfo)
            let helper = worker.executable, moved = helper.appendingPathExtension("aside")
            try FileManager.default.moveItem(at: helper, to: moved)
            try FileManager.default.createSymbolicLink(at: helper, withDestinationURL: moved)
            check(!worker.stillAtSameExecutable(), "worker relocation is visible")
            rejects("linked worker refused") { _ = try identity.worker(requirement: trust) }
        }
        print("Warm candidate bundle: \(count) checks passed; native signature/catalogue; zero app execution/install/audio actions")
    }
}

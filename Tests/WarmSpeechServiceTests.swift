/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechServiceTests.swift.
 Moved 5 December 2026 into Tests for the canonical runtime components.
 These fixtures add no live app, microphone or installed-runtime action.
 — GPT-6.1 Sol
 ========================================
 */
// Finite actual-process test of prepared-server adoption and lifetime EOF. Owned
// children use an inert prepared value; no model, microphone or app is opened.
// Compile alongside the private warm ownership/channel/service files. — GPT-6.1 Sol
import Foundation
import Darwin

@main enum WarmSpeechServiceTests {
    static let selection = WarmSpeechLease.Selection(model: "selected", modelFingerprint: "exact-pins", computePolicy: .cpuAndNeuralEngine)
    static func main() async throws {
        let args = CommandLine.arguments
        if args.count > 1, args[1] == "--exit-observer-fixture" {
            _ = FileHandle.standardInput.readDataToEndOfFile()
            return
        }
        if args.count > 1, args[1] == "--worker" {
            let root = URL(fileURLWithPath: args[2]), bootstrap = try WarmSpeechSocket.make()
            try WarmSpeechSocket.connect(bootstrap, path: root.appendingPathComponent("bootstrap").path)
            let own = try WarmSpeechPeer.ownRequirement()
            let peer = try WarmSpeechPeer.verified(bootstrap, requirement: own)
            let replacementHash = args[3] == "recovery-cancel" ? String(repeating: "0", count: 40)
                : peer.codeHash.map { String(format: "%02x", $0) }.joined()
            let replacementRequirement = args[3] == "recovery-cancel"
                ? try WarmSpeechPeer.codeRequirement(hash: Data(repeating: 0, count: 20)) : own
            let service = WarmSpeechService(selection: selection, bootstrap: bootstrap, root: root,
                preparationExpires: ProcessInfo.processInfo.systemUptime + (args[3] == "expire-preparing" ? 0.3 : 10),
                previousRequirement: own, replacementRequirement: replacementRequirement,
                replacementHash: replacementHash, retire: { _exit(0) })
            try await service.run(prepare: {
                if args[3].hasSuffix("preparing") {
                    try WarmSpeechService.send(.init(kind: .ready), to: bootstrap)
                    blockUntilRetired()
                }
                return 0.75
            }, serve: { fd in
                while let input = try? WarmSpeechChannel.receive(from: fd) {
                    if input == Data("hang".utf8) {
                        try WarmSpeechChannel.send(Data("blocked".utf8), to: fd)
                        blockUntilRetired()
                    }
                    try WarmSpeechChannel.send(Data("prepared-once:".utf8) + input, to: fd)
                }
            })
            return
        }
        if args.count > 1, args[1] == "--old" {
            let root = URL(fileURLWithPath: args[2]), mode = args[3], txn = UUID(uuidString: args[4])!
            let driver = try WarmSpeechSocket.make()
            defer { close(driver) }
            try WarmSpeechSocket.connect(driver, path: root.appendingPathComponent("driver").path)
            let listener = try WarmSpeechSocket.make()
            defer { close(listener) }
            try WarmSpeechSocket.bind(listener, path: root.appendingPathComponent("bootstrap").path)
            try WarmSpeechChannel.send(Data("listening".utf8), to: driver)
            let bootstrap = accept(listener, nil, nil)
            guard bootstrap >= 0 else { throw WarmSpeechService.Failure.closed }
            let workerPeer = try WarmSpeechPeer.verified(bootstrap, requirement: WarmSpeechPeer.ownRequirement())
            if mode.hasSuffix("preparing") {
                guard try WarmSpeechService.receive(from: bootstrap).kind == .ready else { throw WarmSpeechService.Failure.invalidRequest }
            } else {
                let ready = try WarmSpeechService.receive(from: bootstrap)
                guard ready.kind == .ready, ready.selection == selection, ready.share == 0.75 else { throw WarmSpeechService.Failure.invalidRequest }
                if mode != "unreserved" {
                    try WarmSpeechService.send(.init(kind: .reserve, transaction: txn, selection: selection,
                        expires: ProcessInfo.processInfo.systemUptime + (mode == "expiry" ? 0.3 : 10)), to: bootstrap)
                    guard try WarmSpeechService.receive(from: bootstrap).kind == .reserved else { throw WarmSpeechService.Failure.invalidRequest }
                }
            }
            try WarmSpeechChannel.send(Data(String(workerPeer.pid).utf8), to: driver)
            var bootstrapOpen = true
            while let request = try? WarmSpeechChannel.receive(from: driver) {
                switch String(decoding: request, as: UTF8.self) {
                case "close-bootstrap":
                    if bootstrapOpen { shutdown(bootstrap, SHUT_RDWR); close(bootstrap); bootstrapOpen = false }
                    try WarmSpeechChannel.send(Data("closed".utf8), to: driver)
                case "cancel":
                    try WarmSpeechService.send(.init(kind: .cancel), to: bootstrap)
                    try WarmSpeechChannel.send(Data("cancelled".utf8), to: driver)
                case "exit":
                    if bootstrapOpen { close(bootstrap) }
                    return
                default: throw WarmSpeechService.Failure.invalidRequest
                }
            }
            return
        }
        if args.count > 1, args[1] == "--stranger" {
            let fd = try WarmSpeechSocket.make(); defer { close(fd) }
            try WarmSpeechSocket.connect(fd, path: args[2])
            try WarmSpeechService.send(.init(kind: .rpc, transaction: UUID(uuidString: args[3]), selection: selection), to: fd)
            guard try WarmSpeechService.receive(from: fd).kind == .refused else { throw WarmSpeechService.Failure.invalidRequest }
            return
        }
        try runParent(arguments: args)
    }

    private static func runParent(arguments args: [String]) throws {
        var checked = 0
        func check(_ value: Bool, _ reason: String) { precondition(value, reason); checked += 1 }
        // Observe owned children before launch, as the production client does.
        // Immediate exit must be seen; a child waiting on our pipe must remain
        // live until EOF. No app/model/audio or wider exit budget is involved.
        // Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
        for heldOpen in [false, true] {
            let child = Process(), input = Pipe(), finished = DispatchSemaphore(value: 0)
            child.executableURL = URL(fileURLWithPath: args[0])
            child.arguments = ["--exit-observer-fixture"]
            if heldOpen { child.standardInput = input } else { child.standardInput = FileHandle.nullDevice }
            child.standardOutput = FileHandle.nullDevice
            child.terminationHandler = { _ in finished.signal() }
            try child.run()
            defer { if child.isRunning { child.terminate() }; child.waitUntilExit() }
            if heldOpen {
                check(finished.wait(timeout: .now()) == .timedOut && child.isRunning, "live child is not a retirement")
                try input.fileHandleForWriting.close()
            }
            check(finished.wait(timeout: .now() + 3) == .success, "prelaunch observer sees actual child exit")
            child.waitUntilExit()
            check(child.terminationReason == .exit && child.terminationStatus == 0, "observed child exited normally")
        }
        do {
            var pair: [Int32] = [-1, -1]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw WarmSpeechService.Failure.closed }
            defer { close(pair[0]); close(pair[1]) }
            try WarmSpeechService.send(.init(kind: .ready), to: pair[0])
            check(try WarmSpeechService.receive(from: pair[1]).version == WarmSpeechProtocol.version, "actual control protocol version roundtrip")
            try WarmSpeechService.send(.init(kind: .ready, version: WarmSpeechProtocol.version + 1), to: pair[0])
            do { _ = try WarmSpeechService.receive(from: pair[1]); preconditionFailure("future protocol accepted") }
            catch { check(true, "future control protocol refused") }
            try WarmSpeechChannel.send(Data("{\"kind\":\"ready\"}".utf8), to: pair[0])
            do { _ = try WarmSpeechService.receive(from: pair[1]); preconditionFailure("missing protocol accepted") }
            catch { check(true, "missing control protocol refused") }
        }
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HCHAT_SERVICE_FIXTURE_ROOT"]
            ?? "/private/tmp/hc-service-" + String(UUID().uuidString.prefix(10)))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        for mode in ["normal", "cancel", "expiry", "unreserved", "preparing", "cancel-preparing", "expire-preparing", "recovery-cancel"] {
            let dir = root.appendingPathComponent(mode)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let listener = try WarmSpeechSocket.make()
            defer { close(listener) }
            try WarmSpeechSocket.bind(listener, path: dir.appendingPathComponent("driver").path)
            let transaction = UUID(), old = Process()
            old.executableURL = URL(fileURLWithPath: args[0]); old.arguments = ["--old", dir.path, mode, transaction.uuidString]
            old.standardInput = FileHandle.nullDevice; old.standardOutput = FileHandle.nullDevice
            try old.run()
            defer { if old.isRunning { old.terminate() }; old.waitUntilExit() }
            let driver = accept(listener, nil, nil)
            guard driver >= 0 else { throw WarmSpeechService.Failure.closed }
            defer { close(driver) }
            let oldPeer = try WarmSpeechPeer.verified(driver, requirement: WarmSpeechPeer.ownRequirement())
            check(oldPeer.pid == old.processIdentifier, "authenticated actual creator")
            check(try WarmSpeechChannel.receive(from: driver) == Data("listening".utf8), "creator bootstrap is actually listening")
            // The harness owns both children so it can assert the worker's real
            // exit status after the old GUI process has exited. — GPT-6.1 Sol
            let worker = Process()
            worker.executableURL = URL(fileURLWithPath: args[0]); worker.arguments = ["--worker", dir.path, mode]
            worker.standardInput = FileHandle.nullDevice; worker.standardOutput = FileHandle.nullDevice
            let exited = DispatchSemaphore(value: 0)
            // Foundation owns this child from launch. A later, asynchronously
            // registered second PID watcher is not its completion authority.
            // The real exit/status/socket assertions and three-second bound
            // remain unchanged. — GPT-6.1 Sol
            worker.terminationHandler = { _ in exited.signal() }
            try worker.run()
            defer { if worker.isRunning { worker.terminate() }; worker.waitUntilExit() }
            let pidText = try WarmSpeechChannel.receive(from: driver)
            guard let workerPID = Int32(String(decoding: pidText, as: UTF8.self)), workerPID > 0 else { throw WarmSpeechService.Failure.invalidRequest }
            check(workerPID == worker.processIdentifier, "authenticated prepared worker is the owned child")
            if mode == "normal" {
                let owner = try WarmSpeechSocket.make(); defer { close(owner) }
                try WarmSpeechSocket.connect(owner, path: dir.appendingPathComponent("owner").path)
                let workerPeer = try WarmSpeechPeer.verified(owner, requirement: WarmSpeechPeer.ownRequirement())
                check(workerPeer.pid == workerPID, "actual prepared worker identity")
                check(fcntl(owner, F_GETFD) & FD_CLOEXEC != 0, "new socket is close-on-exec")
                try WarmSpeechService.send(.init(kind: .attach, transaction: UUID(), selection: selection), to: owner)
                check(try WarmSpeechService.receive(from: owner).kind == .refused, "wrong transaction refused")
                let live = try WarmSpeechSocket.make(); defer { close(live) }
                try WarmSpeechSocket.connect(live, path: dir.appendingPathComponent("owner").path)
                try WarmSpeechService.send(.init(kind: .attach, transaction: transaction, selection: selection), to: live)
                var pending = pollfd(fd: live, events: Int16(POLLIN), revents: 0)
                check(poll(&pending, 1, 0) == 0, "live old owner cannot hand off frames")
                try WarmSpeechChannel.send(Data("close-bootstrap".utf8), to: driver)
                check(try WarmSpeechChannel.receive(from: driver) == Data("closed".utf8), "old socket closed while process remains")
                pending.revents = 0
                check(poll(&pending, 1, 0) == 0 && old.isRunning, "old EOF cannot claim process exit")
                try WarmSpeechChannel.send(Data("exit".utf8), to: driver); old.waitUntilExit()
                let attached = try WarmSpeechService.receive(from: live)
                check(attached.kind == .attached && attached.share == 0.75, "new owner attaches after native exit")
                let stranger = Process()
                stranger.executableURL = URL(fileURLWithPath: args[0]); stranger.arguments = ["--stranger", dir.appendingPathComponent("frames").path, transaction.uuidString]
                stranger.standardInput = FileHandle.nullDevice; stranger.standardOutput = FileHandle.nullDevice
                try stranger.run(); stranger.waitUntilExit()
                check(stranger.terminationStatus == 0, "another signed process cannot borrow frame authority")
                let frames = try WarmSpeechSocket.make(); defer { close(frames) }
                try WarmSpeechSocket.connect(frames, path: dir.appendingPathComponent("frames").path)
                try WarmSpeechService.send(.init(kind: .rpc, transaction: transaction, selection: selection), to: frames)
                check(try WarmSpeechService.receive(from: frames).kind == .attached, "same new owner obtains the frame channel")
                try WarmSpeechChannel.send(Data("frame".utf8), to: frames)
                check(try WarmSpeechChannel.receive(from: frames) == Data("prepared-once:frame".utf8), "prepared state serves the adopted channel")
                check(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("owner").path)
                    && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("frames").path), "adopted worker retires its listening endpoints")
                try WarmSpeechChannel.send(Data("hang".utf8), to: frames)
                check(try WarmSpeechChannel.receive(from: frames) == Data("blocked".utf8), "backend is actually blocked before lifetime close")
                shutdown(live, SHUT_RDWR)
                check(exited.wait(timeout: .now() + 3) == .success, "lifetime EOF retires even a blocked backend")
            } else {
                if mode == "cancel" || mode == "cancel-preparing" {
                    try WarmSpeechChannel.send(Data("cancel".utf8), to: driver)
                    check(try WarmSpeechChannel.receive(from: driver) == Data("cancelled".utf8), "creator cancellation sent once")
                } else if mode != "expiry" && mode != "expire-preparing" {
                    try WarmSpeechChannel.send(Data("exit".utf8), to: driver); old.waitUntilExit()
                }
                if mode == "recovery-cancel" {
                    let wrong = try WarmSpeechSocket.make(); defer { close(wrong) }
                    try WarmSpeechSocket.connect(wrong, path: dir.appendingPathComponent("owner").path)
                    try WarmSpeechService.send(.init(kind: .cancel, transaction: UUID(), selection: selection), to: wrong)
                    check(try WarmSpeechService.receive(from: wrong).kind == .refused && worker.isRunning, "wrong recovery transaction cannot retire the prepared worker")
                    let cancel = try WarmSpeechSocket.make(); defer { close(cancel) }
                    try WarmSpeechSocket.connect(cancel, path: dir.appendingPathComponent("owner").path)
                    _ = try WarmSpeechPeer.verified(cancel, requirement: WarmSpeechPeer.ownRequirement())
                    try WarmSpeechService.send(.init(kind: .cancel, transaction: transaction, selection: selection), to: cancel)
                }
                let waitStarted = ProcessInfo.processInfo.systemUptime
                let retired = exited.wait(timeout: .now() + 3) == .success
                check(retired, "unclaimed/cancelled/preparing worker retires: \(mode); running=\(worker.isRunning); wait=\(ProcessInfo.processInfo.systemUptime - waitStarted)")
                if mode.hasSuffix("-preparing") { check(old.isRunning, "retiring stuck preparation preserves the old app") }
                if old.isRunning { try WarmSpeechChannel.send(Data("exit".utf8), to: driver); old.waitUntilExit() }
            }
            worker.waitUntilExit()
            check(worker.terminationReason == .exit && worker.terminationStatus == 0, "worker exits normally without a fatal error: " + mode)
            check(old.terminationStatus == 0, "creator exited normally: " + mode)
            check(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("owner").path)
                  && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("frames").path), "owned sockets removed: " + mode)
        }
        print("Warm prepared service: \(checked) checks passed; real creator/worker/adopter processes; zero model/capture/app actions")
    }

    private static func blockUntilRetired() { DispatchSemaphore(value: 0).wait() }
}

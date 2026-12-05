/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechPrototypeTests.swift.
 Moved 5 December 2026 into Tests for the canonical runtime components.
 These fixtures add no live app, microphone or installed-runtime action.
 — GPT-6.1 Sol
 ========================================
 */
// Finite no-audio executable fixture for the approved helper design. Run through
// scripts/test-warm-speech.sh; only its own children and disposable scratch are touched.
// This measures transport, not model CPU, physical capture or a live update. — GPT-6.1 Sol
import Foundation
import Darwin

@main enum WarmSpeechCoreTests {
    static func main() throws {
        if let index = CommandLine.arguments.firstIndex(of: "--socket-child") {
            let socket = try WarmSpeechSocket.make()
            defer { close(socket) }
            try WarmSpeechSocket.connect(socket, path: CommandLine.arguments[index + 1])
            _ = try WarmSpeechPeer.verified(socket, requirement: WarmSpeechPeer.ownRequirement())
            while let data = try? WarmSpeechChannel.receive(from: socket) {
                try WarmSpeechChannel.send(data, to: socket)
            }
            return
        }
        if CommandLine.arguments.last == "--echo-child" {
            while let data = try? WarmSpeechChannel.receive(from: STDIN_FILENO) {
                try WarmSpeechChannel.send(data, to: STDOUT_FILENO)
            }
            return
        }
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ description: String) {
            guard value() else { fatalError(description) }; checks += 1
        }
        let selection = WarmSpeechLease.Selection(model: "fixture-selected", modelFingerprint: "pinned", computePolicy: .cpuAndNeuralEngine)
        let other = WarmSpeechLease.Selection(model: "other", modelFingerprint: "pinned", computePolicy: .cpuAndNeuralEngine)
        let owner = WarmSpeechLease.Owner(pid: getpid(), lifetime: 42)
        let reusedPID = WarmSpeechLease.Owner(pid: getpid(), lifetime: 43)
        let reservation = WarmSpeechLease.Reservation(transaction: UUID(), expectedExecutableHash: "qualified", expires: 10)
        var lease = WarmSpeechLease(selection: selection)
        check(!lease.allowsFrames(from: owner), "warming worker has no capture/command owner")
        check(!lease.prepared(other), "model choice cannot change")
        check(lease.prepared(selection), "same selected model prepares")
        check(!lease.prepared(selection), "one preparation")
        check(!lease.reserve(reservation, at: .nan), "finite clock")
        check(lease.reserve(reservation, at: 1), "ready worker can reserve update")
        check(!lease.allowsFrames(from: owner), "reserved worker has no capture authority")
        check(!lease.attach(owner, transaction: reservation.transaction, executableHash: "qualified", selection: selection, previousOwnerExited: false, at: 2), "no two owners")
        check(!lease.attach(owner, transaction: UUID(), executableHash: "qualified", selection: selection, previousOwnerExited: true, at: 2), "transaction bound")
        check(!lease.attach(owner, transaction: reservation.transaction, executableHash: "wrong", selection: selection, previousOwnerExited: true, at: 2), "qualified executable bound")
        check(!lease.attach(owner, transaction: reservation.transaction, executableHash: "qualified", selection: other, previousOwnerExited: true, at: 2), "selected model bound")
        check(!lease.attach(owner, transaction: reservation.transaction, executableHash: "qualified", selection: selection, previousOwnerExited: true, at: 10), "expired claim refused")
        check(lease.attach(owner, transaction: reservation.transaction, executableHash: "qualified", selection: selection, previousOwnerExited: true, at: 2), "one qualified claim")
        check(lease.allowsFrames(from: owner), "attached owner allowed")
        check(!lease.allowsFrames(from: reusedPID), "PID reuse refused")
        check(!lease.attach(owner, transaction: reservation.transaction, executableHash: "qualified", selection: selection, previousOwnerExited: true, at: 2), "duplicate claim refused")
        lease.ownerExited(reusedPID); check(lease.allowsFrames(from: owner), "unrelated process cannot close owner")
        lease.ownerExited(owner); check(lease.state == .closed, "owner exit closes worker")
        var expired = WarmSpeechLease(selection: selection)
        check(expired.prepared(selection), "second fixture ready")
        check(expired.reserve(reservation, at: 1), "second fixture reserved")
        expired.expire(at: 10); check(expired.state == .closed, "orphaned reservation expires")
        expired.cancel(); check(expired.state == .closed, "cancel idempotent")
        do { try WarmSpeechChannel.send(Data(), to: -1); fatalError("empty frame") }
        catch WarmSpeechChannel.Failure.invalidSize { checks += 1 }
        do { try WarmSpeechChannel.send(Data(count: WarmSpeechChannel.maximumFrameBytes + 1), to: -1); fatalError("oversized frame") }
        catch WarmSpeechChannel.Failure.invalidSize { checks += 1 }

        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--echo-child"]
        child.standardInput = input; child.standardOutput = output; child.standardError = FileHandle.standardError
        try child.run()
        try input.fileHandleForReading.close(); try output.fileHandleForWriting.close()
        defer { try? input.fileHandleForWriting.close(); try? output.fileHandleForReading.close(); if child.isRunning { child.terminate() }; child.waitUntilExit() }
        let frames = [1, 640, 4096, 19200, 192000, WarmSpeechChannel.maximumFrameBytes]
        for size in frames {
            let payload = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
            try WarmSpeechChannel.send(payload, to: input.fileHandleForWriting.fileDescriptor)
            let received = try WarmSpeechChannel.receive(from: output.fileHandleForReading.fileDescriptor)
            check(payload == received, "native cross-process byte parity \(size)")
        }
        let pcm = Data(count: 4096), count = 3000
        var timings = [Double](); timings.reserveCapacity(count)
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<count {
            let begin = ProcessInfo.processInfo.systemUptime
            try WarmSpeechChannel.send(pcm, to: input.fileHandleForWriting.fileDescriptor)
            let received = try WarmSpeechChannel.receive(from: output.fileHandleForReading.fileDescriptor)
            check(received == pcm, "benchmark parity")
            timings.append((ProcessInfo.processInfo.systemUptime - begin) * 1000)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        timings.sort()
        try input.fileHandleForWriting.close()
        child.waitUntilExit()
        check(child.terminationStatus == 0, "EOF retires exact child")
        let root = URL(fileURLWithPath: "/private/tmp/hc-" + String(UUID().uuidString.prefix(12)), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let listener = try WarmSpeechSocket.make(), path = root.appendingPathComponent("io").path
        defer { close(listener) }
        try WarmSpeechSocket.bind(listener, path: path)
        let peer = Process()
        peer.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        peer.arguments = ["--socket-child", path]
        peer.standardInput = FileHandle.nullDevice; peer.standardOutput = FileHandle.nullDevice
        try peer.run()
        defer { if peer.isRunning { peer.terminate() }; peer.waitUntilExit() }
        let connection = accept(listener, nil, nil)
        guard connection >= 0 else { throw WarmSpeechChannel.Failure.system(errno) }
        let identity = try WarmSpeechPeer.verified(connection, requirement: WarmSpeechPeer.ownRequirement())
        check(identity.pid == peer.processIdentifier, "kernel peer PID belongs to exact child")
        check(identity.uid == geteuid(), "kernel peer user verified")
        check(identity.executable.standardizedFileURL == URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL, "kernel peer executable verified")
        do {
            _ = try WarmSpeechPeer.verified(connection, requirement: WarmSpeechPeer.codeRequirement(hash: Data(repeating: 0, count: 20)))
            fatalError("wrong signing identity accepted")
        } catch WarmSpeechPeer.Failure.untrusted { checks += 1 }
        var socketTimings = [Double](); socketTimings.reserveCapacity(count)
        let syntheticPCMBytes = Data((0..<4096).flatMap { withUnsafeBytes(of: Float($0 % 100) / 100) { Array($0) } })
        for _ in 0..<count {
            let begin = ProcessInfo.processInfo.systemUptime
            try WarmSpeechChannel.send(syntheticPCMBytes, to: connection)
            let returned = try WarmSpeechChannel.receive(from: connection)
            check(returned == syntheticPCMBytes, "synthetic float PCM parity")
            socketTimings.append((ProcessInfo.processInfo.systemUptime - begin) * 1000)
        }
        socketTimings.sort()
        shutdown(connection, SHUT_RDWR); close(connection)
        peer.waitUntilExit()
        check(peer.terminationStatus == 0, "socket EOF retires peer")
        let result: [String: Any] = ["checks": checks, "failed": 0, "transport": "native pipes and authenticated Unix socket", "frames": count,
            "payloadBytes": pcm.count, "unpacedElapsedSeconds": elapsed,
            "roundTripMedianMS": timings[count / 2], "roundTripP99MS": timings[Int(Double(count) * 0.99)],
            "socketPayloadBytes": syntheticPCMBytes.count,
            "socketRoundTripMedianMS": socketTimings[count / 2], "socketRoundTripP99MS": socketTimings[Int(Double(count) * 0.99)],
            "nativeAuditTokenAndCodeHashVerified": true,
            "actualModelMeasured": false, "microphoneCaptures": 0, "liveAppActions": 0,
            "remaining": ["authenticated cross-update attachment", "actual model efficiency", "bundle relocation", "app and installer integration"]]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), as: UTF8.self))
    }
}

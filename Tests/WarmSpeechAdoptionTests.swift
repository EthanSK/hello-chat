/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechAdoptionTests.swift.
 Moved 5 December 2026 into Tests for the canonical runtime components.
 These fixtures add no live app, microphone or installed-runtime action.
 — GPT-6.1 Sol
 ========================================
 */
// Real private Unix sockets, kernel peer identities and process-exit events.
// Only owned echo children are used; no speech model, microphone or app control.
// — GPT-6.1 Sol
import Foundation
import Darwin

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@main enum WarmSpeechAdoptionTests {
    static func main() throws {
        let peerReady = Data("peer-authenticated".utf8)
        if let index = CommandLine.arguments.firstIndex(of: "--peer") {
            let fd = try WarmSpeechSocket.make()
            defer { close(fd) }
            try WarmSpeechSocket.connect(fd, path: CommandLine.arguments[index + 1])
            _ = try WarmSpeechPeer.verified(fd, requirement: WarmSpeechPeer.ownRequirement())
            try WarmSpeechChannel.send(peerReady, to: fd)
            while let packet = try? WarmSpeechChannel.receive(from: fd) { try WarmSpeechChannel.send(packet, to: fd) }
            return
        }
        var checked = 0
        func check(_ condition: @autoclosure () -> Bool, _ reason: String) {
            precondition(condition(), reason); checked += 1
        }
        let root = URL(fileURLWithPath: "/private/tmp/hc-adopt-" + String(UUID().uuidString.prefix(12)))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let listener = try WarmSpeechSocket.make(), path = root.appendingPathComponent("io").path
        defer { close(listener) }
        try WarmSpeechSocket.bind(listener, path: path)
        var peers: [Process] = [], descriptors: [Int32] = []
        defer {
            for fd in descriptors { shutdown(fd, SHUT_RDWR); close(fd) }
            for peer in peers { if peer.isRunning { peer.terminate() }; peer.waitUntilExit() }
        }
        func peer(executable: URL? = nil) throws -> (Process, Int32, WarmSpeechPeer.Identity) {
            let child = Process()
            child.executableURL = executable ?? URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--peer", path]
            child.standardInput = FileHandle.nullDevice; child.standardOutput = FileHandle.nullDevice
            try child.run(); peers.append(child)
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { throw WarmSpeechChannel.Failure.system(errno) }
            descriptors.append(fd)
            let identity = try WarmSpeechPeer.verified(fd, requirement: WarmSpeechPeer.ownRequirement())
            check(identity.pid == child.processIdentifier && identity.processVersion != 0, "kernel process incarnation")
            // A connected child may still be authenticating this parent. Wait
            // for its explicit acknowledgement before any fixture can close
            // that socket. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            let acknowledgement = try WarmSpeechChannel.receive(from: fd)
            check(acknowledgement == peerReady, "child authenticated before parent can close its socket")
            return (child, fd, identity)
        }
        let selection = WarmSpeechLease.Selection(model: "selected", modelFingerprint: "pins", computePolicy: .cpuAndNeuralEngine)
        let wrongSelection = WarmSpeechLease.Selection(model: "other", modelFingerprint: "pins", computePolicy: .cpuAndNeuralEngine)
        let (oldProcess, oldFD, oldPeer) = try peer()
        let (newProcess, newFD, newPeer) = try peer()
        check(oldPeer.owner != newPeer.owner, "distinct kernel owners")
        let exited = DispatchSemaphore(value: 0), closed = Count(), cleanup = DispatchSemaphore(value: 0)
        let coordinator = WarmSpeechAdoption(selection: selection, previous: oldPeer,
            onPreviousExit: { exited.signal() }, onClosed: { closed.increment(); cleanup.signal() })
        check(coordinator.prepared(selection), "selected model prepared once")
        let hash = newPeer.codeHash.map { String(format: "%02x", $0) }.joined()
        let reservation = WarmSpeechLease.Reservation(transaction: UUID(), expectedExecutableHash: hash, expires: 10)
        let mismatchExited = DispatchSemaphore(value: 0)
        let mismatch = WarmSpeechAdoption(selection: selection, previous: oldPeer, onPreviousExit: { mismatchExited.signal() })
        check(mismatch.prepared(selection), "wrong-code fixture ready")
        let wrongCode = WarmSpeechLease.Reservation(transaction: UUID(), expectedExecutableHash: String(repeating: "0", count: 40), expires: 10)
        check(mismatch.reserve(wrongCode, from: oldPeer, at: 1), "old owner reserves a separate expected code")
        let expiryClosed = Count()
        let expiry = WarmSpeechAdoption(selection: selection, previous: oldPeer, onClosed: { expiryClosed.increment() })
        check(expiry.prepared(selection) && expiry.reserve(reservation, from: oldPeer, at: 1), "expiry fixture ready")
        expiry.expire(at: 10)
        check(expiryClosed.value == 1 && !expiry.allowsFrames(from: newPeer), "reserved orphan expires without a frame owner")
        check(!coordinator.reserve(reservation, from: newPeer, at: 1), "new caller cannot reserve old ownership")
        check(coordinator.reserve(reservation, from: oldPeer, at: 1), "authenticated old owner reserves")
        check(!coordinator.attach(newPeer, transaction: reservation.transaction, selection: selection, at: 2), "live old process refuses attach")
        check(!coordinator.allowsFrames(from: newPeer) && !coordinator.allowsFrames(from: oldPeer), "no frame authority before adoption")
        coordinator.disconnected(oldPeer)
        check(!coordinator.attach(newPeer, transaction: reservation.transaction, selection: selection, at: 2), "EOF is not an exit claim")
        // Only the owned peer is asked to exit by closing this fixture socket.
        shutdown(oldFD, SHUT_RDWR)
        oldProcess.waitUntilExit()
        check(oldProcess.terminationStatus == 0, "old owned child exits naturally")
        check(exited.wait(timeout: .now() + 3) == .success, "kernel exit event received")
        check(mismatchExited.wait(timeout: .now() + 3) == .success, "second observer sees exact old exit")
        check(!mismatch.attach(newPeer, transaction: wrongCode.transaction, selection: selection, at: 2), "kernel peer code must match reserved executable")
        mismatch.cancel()
        check(!coordinator.attach(newPeer, transaction: UUID(), selection: selection, at: 2), "wrong transaction refused")
        check(!coordinator.attach(newPeer, transaction: reservation.transaction, selection: wrongSelection, at: 2), "changed model refused")
        check(!coordinator.attach(newPeer, transaction: reservation.transaction, selection: selection, at: 10), "expired request refused")
        check(coordinator.attach(newPeer, transaction: reservation.transaction, selection: selection, at: 2), "exact new owner adopts after exit")
        check(coordinator.allowsFrames(from: newPeer) && !coordinator.allowsFrames(from: oldPeer), "one frame owner")
        coordinator.expirePreparation(at: 20, deadline: 10)
        check(coordinator.allowsFrames(from: newPeer) && closed.value == 0, "stale preparation expiry cannot retire the adopted owner")
        check(!coordinator.attach(newPeer, transaction: reservation.transaction, selection: selection, at: 2), "duplicate attachment refused")
        coordinator.disconnected(oldPeer)
        check(coordinator.allowsFrames(from: newPeer) && closed.value == 0, "late old EOF cannot retire new owner")
        let payload = Data("inert".utf8)
        try WarmSpeechChannel.send(payload, to: newFD)
        let echoed = try WarmSpeechChannel.receive(from: newFD)
        check(echoed == payload, "same authenticated new socket remains useful")
        shutdown(newFD, SHUT_RDWR)
        newProcess.waitUntilExit()
        coordinator.disconnected(newPeer)
        check(cleanup.wait(timeout: .now() + 3) == .success, "cleanup notification received")
        check(!coordinator.allowsFrames(from: newPeer) && closed.value == 1, "new EOF/exit cleanup exactly once")
        coordinator.cancel(); coordinator.expire(at: 20)
        check(closed.value == 1, "terminal cleanup idempotent")

        let (orphanProcess, orphanFD, orphanPeer) = try peer()
        let orphanExited = DispatchSemaphore(value: 0), orphanClosed = Count(), orphanCleanup = DispatchSemaphore(value: 0)
        let orphan = WarmSpeechAdoption(selection: selection, previous: orphanPeer,
            onPreviousExit: { orphanExited.signal() }, onClosed: { orphanClosed.increment(); orphanCleanup.signal() })
        shutdown(orphanFD, SHUT_RDWR); orphanProcess.waitUntilExit()
        check(orphanExited.wait(timeout: .now() + 3) == .success, "creator loss before reservation observed")
        check(orphanCleanup.wait(timeout: .now() + 3) == .success, "orphan cleanup notification received")
        check(orphanClosed.value == 1 && !orphan.prepared(selection), "unreserved worker closes when creator dies")

        // An updater moves the prepared executable's directory. Verify the
        // actual kernel/Security identity across that move, not a guessed path.
        let staged = root.appendingPathComponent("staged.noindex"), installed = root.appendingPathComponent("installed.noindex")
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        let executable = staged.appendingPathComponent("SpeechWorker")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: executable)
        let (movingProcess, movingFD, beforeMove) = try peer(executable: executable)
        try FileManager.default.moveItem(at: staged, to: installed)
        let afterMove = try WarmSpeechPeer.verified(movingFD, requirement: WarmSpeechPeer.ownRequirement())
        check(beforeMove.owner == afterMove.owner && beforeMove.codeHash == afterMove.codeHash, "moving code retains its kernel incarnation/signature")
        check(afterMove.executable.standardizedFileURL == installed.appendingPathComponent("SpeechWorker").standardizedFileURL,
              "Security reports the current moved executable path")
        try WarmSpeechChannel.send(payload, to: movingFD)
        let movedEcho = try WarmSpeechChannel.receive(from: movingFD)
        check(movedEcho == payload, "moved owned worker remains useful")
        shutdown(movingFD, SHUT_RDWR); movingProcess.waitUntilExit()
        check(movingProcess.terminationStatus == 0, "moved worker retires on owned EOF")
        print("Warm authenticated adoption: \(checked) checks passed; kernel exit/EOF/model/transaction/expiry/one-owner/cleanup; zero app/audio/capture actions")
    }
}

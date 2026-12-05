/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechChannel.swift.
 Moved 5 December 2026 into Sources as the sole maintained runtime owner.
 The promotion preserves the qualified helper behavior; app integration is new
 work owned by the warm-update controller, not a second implementation here.
 — GPT-6.1 Sol
 ========================================
 */
// Native, local, bounded byte transport for a prepared speech worker. No socket
// name, microphone, model, UI, dispatch action, polling loop or persistent service.
// Authentication and lifetime belong to WarmSpeechPeer/WarmSpeechService.
// The binary payload avoids encoding PCM samples into JSON. — GPT-6.1 Sol
import Foundation
import Darwin

enum WarmSpeechChannel {
    static let maximumFrameBytes = 1_048_576
    enum Failure: Error { case invalidSize, closed, system(Int32) }

    static func send(_ payload: Data, to fd: Int32) throws {
        guard !payload.isEmpty, payload.count <= maximumFrameBytes else { throw Failure.invalidSize }
        var length = UInt32(payload.count).bigEndian
        try withUnsafeBytes(of: &length) { try writeAll($0, to: fd) }
        try payload.withUnsafeBytes { try writeAll($0, to: fd) }
    }
    static func receive(from fd: Int32) throws -> Data {
        let header = try readExactly(MemoryLayout<UInt32>.size, from: fd)
        let size = header.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard size > 0, size <= maximumFrameBytes else { throw Failure.invalidSize }
        return try readExactly(size, from: fd)
    }
    private static func writeAll(_ bytes: UnsafeRawBufferPointer, to fd: Int32) throws {
        var offset = 0
        while offset < bytes.count {
            let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw count == 0 ? Failure.closed : Failure.system(errno) }
            offset += count
        }
    }
    private static func readExactly(_ size: Int, from fd: Int32) throws -> Data {
        var data = Data(count: size)
        try data.withUnsafeMutableBytes { bytes in
            var offset = 0
            while offset < size {
                let count = Darwin.read(fd, bytes.baseAddress!.advanced(by: offset), size - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw count == 0 ? Failure.closed : Failure.system(errno) }
                offset += count
            }
        }
        return data
    }
}

// One ABI for the prepared worker's metadata, control, frames and ticket. The
// build reads its generated CLI spec instead of duplicating these values. — GPT-6.1 Sol
enum WarmSpeechProtocol {
    static let version = 1
    static let executableName = "HChatSpeech"
}

// The authenticated parent sends this before model preparation. No device,
// phrase, audio, preference or executable path is accepted as worker authority.
struct WarmSpeechPreparation: Codable, Sendable {
    let version: Int
    let selection: WarmSpeechLease.Selection
    let applicationCodeHash: Data
    let expires: Double
    init(selection: WarmSpeechLease.Selection, applicationCodeHash: Data, expires: Double) {
        version = WarmSpeechProtocol.version; self.selection = selection
        self.applicationCodeHash = applicationCodeHash; self.expires = expires
    }
}

// MOVED FROM WarmSpeechRPC's IO queue/descriptor lifetime. Both control and
// model requests now compose this one cancellation-safe native connection.
// Blocking reads remain off MainActor and Swift's cooperative executor. — Codex
final class WarmSpeechConnection: @unchecked Sendable {
    private let fd: Int32
    private let queue = DispatchQueue(label: "com.ethansk.HeyChat.warm-speech-io", qos: .userInitiated)
    private let lock = NSLock()
    private var disconnected = false
    init(fd: Int32) { self.fd = fd }
    deinit { disconnect(); close(fd) }

    func perform<T>(_ operation: @escaping (Int32) throws -> T) async throws -> T {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    do {
                        lock.lock(); let ended = disconnected; lock.unlock()
                        guard !ended else { throw WarmSpeechChannel.Failure.closed }
                        continuation.resume(returning: try operation(fd))
                    } catch { disconnect(); continuation.resume(throwing: error) }
                }
            }
        } onCancel: { self.disconnect() }
    }
    func disconnect() {
        lock.lock(); defer { lock.unlock() }
        if !disconnected { disconnected = true; shutdown(fd, SHUT_RDWR) }
    }
}

// One asynchronous accept for an update's bootstrap connection. Native socket
// readiness and the owned child's exit wake it; no accept polling or UI wait.
// A nonblocking accept also makes cancellation safe at the readiness edge. — Codex
final class WarmSpeechIncoming: @unchecked Sendable {
    private let fd: Int32
    private let source: DispatchSourceRead
    private let lock = NSLock()
    private var result: Result<Int32, Error>?
    private var waiter: CheckedContinuation<Int32, Error>?
    private var completed = false
    private var waited = false
    init(fd: Int32) throws {
        self.fd = fd
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw WarmSpeechChannel.Failure.system(errno) }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue.global(qos: .userInitiated))
        source.setEventHandler { [weak self] in self?.acceptReady() }
        source.setCancelHandler { close(fd) }
        source.resume()
    }
    deinit {
        source.cancel()
        if case .success(let accepted) = result { close(accepted) }
    }
    func value() async throws -> Int32 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !waited else { lock.unlock(); continuation.resume(throwing: WarmSpeechChannel.Failure.closed); return }
                waited = true
                if let result { self.result = nil; lock.unlock(); continuation.resume(with: result) }
                else { waiter = continuation; lock.unlock() }
            }
        } onCancel: { self.cancel() }
    }
    func cancel() { complete(.failure(WarmSpeechChannel.Failure.closed)) }
    private func acceptReady() {
        let accepted = accept(fd, nil, nil)
        guard accepted >= 0 else {
            if errno != EAGAIN && errno != EINTR { complete(.failure(WarmSpeechChannel.Failure.system(errno))) }
            return
        }
        var one: Int32 = 1
        let flags = fcntl(accepted, F_GETFL)
        guard flags >= 0, fcntl(accepted, F_SETFL, flags & ~O_NONBLOCK) == 0,
              fcntl(accepted, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            let error = errno; close(accepted); complete(.failure(WarmSpeechChannel.Failure.system(error))); return
        }
        complete(.success(accepted))
    }
    private func complete(_ value: Result<Int32, Error>) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            if case .success(let fd) = value { close(fd) }
            return
        }
        completed = true
        let waiter = self.waiter; self.waiter = nil
        if waiter == nil { result = value }
        lock.unlock()
        source.cancel()
        waiter?.resume(with: value)
    }
}

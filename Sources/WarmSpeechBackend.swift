/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, WarmSpeechBackend.swift.
 Moved 5 December 2026 into Sources as the sole maintained runtime owner.
 The promotion preserves the qualified helper behavior; app integration is new
 work owned by the warm-update controller, not a second implementation here.
 — GPT-6.1 Sol
 ========================================
 */
// Forward the existing SpeechBackend over the prepared worker's
// bounded native channel. No detector, receipt store, microphone or UI lives here.
// Normal launches keep the direct backend. — GPT-6.1 Sol
import AVFoundation
import Foundation
import Darwin

actor WarmSpeechBackend: SpeechBackend {
    private let channel: WarmSpeechRPC
    private let share: Double
    private var closed = false
    init(channel: WarmSpeechRPC, share: Double) { self.channel = channel; self.share = share }

    func prepare(directory: URL) async throws -> Double {
        guard !closed else { throw SpeechWorkerWire.Failure.disconnected }
        return share
    }
    func ensureReady() throws {
        guard !closed else { throw SpeechWorkerWire.Failure.disconnected }
    }
    func consume(_ mono: AVAudioPCMBuffer) async throws -> SpeechUpdate {
        guard mono.format.channelCount == 1, mono.format.commonFormat == .pcmFormatFloat32,
              mono.frameLength > 0, let samples = mono.floatChannelData?[0] else { throw SpeechWorkerWire.Failure.invalidMessage }
        var request = SpeechWorkerWire.Request(id: 1, method: .consume)
        request.sampleRate = mono.format.sampleRate; request.frameCount = mono.frameLength
        let response = try await channel.perform(request, pcm: Data(bytes: samples, count: Int(mono.frameLength) * MemoryLayout<Float>.size))
        guard let update = response.update else { throw SpeechWorkerWire.Failure.invalidMessage }
        return try update.update()
    }
    func finish() async throws -> String {
        let response = try await channel.perform(.init(id: 1, method: .finish))
        guard let text = response.text else { throw SpeechWorkerWire.Failure.invalidMessage }
        return text
    }
    func resetForDiscontinuity() async throws {
        _ = try await channel.perform(.init(id: 1, method: .resetForDiscontinuity))
    }
    func finalizeRecognition(through time: Double) async throws {
        var request = SpeechWorkerWire.Request(id: 1, method: .finalizeRecognition); request.through = time
        _ = try await channel.perform(request)
    }
    func finalizeNotificationCommand(through time: Double) async throws -> SpeechUpdate? {
        var request = SpeechWorkerWire.Request(id: 1, method: .finalizeNotificationCommand); request.through = time
        return try await channel.perform(request).update?.update()
    }
    func setWordHints(_ phrases: [String], english: NemotronEnglish) async {
        var request = SpeechWorkerWire.Request(id: 1, method: .setWordHints); request.phrases = phrases
        request.english = english
        do { _ = try await channel.perform(request) }
        catch { closed = true; channel.disconnect() }
    }
    func close() async {
        guard !closed else { return }; closed = true
        if channel.hasLifetime {
            // An adopted model is wholly owned by its worker process. Retire
            // through the separate lifetime channel rather than wait behind a
            // possibly stalled inference actor. — GPT-6.1 Sol
            channel.disconnect()
        } else {
            _ = try? await channel.perform(.init(id: 1, method: .close))
            channel.disconnect()
        }
    }
}

// Native IO/lifetime moved to WarmSpeechConnection; this owner only serializes
// the existing model request/response sequence. — Codex
final class WarmSpeechRPC: @unchecked Sendable {
    private let connection: WarmSpeechConnection
    private let lifetime: WarmSpeechConnection?
    var hasLifetime: Bool { lifetime != nil }
    private var sequence: UInt64 = 0
    private let workerPID: Int32?
    private let metricsLock = NSLock()
    private var pendingMetrics: (UUID, Task<ResourceUsage.Worker?, Never>)?
    init(fd: Int32, lifetime: Int32? = nil) {
        workerPID = nil
        connection = WarmSpeechConnection(fd: fd); self.lifetime = lifetime.map { WarmSpeechConnection(fd: $0) }
    }
    init(attachment: WarmSpeechAttachment) {
        workerPID = attachment.worker.pid
        connection = attachment.frames; lifetime = attachment.lifetime
    }
    deinit { disconnect() }

    // Reuse the existing visible/on-demand sampling only. A disappearing SwiftUI
    // view must NOT cancel the shared inference socket. One coalesced detached
    // request finishes independently; no timer, extra capture or request backlog.
    // Found and fixed by Codex during warm-update integration. — Codex
    func resources() async -> ResourceUsage.Worker? { await metricsTask().value }
    private func metricsTask() -> Task<ResourceUsage.Worker?, Never> {
        metricsLock.lock(); defer { metricsLock.unlock() }
        if let pendingMetrics { return pendingMetrics.1 }
        let id = UUID()
        let task = Task.detached { [self] () -> ResourceUsage.Worker? in
            defer { clearMetrics(id) }
            guard let value = try? await perform(.init(id: 1, method: .metrics)).metrics,
                  workerPID.map({ value.pid == $0 }) ?? true,
                  value.cpuSeconds.isFinite, value.cpuSeconds >= 0,
                  value.footprintMB.isFinite, value.footprintMB >= -1,
                  value.neuralFootprintMB.isFinite, value.neuralFootprintMB >= -1 else { return nil }
            return .init(pid: value.pid, cpuSeconds: value.cpuSeconds, footprintMB: value.footprintMB,
                         neuralFootprintMB: value.neuralFootprintMB)
        }
        pendingMetrics = (id, task)
        return task
    }
    private func clearMetrics(_ id: UUID) {
        metricsLock.lock(); defer { metricsLock.unlock() }
        if pendingMetrics?.0 == id { pendingMetrics = nil }
    }

    func perform(_ request: SpeechWorkerWire.Request, pcm: Data = Data()) async throws -> SpeechWorkerWire.Response {
        do {
            return try await connection.perform { [self] fd in
                sequence += 1
                // Change only the sequence. Rebuilding the fields individually
                // dropped the English prompt on warmed updates. — GPT-6.3 Astra
                var actual = request
                actual.id = sequence
                try WarmSpeechChannel.send(SpeechWorkerWire.encode(actual, pcm: pcm), to: fd)
                let response = try JSONDecoder().decode(SpeechWorkerWire.Response.self, from: WarmSpeechChannel.receive(from: fd))
                guard response.version == WarmSpeechProtocol.version, response.id == sequence else { throw SpeechWorkerWire.Failure.wrongResponse }
                guard !response.failed else { throw SpeechWorkerWire.Failure.remoteFailure }
                return response
            }
        } catch { disconnect(); throw error }
    }
    func disconnect() {
        lifetime?.disconnect(); connection.disconnect()
    }
}

enum WarmSpeechServer {
    static func serve(fd: Int32, backend: any SpeechBackend) async throws {
        var sequence: UInt64 = 0
        while true {
            let packet: Data
            do { packet = try WarmSpeechChannel.receive(from: fd) }
            catch WarmSpeechChannel.Failure.closed { break }
            let (request, pcm) = try SpeechWorkerWire.decode(packet)
            guard request.id == sequence + 1 else { throw SpeechWorkerWire.Failure.wrongResponse }
            sequence = request.id
            var response = SpeechWorkerWire.Response(id: sequence)
            do {
                switch request.method {
                case .consume:
                    guard let rate = request.sampleRate, let frames = request.frameCount,
                          let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                          let destination = buffer.floatChannelData?[0] else { throw SpeechWorkerWire.Failure.invalidMessage }
                    buffer.frameLength = frames
                    try pcm.withUnsafeBytes { bytes in
                        guard let source = bytes.baseAddress else { throw SpeechWorkerWire.Failure.invalidMessage }
                        _ = memcpy(destination, source, pcm.count)
                    }
                    response.update = SpeechUpdateWire(try await backend.consume(buffer))
                case .finish: response.text = try await backend.finish()
                case .resetForDiscontinuity: try await backend.resetForDiscontinuity()
                case .finalizeRecognition:
                    guard let through = request.through else { throw SpeechWorkerWire.Failure.invalidMessage }
                    try await backend.finalizeRecognition(through: through)
                case .finalizeNotificationCommand:
                    guard let through = request.through else { throw SpeechWorkerWire.Failure.invalidMessage }
                    response.update = try await backend.finalizeNotificationCommand(through: through).map(SpeechUpdateWire.init)
                case .setWordHints:
                    guard let phrases = request.phrases else { throw SpeechWorkerWire.Failure.invalidMessage }
                    await backend.setWordHints(phrases, english: request.english ?? .defaultChoice)
                case .metrics:
                    var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
                    let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
                    response.metrics = .init(pid: getpid(), cpuSeconds: cpu, footprintMB: ResourceUsage.footprintMB(),
                        neuralFootprintMB: ResourceUsage.neuralFootprintMB())
                case .close: await backend.close()
                }
            } catch { response.failed = true }
            try WarmSpeechChannel.send(JSONEncoder().encode(response), to: fd)
            if request.method == .close || response.failed { break }
        }
        await backend.close()
    }
}

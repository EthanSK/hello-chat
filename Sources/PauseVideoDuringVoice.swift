import AVFoundation
import Foundation

// One UUID per speaking turn. A manual Play during that turn must stick,
// so frames renew the existing share and never ask for a second pause.
// Only the bridge can release its own pause, including with other holders.
// — GPT-6.3 Astra
@MainActor final class VideoSpeechTurn {
    private let bridge: NotificationReplyVideoHolding
    private var owner: UUID?
    private var renewal = 0.0
    init(_ bridge: NotificationReplyVideoHolding) { self.bridge = bridge }
    func observe(speaking: Bool, now: Double) {
        guard speaking else { finish(); return }
        if let owner {
            if now >= renewal {
                renewal = now + 5
                bridge.renew(owner)
            }
            return
        }
        let id = UUID()
        owner = id
        renewal = now + 5
        bridge.acquire(id) { [weak self] state in
            guard self?.owner == id else { return }
            Diagnostics.shared.record("voice.video.hold", info: ["state": String(describing: state)])
        }
    }
    func finish() {
        guard let id = owner else { return }
        owner = nil
        bridge.release(id) { confirmed in
            Diagnostics.shared.record("voice.video.release", info: ["confirmed": String(confirmed)])
        }
    }
}

@MainActor final class PauseVideoDuringVoice {
    static let preference = "pauseVideoDuringVoice"
    private let worker = VideoSpeechWorker()
    private lazy var turn = VideoSpeechTurn(NotificationReplyVideoHold(requireBoundPlayer: true))
    private var call: String?
    private var generation = UUID()
    var onSpeech: ((Bool) -> Void)?
    private var speaking = false {
        didSet { if oldValue != speaking { onSpeech?(speaking) } }
    }

    func follow(_ current: String?) {
        guard call != current else { return }
        if call != nil {
            turn.finish()
            speaking = false
        }
        generation = UUID()
        call = current
        worker.setActive(current != nil)
    }

    func receive(_ frame: AVAudioPCMBuffer, at time: Double, gap: Bool) {
        guard call != nil else { return }
        let token = generation
        worker.process(frame, time: time, gap: gap) { [weak self] decision in
            guard let self, self.generation == token, self.call != nil,
                  ProcessInfo.processInfo.systemUptime - time < 0.30 else { return }
            guard let decision else {
                // No inferred silence or Play from missing audio. An unrenewed
                // bridge lease expires without starting any video. — GPT-6.3 Astra
                self.speaking = false
                return
            }
            self.speaking = decision
            self.turn.observe(speaking: decision, now: time)
        }
    }
}

// Capture delivers immutable mono buffers. All Core Audio setup, comparison
// and disposal are serial, off the capture and UI threads. — GPT-6.3 Astra
private final class VideoSpeechWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "voice.video.audio", qos: .userInitiated)
    private var tap: VideoSpeechTap?
    private var mic = [Float]()
    private var band = VideoSpeechBand()
    private var detector = VideoSpeechDetector()
    private var last = 0.0
    private var rate = 0.0

    func setActive(_ active: Bool) {
        queue.async { [self] in
            tap = nil
            detector = VideoSpeechDetector()
            reset()
            guard active else { return }
            let input = VideoSpeechTap()
            if input.start() { tap = input }
            else { Diagnostics.shared.record("voice.video.reference_unavailable") }
        }
    }
    private func reset() {
        mic.removeAll(keepingCapacity: true)
        detector.discontinuity()
        band = VideoSpeechBand()
        last = 0
    }
    func process(_ buffer: AVAudioPCMBuffer, time: Double, gap: Bool, result: @escaping @MainActor (Bool?) -> Void) {
        queue.async { [self] in
            let hz = buffer.format.sampleRate
            guard let samples = buffer.floatChannelData?[0], (8000...384000).contains(hz),
                  ProcessInfo.processInfo.systemUptime - time < 0.25,
                  let reference = tap?.reference.snapshot() else {
                reset()
                Task { @MainActor in result(nil) }
                return
            }
            if gap || time - last > 0.30 || rate != hz { reset() }
            last = time
            rate = hz
            var value: Bool?
            for i in 0..<Int(buffer.frameLength) {
                guard let v = band.append(samples[i], rate: hz) else { continue }
                mic.append(v)
                if mic.count == VideoSpeechDetector.window {
                    value = detector.observe(mic, left: reference.left, right: reference.right)
                    mic.removeFirst(VideoSpeechDetector.hop)
                }
            }
            if let value { Task { @MainActor in result(value) } }
        }
    }
}

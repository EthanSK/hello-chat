/*
 **MOVED FROM — MOVE HISTORY**
 ========================================
 Original: isolated restart-availability prototype, SpeechUpdateWire.swift.
 Moved 5 December 2026 into Sources as the sole maintained runtime owner.
 The promotion preserves the qualified helper behavior; app integration is new
 work owned by the warm-update controller, not a second implementation here.
 — GPT-6.1 Sol
 ========================================
 */
// Derived wire representation of the existing SpeechUpdate, not another speech,
// command or settings store. PCM travels as bounded binary data separately; these
// fields preserve decoder clocks and boundary/once-only metadata. — GPT-6.1 Sol
import Foundation

struct SpeechUpdateWire: Codable, Equatable {
    struct Word: Codable, Equatable { let word: String; let start: Double; let end: Double }
    struct Completed: Codable, Equatable { let text: String; let lower: Int; let upper: Int }
    let text: String?
    let audioTime: Double
    let reset: Bool
    let utteranceEnded: Bool
    let wordTimings: [Word]?
    let finalizedWordCount: Int?
    let inputAudioTime: Double?
    let recognitionRevision: UInt64?
    let lostAudio: Bool
    let completedCommandUtterances: [Completed]
    let genuineFinalCount: Int?
    let continuablePause: Double?
    let continuousRollover: Bool?

    init(_ update: SpeechUpdate) {
        text = update.text; audioTime = update.audioTime; reset = update.reset
        utteranceEnded = update.utteranceEnded
        wordTimings = update.wordTimings?.map { Word(word: $0.word, start: $0.start, end: $0.end) }
        finalizedWordCount = update.finalizedWordCount; inputAudioTime = update.inputAudioTime
        recognitionRevision = update.recognitionRevision; lostAudio = update.lostAudio
        completedCommandUtterances = update.completedCommandUtterances.map {
            Completed(text: $0.text, lower: $0.wordRange.lowerBound, upper: $0.wordRange.upperBound)
        }
        genuineFinalCount = update.genuineFinalCount
        continuablePause = update.continuablePause
        continuousRollover = update.continuousRollover
    }
    func update() throws -> SpeechUpdate {
        guard audioTime.isFinite, audioTime >= 0,
              inputAudioTime.map({ $0.isFinite && $0 >= 0 }) != false,
              continuablePause.map({ $0.isFinite && $0 >= 0 && $0 <= SpeechOnset.pauseSeconds }) != false,
              genuineFinalCount.map({ (0...completedCommandUtterances.count).contains($0) }) != false,
              finalizedWordCount.map({ $0 >= 0 }) != false,
              wordTimings?.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start }) != false,
              completedCommandUtterances.allSatisfy({ $0.lower >= 0 && $0.upper >= $0.lower }) else { throw SpeechWorkerWire.Failure.invalidMessage }
        return SpeechUpdate(text: text, audioTime: audioTime, reset: reset, utteranceEnded: utteranceEnded,
            wordTimings: wordTimings?.map { (word: $0.word, start: $0.start, end: $0.end) },
            finalizedWordCount: finalizedWordCount, inputAudioTime: inputAudioTime, recognitionRevision: recognitionRevision,
            lostAudio: lostAudio, completedCommandUtterances: completedCommandUtterances.map {
                CustomCommandUtterance($0.text, wordRange: $0.lower..<$0.upper)
            }, genuineFinalCount: genuineFinalCount, continuablePause: continuablePause, continuousRollover: continuousRollover ?? false)
    }
}

enum SpeechWorkerWire {
    enum Failure: Error { case invalidMessage, disconnected, wrongResponse, remoteFailure }
    enum Method: String, Codable {
        case consume, finish, resetForDiscontinuity, finalizeRecognition, finalizeNotificationCommand
        case setWordHints, metrics, close
    }
    struct Request: Codable {
        let version: Int
        var id: UInt64
        let method: Method
        var sampleRate: Double?
        var frameCount: UInt32?
        var through: Double?
        var phrases: [String]?
        var english: NemotronEnglish?

        init(id: UInt64, method: Method) { version = WarmSpeechProtocol.version; self.id = id; self.method = method }
        func validate(pcmBytes: Int) throws {
            guard version == WarmSpeechProtocol.version, id > 0, method == .setWordHints || english == nil else { throw Failure.invalidMessage }
            switch method {
            case .consume:
                guard let sampleRate, sampleRate.isFinite, (8_000...192_000).contains(sampleRate),
                      let frameCount, frameCount > 0, frameCount <= UInt32(WarmSpeechChannel.maximumFrameBytes / 4),
                      pcmBytes == Int(frameCount) * 4, through == nil, phrases == nil else { throw Failure.invalidMessage }
            case .finalizeRecognition, .finalizeNotificationCommand:
                guard let through, through.isFinite, through >= 0, sampleRate == nil, frameCount == nil,
                      phrases == nil, pcmBytes == 0 else { throw Failure.invalidMessage }
            case .setWordHints:
                guard let phrases, phrases.count <= 4096, phrases.allSatisfy({ $0.utf8.count <= 4096 }),
                      sampleRate == nil, frameCount == nil, through == nil, pcmBytes == 0 else { throw Failure.invalidMessage }
            case .finish, .resetForDiscontinuity, .metrics, .close:
                guard pcmBytes == 0, sampleRate == nil, frameCount == nil, through == nil, phrases == nil else { throw Failure.invalidMessage }
            }
        }
    }
    struct Metrics: Codable {
        let pid: Int32
        let cpuSeconds: Double
        let footprintMB: Double
        let neuralFootprintMB: Double
    }
    struct Response: Codable {
        let version: Int
        let id: UInt64
        var update: SpeechUpdateWire?
        var text: String?
        var metrics: Metrics?
        var failed = false
        init(id: UInt64) { version = WarmSpeechProtocol.version; self.id = id }
    }
    static func encode(_ request: Request, pcm: Data = Data()) throws -> Data {
        try request.validate(pcmBytes: pcm.count)
        let header = try JSONEncoder().encode(request)
        var length = UInt32(header.count).bigEndian
        var packet = withUnsafeBytes(of: &length) { Data($0) }
        packet.append(header); packet.append(pcm)
        guard packet.count <= WarmSpeechChannel.maximumFrameBytes else { throw Failure.invalidMessage }
        return packet
    }
    static func decode(_ packet: Data) throws -> (Request, Data) {
        guard packet.count >= 4, packet.count <= WarmSpeechChannel.maximumFrameBytes else { throw Failure.invalidMessage }
        let count = packet.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard count > 0, count <= packet.count - 4 else { throw Failure.invalidMessage }
        let request = try JSONDecoder().decode(Request.self, from: packet.subdata(in: 4..<(4 + count)))
        let pcm = packet.subdata(in: (4 + count)..<packet.count)
        try request.validate(pcmBytes: pcm.count)
        return (request, pcm)
    }
}

import Foundation

// Loading is expensive. A cancelled start must finish releasing its worker
// before a newer start loads another copy of the same models.
actor SpeechPreparationGate {
    static let shared = SpeechPreparationGate()
    private var occupied = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func withPermit<T>(_ operation: () async throws -> T) async throws -> T {
        if occupied { await withCheckedContinuation { waiting.append($0) } }
        else { occupied = true }
        defer {
            if waiting.isEmpty { occupied = false }
            else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        return try await operation()
    }
}

struct SpeechRollover {
    static let pauseSeconds = 0.8
    private var seconds = 0.0
    // Read-only for the between-words boundary report (NeuralSpeech.consume). — Claude Opus 5.5
    private(set) var quietSeconds = 0.0
    var shouldReset: Bool { seconds >= 120 || (seconds >= 45 && quietSeconds >= Self.pauseSeconds) }
    mutating func consumed(seconds duration: Double, quiet: Bool) {
        seconds += duration
        quietSeconds = quiet ? quietSeconds + duration : 0
    }
}

struct SpeechOnset {
    static let pauseSeconds = 2.0
    private(set) var quietSeconds = 0.0
    var reachedPause: Bool { quietSeconds >= Self.pauseSeconds }
    mutating func consumed(seconds: Double, quiet: Bool) -> Bool {
        let beginsAfterPause = !quiet && reachedPause
        quietSeconds = quiet ? quietSeconds + seconds : 0
        return beginsAfterPause
    }
}

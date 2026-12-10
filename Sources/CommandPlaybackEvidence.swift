import Foundation

// Data for one read of a complete command's current words. No action, timer, player state
// poller or second recognition pipeline. A different capture/configuration invalidates it.
// Ethan's playback exception uses real playback, not Bridge connection health. — GPT-6.1 Sol
struct CommandTimingCandidate: Equatable {
    var key: String
    var range: Range<Int>
}

struct CommandPlaybackEvidence {
    struct Scope: Equatable { let capture: UUID; let group: UUID; let settings: UInt64 }
    struct Identity: Hashable {
        let owner: String
        let range: Range<Int>
        let words: [String]
        let clock: [Double]
    }
    struct Request { let id: UUID; let identity: Identity; let scope: Scope }
    private struct Entry { let request: Request; let deadline: Int; var playing: Bool? }
    private var scope: Scope?
    private var entries: [Entry] = []

    static func identity(_ candidate: CommandTimingCandidate, words: [String], clock: SpeechOccurrenceTimings) -> Identity? {
        let range = candidate.range
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= words.count else { return nil }
        let measured = clock.hasMeasuredWords(in: range)
        return Identity(owner: candidate.key, range: range, words: Array(words[range]),
            clock: measured ? clock.spans[range].flatMap { [$0.start, $0.end] } : [])
    }
    mutating func observe(_ candidates: [CommandTimingCandidate], scope: Scope, words: [String],
                          clock: SpeechOccurrenceTimings, now: Int) -> [Request] {
        if self.scope != scope { self.scope = scope; entries.removeAll() }
        // The recognition context trims old measured audio. Retire only evidence entirely
        // before that physical window, so a long capture can admit later candidates without
        // re-reading an unchanged occurrence or reanchoring its deadline. — GPT-6.1 Sol
        if clock.hasMeasuredWords(in: 0..<1), let first = clock.spans.first?.start {
            entries.removeAll { $0.request.identity.clock.last.map { $0 < first } == true }
        }
        var requests: [Request] = []
        for candidate in candidates {
            guard let identity = Self.identity(candidate, words: words, clock: clock),
                  !entries.contains(where: { $0.request.identity == identity }), entries.count < 64,
                  now >= 0, now <= Int.max - 2500 else { continue }
            let request = Request(id: UUID(), identity: identity, scope: scope)
            entries.append(Entry(request: request, deadline: now + 2500, playing: nil))
            requests.append(request)
        }
        return requests
    }
    @discardableResult mutating func complete(_ request: Request, playing: Bool?, now: Int) -> Bool {
        guard scope == request.scope, let index = entries.firstIndex(where: { $0.request.id == request.id }),
              now <= entries[index].deadline else { return false }
        entries[index].playing = playing
        return playing == true
    }
    func permits(_ key: String, range: Range<Int>, words: [String], clock: SpeechOccurrenceTimings, now: Int) -> Bool {
        guard let identity = Self.identity(.init(key: key, range: range), words: words, clock: clock) else { return false }
        return entries.contains { $0.request.identity == identity && $0.playing == true && now <= $0.deadline }
    }
}

// Shared percentage-point arithmetic for Spotify, current Mac output and YouTube/Video volume.
// This has no device, player, persistence or command authority. — GPT-6.1 Sol
// The two ranges are the single source used by the spoken grammar and every target. — Claude Opus 5.5
enum VolumeAdjustment: Equatable {
    case absolute(Int), relative(Int)
    static let percentRange = 0...100
    static let relativeRange = -100...100

    var amount: Int {
        switch self { case .absolute(let value), .relative(let value): return value }
    }
    var isRelative: Bool { if case .relative = self { return true }; return false }
    var isValid: Bool { isRelative ? Self.relativeRange.contains(amount) : Self.percentRange.contains(amount) }
    var receiptTarget: String { isRelative ? "relative:\(amount)" : String(amount) }

    static func receipt(_ text: String) -> Self? {
        let relative = text.hasPrefix("relative:")
        let number = relative ? String(text.dropFirst(9)) : text
        guard let amount = Int(number), String(amount) == number else { return nil }
        let value: Self = relative ? .relative(amount) : .absolute(amount)
        return value.isValid ? value : nil
    }

    // A revised relative amount must never add another delta to a prior effect, so the
    // controller retires that receipt. Absolute-to-absolute stays an idempotent correction.
    // Shared by Spotify, Output and YouTube/Video volume. — Claude Opus 5.5
    static func revisionRetires(previousRelative: Bool, nextRelative: Bool, changed: Bool) -> Bool {
        changed && (previousRelative || nextRelative)
    }
    static func revisionRetires(_ previous: Self, _ next: Self) -> Bool {
        revisionRetires(previousRelative: previous.isRelative, nextRelative: next.isRelative, changed: previous != next)
    }

    // Ethan's “plus ten” adds ten percentage points, rather than ten percent
    // of the current value. A speaker already at95 therefore becomes100.
    func target(from current: Int) -> Int? {
        guard isValid, Self.percentRange.contains(current) else { return nil }
        return isRelative ? min(Self.percentRange.upperBound, max(Self.percentRange.lowerBound, current + amount)) : amount
    }
}

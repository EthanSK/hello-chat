// Shared percentage-point arithmetic for Spotify and current Mac output volume.
// This has no device, player, persistence or command authority. — GPT-6.1 Sol
enum VolumeAdjustment: Equatable {
    case absolute(Int), relative(Int)

    var amount: Int {
        switch self { case .absolute(let value), .relative(let value): return value }
    }
    var isRelative: Bool { if case .relative = self { return true }; return false }
    var isValid: Bool { isRelative ? (-100...100).contains(amount) : (0...100).contains(amount) }
    var receiptTarget: String { isRelative ? "relative:\(amount)" : String(amount) }

    static func receipt(_ text: String) -> Self? {
        let relative = text.hasPrefix("relative:")
        let number = relative ? String(text.dropFirst(9)) : text
        guard let amount = Int(number), String(amount) == number else { return nil }
        let value: Self = relative ? .relative(amount) : .absolute(amount)
        return value.isValid ? value : nil
    }

    // Ethan's “plus ten” adds ten percentage points, rather than ten percent
    // of the current value. A speaker already at95 therefore becomes100.
    func target(from current: Int) -> Int? {
        guard isValid, (0...100).contains(current) else { return nil }
        return isRelative ? min(100, max(0, current + amount)) : amount
    }
}

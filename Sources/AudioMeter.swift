import Combine

// Only the meter observes this object. Audio levels must never invalidate the
// transcript, settings, menu bar and entire window for every microphone buffer.
@MainActor final class AudioMeter: ObservableObject {
    @Published private(set) var level = 0.0

    // The Command microphone level bar gets a new sample about every 100 ms.
    // Ease towards each sample as the bar rises and falls, then settle fully on
    // repeated values. The recognition path still receives each raw level.
    // Found and fixed by GPT-6.2 Sol. — GPT-6.2 Sol
    func show(_ level: Double) {
        let target = level.isFinite ? min(1, max(0, level)) : 0
        let fraction = target >= self.level ? 0.65 : 0.45
        let next = self.level + (target - self.level) * fraction
        set(abs(target - next) < 0.005 ? target : next)
    }

    func reset() { set(0) }

    private func set(_ level: Double) {
        if level != self.level { self.level = level }
    }
}

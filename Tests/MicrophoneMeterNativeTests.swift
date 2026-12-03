// Check the actual native meter's fall animation and immediate attack without
// opening a window, capturing audio or controlling Voice. — GPT-6.1 Sol
import AppKit
import SwiftUI
import ObjectiveC

@main @MainActor enum MicrophoneMeterNativeTests {
    static func main() {
        _ = NSApplication.shared
        let indicator = MicrophoneLevelView(frame: NSRect(x: 0, y: 0, width: 300, height: 12))
        indicator.levelIndicatorStyle = .continuousCapacity
        indicator.minValue = -60; indicator.maxValue = 0
        precondition(class_getInstanceMethod(MicrophoneLevelView.self, #selector(NSView.draw(_:)))
                     == class_getInstanceMethod(NSLevelIndicator.self, #selector(NSView.draw(_:))),
                     "Timing observes the native display pass without replacing AppKit's drawing path")
        MicrophoneLevelIndicator.apply(-12, to: indicator, animate: false)
        precondition(indicator.doubleValue == -12)
        MicrophoneLevelIndicator.apply(-48, to: indicator, animate: true)
        var intermediate = false
        let end = ProcessInfo.processInfo.systemUptime + 0.3
        while ProcessInfo.processInfo.systemUptime < end {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
            if indicator.doubleValue < -12 && indicator.doubleValue > -48 { intermediate = true }
        }
        precondition(intermediate, "The native control must draw intermediate fall values")
        precondition(abs(indicator.doubleValue - -48) < 0.01)
        MicrophoneLevelIndicator.apply(-55, to: indicator, animate: true)
        MicrophoneLevelIndicator.apply(-3, to: indicator, animate: true)
        precondition(indicator.doubleValue == -3, "A new attack must replace an in-flight fall immediately")
        let cancelledEnd = ProcessInfo.processInfo.systemUptime + 0.15
        while ProcessInfo.processInfo.systemUptime < cancelledEnd {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
        }
        precondition(indicator.doubleValue == -3, "The previous fall cannot overwrite a newer peak")
        MicrophoneLevelIndicator.apply(-60, to: indicator, animate: false)
        precondition(indicator.doubleValue == -60, "Off/reset and hidden updates remain immediate")
        let timing = AudioMeter.Timing()
        let now = ProcessInfo.processInfo.systemUptime
        indicator.measure(timing.published(capturedAt: now - 0.01, at: now), timing: timing)
        if let bitmap = indicator.bitmapImageRepForCachingDisplay(in: indicator.bounds) {
            indicator.cacheDisplay(in: indicator.bounds, to: bitmap)
        } else { preconditionFailure("Actual native meter must provide an offscreen drawing context") }
        precondition(timing.foreground.captureToDraw.count == 0 && timing.background.captureToDraw.count == 0,
                     "Offscreen drawing cannot masquerade as a visible latency measurement")
        precondition(NSApp.windows.allSatisfy { !$0.isVisible })
        print("Actual native meter passed intermediate fall, immediate rise, interrupted fall, reset and hidden timing exclusion; no visible window or audio.")
    }
}

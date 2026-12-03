// ================================================================
// **MOVED FROM — MOVE HISTORY**
// 2 December 2026: NativeMeter moved from HelloChatApp.swift. The former
// ProgressView percentage is replaced by the requested conventional dBFS bar,
// actual RMS value and brief sample-peak/clip indication. — GPT-6.1 Sol
// ================================================================
import SwiftUI
import AppKit

struct NativeMeter: View {
    @ObservedObject var meter: AudioMeter
    let active: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Microphone level")
                Spacer()
                Text(value).monospacedDigit()
                Text(active && meter.display.clipping ? "Clip" : "")
                    .foregroundStyle(.red).frame(width: 26, alignment: .trailing)
            }.font(.caption).foregroundStyle(.secondary)
            MicrophoneLevelIndicator(level: active ? meter.display.shownDBFS : MicrophoneMeterScale.minimumDBFS,
                                     active: active && (meter.display.rmsDBFS?.isFinite == true),
                                     publication: meter.publication, timing: meter.timing)
                .overlay {
                    // The native capacity bar owns its local fall animation; the
                    // sample peak remains exact. No extra capture/UI publisher. — GPT-6.1 Sol
                    if active, let peak = meter.display.peakDBFS {
                        GeometryReader { geometry in
                            Rectangle().fill(.primary).frame(width: 1.5)
                                .offset(x: min(geometry.size.width - 1.5,
                                    max(0, MicrophoneMeterScale.fraction(peak) * geometry.size.width)))
                        }.allowsHitTesting(false)
                    }
                }.frame(height: 12)
            GeometryReader { geometry in
                Text("−60").frame(maxWidth: .infinity, alignment: .leading)
                Text("−40").position(x: geometry.size.width / 3, y: 6)
                Text("−20").position(x: geometry.size.width * 2 / 3, y: 6)
                Text("0 dBFS").frame(maxWidth: .infinity, alignment: .trailing)
            }.font(.caption2).foregroundStyle(.secondary).frame(height: 14)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone level")
        .accessibilityValue(spokenValue)
        .accessibilityIdentifier("microphoneLevelMeter")
    }

    private var value: String {
        guard active else { return "Off" }
        guard let db = meter.display.rmsDBFS else { return "Unavailable" }
        return db.isFinite ? String(format: "%.0f dBFS", db) : "Silence"
    }
    private var spokenValue: String {
        guard active, let db = meter.display.rmsDBFS else { return active ? "Unavailable" : "Off" }
        let level = db.isFinite ? String(format: "%.0f decibels below full scale", max(0, -db)) : "Silence"
        return level + (meter.display.clipping ? ", input reached full scale" : "")
    }
}

// NSLevelIndicator is macOS's native read-only capacity/level bar. Keep the
// actual dBFS range and thresholds, rather than passing a scaled percentage. — GPT-6.1 Sol
struct MicrophoneLevelIndicator: NSViewRepresentable {
    let level: Double
    let active: Bool
    var publication: AudioMeter.Publication? = nil
    var timing: AudioMeter.Timing? = nil
    final class Coordinator {
        var target: Double?
        var animationAllowed = false
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> MicrophoneLevelView {
        let indicator = MicrophoneLevelView()
        indicator.levelIndicatorStyle = .continuousCapacity
        indicator.isEditable = false
        indicator.minValue = MicrophoneMeterScale.minimumDBFS
        indicator.maxValue = 0
        indicator.warningValue = -12
        indicator.criticalValue = -3
        indicator.drawsTieredCapacityLevels = true
        indicator.setAccessibilityElement(false)
        return indicator
    }
    func updateNSView(_ indicator: MicrophoneLevelView, context: Context) {
        let visible = indicator.window?.occlusionState.contains(.visible) == true
            && !indicator.isHiddenOrHasHiddenAncestor && !indicator.visibleRect.isEmpty
        let animate = active && visible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !visible { indicator.measure(nil, timing: nil) }
        guard context.coordinator.target != level || context.coordinator.animationAllowed != animate else { return }
        let initialized = context.coordinator.target != nil
        context.coordinator.target = level; context.coordinator.animationAllowed = animate
        indicator.measure(initialized && active && visible ? publication : nil, timing: timing)
        Self.apply(level, to: indicator, animate: initialized && animate)
    }
    @MainActor static func apply(_ value: Double, to indicator: MicrophoneLevelView, animate: Bool) {
        indicator.show(value, animate: animate)
    }
}

// Ethan's “move a little smoothly” stays local to the native control. NSAnimation
// runs only during one meter interval’s fall; a new peak, reset or hidden update stops it.
// The first animator-proxy fixture exposed deferred attack even at zero duration,
// so attacks use the direct value setter and falls have explicit cancellation.
// Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
final class MicrophoneLevelView: NSLevelIndicator {
    private var fall: Fall?
    private weak var timing: AudioMeter.Timing?
    private var pendingDraw: AudioMeter.Publication?
    func measure(_ sample: AudioMeter.Publication?, timing: AudioMeter.Timing?) {
        pendingDraw = sample; self.timing = timing
    }
    // Observe AppKit’s normal display pass without replacing its layer-backed
    // drawing path. This is not a physical-screen presentation timestamp. — GPT-6.1 Sol
    override func viewWillDraw() {
        super.viewWillDraw()
        guard let sample = pendingDraw else { return }
        pendingDraw = nil
        guard window?.occlusionState.contains(.visible) == true,
              !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else { return }
        timing?.drawn(sample, at: ProcessInfo.processInfo.systemUptime, foreground: NSApp.isActive)
    }
    func show(_ value: Double, animate: Bool) {
        fall?.stop(); fall = nil
        guard animate, value < doubleValue else { doubleValue = value; return }
        let animation = Fall(indicator: self, target: value)
        fall = animation
        animation.start()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { fall?.stop(); fall = nil; pendingDraw = nil }
    }
    private final class Fall: NSAnimation {
        weak var indicator: NSLevelIndicator?
        let from: Double
        let target: Double
        init(indicator: NSLevelIndicator, target: Double) {
            self.indicator = indicator; from = indicator.doubleValue; self.target = target
            super.init(duration: MicrophoneMeterScale.publicationInterval, animationCurve: .linear)
            animationBlockingMode = .nonblocking
            frameRate = 30
        }
        required init?(coder: NSCoder) { fatalError("Not archived") }
        override var currentProgress: NSAnimation.Progress {
            didSet { indicator?.doubleValue = from + (target - from) * Double(currentProgress) }
        }
    }
}

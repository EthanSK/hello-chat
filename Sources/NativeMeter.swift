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
            MicrophoneLevelIndicator(level: active ? meter.display.shownDBFS : MicrophoneMeterScale.minimumDBFS)
                .overlay {
                    // The native capacity bar owns drawing; only the brief sample peak
                    // needs an overlay. No animation or separate update timer. — GPT-6.1 Sol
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
private struct MicrophoneLevelIndicator: NSViewRepresentable {
    let level: Double
    func makeNSView(context: Context) -> NSLevelIndicator {
        let indicator = NSLevelIndicator()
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
    func updateNSView(_ indicator: NSLevelIndicator, context: Context) {
        if indicator.doubleValue != level { indicator.doubleValue = level }
    }
}

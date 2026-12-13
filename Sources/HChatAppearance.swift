import SwiftUI

// Ethan's “whoosh” comes from AppIcon.svg: cobalt ink, two offset edges and
// the round turn into the speech tail. Keep transcript and meter colours semantic.
enum HChatInk {
    // The four accent variants are also checked at normal text contrast in native tests.
    static let sky = Color(red: 90/255, green: 120/255, blue: 1)
    static let cobalt = Color(red: 46/255, green: 70/255, blue: 238/255)
    static let deep = Color(red: 26/255, green: 39/255, blue: 181/255)
    static let paper = Color(red: 1, green: 253/255, blue: 247/255)
    static let midnight = Color(red: 14/255, green: 23/255, blue: 77/255)
    static let slate = Color(red: 72/255, green: 83/255, blue: 120/255)
    static let night = Color(red: 0.055, green: 0.067, blue: 0.14)
    static func accent(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> Color {
        if scheme == .light { return contrast == .increased ? deep : cobalt }
        return contrast == .increased ? Color(red: 0.79, green: 0.84, blue: 1) : Color(red: 0.62, green: 0.71, blue: 1)
    }
}

// A quiet, static voice wave, not a second microphone meter. The website
// and sharing artwork render these same paths and the icon's ink stops.
struct VoiceWave: View {
    enum Shape { case voice, echo, tail }
    var shape: Shape = .voice
    var monochrome = false

    var body: some View {
        Canvas { context, size in
            // Asymmetric attack, breath, second syllable, then decay. Each
            // stroke turns into the same tapered foot as the H in the icon.
            let levels: [CGFloat]
            switch shape {
            case .voice: levels = [6, 10, 18, 29, 40, 33, 18, 12, 23, 40, 69, 92, 81, 50, 28, 19, 28, 42, 35, 21, 13, 8, 5]
            case .echo:  levels = [8, 17, 31, 62, 85, 69, 39, 22, 30, 45, 34, 19, 9]
            case .tail:  levels = [14, 32, 66, 95, 74, 38, 24, 29, 21, 10]
            }
            let pitch = size.width / CGFloat(levels.count)
            let w = min(size.height * 0.19, pitch * 0.69)
            let ink = Gradient(stops: [.init(color: HChatInk.sky, location: 0),
                                       .init(color: HChatInk.cobalt, location: 0.55),
                                       .init(color: HChatInk.deep, location: 1)])
            for (i, level) in levels.enumerated() {
                let t = CGFloat(i) / CGFloat(levels.count - 1)
                let h = max(w * 0.88, size.height * level / 100)
                let x = (CGFloat(i) + 0.5) * pitch - w / 2
                let mid = size.height * (0.51 + 0.075 * sin(2 * .pi * (t + 0.08)))
                let y = mid - h / 2
                let r = min(w * 0.5, h * 0.38)
                var path = Path()
                path.move(to: CGPoint(x: x, y: y + h))
                path.addLine(to: CGPoint(x: x, y: y + r))
                path.addCurve(to: CGPoint(x: x + w, y: y + r),
                              control1: CGPoint(x: x, y: y - r * 0.33),
                              control2: CGPoint(x: x + w, y: y - r * 0.33))
                path.addLine(to: CGPoint(x: x + w, y: y + h - r * 1.45))
                path.addQuadCurve(to: CGPoint(x: x, y: y + h),
                                  control: CGPoint(x: x + w, y: y + h - r * 0.10))
                path.closeSubpath()
                var stroke = context
                stroke.opacity = min(1, 0.15 + level / 67)
                if monochrome {
                    stroke.fill(path, with: .color(.white))
                } else {
                    stroke.translateBy(x: 0, y: min(h * 0.048, w * 0.32))
                    stroke.fill(path, with: .color(HChatInk.deep.opacity(0.16)))
                    stroke.translateBy(x: 0, y: -min(h * 0.048, w * 0.32))
                    stroke.fill(path, with: .linearGradient(ink,
                        startPoint: CGPoint(x: x, y: y), endPoint: CGPoint(x: x + w, y: y + h)))
                }
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

// Scatter small replies down the edges at different intervals. No timer,
// random regeneration on repaint, or animation attached to speech input.
struct VoiceMargin: View {
    let trailing: Bool
    var travel: CGFloat = 0
    static let period: CGFloat = 878

    var body: some View {
        GeometryReader { frame in
            let phase = travel.truncatingRemainder(dividingBy: Self.period)
            let repeats = max(0, Int(ceil(frame.size.height / Self.period)))
            ZStack(alignment: .topLeading) {
                ForEach(-1...repeats, id: \.self) { n in
                    let top = CGFloat(n) * Self.period - phase
                    if trailing {
                        phrase(.tail,  y: top + 135, height: 54,  scale: 0.70)
                        phrase(.voice, y: top + 384, height: 146, scale: 1.0)
                        phrase(.echo,  y: top + 728, height: 58,  scale: 0.68)
                    } else {
                        phrase(.echo,  y: top + 24,  height: 98,  scale: 1.0)
                        phrase(.tail,  y: top + 301, height: 58,  scale: 0.58)
                        phrase(.voice, y: top + 591, height: 127, scale: 0.88)
                    }
                }
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }

    private func phrase(_ shape: VoiceWave.Shape, y: CGFloat, height: CGFloat, scale: CGFloat) -> some View {
        VoiceWave(shape: shape)
            .frame(width: height, height: 30 * scale)
            .rotationEffect(.degrees(trailing ? -90 : 90))
            .frame(width: 18, height: height)
            .offset(x: trailing ? 7 : -7, y: y)
    }
}

private struct VoiceBand: View {
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        ZStack {
            LinearGradient(colors: [HChatInk.deep, HChatInk.cobalt, HChatInk.deep],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if contrast != .increased {
                VoiceWave(monochrome: true)
                    .frame(width: 184, height: 70)
                    .offset(x: 27, y: 9).opacity(0.115)
            }
        }.clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct HChatSectionTitle: View {
    let title: String
    let symbol: String
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 23, height: 23)
                .background(LinearGradient(colors: [HChatInk.cobalt, HChatInk.deep],
                                           startPoint: .top, endPoint: .bottom),
                            in: UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 2,
                                                       bottomTrailingRadius: 8, topTrailingRadius: 8))
                .accessibilityHidden(true)
            Text(title).fontDesign(.rounded).fontWeight(.semibold).foregroundStyle(HChatInk.midnight)
        }.textCase(nil).accessibilityAddTraits(.isHeader)
    }
}

// SwiftUI before Xcode 27 needs the explicit content constraint.
extension Section where Parent == HChatSectionTitle, Content: View, Footer == EmptyView {
    init(_ name: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { HChatSectionTitle(title: name, symbol: symbol) })
    }
}

private struct HChatSurface: ViewModifier {
    enum Kind { case canvas, sheet, panel }
    let kind: Kind
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.accessibilityReduceTransparency) var solid
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var scroll: CGFloat = 0

    @ViewBuilder private func contents(_ content: Content) -> some View {
        if kind == .canvas && !reduceMotion && contrast != .increased {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                // Respond only to the outer form. A fixed fraction of its travel
                // keeps the ornaments quiet, even when the form pages quickly.
                (max(0, geometry.contentOffset.y + geometry.contentInsets.top) / 3).rounded()
            } action: { _, next in scroll = next }
        } else {
            content
        }
    }

    func body(content: Content) -> some View {
        let accent = HChatInk.accent(.light, contrast)
        let strong = contrast == .increased
        let travel = reduceMotion ? 0 : scroll
        contents(content)
            .tint(accent)
            .background {
                ZStack {
                    Color.white
                    if !strong && !solid {
                        LinearGradient(colors: [Color.white, Color(red: 0.965, green: 0.974, blue: 1),
                                                HChatInk.paper],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                    if !strong {
                        if kind == .canvas {
                            HStack(spacing: 0) {
                                VoiceMargin(trailing: false, travel: travel).frame(width: 18)
                                Spacer(minLength: 0)
                                VoiceMargin(trailing: true, travel: travel).frame(width: 18)
                            }
                        } else {
                            // Small panels and editors get a single echo in
                            // the inset, clear of text and the resize area.
                            VoiceWave(shape: .echo)
                                .frame(width: 66, height: 16)
                                .rotationEffect(.degrees(90))
                                .frame(width: 9, height: 66).offset(x: -3)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        }
                    }
                }.clipped().accessibilityHidden(true).allowsHitTesting(false)
            }
            .overlay {
                if kind == .panel {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(strong ? accent : accent.opacity(0.28), lineWidth: strong ? 2 : 1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .environment(\.colorScheme, .light)
            .preferredColorScheme(.light)
    }
}

extension View {
    func hchatForm() -> some View {
        formStyle(.grouped).scrollContentBackground(.hidden).modifier(HChatSurface(kind: .canvas))
    }
    func hchatSheet() -> some View { modifier(HChatSurface(kind: .sheet)) }
    func hchatPanel() -> some View {
        modifier(HChatSurface(kind: .panel)).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    func hchatRibbon() -> some View {
        self.font(.system(.body, design: .rounded).weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white).tint(.white)
            .background(VoiceBand()).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// Buttons in a macOS Form can align a symbol's baseline to the surrounding
// font, pushing the cog through its bezel at large H Chat zoom settings.
// Size both pieces here, independent of the row's font and caption count.
struct HChatGearStyle: ButtonStyle {
    var inTitle = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let large = size == .large || size == .extraLarge
        let ink = inTitle ? HChatInk.deep : HChatInk.accent(scheme, contrast)
        let side: CGFloat = inTitle || large ? 18 : 16
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return configuration.label
            .frame(width: side, height: side)
            .foregroundStyle(ink)
            .frame(width: inTitle ? 32 : 38, height: large || inTitle ? 32 : 28)
            .background {
                if inTitle { shape.fill(.white) }
                shape.fill(ink.opacity(configuration.isPressed ? 0.22 : hover ? 0.14 : 0.055))
                shape.strokeBorder(ink.opacity(contrast == .increased ? 0.85 : 0.19))
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
            .onHover { hover = $0 }
    }
}

struct HChatGear: View {
    var body: some View {
        Image(systemName: "gearshape").resizable().scaledToFit()
    }
}

struct HChatWindowHeader: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let title: String
    var settings: (() -> Void)?
    var body: some View {
        let parts = title.components(separatedBy: " · ")
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(parts[0]).font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(HChatInk.midnight)
                if parts.count > 1 {
                    Text(parts.dropFirst().joined(separator: " · "))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(contrast == .increased ? HChatInk.midnight : HChatInk.slate)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.88).layoutPriority(1)
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(title))
            .accessibilityAddTraits(.isHeader)
            GeometryReader { proxy in
                let compact = proxy.size.width < 109
                VoiceWave(shape: compact ? .echo : .voice)
                    .frame(width: min(proxy.size.width, 162), height: 30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }
        }
        .padding(.leading, 78).padding(.trailing, settings == nil ? 16 : 60)
        .frame(height: 42)
        .background(.white)
        .overlay(alignment: .bottom) {
            Rectangle().fill(HChatInk.deep.opacity(0.10)).frame(height: 1).allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
        .overlay(alignment: .trailing) {
            if let settings {
                Button(action: settings) { HChatGear() }
                    .buttonStyle(HChatGearStyle(inTitle: true))
                    .accessibilityLabel("Settings").help("Open Settings")
                    .padding(.trailing, 12)
            }
        }
    }
}

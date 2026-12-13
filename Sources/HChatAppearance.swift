import SwiftUI

// Ethan's “whoosh” comes from AppIcon.svg: cobalt ink, two offset edges and
// the round turn into the speech tail. Keep transcript and meter colours semantic.
enum HChatInk {
    // The four accent variants are also checked at normal text contrast in native tests.
    static let sky = Color(red: 90/255, green: 120/255, blue: 1)
    static let cobalt = Color(red: 46/255, green: 70/255, blue: 238/255)
    static let deep = Color(red: 26/255, green: 39/255, blue: 181/255)
    static let paper = Color(red: 1, green: 253/255, blue: 247/255)
    static let edge = Color(red: 237/255, green: 229/255, blue: 214/255)
    static let night = Color(red: 0.055, green: 0.067, blue: 0.14)
    static func accent(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> Color {
        if scheme == .light { return contrast == .increased ? deep : cobalt }
        return contrast == .increased ? Color(red: 0.79, green: 0.84, blue: 1) : Color(red: 0.62, green: 0.71, blue: 1)
    }
}

// Draw one continuous curve in the available space. It never participates in
// layout, event delivery or accessibility, even when the title wraps.
private struct SpeechTail: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var path = Path()
        path.move(to: CGPoint(x: 0, y: h))
        path.addCurve(to: CGPoint(x: w * 0.68, y: h * 0.48),
                      control1: CGPoint(x: w * 0.48, y: h * 1.21),
                      control2: CGPoint(x: w * 0.55, y: h * 0.92))
        path.addCurve(to: CGPoint(x: w, y: -0.2 * h),
                      control1: CGPoint(x: w * 0.82, y: 0),
                      control2: CGPoint(x: w * 0.89, y: -0.1 * h))
        path.addLine(to: CGPoint(x: w, y: h))
        path.closeSubpath()
        return path
    }
}

private struct InkSweep: View {
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        ZStack {
            LinearGradient(colors: [HChatInk.deep, HChatInk.cobalt, HChatInk.deep],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if contrast != .increased {
                Pillars().scaleEffect(x: -1, y: 1).opacity(0.45)
                SpeechTail().fill(HChatInk.sky.opacity(0.32)).offset(y: -7)
                SpeechTail().fill(HChatInk.sky.opacity(0.46)).offset(y: -3)
                SpeechTail().fill(HChatInk.deep.opacity(0.72))
                SpeechTail().stroke(.white.opacity(0.24), lineWidth: 1)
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
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            Text(title).fontDesign(.rounded).fontWeight(.semibold).foregroundStyle(.primary)
        }.textCase(nil).accessibilityAddTraits(.isHeader)
    }
}

extension Section where Parent == HChatSectionTitle, Footer == EmptyView {
    init(_ name: String, symbol: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { HChatSectionTitle(title: name, symbol: symbol) })
    }
}

private struct HChatSurface: ViewModifier {
    enum Kind { case canvas, sheet, panel }
    let kind: Kind
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.accessibilityReduceTransparency) var solid

    private var colonnade: some View {
        let compact = kind != .canvas
        let simplified = contrast == .increased || solid
        return ZStack(alignment: .bottomLeading) {
            if !simplified {
                Pillars().opacity(0.055)
            }
            // Recede towards the reading area, then stop at the row inset.
            Pillars()
                .frame(width: compact ? 18 : 38)
                .opacity(simplified ? 1 : 0.92)
                .mask(LinearGradient(stops: [
                    .init(color: .white, location: 0.16),
                    .init(color: .white.opacity(0.82), location: 0.31),
                    .init(color: .clear, location: compact ? 0.58 : 0.54)
                ], startPoint: .leading, endPoint: .trailing))
                .frame(maxHeight: compact ? 138 : 286)
                .scaleEffect(x: 1, y: -1)
        }
        .frame(maxWidth: compact ? 112 : 154, maxHeight: .infinity, alignment: .bottomLeading)
    }

    func body(content: Content) -> some View {
        let accent = HChatInk.accent(.light, contrast)
        let strong = contrast == .increased
        content.tint(accent)
            .background {
                // Ethan's white hall continues behind the scrolling form. Only the
                // outer margins carry saturated colour. Type stays on light paper.
                ZStack {
                    HChatInk.paper
                    if !strong && !solid {
                        LinearGradient(colors: [.white, HChatInk.paper, HChatInk.sky.opacity(0.075)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    HStack(spacing: 0) {
                        colonnade
                        Spacer(minLength: 0)
                        if kind != .panel {
                            colonnade.scaleEffect(x: -1, y: 1)
                        }
                    }
                }.clipped().accessibilityHidden(true).allowsHitTesting(false)
            }
            .overlay {
                if kind == .panel {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(strong ? accent : accent.opacity(0.35), lineWidth: strong ? 2 : 1)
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
        self.padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white).tint(.white)
            .background(InkSweep()).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                if inTitle { shape.fill(HChatInk.paper) }
                shape.fill(ink.opacity(configuration.isPressed ? 0.24 : hover ? 0.17 : 0.09))
                shape.strokeBorder(ink.opacity(contrast == .increased ? 0.85 : 0.22))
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

// Ethan's “hall” uses the icon's rounded upright and its two offset edges.
// Progressively smaller columns recede towards the middle of the window.
// The title has its own clear span even at Home's minimum width.
private struct Pillars: View {
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        Canvas { context, size in
            let w = min(size.width, 172), h = size.height
            guard w >= 6 else { return }
            // A sloping edge to the floor, echoing the curve of the speech tail.
            if contrast != .increased {
                var floor = Path()
                floor.move(to: CGPoint(x: 0, y: h))
                floor.addCurve(to: CGPoint(x: w, y: 0.58 * h), control1: CGPoint(x: w * 0.4, y: h),
                               control2: CGPoint(x: 0.48 * w, y: 0.58 * h))
                floor.addLine(to: CGPoint(x: 0, y: h * 0.63))
                floor.closeSubpath()
                context.fill(floor, with: .color(HChatInk.cobalt.opacity(0.08)))
            }
            for (i, fraction) in [0.87, 0.69, 0.42, 0.04].enumerated() {
                if i < 2 && (contrast == .increased || w < 34) { continue }
                let width = w * [0.075, 0.115, 0.185, 0.27][i]
                let x = w * fraction
                let y = h * [0.32, 0.18, -0.04, -0.53][i]
                let foot = h * [0.63, 0.69, 0.83, 1.03][i]
                let cap = min(width / 2, (foot - y) / 2)
                var pillar = Path()
                pillar.move(to: CGPoint(x: x, y: y + cap))
                pillar.addQuadCurve(to: CGPoint(x: x + width, y: y + cap),
                                    control: CGPoint(x: x + width * 0.5, y: y - cap))
                pillar.addLine(to: CGPoint(x: x + width, y: foot - cap))
                pillar.addQuadCurve(to: CGPoint(x: x, y: foot), control: CGPoint(x: x + width, y: foot))
                pillar.closeSubpath()
                var layer = context
                layer.opacity = [0.20, 0.48, 0.92, 1.0][i]
                layer.translateBy(x: 0, y: 2)
                layer.fill(pillar, with: .color(HChatInk.deep.opacity(0.2)))
                layer.translateBy(x: 0, y: -2)
                layer.fill(pillar, with: .linearGradient(Gradient(colors: [HChatInk.sky, HChatInk.cobalt, HChatInk.deep]),
                             startPoint: CGPoint(x: x, y: 0), endPoint: CGPoint(x: x + width * 0.8, y: h)))
            }
        }.clipped().accessibilityHidden(true)
    }
}

struct HChatWindowHeader: View {
    let title: String
    var settings: (() -> Void)?
    var body: some View {
        HStack(spacing: 6) {
            Pillars()
            Text(title)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1)
                .foregroundStyle(Color(red: 0.055, green: 0.09, blue: 0.30))
                .accessibilityAddTraits(.isHeader)
            Pillars().scaleEffect(x: -1, y: 1)
        }
        .padding(.leading, 78).padding(.trailing, 52)
        .frame(height: 42)
        // Leave the paper unbroken under the native traffic lights. The
        // window inherits this light presentation, including inactive buttons.
        .background(HChatInk.paper).contentShape(Rectangle())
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

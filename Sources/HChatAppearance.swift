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
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.accessibilityReduceTransparency) var solid

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let base = dark ? HChatInk.night : HChatInk.paper
        let accent = HChatInk.accent(scheme, contrast)
        let strong = contrast == .increased
        content.tint(accent)
            .background {
                ZStack(alignment: .topTrailing) {
                    base
                    if !strong && !solid {
                        LinearGradient(colors: [HChatInk.sky.opacity(dark ? 0.10 : 0.07), .clear,
                                                (dark ? HChatInk.deep : HChatInk.edge).opacity(dark ? 0.09 : 0.55)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                    if kind != .canvas {
                        // Pick up the full ribbon's bend without placing a second
                        // bright surface behind sheet actions or editable text.
                        if !solid && !strong {
                            SpeechTail().fill(accent.opacity(dark ? 0.09 : 0.055))
                                .rotationEffect(.degrees(180)).frame(height: 60).clipped()
                        }
                        InkSweep().frame(height: kind == .panel ? 5 : 4)
                    }
                }.accessibilityHidden(true).allowsHitTesting(false)
            }
            .overlay {
                if kind == .panel {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(strong ? accent : accent.opacity(0.35), lineWidth: strong ? 2 : 1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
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

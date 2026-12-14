import SwiftUI
import Combine

// Ethan's “whoosh” comes from AppIcon.svg: cobalt ink, two offset edges and
// the round turn into the speech tail. Keep transcript and meter colours semantic.
enum HChatInk {
    // The four accent variants are also checked at normal text contrast in native tests.
    static let sky = Color(red: 90/255, green: 120/255, blue: 1)
    static let cobalt = Color(red: 46/255, green: 70/255, blue: 238/255)
    static let deep = Color(red: 26/255, green: 39/255, blue: 181/255)
    static let gradient = Gradient(stops: [.init(color: sky, location: 0),
                                           .init(color: cobalt, location: 0.55),
                                           .init(color: deep, location: 1)])
    static let paper = Color(red: 1, green: 253/255, blue: 247/255)
    static let midnight = Color(red: 14/255, green: 23/255, blue: 77/255)
    static let slate = Color(red: 72/255, green: 83/255, blue: 120/255)
    static let night = Color(red: 0.055, green: 0.067, blue: 0.14)
    static func accent(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> Color {
        if scheme == .light { return contrast == .increased ? deep : cobalt }
        return contrast == .increased ? Color(red: 0.79, green: 0.84, blue: 1) : Color(red: 0.62, green: 0.71, blue: 1)
    }
}

// This window-only signal carries no words, samples, capture controls or timers.
// A level changes the two drawings, never the transcript or command list. — GPT-6.3 Astra
@MainActor final class HChatMotion {
    let levels = PassthroughSubject<SIMD3<Double>, Never>()
    let flashes = PassthroughSubject<Color, Never>()
    private(set) var current = SIMD3<Double>.zero

    func read(_ incoming: SIMD3<Double>?) {
        guard let power = incoming else { rest(); return }
        // Quiet rooms stay still. Smooth the three bands independently on the
        // existing 50 ms cadence. The last step returns to the exact logo.
        var next = current
        for i in 0..<3 {
            let db = power[i].isFinite && power[i] > 0 ? 10 * log10(power[i]) : -100
            let target = min(1, max(0, (db + 51) / 30))
            let value = current[i] + (target - current[i]) * (target > current[i] ? 0.78 : 0.32)
            next[i] = value < 0.025 ? 0 : value
        }
        guard next != current else { return }
        current = next
        levels.send(next)
    }

    func rest() {
        current = .zero
        levels.send(.zero)
    }
}

private struct MotionKey: EnvironmentKey {
    static let defaultValue: HChatMotion? = nil
}

extension EnvironmentValues {
    var hchatMotion: HChatMotion? {
        get { self[MotionKey.self] }
        set { self[MotionKey.self] = newValue }
    }
}

struct HChatFrame {
    var bands = SIMD3<Double>.zero
    var tint: Color = HChatInk.cobalt
    var pulse = 0.0
    var amplitude: Double { max(bands.x, bands.y, bands.z) }
    func mix(_ base: Color) -> Color {
        pulse == 0 ? base : base.mix(with: tint, by: pulse)
    }
    var ink: Gradient {
        pulse == 0 ? HChatInk.gradient : Gradient(colors: [mix(HChatInk.sky), mix(HChatInk.cobalt), mix(HChatInk.deep)])
    }
    func height(_ original: CGFloat, position t: CGFloat) -> CGFloat {
        // Preserve the two crests. Bass moves the left shoulder, treble the
        // right, with the middle carrying the tallest syllable.
        let balance = t < 0.5 ? bands.x * (1 - 2*t) + bands.y * 2*t
                               : bands.z * (2*t - 1) + bands.y * (2 - 2*t)
        return original + (96 - original) * balance * (0.15 + original / 260)
    }
}

// Install observers only for an exposed window. A new command replaces a
// running tint immediately. No history, delayed command or dispatch lives here. — GPT-6.3 Astra
struct HChatArtwork<Art: View>: View {
    @Environment(\.hchatMotion) private var motion
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityDimFlashingLights) private var dim
    var sound = false
    @ViewBuilder var art: (HChatFrame) -> Art
    @State private var bands = SIMD3<Double>.zero
    @State private var tint = HChatInk.cobalt
    @State private var count = 0
    var body: some View {
        if let motion {
            KeyframeAnimator(initialValue: 0.0, trigger: count) { amount in
                art(HChatFrame(bands: still || !sound ? .zero : bands, tint: tint, pulse: amount))
            } keyframes: { _ in
                CubicKeyframe(dim ? 0.22 : 0.78, duration: 0.14)
                CubicKeyframe(0, duration: still ? 0.22 : 0.48)
            }
            .onReceive(motion.flashes) { color in tint = color; count &+= 1 }
            .onReceive(sound && !still ? motion.levels.eraseToAnyPublisher()
                                      : Empty<SIMD3<Double>, Never>().eraseToAnyPublisher()) { bands = $0 }
            .onAppear { if sound { bands = motion.current } }
            .onChange(of: still) { if sound { bands = still ? .zero : motion.current } }
        } else {
            art(HChatFrame())
        }
    }
}

// The website renders the same drawing at rest. — GPT-6.3 Astra
struct VoiceWave: View {
    enum Shape { case voice, echo, tail }
    var shape: Shape = .voice
    var monochrome = false
    var response = HChatFrame()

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
            let ink = response.ink
            for (i, level) in levels.enumerated() {
                let t = CGFloat(i) / CGFloat(levels.count - 1)
                let h = max(w * 0.88, size.height * response.height(level, position: t) / 100)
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
                stroke.opacity = min(1, 0.15 + response.height(level, position: t) / 67)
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

// Both shoulders sweep in from the wall. A small bias leans the inner edge
// toward the same vanishing point on either side. — GPT-6.3 Astra
struct HChatPillar: Shape {
    var lean: CGFloat = 0
    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let bend = min(width * 0.72, rect.height * 0.23)
        let x = rect.minX, y = rect.minY, end = rect.maxY
        let near = rect.maxX - max(0, lean) * width
        let far = rect.maxX + min(0, lean) * width
        var path = Path()
        path.move(to: CGPoint(x: x, y: y))
        path.addCurve(to: CGPoint(x: near, y: y + bend),
                      control1: CGPoint(x: x + 0.61 * (near-x), y: y + 0.10 * bend),
                      control2: CGPoint(x: near, y: y + 0.43 * bend))
        path.addLine(to: CGPoint(x: far, y: end - bend))
        path.addCurve(to: CGPoint(x: x, y: end),
                      control1: CGPoint(x: far, y: end - 0.43 * bend),
                      control2: CGPoint(x: x + 0.61 * (far-x), y: end - 0.10 * bend))
        path.closeSubpath()
        return path
    }
}

struct VoiceMargin: View {
    let trailing: Bool
    var frame = HChatFrame()
    var offset = CGSize.zero
    static let period: CGFloat = 878
    static let breadth: CGFloat = 24

    var body: some View {
        Canvas { context, size in
            if trailing {
                context.translateBy(x: size.width, y: 0)
                context.scaleBy(x: -1, y: 1)
            }
            let ice = Color(red: 90/255, green: 130/255, blue: 1)
            let gradient = Gradient(colors: [frame.mix(ice), frame.mix(HChatInk.cobalt)])
            for n in 0...Int(ceil(size.height / Self.period)) {
                let top = CGFloat(n) * Self.period
                func piece(_ y: CGFloat, _ height: CGFloat, _ depth: CGFloat, _ lean: CGFloat, _ band: Int) {
                    let drift = (frame.bands[band] * 0.75 + frame.amplitude * 0.25) * (lean > 0 ? 5 : -5)
                    let width = depth + (trailing ? -1 : 1) * offset.width * depth / Self.breadth
                    let slot = CGRect(x: 0, y: top + y + drift + offset.height, width: width, height: height)
                    guard slot.maxY >= 0, slot.minY < size.height else { return }
                    let path = HChatPillar(lean: lean).path(in: slot)
                    context.fill(path, with: .linearGradient(gradient, startPoint: slot.origin,
                                                            endPoint: CGPoint(x: 0, y: slot.maxY)))
                }
                if trailing {
                    piece(135, 57, 17, 0.16, 2)
                    piece(384, 146, 9, -0.24, 1)
                    piece(728, 62, 23, -0.13, 0)
                } else {
                    piece(24, 97, 14, 0.19, 0)
                    piece(301, 55, 8, -0.23, 1)
                    piece(591, 120, 21, -0.14, 2)
                }
            }
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

// A few points of depth in the gaps around the cards. Use compositor
// transforms, never a timer or scroll-position update in the form. — GPT-6.3 Astra
struct HallDepth: View {
    static func parallax(_ point: CGPoint?, size: CGSize) -> CGSize {
        guard let point, size.width > 0, size.height > 0 else { return .zero }
        let x = min(1,max(0,point.x/size.width))
        let y = min(1,max(0,point.y/size.height))
        return CGSize(width: (x - 0.5) * 3, height: (y - 0.5) * 5)
    }

    var frame: HChatFrame
    var offset: CGSize
    var drift: Bool
    @State private var floating = false
    private static let places: [(CGFloat, CGFloat, CGFloat)] = [
        (0.08,0.021,9), (0.81,0.044,5), (0.972,0.105,8), (0.022,0.23,6),
        (0.25,0.37,13), (0.963,0.43,12), (0.035,0.51,11), (0.69,0.61,8),
        (0.97,0.75,6), (0.11,0.84,7), (0.51,0.96,10), (0.025,0.91,5)
    ]
    var body: some View {
        GeometryReader { proxy in
            ForEach(Self.places.indices, id: \.self) { i in
                let (x,y,edge) = Self.places[i]
                let up = floating && drift
                RoundedRectangle(cornerRadius: edge * 0.21)
                    .fill(frame.mix(HChatInk.sky))
                    .frame(width: edge, height: edge)
                    .opacity((up == i.isMultiple(of: 2) ? 0.13 : 0.036) * ((0.045...0.955).contains(x) ? 0.50 : 1))
                    .rotationEffect(.degrees(i.isMultiple(of: 2) ? 11 : -7))
                    .offset(y: up ? -edge * 0.72 : 0)
                    .animation(drift ? .easeInOut(duration: 3.6 + Double(i % 5)).repeatForever() : nil, value: floating)
                    .position(x: x * proxy.size.width + offset.width * edge / 5,
                              y: y * proxy.size.height + offset.height * edge / 5)
            }
        }
        .onAppear { floating = drift }
        .id(drift)
    }
}

private struct HallWalls: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.appearsActive) private var active
    @Environment(\.hchatMotion) private var motion
    @State private var offset = CGSize.zero
    let pointer: PassthroughSubject<CGPoint?, Never>
    var squares: Bool

    var body: some View {
        GeometryReader { proxy in
            HChatArtwork(sound: true) { frame in
                ZStack {
                    if squares {
                        HallDepth(frame: frame, offset: still ? .zero : offset,
                                  drift: !still && active && motion != nil)
                    }
                    HStack(spacing: 0) {
                        VoiceMargin(trailing: false, frame: frame, offset: still ? .zero : offset)
                            .frame(width: VoiceMargin.breadth)
                        Spacer(minLength: 0)
                        VoiceMargin(trailing: true, frame: frame, offset: still ? .zero : offset)
                            .frame(width: VoiceMargin.breadth)
                    }
                }
            }
            .onReceive(pointer) { point in
                guard !still && active && motion != nil else { return }
                let next = HallDepth.parallax(point, size: proxy.size)
                guard next == .zero || abs(offset.width-next.width) + abs(offset.height-next.height) > 0.14 else { return }
                withAnimation(.easeOut(duration: 0.16)) { offset = next }
            }
            .onChange(of: active) { if !active { offset = .zero } }
        }
    }
}

// A very soft pool of light just above centre. The corners share one cool
// ink colour. Nothing here follows the scroll or sits on top of the text.
struct HChatBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let dark = scheme == .dark
        EllipticalGradient(colors: dark
            ? [Color(red: 0.105, green: 0.137, blue: 0.256), Color(red: 0.073, green: 0.09, blue: 0.175), HChatInk.night]
            : [.white, Color(red: 0.978, green: 0.986, blue: 1), Color(red: 0.91, green: 0.933, blue: 1)],
            center: UnitPoint(x: 0.50, y: 0.31), startRadiusFraction: 0.07, endRadiusFraction: 0.72)
            .overlay {
                // Cool side walls fade into the white centre. No scroll listeners or timers.
                if !dark {
                    LinearGradient(colors: [HChatInk.sky.opacity(0.055), .clear, .clear, HChatInk.sky.opacity(0.055)],
                                   startPoint: .leading, endPoint: .trailing)
                }
            }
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
    @Environment(\.colorScheme) private var scheme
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
            Text(title).fontDesign(.rounded).fontWeight(.semibold).foregroundStyle(scheme == .dark ? Color.white : HChatInk.midnight)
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
    @Environment(\.colorScheme) private var scheme
    enum Kind { case canvas, sheet, panel }
    let kind: Kind
    @State private var pointer = PassthroughSubject<CGPoint?, Never>()
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.hchatMotion) private var motion
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.accessibilityReduceTransparency) var solid
    func body(content: Content) -> some View {
        let accent = HChatInk.accent(scheme, contrast)
        let strong = contrast == .increased
        content
            .tint(accent)
            .onContinuousHover { phase in
                guard motion != nil, kind == .canvas, !still, !strong else { return }
                switch phase {
                case .active(let point): pointer.send(point)
                case .ended: pointer.send(nil)
                }
            }
            .background {
                ZStack {
                    if strong || solid {
                        scheme == .dark ? (strong ? Color.black : HChatInk.night) : Color.white
                    } else {
                        HChatBackdrop()
                    }
                    if !strong {
                        if kind == .canvas {
                            HallWalls(pointer: pointer, squares: !solid)
                        } else {
                            HChatPillar().fill(LinearGradient(gradient: HChatInk.gradient,
                                                              startPoint: .top, endPoint: .bottom))
                                .frame(width: 6, height: 58)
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
        let ink = inTitle && scheme == .light ? HChatInk.deep : HChatInk.accent(scheme, contrast)
        let side: CGFloat = inTitle || large ? 18 : 16
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return configuration.label
            .frame(width: side, height: side)
            .foregroundStyle(ink)
            .frame(width: inTitle ? 32 : 38, height: large || inTitle ? 32 : 28)
            .background {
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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let title: String
    var settings: (() -> Void)?
    var body: some View {
        let parts = title.components(separatedBy: " · ")
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(parts[0]).font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(scheme == .dark ? Color.white : HChatInk.midnight)
                if parts.count > 1 {
                    Text(parts.dropFirst().joined(separator: " · "))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(scheme == .dark
                            ? (contrast == .increased ? Color.white : Color(white: 0.82))
                            : (contrast == .increased ? HChatInk.midnight : HChatInk.slate))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.88).layoutPriority(1)
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(title))
            .accessibilityAddTraits(.isHeader)
            GeometryReader { proxy in
                let compact = proxy.size.width < 109
                HChatArtwork(sound: true) { frame in
                    VoiceWave(shape: compact ? .echo : .voice, response: frame)
                }
                    .brightness(scheme == .dark ? 0.14 : 0)
                    .frame(width: min(proxy.size.width, 162), height: 30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }
        }
        .padding(.leading, 78).padding(.trailing, settings == nil ? 16 : 60)
        .frame(height: 42)
        .background(scheme == .dark ? HChatInk.night : Color.white)
        .overlay(alignment: .bottom) {
            Rectangle().fill(HChatInk.accent(scheme, contrast).opacity(0.15)).frame(height: 1).allowsHitTesting(false)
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

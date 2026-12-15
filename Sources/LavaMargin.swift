import SwiftUI

// Ethan's “lava lamp”. A travelling column and two slower returning pools
// trade volume along each edge. Interpolate equal-topology contours on the
// compositor, never tick the form, capture callback or speech recogniser.
struct LavaMargin: View {
    @Environment(\.colorScheme) private var scheme
    let trailing: Bool
    let frame: HChatFrame
    let offset: CGSize
    let moving: Bool

    static let width: CGFloat = 42
    var body: some View {
        let dark = scheme == .dark
        // In light mode invert only under the actual blue silhouette. Screening
        // the ink over that makes paper blue and the intersecting glyphs white.
        // In dark mode the light lettering is already in the right direction.
        ZStack {
            if !dark {
                Paint(trailing: trailing, moving: moving, tint: nil)
                    .blendMode(.difference)
            }
            Paint(trailing: trailing, moving: moving, tint: frame.mix(HChatInk.cobalt))
                .blendMode(.screen)
        }
        .frame(width: Self.width)
        .scaleEffect(x: (trailing ? -1 : 1) * (1 + (trailing ? -1 : 1) * offset.width / 70),
                     y: 1)
        .offset(y: offset.height + frame.bands[trailing ? 15 : 4] * (trailing ? 5 : -5))
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    struct Paint: NSViewRepresentable {
        let trailing: Bool
        let moving: Bool
        let tint: Color?
        func makeNSView(context: Context) -> Host { Host() }
        func updateNSView(_ view: Host, context: Context) {
            view.update(trailing: trailing, moving: moving, tint: tint.map { NSColor($0).cgColor })
        }
    }

    // Each pool has an elliptical cross section. Blend nearby fields before
    // taking their outer edge so the neck rounds off as the pools separate.
    static func edge(y: CGFloat, phase: CGFloat, trailing: Bool) -> CGFloat {
        let h = VoiceMargin.period
        let t = (phase + (trailing ? 0.39 : 0)) * .pi * 2
        var field: CGFloat = -32
        func pool(_ centre: CGFloat, _ span: CGFloat, _ radius: CGFloat) {
            let d = (y - centre).remainder(dividingBy: h) / span
            let score = radius * radius * (1 - d * d)
            let overlap = max(0, 1 - abs(score - field) / 240)
            field = max(field, score) + overlap * overlap * 60
        }
        pool(154 + 88 * sin(t), 99 + 17 * cos(t), 36 + 4 * sin(2*t))
        pool(329 - 57 * sin(t + 0.24), 64 - 11 * cos(t), 24 - 5 * sin(t))
        pool(588 - 115 * cos(t), 129 - 18 * sin(t), 39 + 3 * cos(2*t))
        pool(787 + 55 * cos(t + 0.5), 61 + 12 * cos(t), 23 + 6 * sin(t))
        pool(phase * -h + (trailing ? 598 : 14), 39, 16)
        return sqrt(max(0, field)) - 3 + 1.6 * sin(t * 2 + y * (6 * .pi / h))
    }

    private static func contours(trailing: Bool) -> [CGPath] {
        let h = VoiceMargin.period
        return (0...80).map { step in
            let phase = CGFloat(step) / 80
            let shape = CGMutablePath()
            shape.move(to: CGPoint(x: -8, y: 0))
            var last = CGPoint(x: edge(y: 0, phase: phase, trailing: trailing), y: 0)
            shape.addLine(to: last)
            for row in 1...220 {
                let y = h * CGFloat(row) / 220
                let point = CGPoint(x: edge(y: y, phase: phase, trailing: trailing), y: y)
                shape.addQuadCurve(to: CGPoint(x: (last.x + point.x)/2, y: (last.y + y)/2), control: last)
                last = point
            }
            shape.addLine(to: last)
            shape.addLine(to: CGPoint(x: -8, y: h))
            shape.closeSubpath()
            // Small satellite droplets peel away and are reabsorbed. Clockwise
            // winding matches the wall, keeping their intersections filled.
            for i in 0...2 {
                let t = 2 * CGFloat.pi * (phase + CGFloat(i)/3 + (trailing ? 0.31 : 0))
                let x = 14 + 13 * sin(2*t)
                let y = 150 + CGFloat(i) * 280 + 108 * cos(t)
                let r = 5 + 2 * cos(t)
                shape.addEllipse(in: CGRect(x: x-r, y: y-1.7*r, width: r*2, height: 3.4*r))
            }
            return shape
        }
    }
    private static let left = contours(trailing: false)
    private static let right = contours(trailing: true)

    final class Host: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        private let tiles = CAReplicatorLayer()
        private let ink = CAGradientLayer()
        private let mask = CAShapeLayer()
        private let glint = CAGradientLayer()
        private var side: Bool?
        private var animated = false
        private var colour: CGColor?

        override init(frame: CGRect) {
            super.init(frame: frame)
            setAccessibilityElement(false)
            wantsLayer = true
            let h = VoiceMargin.period
            tiles.instanceTransform = CATransform3DMakeTranslation(0, h, 0)
            layer?.addSublayer(tiles)
            ink.frame = CGRect(x: 0, y: 0, width: LavaMargin.width, height: h)
            ink.startPoint = CGPoint(x: 0, y: 0.5)
            ink.endPoint = CGPoint(x: 1, y: 0.5)
            ink.locations = [0, 0.27, 0.7, 1]
            ink.masksToBounds = true
            mask.frame = ink.bounds
            ink.mask = mask
            tiles.addSublayer(ink)
            glint.frame = CGRect(x: 0, y: -180, width: LavaMargin.width, height: 180)
            glint.colors = [0, 0.05, 0.18, 0].map { NSColor.white.withAlphaComponent($0).cgColor }
            glint.locations = [0, 0.42, 0.68, 1]
            ink.addSublayer(glint)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tiles.frame = bounds
            tiles.instanceCount = max(1, Int(ceil(bounds.height / VoiceMargin.period)))
            CATransaction.commit()
        }

        func update(trailing: Bool, moving: Bool, tint: CGColor?) {
            guard side != trailing || moving != animated || colour != tint else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if side == nil || colour != tint {
                if let tint {
                    let base = NSColor(cgColor: tint) ?? .systemBlue
                    let deep = NSColor(srgbRed: 0.025, green: 0.06, blue: 0.43, alpha: 1)
                    ink.colors = [0.26, 0.02, 0.38, 0.82].map { (base.blended(withFraction: $0, of: deep) ?? base).cgColor }
                } else {
                    ink.colors = Array(repeating: NSColor.white.cgColor, count: 4)
                }
                colour = tint
            }
            guard side != trailing || moving != animated else { return }
            side = trailing
            animated = moving
            let shapes = trailing ? LavaMargin.right : LavaMargin.left
            mask.path = shapes[0]
            if moving {
                let drift = CAKeyframeAnimation(keyPath: "path")
                drift.values = shapes
                drift.duration = 36
                drift.beginTime = 1
                drift.repeatCount = .infinity
                mask.add(drift, forKey: "flow")
                if tint != nil {
                    let shine = CABasicAnimation(keyPath: "transform.translation.y")
                    shine.fromValue = 0
                    shine.toValue = VoiceMargin.period + glint.bounds.height
                    shine.duration = trailing ? 16 : 13
                    shine.beginTime = 1
                    shine.repeatCount = .infinity
                    glint.add(shine, forKey: "stream")
                }
            } else {
                mask.removeAnimation(forKey: "flow")
                glint.removeAnimation(forKey: "stream")
            }
        }
    }
}

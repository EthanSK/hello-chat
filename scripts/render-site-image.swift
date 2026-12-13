import AppKit
import Foundation

// 1200 × 630. Keep the icon, name and copy inside the centre square
// for cropped previews. The website shares the same vector artwork.
let iconURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])
let hallURL = outputURL.deletingLastPathComponent().appendingPathComponent("hall.svg")
guard let icon = NSImage(contentsOf: iconURL), let hall = NSImage(contentsOf: hallURL) else {
    fatalError("Missing website artwork")
}
let bounds = NSRect(x: 0, y: 0, width: 1200, height: 630)
let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
NSColor(srgbRed: 1, green: 253/255, blue: 247/255, alpha: 1).setFill()
NSBezierPath(rect: bounds).fill()
hall.draw(in: bounds)
icon.draw(in: NSRect(x: 509, y: 424, width: 182, height: 182))
let ink = NSColor(srgbRed: 14/255, green: 23/255, blue: 77/255, alpha: 1)
let deep = NSColor(srgbRed: 26/255, green: 39/255, blue: 181/255, alpha: 1)
func line(_ text: NSString, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let width = text.size(withAttributes: style).width
    precondition(width < 630, "Sharing image text would be cropped")
    text.draw(at: NSPoint(x: (bounds.width - width) / 2, y: y), withAttributes: style)
}
line("Hello Chat", y: 322, size: 96, weight: .heavy, color: ink)
line("Say Hello Chat to start Codex Voice,", y: 249, size: 36, weight: .bold, color: deep)
line("and Bye Chat to end it.", y: 205, size: 36, weight: .bold, color: deep)
line("Control music, apps and audio,", y: 117, size: 31, weight: .medium, color: ink)
line("and way more with custom commands.", y: 77, size: 31, weight: .medium, color: ink)
NSGraphicsContext.restoreGraphicsState()
try pixels.representation(using: .png, properties: [:])!.write(to: outputURL)

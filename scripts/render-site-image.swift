import AppKit
import Foundation

// Hello Chat website sharing image, 1200x630. Revised copy of
// hello-chat/scripts/render-site-image.swift with the same arguments:
//   swift render-hello-chat.swift <iconURL> <outputURL>
// Keeps the brand: the app's generated blue H icon (reused, not redrawn), the light mint
// background, the dark ink and the mint bar.
// Changes for link previews 320-400px wide:
//   - Icon 112 -> 124px and title 74 -> 88pt.
//   - The original sentence stays as is (46pt). The newer commands and custom commands are
//     appended right after it in a darker mint (40pt), so the addition reads as the same story.
//     Grounded in the current app: music play/pause/next/volume, app switching, back/forward,
//     audio output/input switching, and configurable custom commands.
// AppKit's origin is bottom-left; text drawn with draw(in:) starts at the top of its rect.
// — Claude Opus 5.5
let iconURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])
let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 630,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
NSColor(calibratedRed: 0.933, green: 0.957, blue: 0.945, alpha: 1).setFill()
NSBezierPath(rect: NSRect(x: 0, y: 0, width: 1200, height: 630)).fill()

// Icon and title row: icon occupies y 448-572 (58px from the top edge).
NSImage(contentsOf: iconURL)!.draw(in: NSRect(x: 68, y: 448, width: 124, height: 124))
let ink = NSColor(calibratedRed: 0.07, green: 0.15, blue: 0.20, alpha: 1)
let titleFont = NSFont.systemFont(ofSize: 88, weight: .heavy)
("Hello Chat" as NSString).draw(at: NSPoint(x: 222, y: 460),
    withAttributes: [.font: titleFont, .foregroundColor: ink])

// The original sentence, unchanged wording, two lines (top edge at y 400).
let bodyFont = NSFont.systemFont(ofSize: 46, weight: .bold)
("Say Hello Chat to start Codex Voice,\nand Bye Chat to end it." as NSString).draw(
    in: NSRect(x: 72, y: 276, width: 1060, height: 124),
    withAttributes: [.font: bodyFont, .foregroundColor: ink])

// The addition: newer commands and custom commands, two lines (top edge at y 262).
let deepMint = NSColor(calibratedRed: 0.03, green: 0.42, blue: 0.34, alpha: 1)
let commandFont = NSFont.systemFont(ofSize: 40, weight: .semibold)
("Control music, apps and audio,\nand way more with custom commands." as NSString).draw(
    in: NSRect(x: 72, y: 146, width: 1060, height: 116),
    withAttributes: [.font: commandFont, .foregroundColor: deepMint])

// The existing mint bar along the bottom.
NSColor(calibratedRed: 0.26, green: 0.83, blue: 0.67, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 72, y: 99, width: 1056, height: 12), xRadius: 6, yRadius: 6).fill()
NSGraphicsContext.restoreGraphicsState()
try pixels.representation(using: .png, properties: [:])!.write(to: outputURL)

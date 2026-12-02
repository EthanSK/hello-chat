// Render the approved Hail SVG and its derived menu-bar H for build.sh and prepare-site.py. — GPT-6.1 Sol
import AppKit
import Foundation
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let source = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Resources/AppIcon.svg")
guard let icon = NSImage(contentsOf: source) else {
    fatalError("Could not load the app icon at \(source.path)")
}
icon.cacheMode = .never
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

for size in [16, 32, 64, 128, 256, 512, 1024] {
    // Explicit pixels keep generated icons independent of the connected display's scale.
    let representation = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
    NSGraphicsContext.current!.imageInterpolation = .high
    icon.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    try representation.representation(using: .png, properties: [:])!.write(
        to: destination.appendingPathComponent("icon-\(size).png"))
}

// Ethan's “white H” is a template mask: macOS supplies the contrasting menu-bar color. — GPT-6.1 Sol
let document = try XMLDocument(contentsOf: source)
guard let root = document.rootElement(),
      let viewBox = root.attribute(forName: "viewBox")?.stringValue,
      let mark = try document.nodes(forXPath: "//*[@id='h-mark']").first as? XMLElement,
      let path = mark.attribute(forName: "d")?.stringValue else {
    fatalError("AppIcon.svg must contain the canonical h-mark path and viewBox")
}
let filled = renderMenuGlyph(path: path, viewBox: viewBox)
let bounds = visibleBounds(filled)
let strokeWidth = Double(max(bounds.width, bounds.height)) * 0.06
let crop = bounds.insetBy(dx: -strokeWidth / 2, dy: -strokeWidth / 2).integral
let outlined = renderMenuGlyph(path: path, viewBox: viewBox, strokeWidth: strokeWidth)
for (name, bitmap) in [("MenuBarEnabled", filled), ("MenuBarDisabled", outlined)] {
    guard let glyph = bitmap.cgImage?.cropping(to: crop) else {
        fatalError("Could not crop the menu-bar H artwork")
    }
    for scale in [1, 2] {
        let pixels = 18 * scale
        let representation = transparentBitmap(pixels: pixels)
        let factor = Double(16 * scale) / Double(max(glyph.width, glyph.height))
        let size = NSSize(width: Double(glyph.width) * factor, height: Double(glyph.height) * factor)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
        NSGraphicsContext.current!.imageInterpolation = .high
        NSImage(cgImage: glyph, size: NSSize(width: glyph.width, height: glyph.height)).draw(
            in: NSRect(x: (Double(pixels) - size.width) / 2, y: (Double(pixels) - size.height) / 2,
                       width: size.width, height: size.height))
        NSGraphicsContext.restoreGraphicsState()
        representation.size = NSSize(width: 18, height: 18)
        let suffix = scale == 1 ? "" : "@2x"
        try representation.representation(using: .png, properties: [:])!.write(
            to: destination.appendingPathComponent("\(name)\(suffix).png"))
    }
}

// Keep both status masks on the same canvas, derived from the one editable H path. — GPT-6.1 Sol
func renderMenuGlyph(path: String, viewBox: String, strokeWidth: Double = 0) -> NSBitmapImageRep {
    let glyph = XMLElement(name: "path")
    glyph.setAttributesWith(["d": path, "fill": strokeWidth == 0 ? "black" : "none",
                             "stroke": strokeWidth == 0 ? "none" : "black",
                             "stroke-width": String(strokeWidth), "stroke-linejoin": "round"])
    let root = XMLElement(name: "svg")
    root.setAttributesWith(["xmlns": "http://www.w3.org/2000/svg", "viewBox": viewBox,
                            "width": "1024", "height": "1024"])
    root.addChild(glyph)
    guard let image = NSImage(data: XMLDocument(rootElement: root).xmlData) else {
        fatalError("Could not render the canonical menu-bar H path")
    }
    let bitmap = transparentBitmap(pixels: 1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap
}

// Pixel-backed output avoids inheriting the connected display's Retina scale. — GPT-6.1 Sol
func transparentBitmap(pixels: Int) -> NSBitmapImageRep {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
        let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Could not allocate the icon bitmap")
    }
    context.cgContext.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    return bitmap
}

// Measure the source silhouette so future H artwork changes update both exports automatically. — GPT-6.1 Sol
func visibleBounds(_ bitmap: NSBitmapImageRep) -> CGRect {
    guard let data = bitmap.bitmapData else { fatalError("Missing H artwork pixels") }
    var minX = bitmap.pixelsWide, minY = bitmap.pixelsHigh, maxX = -1, maxY = -1
    for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide where data[y * bitmap.bytesPerRow + x * 4 + 3] > 0 {
            minX = min(minX, x); minY = min(minY, y)
            maxX = max(maxX, x); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX, maxY >= minY else { fatalError("The canonical H artwork is empty") }
    return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
}

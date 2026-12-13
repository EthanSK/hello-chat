import AppKit
import SwiftUI

// Build alongside HChatAppearance.swift. The same native voice artwork is
// rendered at web resolution, independently of the screen or system appearance.
@main @MainActor
enum SiteImages {
    static func main() throws {
        let iconURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let directory = URL(fileURLWithPath: CommandLine.arguments[2])
        guard let icon = NSImage(contentsOf: iconURL) else { fatalError("Missing app icon") }

        func write(_ name: String, _ view: some View, scale: CGFloat = 1) throws {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
            renderer.scale = scale
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { fatalError("Could not render \(name)") }
            try data.write(to: directory.appendingPathComponent(name))
        }

        try write("voice.png", VoiceWave().frame(width: 720, height: 352), scale: 2.5)
        try write("echo.png", VoiceWave(shape: .echo).frame(width: 160, height: 62), scale: 3)
        try write("og.png", card(icon: icon))
    }

    // Keep the wordmark and the two phrases together inside the square crop.
    private static func card(icon: NSImage) -> some View {
        ZStack {
            LinearGradient(colors: [.white, .white, HChatInk.paper], startPoint: .topLeading, endPoint: .bottomTrailing)
            VoiceWave().frame(width: 600, height: 366).offset(x: 566, y: -102)
            VoiceWave(shape: .echo).frame(width: 454, height: 248).offset(x: -541, y: 136)
            VStack(spacing: 0) {
                Image(nsImage: icon).resizable().frame(width: 158, height: 158)
                Text("Hello Chat").font(.system(size: 90, weight: .bold, design: .rounded))
                    .tracking(-3).padding(.bottom, 28)
                Text("Say Hello Chat to start Codex Voice,\nand Bye Chat to end it.")
                    .font(.system(size: 35, weight: .semibold)).tracking(-0.6)
                    .foregroundStyle(HChatInk.deep).padding(.bottom, 29)
                Text("Control music, apps and audio,\nand way more with custom commands.")
                    .font(.system(size: 29, weight: .medium)).foregroundStyle(HChatInk.slate)
            }
            .foregroundStyle(HChatInk.midnight).multilineTextAlignment(.center)
            .frame(width: 640).padding(.bottom, 18)
        }
        .frame(width: 1200, height: 630).clipped()
    }
}

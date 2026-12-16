// swift-tools-version: 6.0
// A standalone read-only package. Consumers do not resolve the host app's dependencies.
import PackageDescription

let package = Package(
    name: "CodexVoiceChangeDetector",
    platforms: [.macOS(.v15)],
    products: [.library(name: "CodexVoiceChangeDetector", type: .static, targets: ["CodexVoiceChangeDetector"])],
    targets: [
        .target(name: "CodexVoiceChangeDetector", path: "Sources", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "DetectorTests", dependencies: ["CodexVoiceChangeDetector"], path: "Tests")
    ],
    swiftLanguageModes: [.v5]
)

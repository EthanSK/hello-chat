// Render the production model picker/library with value-only fixture states.
// No store, network, recognition, microphone, audio or saved profile. — GPT-6.1 Sol
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import HelloChat

@MainActor final class SpeechModelUIIntegrationTests: XCTestCase {
    func testLocalSpeechMenuOffersDownloadsAndRestoresTheActualSelection() throws {
        _ = NSApplication.shared
        let items = SpeechModel.allCases.map { model in
            LocalSpeechMenu.Choice(model: model, title: model.title, reason: model == .appleLocal ? "Unavailable on this Mac." : nil)
        }
        var requests = [SpeechModel]()
        let menu = LocalSpeechMenu(shown: .nemotron560, choices: items, disabled: false, disabledReason: nil,
                                   request: { requests.append($0) })
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.autoenablesItems = false
        button.menu?.autoenablesItems = false
        (button.cell as? NSPopUpButtonCell)?.usesItemFromMenu = true
        let owner = menu.makeCoordinator()
        menu.configureItems(in: button)
        menu.reflectSelection(in: button)
        button.menu?.update()
        XCTAssertEqual(button.numberOfItems, items.count)
        XCTAssertEqual(button.itemArray.map(\.isEnabled), items.map { $0.reason == nil })
        for (index, choice) in items.enumerated() {
            let before = requests.count
            button.selectItem(at: index)
            owner.choose(button)
            XCTAssertEqual(requests.count, before + (choice.reason == nil ? 1 : 0))
            XCTAssertEqual(button.indexOfSelectedItem, items.firstIndex { $0.model == .nemotron560 })
            XCTAssertEqual(button.numberOfItems, items.count)
            XCTAssertEqual(button.title, SpeechModel.nemotron560.compactTitle)
            XCTAssertFalse(button.title.isEmpty)
        }
        XCTAssertEqual(requests, items.filter { $0.reason == nil }.map(\.model))
        XCTAssertEqual(SettingsDialogBounds(screen: CGSize(width: 1440, height: 900), idealWidth: 560, contentHeight: 340).height, 340)
        XCTAssertEqual(SettingsDialogBounds(screen: CGSize(width: 1440, height: 900), idealWidth: 560, contentHeight: 2700).height, 800)
    }

    func testSettingsDialogFitsShortContentAndScrollsLongContent() async throws {
        _ = NSApplication.shared
        func scrolls(_ view: NSView) -> [NSScrollView] {
            [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap(scrolls)
        }
        for rows in [2, 160] {
            let panel = NSPanel(contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 480),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            defer { panel.close() }
            let root = NSHostingView(rootView: AppOptionsDialog(title: "Microphone lights", symbol: "mic") {
                VStack {
                    ForEach(0..<rows, id: \.self) { index in
                        Text("Fixture option \(index)").frame(height: 30)
                    }
                }
            })
            panel.contentView = root
            for _ in 0..<8 {
                root.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 12_000_000)
            }
            let scroll = try XCTUnwrap(scrolls(root).first)
            let doc = try XCTUnwrap(scroll.documentView)
            let extent = doc.bounds.height - scroll.contentView.bounds.height
            if rows == 2 {
                XCTAssertLessThanOrEqual(extent, 2)
                XCTAssertLessThan(scroll.bounds.height, 280)
            } else {
                XCTAssertGreaterThan(extent, 200)
                scroll.contentView.scroll(to: .init(x: 0, y: extent))
                scroll.reflectScrolledClipView(scroll.contentView)
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(scroll.documentVisibleRect.maxY, doc.bounds.maxY, accuracy: 2)
            }
            XCTAssertFalse(panel.isVisible)
        }
    }

    private func render<V: View>(_ root: V, name: String, width: CGFloat = 560, height: CGFloat) async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: root.environment(\.colorScheme, .dark)
            .background(Color(nsColor: .windowBackgroundColor)))
        window.appearance = NSAppearance(named: .darkAqua); window.contentView = view
        for _ in 0..<8 { view.layoutSubtreeIfNeeded(); await Task.yield() }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 1000)
        if let directory = ProcessInfo.processInfo.environment["HCHAT_COMMAND_SETTINGS_CAPTURE_DIR"] {
            let destination = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try png.write(to: destination.appendingPathComponent(name + ".png"))
        }
        XCTAssertFalse(window.isVisible)
    }

    func testModelAdviceBeforeChoosingOrDownloading() {
        let models = SpeechModel.allCases
        XCTAssertEqual(Set(models.map(SpeechModelText.guidance)).count, models.count)
        for model in models {
            let advice = SpeechModelText.guidance(model)
            XCTAssertFalse(advice.isEmpty)
            let info = SpeechModelText.info(model)
            XCTAssertTrue(info.contains(advice) && info.contains(model.detail))
            XCTAssertEqual(info.contains("ms"), model.latencyMilliseconds != nil)
            if model != .appleLocal && model != .defaultModel {
                let message = SpeechModelText.downloadMessage(model, bytes: 1000, running: .defaultModel)
                XCTAssertTrue(message.contains(advice) && message.contains(SpeechModel.defaultModel.title))
            }
        }
        let hints = SpeechModelText.guidance(.nemotron35Latin560)
        XCTAssertTrue(hints.contains("American English") && hints.contains("British English") && hints.contains("Use word hints") && hints.contains("similar"))
    }

    func testFreshMissingDownloadingFailedAndUnsupportedModelStatesRenderWithoutEffects() async throws {
        // First text layout registers AppKit line-break defaults in a fresh test process.
        // Initialise it before comparing the full defaults snapshot. Found and fixed by GPT-6.3 Astra.
        try await render(Form { Text(String(repeating: "Speech model ", count: 12)) }.formStyle(.grouped),
                         name: "text-layout", width: 480, height: 200)
        let before = UserDefaults.standard.dictionaryRepresentation()
        let fresh: [SpeechModel: SpeechModelLibrary.Status] = [
            .nemotron560: .init(availability: .bundled, bytes: 625_851_482),
            .nemotron35Latin560: .init(availability: .notDownloaded, bytes: 610_993_681),
            .parakeet320: .init(availability: .notDownloaded, bytes: 224_238_533),
            .parakeet160: .init(availability: .notDownloaded, bytes: 224_047_838),
            .appleLocal: .init(availability: .system)]
        for state in ["fresh", "missing-saved", "downloading", "failed", "downloaded-hints", "downloaded-hints-off", "downloaded-hints-extra", "unsupported"] {
            var statuses = fresh
            if state == "downloading" { statuses[.nemotron35Latin560]?.transfer = .downloading(received: 120_000_000, total: 610_993_681) }
            if state == "failed" { statuses[.nemotron35Latin560]?.transfer = .failed("You're offline. Connect to the internet, then try again.") }
            let supportsHints = state.hasPrefix("downloaded-hints")
            if supportsHints { statuses[.nemotron35Latin560]?.availability = .downloaded }
            if state == "unsupported" { statuses[.appleLocal]?.availability = .unsupported("Needs macOS 26 or later.") }
            let library = SpeechModelLibrary(preview: statuses)
            let saved: SpeechModel = state == "missing-saved" ? .parakeet160 : state == "unsupported" ? .appleLocal : supportsHints ? .nemotron35Latin560 : .nemotron560
            var selection = SpeechModelSelection(saved: saved, canRun: library.canRun)
            if state == "downloading" || state == "failed" { selection.awaitDownload(.nemotron35Latin560) }
            if state == "missing-saved" || state == "unsupported" { XCTAssertEqual(selection.running, .nemotron560) }
            let picker = SpeechModelPicker(library: library, selection: selection,
                wordHintsEnabled: .constant(state != "downloaded-hints-off"),
                english: .constant(state == "downloaded-hints" ? .british : .american),
                includeOtherPhrases: .constant(state == "downloaded-hints-extra"), hintCount: 42, switchWaiting: false, disabled: false,
                request: { _ in XCTFail("Rendering cannot select") }, askToDownload: { _ in XCTFail("Rendering cannot download") },
                retry: { _ in XCTFail("Rendering cannot retry") }, cancel: { _ in XCTFail("Rendering cannot cancel") },
                openLibrary: { XCTFail("Rendering cannot open Settings") })
            try await render(Form { picker }.formStyle(.grouped), name: "model-home-" + state, width: 480, height: 270)
            if supportsHints {
                try await render(Form { picker }.formStyle(.grouped), name: "model-narrow-" + state, width: 380, height: 300)
            }
            let section = SpeechModelLibrarySection(library: library, selection: selection, error: nil,
                download: { _ in XCTFail("Rendering cannot download") }, cancel: { _ in XCTFail("Rendering cannot cancel") },
                remove: { _ in XCTFail("Rendering cannot remove") }, chooseOnHome: { XCTFail("Rendering cannot navigate") })
            try await render(Form { section }.formStyle(.grouped), name: "model-library-" + state, height: 650)
            if state == "fresh" {
                try await render(Form { section }.formStyle(.grouped), name: "model-library-narrow", width: 380, height: 750)
            }
            XCTAssertFalse(library.isTransferring && state != "downloading")
        }
        // Report only changed keys, never dump a whole profile into test output.
        let after = UserDefaults.standard.dictionaryRepresentation()
        let changed = Set(before.keys).union(after.keys).filter { key in
            (before[key] as? NSObject)?.isEqual(after[key]) != true
        }
        XCTAssertEqual(changed.sorted(), [])
    }
}

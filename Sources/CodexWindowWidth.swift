// Personal window scripts resize one verified Codex window through --codex-window-size.
// Geometry and the one-shot native writes are injectable, so tests never resize the live call.
// The script owns its fraction and display; old saved width data remains readable. — GPT-6.1 Sol
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct CodexWindowWidth {
    enum Dimension: String { case width, height }

    // Personal Custom Commands invoke this explicit utility; no spoken defaults are added.
    // The fraction is of the display's usable area, never native full-screen mode. — GPT-6.1 Sol
    struct Command {
        let dimension: Dimension
        let fraction: Double
        let display: String
        init?(arguments: [String]) {
            guard (2...3).contains(arguments.count), let dimension = Dimension(rawValue: arguments[0]),
                  let fraction = Double(arguments[1]), fraction.isFinite, fraction > 0, fraction <= 1,
                  arguments.count == 2 || UUID(uuidString: arguments[2]) != nil else { return nil }
            self.dimension = dimension; self.fraction = fraction
            display = arguments.count == 3 ? arguments[2].uppercased() : ""
        }
    }
    // Ethan's personal “Codex standard” restores all four captured values. The saved custom
    // command owns those arguments; no factory preset or second geometry store is added. — GPT-6.1 Sol
    struct FrameCommand {
        let frame: CGRect
        let display: String
        init?(arguments: [String]) {
            guard arguments.count == 5, let x = Double(arguments[0]), let y = Double(arguments[1]),
                  let width = Double(arguments[2]), let height = Double(arguments[3]),
                  [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0,
                  let display = UUID(uuidString: arguments[4]) else { return nil }
            frame = CGRect(x: x, y: y, width: width, height: height)
            self.display = display.uuidString
        }
    }
    struct Target: Equatable {
        let pid: pid_t
        let window: CGWindowID
        let display: String
        let usable: CGRect
        let frame: CGRect
        let interaction: [UInt32]
        // Native AX can publish its new frame before WindowServer finishes a move.
        // Fixtures may omit this independent channel; Native always supplies it. — GPT-6.1 Sol
        var paintedFrame: CGRect? = nil
    }
    enum Outcome: String { case confirmed, unchanged, unavailable, unconfirmed }
    // Ethan's physical click can become visible before its event counter advances.
    // Read the level as well as the generation; Caps Lock is a setting, not a held modifier. — GPT-6.1 Sol
    struct PhysicalInput {
        let buttonsDown: [Bool]
        let modifiers: [CGEventFlags]
        var isClear: Bool {
            let held: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
            return !buttonsDown.contains(true) && modifiers.allSatisfy { $0.intersection(held).isEmpty }
        }
        static func current() -> Self {
            let states: [CGEventSourceStateID] = [.hidSystemState, .combinedSessionState]
            let buttons: [CGMouseButton] = [.left, .right, .center]
            return .init(buttonsDown: states.flatMap { state in
                buttons.map { CGEventSource.buttonState(state, button: $0) }
            }, modifiers: states.map { CGEventSource.flagsState($0) })
        }
    }
    struct Environment {
        let read: () -> Target?
        let resize: (CGSize) -> Bool
        let position: (CGPoint) -> Bool
        var permitted: () -> Bool = { true }
        var didDispatch: () -> Void = {}
        var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
        var report: (String, Target?) -> Void = { _, _ in }
        // Only a classified unreadable AX sample may remain pending. Unknown fixture
        // failures retain the existing immediate refusal. — GPT-6.1 Sol
        var readTemporarilyUnavailable: () -> Bool = { false }
    }
    let environment: Environment

    // Width uses the usable right edge and keeps vertical geometry where it fits.
    // Height keeps horizontal geometry and fits vertically; neither enters full screen. — GPT-6.1 Sol
    static func frame(fraction: Double, target: Target, dimension: Dimension = .width) -> CGRect? {
        guard fraction.isFinite, fraction > 0, fraction <= 1,
              [target.usable.minX, target.usable.minY, target.usable.width, target.usable.height,
               target.frame.minX, target.frame.minY, target.frame.width, target.frame.height].allSatisfy(\.isFinite),
              target.usable.width.isFinite, target.usable.height.isFinite,
              target.usable.width > 0, target.usable.height > 0,
              target.frame.width > 0, target.frame.height > 0 else { return nil }
        if dimension == .height {
            let height = (target.usable.height * fraction).rounded()
            guard height >= 1, target.frame.width <= target.usable.width else { return nil }
            let top = min(max(target.frame.minY, target.usable.minY), target.usable.maxY - height)
            return CGRect(x: target.frame.minX, y: top, width: target.frame.width, height: height)
        }
        let width = (target.usable.width * fraction).rounded()
        guard width >= 1 else { return nil }
        let height = min(target.frame.height, target.usable.height)
        let top = min(max(target.frame.minY, target.usable.minY), target.usable.maxY - height)
        return CGRect(x: target.usable.maxX - width, y: top, width: width, height: height)
    }

    // Revalidate the same native window and physical-input generation before each write.
    // Once a write is uncertain, stop; never retry against a replacement or another window. — GPT-6.1 Sol
    func perform(fraction: Double, dimension: Dimension = .width) -> Outcome {
        perform(requestedFrame: { Self.frame(fraction: fraction, target: $0, dimension: dimension) })
    }

    func perform(frame: CGRect) -> Outcome {
        perform(requestedFrame: { target in
            guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite),
                  frame.width > 0, frame.height > 0,
                  frame.minX >= target.usable.minX, frame.minY >= target.usable.minY,
                  frame.maxX <= target.usable.maxX, frame.maxY <= target.usable.maxY else { return nil }
            return frame
        })
    }

    private func perform(requestedFrame: (Target) -> CGRect?) -> Outcome {
        let e = environment
        // Ethan's 4 December Tall refusal logged no stage, so its guard couldn't be named.
        // Report which early check refused, with Native's reason (such as physical-input) when
        // known. Logging only; the same checks still refuse. Found and fixed by Claude Opus 5.5. — Claude Opus 5.5
        guard e.permitted() else { e.report("ineligible-before-read", nil); return .unavailable }
        guard let before = e.read() else { e.report("read-unavailable", nil); return .unavailable }
        guard let requested = requestedFrame(before) else {
            e.report("frame-unavailable", before); return .unavailable
        }
        if Self.close(before.frame, requested) {
            return before.paintedFrame.map({ Self.close($0, before.frame) }) ?? true ? .unchanged : .unconfirmed
        }
        guard e.permitted() else { e.report("ineligible-before-write", nil); return .unavailable }
        guard e.read() == before else { e.report("changed-before-write", nil); return .unavailable }
        // Native sizing can cap a growing window at the current screen edge. Move
        // it to the final anchor first, while the old smaller size fits.
        // Shrinking retains the existing size-then-position order. — GPT-6.1 Sol
        let grows = requested.width > before.frame.width || requested.height > before.frame.height
        let positionFirst = grows && !Self.close(before.frame.origin, requested.origin)
        if positionFirst {
            guard e.permitted() else { return .unavailable }
            guard e.position(requested.origin) else { return .unconfirmed }
            e.didDispatch()
            // macOS may trim the old size while moving. The next write sets an absolute
            // size, so that refit must not prevent it. Keep the original owner/input and
            // both frame channels; reject unexpected growth and verify the final plan.
            // Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol. — GPT-6.1 Sol
            guard let moved = settled(from: before, matching: {
                Self.close($0.frame.origin, requested.origin)
                    && $0.frame.width > 0 && $0.frame.width <= before.frame.width + 1
                    && $0.frame.height > 0 && $0.frame.height <= before.frame.height + 1
            }) else { e.report("move-settle-unconfirmed", nil); return .unconfirmed }
            guard e.permitted(), let rechecked = e.read(), Self.sameSnapshot(moved, rechecked) else {
                e.report("moved-recheck-unconfirmed", moved); return .unconfirmed
            }
            e.report("move-confirmed", rechecked)
        }
        if !Self.close(before.frame.size, requested.size) {
            guard e.permitted() else { e.report("ineligible-before-size", nil); return positionFirst ? .unconfirmed : .unavailable }
            guard e.resize(requested.size) else { e.report("size-write-unconfirmed", nil); return .unconfirmed }
            e.didDispatch()
        }
        let sizeDeadline = e.now() + 2
        guard let resized = settled(from: before, before: sizeDeadline, matching: { Self.close($0.frame.size, requested.size) }) else {
            e.report("size-settle-unconfirmed", nil); return .unconfirmed
        }
        if !Self.close(resized.frame.origin, requested.origin) {
            guard !positionFirst else { return .unconfirmed } // Never issue a second position after an uncertain refit.
            // The final positive read shares the SAME size-settle deadline. A temporary
            // unreadable sample never buys another window or permits a blind move. — GPT-6.1 Sol
            guard e.permitted(), settled(from: before, before: sizeDeadline,
                matching: { Self.close($0.frame.size, requested.size) }) != nil else { return .unconfirmed }
            guard e.permitted(), e.position(requested.origin) else { return .unconfirmed }
            e.didDispatch()
        }
        guard let final = settled(from: before, matching: { Self.close($0.frame, requested) }) else {
            e.report("final-settle-unconfirmed", nil); return .unconfirmed
        }
        e.report("confirmed", final)
        return .confirmed
    }

    // AX accepting a size does not mean Electron has published the new geometry yet.
    // Follow the existing bounded native-readback pattern; NEVER repeat either write.
    // Changed identity/input and unclassified missing data still refuse immediately. — GPT-6.1 Sol
    private func settled(from owner: Target, before deadline: TimeInterval? = nil, matching: (Target) -> Bool) -> Target? {
        let e = environment, limit = deadline ?? environment.now() + 2
        var last: Target?
        while true {
            guard e.permitted() else { e.report("settle-ineligible", last); return nil }
            guard let current = e.read() else {
                // Native distinguishes AX cannot-complete from a changed/unknown owner.
                // Keep only that missing sample pending inside the existing bound; never
                // repeat either setter. Found by Claude Opus 5.5. Fixed by GPT-6.1 Sol.
                guard e.readTemporarilyUnavailable(), e.now() < limit else {
                    e.report("settle-read-unavailable", last); return nil
                }
                e.pause(0.015)
                continue
            }
            guard Self.sameOwner(owner, current) else {
                e.report(owner.interaction == current.interaction ? "settle-owner-changed" : "settle-input-changed", current)
                return nil
            }
            last = current
            // A native read can itself cross the deadline. Its late success cannot
            // authorize the next write beyond this same readback boundary. — GPT-6.1 Sol
            guard e.now() <= limit else { e.report("settle-deadline", current); return nil }
            // AX acknowledgement may precede the WindowServer move animation. Growing
            // against an intermediate visible origin can still clip the requested size.
            // Reuse this same two-second bound until both services agree; never write twice. — GPT-6.1 Sol
            if matching(current), current.paintedFrame.map({ Self.close($0, current.frame) }) ?? true { return current }
            guard e.now() < limit else { e.report("settle-deadline", current); return nil }
            e.pause(0.015)
        }
    }

    private static func sameOwner(_ a: Target, _ b: Target) -> Bool {
        a.pid == b.pid && a.window == b.window && a.display == b.display
            && a.usable == b.usable && a.interaction == b.interaction
    }
    // Reuse the controller's existing one-point read tolerance without relaxing
    // process, window, display or input ownership. — GPT-6.1 Sol
    private static func sameSnapshot(_ a: Target, _ b: Target) -> Bool {
        guard sameOwner(a, b), close(a.frame, b.frame) else { return false }
        switch (a.paintedFrame, b.paintedFrame) {
        case (.some(let left), .some(let right)): return close(left, right) && close(b.frame, right)
        case (.none, .none): return true
        default: return false
        }
    }
    private static func close(_ a: CGRect, _ b: CGRect) -> Bool { close(a.origin, b.origin) && close(a.size, b.size) }
    private static func close(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) <= 1 && abs(a.y - b.y) <= 1 }
    private static func close(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1 }

    // AppKit screen metadata is snapshotted on the main thread; native AX work stays off it.
    // Use the same top-left coordinate conversion as the existing Codex draft placement. — GPT-6.1 Sol
    @MainActor static func screens() -> [(id: String, usable: CGRect)] {
        guard let primary = NSScreen.screens.first else { return [] }
        return NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
            let area = screen.visibleFrame
            return (CFUUIDCreateString(nil, uuid) as String,
                    CGRect(x: area.minX, y: primary.frame.maxY - area.maxY, width: area.width, height: area.height))
        }
    }

    // Native binding is separate from the tested plan. A missing saved display or ambiguous
    // Codex window refuses rather than moving another app or guessing a monitor. — GPT-6.1 Sol
    final class Native {
        private let pid: pid_t
        private let launched: Date
        private let executable: URL
        private let app: AXUIElement
        private let display: String
        private let displayNumber: CGDirectDisplayID
        private let displayFrame: CGRect
        private let usable: CGRect
        private var retained: AXUIElement?
        private var retainedNumber: CGWindowID?
        private var lastReadError: AXError?
        private var readErrorCount = 0
        private var permissionRefusal: String?

        init?(display requestedDisplay: String, screens: [(id: String, usable: CGRect)]) {
            guard DesktopSessionState.current == .interactive, AXIsProcessTrusted(),
                  let application = VoiceBridge.currentApplication(), let started = application.launchDate,
                  let executable = application.executableURL else { return nil }
            let app = AXUIElementCreateApplication(application.processIdentifier)
            AXUIElementSetMessagingTimeout(app, 1)
            var display = requestedDisplay
            if display.isEmpty {
                // Fresh users bind the single focused Codex window to its current display.
                // A saved display never silently falls back when disconnected. — GPT-6.1 Sol
                guard let focused = VoiceBridge.attribute(kAXFocusedWindowAttribute, app),
                      CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
                let node = unsafeBitCast(focused, to: AXUIElement.self)
                guard let raw = VoiceBridge.attribute(kAXPositionAttribute, node),
                      let size = VoiceBridge.attribute(kAXSizeAttribute, node),
                      CFGetTypeID(raw) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
                var point = CGPoint.zero, dimensions = CGSize.zero
                guard AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cgPoint, &point),
                      AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &dimensions) else { return nil }
                let center = CGPoint(x: point.x + dimensions.width / 2, y: point.y + dimensions.height / 2)
                let candidates = screens.filter { $0.usable.contains(center) }
                guard candidates.count == 1 else { return nil }
                display = candidates[0].id
            }
            guard screens.filter({ $0.id == display }).count == 1,
                  let screen = screens.first(where: { $0.id == display }),
                  let number = Self.activeDisplay(display) else { return nil }
            pid = application.processIdentifier; launched = started; self.executable = executable
            self.app = app; self.display = display; usable = screen.usable
            displayNumber = number; displayFrame = CGDisplayBounds(number)
        }
        func snapshot() -> Target? { read() }

        var environment: Environment {
            .init(read: { [self] in read() }, resize: { [self] in setSize($0) },
                  position: { [self] in setPosition($0) }, permitted: { [self] in permitted() },
                  report: { [self] stage, target in
                      var numbers: [String: Double] = ["readErrors": Double(readErrorCount)]
                      if let target {
                          numbers.merge(["window": Double(target.window), "x": target.frame.minX,
                                         "y": target.frame.minY, "width": target.frame.width, "height": target.frame.height]) { _, new in new }
                          if let painted = target.paintedFrame {
                              numbers.merge(["paintedX": painted.minX, "paintedY": painted.minY,
                                             "paintedWidth": painted.width, "paintedHeight": painted.height]) { _, new in new }
                          }
                      }
                      var info = ["stage": stage]
                      if let permissionRefusal { info["reason"] = permissionRefusal }
                      Diagnostics.shared.record("desktop.codex_width.stage", numbers: numbers, info: info)
                  }, readTemporarilyUnavailable: { [self] in lastReadError == .cannotComplete })
        }
        private func permitted() -> Bool {
            permissionRefusal = nil
            guard DesktopSessionState.current == .interactive else { permissionRefusal = "desktop"; return false }
            guard AXIsProcessTrusted() else { permissionRefusal = "accessibility"; return false }
            guard let current = VoiceBridge.currentApplication() else { permissionRefusal = "application-lookup"; return false }
            guard current.processIdentifier == pid && current.launchDate == launched && current.executableURL == executable else {
                permissionRefusal = "application-changed"; return false
            }
            guard Self.activeDisplay(display) == displayNumber, CGDisplayBounds(displayNumber) == displayFrame else {
                permissionRefusal = "display-changed"; return false
            }
            // Last native gate in read AND both setters: no cached input state, and
            // no wait/retry after a held button or modifier is observed. — GPT-6.1 Sol
            guard PhysicalInput.current().isClear else { permissionRefusal = "physical-input"; return false }
            return true
        }
        private func read() -> Target? {
            lastReadError = nil
            guard permitted(), let focused = attribute(app, kAXFocusedWindowAttribute),
                  CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
            let window = unsafeBitCast(focused, to: AXUIElement.self)
            // A positively changed window is a refusal even if its frame cannot be read.
            if let retained, !CFEqual(retained, window) { return nil }
            guard attribute(window, "AXFullScreen") as? Bool == false,
                  attribute(window, kAXMinimizedAttribute) as? Bool == false,
                  // The saved display is the destination. The exact retained Codex window
                  // may begin on another display; never substitute another window. — GPT-6.1 Sol
                  let rect = rect(window),
                  let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
            let owned = rows.filter { row in
                guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                      row[kCGWindowLayer as String] as? Int == 0 else { return false }
                return true
            }
            let number: CGWindowID
            if let retainedNumber {
                // AX reports the completed size write before WindowServer necessarily paints it.
                // Keep its already-bound window number; do not lose the right-edge write while
                // waiting for a second service to publish the same geometry. — GPT-6.1 Sol
                guard owned.filter({ $0[kCGWindowNumber as String] as? UInt32 == retainedNumber }).count == 1 else { return nil }
                number = retainedNumber
            } else {
                let matches = owned.filter { row in
                    guard let data = row[kCGWindowBounds as String] as? NSDictionary,
                          let bounds = CGRect(dictionaryRepresentation: data) else { return false }
                    return Self.sameRect(bounds, rect)
                }
                guard matches.count == 1, let matched = matches[0][kCGWindowNumber as String] as? UInt32 else { return nil }
                number = matched
            }
            guard let row = owned.first(where: { $0[kCGWindowNumber as String] as? UInt32 == number }),
                  let data = row[kCGWindowBounds as String] as? NSDictionary,
                  let painted = CGRect(dictionaryRepresentation: data) else { return nil }
            retained = window; retainedNumber = number
            return .init(pid: pid, window: number, display: display, usable: usable, frame: rect, interaction: Self.inputCounters(), paintedFrame: painted)
        }
        private func setSize(_ value: CGSize) -> Bool {
            guard permitted(), let retained else { return false }
            var size = value
            guard let encoded = AXValueCreate(.cgSize, &size) else { return false }
            return AXUIElementSetAttributeValue(retained, kAXSizeAttribute as CFString, encoded) == .success
        }
        private func setPosition(_ value: CGPoint) -> Bool {
            guard permitted(), let retained else { return false }
            var point = value
            guard let encoded = AXValueCreate(.cgPoint, &point) else { return false }
            return AXUIElementSetAttributeValue(retained, kAXPositionAttribute as CFString, encoded) == .success
        }
        private func rect(_ node: AXUIElement) -> CGRect? {
            guard let point = attribute(node, kAXPositionAttribute), let size = attribute(node, kAXSizeAttribute),
                  CFGetTypeID(point) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
            var p = CGPoint.zero, s = CGSize.zero
            guard AXValueGetValue(unsafeBitCast(point, to: AXValue.self), .cgPoint, &p),
                  AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &s) else { return nil }
            return CGRect(origin: p, size: s)
        }
        private func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(node, key as CFString, &value)
            if error != .success {
                lastReadError = error
                readErrorCount += 1
                // One detailed error per native owner; later stages carry the count.
                // A two-second unavailable interval must not flood the rotating log. — GPT-6.1 Sol
                if readErrorCount == 1 {
                    Diagnostics.shared.record("desktop.codex_width.read", numbers: ["error": Double(error.rawValue)], info: ["attribute": key])
                }
            }
            return error == .success ? value : nil
        }
        private static func sameRect(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
        }
        private static func inputCounters() -> [UInt32] {
            [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .rightMouseDragged].map {
                CGEventSource.counterForEventType(.combinedSessionState, eventType: $0)
            }
        }
        private static func activeDisplay(_ identifier: String) -> CGDirectDisplayID? {
            var ids = [CGDirectDisplayID](repeating: 0, count: 32), count: UInt32 = 0
            guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return nil }
            let matches = ids.prefix(Int(count)).filter { id in
                guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return false }
                return CFUUIDCreateString(nil, uuid) as String == identifier
            }
            return matches.count == 1 ? matches.first : nil
        }
    }
}

// One local preset record owns the saved display and observed Wide ratio. No personal display
// identity or size is shipped as a factory choice. Half works before capturing Wide. — GPT-6.1 Sol
struct CodexWidthSettings: Codable, Equatable {
    static let defaultsKey = "codexWidthSettings"
    var display = ""
    var wideFraction: Double?
    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: defaultsKey), let saved = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        return saved
    }
    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
    func fraction(for preset: CodexWidthPreset) -> Double? {
        if preset == .half { return 0.5 }
        guard let wideFraction, wideFraction.isFinite, wideFraction > 0, wideFraction <= 1 else { return nil }
        return wideFraction
    }
    static func capturing(_ target: CodexWindowWidth.Target) -> Self? {
        let fraction = target.frame.width / target.usable.width
        guard CodexWindowWidth.frame(fraction: fraction, target: target) != nil else { return nil }
        return .init(display: target.display, wideFraction: fraction)
    }
}

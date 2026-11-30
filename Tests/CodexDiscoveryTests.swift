// Inert Codex identity and real AX-collector fixtures; never query a live app. — GPT-6.1 Sol
import Foundation
import ApplicationServices

@main struct CodexDiscoveryTests {
    static func main() {
        func allowed(_ bundle: String, _ exe: String, id: String = "com.openai.codex", reported: String? = nil) -> Bool {
            VoiceBridge.isCodexApplication(bundleIdentifier: id, bundlePath: bundle,
                                          reportedExecutable: reported ?? exe, actualExecutable: exe)
        }
        precondition(allowed("/Applications/Codex.app", "/Applications/Codex.app/Contents/MacOS/Codex"))
        precondition(allowed("/Applications/ChatGPT.app", "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"))
        precondition(allowed("/Users/example/Applications/Codex.app", "/Users/example/Applications/Codex.app/Contents/MacOS/Codex"))
        precondition(!allowed("/Applications/Codex.app", "/tmp/other", id: "com.openai.codex"))
        precondition(!allowed("/Applications/Codex.app", "/Applications/Codex.app/Contents/MacOS/Codex", id: "com.example.other"))
        precondition(!allowed("/Applications/Codex.app", "/Applications/Codex.app/Contents/MacOS/Changed", reported: "/Applications/Codex.app/Contents/MacOS/Codex"))
        controlRecovery()
        windowReadEvidence()
        print("Codex discovery: standard, legacy, relocated, and rejected identity checks passed")
    }
    // Exercise the production collector with detached AX handles and injected
    // reads, not a separate retry-policy imitation. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    static func controlRecovery() {
        final class Fixture {
            let roots = (0..<3).map { AXUIElementCreateApplication(pid_t(80000 + $0 * 10)) }
            let windows = (0..<3).map { AXUIElementCreateApplication(pid_t(80001 + $0 * 10)) }
            let buttons = (0..<3).map { AXUIElementCreateApplication(pid_t(80002 + $0 * 10)) }
            var passes = 0
            var time = Date(timeIntervalSince1970: 100)
            var error: AXError = .invalidUIElement
            var secondStale = false
            var mixedTimeout = false
            var positiveFirst = false
            var positiveSecond = false
            var advanceFirst = false
            var advanceSecond = false
            var permissionLost = false
            var lifetimeChanged = false
            var lifetimeChangedAfterSecond = false
            var searchStale = false
            var recoveries: [Bool] = []
            var environment: VoiceBridge.ControlReadEnvironment {
                var e = VoiceBridge.ControlReadEnvironment()
                e.now = { self.time }
                e.allowed = { _ in !self.permissionLost || self.passes == 0 }
                e.lifetime = { _ in
                    Date(timeIntervalSince1970: (self.lifetimeChanged && self.passes > 0)
                         || (self.lifetimeChangedAfterSecond && self.passes > 1) ? 2 : 1)
                }
                e.application = { _ in self.passes += 1; return self.roots[self.passes - 1] }
                e.timeout = { _, _ in }
                e.enableUI = { _ in }
                e.recovered = { self.recoveries.append($0) }
                e.buttons = { _, _ in
                    self.passes == 1 && self.searchStale ? (.invalidUIElement, nil) : (.success, [])
                }
                e.attribute = { name, element in
                    let i = self.passes - 1
                    func isElement(_ other: AXUIElement) -> Bool { CFEqual(element, other) }
                    if isElement(self.roots[i]), name == kAXWindowsAttribute { return (.success, [self.windows[i]] as CFArray) }
                    if name == kAXRoleAttribute {
                        return (.success, (isElement(self.windows[i]) ? "AXWindow" : self.searchStale ? "AXWebArea" : "AXButton") as CFString)
                    }
                    if isElement(self.windows[i]), ["AXChildrenInNavigationOrder", kAXChildrenAttribute].contains(name) {
                        return (.success, [self.buttons[i]] as CFArray)
                    }
                    if isElement(self.buttons[i]), name == kAXParentAttribute { return (.success, self.windows[i]) }
                    if isElement(self.buttons[i]), name == kAXTitleAttribute {
                        if (i == 0 && self.advanceFirst) || (i == 1 && self.advanceSecond) { self.time = Date(timeIntervalSince1970: 103) }
                        if i == 0 && self.positiveFirst || i == 1 && self.positiveSecond { return (.success, "End voice" as CFString) }
                        if i == 0 || self.secondStale { return (self.error, nil) }
                        return (.success, "New chat" as CFString)
                    }
                    if isElement(self.buttons[i]), name == kAXDescriptionAttribute, self.mixedTimeout { return (.cannotComplete, nil) }
                    // A second bad child after a real Voice control must not
                    // replace positive presence with a different negative tree. — GPT-6.1 Sol
                    if isElement(self.buttons[i]), name == kAXHelpAttribute, self.positiveFirst { return (.invalidUIElement, nil) }
                    return (.noValue, nil)
                }
                return e
            }
            func scan(unique: Bool = false, nodeBudget: Int = 12000) -> VoiceBridge.Controls {
                VoiceBridge.voiceControls(123, requireEnd: true, maximumNodes: nodeBudget, requireUniqueEnd: unique, environment: environment)
            }
        }
        var checks = 0
        func check(_ value: @autoclosure () -> Bool) { precondition(value()); checks += 1 }
        let repaired = Fixture(); let clear = repaired.scan()
        check(clear.complete); check(repaired.passes == 2); check(repaired.recoveries == [true]); check(clear.failure.isEmpty)
        let repeated = Fixture(); repeated.secondStale = true
        check(!repeated.scan().complete); check(repeated.passes == 2); check(repeated.recoveries == [false])
        let timeout = Fixture(); timeout.error = .cannotComplete
        check(!timeout.scan().complete); check(timeout.passes == 1)
        let mixed = Fixture(); mixed.mixedTimeout = true
        check(!mixed.scan().complete); check(mixed.passes == 1)
        let positive = Fixture(); positive.positiveFirst = true
        let active = positive.scan(unique: true)
        check(active.end != nil); check(!active.complete); check(positive.passes == 1)
        let newCall = Fixture(); newCall.positiveSecond = true
        check(newCall.scan().end != nil); check(newCall.passes == 2)
        let lateFirst = Fixture(); lateFirst.advanceFirst = true
        check(!lateFirst.scan().complete); check(lateFirst.passes == 1)
        let lateSecond = Fixture(); lateSecond.advanceSecond = true
        check(!lateSecond.scan().complete); check(lateSecond.passes == 2)
        let permission = Fixture(); permission.permissionLost = true
        check(!permission.scan().complete); check(permission.passes == 1)
        let replaced = Fixture(); replaced.lifetimeChanged = true
        check(!replaced.scan().complete); check(replaced.passes == 1)
        let replacedDuringRead = Fixture(); replacedDuringRead.lifetimeChangedAfterSecond = true
        check(!replacedDuringRead.scan().complete); check(replacedDuringRead.passes == 2)
        let exhausted = Fixture()
        check(!exhausted.scan(nodeBudget: 2).complete); check(exhausted.passes == 1)
        let bounded = Fixture(); let limited = bounded.scan(nodeBudget: 3)
        check(!limited.complete); check(limited.nodes == 3)
        let search = Fixture(); search.searchStale = true
        check(search.scan().complete); check(search.passes == 2)
        print("Codex detached-control collector: \(checks) checks passed; no native reads or UI actions")
    }

    // Exercise actual collector failures without live AX reads. Found and fixed by GPT-6.1 Sol. — GPT-6.1 Sol
    static func windowReadEvidence() {
        let root = AXUIElementCreateApplication(80000)
        let cases: [(AXError, CFTypeRef?, Bool)] = [
            (.success, [] as CFArray, true),
            (.success, "malformed" as CFString, false),
            (.cannotComplete, nil, false), (.attributeUnsupported, nil, false), (.noValue, nil, false)
        ]
        for (error, value, known) in cases {
            var e = VoiceBridge.ControlReadEnvironment()
            e.allowed = { _ in true }; e.lifetime = { _ in Date(timeIntervalSince1970: 1) }
            e.now = { Date(timeIntervalSince1970: 100) }; e.application = { _ in root }
            e.timeout = { _, _ in }; e.enableUI = { _ in }; e.recovered = { _ in fatalError("No stale recovery") }
            e.attribute = { name, _ in
                if name == kAXWindowsAttribute { return (error, value) }
                if name == kAXRoleAttribute { return (.success, "AXApplication" as CFString) }
                if [kAXChildrenAttribute, "AXChildrenInNavigationOrder"].contains(name) { return (.success, [] as CFArray) }
                return (.noValue, nil)
            }
            let controls = VoiceBridge.voiceControls(123, environment: e)
            precondition(controls.windowStateKnown == known && !controls.hasWindow)
            precondition(controls.complete == known,
                         "Only a successful empty array proves no windows; failed or malformed reads stay unknown")
        }
        print("Codex window collector: five actual empty/malformed/failed read cases passed; no native reads")
    }

}

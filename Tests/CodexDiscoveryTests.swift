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
        PassiveCallAudioTests.run()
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

// The actual passive collector, with every boundary replaced. Synthetic AX
// handles are identities only; no attribute/search/permission/lifetime/timeout
// callback forwards to AX or an app. No NativeVoice/controller is constructed.
// Authored by GPT-6.1 Sol; native presentation acceptance is separate.
private enum PassiveCallAudioTests {
    private typealias Reply = (AXError, CFTypeRef?)
    private final class Fixture {
        static let names = ["root", "window", "dialog", "otherWindow", "web", "microphone", "speakers", "end",
                            "microphone2", "speakers2", "end2", "dot", "dotMicrophone", "dotSpeakers", "dotEnd", "cycle1", "cycle2"]
        var handles: [String: AXUIElement] = [:]
        var roles: [String: String] = [:]
        var labels: [String: [String: String]] = [:]
        var parents: [String: String] = [:], children: [String: [String]] = [:]
        var overrides: [String: Reply] = [:]
        var windows = ["window"], hits: [String] = []
        var time = Date(timeIntervalSince1970: 100)
        var permission = true
        var rootCalls = 0, attributeCalls = 0, searchCalls = 0, permissionCalls = 0, lifetimeCalls = 0, enableWrites = 0
        var timeoutRequests: [Float] = [], recoveries: [Bool] = []
        var onAttribute: ((Fixture, String, String) -> Void)?, onSearch: ((Fixture) -> Void)?
        let owner: String
        init(floating: Bool = false, microphoneMuted: Bool = true, speakersMuted: Bool = true) {
            owner = floating ? "dialog" : "window"
            for (index, name) in Self.names.enumerated() {
                handles[name] = AXUIElementCreateApplication(pid_t(91_000 + index))
                roles[name] = "AXButton"
            }
            roles["root"] = "AXApplication"; roles["window"] = "AXWindow"; roles["otherWindow"] = "AXWindow"
            roles["dialog"] = "AXDialog"; roles["web"] = "AXWebArea"; roles["dot"] = "AXGroup"
            roles["cycle1"] = "AXGroup"; roles["cycle2"] = "AXGroup"
            if floating { roles["microphone"] = "AXCheckBox"; roles["speakers"] = "AXCheckBox" }
            parents["window"] = "root"; parents["otherWindow"] = "root"; parents["dialog"] = "window"; parents["web"] = "window"
            children["window"] = floating ? ["dialog"] : ["microphone", "speakers", "end"]
            if floating { children["dialog"] = ["microphone", "speakers", "end"] }
            for name in ["microphone", "speakers", "end", "microphone2", "speakers2", "end2"] { parents[name] = owner }
            labels["microphone"] = [kAXTitleAttribute: microphoneMuted ? "Unmute microphone" : "Mute microphone"]
            labels["speakers"] = [kAXTitleAttribute: floating ? (speakersMuted ? "Unmute voice chat" : "Mute voice chat")
                                                        : (speakersMuted ? "Unmute speakers" : "Mute speakers")]
            labels["end"] = [kAXTitleAttribute: "End voice"]
            labels["microphone2"] = labels["microphone"]; labels["speakers2"] = labels["speakers"]; labels["end2"] = labels["end"]
            labels["dot"] = [kAXTitleAttribute: "Call controls"]
            labels["dotMicrophone"] = [kAXTitleAttribute: microphoneMuted ? "Mute microphone" : "Unmute microphone"]
            labels["dotSpeakers"] = [kAXTitleAttribute: speakersMuted ? "Mute speakers" : "Unmute speakers"]
            labels["dotEnd"] = [kAXTitleAttribute: "End voice"]
            children["dot"] = ["dotMicrophone", "dotSpeakers", "dotEnd"]
            for name in children["dot"] ?? [] { parents[name] = "dot" }
            parents["dot"] = "window"
            if floating {
                set(kAXValueAttribute, on: "microphone", .success, NSNumber(value: microphoneMuted ? 1 : 0))
                set(kAXValueAttribute, on: "speakers", .success, NSNumber(value: speakersMuted ? 1 : 0))
            }
        }
        func node(_ name: String) -> AXUIElement {
            guard let element = handles[name] else { preconditionFailure("Unknown synthetic node") }
            return element
        }
        func name(_ element: AXUIElement) -> String {
            guard let found = Self.names.first(where: { CFEqual(node($0), element) }) else {
                preconditionFailure("A nonfixture AX handle reached an injected port")
            }
            return found
        }
        func set(_ attribute: String, on node: String, _ error: AXError, _ value: CFTypeRef?) {
            overrides[node + "|" + attribute] = (error, value)
        }
        func search(_ names: [String]) {
            children["window"] = ["web"]; hits = names
            for name in ["microphone", "speakers", "end", "dot"] { parents[name] = "web" }
        }
        var environment: VoiceBridge.ControlReadEnvironment {
            var e = VoiceBridge.ControlReadEnvironment()
            e.now = { self.time }
            e.allowed = { pid in precondition(pid == 123); self.permissionCalls += 1; return self.permission }
            e.lifetime = { pid in precondition(pid == 123); self.lifetimeCalls += 1; return Date(timeIntervalSince1970: 1) }
            e.application = { pid in precondition(pid == 123); self.rootCalls += 1; return self.node("root") }
            e.timeout = { element, amount in _ = self.name(element); self.timeoutRequests.append(amount) }
            e.enableUI = { _ in self.enableWrites += 1; preconditionFailure("Passive audio discovery must not enable or write UI") }
            e.recovered = { self.recoveries.append($0) }
            e.buttons = { element, limit in
                _ = self.name(element); precondition(limit > 0 && limit <= 1000)
                self.searchCalls += 1; self.onSearch?(self)
                return (.success, self.hits.map(self.node))
            }
            e.attribute = { attribute, element in
                let name = self.name(element)
                self.attributeCalls += 1; self.onAttribute?(self, name, attribute)
                if let value = self.overrides[name + "|" + attribute] { return value }
                if name == "root", attribute == kAXWindowsAttribute { return (.success, self.windows.map(self.node) as CFArray) }
                if attribute == kAXRoleAttribute { return (.success, (self.roles[name] ?? "AXUnknown") as CFString) }
                if let label = self.labels[name]?[attribute] { return (.success, label as CFString) }
                if attribute == kAXParentAttribute, let parent = self.parents[name] { return (.success, self.node(parent)) }
                if [kAXChildrenAttribute, "AXChildrenInNavigationOrder"].contains(attribute) {
                    return (.success, (self.children[name] ?? []).map(self.node) as CFArray)
                }
                if attribute == kAXEnabledAttribute { return (.success, NSNumber(value: true)) }
                if attribute == "AXHidden" { return (.success, NSNumber(value: false)) }
                if attribute == kAXValueAttribute { return (.attributeUnsupported, nil) }
                return (.noValue, nil)
            }
            return e
        }
        func read(budget: TimeInterval = 0.4, pid: pid_t? = 123) -> VoiceBridge.CallAudioState {
            let result = VoiceBridge.callAudioState(pid, budget: budget, environment: environment)
            precondition(enableWrites == 0)
            precondition(timeoutRequests.allSatisfy { $0 > 0 && $0 <= Float(max(0, min(budget, 2))) + 0.000001 },
                         "Every fake IPC timeout stays inside the original caller budget")
            return result
        }
        func assertOwner(_ state: VoiceBridge.CallAudioState) {
            precondition(state.endAvailable && state.endControl == .init(element: node("end")))
            precondition(state.surfaceControl == .init(element: node(owner)))
            precondition(permissionCalls > 0 && lifetimeCalls > 0 && rootCalls > 0 && attributeCalls > 0 && !timeoutRequests.isEmpty)
        }
    }

    static func run() {
        let counts = [mainAndFloating(), optionalMetadata(), independentUnknowns(), endFailures(),
                      ownerAndDuplicateFailures(), dotExclusion(), malformedParentsAndScopes(), deadlinesAndPermissions()]
        let total = counts.reduce(0, +)
        precondition(total == 135, "Every declared passive Chat collector case must execute")
        print("Passed \(total) passive Chat audio collector fixtures; every AX/app port was injected and no UI write ran")
    }
    private static func unknown(_ state: VoiceBridge.CallAudioState) {
        precondition(!state.endAvailable && state.microphoneMuted == nil && state.speakersMuted == nil)
        precondition(state.microphoneControl == nil && state.speakerControl == nil && state.endControl == nil && state.surfaceControl == nil)
    }
    private static func channelUnknown(_ state: VoiceBridge.CallAudioState, _ name: String) {
        precondition(state.endAvailable && state.endControl != nil && state.surfaceControl != nil)
        if name == "microphone" {
            precondition(state.microphoneMuted == nil && state.microphoneControl == nil && state.speakersMuted == true && state.speakerControl != nil)
        } else {
            precondition(state.speakersMuted == nil && state.speakerControl == nil && state.microphoneMuted == true && state.microphoneControl != nil)
        }
    }
    private static func mainAndFloating() -> Int {
        var cases = 0
        for floating in [false, true] {
            for microphone in [false, true] {
                for speakers in [false, true] {
                    let f = Fixture(floating: floating, microphoneMuted: microphone, speakersMuted: speakers)
                    let state = f.read(); f.assertOwner(state)
                    precondition(state.microphoneMuted == microphone && state.speakersMuted == speakers)
                    precondition(state.microphoneControl == .init(element: f.node("microphone")) && state.speakerControl == .init(element: f.node("speakers")))
                    cases += 1
                }
            }
        }
        let searched = Fixture(); searched.search(["microphone", "speakers", "end"])
        let found = searched.read(); searched.assertOwner(found)
        precondition(found.microphoneMuted == true && found.speakersMuted == true && searched.searchCalls == 1)
        return cases + 1
    }
    private static func optionalMetadata() -> Int {
        var cases = 0
        let optionalHidden: [Reply] = [(.attributeUnsupported, nil), (.noValue, nil), (.success, NSNumber(value: false))]
        for floating in [false, true] {
            for hidden in optionalHidden {
                let f = Fixture(floating: floating)
                for name in ["microphone", "speakers", "end"] { f.set("AXHidden", on: name, hidden.0, hidden.1) }
                let state = f.read(); f.assertOwner(state)
                precondition(state.microphoneMuted == true && state.speakersMuted == true)
                cases += 1
            }
        }
        for muted in [false, true] {
            let f = Fixture(microphoneMuted: muted, speakersMuted: muted)
            for name in ["microphone", "speakers"] { f.set(kAXValueAttribute, on: name, .success, NSNumber(value: muted ? 1 : 0)) }
            let state = f.read(); f.assertOwner(state)
            precondition(state.microphoneMuted == muted && state.speakersMuted == muted)
            cases += 1
        }
        let missingButtonValue = Fixture()
        for name in ["microphone", "speakers"] { missingButtonValue.set(kAXValueAttribute, on: name, .noValue, nil) }
        let state = missingButtonValue.read(); missingButtonValue.assertOwner(state)
        precondition(state.microphoneMuted == true && state.speakersMuted == true)
        cases += 1
        // Actual Codex33981 AXButtons return success + an empty string for AXValue;
        // the exact action label carries their state. Check both directions without keys.
        for muted in [false, true] {
            let f = Fixture(microphoneMuted: muted, speakersMuted: muted)
            for name in ["microphone", "speakers"] { f.set(kAXValueAttribute, on: name, .success, "" as CFString) }
            let value = f.read(); f.assertOwner(value)
            precondition(value.microphoneMuted == muted && value.speakersMuted == muted)
            cases += 1
        }
        return cases
    }
    private static let badEnabled: [Reply] = [(.success, NSNumber(value: false)), (.success, "true" as CFString),
        (.success, NSNumber(value: 2)), (.success, [NSNumber(value: 1)] as CFArray),
        (.success, nil), (.noValue, nil), (.attributeUnsupported, nil), (.cannotComplete, nil)]
    private static let badHidden: [Reply] = [(.success, NSNumber(value: true)), (.success, "false" as CFString),
        (.success, NSNumber(value: 2)), (.success, [NSNumber(value: 0)] as CFArray), (.success, nil), (.cannotComplete, nil), (.invalidUIElement, nil)]
    private static let badValue: [Reply] = [(.success, NSNumber(value: 0)), (.success, NSNumber(value: 2)),
        (.success, NSNumber(value: 0.5)), (.success, "1" as CFString), (.success, [NSNumber(value: 1)] as CFArray),
        (.success, nil), (.success, "" as CFString), (.attributeUnsupported, nil), (.noValue, nil), (.cannotComplete, nil)]
    private static let badRoles: [Reply] = [(.success, "AXStaticText" as CFString), (.success, NSNumber(value: 1)), (.noValue, nil)]
    private static func independentUnknowns() -> Int {
        var cases = 0
        for name in ["microphone", "speakers"] {
            let absent = Fixture(); absent.labels[name] = [:]
            channelUnknown(absent.read(), name); cases += 1
            for (attribute, values) in [(kAXEnabledAttribute, badEnabled), ("AXHidden", badHidden)] {
                for value in values {
                    let f = Fixture(); f.set(attribute, on: name, value.0, value.1)
                    channelUnknown(f.read(), name); cases += 1
                }
            }
            for role in badRoles {
                let f = Fixture(); f.set(kAXRoleAttribute, on: name, role.0, role.1)
                channelUnknown(f.read(), name); cases += 1
            }
            for value in badValue {
                let f = Fixture(floating: true); f.set(kAXValueAttribute, on: name, value.0, value.1)
                channelUnknown(f.read(), name); cases += 1
            }
            let oppositeValue = Fixture(); oppositeValue.set(kAXValueAttribute, on: name, .success, NSNumber(value: 0))
            channelUnknown(oppositeValue.read(), name); cases += 1
            let malformedButtonValue = Fixture(); malformedButtonValue.set(kAXValueAttribute, on: name, .success, nil)
            channelUnknown(malformedButtonValue.read(), name); cases += 1
            let contraryLabel = Fixture()
            contraryLabel.labels[name]?[kAXDescriptionAttribute] = name == "microphone" ? "Mute microphone" : "Mute speakers"
            channelUnknown(contraryLabel.read(), name); cases += 1
        }
        return cases
    }
    private static func endFailures() -> Int {
        var cases = 0
        for (attribute, values) in [(kAXEnabledAttribute, badEnabled), ("AXHidden", badHidden),
                                  (kAXRoleAttribute, badRoles)] {
            for value in values {
                let f = Fixture(); f.set(attribute, on: "end", value.0, value.1)
                unknown(f.read()); cases += 1
            }
        }
        return cases
    }
    private static func ownerAndDuplicateFailures() -> Int {
        var cases = 0
        let same = Fixture()
        same.children["window"] = ["microphone", "end"]
        same.labels["microphone"]?[kAXDescriptionAttribute] = "Unmute speakers"
        let shared = same.read()
        precondition(shared.endAvailable && shared.microphoneMuted == nil && shared.speakersMuted == nil)
        precondition(shared.microphoneControl == nil && shared.speakerControl == nil)
        cases += 1
        for names in [["microphone"], ["speakers"], ["microphone", "speakers"]] {
            let f = Fixture(); f.windows.append("otherWindow")
            f.children["window"] = ["microphone", "speakers", "end"].filter { !names.contains($0) }
            f.children["otherWindow"] = names
            for name in names { f.parents[name] = "otherWindow" }
            let state = f.read()
            if names.count == 1 { channelUnknown(state, names[0]) }
            else {
                precondition(state.endAvailable && state.microphoneMuted == nil && state.speakersMuted == nil)
                precondition(state.microphoneControl == nil && state.speakerControl == nil)
            }
            cases += 1
        }
        for name in ["microphone", "speakers", "end"] {
            let f = Fixture(); f.children["window", default: []].append(name + "2")
            let state = f.read()
            if name == "end" { unknown(state) } else { channelUnknown(state, name) }
            cases += 1
        }
        let repeatedObject = Fixture(); repeatedObject.children["window"] = ["microphone", "microphone", "speakers", "end"]
        let state = repeatedObject.read(); repeatedObject.assertOwner(state)
        precondition(state.microphoneMuted == true && state.speakersMuted == true)
        return cases + 1
    }
    private static func dotExclusion() -> Int {
        let onlyDot = Fixture(); onlyDot.search(["dotMicrophone", "dotSpeakers", "dotEnd"])
        unknown(onlyDot.read())
        let mixed = Fixture(); mixed.search(["microphone", "speakers", "end", "dotMicrophone", "dotSpeakers", "dotEnd"])
        let state = mixed.read(); mixed.assertOwner(state)
        precondition(state.microphoneMuted == true && state.speakersMuted == true, "Dot labels cannot contradict or replace native Voice controls")
        var cases = 2
        for (error, value): (AXError, CFTypeRef?) in [(.cannotComplete, nil), (.failure, nil), (.success, NSNumber(value: 1))] {
            for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
                let f = Fixture(); f.search(["dotMicrophone", "speakers", "end"])
                f.labels["dot"] = [:]
                f.set(attribute, on: "dot", error, value)
                let state = f.read()
                precondition(state.microphoneControl == nil && state.microphoneMuted == nil,
                             "Unreadable or malformed group identity cannot promote a Dot microphone into Voice")
                cases += 1
            }
        }
        let checkboxEnd = Fixture()
        checkboxEnd.roles["end"] = "AXCheckBox"
        checkboxEnd.set(kAXValueAttribute, on: "end", .success, NSNumber(value: 0))
        unknown(checkboxEnd.read()); cases += 1
        return cases
    }
    private static func malformedParentsAndScopes() -> Int {
        var cases = 0
        let malformed: [CFTypeRef] = ["malformed" as CFString, [NSNumber(value: 1)] as CFArray]
        for parent in malformed {
            let f = Fixture(); f.set(kAXParentAttribute, on: "microphone", .success, parent)
            unknown(f.read()); cases += 1
        }
        for name in ["microphone", "end"] {
            let f = Fixture(); f.parents[name] = "cycle1"; f.parents["cycle1"] = "cycle2"; f.parents["cycle2"] = "cycle1"
            unknown(f.read()); cases += 1
        }
        let unscoped = Fixture(); unscoped.windows = []; unscoped.children["root"] = ["microphone", "speakers", "end"]
        for name in ["microphone", "speakers", "end"] { unscoped.parents[name] = "root" }
        unknown(unscoped.read()); cases += 1
        let badWindows = Fixture(); badWindows.set(kAXWindowsAttribute, on: "root", .success, "malformed" as CFString)
        unknown(badWindows.read()); cases += 1
        // Keep the collector's first scoping pass valid, then break only final
        // projection. A same-call End does not excuse a newly malformed/cyclic
        // or application-wide parent for one channel. — GPT-6.1 Sol
        for parent in malformed {
            let f = Fixture()
            f.onAttribute = { value, name, attribute in
                if name == "end" && attribute == kAXEnabledAttribute {
                    value.set(kAXParentAttribute, on: "microphone", .success, parent)
                }
            }
            channelUnknown(f.read(), "microphone"); cases += 1
        }
        for parent in ["cycle1", "root"] {
            let f = Fixture()
            f.parents["cycle1"] = "cycle2"; f.parents["cycle2"] = "cycle1"
            f.onAttribute = { value, name, attribute in
                if name == "end" && attribute == kAXEnabledAttribute { value.parents["microphone"] = parent }
            }
            channelUnknown(f.read(), "microphone"); cases += 1
        }
        return cases
    }
    private static func deadlinesAndPermissions() -> Int {
        var cases = 0
        for name in ["microphone", "end"] {
            let f = Fixture()
            f.onAttribute = { value, node, attribute in
                if node == name && attribute == kAXEnabledAttribute { value.time = Date(timeIntervalSince1970: 101) }
            }
            unknown(f.read(budget: 0.2)); cases += 1
        }
        let search = Fixture(); search.search(["microphone", "speakers", "end"])
        search.onSearch = { $0.time = Date(timeIntervalSince1970: 101) }
        unknown(search.read(budget: 0.2)); precondition(search.searchCalls == 1); cases += 1
        let expired = Fixture(); unknown(expired.read(budget: 0)); precondition(expired.attributeCalls == 0); cases += 1
        let denied = Fixture(); denied.permission = false
        unknown(denied.read()); precondition(denied.rootCalls == 0 && denied.attributeCalls == 0); cases += 1
        let absent = Fixture(); unknown(absent.read(pid: nil)); precondition(absent.rootCalls == 0 && absent.attributeCalls == 0)
        return cases + 1
    }
}

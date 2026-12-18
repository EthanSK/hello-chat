// Run from the repository root with Xcode's own parser. No app launch or package dependencies.
// host="$(dirname "$(dirname "$(xcrun --find swiftc)")")/lib/swift/host"
// xcrun swift -I "$host" -L "$host" -Xlinker -rpath -Xlinker "$host" Tests/ControlHelpAudit.swift [--list]
//
// Ethan's "every button and everything" pass includes controls inside menus, sheets and
// disabled states. Source coverage can't prove real hover, scrolling or the quality of the copy.
// Check those separately in the running app. — GPT-6.3 Astra
import Foundation
import SwiftParser
import SwiftSyntax

private final class ControlAudit: SyntaxVisitor {
    let names: Set<String> = [
        "Button", "Toggle", "Picker", "Menu", "DisclosureGroup", "Link", "List",
        "TextField", "SecureField", "TextEditor", "Slider", "Stepper", "ColorPicker", "DatePicker"
    ]
    let positions: SourceLocationConverter
    var count = 0
    var failures = 0

    init(_ tree: SourceFileSyntax, file: String) {
        positions = SourceLocationConverter(fileName: file, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard let name = node.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text,
              names.contains(name) else { return .visitChildren }
        // The custom toggle style forwards a caller that owns its help.
        if name == "Toggle", node.arguments.trimmedDescription == "configuration" { return .visitChildren }
        count += 1
        let position = positions.location(for: node.positionAfterSkippingLeadingTrivia)
        let label = "\(position.file):\(position.line) \(name)"
        // Walk this expression's own modifiers. A child or neighbour's help never counts.
        var call = node
        var help: ExprSyntax?
        var disabled = false
        while let member = call.parent?.as(MemberAccessExprSyntax.self),
              let modifier = member.parent?.as(FunctionCallExprSyntax.self) {
            switch member.declName.baseName.text {
            case "help": help = modifier.arguments.first?.expression
            case "disabled": disabled = true
            default: break
            }
            call = modifier
        }
        if help == nil || help?.trimmedDescription == "\"\"" {
            print("\(label) needs help")
            failures += 1
        } else if disabled && help?.is(StringLiteralExprSyntax.self) == true {
            print("\(label) needs a reason when disabled")
            failures += 1
        } else if CommandLine.arguments.contains("--list") {
            print("\(label) \(help?.trimmedDescription ?? "")")
        }
        return .visitChildren
    }
}

let directory = URL(fileURLWithPath: "Sources", isDirectory: true)
let paths = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
var total = 0, missing = 0
for path in paths.sorted(by: { $0.path < $1.path }) where path.pathExtension == "swift" {
    let source = try String(contentsOf: path, encoding: .utf8)
    guard source.contains("import SwiftUI") else { continue }
    let tree = Parser.parse(source: source)
    let audit = ControlAudit(tree, file: path.lastPathComponent)
    audit.walk(tree)
    total += audit.count
    missing += audit.failures
}
print("\(total) SwiftUI control declarations checked, \(missing) help issues.")
if missing > 0 || total == 0 { exit(1) }

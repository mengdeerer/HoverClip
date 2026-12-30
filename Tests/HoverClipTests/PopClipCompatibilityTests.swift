#if canImport(Testing)
import Testing
import Foundation
import AppKit
import Yams
@testable import HoverClipCore

@Suite("PopClip Compatibility, Security & Hardening")
struct PopClipCompatibilityTests {

    @Test("Yams parses PopClip Formatting Config.yaml")
    func testYamsParsesPopClipFormattingYAML() throws {
        let yaml = """
        name: Formatting
        identifier: com.pilotmoon.popclip.extension.formatting
        description: Bold, italic and underline.
        popclip version: 4151
        icon: symbol:bold.italic.underline
        stayVisible: true
        actions:
          - title: Bold
            icon: symbol:bold
            keyCombo: command b
            requirements: [cut, formatting, option-bold=1]
        options:
          - identifier: bold
            label: Bold
            type: boolean
        """

        let parsed = try #require(try Yams.load(yaml: yaml) as? [String: Any])
        #expect(parsed["name"] as? String == "Formatting")
        #expect(parsed["stayVisible"] as? Bool == true)
    }

    @Test("KeyCombo parser handles literal plus and rejects multi-key ambiguity")
    func testKeyComboParsing() {
        #expect(PasteboardGuard.parsePopClipKeyCombo("control command H") != nil)
        #expect(PasteboardGuard.parsePopClipKeyCombo("command control +") != nil)
        #expect(PasteboardGuard.parsePopClipKeyCombo("cmd++") != nil)
        #expect(PasteboardGuard.parsePopClipKeyCombo("command a b") == nil)
    }

    @Test("Strict RFC 3986 query encoding and single-pass template substitution")
    func testEncodingAndSinglePassSubstitution() {
        #expect(PopClipActionRunner.encodeQueryComponent("C++ & A=B") == "C%2B%2B%20%26%20A%3DB")

        let out = PopClipActionRunner.singlePassSubstitute(
            template: "say \"{popclip text}\" & \"{popclip option secret}\"",
            replacements: [
                "{popclip text}": "{popclip option secret}",
                "{popclip option secret}": "SECRET_VAL"
            ]
        )
        #expect(out == "say \"{popclip option secret}\" & \"SECRET_VAL\"")
    }

    @Test("SafePathResolver blocks path traversal")
    func testSafePathResolver() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hc_safe_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        #expect(SafePathResolver.resolveInside(root: tmp, relativePath: "action.js") != nil)
        #expect(SafePathResolver.resolveInside(root: tmp, relativePath: "../../etc/passwd") == nil)
    }

    @MainActor
    @Test("Singular action dict parses to keyCombo")
    func testSingularActionDict() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hc_sing_\(UUID().uuidString).popclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let yaml = """
        name: Singular Action
        identifier: com.hoverclip.test.singular
        action:
          title: Bold
          keyCombo: command b
        """
        try yaml.write(to: tmp.appendingPathComponent("Config.yaml"), atomically: true, encoding: .utf8)
        let parsed = try #require(PopClipExtensionManager.parseExtensionBundle(at: tmp, source: .hoverClipLocal, defaultEnabled: true))
        #expect(parsed.actions.count == 1)
        if case .keyCombo(let kc) = parsed.actions[0].kind {
            #expect(kc == "command b")
        } else {
            Issue.record("Expected keyCombo action")
        }
    }

    @Test("JavaScriptRuntime enforces URL scheme filter and deadline timeout")
    func testJavaScriptRuntime() async {
        let ctx = SelectionContext(
            text: "hello hoverclip",
            html: nil,
            selectionRect: nil,
            mouseLocation: .zero,
            appName: "TestApp",
            bundleIdentifier: "com.test.app",
            pid: 1,
            isEditable: true,
            supportsFormatting: false,
            browserURL: "https://example.com/page",
            extractionMethod: .accessibilityDirect,
            extractionTimeMs: 1,
            triggerReason: "test",
            timestamp: Date()
        )

        let r1 = await JavaScriptRuntime.execute(
            code: "return popclip.input.text.toUpperCase();",
            isModule: false,
            bundleURL: URL(fileURLWithPath: "/tmp"),
            context: ctx,
            matchedText: ctx.text,
            options: [:]
        )
        #expect(r1.returnValue == "HELLO HOVERCLIP")

        let r2 = await JavaScriptRuntime.execute(
            code: "await fetch('file:///etc/passwd'); return 'BAD';",
            isModule: false,
            bundleURL: URL(fileURLWithPath: "/tmp"),
            context: ctx,
            matchedText: ctx.text,
            options: [:]
        )
        if case .failure = r2.result {
            // expected
        } else {
            Issue.record("Expected file:// fetch rejection")
        }

        let r3 = await JavaScriptRuntime.execute(
            code: "await new Promise(() => {});",
            isModule: false,
            bundleURL: URL(fileURLWithPath: "/tmp"),
            context: ctx,
            matchedText: ctx.text,
            options: [:],
            timeoutSeconds: 0.12
        )
        if case .failure = r3.result {
            // expected timeout
        } else {
            Issue.record("Expected timeout failure")
        }
    }
}
#endif

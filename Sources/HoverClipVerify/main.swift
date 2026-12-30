import Foundation
import AppKit
import Yams
import HoverClipCore

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("❌ FAIL: \(message)\n", stderr)
        exit(1)
    }
    print("✅ PASS: \(message)")
}

@main
struct HoverClipVerify {
    static func main() async {
        do {
            try await runAll()
            print("\n🎉 All HoverClip compatibility, security & hardening verifications passed!")
        } catch {
            fputs("❌ Unhandled error: \(error)\n", stderr)
            exit(1)
        }
    }

    static func runAll() async throws {
        // 1. Yams parsing of extension YAML config
        let yaml = """
        name: Formatting
        identifier: com.hoverclip.test.formatting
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
        let parsedYAML = try Yams.load(yaml: yaml) as? [String: Any]
        check(parsedYAML?["name"] as? String == "Formatting", "Yams parses extension Config.yaml")
        check(parsedYAML?["stayVisible"] as? Bool == true, "Yams parses stayVisible boolean")

        // 2. KeyCombo parser (including literal '+' key & rejecting ambiguous multi-key strings)
        for combo in [
            "control command H", "shift command H", "shift command L", "shift command U",
            "option shift command 1", "shift command e", "command b", "command i", "command u",
            "command control +", "cmd++"
        ] {
            check(PasteboardGuard.parsePopClipKeyCombo(combo) != nil, "KeyCombo parsed: \(combo)")
        }
        check(PasteboardGuard.parsePopClipKeyCombo("command a b") == nil, "Ambiguous multi-key combo rejected")

        // 3. Strict RFC 3986 query component encoding (C++ & A=B)
        let encoded = PopClipActionRunner.encodeQueryComponent("C++ & A=B")
        check(encoded == "C%2B%2B%20%26%20A%3DB", "URL component encoding preserves +, &, = semantics (\(encoded))")

        // 4. Single-pass AppleScript template substitution (blocks second-pass secret injection!)
        let singlePass = PopClipActionRunner.singlePassSubstitute(
            template: "say \"{popclip text}\" & \"{popclip option secret}\"",
            replacements: [
                "{popclip text}": "{popclip option secret}",
                "{popclip option secret}": "TOP_SECRET_VALUE"
            ]
        )
        check(singlePass == "say \"{popclip option secret}\" & \"TOP_SECRET_VALUE\"",
              "Single-pass substitution prevents selected text from expanding secret option")

        // 5. SafePathResolver blocks path traversal
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("hc_safe_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        check(SafePathResolver.resolveInside(root: tmpRoot, relativePath: "action.js") != nil, "SafePathResolver permits bundle-local file")
        check(SafePathResolver.resolveInside(root: tmpRoot, relativePath: "../../etc/passwd") == nil, "SafePathResolver blocks ../ traversal")

        // 6. NativePopupMerger symbol inference
        check(NativePopupMerger.inferSymbol(for: "Bold") == "bold", "NativePopupMerger infers Bold")
        check(NativePopupMerger.inferSymbol(for: "加粗") == "bold", "NativePopupMerger infers 加粗")
        check(NativePopupMerger.inferSymbol(for: "批注") == "text.bubble", "NativePopupMerger infers 批注")

        // 7. Synthetic clean-room .hoverclipext bundles (YAML, JSON+AppleScript, Plist dynamic wordcount, singular action:)
        let fixtureRoot = FileManager.default.temporaryDirectory.appendingPathComponent("hc_fixtures_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }

        // 7a. Singular action YAML
        let singularBundle = fixtureRoot.appendingPathComponent("singular.hoverclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: singularBundle, withIntermediateDirectories: true)
        try """
        name: Singular Action Test
        identifier: com.hoverclip.test.singular
        action:
          title: Bold Key
          keyCombo: command b
        """.write(to: singularBundle.appendingPathComponent("Config.yaml"), atomically: true, encoding: .utf8)

        let singularParsed = await MainActor.run {
            PopClipExtensionManager.parseExtensionBundle(at: singularBundle, source: .hoverClipLocal, defaultEnabled: true)
        }
        check(singularParsed?.actions.count == 1, "Singular `action:` mapping parsed")
        if case .keyCombo(let kc) = singularParsed?.actions.first?.kind {
            check(kc == "command b", "Singular `action:` resolves to keyCombo")
        } else {
            check(false, "Singular `action:` should resolve to keyCombo")
        }

        // 7b. JSON priority over stub Plist + AppleScript file binding
        let jsonBundle = fixtureRoot.appendingPathComponent("translate.popclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: jsonBundle, withIntermediateDirectories: true)
        try "return \"{popclip text}\"".write(to: jsonBundle.appendingPathComponent("run.applescript"), atomically: true, encoding: .utf8)
        try """
        {
          "name": "Translate Fixture",
          "identifier": "com.hoverclip.test.translate",
          "applescriptFile": "run.applescript"
        }
        """.write(to: jsonBundle.appendingPathComponent("Config.json"), atomically: true, encoding: .utf8)
        let stubPlist = try PropertyListSerialization.data(fromPropertyList: ["Extension Name": "Stub"], format: .xml, options: 0)
        try stubPlist.write(to: jsonBundle.appendingPathComponent("Config.plist"))

        let jsonParsed = await MainActor.run {
            PopClipExtensionManager.parseExtensionBundle(at: jsonBundle, source: .hoverClipLocal, defaultEnabled: true)
        }
        check(jsonParsed?.configFormat == "JSON", "Config.json takes priority over stub Config.plist")
        if case .appleScript(_, let f) = jsonParsed?.actions.first?.kind {
            check(f?.lastPathComponent == "run.applescript", "JSON extension binds local AppleScript file")
        } else {
            check(false, "Expected AppleScript action")
        }

        // 7c. Legacy Plist with localized dictionary & dynamic wordcount
        let plistBundle = fixtureRoot.appendingPathComponent("wordcount.popclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: plistBundle, withIntermediateDirectories: true)
        let wcPlistObj: [String: Any] = [
            "Extension Identifier": "com.hoverclip.test.wordcount",
            "Extension Name": ["en": "Word Count", "zh-Hans": "字数统计"],
            "Actions": [["Title": ["en": "{popclip wordcount} Words"]]]
        ]
        let wcData = try PropertyListSerialization.data(fromPropertyList: wcPlistObj, format: .xml, options: 0)
        try wcData.write(to: plistBundle.appendingPathComponent("Config.plist"))
        let wcParsed = await MainActor.run {
            PopClipExtensionManager.parseExtensionBundle(at: plistBundle, source: .hoverClipLocal, defaultEnabled: true)
        }
        check(wcParsed?.configFormat == "Plist" && wcParsed?.actions.count == 1, "Legacy Config.plist parsed cleanly")

        // 7d. CJK + Latin word count check
        let sampleCtx = SelectionContext(
            text: "Hello HoverClip 世界",
            html: nil,
            selectionRect: CGRect(x: 400, y: 500, width: 140, height: 22),
            mouseLocation: CGPoint(x: 540, y: 500),
            appName: "TestEditor",
            bundleIdentifier: "com.test.editor",
            pid: 99999,
            isEditable: true,
            supportsFormatting: true,
            browserURL: nil,
            extractionMethod: .accessibilityDirect,
            extractionTimeMs: 2.5,
            triggerReason: "verify",
            timestamp: Date()
        )
        check(sampleCtx.wordCount == 4, "CJK+Latin wordCount('Hello HoverClip 世界') == 4")

        // 8. JavaScriptRuntime (inline, async Promise, CommonJS module, blocked non-HTTP fetch, real deadline timeout)
        let jsCtx = SelectionContext(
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
            triggerReason: "verify",
            timestamp: Date()
        )
        let r1 = await JavaScriptRuntime.execute(
            code: "return popclip.input.text.toUpperCase() + ':' + popclip.options.suffix;",
            isModule: false,
            bundleURL: tmpRoot,
            context: jsCtx,
            matchedText: jsCtx.text,
            options: ["suffix": "OK"]
        )
        check(r1.returnValue == "HELLO HOVERCLIP:OK", "JS inline snippet + options works")

        let r2 = await JavaScriptRuntime.execute(
            code: "const v = await Promise.resolve(popclip.context.browserUrl); popclip.showText('URL=' + v);",
            isModule: false,
            bundleURL: tmpRoot,
            context: jsCtx,
            matchedText: jsCtx.text,
            options: [:]
        )
        if case .text(let shown) = r2.result {
            check(shown == "URL=https://example.com/page", "JS async Promise + showText works")
        } else {
            check(false, "Expected .text result from async JS")
        }

        let r3 = await JavaScriptRuntime.execute(
            code: "exports.action = async (input, options) => input.text.split(' ').length + ':' + options.tag;",
            isModule: true,
            bundleURL: tmpRoot,
            context: jsCtx,
            matchedText: jsCtx.text,
            options: ["tag": "mod"]
        )
        check(r3.returnValue == "2:mod", "JS CommonJS module export works")

        let r4 = await JavaScriptRuntime.execute(
            code: "await fetch('file:///etc/passwd'); return 'BAD';",
            isModule: false,
            bundleURL: tmpRoot,
            context: jsCtx,
            matchedText: jsCtx.text,
            options: [:]
        )
        if case .failure = r4.result {
            check(true, "JS fetch blocks file:// URL scheme")
        } else {
            check(false, "JS fetch should reject file:// URLs")
        }

        let r5 = await JavaScriptRuntime.execute(
            code: "await new Promise(() => {});",
            isModule: false,
            bundleURL: tmpRoot,
            context: jsCtx,
            matchedText: jsCtx.text,
            options: [:],
            timeoutSeconds: 0.12
        )
        if case .failure(let msg) = r5.result {
            check(msg.contains("超时"), "JS runtime enforces wall-clock deadline timeout (\(msg))")
        } else {
            check(false, "JS hanging Promise should time out")
        }
    }
}

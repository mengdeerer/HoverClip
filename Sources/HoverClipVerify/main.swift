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

        // 9. Large selection (~75,000 CJK chars = 225KB) must not trigger E2BIG in shellScript runner
        let bigBundle = fixtureRoot.appendingPathComponent("big_stdin.hoverclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: bigBundle, withIntermediateDirectories: true)
        try """
        import os, sys
        t = os.environ.get("POPCLIP_TEXT") or sys.stdin.read()
        print(len(t))
        """.write(to: bigBundle.appendingPathComponent("len.py"), atomically: true, encoding: .utf8)
        try """
        name: Big Stdin Test
        identifier: com.hoverclip.test.big
        action:
          title: Big Stdin
          scriptInterpreter: /usr/bin/python3
          shellScriptFile: len.py
          after: show-result
        """.write(to: bigBundle.appendingPathComponent("Config.yaml"), atomically: true, encoding: .utf8)

        guard let bigExt = await MainActor.run(body: {
            PopClipExtensionManager.parseExtensionBundle(at: bigBundle, source: .hoverClipLocal, defaultEnabled: true)
        }), let bigAction = bigExt.actions.first else {
            check(false, "Big Stdin fixture bundle failed to parse")
            return
        }

        let bigText = String(repeating: "测", count: 75_000)
        let bigCtx = SelectionContext(
            text: bigText,
            html: nil,
            selectionRect: nil,
            mouseLocation: .zero,
            appName: "TestApp",
            bundleIdentifier: "com.test.app",
            pid: 1,
            isEditable: false,
            supportsFormatting: false,
            browserURL: nil,
            extractionMethod: .accessibilityDirect,
            extractionTimeMs: 1,
            triggerReason: "verify",
            timestamp: Date()
        )
        let bigRes = await PopClipActionRunner.run(
            action: bigAction,
            ext: bigExt,
            context: bigCtx,
            matchedText: bigText,
            renderedTitle: "Big Stdin",
            options: [:]
        )
        if case .text(let lenStr) = bigRes {
            check(lenStr == "75000", "Shell runner avoids E2BIG on 75,000 CJK chars via stdin fallback (\(lenStr))")
        } else {
            check(false, "Expected .text(\"75000\") for large shellScript input, got \(bigRes)")
        }

        // 10. Large selection sent to a script that ignores stdin must NOT raise SIGPIPE (-13)
        let noStdinBundle = fixtureRoot.appendingPathComponent("no_stdin.hoverclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: noStdinBundle, withIntermediateDirectories: true)
        try "print('NO_STDIN_OK')\n".write(to: noStdinBundle.appendingPathComponent("noop.py"), atomically: true, encoding: .utf8)
        try """
        name: No Stdin Test
        identifier: com.hoverclip.test.nostdin
        action:
          title: No Stdin
          scriptInterpreter: /usr/bin/python3
          shellScriptFile: noop.py
          after: show-result
        """.write(to: noStdinBundle.appendingPathComponent("Config.yaml"), atomically: true, encoding: .utf8)

        guard let noStdinExt = await MainActor.run(body: {
            PopClipExtensionManager.parseExtensionBundle(at: noStdinBundle, source: .hoverClipLocal, defaultEnabled: true)
        }), let noStdinAction = noStdinExt.actions.first else {
            check(false, "No Stdin fixture bundle failed to parse")
            return
        }
        let noStdinRes = await PopClipActionRunner.run(
            action: noStdinAction,
            ext: noStdinExt,
            context: bigCtx,
            matchedText: bigText,
            renderedTitle: "No Stdin",
            options: [:]
        )
        if case .text(let out) = noStdinRes {
            check(out == "NO_STDIN_OK", "Shell runner survives non-reading child on 75,000 CJK chars without SIGPIPE (\(out))")
        } else {
            check(false, "Expected .text(\"NO_STDIN_OK\") without SIGPIPE, got \(noStdinRes)")
        }

        // 11. Medium selection (~40 KiB, > 32 KiB) must still populate POPCLIP_TEXT for legacy env-only extensions
        let medBundle = fixtureRoot.appendingPathComponent("med_env.hoverclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: medBundle, withIntermediateDirectories: true)
        try "import os; print(len(os.environ.get('POPCLIP_TEXT', '')))\n".write(to: medBundle.appendingPathComponent("envlen.py"), atomically: true, encoding: .utf8)
        try """
        name: Medium Env Test
        identifier: com.hoverclip.test.medenv
        action:
          title: Med Env
          scriptInterpreter: /usr/bin/python3
          shellScriptFile: envlen.py
          after: show-result
        """.write(to: medBundle.appendingPathComponent("Config.yaml"), atomically: true, encoding: .utf8)

        guard let medExt = await MainActor.run(body: {
            PopClipExtensionManager.parseExtensionBundle(at: medBundle, source: .hoverClipLocal, defaultEnabled: true)
        }), let medAction = medExt.actions.first else {
            check(false, "Medium Env fixture bundle failed to parse")
            return
        }
        let medText = String(repeating: "a", count: 40_000)
        let medCtx = SelectionContext(
            text: medText,
            html: nil,
            selectionRect: nil,
            mouseLocation: .zero,
            appName: "TestApp",
            bundleIdentifier: "com.test.app",
            pid: 1,
            isEditable: false,
            supportsFormatting: false,
            browserURL: nil,
            extractionMethod: .accessibilityDirect,
            extractionTimeMs: 1,
            triggerReason: "verify",
            timestamp: Date()
        )
        let medRes = await PopClipActionRunner.run(
            action: medAction,
            ext: medExt,
            context: medCtx,
            matchedText: medText,
            renderedTitle: "Med Env",
            options: [:]
        )
        if case .text(let mLen) = medRes {
            check(mLen == "40000", "Shell runner keeps POPCLIP_TEXT intact for 40 KiB legacy env-only extensions (\(mLen))")
        } else {
            check(false, "Expected .text(\"40000\") for 40 KiB env check, got \(medRes)")
        }

        // 12. 26,215 ASCII bytes must keep POPCLIP_TEXT, POPCLIP_FULL_TEXT, AND POPCLIP_URLENCODED_TEXT intact (actual encoded length accounting)
        let encBundle = fixtureRoot.appendingPathComponent("enc_env.hoverclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: encBundle, withIntermediateDirectories: true)
        try """
        import os
        print(f"{len(os.environ.get('POPCLIP_TEXT',''))}|{len(os.environ.get('POPCLIP_FULL_TEXT',''))}|{len(os.environ.get('POPCLIP_URLENCODED_TEXT',''))}")
        """.write(to: encBundle.appendingPathComponent("enc.py"), atomically: true, encoding: .utf8)
        try """
        name: Encoded Env Test
        identifier: com.hoverclip.test.encenv
        action:
          title: Enc Env
          scriptInterpreter: /usr/bin/python3
          shellScriptFile: enc.py
          after: show-result
        """.write(to: encBundle.appendingPathComponent("Config.yaml"), atomically: true, encoding: .utf8)

        guard let encExt = await MainActor.run(body: {
            PopClipExtensionManager.parseExtensionBundle(at: encBundle, source: .hoverClipLocal, defaultEnabled: true)
        }), let encAction = encExt.actions.first else {
            check(false, "Encoded Env fixture bundle failed to parse")
            return
        }
        let ascii26k = String(repeating: "x", count: 26_215)
        let ascii26kCtx = SelectionContext(
            text: ascii26k,
            html: nil,
            selectionRect: nil,
            mouseLocation: .zero,
            appName: "TestApp",
            bundleIdentifier: "com.test.app",
            pid: 1,
            isEditable: false,
            supportsFormatting: false,
            browserURL: nil,
            extractionMethod: .accessibilityDirect,
            extractionTimeMs: 1,
            triggerReason: "verify",
            timestamp: Date()
        )
        let encRes = await PopClipActionRunner.run(
            action: encAction,
            ext: encExt,
            context: ascii26kCtx,
            matchedText: ascii26k,
            renderedTitle: "Enc Env",
            options: [:]
        )
        if case .text(let triple) = encRes {
            check(triple == "26215|26215|26215", "Actual encoded byte accounting keeps POPCLIP_URLENCODED_TEXT at 26,215 ASCII bytes (\(triple))")
        } else {
            check(false, "Expected .text(\"26215|26215|26215\"), got \(encRes)")
        }

        // 13. AppleScript (no stdin fallback) reading 131,073-byte ASCII POPCLIP_TEXT via system attribute
        let asEnvBundle = fixtureRoot.appendingPathComponent("as_env.hoverclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: asEnvBundle, withIntermediateDirectories: true)
        try """
        set t to system attribute "POPCLIP_TEXT"
        return (length of t) as string
        """.write(to: asEnvBundle.appendingPathComponent("read_env.applescript"), atomically: true, encoding: .utf8)
        try """
        name: AppleScript Env Test
        identifier: com.hoverclip.test.asenv
        action:
          title: AS Env
          applescriptFile: read_env.applescript
          after: show-result
        """.write(to: asEnvBundle.appendingPathComponent("Config.yaml"), atomically: true, encoding: .utf8)

        guard let asEnvExt = await MainActor.run(body: {
            PopClipExtensionManager.parseExtensionBundle(at: asEnvBundle, source: .hoverClipLocal, defaultEnabled: true)
        }), let asEnvAction = asEnvExt.actions.first else {
            check(false, "AppleScript Env fixture bundle failed to parse")
            return
        }
        let ascii131k = String(repeating: "b", count: 131_073)
        let ascii131kCtx = SelectionContext(
            text: ascii131k,
            html: nil,
            selectionRect: nil,
            mouseLocation: .zero,
            appName: "TestApp",
            bundleIdentifier: "com.test.app",
            pid: 1,
            isEditable: false,
            supportsFormatting: false,
            browserURL: nil,
            extractionMethod: .accessibilityDirect,
            extractionTimeMs: 1,
            triggerReason: "verify",
            timestamp: Date()
        )
        let asEnvRes = await PopClipActionRunner.run(
            action: asEnvAction,
            ext: asEnvExt,
            context: ascii131kCtx,
            matchedText: ascii131k,
            renderedTitle: "AS Env",
            options: [:]
        )
        if case .text(let asLen) = asEnvRes {
            check(asLen == "131073", "AppleScript action keeps 131,073-byte POPCLIP_TEXT intact via higher budget (\(asLen))")
        } else {
            check(false, "Expected .text(\"131073\") for AppleScript env check, got \(asEnvRes)")
        }

        // 14. AppleScript referencing ONLY POPCLIP_URLENCODED_TEXT with 176,000 ASCII bytes must prioritize it
        let asEncBundle = fixtureRoot.appendingPathComponent("as_enc.hoverclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: asEncBundle, withIntermediateDirectories: true)
        try """
        set t to system attribute "POPCLIP_URLENCODED_TEXT"
        return (length of t) as string
        """.write(to: asEncBundle.appendingPathComponent("read_enc.applescript"), atomically: true, encoding: .utf8)
        try """
        name: AppleScript Encoded Env Test
        identifier: com.hoverclip.test.asenc
        action:
          title: AS Enc Env
          applescriptFile: read_enc.applescript
          after: show-result
        """.write(to: asEncBundle.appendingPathComponent("Config.yaml"), atomically: true, encoding: .utf8)

        guard let asEncExt = await MainActor.run(body: {
            PopClipExtensionManager.parseExtensionBundle(at: asEncBundle, source: .hoverClipLocal, defaultEnabled: true)
        }), let asEncAction = asEncExt.actions.first else {
            check(false, "AppleScript Enc Env fixture bundle failed to parse")
            return
        }
        let ascii176k = String(repeating: "c", count: 176_000)
        let ascii176kCtx = SelectionContext(
            text: ascii176k,
            html: nil,
            selectionRect: nil,
            mouseLocation: .zero,
            appName: "TestApp",
            bundleIdentifier: "com.test.app",
            pid: 1,
            isEditable: false,
            supportsFormatting: false,
            browserURL: nil,
            extractionMethod: .accessibilityDirect,
            extractionTimeMs: 1,
            triggerReason: "verify",
            timestamp: Date()
        )
        let asEncRes = await PopClipActionRunner.run(
            action: asEncAction,
            ext: asEncExt,
            context: ascii176kCtx,
            matchedText: ascii176k,
            renderedTitle: "AS Enc Env",
            options: [:]
        )
        if case .text(let encLen) = asEncRes {
            check(encLen == "176000", "AppleScript prioritizing referenced POPCLIP_URLENCODED_TEXT preserves 176,000 ASCII bytes (\(encLen))")
        } else {
            check(false, "Expected .text(\"176000\") for AppleScript encoded env check, got \(asEncRes)")
        }
    }
}

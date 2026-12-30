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
        // 1. Yams parsing of PopClip Config.yaml
        let yaml = """
        name: Formatting
        identifier: com.pilotmoon.popclip.extension.formatting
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
        let parsedYAML = try Yams.load(yaml: yaml) as? [String: Any]
        check(parsedYAML?["name"] as? String == "Formatting", "Yams parses PopClip Config.yaml")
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

        // 3. Strict URL query component encoding (C++ & A=B)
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

        // 7. Synthetic .popclipext bundle parsing including singular `action: { keyCombo: ... }`
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hc_verify_\(UUID().uuidString).popclipext", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let singularYAML = """
        name: Singular Action Test
        identifier: com.hoverclip.test.singular
        action:
          title: Bold Key
          keyCombo: command b
        """
        try singularYAML.write(to: tmp.appendingPathComponent("Config.yaml"), atomically: true, encoding: .utf8)
        let singularParsed = await MainActor.run {
            PopClipExtensionManager.parseExtensionBundle(at: tmp, source: .hoverClipLocal, defaultEnabled: true)
        }
        check(singularParsed?.actions.count == 1, "Singular `action:` mapping parsed")
        if case .keyCombo(let kc) = singularParsed?.actions.first?.kind {
            check(kc == "command b", "Singular `action:` resolves to keyCombo (not infoOnly)")
        } else {
            check(false, "Singular `action:` should resolve to keyCombo")
        }

        // 8. Real installed PopClip extensions check (optional on clean machines)
        let popClipDir = SettingsStore.popClipExtensionsDirectory
        if FileManager.default.fileExists(atPath: popClipDir.path) {
            await MainActor.run {
                let manager = PopClipExtensionManager.shared
                manager.reload()
                let byID = Dictionary(manager.extensions.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
                print("ℹ️ Loaded \(manager.extensions.count) real PopClip extensions: \(manager.extensions.map { "\($0.displayName)[\($0.configFormat)]" }.joined(separator: ", "))")

                if let bob = byID["com.ripperhe.popclip.extension.Bob"] {
                    check(bob.configFormat == "JSON", "Bob.popclipext uses Config.json (not stub Config.plist)")
                    if case .appleScript(_, let f) = bob.actions.first?.kind {
                        check(f?.lastPathComponent == "Bob.applescript", "Bob.popclipext binds Bob.applescript")
                    } else {
                        check(false, "Bob.popclipext should be AppleScript")
                    }
                }
                if let wc = byID["com.pilotmoon.popclip.extension.wordcount"] {
                    check(wc.configFormat == "Plist", "Word Count parses legacy Config.plist")
                }
                if let hl = byID["com.pilotmoon.popclip.extension.highlight"] {
                    check(hl.actions.count == 6, "Highlight parses all 6 app-scoped keyCombo actions")
                }
                if let fmt = byID["com.pilotmoon.popclip.extension.formatting"] {
                    check(fmt.configFormat == "YAML" && fmt.stayVisible && fmt.actions.count == 3 && fmt.options.count == 3,
                          "Formatting parses Config.yaml + stayVisible + 3 options")
                }

                let obsidianCtx = SelectionContext(
                    text: "Hello HoverClip 世界",
                    html: nil,
                    selectionRect: CGRect(x: 400, y: 500, width: 140, height: 22),
                    mouseLocation: CGPoint(x: 540, y: 500),
                    appName: "Obsidian",
                    bundleIdentifier: "md.obsidian",
                    pid: 99999,
                    isEditable: true,
                    supportsFormatting: true,
                    browserURL: nil,
                    extractionMethod: .accessibilityDirect,
                    extractionTimeMs: 2.5,
                    triggerReason: "verify",
                    timestamp: Date()
                )
                check(obsidianCtx.wordCount == 4, "CJK+Latin wordCount('Hello HoverClip 世界') == 4")

                let resolved = manager.resolveActions(for: obsidianCtx, settings: SettingsStore.shared.settings)
                let titles = resolved.map { $0.title }
                if byID["com.pilotmoon.popclip.extension.wordcount"] != nil {
                    check(titles.contains(where: { $0.contains("4 Words") || $0.contains("4 Mots") }), "Dynamic {popclip wordcount} interpolated")
                }
                if byID["com.pilotmoon.popclip.extension.formatting"] != nil {
                    check(titles.contains("Bold") && titles.contains("Italic") && titles.contains("Underline"), "Formatting actions resolved")
                }
                if byID["com.pilotmoon.popclip.extension.highlight"] != nil {
                    check(resolved.contains(where: { $0.extensionID == "com.pilotmoon.popclip.extension.highlight" }), "Highlight resolved for Obsidian")
                }

                let safariCtx = SelectionContext(
                    text: "Hello world",
                    html: nil,
                    selectionRect: CGRect(x: 400, y: 500, width: 100, height: 22),
                    mouseLocation: CGPoint(x: 500, y: 500),
                    appName: "Safari",
                    bundleIdentifier: "com.apple.Safari",
                    pid: 99998,
                    isEditable: false,
                    supportsFormatting: false,
                    browserURL: "https://example.com",
                    extractionMethod: .accessibilityDirect,
                    extractionTimeMs: 1.5,
                    triggerReason: "verify",
                    timestamp: Date()
                )
                let safariResolved = manager.resolveActions(for: safariCtx, settings: SettingsStore.shared.settings)
                check(!safariResolved.contains(where: { $0.extensionID == "com.pilotmoon.popclip.extension.highlight" }), "Highlight hidden in Safari")
                check(!safariResolved.contains(where: { $0.extensionID == "com.pilotmoon.popclip.extension.formatting" }), "Formatting hidden in read-only Safari")
            }
        }

        // 9. JavaScriptRuntime (inline, async Promise, CommonJS module, blocked non-HTTP fetch, real deadline timeout)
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
        check(r1.returnValue == "HELLO HOVERCLIP:OK", "JS inline snippet + popclip.options works")

        let r2 = await JavaScriptRuntime.execute(
            code: "const v = await Promise.resolve(popclip.context.browserUrl); popclip.showText('URL=' + v);",
            isModule: false,
            bundleURL: tmpRoot,
            context: jsCtx,
            matchedText: jsCtx.text,
            options: [:]
        )
        if case .text(let shown) = r2.result {
            check(shown == "URL=https://example.com/page", "JS async Promise + popclip.showText works")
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

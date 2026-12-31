import Foundation
import AppKit
import Darwin
import Yams
import os

/// Loads PopClip extensions (`.popclipext`, `.popclipextz`, `#popclip` snippets),
/// evaluates visibility/requirements safely, and executes both built-in and PopClip actions.
@MainActor
public final class PopClipExtensionManager: ObservableObject {
    public static let shared = PopClipExtensionManager()

    @Published public private(set) var extensions: [PopClipExtension] = []
    @Published public private(set) var lastLoadSummary: String = ""

    private var installedAppCache: [String: Bool] = [:]

    private init() {
        reload()
    }

    public func reload() {
        installedAppCache.removeAll()
        let settings = SettingsStore.shared.settings
        var loaded: [PopClipExtension] = []
        var seenIdentifiers: Set<String> = []

        // Strictly scan only HoverClip's own Extensions directory (no unsolicited reading of other apps' folders)
        let localDir = SettingsStore.ownExtensionsDirectory
        for ext in scanDirectory(localDir, source: .hoverClipLocal) {
            if !seenIdentifiers.contains(ext.identifier) {
                loaded.append(ext)
                seenIdentifiers.insert(ext.identifier)
            }
        }

        if !settings.extensionOrder.isEmpty {
            let orderIndex = Dictionary(
                settings.extensionOrder.enumerated().map { ($1, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            loaded.sort { a, b in
                (orderIndex[a.identifier] ?? Int.max) < (orderIndex[b.identifier] ?? Int.max)
            }
        }

        self.extensions = loaded
        self.lastLoadSummary = "已加载 \(loaded.count) 个扩展"
    }

    // MARK: - Safe Atomic Installing (Off-Main Unzip + Temp Validation + Rollback)

    public func installPackage(from url: URL) async throws -> PopClipExtension {
        let destRoot = SettingsStore.ownExtensionsDirectory
        let extLower = url.pathExtension.lowercased()
        guard ["hoverclipext", "popclipext", "popclipextz", "zip"].contains(extLower) else {
            throw NSError(domain: "HoverClip", code: 10, userInfo: [NSLocalizedDescriptionKey: "仅支持导入 .hoverclipext / .popclipext 扩展包或 .popclipextz / .zip 压缩包"])
        }

        let stagedBundleURL: URL = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let tmpDir = fm.temporaryDirectory.appendingPathComponent("hoverclip_stage_\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

            let candidateInStage: URL
            if extLower == "popclipextz" || extLower == "zip" {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                proc.arguments = ["-o", "-q", url.path, "-d", tmpDir.path]
                try proc.run()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else {
                    try? fm.removeItem(at: tmpDir)
                    throw NSError(domain: "HoverClip", code: 11, userInfo: [NSLocalizedDescriptionKey: "解压扩展包失败（exit \(proc.terminationStatus)）"])
                }

                let contents = try fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil)
                let bundles = contents.filter { ["hoverclipext", "popclipext"].contains($0.pathExtension.lowercased()) }
                if bundles.count == 1, let single = bundles.first {
                    candidateInStage = single
                } else {
                    let wrapped = tmpDir.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".hoverclipext", isDirectory: true)
                    try fm.createDirectory(at: wrapped, withIntermediateDirectories: true)
                    for item in contents where item.lastPathComponent != "__MACOSX" {
                        try fm.moveItem(at: item, to: wrapped.appendingPathComponent(item.lastPathComponent))
                    }
                    candidateInStage = wrapped
                }
            } else {
                let copied = tmpDir.appendingPathComponent(url.lastPathComponent, isDirectory: true)
                try fm.copyItem(at: url, to: copied)
                candidateInStage = copied
            }

            try Self.validateNoEscapingSymlinks(inside: candidateInStage)
            return candidateInStage
        }.value

        let stageRoot = stagedBundleURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: stageRoot) }

        guard let validated = Self.parseExtensionBundle(at: stagedBundleURL, source: .hoverClipLocal, defaultEnabled: true) else {
            throw NSError(domain: "HoverClip", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法解析该扩展包（未影响现有扩展）"])
        }

        let targetDest = destRoot.appendingPathComponent(stagedBundleURL.lastPathComponent, isDirectory: true)
        if url.resolvingSymlinksInPath().standardizedFileURL == targetDest.resolvingSymlinksInPath().standardizedFileURL {
            throw NSError(domain: "HoverClip", code: 12, userInfo: [NSLocalizedDescriptionKey: "该扩展已位于 HoverClip 扩展目录中，无需重复导入"])
        }

        try Self.atomicReplaceDirectory(from: stagedBundleURL, to: targetDest)
        reload()
        return validated
    }

    public func installSnippet(_ snippetText: String) throws -> PopClipExtension {
        let trimmed = snippetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("#hoverclip") || trimmed.contains("#popclip") else {
            throw NSError(domain: "HoverClip", code: 2, userInfo: [NSLocalizedDescriptionKey: "代码片段需包含 #hoverclip（或兼容的 #popclip）头部标记"])
        }

        let lines = trimmed.components(separatedBy: .newlines)
        let firstNonEmpty = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""

        let commentPrefix: String?
        let scriptKind: String
        if firstNonEmpty.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
            commentPrefix = "//"
            scriptKind = "js"
        } else if firstNonEmpty.trimmingCharacters(in: .whitespaces).hasPrefix("--") {
            commentPrefix = "--"
            scriptKind = "applescript"
        } else if firstNonEmpty.trimmingCharacters(in: .whitespaces).hasPrefix("#!") ||
                  (firstNonEmpty.trimmingCharacters(in: .whitespaces).hasPrefix("#") && lines.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("# ") && !$0.contains("#popclip") && !$0.contains("#hoverclip") })) {
            commentPrefix = "#"
            scriptKind = "sh"
        } else {
            commentPrefix = nil
            scriptKind = "yaml"
        }

        var yamlLines: [String] = []
        var bodyLines: [String] = []
        var inHeader = false
        var headerEnded = false

        if let prefix = commentPrefix {
            for line in lines {
                let t = line.trimmingCharacters(in: .whitespaces)
                if !inHeader && (t.contains("#hoverclip") || t.contains("#popclip")) {
                    inHeader = true
                    continue
                }
                if inHeader && !headerEnded {
                    if t.hasPrefix(prefix) {
                        var stripped = String(t.dropFirst(prefix.count))
                        if stripped.hasPrefix(" ") { stripped.removeFirst() }
                        yamlLines.append(stripped)
                        continue
                    } else {
                        headerEnded = true
                    }
                }
                if headerEnded || !t.hasPrefix("#!") {
                    bodyLines.append(line)
                }
            }
        } else {
            yamlLines = lines.filter {
                let t = $0.trimmingCharacters(in: .whitespaces)
                return !t.hasPrefix("#hoverclip") && !t.hasPrefix("#popclip")
            }
        }

        let yamlContent = yamlLines.joined(separator: "\n")
        guard var configDict = (try? Yams.load(yaml: yamlContent)) as? [String: Any] else {
            throw NSError(domain: "HoverClip", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法解析代码片段 YAML 头部"])
        }

        let norm = NormalizedDict(configDict)
        let name = norm.string("name") ?? "Custom Snippet"
        let safeSlug = name.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        let uniqueSuffix = String(UUID().uuidString.prefix(6)).lowercased()
        let folderSlug = safeSlug.isEmpty ? "snippet-\(uniqueSuffix)" : "\(safeSlug)-\(uniqueSuffix)"
        let identifier = norm.string("identifier") ?? "com.hoverclip.snippet.\(folderSlug)"
        configDict["identifier"] = identifier

        let fm = FileManager.default
        let stageDir = fm.temporaryDirectory.appendingPathComponent("hc_snip_\(UUID().uuidString)", isDirectory: true)
        let stageBundle = stageDir.appendingPathComponent("\(folderSlug).hoverclipext", isDirectory: true)
        try fm.createDirectory(at: stageBundle, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageDir) }

        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty {
            switch scriptKind {
            case "js":
                try body.write(to: stageBundle.appendingPathComponent("action.js"), atomically: true, encoding: .utf8)
                configDict["javascriptFile"] = "action.js"
            case "applescript":
                try body.write(to: stageBundle.appendingPathComponent("action.applescript"), atomically: true, encoding: .utf8)
                configDict["applescriptFile"] = "action.applescript"
            case "sh":
                try body.write(to: stageBundle.appendingPathComponent("action.sh"), atomically: true, encoding: .utf8)
                configDict["shellScriptFile"] = "action.sh"
            default:
                break
            }
        }

        let jsonData = try JSONSerialization.data(withJSONObject: configDict, options: [.prettyPrinted, .sortedKeys])
        try jsonData.write(to: stageBundle.appendingPathComponent("Config.json"))

        guard let parsed = Self.parseExtensionBundle(at: stageBundle, source: .hoverClipLocal, defaultEnabled: true) else {
            throw NSError(domain: "HoverClip", code: 4, userInfo: [NSLocalizedDescriptionKey: "代码片段配置校验失败"])
        }

        let destBundle = SettingsStore.ownExtensionsDirectory.appendingPathComponent("\(folderSlug).hoverclipext", isDirectory: true)
        try Self.atomicReplaceDirectory(from: stageBundle, to: destBundle)
        reload()
        return parsed
    }

    public func deleteLocalExtension(_ ext: PopClipExtension) {
        guard ext.source == .hoverClipLocal else { return }
        try? FileManager.default.removeItem(at: ext.bundleURL)
        reload()
    }

    private nonisolated static func validateNoEscapingSymlinks(inside root: URL) throws {
        let fm = FileManager.default
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return }
        for case let fileURL as URL in enumerator {
            let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL
            if resolved.path != canonicalRoot.path && !resolved.path.hasPrefix(rootPrefix) {
                throw NSError(domain: "HoverClip", code: 13, userInfo: [NSLocalizedDescriptionKey: "插件包含指向包外路径的符号链接，已拒绝导入"])
            }
        }
    }

    private nonisolated static func atomicReplaceDirectory(from src: URL, to dest: URL) throws {
        let fm = FileManager.default
        var backupURL: URL?
        if fm.fileExists(atPath: dest.path) {
            let backup = fm.temporaryDirectory.appendingPathComponent("hc_backup_\(UUID().uuidString)")
            try fm.moveItem(at: dest, to: backup)
            backupURL = backup
        }
        do {
            try fm.copyItem(at: src, to: dest)
            if let backup = backupURL {
                try? fm.removeItem(at: backup)
            }
        } catch {
            if let backup = backupURL {
                try? fm.removeItem(at: dest)
                try? fm.moveItem(at: backup, to: dest)
            }
            throw error
        }
    }

    // MARK: - Resolving Actions for Current Selection

    public func resolveActions(for context: SelectionContext, settings: AppSettings) -> [ResolvedAction] {
        var resolved: [ResolvedAction] = []
        resolved.append(contentsOf: resolveBuiltinActions(for: context, settings: settings))

        for ext in extensions {
            let enabled = SettingsStore.shared.isExtensionEnabled(ext.identifier, defaultEnabled: ext.defaultEnabled)
            guard enabled else { continue }

            if let appReq = ext.appRequirement, appReq.checkInstalled, !appReq.bundleIdentifiers.isEmpty {
                if !isAnyAppInstalled(bundleIDs: appReq.bundleIdentifiers) {
                    continue
                }
            }

            let optionValues = collectOptionValues(for: ext)

            for action in ext.actions {
                guard let matchedText = evaluateActionVisibility(action: action, ext: ext, context: context) else {
                    continue
                }

                let rawTitle = action.localizedTitle().isEmpty ? ext.displayName : action.localizedTitle()
                let hasTemplateDynamicTitle = rawTitle.contains("{popclip ")
                let title = hasTemplateDynamicTitle ? interpolateDisplayTitle(rawTitle, context: context) : rawTitle
                let iconSpec = action.icon == .none ? ext.icon : action.icon
                let stayVisible = action.stayVisible ?? ext.stayVisible
                let isInfoOnly: Bool
                if case .infoOnly = action.kind { isInfoOnly = true } else { isInfoOnly = false }

                let showTitle = iconSpec == .none || hasTemplateDynamicTitle || isInfoOnly

                resolved.append(ResolvedAction(
                    id: "\(ext.identifier)::\(action.id)",
                    extensionID: ext.identifier,
                    title: title,
                    tooltip: "\(ext.displayName): \(title)",
                    iconSpec: iconSpec,
                    showTitleInBar: showTitle,
                    stayVisible: stayVisible,
                    isInfoOnly: isInfoOnly,
                    isBuiltin: false,
                    matchedText: matchedText,
                    perform: {
                        await PopClipActionRunner.run(
                            action: action,
                            ext: ext,
                            context: context,
                            matchedText: matchedText,
                            renderedTitle: title,
                            options: optionValues
                        )
                    }
                ))
            }
        }

        return resolved
    }

    private func resolveBuiltinActions(for context: SelectionContext, settings: AppSettings) -> [ResolvedAction] {
        var list: [ResolvedAction] = []
        let enabledMap = Dictionary(
            settings.builtinActions.map { ($0.id, $0.enabled) },
            uniquingKeysWith: { first, _ in first }
        )

        if enabledMap["builtin.openurl"] ?? true,
           let firstURL = context.detectedURLs.first(where: { !$0.lowercased().hasPrefix("mailto:") }) {
            list.append(ResolvedAction(
                id: "builtin.openurl",
                extensionID: "builtin",
                title: "打开链接",
                tooltip: "在浏览器打开 \(firstURL)",
                iconSpec: .sfSymbol("safari"),
                showTitleInBar: false,
                stayVisible: false,
                isInfoOnly: false,
                isBuiltin: true,
                matchedText: firstURL,
                perform: {
                    if let url = URL(string: firstURL) {
                        _ = await MainActor.run { NSWorkspace.shared.open(url) }
                    }
                    return .none
                }
            ))
        }

        if enabledMap["builtin.search"] ?? true {
            list.append(ResolvedAction(
                id: "builtin.search",
                extensionID: "builtin",
                title: "搜索",
                tooltip: "网页搜索选中文字",
                iconSpec: .sfSymbol("magnifyingglass"),
                showTitleInBar: false,
                stayVisible: false,
                isInfoOnly: false,
                isBuiltin: true,
                matchedText: context.trimmedText,
                perform: {
                    let encoded = PopClipActionRunner.encodeQueryComponent(context.trimmedText)
                    let template = settings.searchEngineURL
                    let urlStr = PopClipActionRunner.singlePassSubstitute(
                        template: template,
                        replacements: ["***": encoded, "{popclip text}": encoded]
                    )
                    if let url = URL(string: urlStr) {
                        _ = await MainActor.run { NSWorkspace.shared.open(url) }
                    }
                    return .none
                }
            ))
        }

        if (enabledMap["builtin.cut"] ?? true) && context.isEditable {
            list.append(ResolvedAction(
                id: "builtin.cut",
                extensionID: "builtin",
                title: "剪切",
                tooltip: "剪切 (⌘X)",
                iconSpec: .none,
                showTitleInBar: true,
                stayVisible: false,
                isInfoOnly: false,
                isBuiltin: true,
                matchedText: context.text,
                perform: {
                    let ok = await MainActor.run { () -> Bool in
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid else { return false }
                        PasteboardGuard.postKeyCombo(keyCode: 7, flags: .maskCommand)
                        return true
                    }
                    return ok ? .none : .failure("焦点已切换，已取消剪切")
                }
            ))
        }

        if enabledMap["builtin.copy"] ?? true {
            list.append(ResolvedAction(
                id: "builtin.copy",
                extensionID: "builtin",
                title: "拷贝",
                tooltip: "拷贝 (⌘C)",
                iconSpec: .none,
                showTitleInBar: true,
                stayVisible: false,
                isInfoOnly: false,
                isBuiltin: true,
                matchedText: context.text,
                perform: {
                    await MainActor.run {
                        PasteboardGuard.writeUserString(context.text)
                    }
                    return .success("已拷贝")
                }
            ))
        }

        if (enabledMap["builtin.paste"] ?? true) && context.isEditable {
            list.append(ResolvedAction(
                id: "builtin.paste",
                extensionID: "builtin",
                title: "粘贴",
                tooltip: "粘贴 (⌘V)",
                iconSpec: .none,
                showTitleInBar: true,
                stayVisible: false,
                isInfoOnly: false,
                isBuiltin: true,
                matchedText: context.text,
                perform: {
                    let ok = await MainActor.run { () -> Bool in
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid else { return false }
                        PasteboardGuard.postKeyCombo(keyCode: 9, flags: .maskCommand)
                        return true
                    }
                    return ok ? .none : .failure("焦点已切换，已取消粘贴")
                }
            ))
        }

        if enabledMap["builtin.lookup"] ?? true && context.trimmedText.count <= 80 {
            list.append(ResolvedAction(
                id: "builtin.lookup",
                extensionID: "builtin",
                title: "词典",
                tooltip: "使用系统词典查询",
                iconSpec: .sfSymbol("book"),
                showTitleInBar: false,
                stayVisible: false,
                isInfoOnly: false,
                isBuiltin: true,
                matchedText: context.trimmedText,
                perform: {
                    let encoded = PopClipActionRunner.encodeQueryComponent(context.trimmedText)
                    if let url = URL(string: "dict://\(encoded)") {
                        _ = await MainActor.run { NSWorkspace.shared.open(url) }
                    }
                    return .none
                }
            ))
        }

        return list
    }

    // MARK: - Requirement Evaluator

    private func evaluateActionVisibility(action: PopClipActionDefinition, ext: PopClipExtension, context: SelectionContext) -> String? {
        if !action.requiredApps.isEmpty && !action.requiredApps.contains(context.bundleIdentifier) {
            return nil
        }
        if !action.excludedApps.isEmpty && action.excludedApps.contains(context.bundleIdentifier) {
            return nil
        }

        for req in action.requirements {
            if !satisfiesRequirement(req, ext: ext, context: context) {
                return nil
            }
        }

        if let pattern = action.regex, !pattern.isEmpty {
            guard let re = try? NSRegularExpression(pattern: pattern, options: []) else {
                return nil
            }
            // Limit matching window for pathological selections
            let textToMatch = context.text.count > 16384 ? String(context.text.prefix(16384)) : context.text
            let fullRange = NSRange(textToMatch.startIndex..<textToMatch.endIndex, in: textToMatch)
            guard let match = re.firstMatch(in: textToMatch, options: [], range: fullRange),
                  let swiftRange = Range(match.range, in: textToMatch) else {
                return nil
            }
            return String(textToMatch[swiftRange])
        }

        return context.text
    }

    private func satisfiesRequirement(_ rawReq: String, ext: PopClipExtension, context: SelectionContext) -> Bool {
        var req = rawReq.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !req.isEmpty else { return true }
        var negated = false
        if req.hasPrefix("!") {
            negated = true
            req.removeFirst()
        }

        let result: Bool
        let lower = req.lowercased()

        if lower.hasPrefix("option-") {
            let expr = String(req.dropFirst("option-".count))
            let parts = expr.split(separator: "=", maxSplits: 1).map(String.init)
            guard let optionID = parts.first, !optionID.isEmpty else {
                return false
            }
            let expected = parts.count > 1 ? parts[1] : "1"
            guard let optDef = ext.options.first(where: { $0.identifier == optionID }) else {
                return false
            }
            let actual = SettingsStore.shared.optionValue(
                extensionID: ext.identifier,
                optionID: optionID,
                type: optDef.type,
                defaultValue: optDef.defaultValue
            )
            result = normalizeOptionBoolString(actual) == normalizeOptionBoolString(expected)
        } else {
            let webURLs = context.detectedURLs.filter { !$0.lowercased().hasPrefix("mailto:") }
            switch lower {
            case "text", "copy", "nonempty":
                result = !context.trimmedText.isEmpty
            case "cut", "paste":
                result = context.isEditable
            case "formatting":
                result = context.supportsFormatting
            case "url", "httpurl":
                result = webURLs.count == 1
            case "urls", "httpurls":
                result = !webURLs.isEmpty
            case "email":
                result = context.detectedEmails.count == 1
            case "emails":
                result = !context.detectedEmails.isEmpty
            case "path":
                result = context.detectedPaths.count == 1
            case "paths":
                result = !context.detectedPaths.isEmpty
            default:
                // Unknown requirement fails closed rather than silently showing everywhere
                result = false
            }
        }

        return negated ? !result : result
    }

    private func normalizeOptionBoolString(_ value: String) -> String {
        switch value.lowercased() {
        case "1", "true", "yes": return "1"
        case "0", "false", "no": return "0"
        default: return value
        }
    }

    private func collectOptionValues(for ext: PopClipExtension) -> [String: Any] {
        var out: [String: Any] = [:]
        for opt in ext.options {
            let val = SettingsStore.shared.optionValue(
                extensionID: ext.identifier,
                optionID: opt.identifier,
                type: opt.type,
                defaultValue: opt.defaultValue
            )
            if opt.type == .boolean {
                out[opt.identifier] = normalizeOptionBoolString(val) == "1"
            } else {
                out[opt.identifier] = val
            }
        }
        return out
    }

    private func interpolateDisplayTitle(_ title: String, context: SelectionContext) -> String {
        var out = title
        if out.contains("{popclip wordcount}") {
            out = out.replacingOccurrences(of: "{popclip wordcount}", with: "\(context.wordCount)")
        }
        if out.contains("{popclip charcount}") {
            out = out.replacingOccurrences(of: "{popclip charcount}", with: "\(context.charCount)")
        }
        if out.contains("{popclip linecount}") {
            out = out.replacingOccurrences(of: "{popclip linecount}", with: "\(context.lineCount)")
        }
        return out
    }

    private func isAnyAppInstalled(bundleIDs: [String]) -> Bool {
        for bid in bundleIDs {
            if let cached = installedAppCache[bid] {
                if cached { return true }
                continue
            }
            let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) != nil
            installedAppCache[bid] = installed
            if installed { return true }
        }
        return false
    }

    // MARK: - Directory Scanning & Parsing

    private func scanDirectory(_ dir: URL, source: ExtensionSource) -> [PopClipExtension] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }

        let bundles = items
            .filter { ["hoverclipext", "popclipext"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }

        return bundles.compactMap { url in
            Self.parseExtensionBundle(at: url, source: source, defaultEnabled: true)
        }
    }

    /// Parses a single `.popclipext` directory using PopClip config priority:
    /// `Config.yaml` / `Config.yml` -> `Config.json` -> `Config.js` -> `Config.plist`
    public static func parseExtensionBundle(at bundleURL: URL, source: ExtensionSource, defaultEnabled: Bool) -> PopClipExtension? {
        let fm = FileManager.default
        var rawDict: [String: Any]?
        var configFormat = "Unknown"
        var inlineJSFromConfigJS: String?

        for name in ["Config.yaml", "Config.yml", "config.yaml", "config.yml"] {
            let u = bundleURL.appendingPathComponent(name)
            if fm.fileExists(atPath: u.path) {
                guard let content = try? String(contentsOf: u, encoding: .utf8),
                      let parsed = (try? Yams.load(yaml: content)) as? [String: Any] else {
                    return nil
                }
                rawDict = parsed
                configFormat = "YAML"
                break
            }
        }

        if rawDict == nil {
            for name in ["Config.json", "config.json"] {
                let u = bundleURL.appendingPathComponent(name)
                if fm.fileExists(atPath: u.path) {
                    guard let data = try? Data(contentsOf: u),
                          let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        return nil
                    }
                    rawDict = parsed
                    configFormat = "JSON"
                    break
                }
            }
        }

        if rawDict == nil {
            for name in ["Config.js", "config.js"] {
                let u = bundleURL.appendingPathComponent(name)
                if fm.fileExists(atPath: u.path),
                   let content = try? String(contentsOf: u, encoding: .utf8) {
                    let lines = content.components(separatedBy: .newlines)
                    var yamlLines: [String] = []
                    for line in lines {
                        let t = line.trimmingCharacters(in: .whitespaces)
                        if t.hasPrefix("//") {
                            var s = String(t.dropFirst(2))
                            if s.hasPrefix(" ") { s.removeFirst() }
                            if !s.contains("#popclip") { yamlLines.append(s) }
                        } else if !t.isEmpty {
                            break
                        }
                    }
                    if let parsed = (try? Yams.load(yaml: yamlLines.joined(separator: "\n"))) as? [String: Any] {
                        rawDict = parsed
                        inlineJSFromConfigJS = content
                        configFormat = "JS"
                        break
                    }
                }
            }
        }

        if rawDict == nil {
            for name in ["Config.plist", "config.plist"] {
                let u = bundleURL.appendingPathComponent(name)
                if fm.fileExists(atPath: u.path),
                   let data = try? Data(contentsOf: u),
                   let parsed = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                    rawDict = parsed
                    configFormat = "Plist"
                    break
                }
            }
        }

        guard let dict = rawDict else { return nil }
        let norm = NormalizedDict(dict)

        let (nameMap, fallbackNameRaw) = PopClipLocalization.parseLocalizedField(norm.value("name", "extensionName"))
        let fallbackName = fallbackNameRaw.isEmpty ? bundleURL.deletingPathExtension().lastPathComponent : fallbackNameRaw

        let (descMap, fallbackDesc) = PopClipLocalization.parseLocalizedField(norm.value("description", "extensionDescription"))
        let identifier = norm.string("identifier", "extensionIdentifier") ?? "com.hoverclip.ext.\(bundleURL.lastPathComponent)"
        let popclipVersion = norm.int("popclipVersion", "requiredSoftwareVersion")
        let stayVisible = norm.bool("stayVisible") ?? false

        let iconStr = norm.string("icon", "imageFile")
        let extIcon = PopClipIconRenderer.shared.parseIconSpec(iconStr, bundleURL: bundleURL)

        var appReq: PopClipAppRequirement?
        if let appDictRaw = norm.dict("app") {
            let ad = NormalizedDict(appDictRaw)
            appReq = PopClipAppRequirement(
                name: ad.string("name"),
                link: ad.string("link"),
                bundleIdentifiers: ad.stringArray("bundleIdentifiers", "bundleIdentifier"),
                checkInstalled: ad.bool("checkInstalled") ?? false
            )
        }

        let options: [PopClipOption] = norm.dictArray("options").compactMap { rawOpt in
            let od = NormalizedDict(rawOpt)
            guard let optID = od.string("identifier"), !optID.isEmpty else { return nil }
            let (labelMap, fallbackLabelRaw) = PopClipLocalization.parseLocalizedField(od.value("label", "optionLabel"))
            let (optDescMap, optDescFallback) = PopClipLocalization.parseLocalizedField(od.value("description"))
            let rawType = (od.string("type", "optionType") ?? "string").lowercased()
            let optType = PopClipOptionType(rawValue: rawType) ?? .string
            let values = od.stringArray("values", "optionValues")
            let valueLabels = od.stringArray("valueLabels", "optionValueLabels")

            let defaultVal: String
            if optType == .secret {
                // Never seed hardcoded secret defaults
                defaultVal = ""
            } else if let explicit = od.string("defaultValue", "optionDefaultValue") {
                defaultVal = explicit
            } else if optType == .boolean {
                defaultVal = (od.bool("defaultValue", "optionDefaultValue") ?? true) ? "1" : "0"
            } else if optType == .multiple, let first = values.first {
                defaultVal = first
            } else {
                defaultVal = ""
            }

            let optIcon = PopClipIconRenderer.shared.parseIconSpec(od.string("icon"), bundleURL: bundleURL)
            return PopClipOption(
                identifier: optID,
                labelMap: labelMap,
                fallbackLabel: fallbackLabelRaw.isEmpty ? optID : fallbackLabelRaw,
                descriptionMap: optDescMap,
                fallbackDescription: optDescFallback.isEmpty ? nil : optDescFallback,
                type: optType,
                defaultValue: defaultVal,
                values: values,
                valueLabels: valueLabels,
                icon: optIcon
            )
        }

        var notes: [String] = []
        var actions: [PopClipActionDefinition] = []

        let rawActions = norm.dictArray("actions")
        if !rawActions.isEmpty {
            for (idx, rawAction) in rawActions.enumerated() {
                if let action = parseSingleAction(
                    rawAction,
                    index: idx,
                    parentNorm: norm,
                    extIcon: extIcon,
                    fallbackName: fallbackName,
                    bundleURL: bundleURL,
                    inlineJSFallback: nil,
                    notes: &notes
                ) {
                    actions.append(action)
                }
            }
        } else if let singularAction = norm.dict("action") {
            // Support PopClip singular `action: { ... }` syntax cleanly!
            if let action = parseSingleAction(
                singularAction,
                index: 0,
                parentNorm: norm,
                extIcon: extIcon,
                fallbackName: fallbackName,
                bundleURL: bundleURL,
                inlineJSFallback: inlineJSFromConfigJS,
                notes: &notes
            ) {
                actions.append(action)
            }
        } else {
            if let action = parseSingleAction(
                dict,
                index: 0,
                parentNorm: norm,
                extIcon: extIcon,
                fallbackName: fallbackName,
                bundleURL: bundleURL,
                inlineJSFallback: inlineJSFromConfigJS,
                notes: &notes
            ) {
                actions.append(action)
            }
        }

        return PopClipExtension(
            identifier: identifier,
            nameMap: nameMap,
            fallbackName: fallbackName,
            descriptionMap: descMap,
            fallbackDescription: fallbackDesc,
            icon: extIcon,
            popclipVersion: popclipVersion,
            stayVisible: stayVisible,
            appRequirement: appReq,
            options: options,
            actions: actions,
            bundleURL: bundleURL,
            source: source,
            defaultEnabled: defaultEnabled,
            configFormat: configFormat,
            compatibilityNotes: notes
        )
    }

    private static func parseSingleAction(
        _ raw: [String: Any],
        index: Int,
        parentNorm: NormalizedDict,
        extIcon: PopClipIconSpec,
        fallbackName: String,
        bundleURL: URL,
        inlineJSFallback: String?,
        notes: inout [String]
    ) -> PopClipActionDefinition? {
        let ad = NormalizedDict(raw)
        let (titleMap, fallbackTitleRaw) = PopClipLocalization.parseLocalizedField(ad.value("title", "name"))
        let fallbackTitle = fallbackTitleRaw.isEmpty ? fallbackName : fallbackTitleRaw
        let iconSpec = PopClipIconRenderer.shared.parseIconSpec(ad.string("icon", "imageFile"), bundleURL: bundleURL)
        let resolvedIcon = iconSpec == .none ? extIcon : iconSpec

        let requirements = ad.stringArray("requirements").isEmpty
            ? parentNorm.stringArray("requirements")
            : ad.stringArray("requirements")

        let regex = ad.string("regex", "regularExpression") ?? parentNorm.string("regex", "regularExpression")
        let requiredApps = ad.stringArray("requiredApps").isEmpty ? parentNorm.stringArray("requiredApps") : ad.stringArray("requiredApps")
        let excludedApps = ad.stringArray("excludedApps").isEmpty ? parentNorm.stringArray("excludedApps") : ad.stringArray("excludedApps")
        let before = ad.string("before") ?? parentNorm.string("before")
        let after = ad.string("after") ?? parentNorm.string("after")
        let stayVisible = ad.bool("stayVisible")
        let captureHtml = ad.bool("captureHtml") ?? parentNorm.bool("captureHtml") ?? false

        let kind: PopClipActionKind
        if let jsFile = ad.string("javascriptFile", "module") {
            if let safeURL = SafePathResolver.resolveInside(root: bundleURL, relativePath: jsFile) {
                kind = .javascript(code: nil, fileURL: safeURL, isModule: ad.string("module") != nil)
            } else {
                kind = .unsupported("脚本路径超出扩展包范围: \(jsFile)")
            }
        } else if let jsCode = ad.string("javascript", "code") {
            kind = .javascript(code: jsCode, fileURL: nil, isModule: false)
        } else if let asFile = ad.string("applescriptFile") {
            if let safeURL = SafePathResolver.resolveInside(root: bundleURL, relativePath: asFile) {
                kind = .appleScript(script: nil, fileURL: safeURL)
            } else {
                kind = .unsupported("AppleScript 路径超出扩展包范围: \(asFile)")
            }
        } else if let asCode = ad.string("applescript") {
            kind = .appleScript(script: asCode, fileURL: nil)
        } else if let shFile = ad.string("shellScriptFile") {
            if let safeURL = SafePathResolver.resolveInside(root: bundleURL, relativePath: shFile) {
                let interp = ad.string("scriptInterpreter", "interpreter") ?? parentNorm.string("scriptInterpreter", "interpreter") ?? "/bin/zsh"
                kind = .shellScript(script: nil, fileURL: safeURL, interpreter: interp)
            } else {
                kind = .unsupported("Shell 路径超出扩展包范围: \(shFile)")
            }
        } else if let shCode = ad.string("shellScript") {
            let interp = ad.string("scriptInterpreter", "interpreter") ?? parentNorm.string("scriptInterpreter", "interpreter") ?? "/bin/zsh"
            kind = .shellScript(script: shCode, fileURL: nil, interpreter: interp)
        } else if let urlStr = ad.string("url") {
            kind = .url(template: urlStr)
        } else if let keyCombo = ad.string("keyCombo") {
            kind = .keyCombo(keyCombo)
        } else if let keyPressArr = ad.value("keyPress") as? [Any] {
            let joined = keyPressArr.compactMap { $0 as? String }.joined(separator: " ")
            kind = .keyCombo(joined)
        } else if let shortcutName = ad.string("shortcutName", "shortcut") {
            kind = .shortcut(shortcutName)
        } else if let serviceName = ad.string("serviceName") {
            kind = .service(serviceName)
        } else if let jsFallback = inlineJSFallback {
            kind = .javascript(code: jsFallback, fileURL: nil, isModule: true)
        } else if fallbackTitle.contains("{popclip ") || titleMap.values.contains(where: { $0.contains("{popclip ") }) {
            kind = .infoOnly
        } else {
            kind = .unsupported("该扩展使用了暂未支持的动作定义格式")
        }

        let actionID = ad.string("identifier") ?? "action_\(index)_\(fallbackTitle)"
        return PopClipActionDefinition(
            id: actionID,
            titleMap: titleMap,
            fallbackTitle: fallbackTitle,
            icon: resolvedIcon,
            kind: kind,
            requirements: requirements,
            regex: regex,
            requiredApps: requiredApps,
            excludedApps: excludedApps,
            before: before,
            after: after,
            stayVisible: stayVisible,
            captureHtml: captureHtml
        )
    }
}

// MARK: - Safe Action Runner

public enum PopClipActionRunner {
    private static let maxProcessOutputBytes = 2 * 1024 * 1024

    /// Strict RFC 3986 query-value percent-encoding (encodes +, &, =, #, % properly).
    public static func encodeQueryComponent(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Single-pass lexical placeholder replacement so substituted text is NEVER re-parsed as another template token!
    public static func singlePassSubstitute(template: String, replacements: [String: String]) -> String {
        guard !replacements.isEmpty else { return template }
        let sortedKeys = replacements.keys.sorted { $0.count > $1.count }
        let pattern = sortedKeys.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return template
        }
        let nsTemplate = template as NSString
        let matches = regex.matches(in: template, options: [], range: NSRange(location: 0, length: nsTemplate.length))
        guard !matches.isEmpty else { return template }

        var result = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                result += nsTemplate.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let token = nsTemplate.substring(with: match.range)
            result += replacements[token] ?? token
            cursor = match.range.location + match.range.length
        }
        if cursor < nsTemplate.length {
            result += nsTemplate.substring(from: cursor)
        }
        return result
    }

    public static func run(
        action: PopClipActionDefinition,
        ext: PopClipExtension,
        context: SelectionContext,
        matchedText: String,
        renderedTitle: String,
        options: [String: Any]
    ) async -> ActionExecutionResult {
        switch action.kind {
        case .unsupported(let reason):
            return .failure(reason)

        case .infoOnly:
            await MainActor.run {
                PasteboardGuard.writeUserString(renderedTitle)
            }
            return .text(renderedTitle)

        case .keyCombo(let combo):
            guard let parsed = PasteboardGuard.parsePopClipKeyCombo(combo) else {
                return .failure("无法解析快捷键: \(combo)")
            }
            let ok = await MainActor.run { () -> Bool in
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid else {
                    return false
                }
                PasteboardGuard.postKeyCombo(keyCode: parsed.keyCode, flags: parsed.flags)
                return true
            }
            return ok ? .none : .failure("目标应用已失焦，已取消发送快捷键")

        case .url(let template):
            let encoded = encodeQueryComponent(matchedText)
            let encodedURL = encodeQueryComponent(context.detectedURLs.first ?? matchedText)
            var replacements: [String: String] = [
                "***": encoded,
                "{popclip text}": encoded,
                "{popclip url}": encodedURL
            ]
            for (k, v) in options {
                replacements["{popclip option \(k)}"] = encodeQueryComponent("\(v)")
            }
            let urlStr = singlePassSubstitute(template: template, replacements: replacements)
            guard let url = URL(string: urlStr) else {
                return .failure("无效的 URL: \(urlStr)")
            }
            _ = await MainActor.run { NSWorkspace.shared.open(url) }
            return .none

        case .appleScript(let inlineScript, let fileURL):
            let scriptTemplate: String
            if let inlineScript {
                scriptTemplate = inlineScript
            } else if let fileURL, let loaded = try? String(contentsOf: fileURL, encoding: .utf8) {
                scriptTemplate = loaded
            } else {
                return .failure("无法读取 AppleScript 文件")
            }

            // Single-pass lexical substitution prevents user-selected text containing `{popclip ...}` from expanding secrets!
            var replacements: [String: String] = [
                "{popclip text}": escapeForAppleScriptString(matchedText),
                "{popclip full text}": escapeForAppleScriptString(context.text),
                "{popclip browser url}": escapeForAppleScriptString(context.browserURL ?? "")
            ]
            for (k, v) in options {
                let formatted = (v as? Bool).map { $0 ? "1" : "0" } ?? "\(v)"
                replacements["{popclip option \(k)}"] = escapeForAppleScriptString(formatted)
            }
            let finalScript = singlePassSubstitute(template: scriptTemplate, replacements: replacements)

            // Pass script via stdin (`osascript -`) so sensitive text/options never appear in `ps` argv!
            let referencedEnvVars = Self.referencedTextEnvVars(in: scriptTemplate)
            let envResult = buildEnvironment(
                context: context,
                matchedText: matchedText,
                options: options,
                allowStdinFallback: false,
                preferredTextEnvVars: referencedEnvVars
            )
            if let missingVar = envResult.missingRequiredVar {
                return .failure("选中文本超过 AppleScript 环境变量上限（512 KiB，无法传入 \(missingVar)）")
            }
            return await runProcess(
                executable: "/usr/bin/osascript",
                arguments: ["-"],
                stdinText: finalScript,
                workingDirectory: ext.bundleURL,
                env: envResult.env,
                after: action.after,
                targetPID: context.pid
            )

        case .shellScript(let inlineScript, let fileURL, let interpreter):
            let execPath: String
            let args: [String]
            if let fileURL {
                execPath = interpreter.hasPrefix("/") ? interpreter : "/usr/bin/env"
                args = interpreter.hasPrefix("/") ? [fileURL.path] : [interpreter, fileURL.path]
            } else if let inlineScript {
                execPath = interpreter.hasPrefix("/") ? interpreter : "/usr/bin/env"
                args = interpreter.hasPrefix("/") ? ["-c", inlineScript] : [interpreter, "-c", inlineScript]
            } else {
                return .failure("无法读取 Shell 脚本")
            }

            let envResult = buildEnvironment(
                context: context,
                matchedText: matchedText,
                options: options,
                allowStdinFallback: true
            )
            return await runProcess(
                executable: execPath,
                arguments: args,
                stdinText: matchedText,
                workingDirectory: ext.bundleURL,
                env: envResult.env,
                after: action.after,
                targetPID: context.pid
            )

        case .shortcut(let name):
            let envResult = buildEnvironment(
                context: context,
                matchedText: matchedText,
                options: options,
                allowStdinFallback: true
            )
            return await runProcess(
                executable: "/usr/bin/shortcuts",
                arguments: ["run", name],
                stdinText: matchedText,
                workingDirectory: ext.bundleURL,
                env: envResult.env,
                after: action.after,
                targetPID: context.pid
            )

        case .service(let serviceName):
            let ok = await MainActor.run { () -> Bool in
                let pb = NSPasteboard.withUniqueName()
                pb.setString(matchedText, forType: .string)
                return NSPerformService(serviceName, pb)
            }
            return ok ? .none : .failure("未能调用系统服务: \(serviceName)")

        case .javascript(let inlineCode, let fileURL, let isModule):
            let code: String
            if let inlineCode {
                code = inlineCode
            } else if let fileURL, let loaded = try? String(contentsOf: fileURL, encoding: .utf8) {
                code = loaded
            } else {
                return .failure("无法读取 JS 脚本文件")
            }

            let outcome = await JavaScriptRuntime.execute(
                code: code,
                isModule: isModule,
                actionID: action.id,
                bundleURL: ext.bundleURL,
                context: context,
                matchedText: matchedText,
                options: options
            )

            if case .failure = outcome.result {
                return outcome.result
            }
            if let ret = outcome.returnValue, !ret.isEmpty {
                return await applyAfterAction(after: action.after, output: ret, existing: outcome.result, targetPID: context.pid)
            }
            return outcome.result
        }
    }

    public static func escapeForAppleScriptString(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    private static let maxEnvTotalTextBytes = 128 * 1024
    private static let maxAppleScriptEnvTextBytes = 512 * 1024
    private static let allTextEnvKeys = ["POPCLIP_TEXT", "POPCLIP_FULL_TEXT", "POPCLIP_URLENCODED_TEXT", "POPCLIP_HTML"]

    private static func referencedTextEnvVars(in script: String) -> [String] {
        allTextEnvKeys.filter { script.contains($0) }
    }

    private static func buildEnvironment(
        context: SelectionContext,
        matchedText: String,
        options: [String: Any],
        allowStdinFallback: Bool = true,
        preferredTextEnvVars: [String] = []
    ) -> (env: [String: String], missingRequiredVar: String?) {
        var env: [String: String] = [
            "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
            "HOME": NSHomeDirectory(),
            "TMPDIR": ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory(),
            "LANG": ProcessInfo.processInfo.environment["LANG"] ?? "en_US.UTF-8",
            "POPCLIP_URL": context.detectedURLs.first ?? "",
            "POPCLIP_BROWSER_URL": context.browserURL ?? "",
            "POPCLIP_APP_NAME": context.appName,
            "POPCLIP_BUNDLE_IDENTIFIER": context.bundleIdentifier
        ]

        // Budget env text safely below macOS ARG_MAX (~1 MiB).
        // Prioritize any text env vars explicitly referenced by the script (e.g., AppleScript `system attribute`),
        // then fill remaining vars within the remaining budget.
        var budget = allowStdinFallback ? maxEnvTotalTextBytes : maxAppleScriptEnvTextBytes
        let preferredSet = Set(preferredTextEnvVars)
        let orderedKeys = preferredTextEnvVars + allTextEnvKeys.filter { !preferredSet.contains($0) }
        var cachedEncoded: String?
        var missingRequired: String?

        func valueForKey(_ key: String) -> String? {
            switch key {
            case "POPCLIP_TEXT": return matchedText
            case "POPCLIP_FULL_TEXT": return context.text
            case "POPCLIP_URLENCODED_TEXT":
                if matchedText.utf8.count > budget { return nil }
                if let cachedEncoded { return cachedEncoded }
                let enc = encodeQueryComponent(matchedText)
                cachedEncoded = enc
                return enc
            case "POPCLIP_HTML": return context.html ?? ""
            default: return nil
            }
        }

        for key in orderedKeys {
            if let val = valueForKey(key) {
                let bytes = val.utf8.count
                if bytes <= budget {
                    env[key] = val
                    budget -= bytes
                    continue
                }
            }
            if !allowStdinFallback && preferredSet.contains(key) {
                missingRequired = missingRequired ?? key
            } else if key == "POPCLIP_HTML" {
                env[key] = ""
            }
        }

        for (k, v) in options {
            let safeKey = k.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }
            let envKey = "POPCLIP_OPTION_" + String(safeKey)
            if let b = v as? Bool {
                env[envKey] = b ? "1" : "0"
            } else {
                env[envKey] = "\(v)"
            }
        }
        return (env, missingRequired)
    }

    /// Deadlock-free, timeout-enforced, cancellable Process runner:
    /// launches process FIRST, concurrently writes stdin & drains stdout/stderr with 2MB cap, and settles once.
    private static func runProcess(
        executable: String,
        arguments: [String],
        stdinText: String?,
        workingDirectory: URL,
        env: [String: String],
        after: String?,
        targetPID: pid_t,
        timeoutSeconds: Double = 15.0
    ) async -> ActionExecutionResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = env
        proc.currentDirectoryURL = workingDirectory

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let inPipe: Pipe? = stdinText != nil ? Pipe() : nil
        if let inPipe { proc.standardInput = inPipe }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let settleLock = OSAllocatedUnfairLock(initialState: (done: false, timer: Optional<DispatchSourceTimer>.none))
                let settleOnce: @Sendable (ActionExecutionResult) -> Void = { res in
                    let timerToCancel: DispatchSourceTimer?? = settleLock.withLock { st in
                        if st.done { return nil }
                        st.done = true
                        let t = st.timer
                        st.timer = nil
                        return t
                    }
                    guard let timerToCancel else { return }
                    timerToCancel?.cancel()
                    continuation.resume(returning: res)
                }

                let timeoutTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
                timeoutTimer.schedule(deadline: .now() + timeoutSeconds)
                timeoutTimer.setEventHandler {
                    if proc.isRunning { proc.terminate() }
                    settleOnce(.failure("外部脚本执行超时（>\(Int(max(1, timeoutSeconds.rounded())))s）"))
                }
                settleLock.withLock { $0.timer = timeoutTimer }
                timeoutTimer.resume()

                do {
                    try proc.run()
                } catch {
                    timeoutTimer.cancel()
                    settleOnce(.failure("启动脚本失败: \(error.localizedDescription)"))
                    return
                }

                let ioGroup = DispatchGroup()
                let dataLock = OSAllocatedUnfairLock(initialState: (stdout: Data(), stderr: Data()))

                if let stdinText, let inPipe {
                    ioGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        // Prevent SIGPIPE from killing the host when a child exits early without reading stdin!
                        let fd = inPipe.fileHandleForWriting.fileDescriptor
                        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
                        if let data = stdinText.data(using: .utf8) {
                            try? inPipe.fileHandleForWriting.write(contentsOf: data)
                        }
                        try? inPipe.fileHandleForWriting.close()
                        ioGroup.leave()
                    }
                }

                ioGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let chunk = Self.readBounded(handle: outPipe.fileHandleForReading, maxBytes: Self.maxProcessOutputBytes)
                    dataLock.withLock { $0.stdout = chunk }
                    ioGroup.leave()
                }

                ioGroup.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let chunk = Self.readBounded(handle: errPipe.fileHandleForReading, maxBytes: 256 * 1024)
                    dataLock.withLock { $0.stderr = chunk }
                    ioGroup.leave()
                }

                proc.terminationHandler = { finishedProc in
                    ioGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                        timeoutTimer.cancel()
                        let (outData, errData) = dataLock.withLock { ($0.stdout, $0.stderr) }
                        let stdout = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .newlines) ?? ""
                        let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                        if finishedProc.terminationStatus != 0 {
                            let msg = stderr.isEmpty ? "脚本退出码 \(finishedProc.terminationStatus)" : stderr
                            settleOnce(.failure(msg))
                            return
                        }

                        Task {
                            let final = await applyAfterAction(after: after, output: stdout, existing: .none, targetPID: targetPID)
                            settleOnce(final)
                        }
                    }
                }
            }
        } onCancel: {
            if proc.isRunning {
                proc.terminate()
            }
        }
    }

    private static func readBounded(handle: FileHandle, maxBytes: Int) -> Data {
        var buffer = Data()
        while true {
            guard let chunk = try? handle.read(upToCount: 16384), !chunk.isEmpty else {
                break
            }
            if buffer.count < maxBytes {
                let remaining = maxBytes - buffer.count
                buffer.append(chunk.prefix(remaining))
            }
        }
        try? handle.close()
        return buffer
    }

    private static func applyAfterAction(
        after: String?,
        output: String,
        existing: ActionExecutionResult,
        targetPID: pid_t
    ) async -> ActionExecutionResult {
        guard let after = after?.lowercased(), !output.isEmpty else {
            return existing
        }
        switch after {
        case "paste-result":
            let ok = await MainActor.run {
                PasteboardGuard.pasteTextPreservingClipboard(output, expectedPID: targetPID)
            }
            return ok ? .success("已替换") : .text(output)
        case "copy-result":
            await MainActor.run { PasteboardGuard.writeUserString(output) }
            return .success("已拷贝结果")
        case "show-result", "preview-result":
            return .text(output)
        case "show-status":
            return .success(output)
        default:
            return existing
        }
    }
}

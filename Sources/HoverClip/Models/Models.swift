import Foundation
import AppKit

// MARK: - Trigger, Merge & Anti-Overlap Configuration

public enum TriggerMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case microIcon = "micro_icon"        // 微图标两段式（悬停展开）
    case directBar = "direct_bar"        // 选中直接展开工具条
    case modifierOnly = "modifier_only"  // 按住修饰键选词或快捷键触发
    case hotkeyOnly = "hotkey_only"      // 仅全局快捷键触发
    case disabled = "disabled"           // 禁用（仅用于按 App 规则）

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .microIcon: return "微图标悬停展开"
        case .directBar: return "直接展开工具条"
        case .modifierOnly: return "按住修饰键触发"
        case .hotkeyOnly: return "仅快捷键触发"
        case .disabled: return "在此应用禁用"
        }
    }

    public var shortDescription: String {
        switch self {
        case .microIcon: return "选字后在右下方显示极小液态玻璃图标，滑过才展开工具条，零打扰。"
        case .directBar: return "选字后直接弹出完整工具条，并自动避开或融合应用自带浮层。"
        case .modifierOnly: return "仅在选字松开时按住修饰键（默认 Option）才出现。"
        case .hotkeyOnly: return "不自动弹出，仅按全局快捷键手动唤出。"
        case .disabled: return "在此应用内完全不触发。"
        }
    }
}

/// Strategy when the active app renders its own floating text-selection popup (e.g. Notion, Feishu, Word, Notes).
public enum NativePopupStrategy: String, Codable, CaseIterable, Identifiable, Sendable {
    case autoMergeOrDock = "auto_merge_or_dock"  // 可读按钮时合二为一，不可读时紧贴右侧无缝拼接
    case dockCompanion = "dock_companion"        // 始终保留原弹窗，在右侧紧贴吸附 ✨ 扩展胶囊
    case avoidOnly = "avoid_only"                // 仅避障翻转到无遮挡一侧

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .autoMergeOrDock: return "智能合并（优先合二为一，否则右侧贴边拼接）"
        case .dockCompanion: return "右侧无缝拼接（保留原弹窗，紧贴挂载扩展胶囊）"
        case .avoidOnly: return "仅避障错位（翻转到选区另一侧）"
        }
    }

    public var shortDescription: String {
        switch self {
        case .autoMergeOrDock:
            return "通过无障碍接口读取应用浮层按钮并透传 AXPress，合成单一工具条；若目标应用未暴露按钮（如部分 Web/Canvas），自动退化为紧贴其右边缘无缝挂载。"
        case .dockCompanion:
            return "保留应用自带的所有子菜单与调色盘，仅在其浮层右端吸附一个小巧玻璃胶囊，悬停展开 PopClip 插件。"
        case .avoidOnly:
            return "检测到应用自带浮层时自动翻到选区下方或错开显示。"
        }
    }
}

public enum PreferredPosition: String, Codable, CaseIterable, Identifiable, Sendable {
    case below = "below"
    case above = "above"
    case cursorBottomRight = "cursor_bottom_right"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .below: return "文本下方（避开常见格式栏）"
        case .above: return "文本上方"
        case .cursorBottomRight: return "鼠标右下方"
        }
    }
}

public enum TriggerModifier: String, Codable, CaseIterable, Identifiable, Sendable {
    case option = "option"
    case control = "control"
    case command = "command"
    case shift = "shift"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .option: return "Option (⌥)"
        case .control: return "Control (⌃)"
        case .command: return "Command (⌘)"
        case .shift: return "Shift (⇧)"
        }
    }

    public var cgFlag: CGEventFlags {
        switch self {
        case .option: return .maskAlternate
        case .control: return .maskControl
        case .command: return .maskCommand
        case .shift: return .maskShift
        }
    }
}

public enum AppearanceTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "自动跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

public struct AppRule: Codable, Identifiable, Equatable, Sendable {
    public var id: String { bundleIdentifier }
    public var bundleIdentifier: String
    public var appName: String
    public var triggerMode: TriggerMode?
    public var preferredPosition: PreferredPosition?
    public var nativePopupStrategy: NativePopupStrategy?
    public var allowPasteboardFallback: Bool?
    public var verticalOffset: Double

    public init(
        bundleIdentifier: String,
        appName: String,
        triggerMode: TriggerMode? = nil,
        preferredPosition: PreferredPosition? = nil,
        nativePopupStrategy: NativePopupStrategy? = nil,
        allowPasteboardFallback: Bool? = nil,
        verticalOffset: Double = 0
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.triggerMode = triggerMode
        self.preferredPosition = preferredPosition
        self.nativePopupStrategy = nativePopupStrategy
        self.allowPasteboardFallback = allowPasteboardFallback
        self.verticalOffset = verticalOffset
    }
}

public struct BuiltinActionConfig: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var enabled: Bool

    public static let defaults: [BuiltinActionConfig] = [
        BuiltinActionConfig(id: "builtin.search", name: "网页搜索", enabled: true),
        BuiltinActionConfig(id: "builtin.cut", name: "剪切", enabled: true),
        BuiltinActionConfig(id: "builtin.copy", name: "拷贝", enabled: true),
        BuiltinActionConfig(id: "builtin.paste", name: "粘贴", enabled: true),
        BuiltinActionConfig(id: "builtin.lookup", name: "词典查词", enabled: true),
        BuiltinActionConfig(id: "builtin.openurl", name: "打开链接", enabled: true)
    ]
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool = true
    public var defaultTriggerMode: TriggerMode = .microIcon
    public var defaultPosition: PreferredPosition = .below
    public var nativePopupStrategy: NativePopupStrategy = .autoMergeOrDock
    public var triggerModifier: TriggerModifier = .option
    public var enableDoubleOptionTrigger: Bool = true
    public var enableSmartCollisionAvoidance: Bool = true
    public var enableElectronAXWakeup: Bool = true
    public var enablePasteboardFallback: Bool = true
    public var hoverExpandDelayMs: Int = 90
    public var microIconAutoHideSeconds: Double = 5.0
    public var barScale: Double = 1.0
    public var appearance: AppearanceTheme = .system
    public var searchEngineURL: String = "https://www.google.com/search?q=***"
    public var syncPopClipDirectory: Bool = true
    public var enableDiagnosticsCapture: Bool = false
    public var builtinActions: [BuiltinActionConfig] = BuiltinActionConfig.defaults
    public var appRules: [AppRule] = AppSettings.recommendedAppRules
    public var extensionEnabledOverrides: [String: Bool] = [:]
    public var extensionOptionValues: [String: [String: String]] = [:]
    public var extensionOrder: [String] = []

    public static let recommendedAppRules: [AppRule] = [
        AppRule(bundleIdentifier: "notion.id", appName: "Notion", triggerMode: .microIcon, preferredPosition: .below, nativePopupStrategy: .autoMergeOrDock, allowPasteboardFallback: true, verticalOffset: 6),
        AppRule(bundleIdentifier: "com.electron.lark", appName: "飞书 / Lark", triggerMode: .microIcon, preferredPosition: .below, nativePopupStrategy: .autoMergeOrDock, allowPasteboardFallback: true, verticalOffset: 6),
        AppRule(bundleIdentifier: "com.bytedance.feishu", appName: "飞书", triggerMode: .microIcon, preferredPosition: .below, nativePopupStrategy: .autoMergeOrDock, allowPasteboardFallback: true, verticalOffset: 6),
        AppRule(bundleIdentifier: "md.obsidian", appName: "Obsidian", triggerMode: .microIcon, preferredPosition: .below, nativePopupStrategy: .autoMergeOrDock, allowPasteboardFallback: true, verticalOffset: 4),
        AppRule(bundleIdentifier: "com.microsoft.Word", appName: "Microsoft Word", triggerMode: .microIcon, preferredPosition: .below, nativePopupStrategy: .autoMergeOrDock, allowPasteboardFallback: true, verticalOffset: 8),
        AppRule(bundleIdentifier: "com.kingsoft.wpsoffice.mac", appName: "WPS Office", triggerMode: .microIcon, preferredPosition: .above, nativePopupStrategy: .dockCompanion, allowPasteboardFallback: true, verticalOffset: 6),
        AppRule(bundleIdentifier: "com.apple.Terminal", appName: "终端", triggerMode: .hotkeyOnly, preferredPosition: .below, nativePopupStrategy: .avoidOnly, allowPasteboardFallback: false),
        AppRule(bundleIdentifier: "com.googlecode.iterm2", appName: "iTerm2", triggerMode: .hotkeyOnly, preferredPosition: .below, nativePopupStrategy: .avoidOnly, allowPasteboardFallback: false),
        AppRule(bundleIdentifier: "com.mitchellh.ghostty", appName: "Ghostty", triggerMode: .hotkeyOnly, preferredPosition: .below, nativePopupStrategy: .avoidOnly, allowPasteboardFallback: false)
    ]

    public func effectiveTriggerMode(for bundleID: String) -> TriggerMode {
        if let rule = appRules.first(where: { $0.bundleIdentifier == bundleID }), let mode = rule.triggerMode {
            return mode
        }
        return defaultTriggerMode
    }

    public func effectivePosition(for bundleID: String) -> PreferredPosition {
        if let rule = appRules.first(where: { $0.bundleIdentifier == bundleID }), let pos = rule.preferredPosition {
            return pos
        }
        return defaultPosition
    }

    public func effectiveNativePopupStrategy(for bundleID: String) -> NativePopupStrategy {
        if let rule = appRules.first(where: { $0.bundleIdentifier == bundleID }), let strategy = rule.nativePopupStrategy {
            return strategy
        }
        return nativePopupStrategy
    }

    public func effectivePasteboardFallback(for bundleID: String) -> Bool {
        if let rule = appRules.first(where: { $0.bundleIdentifier == bundleID }), let fb = rule.allowPasteboardFallback {
            return fb
        }
        return enablePasteboardFallback
    }

    public func effectiveVerticalOffset(for bundleID: String) -> CGFloat {
        if let rule = appRules.first(where: { $0.bundleIdentifier == bundleID }) {
            return CGFloat(rule.verticalOffset)
        }
        return 0
    }
}

// MARK: - Selection Context & Diagnostics

public enum ExtractionMethod: String, Sendable {
    case accessibilityDirect = "L1: AX 直读"
    case accessibilityRangeSlice = "L1b: AX Range 切片"
    case accessibilityElectronWakeup = "L2: Electron AX 唤醒重试"
    case pasteboardFallback = "L3: 静默剪贴板兜底"
    case none = "未提取到文本"
}

public struct SelectionContext: Sendable {
    public let text: String
    public let html: String?
    public let selectionRect: CGRect?       // AppKit global coordinates (bottom-left origin)
    public let mouseLocation: CGPoint       // AppKit global coordinates (bottom-left origin)
    public let appName: String
    public let bundleIdentifier: String
    public let pid: pid_t
    public let isEditable: Bool
    public let supportsFormatting: Bool
    public let browserURL: String?
    public let extractionMethod: ExtractionMethod
    public let extractionTimeMs: Double
    public let triggerReason: String
    public let timestamp: Date

    public init(
        text: String,
        html: String?,
        selectionRect: CGRect?,
        mouseLocation: CGPoint,
        appName: String,
        bundleIdentifier: String,
        pid: pid_t,
        isEditable: Bool,
        supportsFormatting: Bool,
        browserURL: String?,
        extractionMethod: ExtractionMethod,
        extractionTimeMs: Double,
        triggerReason: String,
        timestamp: Date
    ) {
        self.text = text
        self.html = html
        self.selectionRect = selectionRect
        self.mouseLocation = mouseLocation
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.pid = pid
        self.isEditable = isEditable
        self.supportsFormatting = supportsFormatting
        self.browserURL = browserURL
        self.extractionMethod = extractionMethod
        self.extractionTimeMs = extractionTimeMs
        self.triggerReason = triggerReason
        self.timestamp = timestamp
    }

    public var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var detectedURLs: [String] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return detector.matches(in: text, options: [], range: range).compactMap { $0.url?.absoluteString }
    }

    public var detectedEmails: [String] {
        detectedURLs.compactMap { urlStr -> String? in
            if urlStr.lowercased().hasPrefix("mailto:") {
                return String(urlStr.dropFirst("mailto:".count))
            }
            return nil
        }
    }

    public var detectedPaths: [String] {
        let trimmed = trimmedText
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            return [trimmed]
        }
        return []
    }

    /// Smart CJK + Latin word count
    public var wordCount: Int {
        let trimmed = trimmedText
        if trimmed.isEmpty { return 0 }
        var count = 0
        var inLatinWord = false
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            let isCJK = (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3040...0x30FF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
            if isCJK {
                if inLatinWord {
                    count += 1
                    inLatinWord = false
                }
                count += 1
            } else if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "-" {
                inLatinWord = true
            } else {
                if inLatinWord {
                    count += 1
                    inLatinWord = false
                }
            }
        }
        if inLatinWord { count += 1 }
        return count
    }

    public var charCount: Int {
        text.count
    }

    public var lineCount: Int {
        text.isEmpty ? 0 : text.components(separatedBy: .newlines).count
    }
}

public struct DiagnosticEvent: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let appName: String
    public let bundleID: String
    public let triggerReason: String
    public let method: ExtractionMethod
    public let durationMs: Double
    public let textPreview: String
    public let obstacleSummary: String
    public let placementSummary: String
}

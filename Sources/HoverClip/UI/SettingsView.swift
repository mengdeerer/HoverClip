import SwiftUI
import AppKit
import Settings
import KeyboardShortcuts
import UniformTypeIdentifiers

/// Builds the native macOS Settings window using Sindre Sorhus's `Settings` package
/// (inherits authentic macOS 26 Tahoe Liquid Glass preference toolbar & animated pane transitions).
@MainActor
public enum HoverClipSettingsWindow {
    public static func makeController(
        store: SettingsStore,
        extensionManager: PopClipExtensionManager,
        onRetryEventMonitor: @escaping () -> Void
    ) -> SettingsWindowController {
        let panes: [SettingsPaneConvertible] = [
            Prefs.Pane(
                identifier: .general,
                title: "通用",
                toolbarIcon: NSImage(systemSymbolName: "switch.2", accessibilityDescription: "通用")!
            ) {
                GeneralSettingsPane(store: store, onRetryEventMonitor: onRetryEventMonitor)
                    .tint(DesignTokens.brandAccent)
            },
            Prefs.Pane(
                identifier: .rules,
                title: "应用规则",
                toolbarIcon: NSImage(systemSymbolName: "app.badge.checkmark", accessibilityDescription: "应用规则")!
            ) {
                AppRulesSettingsPane(store: store)
                    .tint(DesignTokens.brandAccent)
            },
            Prefs.Pane(
                identifier: .extensions,
                title: "插件与操作",
                toolbarIcon: NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: "插件与操作")!
            ) {
                ExtensionsSettingsPane(store: store, extensionManager: extensionManager)
                    .tint(DesignTokens.brandAccent)
            },
            Prefs.Pane(
                identifier: .diagnostics,
                title: "诊断",
                toolbarIcon: NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "诊断")!
            ) {
                DiagnosticsSettingsPane(store: store)
                    .tint(DesignTokens.brandAccent)
            }
        ]

        return SettingsWindowController(
            panes: panes,
            style: .toolbarItems,
            animated: true,
            hidesToolbarForSingleItem: false
        )
    }
}

// MARK: - Pane 1: General (Native Grouped Form)

private struct GeneralSettingsPane: View {
    @ObservedObject var store: SettingsStore
    let onRetryEventMonitor: () -> Void
    @State private var axTrusted = TextExtractor.isAccessibilityTrusted(prompt: false)

    var body: some View {
        Form {
            if !axTrusted || store.eventTapError != nil {
                Section {
                    HStack(spacing: DesignTokens.spaceM) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(!axTrusted ? "需要「辅助功能」权限" : "全局事件监听未就绪")
                                .font(.headline)
                            Text(store.eventTapError ?? "用于读取选区、识别应用自带浮层并执行无焦点透传操作。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("前往授权") {
                            _ = TextExtractor.isAccessibilityTrusted(prompt: true)
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("重试监听") {
                            axTrusted = TextExtractor.isAccessibilityTrusted(prompt: false)
                            onRetryEventMonitor()
                        }
                    }
                    .padding(.vertical, DesignTokens.spaceXS)
                }
            }

            Section("激活与浮层融合") {
                Toggle("启用 HoverClip 划词监测", isOn: $store.settings.isEnabled)

                Picker("默认交互模式", selection: $store.settings.defaultTriggerMode) {
                    ForEach([TriggerMode.microIcon, .directBar, .modifierOnly, .hotkeyOnly]) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Text(store.settings.defaultTriggerMode.shortDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if store.settings.defaultTriggerMode == .modifierOnly {
                    Picker("触发修饰键", selection: $store.settings.triggerModifier) {
                        ForEach(TriggerModifier.allCases) { mod in
                            Text(mod.displayName).tag(mod)
                        }
                    }
                }

                Picker("遇到 App 自带浮层时", selection: $store.settings.nativePopupStrategy) {
                    ForEach(NativePopupStrategy.allCases) { strategy in
                        Text(strategy.displayName).tag(strategy)
                    }
                }
                Text(store.settings.nativePopupStrategy.shortDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("无浮层时默认位置", selection: $store.settings.defaultPosition) {
                    ForEach(PreferredPosition.allCases) { pos in
                        Text(pos.displayName).tag(pos)
                    }
                }

                Toggle("智能避障（自动检测同进程浮动窗口并翻转）", isOn: $store.settings.enableSmartCollisionAvoidance)

                if store.settings.defaultTriggerMode == .microIcon {
                    LabeledContent("悬停展开延迟") {
                        HStack(spacing: DesignTokens.spaceS) {
                            Slider(
                                value: Binding(
                                    get: { Double(store.settings.hoverExpandDelayMs) },
                                    set: { store.settings.hoverExpandDelayMs = Int($0) }
                                ),
                                in: 0...300,
                                step: 15
                            )
                            .frame(width: 150)
                            Text("\(store.settings.hoverExpandDelayMs) ms")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 46, alignment: .trailing)
                        }
                    }

                    LabeledContent("未触碰自动隐藏") {
                        HStack(spacing: DesignTokens.spaceS) {
                            Slider(value: $store.settings.microIconAutoHideSeconds, in: 2...10, step: 0.5)
                                .frame(width: 150)
                            Text(String(format: "%.1f s", store.settings.microIconAutoHideSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 46, alignment: .trailing)
                        }
                    }
                }
            }

            Section("三层高可靠取词与快捷键") {
                Toggle("L2: 自动唤醒 Electron / Chrome 无障碍树并异步补查", isOn: $store.settings.enableElectronAXWakeup)
                Toggle("L3: AX 失败时静默 Cmd+C 兜底（尽力备份与还原剪贴板）", isOn: $store.settings.enablePasteboardFallback)
                Toggle("双击 Option 键随时补触发", isOn: $store.settings.enableDoubleOptionTrigger)

                KeyboardShortcuts.Recorder("手动唤出工具条", name: .triggerHoverClip)
                KeyboardShortcuts.Recorder("打开居中命令面板", name: .openCommandPalette)
            }

            Section("外观与搜索") {
                LabeledContent("工具条缩放") {
                    HStack(spacing: DesignTokens.spaceS) {
                        Text("小").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $store.settings.barScale, in: 0.85...1.25, step: 0.05)
                            .frame(width: 150)
                        Text("大").font(.caption).foregroundStyle(.secondary)
                    }
                }

                Picker("外观", selection: $store.settings.appearance) {
                    ForEach(AppearanceTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }

                TextField("搜索引擎 URL（使用 *** 占位）", text: $store.settings.searchEngineURL)
            }
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 570)
        .onAppear {
            axTrusted = TextExtractor.isAccessibilityTrusted(prompt: false)
        }
    }
}

// MARK: - Pane 2: Per-App Rules

private struct AppRulesSettingsPane: View {
    @ObservedObject var store: SettingsStore

    private var runningApps: [(bundleID: String, name: String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .compactMap { app -> (String, String)? in
                guard let bid = app.bundleIdentifier, bid != Bundle.main.bundleIdentifier else { return nil }
                return (bid, app.localizedName ?? bid)
            }
            .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("为冲突较多或特殊的应用单独配置融合策略、触发模式与兜底规则。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Menu("添加运行中应用") {
                    ForEach(runningApps, id: \.bundleID) { app in
                        Button(app.name) {
                            store.updateRule(for: app.bundleID, appName: app.name) { rule in
                                rule.triggerMode = .microIcon
                                rule.nativePopupStrategy = .autoMergeOrDock
                                rule.preferredPosition = .below
                            }
                        }
                    }
                }
                .menuStyle(.borderedButton)
                .fixedSize()
            }
            .padding(.horizontal, DesignTokens.spaceL)
            .padding(.vertical, DesignTokens.spaceM)

            Divider()

            Form {
                ForEach($store.settings.appRules) { $rule in
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.appName).font(.headline)
                                Text(rule.bundleIdentifier)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                store.removeRule(bundleID: rule.bundleIdentifier)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }

                        Picker("交互模式", selection: Binding(
                            get: { rule.triggerMode ?? store.settings.defaultTriggerMode },
                            set: { rule.triggerMode = $0 }
                        )) {
                            ForEach(TriggerMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }

                        Picker("浮层融合策略", selection: Binding(
                            get: { rule.nativePopupStrategy ?? store.settings.nativePopupStrategy },
                            set: { rule.nativePopupStrategy = $0 }
                        )) {
                            ForEach(NativePopupStrategy.allCases) { strat in
                                Text(strat.displayName).tag(strat)
                            }
                        }

                        Toggle("允许静默 Cmd+C 兜底取词", isOn: Binding(
                            get: { rule.allowPasteboardFallback ?? store.settings.enablePasteboardFallback },
                            set: { rule.allowPasteboardFallback = $0 }
                        ))
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 580, height: 520)
    }
}

// MARK: - Pane 3: Extensions & Built-in Actions

private struct ExtensionsSettingsPane: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var extensionManager: PopClipExtensionManager

    @State private var showSnippetSheet = false
    @State private var snippetInput = """
    // #popclip
    // name: 转大写
    // icon: symbol:textformat.size.larger
    // after: paste-result
    return popclip.input.text.toUpperCase();
    """
    @State private var alertMessage: String?

    var body: some View {
        Form {
            Section("内置操作") {
                ForEach($store.settings.builtinActions) { $action in
                    Toggle(action.name, isOn: $action.enabled)
                }
            }

            Section("PopClip 插件兼容") {
                Toggle("自动同步本机 PopClip 插件目录", isOn: $store.settings.syncPopClipDirectory)
                    .onChange(of: store.settings.syncPopClipDirectory) { _, _ in
                        extensionManager.reload()
                    }
                Text("只读加载 ~/Library/Application Support/PopClip/Extensions；密钥类选项均存入 macOS 钥匙串。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: DesignTokens.spaceS) {
                    Button("重新扫描") { extensionManager.reload() }
                    Button("导入 .popclipext / .popclipextz") { importPackagePanel() }
                    Button("粘贴 #popclip 片段") { showSnippetSheet = true }
                    Spacer()
                    Text(extensionManager.lastLoadSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("已加载插件（\(extensionManager.extensions.count)）") {
                if extensionManager.extensions.isEmpty {
                    Text("尚未发现 PopClip 插件。可开启上方同步开关，或导入 .popclipext 包 / #popclip 片段。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(extensionManager.extensions) { ext in
                        ExtensionRow(ext: ext, store: store, extensionManager: extensionManager)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 540)
        .sheet(isPresented: $showSnippetSheet) {
            VStack(alignment: .leading, spacing: DesignTokens.spaceM) {
                Text("安装 #popclip 代码片段")
                    .font(.headline)
                Text("支持 PopClip YAML、JavaScript (//)、Shell (#) 与 AppleScript (--) 片段格式。请仅安装你信任来源的脚本。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextEditor(text: $snippetInput)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 220)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))

                HStack {
                    Spacer()
                    Button("取消") { showSnippetSheet = false }
                    Button("安装片段") {
                        do {
                            let ext = try extensionManager.installSnippet(snippetInput)
                            showSnippetSheet = false
                            alertMessage = "已成功安装插件「\(ext.displayName)」"
                        } catch {
                            alertMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(DesignTokens.spaceL)
            .frame(width: 480)
        }
        .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func importPackagePanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "popclipext") ?? .folder,
            UTType(filenameExtension: "popclipextz") ?? .zip,
            .zip
        ]
        panel.message = "选择可信的 .popclipext 文件夹或 .popclipextz 压缩包"
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    let ext = try await extensionManager.installPackage(from: url)
                    alertMessage = "已导入「\(ext.displayName)」(\(ext.actions.count) 个动作)"
                } catch {
                    alertMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct ExtensionRow: View {
    let ext: PopClipExtension
    @ObservedObject var store: SettingsStore
    @ObservedObject var extensionManager: PopClipExtensionManager
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spaceS) {
            HStack(spacing: DesignTokens.spaceM) {
                if let img = PopClipIconRenderer.shared.image(for: ext.icon, pointSize: 18) {
                    Image(nsImage: img)
                        .renderingMode(img.isTemplate ? .template : .original)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "puzzlepiece.extension")
                        .frame(width: 22, height: 22)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(ext.displayName).font(.body.weight(.medium))
                        Text(ext.configFormat)
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(DesignTokens.brandAccent.opacity(0.14)))
                        Text(ext.source.rawValue)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !ext.displayDescription.isEmpty {
                        Text(ext.displayDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }

                Spacer()

                if !ext.options.isEmpty {
                    Button(expanded ? "收起" : "选项") {
                        expanded.toggle()
                    }
                    .controlSize(.small)
                }

                if ext.source == .hoverClipLocal {
                    Button(role: .destructive) {
                        extensionManager.deleteLocalExtension(ext)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                }

                Toggle("", isOn: Binding(
                    get: { store.isExtensionEnabled(ext.identifier, defaultEnabled: ext.defaultEnabled) },
                    set: { store.setExtensionEnabled(ext.identifier, enabled: $0) }
                ))
                .labelsHidden()
            }

            if expanded && !ext.options.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.spaceS) {
                    ForEach(ext.options) { opt in
                        ExtensionOptionControl(extID: ext.identifier, option: opt, store: store)
                    }
                }
                .padding(.leading, 32)
                .padding(.top, DesignTokens.spaceXS)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct ExtensionOptionControl: View {
    let extID: String
    let option: PopClipOption
    @ObservedObject var store: SettingsStore

    var body: some View {
        switch option.type {
        case .boolean:
            Toggle(option.label, isOn: Binding(
                get: {
                    let v = store.optionValue(extensionID: extID, optionID: option.identifier, type: .boolean, defaultValue: option.defaultValue)
                    return v == "1" || v.lowercased() == "true"
                },
                set: { store.setOptionValue(extensionID: extID, optionID: option.identifier, type: .boolean, value: $0 ? "1" : "0") }
            ))
        case .string:
            TextField(option.label, text: Binding(
                get: { store.optionValue(extensionID: extID, optionID: option.identifier, type: .string, defaultValue: option.defaultValue) },
                set: { store.setOptionValue(extensionID: extID, optionID: option.identifier, type: .string, value: $0) }
            ))
        case .secret:
            SecureField("\(option.label)（钥匙串存储）", text: Binding(
                get: { store.optionValue(extensionID: extID, optionID: option.identifier, type: .secret, defaultValue: "") },
                set: { store.setOptionValue(extensionID: extID, optionID: option.identifier, type: .secret, value: $0) }
            ))
        case .multiple:
            Picker(option.label, selection: Binding(
                get: { store.optionValue(extensionID: extID, optionID: option.identifier, type: .multiple, defaultValue: option.defaultValue) },
                set: { store.setOptionValue(extensionID: extID, optionID: option.identifier, type: .multiple, value: $0) }
            )) {
                ForEach(Array(option.values.indices), id: \.self) { idx in
                    Text(option.labelForValue(at: idx)).tag(option.values[idx])
                }
            }
        case .heading:
            Text(option.label).font(.subheadline).bold()
        }
    }
}

// MARK: - Pane 4: Live Diagnostics (Opt-In Privacy Toggle)

private struct DiagnosticsSettingsPane: View {
    @ObservedObject var store: SettingsStore

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Toggle("记录划词诊断日志（仅存内存，退出清空）", isOn: $store.settings.enableDiagnosticsCapture)
                    .font(.caption)
                Spacer()
                Button("清空") {
                    store.diagnostics.removeAll()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, DesignTokens.spaceL)
            .padding(.vertical, DesignTokens.spaceM)

            Divider()

            if !store.settings.enableDiagnosticsCapture && store.diagnostics.isEmpty {
                ContentUnavailableView(
                    "诊断记录默认关闭",
                    systemImage: "lock.shield",
                    description: Text("开启上方开关后，切到任意应用划词即可实时查看取词层级、耗时与避障决策。")
                )
            } else if store.diagnostics.isEmpty {
                ContentUnavailableView(
                    "暂无触发记录",
                    systemImage: "text.cursor",
                    description: Text("切到任意应用选中一段文字，这里会显示取词层级与避障定位详情。")
                )
            } else {
                List(store.diagnostics) { ev in
                    VStack(alignment: .leading, spacing: DesignTokens.spaceXS) {
                        HStack {
                            Text(Self.timeFormatter.string(from: ev.timestamp))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(ev.appName).font(.subheadline.weight(.semibold))
                            Text("· \(ev.triggerReason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.0f ms", ev.durationMs))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ev.durationMs > 120 ? .orange : .green)
                        }
                        HStack(spacing: DesignTokens.spaceM) {
                            Label(ev.method.rawValue, systemImage: "text.cursor")
                                .font(.caption)
                            Label("\(ev.obstacleSummary) → \(ev.placementSummary)", systemImage: "rectangle.on.rectangle.angled")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("「\(ev.textPreview)」")
                            .font(.caption.monospaced())
                            .foregroundStyle(.primary.opacity(0.8))
                            .lineLimit(1)
                    }
                    .padding(.vertical, DesignTokens.spaceXS)
                }
            }
        }
        .frame(width: 580, height: 480)
    }
}

import SwiftUI
import AppKit
import Settings
import KeyboardShortcuts
import UniformTypeIdentifiers

/// Native macOS Settings window (3 clean PopClip-style panes: 通用 / 操作 / 应用).
/// Technical knobs and diagnostics are tucked neatly inside a collapsible "高级设置" drawer.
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
                identifier: .actions,
                title: "操作",
                toolbarIcon: NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: "操作")!
            ) {
                ActionsSettingsPane(store: store, extensionManager: extensionManager)
                    .tint(DesignTokens.brandAccent)
            },
            Prefs.Pane(
                identifier: .apps,
                title: "应用",
                toolbarIcon: NSImage(systemSymbolName: "app.badge.checkmark", accessibilityDescription: "应用")!
            ) {
                AppsSettingsPane(store: store)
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

// MARK: - Pane 1: General (Clean Essentials + Collapsible Advanced Drawer)

private struct GeneralSettingsPane: View {
    @ObservedObject var store: SettingsStore
    let onRetryEventMonitor: () -> Void

    @State private var axTrusted = TextExtractor.isAccessibilityTrusted(prompt: false)
    @State private var showAdvanced = false
    @State private var showDiagnosticsSheet = false

    var body: some View {
        Form {
            if !axTrusted || store.eventTapError != nil {
                Section {
                    HStack(spacing: DesignTokens.spaceM) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(!axTrusted ? "请授予「辅助功能」权限" : "划词监听未就绪")
                                .font(.headline)
                            Text("授权后即可在任意应用中选中文字并呼出工具条。")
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
                        Button("重试") {
                            axTrusted = TextExtractor.isAccessibilityTrusted(prompt: false)
                            onRetryEventMonitor()
                        }
                    }
                    .padding(.vertical, DesignTokens.spaceXS)
                }
            }

            Section("激活") {
                Toggle("自动出现", isOn: $store.settings.isEnabled)

                Picker("出现方式", selection: $store.settings.defaultTriggerMode) {
                    ForEach([TriggerMode.microIcon, .directBar, .modifierOnly, .hotkeyOnly]) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if store.settings.defaultTriggerMode == .modifierOnly {
                    Picker("触发修饰键", selection: $store.settings.triggerModifier) {
                        ForEach(TriggerModifier.allCases) { mod in
                            Text(mod.displayName).tag(mod)
                        }
                    }
                }

                KeyboardShortcuts.Recorder("键盘快捷键", name: .triggerHoverClip)
                KeyboardShortcuts.Recorder("居中命令面板", name: .openCommandPalette)
            }

            Section("外观") {
                LabeledContent("大小") {
                    HStack(spacing: DesignTokens.spaceS) {
                        Text("小").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $store.settings.barScale, in: 0.85...1.25, step: 0.05)
                            .frame(width: 160)
                        Text("大").font(.caption).foregroundStyle(.secondary)
                    }
                }

                Picker("样式", selection: $store.settings.appearance) {
                    ForEach(AppearanceTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }

                Picker("位置", selection: $store.settings.defaultPosition) {
                    ForEach(PreferredPosition.allCases) { pos in
                        Text(pos.displayName).tag(pos)
                    }
                }
            }

            Section {
                DisclosureGroup("高级设置", isExpanded: $showAdvanced) {
                    Picker("遇到应用自带浮层", selection: $store.settings.nativePopupStrategy) {
                        ForEach(NativePopupStrategy.allCases) { strategy in
                            Text(strategy.displayName).tag(strategy)
                        }
                    }

                    Toggle("智能避障翻转", isOn: $store.settings.enableSmartCollisionAvoidance)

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
                                .frame(width: 140)
                                Text("\(store.settings.hoverExpandDelayMs) ms")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, alignment: .trailing)
                            }
                        }

                        LabeledContent("未触碰自动隐藏") {
                            HStack(spacing: DesignTokens.spaceS) {
                                Slider(value: $store.settings.microIconAutoHideSeconds, in: 2...10, step: 0.5)
                                    .frame(width: 140)
                                Text(String(format: "%.1f s", store.settings.microIconAutoHideSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, alignment: .trailing)
                            }
                        }
                    }

                    Toggle("Electron / 浏览器选区兼容增强", isOn: $store.settings.enableElectronAXWakeup)
                    Toggle("剪贴板兜底取词（尽力还原）", isOn: $store.settings.enablePasteboardFallback)
                    Toggle("双击 Option 键手动补触发", isOn: $store.settings.enableDoubleOptionTrigger)

                    TextField("搜索引擎", text: $store.settings.searchEngineURL)

                    HStack {
                        Toggle("记录诊断日志", isOn: $store.settings.enableDiagnosticsCapture)
                        Spacer()
                        Button("查看诊断…") {
                            showDiagnosticsSheet = true
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: showAdvanced ? 560 : 410)
        .animation(.easeInOut(duration: 0.18), value: showAdvanced)
        .onAppear {
            axTrusted = TextExtractor.isAccessibilityTrusted(prompt: false)
        }
        .sheet(isPresented: $showDiagnosticsSheet) {
            DiagnosticsSheetView(store: store, onClose: { showDiagnosticsSheet = false })
        }
    }
}

// MARK: - Pane 2: Actions & PopClip Extensions

private struct ActionsSettingsPane: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var extensionManager: PopClipExtensionManager

    @State private var showSnippetSheet = false
    @State private var snippetInput = """
    // #hoverclip
    // name: 转大写
    // icon: symbol:textformat.size.larger
    // after: paste-result
    return popclip.input.text.toUpperCase();
    """
    @State private var alertMessage: String?

    var body: some View {
        Form {
            Section("基础操作") {
                ForEach($store.settings.builtinActions) { $action in
                    Toggle(action.name, isOn: $action.enabled)
                }
            }

            Section {
                if extensionManager.extensions.isEmpty {
                    Text("尚未安装扩展。点击右上角可手动导入 .hoverclipext / .popclipext 扩展包，或粘贴脚本片段。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(extensionManager.extensions) { ext in
                        ExtensionRow(ext: ext, store: store, extensionManager: extensionManager)
                    }
                }
            } header: {
                HStack {
                    Text("扩展插件（\(extensionManager.extensions.count)）")
                    Spacer()
                    Button("导入…") { importPackagePanel() }
                        .controlSize(.small)
                    Button("代码片段…") { showSnippetSheet = true }
                        .controlSize(.small)
                }
            } footer: {
                Text("扩展保存在 ~/Library/Application Support/HoverClip/Extensions，不会自动扫描其他应用目录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 470)
        .sheet(isPresented: $showSnippetSheet) {
            VStack(alignment: .leading, spacing: DesignTokens.spaceM) {
                Text("添加扩展代码片段")
                    .font(.headline)
                Text("支持 YAML、JavaScript (//)、Shell (#) 与 AppleScript (--) 片段（兼容 #hoverclip / #popclip 头部）。请仅安装可信来源脚本。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextEditor(text: $snippetInput)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 200)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))

                HStack {
                    Spacer()
                    Button("取消") { showSnippetSheet = false }
                    Button("安装") {
                        do {
                            let ext = try extensionManager.installSnippet(snippetInput)
                            showSnippetSheet = false
                            alertMessage = "已安装「\(ext.displayName)」"
                        } catch {
                            alertMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(DesignTokens.spaceL)
            .frame(width: 460)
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
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [
            UTType(filenameExtension: "hoverclipext") ?? .folder,
            UTType(filenameExtension: "popclipext") ?? .folder,
            UTType(filenameExtension: "popclipextz") ?? .zip,
            .zip
        ]
        panel.message = "选择一个或多个可信的 .hoverclipext / .popclipext 扩展包"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            let urls = panel.urls
            Task {
                var importedNames: [String] = []
                var lastError: String?
                for url in urls {
                    do {
                        let ext = try await extensionManager.installPackage(from: url)
                        importedNames.append(ext.displayName)
                    } catch {
                        lastError = error.localizedDescription
                    }
                }
                if !importedNames.isEmpty {
                    alertMessage = "已导入：\(importedNames.joined(separator: "、"))"
                } else if let lastError {
                    alertMessage = lastError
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
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: "puzzlepiece.extension")
                        .frame(width: 20, height: 20)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(ext.displayName).font(.body.weight(.medium))
                    if !ext.displayDescription.isEmpty {
                        Text(ext.displayDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
                .padding(.leading, 30)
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
            SecureField("\(option.label)（钥匙串）", text: Binding(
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

// MARK: - Pane 3: Compact Per-App Rules (Advanced per-app options tucked cleanly in disclosure)

private struct AppsSettingsPane: View {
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
        Form {
            Section {
                ForEach($store.settings.appRules) { $rule in
                    AppRuleCompactRow(rule: $rule, store: store)
                }
            } header: {
                HStack {
                    Text("按应用自定义行为")
                    Spacer()
                    Menu("添加应用") {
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
                    .controlSize(.small)
                    .fixedSize()
                }
            } footer: {
                Text("工具条最右侧的设置按钮也可以随时为当前应用切换规则。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 450)
    }
}

private struct AppRuleCompactRow: View {
    @Binding var rule: AppRule
    @ObservedObject var store: SettingsStore
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spaceS) {
            HStack(spacing: DesignTokens.spaceS) {
                Text(rule.appName)
                    .font(.body.weight(.medium))
                Spacer()
                Picker("", selection: Binding(
                    get: { rule.triggerMode ?? store.settings.defaultTriggerMode },
                    set: { rule.triggerMode = $0 }
                )) {
                    ForEach(TriggerMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 145)

                Button {
                    showDetail.toggle()
                } label: {
                    Image(systemName: showDetail ? "chevron.up" : "slider.horizontal.3")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("展开该应用的高级选项")

                Button(role: .destructive) {
                    store.removeRule(bundleID: rule.bundleIdentifier)
                } label: {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }

            if showDetail {
                VStack(alignment: .leading, spacing: DesignTokens.spaceS) {
                    Picker("自带浮层处理", selection: Binding(
                        get: { rule.nativePopupStrategy ?? store.settings.nativePopupStrategy },
                        set: { rule.nativePopupStrategy = $0 }
                    )) {
                        ForEach(NativePopupStrategy.allCases) { strat in
                            Text(strat.displayName).tag(strat)
                        }
                    }
                    Toggle("允许剪贴板兜底取词", isOn: Binding(
                        get: { rule.allowPasteboardFallback ?? store.settings.enablePasteboardFallback },
                        set: { rule.allowPasteboardFallback = $0 }
                    ))
                }
                .font(.caption)
                .padding(.leading, DesignTokens.spaceM)
                .padding(.vertical, DesignTokens.spaceXS)
            }
        }
    }
}

// MARK: - Diagnostics Sheet (Hidden under Advanced)

private struct DiagnosticsSheetView: View {
    @ObservedObject var store: SettingsStore
    let onClose: () -> Void

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("划词诊断日志")
                    .font(.headline)
                Spacer()
                Toggle("记录中", isOn: $store.settings.enableDiagnosticsCapture)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Button("清空") { store.diagnostics.removeAll() }
                    .controlSize(.small)
                Button("完成", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(DesignTokens.spaceM)

            Divider()

            if store.diagnostics.isEmpty {
                ContentUnavailableView(
                    "暂无记录",
                    systemImage: "waveform.path.ecg",
                    description: Text("开启记录后去任意应用划词，即可查看取词方式、耗时与避障位置。")
                )
            } else {
                List(store.diagnostics) { ev in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(Self.timeFormatter.string(from: ev.timestamp))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(ev.appName).font(.subheadline.weight(.medium))
                            Text("· \(ev.triggerReason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.0f ms", ev.durationMs))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ev.durationMs > 120 ? .orange : .green)
                        }
                        Text("\(ev.method.rawValue) · \(ev.obstacleSummary) → \(ev.placementSummary)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(width: 520, height: 380)
    }
}

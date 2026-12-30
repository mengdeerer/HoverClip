import Foundation
import AppKit
import SwiftUI
import Settings
import KeyboardShortcuts

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settingsStore = SettingsStore.shared
    private let extensionManager = PopClipExtensionManager.shared
    private let extractor = TextExtractor()
    private let floatingBarController = FloatingBarController()
    private lazy var paletteController = CommandPaletteController(barController: floatingBarController)
    private lazy var eventMonitor = EventMonitor()
    private lazy var settingsWindowController: SettingsWindowController = {
        HoverClipSettingsWindow.makeController(
            store: settingsStore,
            extensionManager: extensionManager,
            onRetryEventMonitor: { [weak self] in self?.startEventMonitorWithStatus() }
        )
    }()

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var activeExtractionTask: Task<Void, Never>?
    private var axPollTimer: Timer?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupStatusBar()
        setupEventPipeline()
        setupHotKeys()
        setupWorkspaceObservers()

        if !TextExtractor.isAccessibilityTrusted(prompt: true) {
            openSettings()
            startAccessibilityPollTimer()
        } else {
            startEventMonitorWithStatus()
            if !eventMonitor.isRunning {
                openSettings()
            }
        }
    }

    /// Ensures clicking HoverClip.app in /Applications, Finder, Spotlight or Raycast while already running
    /// brings the Settings window to the front instead of silently doing nothing.
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        eventMonitor.stop()
    }

    private func startEventMonitorWithStatus() {
        let started = eventMonitor.start()
        settingsStore.eventTapError = started ? nil : eventMonitor.lastStartError
    }

    // MARK: - Status Bar (In-Place Menu Update, Bespoke Vector Icon)

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = HoverClipMenuBarIcon.makeImage()
            button.image?.accessibilityDescription = "HoverClip"
        }
        let menu = NSMenu()
        menu.delegate = self
        populateStatusMenu(menu)
        item.menu = menu
        self.statusMenu = menu
        self.statusItem = item
    }

    private func populateStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let toggleItem = NSMenuItem(
            title: settingsStore.settings.isEnabled ? "已启用划词监测" : "已暂停划词监测",
            action: #selector(toggleEnabled),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.state = settingsStore.settings.isEnabled ? .on : .off
        menu.addItem(toggleItem)

        let triggerNow = NSMenuItem(title: "立即对当前选中文本触发", action: #selector(triggerManualNow), keyEquivalent: "")
        triggerNow.target = self
        menu.addItem(triggerNow)

        let paletteNow = NSMenuItem(title: "打开居中命令面板", action: #selector(openPaletteNow), keyEquivalent: "")
        paletteNow.target = self
        menu.addItem(paletteNow)

        menu.addItem(.separator())

        let modeSubmenu = NSMenu()
        for mode in [TriggerMode.microIcon, .directBar, .modifierOnly, .hotkeyOnly] {
            let mi = NSMenuItem(title: mode.displayName, action: #selector(selectGlobalMode(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = mode.rawValue
            mi.state = settingsStore.settings.defaultTriggerMode == mode ? .on : .off
            modeSubmenu.addItem(mi)
        }
        let modeParent = NSMenuItem(title: "默认交互模式", action: nil, keyEquivalent: "")
        modeParent.submenu = modeSubmenu
        menu.addItem(modeParent)

        let mergeSubmenu = NSMenu()
        for strat in NativePopupStrategy.allCases {
            let mi = NSMenuItem(title: strat.displayName, action: #selector(selectPopupStrategy(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = strat.rawValue
            mi.state = settingsStore.settings.nativePopupStrategy == strat ? .on : .off
            mergeSubmenu.addItem(mi)
        }
        let mergeParent = NSMenuItem(title: "应用浮层融合策略", action: nil, keyEquivalent: "")
        mergeParent.submenu = mergeSubmenu
        menu.addItem(mergeParent)

        let reloadItem = NSMenuItem(
            title: "重新加载 PopClip 插件（当前 \(extensionManager.extensions.count) 个）",
            action: #selector(reloadExtensions),
            keyEquivalent: "r"
        )
        reloadItem.target = self
        menu.addItem(reloadItem)

        menu.addItem(.separator())

        let axOK = TextExtractor.isAccessibilityTrusted(prompt: false) && eventMonitor.isRunning
        let axTitle: String
        if !TextExtractor.isAccessibilityTrusted(prompt: false) {
            axTitle = "辅助功能权限：未授权（点击前往）"
        } else if !eventMonitor.isRunning {
            axTitle = "全局监听未就绪（点击重试）"
        } else {
            axTitle = "辅助功能与监听：正常"
        }
        let axItem = NSMenuItem(title: axTitle, action: #selector(handleAccessibilityOrRetry), keyEquivalent: "")
        axItem.target = self
        if !axOK {
            axItem.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        }
        menu.addItem(axItem)

        let settingsItem = NSMenuItem(title: "偏好设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 HoverClip", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Event & Extraction Pipeline

    private func setupEventPipeline() {
        eventMonitor.isMonitoringEnabled = { [weak self] in
            self?.settingsStore.settings.isEnabled ?? false
        }

        eventMonitor.isPointInsideOwnUI = { [weak self] pt in
            self?.floatingBarController.containsScreenPoint(pt) ?? false
        }

        eventMonitor.onMouseMoved = { [weak self] pt in
            self?.floatingBarController.handleMouseMoved(pt)
        }

        eventMonitor.onDismissRequest = { [weak self] reason in
            self?.activeExtractionTask?.cancel()
            self?.floatingBarController.dismiss(reason: reason)
        }

        eventMonitor.onSelectionGesture = { [weak self] gesture in
            self?.handleSelectionGesture(gesture)
        }

        eventMonitor.onDoubleOptionTrigger = { [weak self] mouseLoc in
            guard let self, self.settingsStore.settings.isEnabled,
                  self.settingsStore.settings.enableDoubleOptionTrigger else { return }
            self.triggerExtraction(
                reason: "双击 Option 补触发",
                mouseLocation: mouseLoc,
                mouseDownPointCG: nil,
                forceDirectBar: true,
                highConfidence: true
            )
        }
    }

    private func setupHotKeys() {
        KeyboardShortcuts.onKeyUp(for: .triggerHoverClip) { [weak self] in
            guard let self, self.settingsStore.settings.isEnabled else { return }
            self.triggerExtraction(
                reason: "全局快捷键触发",
                mouseLocation: NSEvent.mouseLocation,
                mouseDownPointCG: nil,
                forceDirectBar: true,
                highConfidence: true
            )
        }

        KeyboardShortcuts.onKeyUp(for: .openCommandPalette) { [weak self] in
            guard let self, self.settingsStore.settings.isEnabled else { return }
            self.triggerPaletteExtraction()
        }
    }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter

        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier != Bundle.main.bundleIdentifier {
                Task { @MainActor in
                    self?.activeExtractionTask?.cancel()
                    self?.floatingBarController.dismiss(reason: "appSwitched")
                    self?.paletteController.dismiss(restoreSourceFocus: false)
                }
            }
        }

        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.activeExtractionTask?.cancel()
                self?.floatingBarController.dismiss(reason: "spaceChanged")
                self?.paletteController.dismiss(restoreSourceFocus: false)
            }
        }

        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                let pid = app.processIdentifier
                Task { [weak self] in
                    await self?.extractor.forgetPID(pid)
                }
            }
        }
    }

    private func handleSelectionGesture(_ gesture: SelectionGestureEvent) {
        let settings = settingsStore.settings
        guard settings.isEnabled else { return }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier else {
            return
        }

        let effectiveMode = settings.effectiveTriggerMode(for: bundleID)
        switch effectiveMode {
        case .disabled, .hotkeyOnly:
            return
        case .modifierOnly:
            guard gesture.modifierFlags.contains(settings.triggerModifier.cgFlag) else { return }
        case .microIcon, .directBar:
            break
        }

        triggerExtraction(
            reason: gesture.reason,
            mouseLocation: gesture.mouseLocationAppKit,
            mouseDownPointCG: gesture.mouseDownPointCG,
            forceDirectBar: false,
            highConfidence: gesture.highConfidenceTextGesture
        )
    }

    private func triggerExtraction(
        reason: String,
        mouseLocation: CGPoint,
        mouseDownPointCG: CGPoint?,
        forceDirectBar: Bool,
        highConfidence: Bool
    ) {
        let settings = settingsStore.settings
        guard settings.isEnabled else { return }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier else {
            return
        }

        // Unified enforcement: `.disabled` blocks ALL triggers (gestures, double-Option, hotkeys, menu)
        guard settings.effectiveTriggerMode(for: bundleID) != .disabled else {
            return
        }

        activeExtractionTask?.cancel()
        let allowFallback = settings.effectivePasteboardFallback(for: bundleID)

        activeExtractionTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 65_000_000)
            if Task.isCancelled { return }

            guard let context = await self.extractor.extractSelection(
                triggerReason: reason,
                mouseLocationAppKit: mouseLocation,
                mouseDownPointCG: mouseDownPointCG,
                allowElectronWakeup: settings.enableElectronAXWakeup,
                allowPasteboardFallback: allowFallback,
                highConfidenceTextGesture: highConfidence
            ) else {
                return
            }

            if Task.isCancelled { return }
            guard !context.trimmedText.isEmpty else { return }

            let actions = self.extensionManager.resolveActions(for: context, settings: settings)
            guard !actions.isEmpty else { return }

            self.floatingBarController.present(
                context: context,
                actions: actions,
                forceDirectBar: forceDirectBar
            )
        }
    }

    private func triggerPaletteExtraction() {
        let settings = settingsStore.settings
        guard settings.isEnabled else { return }

        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              let bundleID = frontApp.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier else {
            return
        }

        // Respect per-app disabled rule and per-app pasteboard fallback policy (e.g. Terminals!)
        guard settings.effectiveTriggerMode(for: bundleID) != .disabled else {
            floatingBarController.showHUD(text: "当前应用已设为禁用", isError: false)
            return
        }

        activeExtractionTask?.cancel()
        let loc = NSEvent.mouseLocation
        let allowFallback = settings.effectivePasteboardFallback(for: bundleID)

        activeExtractionTask = Task { [weak self] in
            guard let self else { return }
            guard let context = await self.extractor.extractSelection(
                triggerReason: "命令面板热键",
                mouseLocationAppKit: loc,
                mouseDownPointCG: nil,
                allowElectronWakeup: settings.enableElectronAXWakeup,
                allowPasteboardFallback: allowFallback,
                highConfidenceTextGesture: true
            ) else {
                if !Task.isCancelled {
                    self.floatingBarController.showHUD(text: "未检测到当前选中的文本", isError: true)
                }
                return
            }
            if Task.isCancelled { return }
            let actions = self.extensionManager.resolveActions(for: context, settings: settings)
            self.paletteController.present(context: context, actions: actions)
        }
    }

    private func startAccessibilityPollTimer() {
        axPollTimer?.invalidate()
        axPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            Task { @MainActor in
                if TextExtractor.isAccessibilityTrusted(prompt: false) {
                    timer.invalidate()
                    self?.axPollTimer = nil
                    self?.startEventMonitorWithStatus()
                }
            }
        }
    }

    // MARK: - Menu Actions

    @objc private func toggleEnabled() {
        settingsStore.settings.isEnabled.toggle()
        if !settingsStore.settings.isEnabled {
            activeExtractionTask?.cancel()
            floatingBarController.cancelRunningActions()
            floatingBarController.dismiss(reason: "disabled")
            paletteController.dismiss(restoreSourceFocus: false)
        }
    }

    @objc private func triggerManualNow() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.triggerExtraction(
                reason: "菜单手动触发",
                mouseLocation: NSEvent.mouseLocation,
                mouseDownPointCG: nil,
                forceDirectBar: true,
                highConfidence: true
            )
        }
    }

    @objc private func openPaletteNow() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.triggerPaletteExtraction()
        }
    }

    @objc private func selectGlobalMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = TriggerMode(rawValue: raw) {
            settingsStore.settings.defaultTriggerMode = mode
        }
    }

    @objc private func selectPopupStrategy(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let strat = NativePopupStrategy(rawValue: raw) {
            settingsStore.settings.nativePopupStrategy = strat
        }
    }

    @objc private func reloadExtensions() {
        PopClipIconRenderer.shared.invalidateCache()
        extensionManager.reload()
        floatingBarController.showHUD(text: "已重新加载 \(extensionManager.extensions.count) 个 PopClip 插件")
    }

    @objc private func handleAccessibilityOrRetry() {
        if !TextExtractor.isAccessibilityTrusted(prompt: false) {
            _ = TextExtractor.isAccessibilityTrusted(prompt: true)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            startAccessibilityPollTimer()
        } else {
            startEventMonitorWithStatus()
        }
    }

    @objc public func openSettings() {
        settingsWindowController.show()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindowController.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

extension AppDelegate: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        // Update the passed menu in-place so the actively tracking menu always reflects live state
        populateStatusMenu(menu)
    }
}

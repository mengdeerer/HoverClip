import Foundation
import AppKit
import SwiftUI

/// Non-activating borderless floating NSPanel that never steals keyboard focus from the active document.
public final class NonActivatingPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isFloatingPanel = true
        self.level = .statusBar
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = true
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        self.animationBehavior = .none
    }
}

/// Visual Effect fallback for macOS 14–15 when Liquid Glass is unavailable.
struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

// MARK: - Micro Icon / Docked Companion Pill View (Bespoke Vector Glyph, Accessible Button)

private struct MicroIconView: View {
    let isDockedCompanion: Bool
    let targetAppName: String
    let onHoverChanged: (Bool) -> Void
    let onClick: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onClick) {
            if isDockedCompanion {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                    HoverClipGlyphView(size: 14)
                }
                .foregroundStyle(isHovering ? DesignTokens.brandAccent : Color.primary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .hoverClipFloatingSurface(in: Capsule(), interactive: true)
            } else {
                HoverClipGlyphView(size: 15)
                    .foregroundStyle(isHovering ? DesignTokens.brandAccent : Color.primary)
                    .scaleEffect(isHovering ? 1.08 : 1.0)
                    .animation(.easeOut(duration: 0.12), value: isHovering)
                    .frame(width: 30, height: 30)
                    .hoverClipFloatingSurface(in: Circle(), interactive: true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isDockedCompanion ? "展开 \(targetAppName) 侧边 HoverClip 插件" : "展开 HoverClip 操作栏")
        .help(isDockedCompanion ? "已无缝拼接至「\(targetAppName)」浮层右侧 — 悬停或点击展开" : "悬停或点击展开 HoverClip")
        .onHover { hovering in
            isHovering = hovering
            onHoverChanged(hovering)
        }
    }
}

// MARK: - Expanded / Unified Merged Action Bar View (Width-Capped with Clean Overflow)

private struct ActionBarView: View {
    let nativeButtons: [HarvestedNativeButton]
    let actions: [ResolvedAction]
    let context: SelectionContext
    let scale: Double
    let maxVisibleCount: Int
    let onNativeButtonTap: (HarvestedNativeButton) -> Void
    let onSelect: (ResolvedAction) -> Void
    let onQuickRuleMenu: (NSView) -> Void
    let onHoverChanged: (Bool) -> Void

    @ObservedObject private var iconRenderer = PopClipIconRenderer.shared
    @State private var hoveredID: String?

    private var visibleActions: [ResolvedAction] {
        Array(actions.prefix(maxVisibleCount))
    }

    private var overflowActions: [ResolvedAction] {
        actions.count > maxVisibleCount ? Array(actions.dropFirst(maxVisibleCount)) : []
    }

    private var builtinVisible: [ResolvedAction] { visibleActions.filter { $0.isBuiltin } }
    private var extensionVisible: [ResolvedAction] { visibleActions.filter { !$0.isBuiltin } }

    var body: some View {
        let _ = iconRenderer.iconRevision // Subscribe cleanly to async Iconify SVG updates
        HStack(spacing: DesignTokens.spaceXS) {
            if !nativeButtons.isEmpty {
                HStack(spacing: 2) {
                    ForEach(nativeButtons.prefix(8)) { btn in
                        NativeHarvestedButtonView(
                            button: btn,
                            scale: scale,
                            isHovered: hoveredID == btn.id,
                            onHover: { hoveredID = $0 ? btn.id : (hoveredID == btn.id ? nil : hoveredID) },
                            onTap: { onNativeButtonTap(btn) }
                        )
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.barButtonRadius * scale, style: .continuous)
                        .fill(DesignTokens.nativeSectionTint)
                )

                Divider()
                    .frame(height: 18 * scale)
                    .padding(.horizontal, 2)
            }

            ForEach(builtinVisible) { action in
                ActionBarButton(
                    action: action,
                    scale: scale,
                    isHovered: hoveredID == action.id,
                    onHover: { hoveredID = $0 ? action.id : (hoveredID == action.id ? nil : hoveredID) },
                    onTap: { onSelect(action) }
                )
            }

            if !builtinVisible.isEmpty && !extensionVisible.isEmpty {
                Divider()
                    .frame(height: 18 * scale)
                    .padding(.horizontal, 2)
            }

            ForEach(extensionVisible) { action in
                ActionBarButton(
                    action: action,
                    scale: scale,
                    isHovered: hoveredID == action.id,
                    onHover: { hoveredID = $0 ? action.id : (hoveredID == action.id ? nil : hoveredID) },
                    onTap: { onSelect(action) }
                )
            }

            if !overflowActions.isEmpty {
                Menu {
                    ForEach(overflowActions) { extra in
                        Button(extra.title) { onSelect(extra) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12 * scale, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: 24 * scale, height: 28 * scale)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel("更多动作")
                .help("展开其余 \(overflowActions.count) 个动作")
            }

            Divider()
                .frame(height: 16 * scale)
                .padding(.horizontal, 2)

            QuickRuleAnchorButton(scale: scale, appName: context.appName, onTrigger: onQuickRuleMenu)
        }
        .padding(.horizontal, DesignTokens.barPadding * 1.5 * scale)
        .padding(.vertical, DesignTokens.barPadding * scale)
        .hoverClipFloatingSurface(
            in: RoundedRectangle(cornerRadius: DesignTokens.barCornerRadius * scale, style: .continuous),
            interactive: false
        )
        .onHover(perform: onHoverChanged)
    }
}

private struct NativeHarvestedButtonView: View {
    let button: HarvestedNativeButton
    let scale: Double
    let isHovered: Bool
    let onHover: (Bool) -> Void
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 3 * scale) {
                if let symbol = button.symbolHint {
                    Image(systemName: symbol)
                        .font(.system(size: 13 * scale, weight: .medium))
                } else {
                    Text(button.title)
                        .font(.system(size: 12 * scale, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(isHovered ? Color.white : Color.primary)
            .padding(.horizontal, (button.symbolHint != nil ? 7 : 8) * scale)
            .frame(height: 26 * scale)
            .background(
                RoundedRectangle(cornerRadius: (DesignTokens.barButtonRadius - 2) * scale, style: .continuous)
                    .fill(isHovered ? DesignTokens.hoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(button.title)
        .help("\(button.title)（来自当前应用浮层）")
        .onHover(perform: onHover)
    }
}

private struct ActionBarButton: View {
    let action: ResolvedAction
    let scale: Double
    let isHovered: Bool
    let onHover: (Bool) -> Void
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4 * scale) {
                if let nsImg = PopClipIconRenderer.shared.image(for: action.iconSpec, pointSize: 14 * scale) {
                    Image(nsImage: nsImg)
                        .renderingMode(nsImg.isTemplate ? .template : .original)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 15 * scale)
                }

                if action.showTitleInBar {
                    Text(action.title)
                        .font(.system(size: 12.5 * scale, weight: action.isInfoOnly ? .regular : .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(isHovered ? Color.white : (action.isInfoOnly ? Color.secondary : Color.primary))
            .padding(.horizontal, (action.showTitleInBar ? 8 : 7) * scale)
            .frame(height: 28 * scale)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.barButtonRadius * scale, style: .continuous)
                    .fill(isHovered ? DesignTokens.hoverFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.title)
        .help(action.tooltip)
        .onHover(perform: onHover)
    }
}

private struct QuickRuleAnchorButton: View {
    let scale: Double
    let appName: String
    let onTrigger: (NSView) -> Void

    @State private var anchorView: NSView?
    @State private var isHovered = false

    var body: some View {
        Button {
            if let view = anchorView {
                onTrigger(view)
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 11 * scale, weight: .medium))
                .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                .frame(width: 24 * scale, height: 28 * scale)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.barButtonRadius * scale, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.09) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("为 \(appName) 设置规则")
        .help("为「\(appName)」快速设置合并/防遮挡规则")
        .onHover { isHovered = $0 }
        .background(AnchorViewFinder(nsView: $anchorView))
    }
}

private struct AnchorViewFinder: NSViewRepresentable {
    @Binding var nsView: NSView?

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { self.nsView = v }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Result HUD Toast

private struct ResultHUDView: View {
    let text: String
    let isError: Bool
    let onCopy: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: DesignTokens.spaceS) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.orange : DesignTokens.brandAccent)
                .font(.system(size: 14))

            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.primary)
                .lineLimit(6)
                .textSelection(.enabled)
                .frame(maxWidth: 340, alignment: .leading)

            if text.count > 12 {
                Button("拷贝", action: onCopy)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, DesignTokens.spaceM)
        .padding(.vertical, DesignTokens.spaceS)
        .hoverClipFloatingSurface(
            in: RoundedRectangle(cornerRadius: DesignTokens.cardOuterRadius, style: .continuous),
            interactive: false
        )
        .onTapGesture {
            if text.count <= 12 { onClose() }
        }
    }
}

// MARK: - Main Floating Bar Controller

@MainActor
public final class FloatingBarController {
    private let collisionDetector = CollisionDetector()
    private let popupMerger = NativePopupMerger()

    private var microIconPanel: NonActivatingPanel?
    private var actionBarPanel: NonActivatingPanel?
    private var hudPanel: NonActivatingPanel?

    private var currentContext: SelectionContext?
    private var currentActions: [ResolvedAction] = []
    private var currentObstacles: [CGRect] = []
    private var lastAnchorRect: CGRect?

    private var hoverExpandWorkItem: DispatchWorkItem?
    private var autoHideWorkItem: DispatchWorkItem?
    private var hudDismissWorkItem: DispatchWorkItem?
    private var presentationTask: Task<Void, Never>?
    private var activeActionTask: Task<Void, Never>?
    private var isQuickMenuOpen = false

    public var isVisible: Bool {
        (microIconPanel?.isVisible ?? false) || (actionBarPanel?.isVisible ?? false)
    }

    public var ownWindowNumbers: Set<Int> {
        var nums: Set<Int> = []
        if let n = microIconPanel?.windowNumber, n > 0 { nums.insert(n) }
        if let n = actionBarPanel?.windowNumber, n > 0 { nums.insert(n) }
        if let n = hudPanel?.windowNumber, n > 0 { nums.insert(n) }
        return nums
    }

    public func containsScreenPoint(_ appKitPoint: CGPoint) -> Bool {
        if let p = microIconPanel, p.isVisible, p.frame.insetBy(dx: -8, dy: -8).contains(appKitPoint) {
            return true
        }
        if let p = actionBarPanel, p.isVisible, p.frame.insetBy(dx: -8, dy: -8).contains(appKitPoint) {
            return true
        }
        if let p = hudPanel, p.isVisible, p.frame.contains(appKitPoint) {
            return true
        }
        return false
    }

    public func handleMouseMoved(_ appKitPoint: CGPoint) {
        guard !isQuickMenuOpen else { return }
        if let p = microIconPanel, p.isVisible {
            if distance(from: appKitPoint, to: p.frame) > 260 {
                dismiss(reason: "mouseFarAway")
            }
        } else if let p = actionBarPanel, p.isVisible {
            if distance(from: appKitPoint, to: p.frame) > 280 {
                dismiss(reason: "mouseFarAway")
            }
        }
    }

    /// Presents micro-icon, docked companion pill, or unified/direct action bar.
    /// All AX popup & obstacle scanning executes asynchronously off MainActor!
    public func present(context: SelectionContext, actions: [ResolvedAction], forceDirectBar: Bool = false) {
        guard !actions.isEmpty else { return }
        dismiss(reason: "replace")

        let settings = SettingsStore.shared.settings
        let appMode = settings.effectiveTriggerMode(for: context.bundleIdentifier)
        guard appMode != .disabled else { return }
        let effectiveMode: TriggerMode = forceDirectBar ? .directBar : appMode

        self.currentContext = context
        self.currentActions = actions

        let ownNums = ownWindowNumbers
        let popupStrategy = settings.effectiveNativePopupStrategy(for: context.bundleIdentifier)

        presentationTask = Task { [weak self] in
            guard let self else { return }

            let detectedPopup = await self.popupMerger.inspectNearbyPopupAsync(for: context, ownWindowNumbers: ownNums)
            if Task.isCancelled { return }

            let extraObs = detectedPopup.map { [$0.boundsAppKit] } ?? []
            let obstacles = settings.enableSmartCollisionAvoidance
                ? await self.collisionDetector.detectObstaclesAsync(for: context, ownWindowNumbers: ownNums, extraObstacles: extraObs)
                : extraObs
            if Task.isCancelled { return }

            // Re-verify target app is still active before displaying
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid else {
                return
            }

            self.currentObstacles = obstacles

            if let popup = detectedPopup {
                switch popupStrategy {
                case .autoMergeOrDock:
                    if popup.canMergeIntoSingleBar {
                        self.showUnifiedMergedBar(context: context, popup: popup, actions: actions, settings: settings)
                        return
                    } else {
                        self.showDockedCompanionPill(context: context, popup: popup, settings: settings)
                        return
                    }
                case .dockCompanion:
                    self.showDockedCompanionPill(context: context, popup: popup, settings: settings)
                    return
                case .avoidOnly:
                    break
                }
            }

            switch effectiveMode {
            case .microIcon:
                self.showMicroIcon(context: context, obstacles: obstacles, settings: settings)
            case .directBar, .modifierOnly, .hotkeyOnly:
                self.showActionBar(
                    context: context,
                    nativeButtons: [],
                    actions: actions,
                    microIconFrame: nil,
                    obstacles: obstacles,
                    customPlacement: nil,
                    settings: settings
                )
            case .disabled:
                break
            }
        }
    }

    public func dismiss(reason: String) {
        if isQuickMenuOpen && reason == "mouseDownOutside" {
            return
        }
        presentationTask?.cancel()
        presentationTask = nil
        hoverExpandWorkItem?.cancel()
        hoverExpandWorkItem = nil
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil

        if let p = microIconPanel, p.isVisible {
            lastAnchorRect = p.frame
        } else if let p = actionBarPanel, p.isVisible {
            lastAnchorRect = p.frame
        }

        // Release SwiftUI hosting trees cleanly so selections & closures aren't retained in hidden windows
        microIconPanel?.orderOut(nil)
        microIconPanel?.contentView = nil
        actionBarPanel?.orderOut(nil)
        actionBarPanel?.contentView = nil

        currentContext = nil
        currentActions = []
        currentObstacles = []
    }

    public func cancelRunningActions() {
        activeActionTask?.cancel()
        activeActionTask = nil
    }

    public func showHUD(text: String, isError: Bool = false) {
        hudDismissWorkItem?.cancel()
        let anchor: CGRect
        if let p = actionBarPanel, p.isVisible {
            anchor = p.frame
        } else if let p = microIconPanel, p.isVisible {
            anchor = p.frame
        } else if let prev = lastAnchorRect {
            anchor = prev
        } else {
            anchor = CGRect(origin: NSEvent.mouseLocation, size: .zero)
        }

        guard let screen = ScreenGeometry.screen(containingAppKitRect: anchor, fallbackPoint: NSEvent.mouseLocation) else {
            return
        }

        let view = ResultHUDView(
            text: text,
            isError: isError,
            onCopy: { [weak self] in
                PasteboardGuard.writeUserString(text)
                self?.dismissHUD()
            },
            onClose: { [weak self] in
                self?.dismissHUD()
            }
        )
        let hosting = NSHostingView(rootView: view)
        let fit = hosting.fittingSize

        let panel = hudPanel ?? NonActivatingPanel(contentRect: .zero)
        applyDeterministicAppearance(to: panel)
        panel.contentView = hosting

        var origin = CGPoint(x: anchor.midX - fit.width / 2, y: anchor.minY - fit.height - 10)
        let visible = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        if origin.x + fit.width > visible.maxX { origin.x = visible.maxX - fit.width }
        if origin.x < visible.minX { origin.x = visible.minX }
        if origin.y < visible.minY { origin.y = anchor.maxY + 10 }

        panel.setFrame(CGRect(origin: origin, size: fit), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1
        }
        self.hudPanel = panel

        let delay: Double = text.count > 24 ? 5.0 : 1.8
        let work = DispatchWorkItem { [weak self] in
            self?.dismissHUD()
        }
        hudDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func dismissHUD() {
        hudPanel?.orderOut(nil)
        hudPanel?.contentView = nil
    }

    // MARK: - Unified Merge & Docked Companion Presentation

    private func showUnifiedMergedBar(
        context: SelectionContext,
        popup: DetectedNativePopup,
        actions: [ResolvedAction],
        settings: AppSettings
    ) {
        let nativeTitlesLower = Set(popup.buttons.map { $0.title.lowercased() })
        let filteredActions = actions.filter { act in
            if act.id == "builtin.copy" && (nativeTitlesLower.contains("copy") || nativeTitlesLower.contains("复制") || nativeTitlesLower.contains("拷贝")) {
                return false
            }
            return true
        }

        let maxCount = max(4, 11 - min(popup.buttons.count, 6))
        let view = buildActionBarSwiftUI(context: context, nativeButtons: popup.buttons, actions: filteredActions, maxVisibleCount: maxCount, settings: settings)
        let hosting = NSHostingView(rootView: view)
        let fitSize = hosting.fittingSize

        guard let screen = ScreenGeometry.screen(containingAppKitRect: popup.boundsAppKit, fallbackPoint: context.mouseLocation) else { return }
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)

        let finalWidth = min(max(fitSize.width, popup.boundsAppKit.width), visible.width)
        let finalHeight = max(fitSize.height, popup.boundsAppKit.height)
        var frame = CGRect(
            x: popup.boundsAppKit.midX - finalWidth / 2,
            y: popup.boundsAppKit.midY - finalHeight / 2,
            width: finalWidth,
            height: finalHeight
        )
        if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width }
        if frame.minX < visible.minX { frame.origin.x = visible.minX }
        if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height }
        if frame.minY < visible.minY { frame.origin.y = visible.minY }

        let placement = PlacementResult(
            frame: frame,
            obstacleSummary: "吸纳合并 \(popup.sourceDescription)",
            placementSummary: "合一融合工具条（\(popup.buttons.count)原生+\(filteredActions.count)扩展）"
        )
        showActionBarWithHosting(hosting: hosting, context: context, placement: placement, recordLog: true)
    }

    private func showDockedCompanionPill(
        context: SelectionContext,
        popup: DetectedNativePopup,
        settings: AppSettings
    ) {
        let pillSize = CGSize(width: 48, height: 30)
        guard let screen = ScreenGeometry.screen(containingAppKitRect: popup.boundsAppKit, fallbackPoint: context.mouseLocation) else { return }
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)

        var x = popup.boundsAppKit.maxX + 6
        var label = "无缝拼接至浮层右侧"
        if x + pillSize.width > visible.maxX {
            x = popup.boundsAppKit.minX - pillSize.width - 6
            label = "无缝拼接至浮层左侧"
        }
        let y = min(max(popup.boundsAppKit.midY - pillSize.height / 2, visible.minY), visible.maxY - pillSize.height)
        let frame = CGRect(x: max(visible.minX, x), y: y, width: pillSize.width, height: pillSize.height)

        let placement = PlacementResult(
            frame: frame,
            obstacleSummary: "发现 \(popup.sourceDescription)",
            placementSummary: label
        )
        recordDiagnostic(context: context, placement: placement)
        displayMicroOrCompanionPanel(frame: frame, isDocked: true, appName: context.appName, settings: settings)
    }

    // MARK: - Standard Micro-Icon & Action Bar Presentation

    private func showMicroIcon(context: SelectionContext, obstacles: [CGRect], settings: AppSettings) {
        let iconSize = CGSize(width: 30, height: 30)
        let placement = collisionDetector.computeMicroIconPlacement(
            context: context,
            iconSize: iconSize,
            settings: settings,
            obstacles: obstacles
        )
        recordDiagnostic(context: context, placement: placement)
        displayMicroOrCompanionPanel(frame: placement.frame, isDocked: false, appName: context.appName, settings: settings)
    }

    private func displayMicroOrCompanionPanel(frame: CGRect, isDocked: Bool, appName: String, settings: AppSettings) {
        let view = MicroIconView(
            isDockedCompanion: isDocked,
            targetAppName: appName,
            onHoverChanged: { [weak self] hovering in
                self?.handleMicroIconHover(hovering)
            },
            onClick: { [weak self] in
                self?.expandFromMicroIcon()
            }
        )

        let panel = microIconPanel ?? NonActivatingPanel(contentRect: frame)
        applyDeterministicAppearance(to: panel)
        panel.contentView = NSHostingView(rootView: view)
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
        }
        self.microIconPanel = panel
        scheduleMicroAutoHide()
    }

    private func scheduleMicroAutoHide() {
        autoHideWorkItem?.cancel()
        let hideSeconds = max(1.5, SettingsStore.shared.settings.microIconAutoHideSeconds)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.actionBarPanel?.isVisible != true else { return }
            self.dismiss(reason: "autoHide")
        }
        autoHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hideSeconds, execute: work)
    }

    private func handleMicroIconHover(_ hovering: Bool) {
        hoverExpandWorkItem?.cancel()
        hoverExpandWorkItem = nil

        if hovering {
            autoHideWorkItem?.cancel()
            let delayMs = max(0, SettingsStore.shared.settings.hoverExpandDelayMs)
            let work = DispatchWorkItem { [weak self] in
                self?.expandFromMicroIcon()
            }
            hoverExpandWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
        } else {
            // Restart auto-hide cleanly if pointer exited before hover dwell completed
            scheduleMicroAutoHide()
        }
    }

    private func expandFromMicroIcon() {
        hoverExpandWorkItem?.cancel()
        autoHideWorkItem?.cancel()
        guard let context = currentContext, !currentActions.isEmpty else { return }
        let iconFrame = microIconPanel?.frame
        microIconPanel?.orderOut(nil)
        microIconPanel?.contentView = nil
        showActionBar(
            context: context,
            nativeButtons: [],
            actions: currentActions,
            microIconFrame: iconFrame,
            obstacles: currentObstacles,
            customPlacement: nil,
            settings: SettingsStore.shared.settings
        )
    }

    private func buildActionBarSwiftUI(
        context: SelectionContext,
        nativeButtons: [HarvestedNativeButton],
        actions: [ResolvedAction],
        maxVisibleCount: Int,
        settings: AppSettings
    ) -> ActionBarView {
        ActionBarView(
            nativeButtons: nativeButtons,
            actions: actions,
            context: context,
            scale: settings.barScale,
            maxVisibleCount: maxVisibleCount,
            onNativeButtonTap: { [weak self] nativeBtn in
                // Hide overlay briefly or permanently if press fails so underlying native UI is never blocked
                let ok = nativeBtn.performPress()
                if !ok {
                    self?.dismiss(reason: "nativePressFallback")
                    self?.showHUD(text: "已让出原应用浮层，可直接点击原按钮", isError: false)
                }
            },
            onSelect: { [weak self] action in
                self?.executeAction(action)
            },
            onQuickRuleMenu: { [weak self] anchorView in
                self?.openQuickRuleMenu(for: context, relativeTo: anchorView)
            },
            onHoverChanged: { [weak self] hovering in
                if hovering {
                    self?.autoHideWorkItem?.cancel()
                }
            }
        )
    }

    private func showActionBar(
        context: SelectionContext,
        nativeButtons: [HarvestedNativeButton],
        actions: [ResolvedAction],
        microIconFrame: CGRect?,
        obstacles: [CGRect],
        customPlacement: PlacementResult?,
        settings: AppSettings
    ) {
        let view = buildActionBarSwiftUI(context: context, nativeButtons: nativeButtons, actions: actions, maxVisibleCount: 11, settings: settings)
        let hosting = NSHostingView(rootView: view)
        let fitSize = hosting.fittingSize

        let placement: PlacementResult
        if let customPlacement {
            placement = customPlacement
        } else {
            placement = collisionDetector.computeActionBarPlacement(
                context: context,
                barSize: fitSize,
                microIconFrame: microIconFrame,
                settings: settings,
                obstacles: obstacles
            )
        }
        showActionBarWithHosting(hosting: hosting, context: context, placement: placement, recordLog: microIconFrame == nil || customPlacement != nil)
    }

    private func showActionBarWithHosting(
        hosting: NSHostingView<ActionBarView>,
        context: SelectionContext,
        placement: PlacementResult,
        recordLog: Bool
    ) {
        if recordLog {
            recordDiagnostic(context: context, placement: placement)
        }

        let panel = actionBarPanel ?? NonActivatingPanel(contentRect: placement.frame)
        applyDeterministicAppearance(to: panel)
        panel.contentView = hosting
        panel.setFrame(placement.frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.13
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1.0
        }
        self.actionBarPanel = panel
        self.lastAnchorRect = placement.frame
    }

    private func executeAction(_ action: ResolvedAction) {
        if !action.stayVisible {
            dismiss(reason: "actionExecuted")
        }

        activeActionTask?.cancel()
        activeActionTask = Task { [weak self] in
            let result = await action.perform()
            if Task.isCancelled { return }
            await MainActor.run {
                switch result {
                case .none:
                    break
                case .success(let msg):
                    if let msg, !msg.isEmpty { self?.showHUD(text: msg, isError: false) }
                case .text(let txt):
                    self?.showHUD(text: txt, isError: false)
                case .failure(let err):
                    self?.showHUD(text: err, isError: true)
                }
            }
        }
    }

    private func openQuickRuleMenu(for context: SelectionContext, relativeTo anchorView: NSView) {
        let menu = NSMenu(title: context.appName)
        let header = NSMenuItem(title: "「\(context.appName)」规则", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let currentRule = SettingsStore.shared.settings.appRules.first { $0.bundleIdentifier == context.bundleIdentifier }
        let modes: [(String, TriggerMode?)] = [
            ("跟随全局触发模式", nil),
            ("微图标悬停展开", .microIcon),
            ("直接展开工具条", .directBar),
            ("按住修饰键触发", .modifierOnly),
            ("仅快捷键触发", .hotkeyOnly),
            ("在此应用禁用", .disabled)
        ]

        for (title, mode) in modes {
            let item = NSMenuItem(title: title, action: #selector(QuickRuleMenuProxy.handleRuleSelection(_:)), keyEquivalent: "")
            let proxy = QuickRuleMenuProxy { [weak self] in
                SettingsStore.shared.updateRule(for: context.bundleIdentifier, appName: context.appName) { rule in
                    rule.triggerMode = mode
                }
                self?.showHUD(text: "已将「\(context.appName)」设为：\(title)")
            }
            item.target = proxy
            item.representedObject = proxy
            if currentRule?.triggerMode == mode { item.state = .on }
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let strategies: [(String, NativePopupStrategy)] = [
            ("应用浮层：智能合并 / 贴边拼接", .autoMergeOrDock),
            ("应用浮层：右侧无缝拼接", .dockCompanion),
            ("应用浮层：仅避障错位", .avoidOnly)
        ]
        for (title, strat) in strategies {
            let item = NSMenuItem(title: title, action: #selector(QuickRuleMenuProxy.handleRuleSelection(_:)), keyEquivalent: "")
            let proxy = QuickRuleMenuProxy { [weak self] in
                SettingsStore.shared.updateRule(for: context.bundleIdentifier, appName: context.appName) { rule in
                    rule.nativePopupStrategy = strat
                }
                self?.showHUD(text: "已更新「\(context.appName)」浮层策略")
            }
            item.target = proxy
            item.representedObject = proxy
            if (currentRule?.nativePopupStrategy ?? SettingsStore.shared.settings.nativePopupStrategy) == strat {
                item.state = .on
            }
            menu.addItem(item)
        }

        isQuickMenuOpen = true
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchorView)
        isQuickMenuOpen = false
    }

    /// Locks panel NSAppearance deterministically to eliminate unstable black/white icon flipping.
    private func applyDeterministicAppearance(to panel: NSPanel) {
        panel.appearance = DesignTokens.resolvedNSAppearance(for: SettingsStore.shared.settings.appearance)
    }

    private func recordDiagnostic(context: SelectionContext, placement: PlacementResult) {
        let preview = context.trimmedText.replacingOccurrences(of: "\n", with: " ")
        let clipped = preview.count > 48 ? String(preview.prefix(48)) + "…" : preview
        SettingsStore.shared.recordDiagnostic(DiagnosticEvent(
            timestamp: context.timestamp,
            appName: context.appName,
            bundleID: context.bundleIdentifier,
            triggerReason: context.triggerReason,
            method: context.extractionMethod,
            durationMs: context.extractionTimeMs,
            textPreview: clipped,
            obstacleSummary: placement.obstacleSummary,
            placementSummary: placement.placementSummary
        ))
    }

    private func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }
}

private final class QuickRuleMenuProxy: NSObject {
    let handler: () -> Void
    init(handler: @escaping () -> Void) { self.handler = handler }
    @objc func handleRuleSelection(_ sender: Any?) { handler() }
}

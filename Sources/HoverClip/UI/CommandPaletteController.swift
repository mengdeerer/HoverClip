import Foundation
import AppKit
import SwiftUI

private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }
}

private struct CommandPaletteView: View {
    let context: SelectionContext
    let actions: [ResolvedAction]
    let onSelect: (ResolvedAction) -> Void
    let onCancel: () -> Void

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var searchFocused: Bool

    private var filtered: [ResolvedAction] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return actions }
        return actions.filter {
            $0.title.lowercased().contains(q) || $0.tooltip.lowercased().contains(q) || $0.extensionID.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DesignTokens.spaceS) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索动作或 PopClip 插件...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($searchFocused)
                    .onSubmit {
                        if filtered.indices.contains(selectedIndex) {
                            onSelect(filtered[selectedIndex])
                        }
                    }
                Text("ESC")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            .padding(.horizontal, DesignTokens.spaceL)
            .padding(.vertical, DesignTokens.spaceM)

            Divider()

            HStack {
                Text("已选文本（\(context.appName)）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(context.trimmedText.replacingOccurrences(of: "\n", with: " "))
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .foregroundStyle(.primary.opacity(0.85))
                Spacer()
                Text("\(context.wordCount) 词")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, DesignTokens.spaceL)
            .padding(.vertical, DesignTokens.spaceS)
            .background(Color.primary.opacity(0.04))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, action in
                            Button {
                                onSelect(action)
                            } label: {
                                HStack(spacing: DesignTokens.spaceM) {
                                    if let img = PopClipIconRenderer.shared.image(for: action.iconSpec, pointSize: 15) {
                                        Image(nsImage: img)
                                            .renderingMode(img.isTemplate ? .template : .original)
                                            .resizable()
                                            .aspectRatio(contentMode: .fit)
                                            .frame(width: 18, height: 18)
                                    } else {
                                        Image(systemName: "bolt.fill")
                                            .frame(width: 18, height: 18)
                                            .foregroundStyle(.secondary)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(action.title)
                                            .font(.system(size: 13, weight: .medium))
                                        Text(action.tooltip)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(action.isBuiltin ? "内置" : "扩展")
                                        .font(.system(size: 10, weight: .medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                                }
                                .foregroundStyle(idx == selectedIndex ? Color.white : Color.primary)
                                .padding(.horizontal, DesignTokens.spaceM)
                                .padding(.vertical, DesignTokens.spaceS)
                                .background(
                                    RoundedRectangle(cornerRadius: DesignTokens.cardInnerRadius, style: .continuous)
                                        .fill(idx == selectedIndex ? DesignTokens.hoverFill : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(action.id)
                        }
                    }
                    .padding(DesignTokens.spaceS)
                }
                .frame(maxHeight: 280)
                .onChange(of: selectedIndex) { _, newIndex in
                    if filtered.indices.contains(newIndex) {
                        proxy.scrollTo(filtered[newIndex].id, anchor: .center)
                    }
                }
            }
        }
        .frame(width: 460)
        .hoverClipFloatingSurface(
            in: RoundedRectangle(cornerRadius: DesignTokens.barCornerRadius, style: .continuous),
            interactive: false
        )
        .onAppear {
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.escape) {
            onCancel()
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !filtered.isEmpty {
                selectedIndex = (selectedIndex + 1) % filtered.count
            }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !filtered.isEmpty {
                selectedIndex = (selectedIndex - 1 + filtered.count) % filtered.count
            }
            return .handled
        }
    }
}

/// Centered action search palette that confirms target application focus before executing actions.
@MainActor
public final class CommandPaletteController {
    private var panel: PalettePanel?
    private var targetPID: pid_t = 0
    private var executeTask: Task<Void, Never>?
    private weak var barController: FloatingBarController?

    public init(barController: FloatingBarController) {
        self.barController = barController
    }

    public func present(context: SelectionContext, actions: [ResolvedAction]) {
        guard !actions.isEmpty else { return }
        dismiss(restoreSourceFocus: false)
        self.targetPID = context.pid

        let view = CommandPaletteView(
            context: context,
            actions: actions,
            onSelect: { [weak self] action in
                self?.runSelectedAction(action, targetPID: context.pid)
            },
            onCancel: { [weak self] in
                self?.dismiss(restoreSourceFocus: true)
            }
        )

        let hosting = NSHostingView(rootView: view)
        let fit = hosting.fittingSize
        guard let screen = ScreenGeometry.screen(containingAppKitRect: context.selectionRect, fallbackPoint: context.mouseLocation) else {
            return
        }
        let visible = screen.visibleFrame.insetBy(dx: 16, dy: 16)
        let finalWidth = min(fit.width, visible.width)
        let finalHeight = min(fit.height, visible.height)
        let origin = CGPoint(
            x: visible.midX - finalWidth / 2,
            y: min(visible.maxY - finalHeight, max(visible.minY, visible.midY - finalHeight / 2 + 80))
        )

        let p = panel ?? PalettePanel(contentRect: CGRect(origin: origin, size: CGSize(width: finalWidth, height: finalHeight)))
        p.appearance = DesignTokens.resolvedNSAppearance(for: SettingsStore.shared.settings.appearance)
        p.contentView = hosting
        p.setFrame(CGRect(origin: origin, size: CGSize(width: finalWidth, height: finalHeight)), display: true)
        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = p
    }

    public func dismiss(restoreSourceFocus: Bool = false) {
        executeTask?.cancel()
        executeTask = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        if restoreSourceFocus, targetPID > 0, let app = NSRunningApplication(processIdentifier: targetPID), !app.isTerminated {
            app.activate()
        }
        targetPID = 0
    }

    private func runSelectedAction(_ action: ResolvedAction, targetPID: pid_t) {
        dismiss(restoreSourceFocus: false)

        executeTask = Task { [weak self] in
            // Reactivate source application and wait up to 260ms until it actually becomes frontmost
            if let app = NSRunningApplication(processIdentifier: targetPID), !app.isTerminated {
                app.activate()
                for _ in 0..<13 {
                    if Task.isCancelled { return }
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID {
                        break
                    }
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
            }
            if Task.isCancelled { return }

            let result = await action.perform()
            if Task.isCancelled { return }
            await MainActor.run {
                switch result {
                case .none: break
                case .success(let msg):
                    if let msg, !msg.isEmpty { self?.barController?.showHUD(text: msg) }
                case .text(let txt):
                    self?.barController?.showHUD(text: txt)
                case .failure(let err):
                    self?.barController?.showHUD(text: err, isError: true)
                }
            }
        }
    }
}

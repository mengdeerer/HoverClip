import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

/// A button harvested from the active application's own floating selection toolbar via Accessibility.
public struct HarvestedNativeButton: Identifiable, @unchecked Sendable {
    public let id: String
    public let title: String
    public let symbolHint: String?
    public let axElement: AXUIElement
    public let ownerPID: pid_t
    public let prefersMenuAction: Bool
    public let frameAppKit: CGRect

    public func performPress() -> Bool {
        // Verify element still belongs to expected process and is enabled before pressing
        var actualPID: pid_t = 0
        guard AXUIElementGetPid(axElement, &actualPID) == .success, actualPID == ownerPID else {
            return false
        }
        AXUIElementSetMessagingTimeout(axElement, 0.15)
        var enabledVal: AnyObject?
        if AXUIElementCopyAttributeValue(axElement, kAXEnabledAttribute as CFString, &enabledVal) == .success,
           let enabled = (enabledVal as? NSNumber)?.boolValue, !enabled {
            return false
        }
        if prefersMenuAction {
            if AXUIElementPerformAction(axElement, kAXShowMenuAction as CFString) == .success {
                return true
            }
        }
        return AXUIElementPerformAction(axElement, kAXPressAction as CFString) == .success
    }
}

public struct DetectedNativePopup: Sendable {
    public let boundsAppKit: CGRect
    public let sourceDescription: String
    public let buttons: [HarvestedNativeButton]
    public let hasUnlabeledOrComplexControls: Bool

    /// Only allow covering-merge when all controls inside the native popup are cleanly harvested & actionable
    /// (prevents hiding unlabeled color pickers, Canvas icons, or complex dropdowns).
    public var canMergeIntoSingleBar: Bool {
        !hasUnlabeledOrComplexControls && buttons.count >= 2 && buttons.count <= 10
    }
}

/// Off-MainActor Accessibility & window inspector with strict 55ms wall-clock budget and 0.12s AX timeout.
public final class NativePopupMerger: Sendable {
    private static let axTimeoutSec: Float = 0.12
    private static let scanBudgetSec: TimeInterval = 0.055

    public init() {}

    public func inspectNearbyPopupAsync(
        for context: SelectionContext,
        ownWindowNumbers: Set<Int>
    ) async -> DetectedNativePopup? {
        await Task.detached(priority: .userInitiated) {
            self.inspectNearbyPopupSync(for: context, ownWindowNumbers: ownWindowNumbers)
        }.value
    }

    private func inspectNearbyPopupSync(
        for context: SelectionContext,
        ownWindowNumbers: Set<Int>
    ) -> DetectedNativePopup? {
        let deadline = CFAbsoluteTimeGetCurrent() + Self.scanBudgetSec

        let anchorRect = context.selectionRect ?? CGRect(
            x: context.mouseLocation.x - 24,
            y: context.mouseLocation.y - 12,
            width: 48,
            height: 24
        )
        let searchZone = anchorRect.insetBy(dx: -260, dy: -150)

        let appEl = AXUIElementCreateApplication(context.pid)
        AXUIElementSetMessagingTimeout(appEl, Self.axTimeoutSec)

        // Strategy 1: Small floating child/popup windows owned by the active app, sorted by proximity to selection
        let popupWindows = findSameAppPopupWindowRects(
            pid: context.pid,
            searchZone: searchZone,
            anchorRect: anchorRect,
            ownWindowNumbers: ownWindowNumbers
        )

        if let bestWindowRect = popupWindows.first, CFAbsoluteTimeGetCurrent() < deadline {
            let scan = harvestButtonsFromMatchingAXWindow(
                appElement: appEl,
                pid: context.pid,
                targetRect: bestWindowRect,
                deadline: deadline
            )
            return DetectedNativePopup(
                boundsAppKit: bestWindowRect,
                sourceDescription: "应用浮动窗(\(scan.buttons.count)按钮)",
                buttons: scan.buttons,
                hasUnlabeledOrComplexControls: scan.hasComplexOrUnlabeled
            )
        }

        // Strategy 2: In-window AXPopover / AXToolbar near selection (excluding top window title toolbars)
        if CFAbsoluteTimeGetCurrent() < deadline {
            return findInWindowFloatingToolbar(
                appElement: appEl,
                pid: context.pid,
                searchZone: searchZone,
                anchorRect: anchorRect,
                deadline: deadline
            )
        }

        return nil
    }

    private func findSameAppPopupWindowRects(
        pid: pid_t,
        searchZone: CGRect,
        anchorRect: CGRect,
        ownWindowNumbers: Set<Int>
    ) -> [CGRect] {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var matches: [(CGRect, CGFloat)] = []
        for info in infoList {
            guard let winNum = info[kCGWindowNumber as String] as? Int,
                  !ownWindowNumbers.contains(winNum),
                  let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }

            guard cgRect.width >= 44, cgRect.width <= 720,
                  cgRect.height >= 22, cgRect.height <= 110 else {
                continue
            }

            let appKitRect = ScreenGeometry.cgRectToAppKit(cgRect)
            if appKitRect.intersects(searchZone) {
                let dist = hypot(appKitRect.midX - anchorRect.midX, appKitRect.midY - anchorRect.midY)
                matches.append((appKitRect, dist))
            }
        }
        return matches.sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    private struct ButtonScanResult {
        let buttons: [HarvestedNativeButton]
        let hasComplexOrUnlabeled: Bool
    }

    private func harvestButtonsFromMatchingAXWindow(
        appElement: AXUIElement,
        pid: pid_t,
        targetRect: CGRect,
        deadline: CFAbsoluteTime
    ) -> ButtonScanResult {
        guard let windows = copyAXArray(appElement, kAXWindowsAttribute as CFString) else {
            return ButtonScanResult(buttons: [], hasComplexOrUnlabeled: true)
        }
        for win in windows.prefix(16) {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            guard let frame = axFrameAppKit(win) else { continue }
            if frame.intersects(targetRect.insetBy(dx: -8, dy: -8)) && frame.width <= 760 && frame.height <= 150 {
                return collectButtons(under: win, pid: pid, maxDepth: 4, nodeBudget: 48, deadline: deadline)
            }
        }
        return ButtonScanResult(buttons: [], hasComplexOrUnlabeled: true)
    }

    private func findInWindowFloatingToolbar(
        appElement: AXUIElement,
        pid: pid_t,
        searchZone: CGRect,
        anchorRect: CGRect,
        deadline: CFAbsoluteTime
    ) -> DetectedNativePopup? {
        guard let focusedWindow = copyAXElement(appElement, kAXFocusedWindowAttribute as CFString) else {
            return nil
        }
        let windowFrame = axFrameAppKit(focusedWindow)

        var candidates: [(AXUIElement, CGRect, String, CGFloat)] = []
        var visited = 0
        var queue: [(AXUIElement, Int)] = [(focusedWindow, 0)]

        while !queue.isEmpty && visited < 64 && CFAbsoluteTimeGetCurrent() < deadline {
            let (node, depth) = queue.removeFirst()
            visited += 1

            let role = copyString(node, kAXRoleAttribute as CFString) ?? ""
            let subrole = copyString(node, kAXSubroleAttribute as CFString) ?? ""
            let roleDesc = (copyString(node, kAXRoleDescriptionAttribute as CFString) ?? "").lowercased()

            if depth > 0 {
                let looksLikeFloatingToolbar =
                    role == "AXPopover" ||
                    subrole == "AXFloatingWindow" ||
                    roleDesc.contains("popover") ||
                    (role == "AXToolbar" && depth >= 2)

                if looksLikeFloatingToolbar, let rect = axFrameAppKit(node) {
                    // Reject static window-top chrome toolbar attached to the top edge of the main window
                    let isTopWindowToolbar = windowFrame.map { abs(rect.maxY - $0.maxY) < 42 && rect.width > $0.width * 0.65 } ?? false
                    let isToolbarSized = rect.width >= 48 && rect.width <= 720 && rect.height >= 22 && rect.height <= 110
                    let distY = min(abs(rect.minY - anchorRect.maxY), abs(anchorRect.minY - rect.maxY))
                    if !isTopWindowToolbar && isToolbarSized && rect.intersects(searchZone) && distY <= 105 {
                        let dist = hypot(rect.midX - anchorRect.midX, rect.midY - anchorRect.midY)
                        candidates.append((node, rect, role, dist))
                        continue
                    }
                }
            }

            if depth < 4, let children = copyAXArray(node, kAXChildrenAttribute as CFString) {
                for child in children.prefix(20) {
                    queue.append((child, depth + 1))
                }
            }
        }

        guard let best = candidates.sorted(by: { $0.3 < $1.3 }).first else {
            return nil
        }

        let scan = collectButtons(under: best.0, pid: pid, maxDepth: 4, nodeBudget: 48, deadline: deadline)
        return DetectedNativePopup(
            boundsAppKit: best.1,
            sourceDescription: "\(best.2)(\(scan.buttons.count)按钮)",
            buttons: scan.buttons,
            hasUnlabeledOrComplexControls: scan.hasComplexOrUnlabeled
        )
    }

    private func collectButtons(
        under root: AXUIElement,
        pid: pid_t,
        maxDepth: Int,
        nodeBudget: Int,
        deadline: CFAbsoluteTime
    ) -> ButtonScanResult {
        var found: [HarvestedNativeButton] = []
        var seenTitles: Set<String> = []
        var hasComplexOrUnlabeled = false
        var visited = 0
        var queue: [(AXUIElement, Int)] = [(root, 0)]

        while !queue.isEmpty && visited < nodeBudget && CFAbsoluteTimeGetCurrent() < deadline {
            let (node, depth) = queue.removeFirst()
            visited += 1

            let role = copyString(node, kAXRoleAttribute as CFString) ?? ""

            // Complex interactive widgets (color wells, text fields, pop-up dropdowns) shouldn't be covered
            if role == "AXColorWell" || role == "AXComboBox" || role == "AXTextField" || role == "AXMenuButton" || role == "AXPopUpButton" {
                hasComplexOrUnlabeled = true
                continue
            }

            if role == "AXButton" || role == "AXCheckBox" {
                var enabledVal: AnyObject?
                if AXUIElementCopyAttributeValue(node, kAXEnabledAttribute as CFString, &enabledVal) == .success,
                   let enabled = (enabledVal as? NSNumber)?.boolValue, !enabled {
                    continue
                }

                let rawLabel = [
                    copyString(node, kAXTitleAttribute as CFString),
                    copyString(node, kAXDescriptionAttribute as CFString),
                    copyString(node, kAXHelpAttribute as CFString)
                ]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }

                guard let label = rawLabel, let frame = axFrameAppKit(node), frame.width > 8, frame.height > 8 else {
                    hasComplexOrUnlabeled = true
                    continue
                }

                let cleanTitle = String(label.prefix(20))
                if !seenTitles.contains(cleanTitle) {
                    seenTitles.insert(cleanTitle)
                    found.append(HarvestedNativeButton(
                        id: "native_\(found.count)_\(cleanTitle)",
                        title: cleanTitle,
                        symbolHint: Self.inferSymbol(for: cleanTitle),
                        axElement: node,
                        ownerPID: pid,
                        prefersMenuAction: false,
                        frameAppKit: frame
                    ))
                }
                continue
            }

            if depth < maxDepth, let children = copyAXArray(node, kAXChildrenAttribute as CFString) {
                if children.count > 20 { hasComplexOrUnlabeled = true }
                for child in children.prefix(20) {
                    queue.append((child, depth + 1))
                }
            }
        }

        found.sort { $0.frameAppKit.minX < $1.frameAppKit.minX }
        return ButtonScanResult(buttons: found, hasComplexOrUnlabeled: hasComplexOrUnlabeled)
    }

    public static func inferSymbol(for label: String) -> String? {
        let low = label.lowercased()
        if low == "b" || low.contains("bold") || low.contains("加粗") || low.contains("粗体") { return "bold" }
        if low == "i" || low.contains("italic") || low.contains("斜体") { return "italic" }
        if low == "u" || low.contains("underline") || low.contains("下划线") { return "underline" }
        if low == "s" || low.contains("strike") || low.contains("删除线") { return "strikethrough" }
        if low.contains("code") || low.contains("代码") { return "chevron.left.forwardslash.chevron.right" }
        if low.contains("link") || low.contains("链接") { return "link" }
        if low.contains("comment") || low.contains("评论") || low.contains("批注") { return "text.bubble" }
        if low.contains("highlight") || low.contains("高亮") { return "highlighter" }
        if low.contains("color") || low.contains("颜色") { return "paintpalette" }
        if low.contains("ai") || low.contains("ask") || low.contains("问") { return "sparkles" }
        if low.contains("copy") || low.contains("复制") || low.contains("拷贝") { return "doc.on.doc" }
        if low.contains("translate") || low.contains("翻译") { return "translate" }
        if low.contains("delete") || low.contains("删除") { return "trash" }
        return nil
    }

    private func copyString(_ el: AXUIElement, _ attr: CFString) -> String? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success else { return nil }
        return val as? String
    }

    private func copyAXElement(_ el: AXUIElement, _ attr: CFString) -> AXUIElement? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success,
              let obj = val, CFGetTypeID(obj) == AXUIElementGetTypeID() else {
            return nil
        }
        let ax = obj as! AXUIElement
        AXUIElementSetMessagingTimeout(ax, Self.axTimeoutSec)
        return ax
    }

    private func copyAXArray(_ el: AXUIElement, _ attr: CFString) -> [AXUIElement]? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success,
              let arr = val as? [AXUIElement] else {
            return nil
        }
        return arr
    }

    private func axFrameAppKit(_ el: AXUIElement) -> CGRect? {
        var posVal: AnyObject?
        var sizeVal: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeVal) == .success,
              let p = posVal, let s = sizeVal,
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &pt),
              AXValueGetValue(s as! AXValue, .cgSize, &sz),
              pt.x.isFinite, pt.y.isFinite, sz.width.isFinite, sz.height.isFinite else {
            return nil
        }
        return ScreenGeometry.cgRectToAppKit(CGRect(origin: pt, size: sz))
    }
}

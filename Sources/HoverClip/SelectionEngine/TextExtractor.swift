import Foundation
import AppKit
import ApplicationServices

/// Coordinate utilities converting between Quartz (CG global, top-left origin of main display)
/// and AppKit (NS global, bottom-left origin of main display).
public enum ScreenGeometry {
    public static var mainDisplayHeight: CGFloat {
        CGDisplayBounds(CGMainDisplayID()).height
    }

    public static func cgRectToAppKit(_ cgRect: CGRect) -> CGRect {
        let h = mainDisplayHeight
        return CGRect(
            x: cgRect.origin.x,
            y: h - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    public static func cgPointToAppKit(_ cgPoint: CGPoint) -> CGPoint {
        CGPoint(x: cgPoint.x, y: mainDisplayHeight - cgPoint.y)
    }

    public static func appKitPointToCG(_ nsPoint: CGPoint) -> CGPoint {
        CGPoint(x: nsPoint.x, y: mainDisplayHeight - nsPoint.y)
    }

    public static func screen(containingAppKitRect rect: CGRect?, fallbackPoint: CGPoint) -> NSScreen? {
        if let rect, rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if let hit = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
                return hit
            }
            if let hit = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) {
                return hit
            }
        }
        return screen(containingAppKitPoint: fallbackPoint)
    }

    public static func screen(containingAppKitPoint point: CGPoint) -> NSScreen? {
        if let hit = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
            return hit
        }
        return NSScreen.main ?? NSScreen.screens.first
    }
}

/// Actor-isolated three-layer text selection extractor (off MainActor, with bounded AX timeouts):
/// L1: Native AXUIElement (AXSelectedText / AXSelectedTextRange + AXValue slice)
/// L2: Electron / Chromium AXManualAccessibility wake-up + async short retries
/// L3: Silent Cmd+C pasteboard fallback (never triggered on secure password fields)
public actor TextExtractor {
    private var axWakeTimestamps: [pid_t: TimeInterval] = [:]
    private static let axMessagingTimeoutSec: Float = 0.15

    private static let chromiumElectronBundlePrefixes: [String] = [
        "com.google.Chrome",
        "company.thebrowser.Browser",
        "company.thebrowser.dia",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "notion.id",
        "md.obsidian",
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92",
        "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
        "com.electron.",
        "com.bytedance.feishu",
        "com.larksuite.",
        "com.linear",
        "com.figma.Desktop",
        "com.tencent.xinWeChat",
        "com.alibaba.DingTalkMac",
        "com.yuque."
    ]

    private static let ignoredMouseDownRoles: Set<String> = [
        "AXTitleBar", "AXScrollBar", "AXValueIndicator", "AXGrowArea",
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton",
        "AXMenuBar", "AXMenuBarItem", "AXMenuItem", "AXDockItem",
        "AXSlider", "AXSplitter", "AXToolbar", "AXTabButton"
    ]

    /// Qt / custom-canvas office & PDF apps that do not expose AXSelectedText and should jump
    /// straight to L3 pasteboard fallback without wasting L2 Electron wake-up retries.
    private static let directPasteboardFallbackBundles: Set<String> = [
        "com.kingsoft.wpsoffice.mac",
        "com.microsoft.Word",
        "com.microsoft.Excel",
        "com.microsoft.Powerpoint",
        "com.adobe.Reader",
        "com.adobe.Acrobat.Pro"
    ]

    public init() {}

    nonisolated public static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    public func forgetPID(_ pid: pid_t) {
        axWakeTimestamps.removeValue(forKey: pid)
    }

    /// Lightweight background check performed after mouseUp (never inside CGEventTap!).
    public func isPointOverIgnoredChromeCG(_ cgPoint: CGPoint) -> Bool {
        let sysWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sysWide, Self.axMessagingTimeoutSec)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sysWide, Float(cgPoint.x), Float(cgPoint.y), &element) == .success,
              let el = element else {
            return false
        }

        // Check node and up to 2 ancestors (catches window chrome buttons/subroles & slider children)
        var cursor: AXUIElement? = el
        for _ in 0..<3 {
            guard let node = cursor else { break }
            if let role = copyStringAttribute(node, kAXRoleAttribute as CFString),
               Self.ignoredMouseDownRoles.contains(role) {
                return true
            }
            if let subrole = copyStringAttribute(node, kAXSubroleAttribute as CFString),
               Self.ignoredMouseDownRoles.contains(subrole) {
                return true
            }
            cursor = copyAXElementAttribute(node, kAXParentAttribute as CFString)
        }
        return false
    }

    public func extractSelection(
        triggerReason: String,
        mouseLocationAppKit: CGPoint,
        mouseDownPointCG: CGPoint?,
        allowElectronWakeup: Bool,
        allowPasteboardFallback: Bool,
        highConfidenceTextGesture: Bool
    ) async -> SelectionContext? {
        let startTime = CFAbsoluteTimeGetCurrent()

        let frontInfo: (pid: pid_t, bundleID: String, appName: String)? = await MainActor.run {
            guard let app = NSWorkspace.shared.frontmostApplication,
                  let bid = app.bundleIdentifier,
                  bid != Bundle.main.bundleIdentifier else {
                return nil
            }
            return (app.processIdentifier, bid, app.localizedName ?? bid)
        }
        guard let target = frontInfo else { return nil }

        // Reject clicks that started on scrollbars/titlebars/window chrome (checked off main thread!)
        if let downCG = mouseDownPointCG, isPointOverIgnoredChromeCG(downCG) {
            return nil
        }

        let appElement = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeoutSec)

        // L1: Direct AX read first (no unnecessary AX mutations before trying read!)
        let skipL2ForCanvasApp = Self.directPasteboardFallbackBundles.contains(target.bundleID)
        switch readSelectionViaAX(appElement: appElement, expectedPID: target.pid) {
        case .forbiddenSecureField:
            return nil

        case .found(let hit):
            let elapsed = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
            let capabilities = inspectCapabilities(appElement: appElement, focusedElement: hit.focusedElement, bundleID: target.bundleID)
            return SelectionContext(
                text: hit.text,
                html: nil,
                selectionRect: hit.rectAppKit,
                mouseLocation: mouseLocationAppKit,
                appName: target.appName,
                bundleIdentifier: target.bundleID,
                pid: target.pid,
                isEditable: capabilities.isEditable,
                supportsFormatting: capabilities.supportsFormatting,
                browserURL: capabilities.browserURL,
                extractionMethod: hit.usedRangeSlice ? .accessibilityRangeSlice : .accessibilityDirect,
                extractionTimeMs: elapsed,
                triggerReason: triggerReason,
                timestamp: Date()
            )

        case .notFound(let axUnsupported):
            if axUnsupported && !Self.chromiumElectronBundlePrefixes.contains(where: { target.bundleID.hasPrefix($0) }) {
                // Non-Electron Qt/Canvas app explicitly reports AXSelectedText unsupported -> jump straight to L3
                break
            }
            if !skipL2ForCanvasApp && allowElectronWakeup && !Task.isCancelled {
                let isKnownElectron = Self.chromiumElectronBundlePrefixes.contains { target.bundleID.hasPrefix($0) }
                let now = ProcessInfo.processInfo.systemUptime
                let lastWake = axWakeTimestamps[target.pid] ?? 0
                if isKnownElectron && (now - lastWake > 30.0) {
                    AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                    AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                    axWakeTimestamps[target.pid] = now
                }

                for delayNs in [UInt64(35_000_000), UInt64(80_000_000)] {
                    if Task.isCancelled { return nil }
                    try? await Task.sleep(nanoseconds: delayNs)
                    if Task.isCancelled { return nil }

                    switch readSelectionViaAX(appElement: appElement, expectedPID: target.pid) {
                    case .forbiddenSecureField:
                        return nil
                    case .found(let hit):
                        let elapsed = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
                        let capabilities = inspectCapabilities(appElement: appElement, focusedElement: hit.focusedElement, bundleID: target.bundleID)
                        return SelectionContext(
                            text: hit.text,
                            html: nil,
                            selectionRect: hit.rectAppKit,
                            mouseLocation: mouseLocationAppKit,
                            appName: target.appName,
                            bundleIdentifier: target.bundleID,
                            pid: target.pid,
                            isEditable: capabilities.isEditable,
                            supportsFormatting: capabilities.supportsFormatting,
                            browserURL: capabilities.browserURL,
                            extractionMethod: .accessibilityElectronWakeup,
                            extractionTimeMs: elapsed,
                            triggerReason: triggerReason,
                            timestamp: Date()
                        )
                    case .notFound:
                        continue
                    }
                }
            }
        }

        if Task.isCancelled { return nil }

        // L3: Silent Cmd+C fallback (generous 320ms poll window for heavy rich-text apps like WPS/Word)
        if allowPasteboardFallback && highConfidenceTextGesture {
            if isFocusedSecureField(appElement: appElement, expectedPID: target.pid) {
                return nil
            }
            let copyAvail = isCopyMenuEnabled(appElement: appElement)
            if copyAvail != .explicitlyDisabled {
                let copied = await PasteboardGuard.silentCopySelectedText(expectedPID: target.pid, timeoutMs: 320)
                if Task.isCancelled { return nil }
                if let text = copied.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let elapsed = (CFAbsoluteTimeGetCurrent() - startTime) * 1000.0
                    let focused = getFocusedElement(appElement: appElement, expectedPID: target.pid)
                    let rect = focused.flatMap { getSelectedTextRectAppKit(element: $0) }
                    let capabilities = inspectCapabilities(appElement: appElement, focusedElement: focused, bundleID: target.bundleID)
                    return SelectionContext(
                        text: text,
                        html: copied.html,
                        selectionRect: rect,
                        mouseLocation: mouseLocationAppKit,
                        appName: target.appName,
                        bundleIdentifier: target.bundleID,
                        pid: target.pid,
                        isEditable: capabilities.isEditable,
                        supportsFormatting: capabilities.supportsFormatting,
                        browserURL: capabilities.browserURL,
                        extractionMethod: .pasteboardFallback,
                        extractionTimeMs: elapsed,
                        triggerReason: triggerReason,
                        timestamp: Date()
                    )
                }
            }
        }

        return nil
    }

    // MARK: - AX Internals

    private struct AXSelectionHit {
        let text: String
        let rectAppKit: CGRect?
        let focusedElement: AXUIElement
        let usedRangeSlice: Bool
    }

    private enum AXReadResult {
        case found(AXSelectionHit)
        case forbiddenSecureField
        case notFound(axUnsupported: Bool)
    }

    private func getFocusedElement(appElement: AXUIElement, expectedPID: pid_t) -> AXUIElement? {
        var focusedValue: AnyObject?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedValue) == .success,
           let el = focusedValue, CFGetTypeID(el) == AXUIElementGetTypeID() {
            let ax = el as! AXUIElement
            AXUIElementSetMessagingTimeout(ax, Self.axMessagingTimeoutSec)
            return ax
        }

        let sysWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sysWide, Self.axMessagingTimeoutSec)
        if AXUIElementCopyAttributeValue(sysWide, kAXFocusedUIElementAttribute as CFString, &focusedValue) == .success,
           let el = focusedValue, CFGetTypeID(el) == AXUIElementGetTypeID() {
            let ax = el as! AXUIElement
            var actualPID: pid_t = 0
            if AXUIElementGetPid(ax, &actualPID) == .success && actualPID == expectedPID {
                AXUIElementSetMessagingTimeout(ax, Self.axMessagingTimeoutSec)
                return ax
            }
        }
        return nil
    }

    private func isFocusedSecureField(appElement: AXUIElement, expectedPID: pid_t) -> Bool {
        guard let focused = getFocusedElement(appElement: appElement, expectedPID: expectedPID) else {
            return false
        }
        let role = copyStringAttribute(focused, kAXRoleAttribute as CFString)
        let subrole = copyStringAttribute(focused, kAXSubroleAttribute as CFString)
        return role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    private func readSelectionViaAX(appElement: AXUIElement, expectedPID: pid_t) -> AXReadResult {
        guard let focused = getFocusedElement(appElement: appElement, expectedPID: expectedPID) else {
            return .notFound(axUnsupported: false)
        }

        if let role = copyStringAttribute(focused, kAXRoleAttribute as CFString), role == "AXSecureTextField" {
            return .forbiddenSecureField
        }
        if let subrole = copyStringAttribute(focused, kAXSubroleAttribute as CFString), subrole == "AXSecureTextField" {
            return .forbiddenSecureField
        }

        var selectedVal: AnyObject?
        let selStatus = AXUIElementCopyAttributeValue(focused, kAXSelectedTextAttribute as CFString, &selectedVal)
        if selStatus == .success,
           let selected = selectedVal as? String,
           !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rect = getSelectedTextRectAppKit(element: focused)
            return .found(AXSelectionHit(text: selected, rectAppKit: rect, focusedElement: focused, usedRangeSlice: false))
        }

        if let range = copySelectedRange(focused), range.length > 0,
           let fullValue = copyStringAttribute(focused, kAXValueAttribute as CFString) {
            let nsStr = fullValue as NSString
            if range.location >= 0 && range.location + range.length <= nsStr.length {
                let sliced = nsStr.substring(with: NSRange(location: range.location, length: range.length))
                if !sliced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let rect = getSelectedTextRectAppKit(element: focused)
                    return .found(AXSelectionHit(text: sliced, rectAppKit: rect, focusedElement: focused, usedRangeSlice: true))
                }
            }
        }

        // Browser fallback: when focus is on an inline AXLink/AXStaticText inside a webpage,
        // the enclosing AXWebArea often holds the actual AXSelectedText / AXSelectedTextMarkerRange.
        var ancestor: AXUIElement? = copyAXElementAttribute(focused, kAXParentAttribute as CFString)
        for _ in 0..<8 {
            guard let node = ancestor else { break }
            let role = copyStringAttribute(node, kAXRoleAttribute as CFString) ?? ""
            if role == "AXWebArea" {
                if let webSelected = copyStringAttribute(node, kAXSelectedTextAttribute as CFString),
                   !webSelected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let rect = getSelectedTextRectAppKit(element: node)
                    return .found(AXSelectionHit(text: webSelected, rectAppKit: rect, focusedElement: node, usedRangeSlice: false))
                }
                if let markerText = readTextMarkerRange(node),
                   !markerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .found(AXSelectionHit(text: markerText, rectAppKit: nil, focusedElement: node, usedRangeSlice: false))
                }
                break
            }
            ancestor = copyAXElementAttribute(node, kAXParentAttribute as CFString)
        }

        return .notFound(axUnsupported: selStatus == .attributeUnsupported)
    }

    private func readTextMarkerRange(_ element: AXUIElement) -> String? {
        var markerRange: AnyObject?
        guard AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markerRange) == .success,
              let rangeObj = markerRange else {
            return nil
        }
        var textVal: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXStringForTextMarkerRange" as CFString,
            rangeObj,
            &textVal
        ) == .success else {
            return nil
        }
        return textVal as? String
    }

    private func getSelectedTextRectAppKit(element: AXUIElement) -> CGRect? {
        var rangeValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeObj = rangeValue else {
            return nil
        }

        var boundsValue: AnyObject?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeObj,
            &boundsValue
        )
        guard status == .success, let boundsObj = boundsValue,
              CFGetTypeID(boundsObj) == AXValueGetTypeID() else {
            return nil
        }

        var cgRect = CGRect.zero
        guard AXValueGetValue(boundsObj as! AXValue, .cgRect, &cgRect) else {
            return nil
        }

        guard cgRect.origin.x.isFinite, cgRect.origin.y.isFinite,
              cgRect.width.isFinite, cgRect.height.isFinite,
              (cgRect.width > 0 || cgRect.height > 0),
              cgRect.width <= 5000, cgRect.height <= 5000 else {
            return nil
        }

        return ScreenGeometry.cgRectToAppKit(cgRect)
    }

    // MARK: - Capability & Context Inspection

    private struct TargetCapabilities {
        let isEditable: Bool
        let supportsFormatting: Bool
        let browserURL: String?
    }

    private func inspectCapabilities(appElement: AXUIElement, focusedElement: AXUIElement?, bundleID: String) -> TargetCapabilities {
        var isEditable = false
        var supportsFormatting = false

        if let el = focusedElement {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(el, kAXSelectedTextAttribute as CFString, &settable) == .success, settable.boolValue {
                isEditable = true
            } else if AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue {
                isEditable = true
            }
        }

        let menuCheck = inspectMenuCapabilities(appElement: appElement)
        if menuCheck.cutEnabled {
            isEditable = true
        }
        if menuCheck.boldEnabled {
            supportsFormatting = true
        } else if isEditable {
            let richTextApps: Set<String> = [
                "com.apple.Notes", "com.apple.iWork.Pages", "com.apple.TextEdit",
                "com.apple.mail", "notion.id", "md.obsidian", "com.microsoft.Word",
                "com.bytedance.feishu", "com.electron.lark"
            ]
            if richTextApps.contains(bundleID) {
                supportsFormatting = true
            }
        }

        let browserURL = extractBrowserURL(appElement: appElement, focusedElement: focusedElement)
        return TargetCapabilities(isEditable: isEditable, supportsFormatting: supportsFormatting, browserURL: browserURL)
    }

    private enum CopyMenuAvailability {
        case enabled
        case explicitlyDisabled
        case unknown
    }

    private func isCopyMenuEnabled(appElement: AXUIElement) -> CopyMenuAvailability {
        guard let menuBar = copyAXElementAttribute(appElement, kAXMenuBarAttribute as CFString),
              let menus = copyAXArrayAttribute(menuBar, kAXChildrenAttribute as CFString) else {
            return .unknown
        }

        for menuItem in menus.prefix(12) {
            let title = (copyStringAttribute(menuItem, kAXTitleAttribute as CFString) ?? "").lowercased()
            if title == "edit" || title == "编辑" || title == "édition" || title == "bearbeiten" {
                if let submenus = copyAXArrayAttribute(menuItem, kAXChildrenAttribute as CFString),
                   let editMenu = submenus.first,
                   let items = copyAXArrayAttribute(editMenu, kAXChildrenAttribute as CFString) {
                    for item in items.prefix(32) {
                        let cmdChar = copyStringAttribute(item, "AXMenuItemCmdChar" as CFString)?.uppercased()
                        let cmdMods = copyIntAttribute(item, "AXMenuItemCmdModifiers" as CFString) ?? 0
                        if cmdChar == "C" && cmdMods == 0 {
                            if let enabled = copyBoolAttribute(item, kAXEnabledAttribute as CFString) {
                                return enabled ? .enabled : .explicitlyDisabled
                            }
                        }
                    }
                }
            }
        }
        return .unknown
    }

    private func inspectMenuCapabilities(appElement: AXUIElement) -> (cutEnabled: Bool, boldEnabled: Bool) {
        var cutEnabled = false
        var boldEnabled = false

        guard let menuBar = copyAXElementAttribute(appElement, kAXMenuBarAttribute as CFString),
              let menus = copyAXArrayAttribute(menuBar, kAXChildrenAttribute as CFString) else {
            return (false, false)
        }

        for menuItem in menus.prefix(12) {
            let title = (copyStringAttribute(menuItem, kAXTitleAttribute as CFString) ?? "").lowercased()
            if title == "edit" || title == "编辑" {
                if let submenus = copyAXArrayAttribute(menuItem, kAXChildrenAttribute as CFString),
                   let editMenu = submenus.first,
                   let items = copyAXArrayAttribute(editMenu, kAXChildrenAttribute as CFString) {
                    for item in items.prefix(32) {
                        let cmdChar = copyStringAttribute(item, "AXMenuItemCmdChar" as CFString)?.uppercased()
                        let cmdMods = copyIntAttribute(item, "AXMenuItemCmdModifiers" as CFString) ?? 0
                        if cmdChar == "X" && cmdMods == 0 {
                            cutEnabled = copyBoolAttribute(item, kAXEnabledAttribute as CFString) ?? false
                            break
                        }
                    }
                }
            } else if title == "format" || title == "格式" {
                if let enabled = copyBoolAttribute(menuItem, kAXEnabledAttribute as CFString), enabled {
                    boldEnabled = true
                }
            }
        }
        return (cutEnabled, boldEnabled)
    }

    private func extractBrowserURL(appElement: AXUIElement, focusedElement: AXUIElement?) -> String? {
        if let el = focusedElement {
            var current: AXUIElement? = el
            for _ in 0..<8 {
                guard let node = current else { break }
                if let urlStr = copyURLString(node, "AXURL" as CFString) ?? copyURLString(node, kAXDocumentAttribute as CFString) {
                    if urlStr.hasPrefix("http://") || urlStr.hasPrefix("https://") {
                        return urlStr
                    }
                }
                current = copyAXElementAttribute(node, kAXParentAttribute as CFString)
            }
        }
        if let win = copyAXElementAttribute(appElement, kAXFocusedWindowAttribute as CFString) {
            if let doc = copyURLString(win, kAXDocumentAttribute as CFString),
               doc.hasPrefix("http://") || doc.hasPrefix("https://") {
                return doc
            }
        }
        return nil
    }

    // MARK: - Low-level AX Helpers

    private func copyStringAttribute(_ el: AXUIElement, _ attr: CFString) -> String? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success else { return nil }
        return val as? String
    }

    private func copyURLString(_ el: AXUIElement, _ attr: CFString) -> String? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success else { return nil }
        if let url = val as? URL { return url.absoluteString }
        if let str = val as? String { return str }
        return nil
    }

    private func copyBoolAttribute(_ el: AXUIElement, _ attr: CFString) -> Bool? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success else { return nil }
        return (val as? NSNumber)?.boolValue
    }

    private func copyIntAttribute(_ el: AXUIElement, _ attr: CFString) -> Int? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success else { return nil }
        return (val as? NSNumber)?.intValue
    }

    private func copySelectedRange(_ el: AXUIElement) -> CFRange? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &val) == .success,
              let obj = val, CFGetTypeID(obj) == AXValueGetTypeID() else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(obj as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private func copyAXElementAttribute(_ el: AXUIElement, _ attr: CFString) -> AXUIElement? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success,
              let obj = val, CFGetTypeID(obj) == AXUIElementGetTypeID() else {
            return nil
        }
        return (obj as! AXUIElement)
    }

    private func copyAXArrayAttribute(_ el: AXUIElement, _ attr: CFString) -> [AXUIElement]? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success,
              let arr = val as? [AXUIElement] else {
            return nil
        }
        return arr
    }
}

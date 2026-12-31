import Foundation
import AppKit
import CoreGraphics

public struct SelectionGestureEvent: Sendable {
    public let reason: String
    public let mouseLocationAppKit: CGPoint
    public let mouseDownPointCG: CGPoint
    public let modifierFlags: CGEventFlags
    public let highConfidenceTextGesture: Bool
}

/// Rock-solid global event monitor backed by AppKit `NSEvent.addGlobalMonitorForEvents`
/// (split into independent mouse and keyboard monitors).
/// Unlike `CGEvent.tapCreate`, AppKit global monitors are NEVER silently disabled (`enabled = false`)
/// by WindowServer timeout or transient Secure Event Input dialogs, and perform zero synchronous AX IPC.
@MainActor
public final class EventMonitor {
    public var onSelectionGesture: ((SelectionGestureEvent) -> Void)?
    public var onDoubleOptionTrigger: ((CGPoint) -> Void)?
    public var onDismissRequest: ((String) -> Void)?
    public var onMouseMoved: ((CGPoint) -> Void)?
    public var isPointInsideOwnUI: ((CGPoint) -> Bool)?
    public var isMonitoringEnabled: (() -> Bool)?

    public private(set) var isRunning = false
    public private(set) var lastStartError: String?

    private var mouseMonitor: Any?
    private var keyboardMonitor: Any?
    private var localKeyMonitor: Any?

    // Lightweight mouse gesture state (no IPC)
    private var mouseDownPointAppKit: CGPoint?
    private var mouseDownClickCount: Int = 0
    private var maxDragDistance: CGFloat = 0
    private var startedInsideOwnUI = false

    // Strict double-Option tap state machine (uses event timestamps & resets on any drag/click/key)
    private var optionDownTime: TimeInterval?
    private var optionInterrupted = false
    private var lastOptionReleaseTime: TimeInterval = 0

    // Scroll accumulator
    private var accumulatedScroll: CGFloat = 0

    public init() {}

    @discardableResult
    public func start() -> Bool {
        if mouseMonitor != nil {
            isRunning = true
            lastStartError = nil
            return true
        }

        let mouseMask: NSEvent.EventTypeMask = [
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp,
            .rightMouseDown,
            .mouseMoved,
            .scrollWheel
        ]

        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseMask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleMouseEvent(event)
            }
        }

        let keyMask: NSEvent.EventTypeMask = [
            .keyDown,
            .flagsChanged
        ]

        keyboardMonitor = NSEvent.addGlobalMonitorForEvents(matching: keyMask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleKeyboardEvent(event)
            }
        }

        // Also catch Escape when HoverClip's own windows are focused
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 {
                MainActor.assumeIsolated {
                    self?.onDismissRequest?("escape")
                }
            }
            return event
        }

        if mouseMonitor == nil {
            isRunning = false
            lastStartError = "无法启动全局鼠标事件监听（请确认已授予辅助功能权限）"
            return false
        }

        isRunning = true
        lastStartError = nil
        return true
    }

    public func stop() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        if let k = keyboardMonitor { NSEvent.removeMonitor(k) }
        if let l = localKeyMonitor { NSEvent.removeMonitor(l) }
        mouseMonitor = nil
        keyboardMonitor = nil
        localKeyMonitor = nil
        isRunning = false
    }

    private func handleMouseEvent(_ event: NSEvent) {
        if let enabledCheck = isMonitoringEnabled, !enabledCheck() {
            resetOptionTap()
            mouseDownPointAppKit = nil
            return
        }

        let appKitLoc = NSEvent.mouseLocation

        switch event.type {
        case .leftMouseDown:
            resetOptionTap()
            accumulatedScroll = 0

            if isPointInsideOwnUI?(appKitLoc) ?? false {
                startedInsideOwnUI = true
                mouseDownPointAppKit = nil
                return
            }

            startedInsideOwnUI = false
            onDismissRequest?("mouseDownOutside")
            mouseDownPointAppKit = appKitLoc
            mouseDownClickCount = event.clickCount
            maxDragDistance = 0

        case .leftMouseDragged:
            resetOptionTap()
            guard !startedInsideOwnUI, let start = mouseDownPointAppKit else { return }
            let dist = hypot(appKitLoc.x - start.x, appKitLoc.y - start.y)
            if dist > maxDragDistance {
                maxDragDistance = dist
            }

        case .leftMouseUp:
            guard !startedInsideOwnUI, let start = mouseDownPointAppKit else {
                startedInsideOwnUI = false
                return
            }
            defer { mouseDownPointAppKit = nil }

            let dragDist = max(maxDragDistance, hypot(appKitLoc.x - start.x, appKitLoc.y - start.y))
            let clickCount = max(mouseDownClickCount, event.clickCount)
            let cgFlags = Self.toCGEventFlags(event.modifierFlags)
            let downCG = ScreenGeometry.appKitPointToCG(start)

            if clickCount == 2 {
                onSelectionGesture?(SelectionGestureEvent(
                    reason: "双击选词",
                    mouseLocationAppKit: appKitLoc,
                    mouseDownPointCG: downCG,
                    modifierFlags: cgFlags,
                    highConfidenceTextGesture: true
                ))
            } else if clickCount >= 3 {
                onSelectionGesture?(SelectionGestureEvent(
                    reason: "三击选段",
                    mouseLocationAppKit: appKitLoc,
                    mouseDownPointCG: downCG,
                    modifierFlags: cgFlags,
                    highConfidenceTextGesture: true
                ))
            } else if dragDist >= 8 {
                onSelectionGesture?(SelectionGestureEvent(
                    reason: "拖选文本",
                    mouseLocationAppKit: appKitLoc,
                    mouseDownPointCG: downCG,
                    modifierFlags: cgFlags,
                    highConfidenceTextGesture: dragDist < 2400
                ))
            } else if cgFlags.contains(.maskShift) && dragDist < 8 {
                onSelectionGesture?(SelectionGestureEvent(
                    reason: "Shift+点击扩选",
                    mouseLocationAppKit: appKitLoc,
                    mouseDownPointCG: downCG,
                    modifierFlags: cgFlags,
                    highConfidenceTextGesture: true
                ))
            }

        case .rightMouseDown:
            resetOptionTap()
            if !(isPointInsideOwnUI?(appKitLoc) ?? false) {
                onDismissRequest?("rightClick")
            }

        case .mouseMoved:
            onMouseMoved?(appKitLoc)

        case .scrollWheel:
            resetOptionTap()
            accumulatedScroll += abs(event.scrollingDeltaY)
            if accumulatedScroll > 24 {
                accumulatedScroll = 0
                onDismissRequest?("scroll")
            }

        default:
            break
        }
    }

    private func handleKeyboardEvent(_ event: NSEvent) {
        if let enabledCheck = isMonitoringEnabled, !enabledCheck() {
            resetOptionTap()
            return
        }

        switch event.type {
        case .keyDown:
            optionInterrupted = true
            if event.keyCode == 53 {
                onDismissRequest?("escape")
            } else {
                let mods = event.modifierFlags
                if !mods.contains(.command) && !mods.contains(.control) {
                    onDismissRequest?("typing")
                }
            }

        case .flagsChanged:
            let keyCode = event.keyCode
            let isOptionKeyEvent = (keyCode == 58 || keyCode == 61)
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let onlyOption = mods == .option
            let eventTime = event.timestamp

            if isOptionKeyEvent && onlyOption && optionDownTime == nil {
                optionDownTime = eventTime
                optionInterrupted = false
            } else if isOptionKeyEvent && !mods.contains(.option), let downTime = optionDownTime {
                optionDownTime = nil
                let holdDuration = eventTime - downTime
                if !optionInterrupted && holdDuration >= 0 && holdDuration <= 0.28 {
                    if lastOptionReleaseTime > 0 && (eventTime - lastOptionReleaseTime) <= 0.34 {
                        lastOptionReleaseTime = 0
                        onDoubleOptionTrigger?(NSEvent.mouseLocation)
                    } else {
                        lastOptionReleaseTime = eventTime
                    }
                } else {
                    lastOptionReleaseTime = 0
                }
            } else if mods.contains(.command) || mods.contains(.control) || mods.contains(.shift) {
                optionInterrupted = true
                lastOptionReleaseTime = 0
            }

        default:
            break
        }
    }

    private func resetOptionTap() {
        optionDownTime = nil
        optionInterrupted = true
        lastOptionReleaseTime = 0
    }

    private static func toCGEventFlags(_ nsFlags: NSEvent.ModifierFlags) -> CGEventFlags {
        var flags: CGEventFlags = []
        if nsFlags.contains(.command) { flags.insert(.maskCommand) }
        if nsFlags.contains(.option) { flags.insert(.maskAlternate) }
        if nsFlags.contains(.control) { flags.insert(.maskControl) }
        if nsFlags.contains(.shift) { flags.insert(.maskShift) }
        return flags
    }
}

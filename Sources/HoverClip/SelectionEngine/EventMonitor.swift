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

/// Ultra-lightweight global event monitor on the main RunLoop.
/// Performs ZERO synchronous AX IPC and ZERO TIFF encoding inside callbacks so scrolling/clicking stays 120Hz smooth.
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

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    // Lightweight mouse gesture state (no IPC)
    private var mouseDownPointCG: CGPoint?
    private var mouseDownClickCount: Int64 = 0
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
        if eventTap != nil {
            isRunning = true
            lastStartError = nil
            return true
        }

        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<EventMonitor>.fromOpaque(refcon).takeUnretainedValue()
                MainActor.assumeIsolated {
                    monitor.handleEvent(type: type, event: event)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            isRunning = false
            lastStartError = "无法安装全局事件监听（请确认已授予辅助功能权限，并尝试重试）"
            return false
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
        lastStartError = nil
        return true
    }

    public func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isRunning = false
    }

    private func handleEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        // Fast short-circuit when user paused monitoring
        if let enabledCheck = isMonitoringEnabled, !enabledCheck() {
            resetOptionTap()
            mouseDownPointCG = nil
            return
        }

        switch type {
        case .leftMouseDown:
            resetOptionTap()
            handleLeftMouseDown(event)
        case .leftMouseDragged:
            resetOptionTap()
            handleLeftMouseDragged(event)
        case .leftMouseUp:
            handleLeftMouseUp(event)
        case .rightMouseDown:
            resetOptionTap()
            let ptAppKit = ScreenGeometry.cgPointToAppKit(event.location)
            if !(isPointInsideOwnUI?(ptAppKit) ?? false) {
                onDismissRequest?("rightClick")
            }
        case .mouseMoved:
            let ptAppKit = ScreenGeometry.cgPointToAppKit(event.location)
            onMouseMoved?(ptAppKit)
        case .keyDown:
            optionInterrupted = true
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if keyCode == 53 {
                onDismissRequest?("escape")
            } else {
                let mods = event.flags
                if !mods.contains(.maskCommand) && !mods.contains(.maskControl) {
                    onDismissRequest?("typing")
                }
            }
        case .flagsChanged:
            handleFlagsChanged(event)
        case .scrollWheel:
            resetOptionTap()
            let dy = abs(CGFloat(event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)))
            accumulatedScroll += dy
            if accumulatedScroll > 24 {
                accumulatedScroll = 0
                onDismissRequest?("scroll")
            }
        default:
            break
        }
    }

    private func handleLeftMouseDown(_ event: CGEvent) {
        accumulatedScroll = 0
        let cgLoc = event.location
        let appKitLoc = ScreenGeometry.cgPointToAppKit(cgLoc)

        if isPointInsideOwnUI?(appKitLoc) ?? false {
            startedInsideOwnUI = true
            mouseDownPointCG = nil
            return
        }

        startedInsideOwnUI = false
        onDismissRequest?("mouseDownOutside")

        mouseDownPointCG = cgLoc
        mouseDownClickCount = event.getIntegerValueField(.mouseEventClickState)
        maxDragDistance = 0
    }

    private func handleLeftMouseDragged(_ event: CGEvent) {
        guard !startedInsideOwnUI, let start = mouseDownPointCG else { return }
        let cur = event.location
        let dist = hypot(cur.x - start.x, cur.y - start.y)
        if dist > maxDragDistance {
            maxDragDistance = dist
        }
    }

    private func handleLeftMouseUp(_ event: CGEvent) {
        guard !startedInsideOwnUI, let start = mouseDownPointCG else {
            startedInsideOwnUI = false
            return
        }
        defer { mouseDownPointCG = nil }

        let endCG = event.location
        let endAppKit = ScreenGeometry.cgPointToAppKit(endCG)
        let dragDist = max(maxDragDistance, hypot(endCG.x - start.x, endCG.y - start.y))
        let clickCount = max(mouseDownClickCount, event.getIntegerValueField(.mouseEventClickState))
        let flags = event.flags

        if clickCount == 2 {
            onSelectionGesture?(SelectionGestureEvent(
                reason: "双击选词",
                mouseLocationAppKit: endAppKit,
                mouseDownPointCG: start,
                modifierFlags: flags,
                highConfidenceTextGesture: true
            ))
        } else if clickCount >= 3 {
            onSelectionGesture?(SelectionGestureEvent(
                reason: "三击选段",
                mouseLocationAppKit: endAppKit,
                mouseDownPointCG: start,
                modifierFlags: flags,
                highConfidenceTextGesture: true
            ))
        } else if dragDist >= 8 {
            onSelectionGesture?(SelectionGestureEvent(
                reason: "拖选文本",
                mouseLocationAppKit: endAppKit,
                mouseDownPointCG: start,
                modifierFlags: flags,
                highConfidenceTextGesture: dragDist < 900
            ))
        } else if flags.contains(.maskShift) && dragDist < 8 {
            onSelectionGesture?(SelectionGestureEvent(
                reason: "Shift+点击扩选",
                mouseLocationAppKit: endAppKit,
                mouseDownPointCG: start,
                modifierFlags: flags,
                highConfidenceTextGesture: false
            ))
        }
    }

    private func handleFlagsChanged(_ event: CGEvent) {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        // Left Option (58) or Right Option (61) only
        let isOptionKeyEvent = (keyCode == 58 || keyCode == 61)
        let flags = event.flags
        let onlyOption = flags.contains(.maskAlternate)
            && !flags.contains(.maskCommand)
            && !flags.contains(.maskControl)
            && !flags.contains(.maskShift)

        let eventTime = TimeInterval(event.timestamp) / 1_000_000_000.0

        if isOptionKeyEvent && onlyOption && optionDownTime == nil {
            optionDownTime = eventTime
            optionInterrupted = false
        } else if isOptionKeyEvent && !flags.contains(.maskAlternate), let downTime = optionDownTime {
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
        } else if flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskShift) {
            optionInterrupted = true
            lastOptionReleaseTime = 0
        }
    }

    private func resetOptionTap() {
        optionDownTime = nil
        optionInterrupted = true
        lastOptionReleaseTime = 0
    }
}

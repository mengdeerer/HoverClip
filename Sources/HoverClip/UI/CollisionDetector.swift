import Foundation
import AppKit
import CoreGraphics

public struct PlacementResult: Sendable {
    public let frame: CGRect
    public let obstacleSummary: String
    public let placementSummary: String
}

/// Computes non-overlapping screen coordinates for HoverClip's floating overlays.
/// Window-list obstacle scanning runs off MainActor; multi-monitor selection anchors cleanly to selectionRect.
public final class CollisionDetector: Sendable {
    public init() {}

    public func detectObstaclesAsync(
        for context: SelectionContext,
        ownWindowNumbers: Set<Int>,
        extraObstacles: [CGRect] = []
    ) async -> [CGRect] {
        await Task.detached(priority: .userInitiated) {
            self.detectObstaclesSync(for: context, ownWindowNumbers: ownWindowNumbers, extraObstacles: extraObstacles)
        }.value
    }

    private func detectObstaclesSync(
        for context: SelectionContext,
        ownWindowNumbers: Set<Int>,
        extraObstacles: [CGRect]
    ) -> [CGRect] {
        var obstacles = extraObstacles
        let anchorRect = context.selectionRect ?? CGRect(
            x: context.mouseLocation.x - 20,
            y: context.mouseLocation.y - 10,
            width: 40,
            height: 20
        )
        let searchZone = anchorRect.insetBy(dx: -240, dy: -160)

        if let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            let selfPID = ProcessInfo.processInfo.processIdentifier
            for info in infoList {
                guard let winNum = info[kCGWindowNumber as String] as? Int,
                      !ownWindowNumbers.contains(winNum),
                      let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                      ownerPID != selfPID,
                      let layer = info[kCGWindowLayer as String] as? Int,
                      let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                      let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                    continue
                }

                if cgRect.width < 24 || cgRect.height < 18 { continue }
                if cgRect.width > 680 || cgRect.height > 180 { continue }

                let isSameAppPopup = (ownerPID == context.pid) && (layer >= 0)
                let isElevatedFloating = (layer >= 3 && layer <= 100)
                guard isSameAppPopup || isElevatedFloating else { continue }

                let appKitRect = ScreenGeometry.cgRectToAppKit(cgRect)
                if appKitRect.intersects(searchZone) {
                    obstacles.append(appKitRect)
                }
            }
        }
        return obstacles
    }

    public func computeMicroIconPlacement(
        context: SelectionContext,
        iconSize: CGSize,
        settings: AppSettings,
        obstacles: [CGRect]
    ) -> PlacementResult {
        guard let screen = ScreenGeometry.screen(containingAppKitRect: context.selectionRect, fallbackPoint: context.mouseLocation) else {
            return PlacementResult(frame: CGRect(origin: context.mouseLocation, size: iconSize), obstacleSummary: "无屏", placementSummary: "兜底")
        }
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let extraOffset = settings.effectiveVerticalOffset(for: context.bundleIdentifier)

        let anchorX: CGFloat
        let anchorBottomY: CGFloat
        let anchorTopY: CGFloat
        if let sel = context.selectionRect, screen.frame.intersects(sel) {
            anchorX = min(sel.maxX, context.mouseLocation.x + 80)
            anchorBottomY = min(sel.minY, context.mouseLocation.y)
            anchorTopY = max(sel.maxY, context.mouseLocation.y)
        } else {
            anchorX = context.mouseLocation.x
            anchorBottomY = context.mouseLocation.y
            anchorTopY = context.mouseLocation.y
        }

        let bottomRight = ("右下角默认", CGRect(
            x: anchorX + 10,
            y: anchorBottomY - iconSize.height - 8 - extraOffset,
            width: iconSize.width,
            height: iconSize.height
        ))
        let bottomLeft = ("左下角避让", CGRect(
            x: anchorX - iconSize.width - 10,
            y: anchorBottomY - iconSize.height - 8 - extraOffset,
            width: iconSize.width,
            height: iconSize.height
        ))
        let belowOffset = ("下方下移避让", CGRect(
            x: anchorX + 10,
            y: anchorBottomY - iconSize.height - 48 - extraOffset,
            width: iconSize.width,
            height: iconSize.height
        ))
        let topRight = ("右上方", CGRect(
            x: anchorX + 10,
            y: anchorTopY + 10 + extraOffset,
            width: iconSize.width,
            height: iconSize.height
        ))

        let preferred = settings.effectivePosition(for: context.bundleIdentifier)
        let candidates: [(String, CGRect)] = preferred == .above
            ? [topRight, bottomRight, bottomLeft, belowOffset]
            : [bottomRight, bottomLeft, belowOffset, topRight]

        let chosen = pickBestCandidate(candidates: candidates, obstacles: obstacles, visibleBounds: visible)
        let obsText = obstacles.isEmpty ? "无浮层遮挡" : "检测到 \(obstacles.count) 个附近浮层"
        return PlacementResult(frame: chosen.rect, obstacleSummary: obsText, placementSummary: "微图标·\(chosen.label)")
    }

    public func computeActionBarPlacement(
        context: SelectionContext,
        barSize: CGSize,
        microIconFrame: CGRect?,
        settings: AppSettings,
        obstacles: [CGRect]
    ) -> PlacementResult {
        let anchorScreen: NSScreen?
        if let iconFrame = microIconFrame {
            anchorScreen = ScreenGeometry.screen(containingAppKitRect: iconFrame, fallbackPoint: context.mouseLocation)
        } else {
            anchorScreen = ScreenGeometry.screen(containingAppKitRect: context.selectionRect, fallbackPoint: context.mouseLocation)
        }
        guard let screen = anchorScreen else {
            return PlacementResult(frame: CGRect(origin: context.mouseLocation, size: barSize), obstacleSummary: "无屏", placementSummary: "兜底")
        }

        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let extraOffset = settings.effectiveVerticalOffset(for: context.bundleIdentifier)
        let preferred = settings.effectivePosition(for: context.bundleIdentifier)

        if let iconFrame = microIconFrame {
            let candidates: [(String, CGRect)] = [
                ("微图标原地右展", CGRect(x: iconFrame.minX - 8, y: iconFrame.midY - barSize.height / 2, width: barSize.width, height: barSize.height)),
                ("微图标下方展开", CGRect(x: iconFrame.midX - barSize.width / 2, y: iconFrame.minY - barSize.height - 6, width: barSize.width, height: barSize.height)),
                ("微图标上方展开", CGRect(x: iconFrame.midX - barSize.width / 2, y: iconFrame.maxY + 6, width: barSize.width, height: barSize.height)),
                ("微图标居中展开", CGRect(x: iconFrame.midX - barSize.width / 2, y: iconFrame.midY - barSize.height / 2, width: barSize.width, height: barSize.height))
            ]
            let chosen = pickBestCandidate(candidates: candidates, obstacles: obstacles, visibleBounds: visible)
            let obsText = obstacles.isEmpty ? "无浮层遮挡" : "检测到 \(obstacles.count) 个附近浮层"
            return PlacementResult(frame: chosen.rect, obstacleSummary: obsText, placementSummary: chosen.label)
        }

        let selRect: CGRect
        if let r = context.selectionRect, screen.frame.intersects(r) {
            selRect = r
        } else {
            selRect = CGRect(x: context.mouseLocation.x - 16, y: context.mouseLocation.y - 10, width: 32, height: 20)
        }

        let centerX = selRect.midX
        let belowRect = CGRect(x: centerX - barSize.width / 2, y: selRect.minY - barSize.height - 10 - extraOffset, width: barSize.width, height: barSize.height)
        let aboveRect = CGRect(x: centerX - barSize.width / 2, y: selRect.maxY + 10 + extraOffset, width: barSize.width, height: barSize.height)
        let cursorBRRect = CGRect(x: context.mouseLocation.x + 8, y: context.mouseLocation.y - barSize.height - 12 - extraOffset, width: barSize.width, height: barSize.height)

        var candidates: [(String, CGRect)]
        switch preferred {
        case .below:
            candidates = [("选区下方", belowRect), ("选区上方翻转", aboveRect), ("鼠标右下方", cursorBRRect)]
        case .above:
            candidates = [("选区上方", aboveRect), ("选区下方翻转", belowRect), ("鼠标右下方", cursorBRRect)]
        case .cursorBottomRight:
            candidates = [("鼠标右下方", cursorBRRect), ("选区下方", belowRect), ("选区上方翻转", aboveRect)]
        }

        if let firstObs = obstacles.first {
            candidates.append(("浮层下方避让", CGRect(x: centerX - barSize.width / 2, y: firstObs.minY - barSize.height - 8, width: barSize.width, height: barSize.height)))
            candidates.append(("浮层上方避让", CGRect(x: centerX - barSize.width / 2, y: firstObs.maxY + 8, width: barSize.width, height: barSize.height)))
        }

        let chosen = pickBestCandidate(candidates: candidates, obstacles: obstacles, visibleBounds: visible)
        let obsText = obstacles.isEmpty ? "无浮层遮挡" : "检测到 \(obstacles.count) 个附近浮层"
        return PlacementResult(frame: chosen.rect, obstacleSummary: obsText, placementSummary: chosen.label)
    }

    private func pickBestCandidate(
        candidates: [(String, CGRect)],
        obstacles: [CGRect],
        visibleBounds: CGRect
    ) -> (label: String, rect: CGRect) {
        for (label, rawRect) in candidates {
            let clamped = clamp(rawRect, inside: visibleBounds)
            let verticalShifted = abs(clamped.origin.y - rawRect.origin.y) > 20
            let padded = clamped.insetBy(dx: -4, dy: -4)
            let collides = obstacles.contains { $0.intersects(padded) }
            if !collides && !verticalShifted {
                return (label, clamped)
            }
        }
        for (label, rawRect) in candidates {
            let clamped = clamp(rawRect, inside: visibleBounds)
            let padded = clamped.insetBy(dx: -4, dy: -4)
            if !obstacles.contains(where: { $0.intersects(padded) }) {
                return (label + "(屏幕自适应)", clamped)
            }
        }
        let fallback = candidates[0]
        return (fallback.0 + "(兜底)", clamp(fallback.1, inside: visibleBounds))
    }

    private func clamp(_ rect: CGRect, inside bounds: CGRect) -> CGRect {
        var r = rect
        r.size.width = min(r.size.width, bounds.width)
        if r.maxX > bounds.maxX { r.origin.x = bounds.maxX - r.width }
        if r.minX < bounds.minX { r.origin.x = bounds.minX }
        if r.maxY > bounds.maxY { r.origin.y = bounds.maxY - r.height }
        if r.minY < bounds.minY { r.origin.y = bounds.minY }
        return r
    }
}

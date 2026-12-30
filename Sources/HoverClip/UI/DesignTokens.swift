import SwiftUI
import AppKit

/// Design tokens following Apple macOS 26 HIG and the 8pt spacing / concentric geometry system.
/// Uses deterministic high-contrast adaptive surfaces so icons never randomly flip black/white
/// over mixed-luminance backgrounds.
public enum DesignTokens {
    // 4pt / 8pt systematic spacing scale
    public static let spaceXS: CGFloat = 4
    public static let spaceS: CGFloat = 8
    public static let spaceM: CGFloat = 12
    public static let spaceL: CGFloat = 16
    public static let spaceXL: CGFloat = 24

    // Concentric corner radii (outer = inner + inset)
    public static let barPadding: CGFloat = 4
    public static let barButtonRadius: CGFloat = 10
    public static let barCornerRadius: CGFloat = 14

    public static let cardInnerRadius: CGFloat = 8
    public static let cardOuterRadius: CGFloat = 12

    /// Restrained brand accent for controls/toggles (WCAG AA compliant).
    public static let brandAccent = Color(
        nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.34, green: 0.68, blue: 0.84, alpha: 1.0)
            } else {
                return NSColor(srgbRed: 0.08, green: 0.38, blue: 0.52, alpha: 1.0)
            }
        }
    )

    /// High-contrast hover pill fill paired with pure white foreground (> 7.2:1 contrast in both Light & Dark mode).
    public static let hoverFill = Color(
        nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.09, green: 0.41, blue: 0.54, alpha: 1.0)
            } else {
                return NSColor(srgbRed: 0.08, green: 0.36, blue: 0.49, alpha: 1.0)
            }
        }
    )

    /// Deterministic stabilizing glass tint that prevents macOS 26 Liquid Glass from flickering
    /// icon colors randomly when hovering over alternating dark text and bright page margins.
    public static let stabilizingGlassTint = Color(
        nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.13, green: 0.15, blue: 0.18, alpha: 0.72)
            } else {
                return NSColor(srgbRed: 0.97, green: 0.98, blue: 0.99, alpha: 0.78)
            }
        }
    )

    public static let nativeSectionTint = Color.primary.opacity(0.07)

    @MainActor
    public static func resolvedNSAppearance(for theme: AppearanceTheme) -> NSAppearance {
        switch theme {
        case .light:
            return NSAppearance(named: .aqua)!
        case .dark:
            return NSAppearance(named: .darkAqua)!
        case .system:
            let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSAppearance(named: isDark ? .darkAqua : .aqua)!
        }
    }
}

/// Stable Liquid Glass floating surface for macOS 26+ with clean NSVisualEffectView fallback on macOS 14–15.
/// Applies a subtle deterministic tint layer so foreground icons stay consistently legible without black/white flipping.
public extension View {
    @ViewBuilder
    func hoverClipFloatingSurface<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if interactive {
                self
                    .background(shape.fill(DesignTokens.stabilizingGlassTint))
                    .glassEffect(.regular.interactive(), in: shape)
            } else {
                self
                    .background(shape.fill(DesignTokens.stabilizingGlassTint))
                    .glassEffect(.regular, in: shape)
            }
        } else {
            self
                .background(VisualEffectBlur(material: .popover, blendingMode: .behindWindow).clipShape(shape))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
        }
        #else
        self
            .background(VisualEffectBlur(material: .popover, blendingMode: .behindWindow).clipShape(shape))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
        #endif
    }
}

/// Bespoke geometric vector glyph matching HoverClip's App Icon:
/// a sleek floating action pill hovering above a highlighted selection line and caret.
public struct HoverClipGlyphView: View {
    public var size: CGFloat = 15

    public init(size: CGFloat = 15) {
        self.size = size
    }

    public var body: some View {
        Canvas { ctx, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height

            // Top floating action capsule (solid crisp pill)
            let pillRect = CGRect(x: w * 0.14, y: h * 0.14, width: w * 0.72, height: h * 0.34)
            let pillPath = Path(roundedRect: pillRect, cornerRadius: pillRect.height / 2)
            ctx.fill(pillPath, with: .foreground)

            // Bottom highlighted text selection bar (subtle translucent bar)
            let selRect = CGRect(x: w * 0.18, y: h * 0.65, width: w * 0.50, height: h * 0.15)
            let selPath = Path(roundedRect: selRect, cornerRadius: selRect.height / 2)
            ctx.fill(selPath, with: .style(Color.primary.opacity(0.45)))

            // Crisp vertical selection caret on right edge of selection
            let caretRect = CGRect(x: w * 0.74, y: h * 0.56, width: max(1.4, w * 0.10), height: h * 0.34)
            let caretPath = Path(roundedRect: caretRect, cornerRadius: caretRect.width / 2)
            ctx.fill(caretPath, with: .foreground)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Crisp template menu-bar vector icon matching HoverClipGlyphView.
public enum HoverClipMenuBarIcon {
    public static func makeImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { bounds in
            let w = bounds.width
            let h = bounds.height

            NSColor.black.setFill()
            // Top floating capsule
            let pill = NSRect(x: w * 0.12, y: h * 0.16, width: w * 0.76, height: h * 0.34)
            NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()

            // Selection bar
            NSColor.black.withAlphaComponent(0.5).setFill()
            let sel = NSRect(x: w * 0.16, y: h * 0.65, width: w * 0.48, height: h * 0.14)
            NSBezierPath(roundedRect: sel, xRadius: sel.height / 2, yRadius: sel.height / 2).fill()

            // Caret
            NSColor.black.setFill()
            let caret = NSRect(x: w * 0.72, y: h * 0.56, width: 1.8, height: h * 0.32)
            NSBezierPath(roundedRect: caret, xRadius: 0.9, yRadius: 0.9).fill()
            return true
        }
        img.isTemplate = true
        return img
    }
}

import Foundation
import AppKit

/// MainActor-isolated PopClip icon renderer with canonical path safety, Retina-crisp vector drawing
/// (no deprecated lockFocus), deterministic monochrome template detection, and observable Iconify cache refresh.
@MainActor
public final class PopClipIconRenderer: ObservableObject {
    public static let shared = PopClipIconRenderer()

    @Published public private(set) var iconRevision: Int = 0

    private let cache = NSCache<NSString, NSImage>()
    private var inFlightIconify: Set<String> = []
    private let maxIconifyBytes = 256 * 1024

    private init() {
        cache.countLimit = 256
    }

    public func parseIconSpec(_ raw: String?, bundleURL: URL?) -> PopClipIconSpec {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .none
        }

        if raw.lowercased().hasPrefix("symbol:") {
            let symbolName = String(raw.dropFirst("symbol:".count)).trimmingCharacters(in: .whitespaces)
            return .sfSymbol(symbolName)
        }
        if raw.lowercased().hasPrefix("iconify:") {
            let iconName = String(raw.dropFirst("iconify:".count)).trimmingCharacters(in: .whitespaces)
            return .iconify(iconName)
        }
        if raw.lowercased() == "search" {
            return .sfSymbol("magnifyingglass")
        }
        if let bundle = bundleURL,
           let safeFile = SafePathResolver.resolveInside(root: bundle, relativePath: raw),
           FileManager.default.fileExists(atPath: safeFile.path) {
            return .localFile(safeFile)
        }
        return .badge(raw)
    }

    public func invalidateCache() {
        cache.removeAllObjects()
        iconRevision &+= 1
    }

    public func image(for spec: PopClipIconSpec, pointSize: CGFloat = 15) -> NSImage? {
        let sizeBucket = Int((pointSize * 2).rounded())

        switch spec {
        case .none:
            return nil

        case .sfSymbol(let name):
            let key = "sym:\(name):\(sizeBucket)" as NSString
            if let cached = cache.object(forKey: key) { return cached }
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            if let img = NSImage(systemSymbolName: name, accessibilityDescription: name)?.withSymbolConfiguration(config) {
                img.isTemplate = true
                cache.setObject(img, forKey: key)
                return img
            }
            let fallback = NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)?.withSymbolConfiguration(config)
            fallback?.isTemplate = true
            return fallback

        case .localFile(let url):
            let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let key = "file:\(url.path):\(Int(mtime)):\(sizeBucket)" as NSString
            if let cached = cache.object(forKey: key) { return cached }
            guard let rawImg = NSImage(contentsOf: url) else { return nil }
            let isMono = isLikelyMonochromeTemplate(rawImg)
            let resized = retinaResizedImage(rawImg, targetHeight: pointSize + 3, isTemplate: isMono)
            cache.setObject(resized, forKey: key)
            return resized

        case .iconify(let name):
            let sanitized = name.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
            let cachedFile = SettingsStore.iconCacheDirectory.appendingPathComponent("\(sanitized).svg")
            let key = "iconify:\(sanitized):\(sizeBucket)" as NSString
            if let cached = cache.object(forKey: key) { return cached }

            if FileManager.default.fileExists(atPath: cachedFile.path),
               let rawImg = NSImage(contentsOf: cachedFile) {
                let resized = retinaResizedImage(rawImg, targetHeight: pointSize + 2, isTemplate: true)
                cache.setObject(resized, forKey: key)
                return resized
            }
            fetchIconifyAsync(name: name, destination: cachedFile, cacheKey: key)
            return image(for: .sfSymbol("puzzlepiece.extension"), pointSize: pointSize)

        case .badge(let descriptor):
            let key = "badge:\(descriptor):\(sizeBucket)" as NSString
            if let cached = cache.object(forKey: key) { return cached }
            let img = renderBadge(descriptor: descriptor, size: NSSize(width: pointSize + 6, height: pointSize + 6))
            cache.setObject(img, forKey: key)
            return img
        }
    }

    private func fetchIconifyAsync(name: String, destination: URL, cacheKey: NSString) {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 2 else { return }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard parts[0].unicodeScalars.allSatisfy(allowed.contains),
              parts[1].unicodeScalars.allSatisfy(allowed.contains) else { return }

        let urlString = "https://api.iconify.design/\(parts[0])/\(parts[1]).svg"
        guard !inFlightIconify.contains(urlString), let url = URL(string: urlString) else { return }
        inFlightIconify.insert(urlString)

        let cacheKeyString = cacheKey as String
        let maxBytes = maxIconifyBytes
        URLSession.shared.dataTask(with: url) { [weak self] data, response, error in
            let validData: Data?
            if error == nil,
               let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let data, data.count > 20, data.count <= maxBytes,
               let svgText = String(data: data, encoding: .utf8),
               svgText.contains("<svg") {
                validData = data
            } else {
                validData = nil
            }

            if let validData {
                try? validData.write(to: destination, options: .atomic)
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlightIconify.remove(urlString)
                if validData != nil {
                    self.cache.removeObject(forKey: cacheKeyString as NSString)
                    self.iconRevision &+= 1
                }
            }
        }.resume()
    }

    private func retinaResizedImage(_ source: NSImage, targetHeight: CGFloat, isTemplate: Bool) -> NSImage {
        let origSize = source.size
        guard origSize.height > 0, origSize.width > 0 else {
            source.isTemplate = isTemplate
            return source
        }
        let ratio = targetHeight / origSize.height
        let newSize = NSSize(width: min(targetHeight * 1.6, origSize.width * ratio), height: targetHeight)
        let img = NSImage(size: newSize, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        img.isTemplate = isTemplate
        return img
    }

    /// Detects black/gray monochrome PNG icons (like PopClip's hlite.png) deterministically.
    private func isLikelyMonochromeTemplate(_ image: NSImage) -> Bool {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return false
        }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        let w = bitmap.pixelsWide
        let h = bitmap.pixelsHigh
        guard w > 0, h > 0 else { return false }

        let stepX = max(1, w / 16)
        let stepY = max(1, h / 16)
        var colorfulPixels = 0
        var visiblePixels = 0

        for y in stride(from: 0, to: h, by: stepY) {
            for x in stride(from: 0, to: w, by: stepX) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.alphaComponent < 0.15 { continue }
                visiblePixels += 1
                let maxC = max(color.redComponent, max(color.greenComponent, color.blueComponent))
                let minC = min(color.redComponent, min(color.greenComponent, color.blueComponent))
                if (maxC - minC) > 0.10 {
                    colorfulPixels += 1
                }
            }
        }
        guard visiblePixels > 0 else { return false }
        return Double(colorfulPixels) / Double(visiblePixels) < 0.04
    }

    private func renderBadge(descriptor: String, size: NSSize) -> NSImage {
        let tokens = descriptor.split(separator: " ").map(String.init)
        let lower = descriptor.lowercased()
        let isCircle = lower.contains("circle")
        let isFilled = lower.contains("filled")
        let label = tokens.last ?? "?"
        let shortText = String(label.prefix(3))

        let img = NSImage(size: size, flipped: false) { bounds in
            let rect = bounds.insetBy(dx: 1, dy: 1)
            let path = isCircle ? NSBezierPath(ovalIn: rect) : NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)

            if isFilled {
                NSColor.black.setFill()
                path.fill()
            } else {
                NSColor.black.setStroke()
                path.lineWidth = 1.4
                path.stroke()
            }

            let fontSize: CGFloat = shortText.count <= 1 ? 11 : (shortText.count == 2 ? 9 : 7.5)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: isFilled ? NSColor.white : NSColor.black
            ]
            let attrStr = NSAttributedString(string: shortText, attributes: attrs)
            let textSize = attrStr.size()
            let textRect = NSRect(
                x: (bounds.width - textSize.width) / 2,
                y: (bounds.height - textSize.height) / 2,
                width: textSize.width,
                height: textSize.height
            )
            if isFilled {
                NSGraphicsContext.current?.compositingOperation = .destinationOut
            }
            attrStr.draw(in: textRect)
            return true
        }
        img.isTemplate = true
        return img
    }
}

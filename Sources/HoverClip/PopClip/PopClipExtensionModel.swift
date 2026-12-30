import Foundation
import AppKit

public enum ExtensionSource: String, Sendable {
    case popClipSynced = "PopClip 目录同步"
    case hoverClipLocal = "HoverClip 本地"
}

public enum PopClipIconSpec: Equatable, Sendable {
    case localFile(URL)
    case sfSymbol(String)
    case iconify(String)
    case badge(String)
    case none
}

public enum PopClipOptionType: String, Sendable {
    case boolean
    case string
    case multiple
    case secret
    case heading
}

public struct PopClipOption: Identifiable, Equatable, Sendable {
    public var id: String { identifier }
    public let identifier: String
    public let labelMap: [String: String]
    public let fallbackLabel: String
    public let descriptionMap: [String: String]
    public let fallbackDescription: String?
    public let type: PopClipOptionType
    public let defaultValue: String
    public let values: [String]
    public let valueLabels: [String]
    public let icon: PopClipIconSpec

    public var label: String {
        PopClipLocalization.resolve(map: labelMap, fallback: fallbackLabel)
    }

    public var description: String? {
        let resolved = PopClipLocalization.resolve(map: descriptionMap, fallback: fallbackDescription ?? "")
        return resolved.isEmpty ? nil : resolved
    }

    public func labelForValue(at index: Int) -> String {
        if valueLabels.indices.contains(index) && !valueLabels[index].isEmpty {
            return valueLabels[index]
        }
        return values.indices.contains(index) ? values[index] : ""
    }
}

public struct PopClipAppRequirement: Equatable, Sendable {
    public let name: String?
    public let link: String?
    public let bundleIdentifiers: [String]
    public let checkInstalled: Bool
}

public enum PopClipActionKind: Equatable, Sendable {
    case javascript(code: String?, fileURL: URL?, isModule: Bool)
    case shellScript(script: String?, fileURL: URL?, interpreter: String)
    case appleScript(script: String?, fileURL: URL?)
    case url(template: String)
    case keyCombo(String)
    case shortcut(String)
    case service(String)
    case infoOnly
    case unsupported(String)
}

public struct PopClipActionDefinition: Identifiable, Equatable, Sendable {
    public let id: String
    public let titleMap: [String: String]
    public let fallbackTitle: String
    public let icon: PopClipIconSpec
    public let kind: PopClipActionKind
    public let requirements: [String]
    public let regex: String?
    public let requiredApps: [String]
    public let excludedApps: [String]
    public let before: String?
    public let after: String?
    public let stayVisible: Bool?
    public let captureHtml: Bool

    public func localizedTitle() -> String {
        PopClipLocalization.resolve(map: titleMap, fallback: fallbackTitle)
    }
}

public struct PopClipExtension: Identifiable, Sendable {
    public var id: String { identifier }
    public let identifier: String
    public let nameMap: [String: String]
    public let fallbackName: String
    public let descriptionMap: [String: String]
    public let fallbackDescription: String
    public let icon: PopClipIconSpec
    public let popclipVersion: Int?
    public let stayVisible: Bool
    public let appRequirement: PopClipAppRequirement?
    public let options: [PopClipOption]
    public let actions: [PopClipActionDefinition]
    public let bundleURL: URL
    public let source: ExtensionSource
    public let defaultEnabled: Bool
    public let configFormat: String
    public let compatibilityNotes: [String]

    public var displayName: String {
        PopClipLocalization.resolve(map: nameMap, fallback: fallbackName)
    }

    public var displayDescription: String {
        PopClipLocalization.resolve(map: descriptionMap, fallback: fallbackDescription)
    }
}

public enum ActionExecutionResult: Sendable {
    case none
    case success(String?)
    case text(String)
    case failure(String)
}

public struct ResolvedAction: Identifiable {
    public let id: String
    public let extensionID: String
    public let title: String
    public let tooltip: String
    public let iconSpec: PopClipIconSpec
    public let showTitleInBar: Bool
    public let stayVisible: Bool
    public let isInfoOnly: Bool
    public let isBuiltin: Bool
    public let matchedText: String
    public let perform: () async -> ActionExecutionResult
}

public enum PopClipLocalization {
    /// Resolves localized dictionary respecting language + script (so Traditional zh-Hant never degrades to zh-Hans).
    public static func resolve(map: [String: String], fallback: String) -> String {
        if map.isEmpty { return fallback }
        for lang in Locale.preferredLanguages {
            let norm = lang.lowercased().replacingOccurrences(of: "_", with: "-")
            if let exact = map[norm] { return exact }

            let parts = norm.split(separator: "-").map(String.init)
            if parts.first == "zh" {
                let isTraditional = parts.contains("hant") || parts.contains("tw") || parts.contains("hk") || parts.contains("mo")
                if isTraditional {
                    if let hit = map["zh-hant"] ?? map["zh-tw"] ?? map["zh-hk"] { return hit }
                } else {
                    if let hit = map["zh-hans"] ?? map["zh-cn"] ?? map["zh"] { return hit }
                }
            } else if parts.count >= 2 {
                let langScript = "\(parts[0])-\(parts[1])"
                if let hit = map[langScript] { return hit }
            }
            if let base = parts.first, base != "zh", let hit = map[base] {
                return hit
            }
        }
        return map["en"] ?? map["en-us"] ?? map["en-gb"] ?? map.values.first ?? fallback
    }

    public static func parseLocalizedField(_ raw: Any?) -> ([String: String], String) {
        if let str = raw as? String {
            return ([:], str)
        }
        if let dict = raw as? [String: Any] {
            var map: [String: String] = [:]
            for (k, v) in dict {
                if let s = v as? String {
                    map[k.lowercased().replacingOccurrences(of: "_", with: "-")] = s
                }
            }
            let fallback = map["en"] ?? map.values.first ?? ""
            return (map, fallback)
        }
        return ([:], "")
    }
}

/// Case-insensitive, space/hyphen/underscore-insensitive wrapper around parsed Config dictionaries.
public struct NormalizedDict {
    private let map: [String: Any]

    public init(_ raw: [String: Any]) {
        var normalized: [String: Any] = [:]
        for (k, v) in raw {
            normalized[Self.norm(k)] = v
        }
        self.map = normalized
    }

    public static func norm(_ key: String) -> String {
        key.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
    }

    public func value(_ keys: String...) -> Any? {
        for key in keys {
            if let v = map[Self.norm(key)] { return v }
        }
        return nil
    }

    public func string(_ keys: String...) -> String? {
        for key in keys {
            if let v = map[Self.norm(key)] {
                if let s = v as? String { return s }
                if let n = v as? NSNumber { return n.stringValue }
            }
        }
        return nil
    }

    public func bool(_ keys: String...) -> Bool? {
        for key in keys {
            if let v = map[Self.norm(key)] {
                if let b = v as? Bool { return b }
                if let n = v as? NSNumber { return n.boolValue }
                if let s = v as? String {
                    let low = s.lowercased()
                    if low == "true" || low == "1" || low == "yes" { return true }
                    if low == "false" || low == "0" || low == "no" { return false }
                }
            }
        }
        return nil
    }

    public func int(_ keys: String...) -> Int? {
        for key in keys {
            if let v = map[Self.norm(key)] {
                if let i = v as? Int { return i }
                if let n = v as? NSNumber { return n.intValue }
                if let s = v as? String, let i = Int(s) { return i }
            }
        }
        return nil
    }

    public func stringArray(_ keys: String...) -> [String] {
        for key in keys {
            if let v = map[Self.norm(key)] {
                if let arr = v as? [Any] {
                    return arr.compactMap { item in
                        if let s = item as? String { return s }
                        if let n = item as? NSNumber { return n.stringValue }
                        return nil
                    }
                }
                if let s = v as? String { return [s] }
            }
        }
        return []
    }

    public func dictArray(_ keys: String...) -> [[String: Any]] {
        for key in keys {
            if let arr = map[Self.norm(key)] as? [Any] {
                return arr.compactMap { $0 as? [String: Any] }
            }
        }
        return []
    }

    public func dict(_ keys: String...) -> [String: Any]? {
        for key in keys {
            if let d = map[Self.norm(key)] as? [String: Any] { return d }
        }
        return nil
    }
}

/// Validates that a resolved child path remains strictly inside `rootDirectory` (blocks `../` and symlink escapes).
public enum SafePathResolver {
    public static func resolveInside(root: URL, relativePath: String) -> URL? {
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let candidate = canonicalRoot.appendingPathComponent(relativePath).resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard candidate.path.hasPrefix(rootPrefix) else {
            return nil
        }
        return candidate
    }
}

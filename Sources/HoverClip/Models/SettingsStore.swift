import Foundation
import Combine

@MainActor
public final class SettingsStore: ObservableObject {
    public static let shared = SettingsStore()

    @Published public var settings: AppSettings {
        didSet {
            if !isLoading {
                save()
            }
        }
    }

    @Published public var diagnostics: [DiagnosticEvent] = []
    @Published public var eventTapError: String?

    private var isLoading = false
    private let fileURL: URL

    nonisolated public static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("HoverClip", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated public static var ownExtensionsDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("Extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated public static var popClipExtensionsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("PopClip/Extensions", isDirectory: true)
    }

    nonisolated public static var iconCacheDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("IconCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private init() {
        self.fileURL = Self.appSupportDirectory.appendingPathComponent("settings.json")
        self.settings = AppSettings()
        load()
    }

    public func load() {
        isLoading = true
        defer { isLoading = false }
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        }
    }

    public func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(settings) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    public func updateRule(for bundleID: String, appName: String, mutate: (inout AppRule) -> Void) {
        if let idx = settings.appRules.firstIndex(where: { $0.bundleIdentifier == bundleID }) {
            var rule = settings.appRules[idx]
            mutate(&rule)
            settings.appRules[idx] = rule
        } else {
            var rule = AppRule(bundleIdentifier: bundleID, appName: appName)
            mutate(&rule)
            settings.appRules.insert(rule, at: 0)
        }
    }

    public func removeRule(bundleID: String) {
        settings.appRules.removeAll { $0.bundleIdentifier == bundleID }
    }

    /// Reads an extension option. Secret options are stored strictly in macOS Keychain (never in settings.json).
    public func optionValue(extensionID: String, optionID: String, type: PopClipOptionType = .string, defaultValue: String) -> String {
        if type == .secret {
            // Migrate any legacy plaintext secret out of settings.json if present
            if let legacy = settings.extensionOptionValues[extensionID]?[optionID], !legacy.isEmpty {
                KeychainHelper.setSecret(legacy, extensionID: extensionID, optionID: optionID)
                var map = settings.extensionOptionValues[extensionID] ?? [:]
                map.removeValue(forKey: optionID)
                settings.extensionOptionValues[extensionID] = map
            }
            return KeychainHelper.getSecret(extensionID: extensionID, optionID: optionID) ?? ""
        }
        return settings.extensionOptionValues[extensionID]?[optionID] ?? defaultValue
    }

    public func setOptionValue(extensionID: String, optionID: String, type: PopClipOptionType = .string, value: String) {
        if type == .secret {
            KeychainHelper.setSecret(value, extensionID: extensionID, optionID: optionID)
            if settings.extensionOptionValues[extensionID]?[optionID] != nil {
                var map = settings.extensionOptionValues[extensionID] ?? [:]
                map.removeValue(forKey: optionID)
                settings.extensionOptionValues[extensionID] = map
            }
            return
        }
        var map = settings.extensionOptionValues[extensionID] ?? [:]
        map[optionID] = value
        settings.extensionOptionValues[extensionID] = map
    }

    public func isExtensionEnabled(_ extensionID: String, defaultEnabled: Bool) -> Bool {
        settings.extensionEnabledOverrides[extensionID] ?? defaultEnabled
    }

    public func setExtensionEnabled(_ extensionID: String, enabled: Bool) {
        settings.extensionEnabledOverrides[extensionID] = enabled
    }

    public func recordDiagnostic(_ event: DiagnosticEvent) {
        guard settings.enableDiagnosticsCapture else { return }
        diagnostics.insert(event, at: 0)
        if diagnostics.count > 40 {
            diagnostics.removeLast(diagnostics.count - 40)
        }
    }
}

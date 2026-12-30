import Settings

/// Disambiguates Sindre Sorhus `Settings` enum from `SwiftUI.Settings` across SwiftUI files.
public typealias Prefs = Settings

public extension Prefs.PaneIdentifier {
    static let general = Self("general")
    static let rules = Self("rules")
    static let extensions = Self("extensions")
    static let diagnostics = Self("diagnostics")
}

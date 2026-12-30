import Settings

/// Disambiguates Sindre Sorhus `Settings` enum from `SwiftUI.Settings` across SwiftUI files.
public typealias Prefs = Settings

public extension Prefs.PaneIdentifier {
    static let general = Self("general")
    static let actions = Self("actions")
    static let apps = Self("apps")
}

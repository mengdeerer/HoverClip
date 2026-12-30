import KeyboardShortcuts

public extension KeyboardShortcuts.Name {
    static let triggerHoverClip = Self(
        "triggerHoverClip",
        default: .init(.p, modifiers: [.control, .option])
    )
    static let openCommandPalette = Self(
        "openCommandPalette",
        default: .init(.space, modifiers: [.control, .option])
    )
}

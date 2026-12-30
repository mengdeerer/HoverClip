import AppKit
import HoverClipCore

// Install SwiftPM resource bundle lookup shim before any dependency accesses `Bundle.module`
SwiftPMResourceBundleShim.install()

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}

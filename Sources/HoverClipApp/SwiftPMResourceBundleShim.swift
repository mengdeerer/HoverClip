import Foundation
import ObjectiveC.runtime

/// Resolves the SwiftPM CLI `.app` resource bundle lookup discrepancy (P0 distribution fix):
/// SwiftPM-generated `Bundle.module` accessors search `Bundle.main.bundleURL/<Name>.bundle`
/// (the `.app` root), whereas signed macOS `.app` bundles place resource bundles in
/// `Contents/Resources/<Name>.bundle`. When a SwiftPM dependency requests `<AppRoot>/<X>.bundle`
/// and it does not exist at the root, this shim transparently redirects to `Contents/Resources/<X>.bundle`.
enum SwiftPMResourceBundleShim {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true

        guard let origMethod = class_getInstanceMethod(Bundle.self, #selector(Bundle.init(path:))),
              let swizzledMethod = class_getInstanceMethod(Bundle.self, #selector(Bundle.hc_init(path:))) else {
            return
        }
        method_exchangeImplementations(origMethod, swizzledMethod)
    }
}

private extension Bundle {
    @objc func hc_init(path: String) -> Bundle? {
        if path.hasSuffix(".bundle") && !FileManager.default.fileExists(atPath: path) {
            let mainRoot = Bundle.main.bundleURL.path
            if path.hasPrefix(mainRoot + "/"), let resourceRoot = Bundle.main.resourceURL?.path {
                let relative = String(path.dropFirst(mainRoot.count + 1))
                // Only redirect single-level SwiftPM resource bundles directly under app root
                if !relative.contains("/") {
                    let candidate = (resourceRoot as NSString).appendingPathComponent(relative)
                    if FileManager.default.fileExists(atPath: candidate) {
                        return self.hc_init(path: candidate)
                    }
                }
            }
        }
        return self.hc_init(path: path)
    }
}

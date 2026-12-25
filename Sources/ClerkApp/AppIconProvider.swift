import AppKit
import SwiftUI

enum AppIconProvider {
    static func loadNSImage() -> NSImage? {
        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: icnsURL) {
            return image
        }
        if let pngURL = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
           let image = NSImage(contentsOf: pngURL) {
            return image
        }

        let candidateParents: [URL?] = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent(),
        ]
        for parent in candidateParents.compactMap({ $0 }) {
            let resourceBundleURL = parent.appendingPathComponent("Clerk_ClerkApp.bundle")
            if let resourceBundle = Bundle(url: resourceBundleURL),
               let url = resourceBundle.url(forResource: "AppIcon", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                return image
            }
        }
        return nil
    }

    @MainActor
    static var swiftUIImage: Image {
        Image(nsImage: loadNSImage() ?? NSApp.applicationIconImage)
    }

    @MainActor
    static func applyRuntimeIconIfNeeded() {
        guard !Bundle.main.bundlePath.hasSuffix(".app"),
              let image = loadNSImage() else {
            return
        }
        NSApp.applicationIconImage = image
    }
}

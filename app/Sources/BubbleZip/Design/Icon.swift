import AppKit
import SwiftUI

/// Tabler icons (MIT) shipped as SVG in the bundle and drawn as template
/// images, so they take the foreground color like SF Symbols do.
/// Usage: `Icon("filled/home")`, `Icon("outline/chevron-right", size: 14)`.
struct Icon: View {
    let name: String
    var size: CGFloat = 16

    init(_ name: String, size: CGFloat = 16) {
        self.name = name
        self.size = size
    }

    var body: some View {
        Image(nsImage: IconCache.image(name))
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

enum IconCache {
    private static var cache: [String: NSImage] = [:]
    private static let lock = NSLock()

    static var bundle: Bundle {
        // SwiftPM puts resources into BubbleZip_BubbleZip.bundle; the app build
        // script copies that bundle into Contents/Resources.
        if let url = Bundle.main.url(forResource: "BubbleZip_BubbleZip", withExtension: "bundle"),
           let b = Bundle(url: url) { return b }
        return Bundle.module
    }

    static func image(_ name: String) -> NSImage {
        lock.lock(); defer { lock.unlock() }
        if let img = cache[name] { return img }
        let parts = name.split(separator: "/")
        let url = bundle.url(forResource: String(parts.last ?? ""), withExtension: "svg",
                             subdirectory: "Icons/\(parts.first ?? "filled")")
        let img = url.flatMap(NSImage.init(contentsOf:)) ?? NSImage(size: NSSize(width: 24, height: 24))
        img.isTemplate = true
        cache[name] = img
        return img
    }
}

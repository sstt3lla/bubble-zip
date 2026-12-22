import AppKit
import BubbleZipCore

/// A coin's disc with its network as a small disc on the lower right
/// (no badge for a coin on its own chain). Rules: `app/SUPPORT_QR.md`.
enum CoinIcon {
    static func image(_ currency: SupportConfig.Currency, size: CGFloat) -> NSImage? {
        guard let coin = load(currency.symbol.lowercased()) else { return nil }
        let badge = currency.isNative ? nil : SupportConfig.networks[currency.network].flatMap { load($0.icon) }
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let badge else { coin.draw(in: rect); return true }
            // The badge hangs a little past the coin, to the right and down.
            let out = rect.width * 0.05, side = rect.width - out
            coin.draw(in: NSRect(x: rect.minX, y: rect.minY + out, width: side, height: side))
            let d = side * 0.46
            let spot = NSRect(x: rect.maxX - d, y: rect.minY, width: d, height: d)
            // A white ring keeps the two discs apart, whatever their colours.
            NSColor.white.setFill()
            NSBezierPath(ovalIn: spot.insetBy(dx: -rect.width * 0.05, dy: -rect.width * 0.05)).fill()
            badge.draw(in: spot)
            return true
        }
    }

    private static func load(_ name: String) -> NSImage? {
        IconCache.bundle.url(forResource: "coin-\(name)", withExtension: "svg", subdirectory: "Support")
            .flatMap(NSImage.init(contentsOf:))
    }
}

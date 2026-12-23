import AppKit
import SwiftUI
import BubbleZipCore

/// Design tokens from `design/tokens/tokens.json` (DESIGN.md §4). Colors use
/// the native macOS colors where the token is defined as one, so dark mode
/// and "Increase contrast" work for free.
enum Theme {
    // MARK: Spacing (padding/*, gap/*)
    enum Pad {
        static let controlX: CGFloat = 12
        static let controlY: CGFloat = 6
        static let pickerX: CGFloat = 10
        static let tagX: CGFloat = 8
        static let tagY: CGFloat = 2
        static let fieldX: CGFloat = 10
        static let fieldY: CGFloat = 6
        static let segmentX: CGFloat = 14
        static let segmentY: CGFloat = 4
        static let rowX: CGFloat = 12
        static let rowY: CGFloat = 12
        static let rowYTwoLine: CGFloat = 10
        static let contentX: CGFloat = 24
        static let contentTop: CGFloat = 16
        static let contentBottom: CGFloat = 32
        /// Navigation rail: left inset of the glass capsule and of the hidden-state handle.
        static let railInset: CGFloat = 22
        static let railHandleInset: CGFloat = 6
        static let toolbarX: CGFloat = 16
        static let card: CGFloat = 20
        static let banner: CGFloat = 16
        static let sheetX: CGFloat = 24
        static let sheetY: CGFloat = 20
        static let setupX: CGFloat = 56
        static let sectionHeaderX: CGFloat = 4
    }

    enum Gap {
        static let stackXxs: CGFloat = 2
        static let stackXs: CGFloat = 4
        static let stackSm: CGFloat = 6
        static let stackMd: CGFloat = 12
        static let stackLg: CGFloat = 16
        static let section: CGFloat = 20
        static let inlineXs: CGFloat = 4
        static let inlineSm: CGFloat = 6
        static let inlineMd: CGFloat = 8
        static let inlineLg: CGFloat = 10
        static let inlineXl: CGFloat = 12
        /// Between mascot, status text and mode picker (author, 2026-12-16: 16 → 24).
        static let homeHeader: CGFloat = 24
    }

    enum Radius {
        static let checkbox: CGFloat = 4
        static let field: CGFloat = 6
        static let item: CGFloat = 7
        static let iconTile: CGFloat = 8
        static let section: CGFloat = 12
        static let card: CGFloat = 16
        static let sheet: CGFloat = 20
        static let window: CGFloat = 26
    }

    enum Size {
        static let windowWidth: CGFloat = 540
        static let windowHeight: CGFloat = 600
        /// Height macOS gives a window's title bar (the safe area above hidden-title-bar content).
        static let titlebarSafeArea: CGFloat = {
            let content = NSRect(x: 0, y: 0, width: 100, height: 100)
            return NSWindow.frameRect(forContentRect: content, styleMask: [.titled]).height - content.height
        }()
        static let titlebar: CGFloat = 56
        static let mascot: CGFloat = 112
        static let sheetWidth: CGFloat = 440
        static let setupWidth: CGFloat = 620
        static let setupHeight: CGFloat = 560
        static let iconTileSm: CGFloat = 22
        static let iconTileMd: CGFloat = 28
        static let separatorIconInset: CGFloat = 44
        /// Navigation rail (Figma TabBar 85:14232): items 56 × 60, capsule 64 wide.
        static let railItem: CGFloat = 60
        static let railItemWidth: CGFloat = 56
        static let railWidth: CGFloat = 64
        static let railHandleWidth: CGFloat = 14
        /// Hidden rail: one dot per tab inside the glass pill, 4 pt from its sides.
        static let railDot: CGFloat = 6
        static let railDotGap: CGFloat = 6
        static let railHandleHeight: CGFloat = 52
        static let railHotZone: CGFloat = 14
    }

    // MARK: Colors (semantic)
    static let labelPrimary = Color(nsColor: .labelColor)
    static let labelSecondary = Color(nsColor: .secondaryLabelColor)
    static let labelTertiary = Color(nsColor: .tertiaryLabelColor)
    static let fillPrimary = Color(nsColor: .systemFill)
    static let fillSecondary = Color(nsColor: .secondarySystemFill)
    static let fillTertiary = Color(nsColor: .tertiarySystemFill)
    static let fillQuaternary = Color(nsColor: .quaternarySystemFill)
    static let separator = Color(nsColor: .separatorColor)
    static let accent = Color(nsColor: .controlAccentColor)
    static let link = Color(nsColor: .linkColor)

    static let windowBackground = Color(nsColor: NSColor(name: "bz.window") { app in
        app.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? NSColor(srgbRed: 0x1E / 255, green: 0x1E / 255, blue: 0x1E / 255, alpha: 1) : .white
    })
    static let fieldBackground = Color(nsColor: .textBackgroundColor)
    static let selectedSegment = Color(nsColor: NSColor(name: "bz.segment") { app in
        app.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? NSColor(white: 1, alpha: 0.18) : .white
    })
    static let glassBorder = Color(nsColor: NSColor(name: "bz.glassBorder") { app in
        app.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? NSColor(white: 1, alpha: 0.15) : NSColor(white: 1, alpha: 0.6)
    })

    static let green = Color(nsColor: .systemGreen)
    static let blue = Color(nsColor: .systemBlue)
    static let orange = Color(nsColor: .systemOrange)
    static let red = Color(nsColor: .systemRed)
    static let purple = Color(nsColor: .systemPurple)
    static let gray = Color(nsColor: .systemGray)
    static let indigo = Color(nsColor: .systemIndigo)
    static let teal = Color(nsColor: .systemTeal)
    static let yellow = Color(nsColor: .systemYellow)

    static func routeColor(_ r: RouteTarget) -> Color {
        switch r {
        case .proxy: blue
        case .vpn: purple
        case .direct: labelTertiary
        case .block: red
        }
    }

    // MARK: Type (DESIGN.md §4.2)
    enum Font {
        static let largeTitle = SwiftUI.Font.system(size: 26, weight: .bold)
        static let title = SwiftUI.Font.system(size: 22, weight: .bold)
        static let metric = SwiftUI.Font.system(size: 20, weight: .semibold)
        static let title2 = SwiftUI.Font.system(size: 17, weight: .bold)
        static let title3 = SwiftUI.Font.system(size: 15, weight: .semibold)
        static let headline = SwiftUI.Font.system(size: 13, weight: .bold)
        static let body = SwiftUI.Font.system(size: 13)
        static let bodyMedium = SwiftUI.Font.system(size: 13, weight: .medium)
        static let callout = SwiftUI.Font.system(size: 12)
        static let calloutSemibold = SwiftUI.Font.system(size: 12, weight: .semibold)
        static let subheadline = SwiftUI.Font.system(size: 11)
        static let subheadlineSemibold = SwiftUI.Font.system(size: 11, weight: .semibold)
        static let mono = SwiftUI.Font.system(size: 12, design: .monospaced)
    }
}

/// Status palette shared by the mascot, the window glow and the mode picker.
enum MoodPalette: String, CaseIterable, Equatable {
    case mixed, proxy, vpn, paused, error, neutral

    /// Mascot body (paint style `Mascot/*`).
    var base: Color {
        switch self {
        case .mixed: Color(hex: 0x34C759)
        case .proxy: Color(hex: 0x007AFF)
        case .vpn: Color(hex: 0xAF52DE)
        case .paused: Color(hex: 0xFF9500)
        case .error: Color(hex: 0xFF3B30)
        case .neutral: Color(hex: 0xAEAEB2)
        }
    }

    /// Radial highlight at the top left of the body.
    var highlight: Color {
        switch self {
        case .mixed: Color(hex: 0x007AFF)
        case .proxy: Color(hex: 0x5AC8FA)
        case .vpn: Color(hex: 0xFF2D55)
        case .paused: Color(hex: 0xFFCC00)
        case .error: Color(hex: 0xFF8400)
        case .neutral: Color(hex: 0x8E8E93)
        }
    }

    private var baseHex: UInt32 {
        switch self {
        case .mixed: 0x34C759
        case .proxy: 0x007AFF
        case .vpn: 0xAF52DE
        case .paused: 0xFF9500
        case .error: 0xFF3B30
        case .neutral: 0xAEAEB2
        }
    }
    private var highlightHex: UInt32 {
        switch self {
        case .mixed: 0x007AFF
        case .proxy: 0x5AC8FA
        case .vpn: 0xFF2D55
        case .paused: 0xFFCC00
        case .error: 0xFF8400
        case .neutral: 0x8E8E93
        }
    }
    var highlightRGBA: RGBA { RGBA(hex: highlightHex) }
    var glowRGBA: RGBA { self == .neutral ? RGBA(hex: 0x252525, alpha: 0.05) : RGBA(hex: baseHex, alpha: 0.10) }
    var glowAccentRGBA: RGBA { self == .neutral ? RGBA(hex: 0x252525, alpha: 0.03) : RGBA(hex: highlightHex, alpha: 0.07) }

    /// Window glow (paint style `WindowGlow/*`): status color at 10 %.
    var glow: Color {
        switch self {
        case .neutral: Color(hex: 0x252525).opacity(0.05)
        default: base.opacity(0.10)
        }
    }

    /// A second, quieter tone so the mesh has depth instead of a flat band.
    var glowAccent: Color {
        switch self {
        case .neutral: Color(hex: 0x252525).opacity(0.03)
        default: highlight.opacity(0.07)
        }
    }
}

/// A color as plain numbers, so that blending two palettes is arithmetic we
/// control. `Color.mix` resolves lazily at draw time, and on near-transparent
/// colors that produced one or two frames of saturated pink and yellow when the
/// window glow changed.
struct RGBA: Equatable {
    var r, g, b, a: Double

    init(hex: UInt32, alpha: Double = 1) {
        r = Double((hex >> 16) & 0xFF) / 255; g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255; a = alpha
    }

    func mixed(with o: RGBA, by t: Double) -> RGBA {
        let t = min(max(t, 0), 1)
        var c = self
        c.r += (o.r - r) * t; c.g += (o.g - g) * t; c.b += (o.b - b) * t; c.a += (o.a - a) * t
        return c
    }

    func opacity(_ k: Double) -> RGBA { var c = self; c.a *= k; return c }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

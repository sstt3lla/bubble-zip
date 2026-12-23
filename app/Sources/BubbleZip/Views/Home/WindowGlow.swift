import SwiftUI

/// The colored light at the top of the window (paint style `WindowGlow/*`):
/// status color in the middle, a quieter second tone at the sides, fading out
/// by 46 % of the height. Two plain gradients, not a mesh: a mesh drew faint
/// rays and spots. At rest it stands still; on a change the new color spreads
/// from the middle to the sides.
struct WindowGlow: View {
    let mood: MoodPalette
    // The palettes on screen. The view draws these, never the incoming `mood`
    // directly: on the frame where `mood` changes, the state still holds the old
    // pair, so there is no one-frame jump to the new color before the change starts.
    @State private var shownFrom: MoodPalette
    @State private var shownTo: MoodPalette
    @State private var progress: CGFloat = 1

    init(mood: MoodPalette) {
        self.mood = mood
        _shownFrom = State(initialValue: mood)
        _shownTo = State(initialValue: mood)
    }

    var body: some View {
        GlowWave(from: shownFrom, to: shownTo, progress: progress)
            .onChange(of: mood) { _, new in
                shownFrom = progress < 0.5 ? shownFrom : shownTo
                shownTo = new
                progress = 0
                withAnimation(.smooth(duration: 1.4)) { progress = 1 }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct GlowWave: View, Animatable {
    let from: MoodPalette
    let to: MoodPalette
    var progress: CGFloat
    @Environment(\.self) private var environment

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    /// Across: second tone, status color, second tone, in small steps.
    private var across: [Gradient.Stop] {
        let p = Double(min(max(progress, 0), 1))
        // Mixed with the window's own color here, not by transparency: a color at
        // 7–10 % is rounded so coarsely on screen that it shows as stripes.
        let window = Theme.windowBackground.resolve(in: environment)
        let base = SIMD3(Double(window.red), Double(window.green), Double(window.blue))
        return (0...16).map { i in
            let x = Double(i) / 16
            let side = abs(x - 0.5) * 2
            let tone = side * side * (3 - 2 * side)
            let old = from.glowRGBA.mixed(with: from.glowAccentRGBA, by: tone)
            let new = to.glowRGBA.mixed(with: to.glowAccentRGBA, by: tone)
            // The middle starts at once, the sides up to 45 % later.
            let local = min(max((p - side * 0.45) / 0.55, 0), 1)
            let glow = old.mixed(with: new, by: local * local * (3 - 2 * local))
            let solid = base * (1 - glow.a) + SIMD3(glow.r, glow.g, glow.b) * glow.a
            return .init(color: Color(.sRGB, red: solid.x, green: solid.y, blue: solid.z), location: x)
        }
    }

    /// Down: full at the top, nothing at 46 %, with no visible edge.
    private static let down: [Gradient.Stop] = (0...16).map { i in
        let t = Double(i) / 16
        return .init(color: .black.opacity(pow(1 - t * t, 1.5)), location: t * 0.46)
    }

    var body: some View {
        LinearGradient(stops: across, startPoint: .leading, endPoint: .trailing)
            .mask(LinearGradient(stops: Self.down, startPoint: .top, endPoint: .bottom))
    }
}

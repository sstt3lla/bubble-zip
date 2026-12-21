import SwiftUI
import simd

/// The colored light at the top of the window (paint style `WindowGlow/*`),
/// drawn as a mesh so it has depth: status color under the mascot, a quieter
/// second tone at the sides, fading out by about 40 % of the height.
///
/// A change flows like a wave from the mascot outwards: every vertex of the
/// mesh blends to the new colors with a delay that grows with its distance
/// from the mascot, while the light stretches down a little and settles.
///
/// At rest the light is alive too (`GlowDrift`): two soft fields of color
/// travel slowly across the top in a loop. One thins out and leaves at one
/// side while the other swells and comes in from the opposite side, so the
/// light keeps flowing and its strength breathes a little.
struct WindowGlow: View {
    let mood: MoodPalette
    // The palettes on screen. The view draws these, never the incoming `mood`
    // directly: on the frame where `mood` changes, the state still holds the old
    // pair, so there is no one-frame jump to the new color before the change starts.
    @State private var shownFrom: MoodPalette
    @State private var shownTo: MoodPalette
    @State private var progress: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState

    init(mood: MoodPalette) {
        self.mood = mood
        _shownFrom = State(initialValue: mood)
        _shownTo = State(initialValue: mood)
    }

    var body: some View {
        ZStack {
            GlowWave(from: shownFrom, to: shownTo, progress: progress)
            GlowDrift(from: shownFrom, to: shownTo, progress: progress,
                      animating: !reduceMotion && activeState != .inactive)
        }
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

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    static let points: [SIMD2<Float>] = [
        [0, 0], [0.5, 0], [1, 0],
        [0, 0.22], [0.5, 0.26], [1, 0.22],
        [0, 0.42], [0.5, 0.46], [1, 0.42],
        [0, 1], [0.5, 1], [1, 1],
    ]
    /// The mascot, where the wave starts.
    static let origin = SIMD2<Float>(0.5, 0.2)

    static func colors(_ m: MoodPalette) -> [RGBA] {
        let g = m.glowRGBA, a = m.glowAccentRGBA, clear = m.glowRGBA.opacity(0)
        return [a, g, a,
                a.opacity(0.6), g.opacity(0.8), a.opacity(0.6),
                clear, clear, clear,
                clear, clear, clear]
    }

    var body: some View {
        let old = Self.colors(from), new = Self.colors(to)
        let p = Float(min(max(progress, 0), 1))
        let colors: [Color] = Self.points.indices.map { i in
            let d = simd_distance(Self.points[i] * SIMD2(1, 1.6), Self.origin * SIMD2(1, 1.6)) / 1.0
            // Near vertices start at once, the far ones up to 45 % later.
            let local = min(max((p - min(d, 1) * 0.45) / 0.55, 0), 1)
            let eased = local * local * (3 - 2 * local)
            return old[i].mixed(with: new[i], by: Double(eased)).color
        }
        let wave = CGFloat(sin(Double(p) * .pi))
        MeshGradient(width: 3, height: 4, points: Self.points, colors: colors, smoothsColors: true)
            .scaleEffect(x: 1, y: 1 + wave * 0.14, anchor: .top)
    }
}

/// The drifting fields. Each one has a phase from 0 to 1 per loop: it enters
/// beyond the left edge, crosses the window and leaves beyond the right edge,
/// fading in and out along the way (`sin(π·phase)`). The second one runs half a
/// loop behind, so as one leaves the other arrives, and the sum of both swells
/// by about a fifth at the moments they cross.
private struct GlowDrift: View, Animatable {
    let from: MoodPalette
    let to: MoodPalette
    var progress: CGFloat
    let animating: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    /// Seconds for one field to cross the window.
    static let period: Double = 18

    var body: some View {
        let p = Double(min(max(progress, 0), 1))
        let accent = from.glowAccentRGBA.mixed(with: to.glowAccentRGBA, by: p)
        let main = from.glowRGBA.mixed(with: to.glowRGBA, by: p)
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animating)) { timeline in
            Canvas { context, size in
                // Frozen (paused or reduced motion): fields stand at a calm pose.
                let t = animating ? timeline.date.timeIntervalSinceReferenceDate : 0
                let radius = size.width * 0.62
                for (index, color) in [accent, main].enumerated() {
                    let raw = t / Self.period + Double(index) * 0.5 + 0.2
                    let phase = raw - raw.rounded(.down)
                    let envelope = pow(sin(.pi * phase), 1.4)
                    let angle: Double = raw * 2 * Double.pi * 1.5
                    let sway: Double = sin(angle + Double(index) * 2)
                    var layer = context
                    layer.translateBy(x: size.width * (-0.25 + 1.5 * phase), y: size.height * (0.1 + 0.015 * sway))
                    layer.scaleBy(x: 1, y: 0.7)
                    let tint = color.opacity(0.5 * envelope).color
                    layer.fill(
                        Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)),
                        with: .radialGradient(Gradient(colors: [tint, tint.opacity(0)]),
                                              center: .zero, startRadius: 0, endRadius: radius))
                }
            }
        }
        .mask(LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.46)))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

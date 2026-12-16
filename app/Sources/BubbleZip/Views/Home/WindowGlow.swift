import SwiftUI
import simd

/// The colored light at the top of the window (paint style `WindowGlow/*`),
/// drawn as a mesh so it has depth: status color under the mascot, a quieter
/// second tone at the sides, fading out by about 40 % of the height.
///
/// A change flows like a wave from the mascot outwards: every vertex of the
/// mesh blends to the new colors with a delay that grows with its distance
/// from the mascot, while the light stretches down a little and settles.
struct WindowGlow: View {
    let mood: MoodPalette
    @State private var from: MoodPalette?
    @State private var progress: CGFloat = 1

    var body: some View {
        GlowWave(from: from ?? mood, to: mood, progress: progress)
            .onChange(of: mood) { old, _ in
                from = progress < 0.5 ? (from ?? old) : old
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

    static func colors(_ m: MoodPalette) -> [Color] {
        let g = m.glow, a = m.glowAccent, clear = m.glow.opacity(0)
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
            return old[i].mix(with: new[i], by: Double(eased))
        }
        let wave = CGFloat(sin(Double(p) * .pi))
        MeshGradient(width: 3, height: 4, points: Self.points, colors: colors, smoothsColors: true)
            .scaleEffect(x: 1, y: 1 + wave * 0.14, anchor: .top)
    }
}

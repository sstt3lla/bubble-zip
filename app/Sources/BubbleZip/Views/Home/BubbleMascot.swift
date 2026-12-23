import SwiftUI

/// The living bubble on Home (component `BubbleMascot`): a sphere with a
/// radial highlight and one white eye. It animates when its state changes; at
/// rest it is still, except for a small act now and then (`MascotIdle`).
///
/// Each kind of change has its own short act, so the mascot reads as a
/// character: it hops when protection connects, rolls when the mode changes,
/// shakes on an error, sinks and blinks slowly on pause, deflates when off.
/// The new color flows into the body from the highlight (`MascotBody`).
struct BubbleMascot: View {
    let mood: MoodPalette
    var size: CGFloat = Theme.Size.mascot
    /// Where the pointer is, relative to the mascot: each axis from -1 (left,
    /// up) to 1 (right, down), 0 when it is near or away. The eye looks that
    /// way first, the body leans after it. Zero keeps the mascot still.
    var look: CGSize? = nil
    /// Small acts while nothing happens. Off where nobody sees them.
    var lively = false

    @State private var smoother = LookSmoother()
    @State private var idle = true
    @State private var event = MascotEvent(id: 0, kind: .none)
    @State private var fromMood: MoodPalette?
    /// The palette being drawn; it follows `mood` one step late, so the frame in
    /// which `mood` changes never shows the new color at full strength first.
    @State private var shownMood: MoodPalette
    @State private var colorProgress: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var windowActive

    init(mood: MoodPalette, size: CGFloat = Theme.Size.mascot, look: CGSize? = nil, lively: Bool = false) {
        self.mood = mood
        self.size = size
        self.look = look
        self.lively = lively
        _shownMood = State(initialValue: mood)
    }

    var body: some View {
        KeyframeAnimator(initialValue: MascotPose(), trigger: event) { pose in
            ZStack {
                // A ring in the new color that leaves the body and fades.
                Circle()
                    .strokeBorder(mood.base.opacity(0.35 * (1 - pose.ring)), lineWidth: 3)
                    .scaleEffect(1 + pose.ring * 0.55)
                    .opacity(pose.ring > 0 && pose.ring < 1 ? 1 : 0)

                sphere(pose)
                    .scaleEffect(x: pose.sx, y: pose.sy, anchor: .bottom)
                    .rotationEffect(.degrees(pose.rotation))
                    .offset(x: pose.dx, y: pose.dy)
            }
            .frame(width: size, height: size)
        } keyframes: { _ in
            event.keyframes
        }
        .onChange(of: mood) { old, new in
            // A change during a change starts from the color mostly visible.
            fromMood = colorProgress > 0.5 ? shownMood : (fromMood ?? old)
            shownMood = new
            colorProgress = 0
            withAnimation(.smooth(duration: 0.9)) { colorProgress = 1 }
            guard !reduceMotion else { return }
            event = MascotEvent(id: event.id + 1, kind: .between(old, new))
        }
        // A new mood starts the count again, so an act never cuts into its own animation.
        .task(id: Rest(mood: mood, on: lively && windowActive && !reduceMotion)) { await rest() }
        .accessibilityHidden(true)
    }

    private struct Rest: Equatable { let mood: MoodPalette, on: Bool }

    /// Rests, plays one small act, rests again.
    private func rest() async {
        let options = LaunchOptions.current
        let shown = options.sandbox ? options.mascotIdle.flatMap(MascotIdle.named) : nil
        guard lively, !reduceMotion, windowActive || shown != nil else { return }
        var rng = SystemRandomNumberGenerator()
        var last: MascotEvent.Kind?
        var pause = MascotIdle.firstRest
        while true {
            try? await Task.sleep(for: .seconds(shown == nil ? .random(in: pause) : 3))
            guard !Task.isCancelled else { return }
            let act = shown ?? MascotIdle.next(mood, after: last, using: &rng)
            event = MascotEvent(id: event.id + 1, kind: act)
            (last, pause) = (act, MascotIdle.rest)
        }
    }

    /// The sphere with its look-at-the-pointer lean. The lean is smoothed every
    /// frame (an exponential approach, ≈ 0.09 s) instead of restarting a spring on
    /// every pointer event, which felt like a stepper motor. The timeline runs
    /// only while the pointer is tracked and until the lean has settled.
    private func sphere(_ pose: MascotPose) -> some View {
        TimelineView(.animation(paused: idle)) { timeline in
            let l = smoother.step(toward: reduceMotion ? .zero : (look ?? .zero), at: timeline.date)
            sphereBody(pose, look: l)
                .onChange(of: timeline.date) { _, _ in
                    if look == nil, smoother.settled { idle = true }
                }
        }
        .onChange(of: look != nil) { _, tracking in if tracking { idle = false } }
    }

    private func sphereBody(_ pose: MascotPose, look: CGSize) -> some View {
        // Everything that follows the pointer is moved with `.offset`, a render-time
        // transform. `.position` and `.frame` are layout, and layout snaps to whole
        // device pixels: the slow lean then moved in 0.5 pt steps, which read as a
        // stepper motor however smooth the numbers were.
        ZStack(alignment: .topLeading) {
            MascotBody(from: fromMood ?? mood, to: shownMood, progress: colorProgress, size: size)
                .clipShape(Circle())
                .offset(x: look.width * size * 0.03, y: look.height * size * 0.03)

            // Eye: r = 13 of 56, centered at (36, 36) of 112. It moves further
            // than the body, so the mascot seems to turn its head.
            // Closing, it gets smaller and only slightly oval, never a slit.
            let open = min(max((pose.eyeScaleY - 0.1) / 0.9, 0), 1)
            let eyeW = size * 0.232 * pose.eyeScale * (0.5 + 0.5 * open)
            let eyeH = size * 0.232 * pose.eyeScale * (0.38 + 0.62 * open)
            let ex = size * 0.3214 + pose.eyeDX + look.width * size * 0.11
            let ey = size * 0.3214 + pose.eyeDY + look.height * size * 0.11
            // A Canvas draws at exact fractional coordinates with antialiasing.
            Canvas { ctx, _ in
                ctx.fill(Path(ellipseIn: CGRect(x: ex - eyeW / 2, y: ey - eyeH / 2, width: eyeW, height: eyeH)), with: .color(.white))
            }
            .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .rotation3DEffect(.degrees(Double(look.width) * 9), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
        .rotation3DEffect(.degrees(Double(-look.height) * 9), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
        // Outside the tilt: a shadow drawn inside the tilted layer is cut off at
        // its edges and shows as a pale strip.
        .shadow(color: .black.opacity(0.22), radius: 30, y: 24)
    }
}

/// Smooths the pointer lean between frames. Not observed: the timeline reads it.
final class LookSmoother {
    private(set) var current = CGSize.zero
    private var last: Date?

    var settled: Bool { abs(current.width) < 0.002 && abs(current.height) < 0.002 }

    func step(toward target: CGSize, at now: Date) -> CGSize {
        defer { last = now }
        guard let last else { return current }
        let dt = min(max(now.timeIntervalSince(last), 0), 0.1)
        let k = CGFloat(1 - exp(-dt / 0.09))
        current.width += (target.width - current.width) * k
        current.height += (target.height - current.height) * k
        if target == .zero, settled { current = .zero }
        return current
    }
}

/// The sphere's colors. One circle whose radial fill sweeps from the new
/// color (at the highlight) to the old one (at the far rim) as `progress`
/// grows; at 1 it is the plain new color. A single shape leaves no fringe of
/// the old color on the edge, which two stacked circles did.
private struct MascotBody: View, Animatable {
    let from: MoodPalette
    let to: MoodPalette
    var progress: CGFloat
    let size: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    /// Figma: highlight centered at (0.36, 0.27), radius 0.74 of the size, fading at 78 %.
    static let highlightCenter = UnitPoint(x: 0.36, y: 0.27)

    var body: some View {
        let p = min(max(progress, 0), 1)
        let eased = 1 - pow(1 - p, 2)
        let soft: CGFloat = 0.24
        // The front runs from before the highlight to past the far rim.
        let front = eased * (1 + soft * 2) - soft
        let a = min(max(front, 0), 1)
        let b = min(max(front + soft, 0), 1)
        let fill: AnyShapeStyle = p >= 1
            ? AnyShapeStyle(to.base)
            : AnyShapeStyle(RadialGradient(
                stops: [.init(color: to.base, location: 0), .init(color: to.base, location: a),
                        .init(color: from.base, location: b), .init(color: from.base, location: 1)],
                center: Self.highlightCenter, startRadius: 0, endRadius: size * 0.77))
        let highlight = from.highlightRGBA.mixed(with: to.highlightRGBA, by: p >= 1 ? 1 : Double(eased)).color
        ZStack {
            Circle().fill(fill)
            Circle().fill(RadialGradient(
                stops: [.init(color: highlight, location: 0), .init(color: highlight.opacity(0), location: 0.78)],
                center: Self.highlightCenter, startRadius: 0, endRadius: size * 0.739))
        }
    }
}

struct MascotPose {
    var sx: CGFloat = 1
    var sy: CGFloat = 1
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var rotation: Double = 0
    var eyeDX: CGFloat = 0
    var eyeDY: CGFloat = 0
    var eyeScaleY: CGFloat = 1
    var eyeScale: CGFloat = 1
    var ring: CGFloat = 0
}

struct MascotEvent: Equatable {
    enum Kind: Equatable {
        case none, connect, modeSwitch, error, pause, off
        // At rest; a glance goes to the right (1) or to the left (-1) first.
        case blink, doubleBlink, glance(CGFloat), breath, hop, doze

        static func between(_ old: MoodPalette, _ new: MoodPalette) -> Kind {
            let active: Set<MoodPalette> = [.split, .proxy, .vpn]
            switch new {
            case .error: return .error
            case .paused: return .pause
            case .neutral: return .off
            default: return active.contains(old) ? .modeSwitch : .connect
            }
        }
    }

    let id: Int
    let kind: Kind

    // Every property has one track; each track picks its keyframes by the
    // kind of change (KeyframesBuilder cannot branch between whole track sets).
    @KeyframesBuilder<MascotPose>
    var keyframes: some Keyframes<MascotPose> {
        KeyframeTrack(\.sy) {
            switch kind {
            case .connect:
                SpringKeyframe(0.84, duration: 0.14, spring: .snappy)
                SpringKeyframe(1.1, duration: 0.2, spring: .snappy)
                SpringKeyframe(0.93, duration: 0.18, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            case .modeSwitch:
                SpringKeyframe(0.95, duration: 0.18, spring: .snappy)
                SpringKeyframe(1.03, duration: 0.22, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            case .error:
                SpringKeyframe(1.04, duration: 0.12, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            case .pause:
                SpringKeyframe(0.92, duration: 0.35, spring: .smooth)
                LinearKeyframe(0.92, duration: 0.25)
                SpringKeyframe(1, duration: 0.7, spring: .bouncy)
            case .off:
                SpringKeyframe(0.86, duration: 0.3, spring: .smooth)
                SpringKeyframe(1, duration: 0.7, spring: .bouncy)
            case .breath:
                CubicKeyframe(1.035, duration: 1.2)
                CubicKeyframe(1, duration: 1.5)
            case .doze:
                CubicKeyframe(0.97, duration: 0.9)
                LinearKeyframe(0.97, duration: 0.5)
                CubicKeyframe(1, duration: 0.9)
            case .hop:
                SpringKeyframe(0.94, duration: 0.18, spring: .smooth)
                SpringKeyframe(1.03, duration: 0.18, spring: .snappy)
                SpringKeyframe(0.97, duration: 0.16, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            default:
                LinearKeyframe(1, duration: 0.01)
            }
        }
        KeyframeTrack(\.sx) {
            switch kind {
            case .connect:
                SpringKeyframe(1.12, duration: 0.14, spring: .snappy)
                SpringKeyframe(0.93, duration: 0.2, spring: .snappy)
                SpringKeyframe(1.05, duration: 0.18, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            case .modeSwitch:
                SpringKeyframe(1.06, duration: 0.18, spring: .snappy)
                SpringKeyframe(0.97, duration: 0.22, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            case .pause:
                SpringKeyframe(1.05, duration: 0.35, spring: .smooth)
                LinearKeyframe(1.05, duration: 0.25)
                SpringKeyframe(1, duration: 0.7, spring: .bouncy)
            case .off:
                SpringKeyframe(0.9, duration: 0.3, spring: .smooth)
                SpringKeyframe(1, duration: 0.7, spring: .bouncy)
            case .breath:
                CubicKeyframe(1.015, duration: 1.2)
                CubicKeyframe(1, duration: 1.5)
            case .doze:
                CubicKeyframe(1.02, duration: 0.9)
                LinearKeyframe(1.02, duration: 0.5)
                CubicKeyframe(1, duration: 0.9)
            case .hop:
                SpringKeyframe(1.04, duration: 0.18, spring: .smooth)
                SpringKeyframe(0.98, duration: 0.18, spring: .snappy)
                SpringKeyframe(1.02, duration: 0.16, spring: .snappy)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            default:
                LinearKeyframe(1, duration: 0.01)
            }
        }
        KeyframeTrack(\.dy) {
            switch kind {
            case .connect:
                LinearKeyframe(0, duration: 0.14)
                SpringKeyframe(-18, duration: 0.22, spring: .snappy)
                SpringKeyframe(0, duration: 0.22, spring: .snappy)
            case .pause:
                SpringKeyframe(7, duration: 0.35, spring: .smooth)
                LinearKeyframe(7, duration: 0.25)
                SpringKeyframe(0, duration: 0.7, spring: .smooth)
            case .hop:
                LinearKeyframe(0, duration: 0.18)
                SpringKeyframe(-7, duration: 0.18, spring: .snappy)
                SpringKeyframe(0, duration: 0.18, spring: .snappy)
            default:
                LinearKeyframe(0, duration: 0.01)
            }
        }
        KeyframeTrack(\.dx) {
            switch kind {
            case .error:
                CubicKeyframe(-9, duration: 0.07)
                CubicKeyframe(9, duration: 0.09)
                CubicKeyframe(-7, duration: 0.09)
                CubicKeyframe(6, duration: 0.09)
                CubicKeyframe(-3, duration: 0.08)
                SpringKeyframe(0, duration: 0.3, spring: .smooth)
            default:
                LinearKeyframe(0, duration: 0.01)
            }
        }
        KeyframeTrack(\.rotation) {
            switch kind {
            case .modeSwitch:
                SpringKeyframe(-9, duration: 0.18, spring: .snappy)
                SpringKeyframe(6, duration: 0.22, spring: .snappy)
                SpringKeyframe(0, duration: 0.6, spring: .bouncy)
            case .glance(let side):
                LinearKeyframe(0, duration: 0.1)
                CubicKeyframe(2.5 * side, duration: 0.45)
                LinearKeyframe(2.5 * side, duration: 0.7)
                CubicKeyframe(-1.5 * side, duration: 0.6)
                LinearKeyframe(-1.5 * side, duration: 0.5)
                CubicKeyframe(0, duration: 0.5)
            default:
                LinearKeyframe(0, duration: 0.01)
            }
        }
        KeyframeTrack(\.eyeDX) {
            switch kind {
            case .modeSwitch:
                SpringKeyframe(-5, duration: 0.18, spring: .snappy)
                SpringKeyframe(6, duration: 0.3, spring: .snappy)
                SpringKeyframe(0, duration: 0.5, spring: .smooth)
            case .glance(let side):
                // The eye goes first, the body follows.
                CubicKeyframe(11 * side, duration: 0.3)
                LinearKeyframe(11 * side, duration: 0.9)
                CubicKeyframe(-7 * side, duration: 0.45)
                LinearKeyframe(-7 * side, duration: 0.65)
                CubicKeyframe(0, duration: 0.4)
            default:
                LinearKeyframe(0, duration: 0.01)
            }
        }
        KeyframeTrack(\.eyeDY) {
            switch kind {
            case .connect:
                LinearKeyframe(0, duration: 0.2)
                SpringKeyframe(-4, duration: 0.25, spring: .smooth)
                SpringKeyframe(0, duration: 0.6, spring: .smooth)
            case .off:
                SpringKeyframe(3, duration: 0.3, spring: .smooth)
                SpringKeyframe(0, duration: 0.6, spring: .smooth)
            case .breath:
                CubicKeyframe(-2, duration: 1.2)
                CubicKeyframe(0, duration: 1.5)
            case .doze:
                CubicKeyframe(3, duration: 0.9)
                LinearKeyframe(3, duration: 0.5)
                CubicKeyframe(0, duration: 0.9)
            default:
                LinearKeyframe(0, duration: 0.01)
            }
        }
        KeyframeTrack(\.eyeScaleY) {
            switch kind {
            case .connect:
                CubicKeyframe(0.12, duration: 0.1)
                CubicKeyframe(1, duration: 0.14)
            case .pause:
                CubicKeyframe(0.12, duration: 0.3)
                LinearKeyframe(0.12, duration: 0.35)
                CubicKeyframe(1, duration: 0.3)
            case .off:
                CubicKeyframe(0.15, duration: 0.25)
                LinearKeyframe(0.15, duration: 0.2)
                CubicKeyframe(1, duration: 0.35)
            case .blink, .hop:
                CubicKeyframe(0.1, duration: 0.09)
                CubicKeyframe(1, duration: 0.15)
            case .doubleBlink:
                CubicKeyframe(0.1, duration: 0.09)
                CubicKeyframe(1, duration: 0.13)
                LinearKeyframe(1, duration: 0.12)
                CubicKeyframe(0.1, duration: 0.09)
                CubicKeyframe(1, duration: 0.16)
            case .glance:
                // People blink when they move their eyes; so does the mascot, between the sides.
                LinearKeyframe(1, duration: 1.25)
                CubicKeyframe(0.1, duration: 0.1)
                CubicKeyframe(1, duration: 0.15)
            case .doze:
                CubicKeyframe(0.12, duration: 0.8)
                LinearKeyframe(0.12, duration: 0.6)
                CubicKeyframe(1, duration: 0.6)
            default:
                LinearKeyframe(1, duration: 0.01)
            }
        }
        KeyframeTrack(\.eyeScale) {
            switch kind {
            case .error:
                SpringKeyframe(1.3, duration: 0.15, spring: .snappy)
                LinearKeyframe(1.3, duration: 0.35)
                SpringKeyframe(1, duration: 0.4, spring: .smooth)
            default:
                LinearKeyframe(1, duration: 0.01)
            }
        }
        KeyframeTrack(\.ring) {
            switch kind {
            case .connect:
                LinearKeyframe(0, duration: 0.3)
                CubicKeyframe(1, duration: 0.8)
            case .modeSwitch:
                LinearKeyframe(0, duration: 0.1)
                CubicKeyframe(1, duration: 0.75)
            default:
                LinearKeyframe(0, duration: 0.01)
            }
        }
    }
}

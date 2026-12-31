import BubbleZipCore
import SwiftUI

/// The QR code on the Support card, drawn module by module. When the code
/// changes it flows like ink for one second: new modules run out of their dark
/// neighbours, the ones that leave soak into theirs, and everything both codes
/// share does not move at all. Style rules: `app/SUPPORT_QR.md`.
struct SupportQRView: View {
    /// Every code of one currency has the same grid size.
    let grid: [[Bool]]
    var label = L("QR code of the payment address")
    @State private var from: [[Bool]] = []
    @State private var start: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let duration = 1.0
    static let ink = Color(red: 0.07, green: 0.07, blue: 0.09)

    var body: some View {
        TimelineView(.animation(paused: start == nil)) { timeline in
            let t = start.map { min(1, max(0, timeline.date.timeIntervalSince($0) / Self.duration)) } ?? 1
            Canvas { context, size in draw(&context, side: size.width, t: t) }
        }
        .onChange(of: grid) { old, _ in
            // Another currency can have another grid: then there is nothing to flow from.
            guard !reduceMotion, old.count == grid.count else { start = nil; return }
            from = old
            start = .now
        }
        .task(id: start) {
            guard start != nil else { return }
            try? await Task.sleep(for: .seconds(Self.duration))
            if !Task.isCancelled { start = nil }
        }
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    private func draw(_ context: inout GraphicsContext, side: CGFloat, t: Double) {
        let n = grid.count, m = side / CGFloat(n)
        let morphing = t < 1 && from.count == n
        func square(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat) -> Path {
            let s = m * 0.92 * scale
            return Path(roundedRect: CGRect(x: (x + 0.5) * m - s / 2, y: (y + 0.5) * m - s / 2, width: s, height: s),
                        cornerRadius: s * 0.41)
        }
        func skipped(_ x: Int, _ y: Int) -> Bool { SupportQR.isCorner(x, y, n) || SupportQR.isUnderLogo(x, y, n) }
        func dark(_ g: [[Bool]], _ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < n && y < n && g[y][x] && !skipped(x, y)
        }
        // Spelled out in small typed steps: older compilers give up on one long expression.
        func around(_ x: Int, _ y: Int) -> [(Int, Int)] {
            let cells: [(Int, Int)] = [(x - 1, y), (x, y - 1), (x + 1, y), (x, y + 1)]
            return cells
        }
        func neighbour(_ g: [[Bool]], _ x: Int, _ y: Int) -> (Int, Int)? {
            around(x, y).first { cell in dark(g, cell.0, cell.1) }
        }
        func changes(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, y >= 0, x < n, y < n else { return false }
            return from[y][x] != grid[y][x]
        }

        var still = Path(), flowing = Path()
        for y in 0..<n {
            for x in 0..<n where !skipped(x, y) {
                let new = grid[y][x]
                guard morphing else {
                    if new { still.addPath(square(CGFloat(x), CGFloat(y), 1)) }
                    continue
                }
                let old = from[y][x]
                if new && old {
                    still.addPath(square(CGFloat(x), CGFloat(y), 1))
                    // Next to a change it also feeds the ink, so drops join it.
                    let nearChange: Bool = around(x, y).contains { cell in changes(cell.0, cell.1) }
                    if nearChange { flowing.addPath(square(CGFloat(x), CGFloat(y), 1)) }
                    continue
                }
                guard new || old else { continue }
                // The wave starts in the middle and reaches the edges a bit later.
                let middle: Double = Double(n) / 2
                let distance: Double = hypot(Double(x) - middle, Double(y) - middle)
                let far: Double = min(1, distance / (Double(n) * 0.7))
                let local: Double = min(1, max(0, (t - far * 0.35) / 0.65))
                let e = CGFloat(local * local * (3 - 2 * local))
                let other = neighbour(new ? from : grid, x, y) ?? (x, y)
                let away: CGFloat = new ? 1 - e : e
                let scale: CGFloat = new ? e : 1 - e
                if scale > 0.02 {
                    let atX: CGFloat = CGFloat(x) + CGFloat(other.0 - x) * away
                    let atY: CGFloat = CGFloat(y) + CGFloat(other.1 - y) * away
                    flowing.addPath(square(atX, atY, scale))
                }
            }
        }

        if morphing {
            // Blur, then a hard alpha edge: close drops melt into one another.
            context.drawLayer { layer in
                layer.addFilter(.alphaThreshold(min: 0.5, color: Self.ink))
                layer.addFilter(.blur(radius: m * 0.55 * sin(.pi * t)))
                layer.drawLayer { $0.fill(flowing, with: .color(.black)) }
            }
        }
        context.fill(still, with: .color(Self.ink))

        for (cx, cy) in SupportQR.corners(n) {
            func box(_ inset: CGFloat, _ span: CGFloat, _ radius: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: (CGFloat(cx) + inset) * m, y: (CGFloat(cy) + inset) * m, width: span * m, height: span * m),
                     cornerRadius: radius * m)
            }
            var ring = box(0, 7, 2.2)
            ring.addPath(box(1, 5, 1.4))
            context.fill(ring, with: .color(Self.ink), style: FillStyle(eoFill: true))
            context.fill(box(2, 3, 0.9), with: .color(Self.ink))
        }
    }
}

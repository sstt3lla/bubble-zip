// Renders the final app icon (PLAN.md: squircle, #61B8FF → #544DEB, white
// bubble glyph) into an .iconset. Usage: swift make-icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    // macOS icon grid: the shape is 824/1024 of the canvas, centered.
    let inset = s * 100 / 1024
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.25).cgColor)
    NSColor.white.setFill(); path.fill()
    ctx.restoreGState()
    path.addClip()
    let g = NSGradient(starting: NSColor(srgbRed: 0x61/255, green: 0xB8/255, blue: 0xFF/255, alpha: 1),
                       ending: NSColor(srgbRed: 0x54/255, green: 0x4D/255, blue: 0xEB/255, alpha: 1))!
    g.draw(in: rect, angle: -45)
    // White bubble with the eye cut out (shows the gradient), like the mascot.
    let d = rect.width * 0.5
    let bubble = CGRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
    NSColor.white.setFill()
    NSBezierPath(ovalIn: bubble).fill()
    let e = d * 0.232
    let eye = CGRect(x: bubble.minX + d * 0.3214 - e / 2, y: bubble.maxY - d * 0.3214 - e / 2, width: e, height: e)
    NSColor(srgbRed: 0x58/255, green: 0x7E/255, blue: 0xF4/255, alpha: 1).setFill()
    NSBezierPath(ovalIn: eye).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try render(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}

// The Windows icon: the drawing of scripts/app/make-icon.swift, filling the canvas as Windows icons do.
// Usage (on a Mac): swift windows/scripts/make-icon.swift windows/src/BubbleZip.App/Assets
import AppKit

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let rect = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 0.03, dy: s * 0.03)
    NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225).addClip()
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
    NSGradient(starting: color(0x61, 0xB8, 0xFF), ending: color(0x54, 0x4D, 0xEB))!.draw(in: rect, angle: -45)
    let d = rect.width * (px < 40 ? 0.6 : 0.5)
    let bubble = CGRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
    NSColor.white.setFill()
    NSBezierPath(ovalIn: bubble).fill()
    let e = d * (px < 40 ? 0.3 : 0.232)
    color(0x58, 0x7E, 0xF4).setFill()
    NSBezierPath(ovalIn: CGRect(x: bubble.minX + d * 0.3214 - e / 2, y: bubble.maxY - d * 0.3214 - e / 2, width: e, height: e)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
let pictures = sizes.map(render)
var ico = le(UInt16(0)) + le(UInt16(1)) + le(UInt16(sizes.count))
var at = 6 + 16 * sizes.count
for (size, png) in zip(sizes, pictures) {
    ico += Data([UInt8(size % 256), UInt8(size % 256), 0, 0]) + le(UInt16(1)) + le(UInt16(32)) + le(UInt32(png.count)) + le(UInt32(at))
    at += png.count
}
for png in pictures { ico += png }
try! ico.write(to: folder.appendingPathComponent("BubbleZip.ico"))
try! pictures.last!.write(to: folder.appendingPathComponent("Logo.png"))

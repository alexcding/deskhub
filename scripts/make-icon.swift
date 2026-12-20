// Draws DeskHub's app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
// The menu bar icon's monitor (screen, stand, two bars), in white on a blue squircle laid out
// on macOS's icon grid: an 824 pt body on a 1024 pt canvas, with a soft shadow.
import AppKit

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let pixels = Int(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = size / 1024
    ctx.scaleBy(x: s, y: s)
    // Flipped, so the glyph's coordinates read top-down as the menu bar icon's do.
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)

    // Body: a continuous-corner rounded square with a soft shadow below.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185).cgPath
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 28, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(bodyPath)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let colors = [NSColor(srgbRed: 0.36, green: 0.66, blue: 1.0, alpha: 1).cgColor,
                  NSColor(srgbRed: 0.10, green: 0.36, blue: 0.86, alpha: 1).cgColor] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    // A faint sheen over the top half.
    let sheen = [NSColor.white.withAlphaComponent(0.18).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray
    let sheenGradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: sheen, locations: [0, 1])!
    ctx.drawLinearGradient(sheenGradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()

    // The glyph, from the menu bar icon's 24-unit grid, centred on the body.
    let unit: CGFloat = 26
    let origin = CGPoint(x: 512 - 12 * unit, y: 512 - 12 * unit)
    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: origin.x + x * unit, y: origin.y + y * unit, width: w * unit, height: h * unit)
    }
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * unit, y: origin.y + y * unit) }
    let white = NSColor.white.cgColor
    ctx.setStrokeColor(white)
    ctx.setLineWidth(1.4 * unit)
    ctx.setLineCap(.round)
    ctx.addPath(CGPath(roundedRect: r(2.5, 3.5, 19, 13), cornerWidth: 2.3 * unit, cornerHeight: 2.3 * unit, transform: nil))
    ctx.strokePath()
    ctx.move(to: p(12, 16.5)); ctx.addLine(to: p(12, 19.7))
    ctx.move(to: p(8, 20.5)); ctx.addLine(to: p(16, 20.5))
    ctx.strokePath()
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    ctx.addPath(CGPath(roundedRect: r(6.2, 6.4, 7.5, 2.9), cornerWidth: 1.45 * unit, cornerHeight: 1.45 * unit, transform: nil))
    ctx.fillPath()
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.55).cgColor)
    ctx.addPath(CGPath(roundedRect: r(6.2, 10.6, 11.6, 2.9), cornerWidth: 1.45 * unit, cornerHeight: 1.45 * unit, transform: nil))
    ctx.fillPath()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        let png = drawIcon(size: CGFloat(points * scale)).representation(using: .png, properties: [:])!
        try png.write(to: iconset.appendingPathComponent(name))
    }
}
let output = root.appendingPathComponent("Resources/AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
print(iconutil.terminationStatus == 0 ? "wrote \(output.path)" : "iconutil failed")

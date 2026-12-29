import AppKit
import Foundation

// Renders a crisp Retina AppIcon.iconset so `iconutil -c icns` produces AppIcon.icns
// without committing binary icon blobs to git.

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data? {
    let s = CGFloat(pixelSize)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = ctx

    let pad = s * 0.095
    let rect = NSRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = rect.width * 0.23
    let squircle = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    let topColor = NSColor(srgbRed: 0.17, green: 0.50, blue: 0.98, alpha: 1.0)
    let bottomColor = NSColor(srgbRed: 0.07, green: 0.31, blue: 0.78, alpha: 1.0)
    NSGradient(starting: topColor, ending: bottomColor)?.draw(in: squircle, angle: -65)

    NSColor.white.withAlphaComponent(0.24).setStroke()
    squircle.lineWidth = max(1.0, s * 0.014)
    squircle.stroke()

    // Gateway 1 -> 3 glyph
    NSColor.white.setStroke()
    NSColor.white.setFill()

    let w = rect.width
    let h = rect.height
    let ox = rect.minX
    let oy = rect.minY

    let inStem = NSBezierPath()
    inStem.lineWidth = w * 0.068
    inStem.lineCapStyle = .round
    inStem.move(to: NSPoint(x: ox + w * 0.19, y: oy + h * 0.50))
    inStem.line(to: NSPoint(x: ox + w * 0.43, y: oy + h * 0.50))
    inStem.stroke()

    for ry in [CGFloat(0.24), CGFloat(0.50), CGFloat(0.76)] {
        let branch = NSBezierPath()
        branch.lineWidth = w * 0.056
        branch.lineCapStyle = .round
        branch.move(to: NSPoint(x: ox + w * 0.48, y: oy + h * 0.50))
        branch.curve(
            to: NSPoint(x: ox + w * 0.77, y: oy + h * ry),
            controlPoint1: NSPoint(x: ox + w * 0.62, y: oy + h * 0.50),
            controlPoint2: NSPoint(x: ox + w * 0.63, y: oy + h * ry)
        )
        branch.stroke()

        let r = w * 0.076
        let dot = NSBezierPath(ovalIn: NSRect(x: ox + w * 0.77 - r, y: oy + h * ry - r, width: r * 2, height: r * 2))
        dot.fill()
    }

    let hs = w * 0.22
    let hub = NSBezierPath(
        roundedRect: NSRect(x: ox + w * 0.45 - hs / 2, y: oy + h * 0.50 - hs / 2, width: hs, height: hs),
        xRadius: w * 0.06,
        yRadius: w * 0.06
    )
    hub.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    if let png = renderIcon(pixelSize: px) {
        let url = URL(fileURLWithPath: outDir).appendingPathComponent(filename)
        try png.write(to: url)
    }
}

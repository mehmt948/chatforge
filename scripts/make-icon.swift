// Renders Resources/AppIcon.icns. Run: swift scripts/make-icon.swift
import AppKit

let size: CGFloat = 1024

func bubble(_ rect: CGRect, tailLeft: Bool, color: NSColor, in ctx: CGContext) {
    let r = rect.height * 0.32
    let path = CGMutablePath()
    path.addRoundedRect(in: rect, cornerWidth: r, cornerHeight: r)
    // Tail
    let tw = rect.height * 0.28
    let x = tailLeft ? rect.minX + r * 1.4 : rect.maxX - r * 1.4
    let dir: CGFloat = tailLeft ? -1 : 1
    path.move(to: CGPoint(x: x - tw / 2, y: rect.minY + r * 0.5))
    path.addLine(to: CGPoint(x: x + dir * tw * 0.55, y: rect.minY - tw * 0.75))
    path.addLine(to: CGPoint(x: x + tw / 2, y: rect.minY + r * 0.5))
    path.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(path)
    ctx.setFillColor(color.cgColor)
    ctx.fillPath()
    ctx.restoreGState()
}

func dots(in rect: CGRect, color: NSColor, ctx: CGContext) {
    let d = rect.height * 0.16
    let gap = d * 0.9
    let total = 3 * d + 2 * gap
    var x = rect.midX - total / 2
    ctx.setFillColor(color.cgColor)
    for _ in 0..<3 {
        ctx.fillEllipse(in: CGRect(x: x, y: rect.midY - d / 2, width: d, height: d))
        x += d + gap
    }
}

func render() -> NSImage {
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()
    let ctx = NSGraphicsContext.current!.cgContext

    // macOS icon grid: 824pt body, ~185pt corner radius.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bg = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: NSColor.black.withAlphaComponent(0.4).cgColor)
    ctx.addPath(bg); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(bg); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        NSColor(red: 0.16, green: 0.12, blue: 0.36, alpha: 1).cgColor,
        NSColor(red: 0.07, green: 0.06, blue: 0.16, alpha: 1).cgColor,
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Fork branches.
    let orange = NSColor(red: 0.95, green: 0.55, blue: 0.30, alpha: 1)
    let teal = NSColor(red: 0.30, green: 0.80, blue: 0.75, alpha: 1)
    ctx.setLineWidth(34)
    ctx.setLineCap(.round)
    let root = CGPoint(x: 512, y: 560)
    for (end, color) in [(CGPoint(x: 330, y: 360), orange), (CGPoint(x: 694, y: 360), teal)] {
        ctx.setStrokeColor(color.cgColor)
        ctx.move(to: root)
        ctx.addCurve(to: end, control1: CGPoint(x: 512, y: 470), control2: CGPoint(x: end.x, y: 470))
        ctx.strokePath()
    }

    // Original conversation on top, two forks below.
    let main = CGRect(x: 292, y: 580, width: 440, height: 220)
    bubble(main, tailLeft: true, color: .white, in: ctx)
    dots(in: main, color: NSColor(red: 0.16, green: 0.12, blue: 0.36, alpha: 1), ctx: ctx)
    let left = CGRect(x: 175, y: 200, width: 310, height: 160)
    let right = CGRect(x: 539, y: 200, width: 310, height: 160)
    bubble(left, tailLeft: true, color: orange, in: ctx)
    bubble(right, tailLeft: false, color: teal, in: ctx)
    dots(in: left, color: .white, ctx: ctx)
    dots(in: right, color: .white, ctx: ctx)
    ctx.restoreGState()
    img.unlockFocus()
    return img
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)
let master = render()
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        master.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
let out = URL(fileURLWithPath: "Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
try! master.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }!
    .write(to: URL(fileURLWithPath: "Resources/AppIcon.png"))
print("Wrote \(out.path)")

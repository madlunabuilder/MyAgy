import AppKit
import Foundation

func hexColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func makeFourPointStar(cx: CGFloat, cy: CGFloat, radius: CGFloat, kFactor: CGFloat = 0.16) -> NSBezierPath {
    let k = radius * kFactor
    let top = NSPoint(x: cx, y: cy + radius)
    let right = NSPoint(x: cx + radius, y: cy)
    let bottom = NSPoint(x: cx, y: cy - radius)
    let left = NSPoint(x: cx - radius, y: cy)

    let path = NSBezierPath()
    path.move(to: top)
    let cpTR = NSPoint(x: cx + k, y: cy + k)
    path.curve(to: right, controlPoint1: cpTR, controlPoint2: cpTR)
    let cpBR = NSPoint(x: cx + k, y: cy - k)
    path.curve(to: bottom, controlPoint1: cpBR, controlPoint2: cpBR)
    let cpBL = NSPoint(x: cx - k, y: cy - k)
    path.curve(to: left, controlPoint1: cpBL, controlPoint2: cpBL)
    let cpTL = NSPoint(x: cx - k, y: cy + k)
    path.curve(to: top, controlPoint1: cpTL, controlPoint2: cpTL)
    path.close()
    return path
}

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: make-icon <output-png-path>\n", stderr)
    exit(1)
}
let outPath = CommandLine.arguments[1]

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: 1024,
    pixelsHigh: 1024,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed to create bitmap image rep\n", stderr)
    exit(1)
}

guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
    fputs("Failed to create graphics context\n", stderr)
    exit(1)
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = ctx

// Clear transparent canvas
NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: 1024, height: 1024).fill()

// Background squircle plate with drop shadow
let plateRect = NSRect(x: 100, y: 100, width: 824, height: 824)
let platePath = NSBezierPath(roundedRect: plateRect, xRadius: 185, yRadius: 185)

NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowBlurRadius = 28
shadow.shadowColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35)
shadow.set()
hexColor(0x1F1E1D).setFill()
platePath.fill()
NSGraphicsContext.restoreGraphicsState()

if let bgGrad = NSGradient(starting: hexColor(0x2B2A27), ending: hexColor(0x171615)) {
    bgGrad.draw(in: platePath, angle: -90)
}

// 2px subtle white inner border
let borderPath = NSBezierPath(
    roundedRect: plateRect.insetBy(dx: 1, dy: 1),
    xRadius: 184,
    yRadius: 184
)
borderPath.lineWidth = 2
NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08).setStroke()
borderPath.stroke()

// Main 4-point star
let mainStar = makeFourPointStar(cx: 512, cy: 560, radius: 250, kFactor: 0.16)
if let starGrad = NSGradient(colors: [hexColor(0xF0A27F), hexColor(0xD97757), hexColor(0xB85F43)]) {
    starGrad.draw(in: mainStar, angle: -90)
}

// Secondary small star
let smallStar = makeFourPointStar(cx: 735, cy: 770, radius: 72, kFactor: 0.16)
hexColor(0xF4F3EE, alpha: 0.9).setFill()
smallStar.fill()

// Terminal prompt ">_"
let promptFont = NSFont(name: "Menlo-Bold", size: 120) ?? NSFont.monospacedSystemFont(ofSize: 120, weight: .bold)
let promptAttrs: [NSAttributedString.Key: Any] = [
    .font: promptFont,
    .foregroundColor: hexColor(0xF4F3EE, alpha: 0.92),
]
(">_" as NSString).draw(at: NSPoint(x: 205, y: 180), withAttributes: promptAttrs)

NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}

do {
    try pngData.write(to: URL(fileURLWithPath: outPath))
} catch {
    fputs("Failed to write PNG: \(error)\n", stderr)
    exit(1)
}

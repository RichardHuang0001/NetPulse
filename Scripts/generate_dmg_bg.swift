#!/usr/bin/env swift
import Cocoa

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/dmg-bg.png"
let w = 560
let h = 360

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: w,
    pixelsHigh: h,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else { fatalError("Failed to allocate image rep") }

rep.size = NSSize(width: w, height: h)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
guard let ctx = NSGraphicsContext.current?.cgContext else { fatalError("No cgContext") }

// Clean light neutral macOS Installer surface so dark NetPulse squircle pops in Finder window
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
if let bg = CGGradient(
    colorsSpace: cs,
    colors: [
        NSColor(srgbRed: 0.965, green: 0.969, blue: 0.980, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.925, green: 0.933, blue: 0.955, alpha: 1.0).cgColor
    ] as CFArray,
    locations: [0.0, 1.0]
) {
    ctx.drawLinearGradient(bg, start: CGPoint(x: 280, y: CGFloat(h)), end: CGPoint(x: 280, y: 0), options: [])
}

// Centered subtle drag arrow pointing left -> right between (150, 185) and (410, 185)
// Note: CGContext y=0 is bottom, Finder y=175 from top => CG y = 360 - 175 = 185
let cy: CGFloat = 185.0
ctx.setStrokeColor(NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 0.72).cgColor)
ctx.setLineWidth(3.0)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

ctx.move(to: CGPoint(x: 244, y: cy))
ctx.addLine(to: CGPoint(x: 314, y: cy))
ctx.move(to: CGPoint(x: 300, y: cy + 11))
ctx.addLine(to: CGPoint(x: 316, y: cy))
ctx.addLine(to: CGPoint(x: 300, y: cy - 11))
ctx.strokePath()

// Clean instruction caption near bottom
let caption = "将 NetPulse 拖入右侧「应用程序」文件夹即可安装" as NSString
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
    .foregroundColor: NSColor(srgbRed: 0.38, green: 0.41, blue: 0.48, alpha: 1.0)
]
let size = caption.size(withAttributes: attrs)
caption.draw(at: NSPoint(x: (CGFloat(w) - size.width) / 2.0, y: 34.0), withAttributes: attrs)

NSGraphicsContext.restoreGraphicsState()

if let data = rep.representation(using: .png, properties: [:]) {
    try data.write(to: URL(fileURLWithPath: outPath))
}

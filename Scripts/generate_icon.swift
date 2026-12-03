#!/usr/bin/env swift
import Cocoa

// Generates AppIcon.iconset PNGs matching macOS Big Sur / Sequoia squircle proportions
// and NetPulse's opposing dual-rail visual identity.

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset"
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func renderIcon(size: Int, outPath: String) throws {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { fatalError("Cannot allocate bitmap") }

    rep.size = NSSize(width: s, height: s)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else { fatalError("No cgContext") }

    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

    // Standard macOS icon canvas margin (~9.76% per side on 1024x1024 => 824x824 inner tile)
    let pad = s * (100.0 / 1024.0)
    let tileRect = CGRect(x: pad, y: pad, width: s - 2 * pad, height: s - 2 * pad)
    let cornerRadius = tileRect.width * 0.2237

    let squircle = CGPath(
        roundedRect: tileRect,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )

    // Outer ambient drop shadow (macOS standard soft elevation)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.032, color: NSColor(white: 0, alpha: 0.42).cgColor)
    ctx.addPath(squircle)
    ctx.setFillColor(NSColor(srgbRed: 0.055, green: 0.062, blue: 0.095, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip inside squircle for crisp gradient, ambient glow, and rails
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    // Deep charcoal surface gradient
    if let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(srgbRed: 0.095, green: 0.105, blue: 0.155, alpha: 1.0).cgColor,
            NSColor(srgbRed: 0.043, green: 0.047, blue: 0.072, alpha: 1.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: s * 0.5, y: tileRect.maxY),
            end: CGPoint(x: s * 0.5, y: tileRect.minY),
            options: []
        )
    }

    // Subtle radial glow behind left (indigo) and right (emerald) rails
    let center = CGPoint(x: tileRect.midX, y: tileRect.midY)
    if let indigoGlow = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 0.34).cgColor,
            NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawRadialGradient(
            indigoGlow,
            startCenter: CGPoint(x: center.x - tileRect.width * 0.16, y: center.y - tileRect.height * 0.08),
            startRadius: 0,
            endCenter: CGPoint(x: center.x - tileRect.width * 0.16, y: center.y - tileRect.height * 0.08),
            endRadius: tileRect.width * 0.55,
            options: []
        )
    }
    if let greenGlow = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 0.30).cgColor,
            NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawRadialGradient(
            greenGlow,
            startCenter: CGPoint(x: center.x + tileRect.width * 0.16, y: center.y + tileRect.height * 0.08),
            startRadius: 0,
            endCenter: CGPoint(x: center.x + tileRect.width * 0.16, y: center.y + tileRect.height * 0.08),
            endRadius: tileRect.width * 0.55,
            options: []
        )
    }

    // Opposing Dual Rails (signature NetPulse mark)
    let railW = tileRect.width * 0.155
    let railH = tileRect.height * 0.62
    let gap = tileRect.width * 0.105
    let totalW = railW * 2 + gap
    let startX = tileRect.midX - totalW / 2.0
    let railY = tileRect.midY - railH / 2.0
    let railRadius = railW / 2.0

    // Left Rail (Upload): track + bottom->up vibrant indigo fill
    let upRect = CGRect(x: startX, y: railY, width: railW, height: railH)
    let upPath = CGPath(roundedRect: upRect, cornerWidth: railRadius, cornerHeight: railRadius, transform: nil)
    ctx.addPath(upPath)
    ctx.setFillColor(NSColor(srgbRed: 0.510, green: 0.561, blue: 1.000, alpha: 0.20).cgColor)
    ctx.fillPath()

    let upFillH = railH * 0.62
    let upFillRect = CGRect(x: startX, y: railY, width: railW, height: upFillH)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: upFillRect, cornerWidth: railRadius, cornerHeight: railRadius, transform: nil))
    ctx.clip()
    if let upGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 1.0).cgColor,
            NSColor(srgbRed: 0.580, green: 0.625, blue: 1.000, alpha: 1.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            upGrad,
            start: CGPoint(x: upFillRect.midX, y: upFillRect.minY),
            end: CGPoint(x: upFillRect.midX, y: upFillRect.maxY),
            options: []
        )
    }
    ctx.restoreGState()

    // Right Rail (Download): track + top->down vibrant emerald-mint fill
    let dnX = startX + railW + gap
    let dnRect = CGRect(x: dnX, y: railY, width: railW, height: railH)
    let dnPath = CGPath(roundedRect: dnRect, cornerWidth: railRadius, cornerHeight: railRadius, transform: nil)
    ctx.addPath(dnPath)
    ctx.setFillColor(NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 0.20).cgColor)
    ctx.fillPath()

    let dnFillH = railH * 0.78
    let dnFillRect = CGRect(x: dnX, y: railY + (railH - dnFillH), width: railW, height: dnFillH)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: dnFillRect, cornerWidth: railRadius, cornerHeight: railRadius, transform: nil))
    ctx.clip()
    if let dnGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            NSColor(srgbRed: 0.260, green: 0.900, blue: 0.675, alpha: 1.0).cgColor,
            NSColor(srgbRed: 0.095, green: 0.650, blue: 0.460, alpha: 1.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            dnGrad,
            start: CGPoint(x: dnFillRect.midX, y: dnFillRect.maxY),
            end: CGPoint(x: dnFillRect.midX, y: dnFillRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Inner specular border along squircle rim
    ctx.addPath(squircle)
    ctx.setStrokeColor(NSColor(white: 1.0, alpha: 0.14).cgColor)
    ctx.setLineWidth(max(1.0, s * (2.0 / 1024.0)))
    ctx.strokePath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("PNG encoding failed")
    }
    try pngData.write(to: URL(fileURLWithPath: outPath))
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
    try renderIcon(size: px, outPath: "\(outDir)/\(filename)")
}
print("Generated iconset at \(outDir)")

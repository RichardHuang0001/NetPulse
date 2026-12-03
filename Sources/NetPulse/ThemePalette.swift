import Cocoa

/// Linear-inspired dynamic surface & color tokens adapting automatically to macOS Light / Dark appearance.
enum NPTheme {
    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        }
    }

    /// Subtle translucent backdrop tint layered over NSVisualEffectView (.popover) for airy readability.
    static let backdropTint = dynamic(
        dark: NSColor(srgbRed: 0.04, green: 0.043, blue: 0.055, alpha: 0.72),
        light: NSColor(srgbRed: 0.96, green: 0.965, blue: 0.976, alpha: 0.72)
    )

    static let surface1 = dynamic(
        dark: NSColor(srgbRed: 0.075, green: 0.078, blue: 0.094, alpha: 0.84),
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.86)
    )

    static let surface2 = dynamic(
        dark: NSColor(srgbRed: 0.11, green: 0.115, blue: 0.138, alpha: 0.88),
        light: NSColor(srgbRed: 0.935, green: 0.942, blue: 0.96, alpha: 0.90)
    )

    static let surface3 = dynamic(
        dark: NSColor(srgbRed: 0.145, green: 0.152, blue: 0.18, alpha: 0.94),
        light: NSColor(srgbRed: 0.895, green: 0.905, blue: 0.93, alpha: 0.95)
    )

    static let hairline = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.08),
        light: NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.08)
    )

    static let hairlineStrong = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.14),
        light: NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.14)
    )

    static let ink = dynamic(
        dark: NSColor(srgbRed: 0.969, green: 0.973, blue: 0.973, alpha: 1.0),
        light: NSColor(srgbRed: 0.067, green: 0.071, blue: 0.086, alpha: 1.0)
    )

    static let inkMuted = dynamic(
        dark: NSColor(srgbRed: 0.816, green: 0.839, blue: 0.878, alpha: 1.0),
        light: NSColor(srgbRed: 0.247, green: 0.267, blue: 0.318, alpha: 1.0)
    )

    static let inkSubtle = dynamic(
        dark: NSColor(srgbRed: 0.541, green: 0.561, blue: 0.596, alpha: 1.0),
        light: NSColor(srgbRed: 0.408, green: 0.439, blue: 0.494, alpha: 1.0)
    )

    static let inkTertiary = dynamic(
        dark: NSColor(srgbRed: 0.384, green: 0.400, blue: 0.427, alpha: 1.0),
        light: NSColor(srgbRed: 0.561, green: 0.588, blue: 0.639, alpha: 1.0)
    )

    static let accent = NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 1.0) // #5E6AD2

    static let accentSoft = dynamic(
        dark: NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 0.18),
        light: NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 0.12)
    )

    static let liveGreen = dynamic(
        dark: NSColor(srgbRed: 0.153, green: 0.651, blue: 0.267, alpha: 1.0),
        light: NSColor(srgbRed: 0.122, green: 0.541, blue: 0.220, alpha: 1.0)
    )

    static let liveGreenSoft = dynamic(
        dark: NSColor(srgbRed: 0.153, green: 0.651, blue: 0.267, alpha: 0.16),
        light: NSColor(srgbRed: 0.122, green: 0.541, blue: 0.220, alpha: 0.12)
    )

    static let downColor = dynamic(
        dark: NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 1.0),
        light: NSColor(srgbRed: 0.071, green: 0.580, blue: 0.408, alpha: 1.0)
    )

    static let upColor = dynamic(
        dark: NSColor(srgbRed: 0.510, green: 0.561, blue: 1.000, alpha: 1.0),
        light: NSColor(srgbRed: 0.369, green: 0.416, blue: 0.824, alpha: 1.0)
    )

    static let trackBackground = dynamic(
        dark: NSColor(white: 1.0, alpha: 0.06),
        light: NSColor(srgbRed: 0.06, green: 0.09, blue: 0.16, alpha: 0.06)
    )

    static func cardView(cornerRadius: CGFloat = 11.0, lifted: Bool = false) -> ThemeLayerView {
        ThemeLayerView(cornerRadius: cornerRadius, lifted: lifted)
    }

    static func symbolImage(_ name: String, pointSize: CGFloat = 12, weight: NSFont.Weight = .medium) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
    }
}

/// Layer-backed container whose CGColor background/border automatically re-resolve when system appearance switches.
final class ThemeLayerView: NSView {
    private let radius: CGFloat
    private let lifted: Bool

    init(cornerRadius: CGFloat = 11.0, lifted: Bool = false) {
        self.radius = cornerRadius
        self.lifted = lifted
        super.init(frame: .zero)
        wantsLayer = true
        applyAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = radius
            layer?.backgroundColor = (lifted ? NPTheme.surface2 : NPTheme.surface1).cgColor
            layer?.borderColor = NPTheme.hairline.cgColor
            layer?.borderWidth = 1.0
        }
    }
}

/// Caches NSWorkspace app icons on main thread to keep table/list updates lightweight.
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private var cache: [String: NSImage] = [:]
    private lazy var proxyIcon: NSImage = {
        NPTheme.symbolImage("network.badge.shield.half.filled", pointSize: 13, weight: .medium)
            ?? NSImage(size: NSSize(width: 16, height: 16))
    }()
    private lazy var daemonIcon: NSImage = {
        NPTheme.symbolImage("gearshape.2", pointSize: 12, weight: .medium)
            ?? NSImage(size: NSSize(width: 16, height: 16))
    }()

    func icon(bundlePath: String?, isProxy: Bool) -> NSImage {
        if let path = bundlePath, !path.isEmpty {
            if let cached = cache[path] { return cached }
            let img = NSWorkspace.shared.icon(forFile: path)
            img.size = NSSize(width: 16, height: 16)
            cache[path] = img
            return img
        }
        return isProxy ? proxyIcon : daemonIcon
    }
}

struct TrafficChartBar: Equatable {
    let id: String
    let label: String
    let axisLabel: String?
    let bytesIn: UInt64
    let bytesOut: UInt64
    let isHighlighted: Bool

    var totalBytes: UInt64 { bytesIn + bytesOut }
}

/// Stacked bar chart for both Today (24h hourly) and Cycle (daily history), with O(1) hover indexing.
final class TrafficBarChartView: NSView {
    private var bars: [TrafficChartBar] = []
    private var hoveredIndex: Int? = nil
    private var trackingArea: NSTrackingArea?

    var onHoverChanged: ((TrafficChartBar?) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func update(bars: [TrafficChartBar]) {
        guard self.bars != bars else { return }
        self.bars = bars
        if let idx = hoveredIndex, idx >= bars.count {
            hoveredIndex = nil
            onHoverChanged?(nil)
        }
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        guard !bars.isEmpty, bounds.width > 0 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let slotWidth = bounds.width / CGFloat(bars.count)
        if pt.y >= 0 && pt.y <= bounds.height && pt.x >= 0 && pt.x <= bounds.width && slotWidth > 0 {
            let idx = min(max(Int(pt.x / slotWidth), 0), bars.count - 1)
            if idx != hoveredIndex {
                hoveredIndex = idx
                onHoverChanged?(bars[idx])
                needsDisplay = true
            }
        } else if hoveredIndex != nil {
            hoveredIndex = nil
            onHoverChanged?(nil)
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            onHoverChanged?(nil)
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !bars.isEmpty, bounds.width > 0 else { return }

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let count = bars.count
            let slotWidth = bounds.width / CGFloat(count)
            let barWidth = max(5.0, min(16.0, slotWidth * 0.56))
            let bottomLabelHeight: CGFloat = 14.0
            let topPad: CGFloat = 4.0
            let maxBarHeight = max(8.0, bounds.height - bottomLabelHeight - topPad)
            let baselineY = bottomLabelHeight
            let maxBytes = max(bars.map(\.totalBytes).max() ?? 1, 1024 * 64)

            for (idx, bar) in bars.enumerated() {
                let x = CGFloat(idx) * slotWidth + (slotWidth - barWidth) / 2.0
                let isHovered = (hoveredIndex == idx)

                // Subtle track
                let trackRect = NSRect(x: x, y: baselineY, width: barWidth, height: maxBarHeight)
                let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: 2.5, yRadius: 2.5)
                NPTheme.trackBackground.withAlphaComponent(isHovered ? 0.14 : 0.05).setFill()
                trackPath.fill()

                if bar.totalBytes > 0 {
                    // Use sqrt scaling slightly blended or pure linear? Pure proportional keeps honest scale, min 4pt keeps visibility.
                    let totalH = max(4.0, (CGFloat(bar.totalBytes) / CGFloat(maxBytes)) * maxBarHeight)
                    let downH = (CGFloat(bar.bytesIn) / CGFloat(bar.totalBytes)) * totalH
                    let upH = totalH - downH

                    let barRect = NSRect(x: x, y: baselineY, width: barWidth, height: totalH)
                    let barPath = NSBezierPath(roundedRect: barRect, xRadius: 2.5, yRadius: 2.5)

                    NSGraphicsContext.saveGraphicsState()
                    barPath.addClip()

                    NPTheme.downColor.withAlphaComponent(isHovered ? 1.0 : 0.88).setFill()
                    NSRect(x: x, y: baselineY, width: barWidth, height: downH).fill()

                    NPTheme.upColor.withAlphaComponent(isHovered ? 1.0 : 0.88).setFill()
                    NSRect(x: x, y: baselineY + downH, width: barWidth, height: upH).fill()

                    NSGraphicsContext.restoreGraphicsState()

                    if isHovered {
                        NPTheme.ink.withAlphaComponent(0.55).setStroke()
                        barPath.lineWidth = 1.0
                        barPath.stroke()
                    }
                } else {
                    let dotRect = NSRect(x: x, y: baselineY, width: barWidth, height: 2.0)
                    let dotPath = NSBezierPath(roundedRect: dotRect, xRadius: 1.0, yRadius: 1.0)
                    NPTheme.inkTertiary.withAlphaComponent(isHovered ? 0.65 : 0.30).setFill()
                    dotPath.fill()
                }

                if bar.isHighlighted {
                    let dotW: CGFloat = 3.5
                    let dotRect = NSRect(x: x + (barWidth - dotW) / 2.0, y: baselineY - 4.0, width: dotW, height: dotW)
                    NPTheme.liveGreen.setFill()
                    NSBezierPath(ovalIn: dotRect).fill()
                }

                if let axisText = bar.axisLabel {
                    let font = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: bar.isHighlighted ? .semibold : .regular)
                    let color = bar.isHighlighted ? NPTheme.liveGreen : NPTheme.inkTertiary
                    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                    let size = (axisText as NSString).size(withAttributes: attrs)
                    let strX = CGFloat(idx) * slotWidth + (slotWidth - size.width) / 2.0
                    (axisText as NSString).draw(at: NSPoint(x: strX, y: 0), withAttributes: attrs)
                }
            }
        }
    }
}

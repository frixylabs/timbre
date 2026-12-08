import AppKit

/// Timbre's menu bar glyph: headphones with a sound wave beside each cup, over a
/// soft blurred waveform, distinct from macOS's own headphones icon. Drawn as a
/// template image so it adapts to light and dark menu bars; dimmed when disconnected.
enum MenuBarGlyph {
    static func image(dimmed: Bool) -> NSImage {
        let image = NSImage(size: glyphSize, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            if dimmed { ctx.setAlpha(0.45) }
            drawGlyph(in: ctx, haze: true)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Timbre"
        return image
    }
}


/// Timbre's menu bar glyph in a 24×18 pt box (top-left origin): headphones with a
/// sound wave beside each cup; `haze` adds a soft, blurred waveform behind them.
private let glyphSize = NSSize(width: 24, height: 18)
private func drawGlyph(in ctx: CGContext, haze: Bool) {
    let cx: CGFloat = 12
    if haze {
        // Waveform bars, wider than the headphones, softly blurred and light.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 1000, height: 0), blur: 1.3, color: NSColor.black.withAlphaComponent(0.32).cgColor)
        let heights: [CGFloat] = [4, 8, 12, 7, 14, 9, 14, 7, 12, 8, 4]
        for (i, h) in heights.enumerated() {
            let x = cx + CGFloat(i - heights.count / 2) * 2.0
            ctx.addPath(CGPath(roundedRect: CGRect(x: x - 0.6 - 1000, y: 9 - h / 2, width: 1.2, height: h), cornerWidth: 0.6, cornerHeight: 0.6, transform: nil))
        }
        ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.setStrokeColor(NSColor.black.cgColor)
    ctx.setLineCap(.round)
    // Headband.
    ctx.setLineWidth(1.8)
    ctx.addArc(center: CGPoint(x: cx, y: 9.4), radius: 5.6, startAngle: .pi, endAngle: 0, clockwise: false)
    ctx.strokePath()
    for side in [-1.0, 1.0] as [CGFloat] {
        let x = cx + side * 5.6
        // Cup.
        ctx.addPath(CGPath(roundedRect: CGRect(x: x - 1.9, y: 8.6, width: 3.8, height: 6.6), cornerWidth: 1.8, cornerHeight: 1.8, transform: nil))
        ctx.fillPath()
        // Sound wave beside the cup.
        ctx.setLineWidth(1.3)
        let a: CGFloat = side < 0 ? .pi : 0
        ctx.addArc(center: CGPoint(x: x, y: 11.9), radius: 4.2, startAngle: a - 0.5, endAngle: a + 0.5, clockwise: false)
        ctx.strokePath()
    }
}

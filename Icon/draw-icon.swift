// Draws the icon's layers (headphones.png, waves.png) for Icon/AppIcon.icon/Assets,
// plus a flat preview. Run: swiftc -O draw-icon.swift -o draw && ./draw
import AppKit

let size: CGFloat = 1024
func render(_ name: String, _ draw: (CGContext) -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.translateBy(x: 0, y: size); ctx.scaleBy(x: 1, y: -1)   // top-left origin
    if name != "preview-flat.png" {
        // Keep the artwork inside the icon's safe area.
        ctx.translateBy(x: 512, y: 512); ctx.scaleBy(x: 1.0, y: 1.0); ctx.translateBy(x: -512, y: -515)
    }
    draw(ctx)
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name))
}
func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
func pill(_ ctx: CGContext, _ r: CGRect, _ fill: CGColor) {
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: r.width / 2, cornerHeight: r.width / 2, transform: nil))
    ctx.setFillColor(fill); ctx.fillPath()
}
func gradientPill(_ ctx: CGContext, _ r: CGRect, _ top: CGColor, _ bottom: CGColor) {
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: r.width / 2, cornerHeight: r.width / 2, transform: nil)); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
    ctx.restoreGState()
}

let espresso = color(0x3A3029), espressoLight = color(0x5C4D40), sand = color(0xDCCAAB), sandDeep = color(0xBFA684)
let bandCenter = CGPoint(x: 512, y: 520), bandR: CGFloat = 232
/// Cup centres sit just inside the lower ends of the band.
let cupCenters = [CGPoint(x: 338, y: 660), CGPoint(x: 686, y: 660)]
let cupTilt: CGFloat = 14

func tilted(_ ctx: CGContext, _ center: CGPoint, _ degrees: CGFloat, _ body: () -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y); ctx.rotate(by: degrees * .pi / 180); ctx.translateBy(x: -center.x, y: -center.y)
    body()
    ctx.restoreGState()
}
func rounded(_ ctx: CGContext, _ r: CGRect, radius: CGFloat, top: CGColor, bottom: CGColor) {
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
    ctx.restoreGState()
}

render("headphones.png") { ctx in
    ctx.setLineCap(.round)
    // Horseshoe headband reaching down the sides, with a padded underside along the top.
    ctx.addArc(center: bandCenter, radius: bandR, startAngle: .pi * 0.86, endAngle: .pi * 0.14, clockwise: false)
    ctx.setStrokeColor(espresso); ctx.setLineWidth(54); ctx.strokePath()
    ctx.addArc(center: bandCenter, radius: bandR - 25, startAngle: .pi * 1.2, endAngle: .pi * 1.8, clockwise: false)
    ctx.setStrokeColor(sand); ctx.setLineWidth(22); ctx.strokePath()
    for (index, center) in cupCenters.enumerated() {
        let side: CGFloat = index == 0 ? -1 : 1
        // Lean the tops outward, like cups hanging from the band.
        tilted(ctx, center, -side * cupTilt) {
            let shell = CGRect(x: center.x - 66, y: center.y - 118, width: 132, height: 236)
            rounded(ctx, shell, radius: 54, top: espressoLight, bottom: espresso)
            // Ear cushion: the inner half of the cup, in soft sand.
            let cushion = CGRect(x: side < 0 ? shell.midX + 4 : shell.minX - 30, y: shell.minY + 10,
                                 width: 92, height: shell.height - 20)
            rounded(ctx, cushion, radius: 42, top: sand, bottom: sandDeep)
            // Seam between shell and cushion, and a soft highlight on the shell.
            let seamX = side < 0 ? cushion.minX : cushion.maxX
            ctx.move(to: CGPoint(x: seamX, y: cushion.minY + 30)); ctx.addLine(to: CGPoint(x: seamX, y: cushion.maxY - 30))
            ctx.setStrokeColor(color(0x2A221C, 0.35)); ctx.setLineWidth(6); ctx.strokePath()
            let shine = CGRect(x: (side < 0 ? shell.minX + 18 : shell.maxX - 40), y: shell.minY + 30, width: 22, height: 80)
            ctx.addPath(CGPath(roundedRect: shine, cornerWidth: 11, cornerHeight: 11, transform: nil))
            ctx.setFillColor(color(0xFFFFFF, 0.14)); ctx.fillPath()
        }
    }
}

render("waves.png") { ctx in
    ctx.setLineCap(.round)
    for (index, center) in cupCenters.enumerated() {
        let a: CGFloat = index == 0 ? .pi : 0
        for (i, r) in [CGFloat(168), 218].enumerated() {
            ctx.addArc(center: center, radius: r, startAngle: a - 0.38, endAngle: a + 0.38, clockwise: false)
            ctx.setStrokeColor(color(0x7E6040, i == 0 ? 1 : 0.7)); ctx.setLineWidth(24); ctx.strokePath()
        }
    }
}

render("preview-flat.png") { ctx in
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0xFBF7F0), color(0xE8DCC7)] as CFArray, locations: [0, 1])!
    ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 1024, height: 1024), cornerWidth: 230, cornerHeight: 230, transform: nil)); ctx.clip()
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 0), end: CGPoint(x: 512, y: 1024), options: [])
    for f in ["waves.png", "headphones.png"] {
        let img = NSImage(contentsOfFile: f)!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        ctx.saveGState(); ctx.translateBy(x: 0, y: size); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size)); ctx.restoreGState()
    }
}

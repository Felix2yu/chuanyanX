import AppKit
import CoreGraphics
import Darwin
import ImageIO

// Renders four candidate app icons for 传言, in four different visual languages, on the same
// 1024 grid and body geometry as the shipping icon, so they can be compared side by side and
// at 16pt.
//
//   swiftc -O tools/icon-candidates.swift -o /tmp/icon-candidates
//   /tmp/icon-candidates /tmp/icons
//
// Output: /tmp/icons/<style>/icon_<px>.png. Nothing here touches Resources/ — the chosen
// style gets folded into tools/render-icon.swift once it has been picked.

let CANVAS: CGFloat = 1024

func makeContext(_ px: Int) -> CGContext {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    return CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                     space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Body plate: 896pt square, 210pt corners — the geometry the shipping mark already uses.
func bodyPath(_ s: CGFloat, inset: CGFloat = 64, radius: CGFloat = 210) -> CGPath {
    let side = CANVAS - 2 * inset
    return CGPath(roundedRect: CGRect(x: inset * s, y: inset * s, width: side * s, height: side * s),
                  cornerWidth: radius * s, cornerHeight: radius * s, transform: nil)
}

/// y-down coordinates, like the SVG source.
func P(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (CANVAS - y) * s) }

func fillPlate(_ ctx: CGContext, _ s: CGFloat, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let path = bodyPath(s)
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                       colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

/// A hint of its own edge, so a near-white plate does not dissolve into a white desktop.
func edgeHint(_ ctx: CGContext, _ s: CGFloat, _ color: CGColor) {
    ctx.setStrokeColor(color); ctx.setLineWidth(4 * s)
    ctx.addPath(bodyPath(s, inset: 66, radius: 208)); ctx.strokePath()
}

func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ s: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x * s, y: (CANVAS - y - h) * s, width: w * s, height: h * s),
           cornerWidth: r * s, cornerHeight: r * s, transform: nil)
}

/// Concentric arcs about a centre, drawn as polylines so the sweep is exact.
func arcPath(centerX: CGFloat, centerY: CGFloat, radius: CGFloat, sweepDegrees: CGFloat,
             _ s: CGFloat) -> CGPath {
    let sweep = Double(sweepDegrees) * Double.pi / 180
    let p = CGMutablePath()
    for i in 0...120 {
        let t = -sweep + 2 * sweep * Double(i) / 120
        let pt = P(centerX + radius * CGFloat(cos(t)), centerY + radius * CGFloat(sin(t)), s)
        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
    }
    return p
}

// MARK: - 1. 来信 (envelope with a fresh-message badge)

func drawLetter(_ ctx: CGContext, _ s: CGFloat) {
    fillPlate(ctx, s, [rgb(0x0A3B33), rgb(0x12664F)], from: P(110, 40, s), to: P(910, 1010, s))
    // Light from the upper left, so the envelope has something to sit against.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                          colors: [rgb(0x7FE3C4, 0.28), rgb(0x7FE3C4, 0.0)] as CFArray, locations: [0, 1])!
    ctx.saveGState(); ctx.addPath(bodyPath(s)); ctx.clip()
    ctx.drawRadialGradient(glow, startCenter: P(380, 300, s), startRadius: 0,
                           endCenter: P(380, 300, s), endRadius: 640 * s, options: [])
    ctx.restoreGState()

    let x: CGFloat = 258, y: CGFloat = 348, w: CGFloat = 500, h: CGFloat = 344, r: CGFloat = 34
    ctx.setFillColor(rgb(0xFAFCFA))
    ctx.addPath(roundedRect(x, y, w, h, r, s)); ctx.fillPath()
    // Flap: the fold line, drawn in the plate colour so the white body still reads as one piece.
    ctx.setStrokeColor(rgb(0x12664F)); ctx.setLineWidth(26 * s); ctx.setLineJoin(.round)
    let flap = CGMutablePath()
    flap.move(to: P(x + 16, y + 30, s))
    flap.addLine(to: P(x + w / 2, y + h * 0.62, s))
    flap.addLine(to: P(x + w - 16, y + 30, s))
    ctx.addPath(flap); ctx.strokePath()
    // A new message waiting, sitting on the corner the way an app badge does.
    let bx = x + w - 30, by = y + 22, br: CGFloat = 72
    let badge = CGRect(x: (bx - br) * s, y: (CANVAS - by - br) * s,
                       width: 2 * br * s, height: 2 * br * s)
    ctx.setFillColor(rgb(0x0A3B33))
    ctx.fillEllipse(in: badge.insetBy(dx: -20 * s, dy: -20 * s))
    ctx.setFillColor(rgb(0xFF5A45))
    ctx.fillEllipse(in: badge)
}

// MARK: - 2. 传话 (speaker, listener, and the words between)

func drawRelay(_ ctx: CGContext, _ s: CGFloat) {
    fillPlate(ctx, s, [rgb(0xFAF6EC), rgb(0xE9E1D0)], from: P(100, 40, s), to: P(940, 1010, s))
    edgeHint(ctx, s, rgb(0x000000, 0.07))

    let speakerX: CGFloat = 296, speakerY: CGFloat = 512, speakerR: CGFloat = 92
    let listenerX: CGFloat = 748, listenerY: CGFloat = 512, listenerR: CGFloat = 74

    // Three arcs carrying the words across the gap, fading as they travel.
    ctx.setLineCap(.round)
    for (radius, alpha) in [(CGFloat(196), CGFloat(1.0)), (268, 0.72), (340, 0.46)] {
        ctx.setStrokeColor(rgb(0x4A3BB0, alpha)); ctx.setLineWidth(46 * s)
        ctx.addPath(arcPath(centerX: speakerX, centerY: speakerY, radius: radius,
                            sweepDegrees: 34, s))
        ctx.strokePath()
    }
    // The two ends of the exchange.
    ctx.setFillColor(rgb(0x2A2069))
    ctx.fillEllipse(in: CGRect(x: (speakerX - speakerR) * s, y: (CANVAS - speakerY - speakerR) * s,
                               width: 2 * speakerR * s, height: 2 * speakerR * s))
    ctx.setFillColor(rgb(0x6C5BE4))
    ctx.fillEllipse(in: CGRect(x: (listenerX - listenerR) * s, y: (CANVAS - listenerY - listenerR) * s,
                               width: 2 * listenerR * s, height: 2 * listenerR * s))
}

// MARK: - 3. 层叠 (a stack of messages kept)

func drawStack(_ ctx: CGContext, _ s: CGFloat) {
    fillPlate(ctx, s, [rgb(0x0D0F14), rgb(0x1B1F29)], from: P(120, 60, s), to: P(900, 1010, s))
    // Two translucent plates crossing on the diagonal: a purely abstract mark, no pictogram.
    // Screen blending makes the overlap read as light rather than as mud.
    let side: CGFloat = 372, r: CGFloat = 92
    ctx.saveGState()
    ctx.setBlendMode(.screen)
    ctx.setFillColor(rgb(0x5B4BE0, 0.95))
    ctx.addPath(roundedRect(232, 264, side, side, r, s)); ctx.fillPath()
    ctx.setFillColor(rgb(0x23C8B4, 0.80))
    ctx.addPath(roundedRect(420, 396, side, side, r, s)); ctx.fillPath()
    ctx.restoreGState()
}

// MARK: - 4. 喇叭 (megaphone)

func drawHorn(_ ctx: CGContext, _ s: CGFloat) {
    fillPlate(ctx, s, [rgb(0xFF8A5B), rgb(0xD93A22)], from: P(110, 40, s), to: P(910, 1010, s))
    // Soft light from the upper left, so the cone has something to shade against.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                          colors: [rgb(0xFFE0C8, 0.55), rgb(0xFFE0C8, 0.0)] as CFArray, locations: [0, 1])!
    ctx.saveGState(); ctx.addPath(bodyPath(s)); ctx.clip()
    ctx.drawRadialGradient(glow, startCenter: P(360, 300, s), startRadius: 0,
                           endCenter: P(360, 300, s), endRadius: 620 * s, options: [])
    ctx.restoreGState()

    let white = rgb(0xFFFDFB)
    // Cone: mouthpiece on the left, bell opening on the right.
    let cone = CGMutablePath()
    cone.move(to: P(286, 438, s)); cone.addLine(to: P(574, 296, s))
    cone.addLine(to: P(574, 728, s)); cone.addLine(to: P(286, 586, s))
    cone.closeSubpath()
    ctx.setFillColor(white); ctx.addPath(cone); ctx.fillPath()
    // Shaded underside of the bell.
    let shade = CGMutablePath()
    shade.move(to: P(286, 512, s)); shade.addLine(to: P(286, 586, s))
    shade.addLine(to: P(574, 728, s)); shade.addLine(to: P(574, 512, s))
    shade.closeSubpath()
    ctx.setFillColor(rgb(0xF6D9CB)); ctx.addPath(shade); ctx.fillPath()
    // Mouthpiece block, rounded so it reads as a handle rather than a bar.
    ctx.setFillColor(white)
    ctx.addPath(roundedRect(194, 470, 104, 84, 34, s)); ctx.fillPath()
    // Emitted sound.
    ctx.setLineCap(.round)
    for (radius, alpha) in [(CGFloat(76), CGFloat(1.0)), (146, 0.72), (216, 0.45)] {
        ctx.setStrokeColor(rgb(0xFFFFFF, alpha)); ctx.setLineWidth(40 * s)
        ctx.addPath(arcPath(centerX: 616, centerY: 512, radius: radius, sweepDegrees: 46, s))
        ctx.strokePath()
    }
}

// MARK: - driver

let styles: [(String, (CGContext, CGFloat) -> Void)] = [
    ("1-letter", drawLetter),
    ("2-relay", drawRelay),
    ("3-stack", drawStack),
    ("4-horn", drawHorn),
]

let outRoot = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/icons"
let px: [Int] = [16, 32, 64, 128, 256, 512, 1024]
let fm = FileManager.default

for (name, draw) in styles {
    let dir = outRoot + "/" + name
    try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for size in px {
        let s = CGFloat(size) / CANVAS
        let ctx = makeContext(size)
        draw(ctx, s)
        let img = ctx.makeImage()!
        let url = URL(fileURLWithPath: dir + "/icon_\(size).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }
    print("rendered \(name)")
}

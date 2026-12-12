import AppKit
import CoreGraphics
import Darwin
import ImageIO

// Renders four candidate app icons for 传言, all built from the same motif — four vertical
// strokes standing like a bridge span — and differing only in how that structure is
// resolved. Same plate and palette for all four, so the comparison is about form, not colour.
//
//   swiftc -O tools/icon-candidates.swift -o /tmp/icon-candidates
//   /tmp/icon-candidates /tmp/icons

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

func bodyPath(_ s: CGFloat, inset: CGFloat = 64, radius: CGFloat = 210) -> CGPath {
    let side = CANVAS - 2 * inset
    return CGPath(roundedRect: CGRect(x: inset * s, y: inset * s, width: side * s, height: side * s),
                  cornerWidth: radius * s, cornerHeight: radius * s, transform: nil)
}

func P(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (CANVAS - y) * s) }

func roundedRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ s: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x * s, y: (CANVAS - y - h) * s, width: w * s, height: h * s),
           cornerWidth: r * s, cornerHeight: r * s, transform: nil)
}

/// Shared plate: one palette for every candidate, so only the geometry is being judged.
func plate(_ ctx: CGContext, _ s: CGFloat) {
    let path = bodyPath(s)
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                       colors: [rgb(0x241D55), rgb(0x5B4BE0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: P(120, 60, s), end: P(900, 1000, s),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

// Four strokes on a 128pt pitch, centred on the plate.
let barW: CGFloat = 66
let pitch: CGFloat = 128
let startX: CGFloat = (CANVAS - (3 * pitch + barW)) / 2
func barX(_ i: Int) -> CGFloat { startX + CGFloat(i) * pitch }

// MARK: - helpers

/// A single span over the four strokes: from the left outer pier to the right one.
func span(_ ctx: CGContext, _ s: CGFloat, apexY: CGFloat, endsY: CGFloat,
          width: CGFloat, radius: CGFloat = 0) {
    let left = barX(0), right = barX(3) + barW
    if radius > 0 {
        // Half-ellipse: a tunnel-ish arch rather than a cable.
        let arc = CGMutablePath()
        let rx = (right - left) / 2, ry = endsY - apexY
        for k in 0...120 {
            let a = Double.pi + Double.pi * Double(k) / 120
            let pt = P((left + right) / 2 + rx * CGFloat(cos(a)), endsY + ry * CGFloat(sin(a)), s)
            if k == 0 { arc.move(to: pt) } else { arc.addLine(to: pt) }
        }
        ctx.addPath(arc)
    } else {
        let curve = CGMutablePath()
        curve.move(to: P(left, endsY, s))
        curve.addQuadCurve(to: P(right, endsY, s), control: P(CANVAS / 2, apexY, s))
        ctx.addPath(curve)
    }
    ctx.setStrokeColor(rgb(0xFFFFFF))
    ctx.setLineWidth(width * s)
    ctx.setLineCap(.round)
    ctx.strokePath()
}

func piers(_ ctx: CGContext, _ s: CGFloat, top: CGFloat, height: CGFloat) {
    ctx.setFillColor(rgb(0xFFFFFF))
    for i in 0..<4 {
        ctx.addPath(roundedRect(barX(i), top, barW, height, 31, s)); ctx.fillPath()
    }
}

func deck(_ ctx: CGContext, _ s: CGFloat) {
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.addPath(roundedRect(238, 716, 548, 58, 29, s)); ctx.fillPath()
}

// MARK: - 1. 单拱: a shallow span over four standing strokes

func drawOneSpan(_ ctx: CGContext, _ s: CGFloat) {
    plate(ctx, s)
    piers(ctx, s, top: 352, height: 364)
    span(ctx, s, apexY: 176, endsY: 360, width: 46)
}

// MARK: - 2. 拱洞: the same structure, arch as a half round

func drawPortal(_ ctx: CGContext, _ s: CGFloat) {
    plate(ctx, s)
    piers(ctx, s, top: 392, height: 324)
    span(ctx, s, apexY: 176, endsY: 396, width: 48, radius: 1)
}

// MARK: - 3. 全桥: span on top, deck at the bottom

func drawFullBridge(_ ctx: CGContext, _ s: CGFloat) {
    plate(ctx, s)
    piers(ctx, s, top: 352, height: 370)
    deck(ctx, s)
    span(ctx, s, apexY: 188, endsY: 358, width: 44)
}

// MARK: - 4. 系杆拱: the arch, its tie, and four hangers below

func drawBowstring(_ ctx: CGContext, _ s: CGFloat) {
    plate(ctx, s)
    // Hangers first, so the tie runs across their tops in one piece.
    piers(ctx, s, top: 372, height: 344)
    ctx.setFillColor(rgb(0xFFFFFF))
    ctx.addPath(roundedRect(barX(0) - 6, 336, barX(3) + barW - barX(0) + 12, 46, 23, s))
    ctx.fillPath()
    span(ctx, s, apexY: 150, endsY: 358, width: 44)
}

// MARK: - driver

let styles: [(String, (CGContext, CGFloat) -> Void)] = [
    ("1-onespan", drawOneSpan),
    ("2-portal", drawPortal),
    ("3-full", drawFullBridge),
    ("4-bowstring", drawBowstring),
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

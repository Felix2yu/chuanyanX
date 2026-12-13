import AppKit
import CoreGraphics
import Darwin
import ImageIO

// Four candidate icons for 传言, all built from the mark the user already likes: four vertical
// bars of unequal height sharing one baseline, on a rust plate (the server's `ember` accent,
// #c2410c). The four differ in how much structure and material they add, not in palette.
//
// Geometry is measured off the reference screenshot (52px, plate 42px, bars 4px wide on an
// 8px pitch, heights 8/20/13/25 px above a shared baseline) and scaled to the 1024 grid:
//   plate  824pt square, 185pt corners   (the macOS icon grid)
//   bars   78pt wide, 156pt pitch, span 546, centred
//   heights 157 / 394 / 256 / 492        (0.32 / 0.80 / 0.52 / 1.00 of the tallest)
//   baseline y = 709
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

/// y-down coordinates, like the SVG source.
func P(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (CANVAS - y) * s) }

func platePath(_ s: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s),
           cornerWidth: 185 * s, cornerHeight: 185 * s, transform: nil)
}

func barPath(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat,
             _ s: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x * s, y: (CANVAS - top - h) * s, width: w * s, height: h * s),
           cornerWidth: r * s, cornerHeight: r * s, transform: nil)
}

// The four strokes, unchanged across every candidate.
let barW: CGFloat = 78
let pitch: CGFloat = 156
let spanW: CGFloat = 3 * pitch + barW          // 546
let startX: CGFloat = (CANVAS - spanW) / 2     // 239
let baseline: CGFloat = 749
let heights: [CGFloat] = [157, 394, 256, 492]

let ember: UInt32 = 0xC2410C
let bright: UInt32 = 0xFFF1E2
let muted: UInt32 = 0xF9CFB6

func barX(_ i: Int) -> CGFloat { startX + CGFloat(i) * pitch }

// MARK: - 1. 原味: the reference mark, rebuilt on the macOS grid

func drawFaithful(_ ctx: CGContext, _ s: CGFloat) {
    ctx.setFillColor(rgb(ember))
    ctx.addPath(platePath(s)); ctx.fillPath()
    for i in 0..<4 {
        ctx.setFillColor(rgb(i % 2 == 0 ? muted : bright))
        ctx.addPath(barPath(barX(i), baseline - heights[i], barW, heights[i], 8, s))
        ctx.fillPath()
    }
}

// MARK: - 2. 桥面: the same four piers, standing on a deck

func drawDeck(_ ctx: CGContext, _ s: CGFloat) {
    ctx.setFillColor(rgb(ember))
    ctx.addPath(platePath(s)); ctx.fillPath()

    for i in 0..<4 {
        ctx.setFillColor(rgb(i % 2 == 0 ? muted : bright))
        ctx.addPath(barPath(barX(i), baseline - heights[i], barW, heights[i], 8, s))
        ctx.fillPath()
    }

    // Deck drawn last and pulled 8pt up over the bar feet: two antialiased edges meeting
    // exactly on a line leave a hairline of plate colour, which reads as a gap.
    let deckH: CGFloat = 46
    ctx.setFillColor(rgb(bright))
    ctx.addPath(barPath(startX - 48, baseline - 8, spanW + 96, deckH, 14, s))
    ctx.fillPath()
}

// MARK: - 3. 单色: one tone, softly capped — the quietest reading

func drawSolid(_ ctx: CGContext, _ s: CGFloat) {
    ctx.setFillColor(rgb(ember))
    ctx.addPath(platePath(s)); ctx.fillPath()
    ctx.setFillColor(rgb(bright))
    for i in 0..<4 {
        ctx.addPath(barPath(barX(i), baseline - heights[i], barW, heights[i], 22, s))
        ctx.fillPath()
    }
}

// MARK: - 4. 立体: lit from the upper left, piers casting a shadow on the plate

func drawDepth(_ ctx: CGContext, _ s: CGFloat) {
    // Plate: a shallow diagonal gradient plus one soft highlight.
    ctx.saveGState()
    ctx.addPath(platePath(s)); ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                        colors: [rgb(0xCE4A12), rgb(0xA8370A)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: P(180, 120, s), end: P(880, 950, s),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                          colors: [rgb(0xFF8A4C, 0.30), rgb(0xFF8A4C, 0.0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: P(330, 240, s), startRadius: 0,
                           endCenter: P(330, 240, s), endRadius: 720 * s, options: [])
    ctx.restoreGState()

    // Shadow: one pass under the whole group, so the bars read as standing on the plate.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 10 * s, height: -14 * s), blur: 26 * s,
                  color: rgb(0x5E1C05, 0.55))
    ctx.setFillColor(rgb(bright))
    for i in 0..<4 {
        ctx.addPath(barPath(barX(i), baseline - heights[i], barW, heights[i], 14, s))
        ctx.fillPath()
    }
    ctx.restoreGState()

    // Each bar lit from above: brighter at the top, closing to the plate colour at the foot.
    ctx.saveGState()
    for i in 0..<4 {
        let top = baseline - heights[i]
        ctx.addPath(barPath(barX(i), top, barW, heights[i], 14, s)); ctx.clip()
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                           colors: [rgb(0xFFFCF7), rgb(0xF6C6AC)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: P(0, top, s), end: P(0, baseline, s),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }
}

// MARK: - driver

let styles: [(String, (CGContext, CGFloat) -> Void)] = [
    ("1-faithful", drawFaithful),
    ("2-deck", drawDeck),
    ("3-solid", drawSolid),
    ("4-depth", drawDepth),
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

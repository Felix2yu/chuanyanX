import AppKit
import CoreGraphics
import CoreText
import Darwin
import ImageIO

// Renders four candidate app icons for 传言 in four deliberately different visual
// languages, on the same 1024 grid and body geometry as the shipping icon, so they can be
// compared side by side and at 16pt.
//
//   swiftc -O tools/icon-candidates.swift -o /tmp/icon-candidates
//   /tmp/icon-candidates /tmp/icons
//
// Output: /tmp/icons/<style>/icon_<px>.png. Nothing here touches Resources/ — the chosen
// style is copied into tools/render-icon.swift by hand after the user picks one.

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

func lerp(_ a: CGColor, _ b: CGColor, _ t: CGFloat) -> CGColor {
    let ca = a.components!, cb = b.components!
    return CGColor(srgbRed: ca[0] + (cb[0] - ca[0]) * t, green: ca[1] + (cb[1] - ca[1]) * t,
                   blue: ca[2] + (cb[2] - ca[2]) * t, alpha: ca[3] + (cb[3] - ca[3]) * t)
}

/// Body plate: same 896pt square with 210pt corners as the shipping mark.
func bodyPath(_ s: CGFloat, inset: CGFloat = 64, radius: CGFloat = 210) -> CGPath {
    let side = CANVAS - 2 * inset
    return CGPath(roundedRect: CGRect(x: inset * s, y: inset * s, width: side * s, height: side * s),
                  cornerWidth: radius * s, cornerHeight: radius * s, transform: nil)
}

/// y-down coordinates, like the SVG source.
func P(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (CANVAS - y) * s) }

func strokeGradient(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], _ s: CGFloat,
                    from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                       colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

/// Centres a single glyph on its ink box, so optical centring does not depend on the font's
/// side bearings.
func drawGlyph(_ text: String, fontNames: [String], targetHeight: CGFloat, color: CGColor,
               centerX: CGFloat, centerY: CGFloat, ctx: CGContext, s: CGFloat) {
    var font: CTFont?
    for name in fontNames {
        let candidate = CTFontCreateWithName(name as CFString, 100, nil)
        let actual = CTFontCopyPostScriptName(candidate) as String
        if actual.caseInsensitiveCompare(name) == .orderedSame { font = candidate; break }
    }
    guard let base = font else { return }
    let attr = NSAttributedString(string: text, attributes: [
        .font: base, .foregroundColor: color,
    ])
    let line = CTLineCreateWithAttributedString(attr)
    let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    let scale = targetHeight / ink.height
    ctx.saveGState()
    ctx.textMatrix = .identity
    ctx.translateBy(x: (centerX - ink.midX * scale) * s,
                    y: (CANVAS - centerY) * s - ink.midY * scale * s)
    ctx.scaleBy(x: scale * s, y: scale * s)
    ctx.textPosition = .zero
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

/// The house silhouette: speech bubble centred on x=512, left edge running past the bottom
/// into a sharp tail tip.
func bubblePath(_ s: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: P(277, 285, s)); p.addLine(to: P(747, 285, s))
    p.addQuadCurve(to: P(777, 315, s), control: P(777, 285, s))
    p.addLine(to: P(777, 665, s))
    p.addQuadCurve(to: P(747, 695, s), control: P(777, 695, s))
    p.addLine(to: P(340, 695, s)); p.addLine(to: P(247, 748, s))
    p.addLine(to: P(247, 315, s))
    p.addQuadCurve(to: P(277, 285, s), control: P(247, 285, s))
    p.closeSubpath()
    return p
}

/// Dot plus two concentric arcs opening to the right, all centred on the dot.
func signalPath(_ s: CGFloat, dotX: CGFloat, dotY: CGFloat, dotR: CGFloat, radii: [CGFloat],
                sweepDegrees: CGFloat) -> (dot: CGPath, arcs: CGPath) {
    let sweep = Double(sweepDegrees) * Double.pi / 180
    let all = CGMutablePath()
    for radius in radii {
        let arc = CGMutablePath()
        for i in 0...96 {
            let t = -sweep + 2 * sweep * Double(i) / 96
            let pt = P(dotX + radius * CGFloat(cos(t)), dotY + radius * CGFloat(sin(t)), s)
            if i == 0 { arc.move(to: pt) } else { arc.addLine(to: pt) }
        }
        all.addPath(arc)
    }
    let dot = CGMutablePath()
    dot.addEllipse(in: CGRect(x: (dotX - dotR) * s, y: (CANVAS - dotY - dotR) * s,
                              width: 2 * dotR * s, height: 2 * dotR * s))
    return (dot, all)
}

// MARK: - A. 朱印 (seal)

func drawSeal(_ ctx: CGContext, _ s: CGFloat) {
    ctx.saveGState(); ctx.addPath(bodyPath(s)); ctx.clip()
    strokeGradient(ctx, bodyPath(s), [rgb(0xC0392B), rgb(0x8B241A)], s,
                   from: P(0, 0, s), to: P(0, 1024, s))
    // Pressed-ink unevenness: a soft darker vignette at the corners.
    let vig = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                         colors: [rgb(0x6E1B14, 0.0), rgb(0x6E1B14, 0.45)] as CFArray,
                         locations: [0.55, 1])!
    ctx.drawRadialGradient(vig, startCenter: P(430, 400, s), startRadius: 0,
                           endCenter: P(512, 512, s), endRadius: 700 * s, options: [])
    ctx.restoreGState()
    // Inner frame, the way a carved seal keeps a margin.
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.30))
    ctx.setLineWidth(9 * s)
    ctx.addPath(bodyPath(s, inset: 104, radius: 176)); ctx.strokePath()
    // 陰文: the character is the paper, the seal is the ink.
    drawGlyph("言", fontNames: ["STSongti-SC-Bold", "Songti SC", "STSong", "Hiragino Sans GB W6"],
              targetHeight: 466, color: rgb(0xFDF6F0),
              centerX: 512, centerY: 512, ctx: ctx, s: s)
}

// MARK: - B. 墨线 (hairline)

func drawHairline(_ ctx: CGContext, _ s: CGFloat) {
    ctx.saveGState(); ctx.addPath(bodyPath(s)); ctx.clip()
    strokeGradient(ctx, bodyPath(s), [rgb(0xFDFCF8), rgb(0xEFECE3)], s,
                   from: P(0, 0, s), to: P(0, 1024, s))
    ctx.restoreGState()
    // A near-white plate needs a hint of its own edge, or it dissolves into a white desktop.
    ctx.setStrokeColor(rgb(0x000000, 0.07)); ctx.setLineWidth(4 * s)
    ctx.addPath(bodyPath(s, inset: 66, radius: 208)); ctx.strokePath()
    let ink = rgb(0x17171B)
    let (dot, _) = signalPath(s, dotX: 512, dotY: 490, dotR: 66, radii: [], sweepDegrees: 0)
    let shape = CGMutablePath()
    shape.addPath(bubblePath(s))
    ctx.setStrokeColor(ink); ctx.setLineWidth(46 * s); ctx.setLineJoin(.miter); ctx.setLineCap(.butt)
    ctx.addPath(shape); ctx.strokePath()
    ctx.setFillColor(ink); ctx.addPath(dot); ctx.fillPath()
}

// MARK: - C. 玻璃 (frosted glass)

func drawGlass(_ ctx: CGContext, _ s: CGFloat) {
    ctx.saveGState(); ctx.addPath(bodyPath(s)); ctx.clip()
    strokeGradient(ctx, bodyPath(s), [rgb(0x0A1024), rgb(0x24345C)], s,
                   from: P(200, 100, s), to: P(860, 980, s))
    // Backlight behind the glass, the thing that makes it read as glass.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                          colors: [rgb(0x8FA6FF, 0.55), rgb(0x8FA6FF, 0.0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: P(470, 430, s), startRadius: 0,
                           endCenter: P(470, 430, s), endRadius: 470 * s, options: [])
    ctx.restoreGState()

    let bubble = bubblePath(s)
    // Cast shadow, so the slab sits in front of the backlight.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -26 * s), blur: 46 * s, color: rgb(0x000000, 0.5))
    ctx.setFillColor(rgb(0xFFFFFF, 0.10))
    ctx.addPath(bubble); ctx.fillPath()
    ctx.restoreGState()
    // Frosted fill: brighter at the top edge, nearly clear at the bottom.
    ctx.saveGState()
    ctx.addPath(bubble); ctx.clip()
    let frost = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                           colors: [rgb(0xFFFFFF, 0.42), rgb(0xFFFFFF, 0.06)] as CFArray,
                           locations: [0, 1])!
    ctx.drawLinearGradient(frost, start: P(0, 270, s), end: P(0, 720, s), options: [])
    ctx.restoreGState()
    // Rim light: bright on the top-left edge, dim on the bottom.
    ctx.saveGState()
    ctx.addPath(bubble); ctx.clip()
    let rim = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                         colors: [rgb(0xFFFFFF, 0.95), rgb(0xFFFFFF, 0.25)] as CFArray,
                         locations: [0, 1])!
    ctx.setStrokeColor(rgb(0xFFFFFF, 1)); ctx.setLineWidth(15 * s)
    ctx.addPath(bubble); ctx.replacePathWithStrokedPath(); ctx.clip()
    ctx.drawLinearGradient(rim, start: P(200, 240, s), end: P(820, 780, s), options: [])
    ctx.restoreGState()

    let (dot, arcs) = signalPath(s, dotX: 408, dotY: 490, dotR: 60,
                                 radii: [150, 240], sweepDegrees: 44)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.92)); ctx.setLineWidth(50 * s)
    ctx.setLineJoin(.miter); ctx.setLineCap(.butt)
    ctx.addPath(arcs); ctx.strokePath()
    ctx.setFillColor(rgb(0xFFFFFF, 0.96)); ctx.addPath(dot); ctx.fillPath()
}

// MARK: - D. 折纸 (folded paper plane)

func drawOrigami(_ ctx: CGContext, _ s: CGFloat) {
    ctx.saveGState(); ctx.addPath(bodyPath(s)); ctx.clip()
    strokeGradient(ctx, bodyPath(s), [rgb(0xF8F2E6), rgb(0xE8DCC7)], s,
                   from: P(120, 60, s), to: P(900, 1000, s))
    ctx.restoreGState()

    // A dart folded from one sheet: the lit upper wing, the shaded lower wing, and the
    // underside showing through the notch between them. Three facets, no slivers.
    func facet(_ pts: [(CGFloat, CGFloat)], _ color: CGColor) {
        let p = CGMutablePath()
        p.move(to: P(pts[0].0, pts[0].1, s))
        for q in pts.dropFirst() { p.addLine(to: P(q.0, q.1, s)) }
        p.closeSubpath()
        ctx.setFillColor(color); ctx.addPath(p); ctx.fillPath()
    }
    let nose = (x: CGFloat(818), y: CGFloat(468))
    let tipTop = (x: CGFloat(180), y: CGFloat(252))
    let notch = (x: CGFloat(474), y: CGFloat(496))
    let tipBottom = (x: CGFloat(240), y: CGFloat(768))

    // Paper shadow, so the sheet sits on the plate rather than floating in it. The notch is
    // left as bare plate: the gap between the wings is what makes the fold read as folded.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18 * s), blur: 28 * s, color: rgb(0x3B2A12, 0.32))
    facet([(nose.x, nose.y), (tipTop.x, tipTop.y), (notch.x, notch.y)], rgb(0x4A3BB2))
    facet([(nose.x, nose.y), (notch.x, notch.y), (tipBottom.x, tipBottom.y)], rgb(0x6C5BE4))
    ctx.restoreGState()

    // The fold itself: a lit crease down the spine, plus the thin shaded edge that gives the
    // sheet some thickness along the lower wing.
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.65)); ctx.setLineWidth(9 * s); ctx.setLineCap(.round)
    let crease = CGMutablePath()
    crease.move(to: P(nose.x - 12, nose.y, s)); crease.addLine(to: P(notch.x - 4, notch.y, s))
    ctx.addPath(crease); ctx.strokePath()
    ctx.setStrokeColor(rgb(0x2A2069)); ctx.setLineWidth(7 * s)
    let edge = CGMutablePath()
    edge.move(to: P(notch.x, notch.y, s)); edge.addLine(to: P(tipBottom.x, tipBottom.y, s))
    ctx.addPath(edge); ctx.strokePath()
}

// MARK: - driver

let styles: [(String, (CGContext, CGFloat) -> Void)] = [
    ("A-seal", drawSeal),
    ("B-hairline", drawHairline),
    ("C-glass", drawGlass),
    ("D-origami", drawOrigami),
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

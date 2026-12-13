import AppKit
import CoreGraphics
import Darwin
import ImageIO

// Rasterizes the 传言 (chuanyanX) brand mark — four vertical bars of unequal height sharing one
// baseline, on the rust plate the server UI uses for its `ember` accent — in the same 1024
// coordinate space as Resources/chuanyanX-icon.svg, into the PNGs that `iconutil` packs into
// Resources/chuanyanX.icns.
//
// Geometry scales the 52pt reference mark onto the macOS icon grid:
//   plate   824pt square, 185pt corners, centred
//   bars    78pt wide on a 156pt pitch (span 546), heights 157 / 394 / 256 / 492
//   foot    y = 749, so the group sits optically centred with a little more air below
//
// Usage:
//   swiftc -O tools/render-icon.swift -o /tmp/render-icon
//   /tmp/render-icon /tmp/chuanyanX.iconset
//   iconutil -c icns /tmp/chuanyanX.iconset -o Resources/chuanyanX.icns

let CANVAS: CGFloat = 1024.0

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func renderIcon(size: Int, to url: URL) {
    let s = CGFloat(size) / CANVAS
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (CANVAS - y) * s) }
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x * s, y: (CANVAS - y - h) * s, width: w * s, height: h * s),
               cornerWidth: r * s, cornerHeight: r * s, transform: nil)
    }
    func plate(_ inset: CGFloat, _ radius: CGFloat) -> CGPath {
        let side = CANVAS - 2 * inset
        return CGPath(roundedRect: CGRect(x: inset * s, y: inset * s, width: side * s, height: side * s),
                      cornerWidth: radius * s, cornerHeight: radius * s, transform: nil)
    }

    // Plate: a shallow diagonal gradient, then one soft highlight from the upper left.
    ctx.saveGState()
    ctx.addPath(plate(100, 185)); ctx.clip()
    let bg = CGGradient(colorsSpace: cs, colors: [rgb(0xCE4A12), rgb(0xA8370A)] as CFArray,
                        locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: P(180, 120), end: P(880, 950),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    let glow = CGGradient(colorsSpace: cs, colors: [rgb(0xFF8A4C, 0.30), rgb(0xFF8A4C, 0.0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: P(330, 240), startRadius: 0,
                           endCenter: P(330, 240), endRadius: 720 * s, options: [])
    ctx.restoreGState()

    let barW: CGFloat = 78, pitch: CGFloat = 156, spanW: CGFloat = 3 * pitch + barW
    let startX: CGFloat = (CANVAS - spanW) / 2
    let baseline: CGFloat = 749
    let heights: [CGFloat] = [157, 394, 256, 492]
    func barX(_ i: Int) -> CGFloat { startX + CGFloat(i) * pitch }

    // Shadow: one pass under the whole group, so the bars read as standing on the plate. The
    // fill is plate-coloured on purpose — it only carries the shadow, and the lit gradients
    // below paint over it.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 10 * s, height: -14 * s), blur: 26 * s,
                  color: rgb(0x5E1C05, 0.55))
    ctx.setFillColor(rgb(0xB03B0D))
    for i in 0..<4 {
        ctx.addPath(rect(barX(i), baseline - heights[i], barW, heights[i], 14)); ctx.fillPath()
    }
    ctx.restoreGState()

    // Each bar lit from above. The two short bars take the paler pair, the way they read in the
    // flat reference: same light, less weight, so the tall pair stays dominant.
    let lit: [(UInt32, UInt32)] = [(0xFBDFCC, 0xEBB79A), (0xFFFEFB, 0xFCEDE2)]
    for i in 0..<4 {
        let (top, foot) = lit[i % 2 == 0 ? 0 : 1]
        let barTop = baseline - heights[i]
        ctx.saveGState()
        ctx.addPath(rect(barX(i), barTop, barW, heights[i], 14)); ctx.clip()
        let g = CGGradient(colorsSpace: cs, colors: [rgb(top), rgb(foot)] as CFArray,
                           locations: [0, 1])!
        ctx.drawLinearGradient(g, start: P(0, barTop), end: P(0, baseline),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    let img = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

let outDir = CommandLine.arguments[1]
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, px) in sizes {
    renderIcon(size: px, to: URL(fileURLWithPath: outDir + "/" + name))
}
print("done")

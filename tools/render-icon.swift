import AppKit
import CoreGraphics
import Darwin
import ImageIO

// Rasterizes the 传言 (chuanyanX) brand mark — a speech bubble with a spreading
// signal — in the same 1024 coordinate space as Resources/chuanyanX-icon.svg, into the
// PNGs that `iconutil` packs into Resources/chuanyanX.icns.
// Usage: swiftc -O tools/render-icon.swift -o /tmp/render-icon && /tmp/render-icon /tmp/chuanyanX.iconset && iconutil -c icns /tmp/chuanyanX.iconset -o Resources/chuanyanX.icns

func renderIcon(size: Int, to url: URL) {
    let s = CGFloat(size) / 1024.0
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: (1024 - y) * s) }
    let bg = CGPath(roundedRect: CGRect(x: 64*s, y: 64*s, width: 896*s, height: 896*s),
                    cornerWidth: 210*s, cornerHeight: 210*s, transform: nil)
    ctx.saveGState(); ctx.addPath(bg); ctx.clip()
    let grad = CGGradient(colorsSpace: cs, colors: [
        CGColor(red: 0x3A/255, green: 0x2F/255, blue: 0x8F/255, alpha: 1),
        CGColor(red: 0x6C/255, green: 0x5B/255, blue: 0xE4/255, alpha: 1)
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 1024*s), end: CGPoint(x: 1024*s, y: 0), options: [])
    ctx.restoreGState()
    ctx.setLineJoin(.miter); ctx.setLineCap(.butt)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))

    // Speech bubble, same silhouette as the app family: centered at x=512, left edge
    // continues past the bottom edge into the sharp tail tip.
    let bubble = CGMutablePath()
    bubble.move(to: P(277, 285)); bubble.addLine(to: P(747, 285))
    bubble.addQuadCurve(to: P(777, 315), control: P(777, 285))
    bubble.addLine(to: P(777, 665))
    bubble.addQuadCurve(to: P(747, 695), control: P(777, 695))
    bubble.addLine(to: P(340, 695)); bubble.addLine(to: P(247, 748))
    bubble.addLine(to: P(247, 315))
    bubble.addQuadCurve(to: P(277, 285), control: P(247, 285))
    bubble.closeSubpath()
    ctx.setLineWidth(52 * s); ctx.addPath(bubble); ctx.strokePath()

    // A spoken word spreading outwards: a solid dot plus three concentric arcs opening to
    // the right, all centred on the dot so the rings stay aligned at every icon size.
    let dotX: CGFloat = 408, dotY: CGFloat = 490, dotR: CGFloat = 60
    ctx.fillEllipse(in: CGRect(x: (dotX - dotR)*s, y: (1024 - dotY - dotR)*s,
                               width: 2*dotR*s, height: 2*dotR*s))
    let sweep = 44.0 * Double.pi / 180.0
    for radius in [CGFloat(150), CGFloat(240)] {
        let arc = CGMutablePath()
        let steps = 96
        for i in 0...steps {
            let t = -sweep + 2 * sweep * Double(i) / Double(steps)
            let point = P(dotX + radius * CGFloat(cos(t)), dotY + radius * CGFloat(sin(t)))
            if i == 0 { arc.move(to: point) } else { arc.addLine(to: point) }
        }
        ctx.setLineWidth(52 * s); ctx.addPath(arc); ctx.strokePath()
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

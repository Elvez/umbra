// Draws Umbra's app icon (a total eclipse on black) and writes a .iconset folder.
//   swiftc -O Support/make_icon.swift -o build/make_icon && build/make_icon build/AppIcon.iconset
import AppKit
import CoreImage

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func context(_ px: Int) -> CGContext {
    CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

/// The rounded-square silhouette macOS icons share.
func squircle(in rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    let n: CGFloat = 5
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = pow(abs(c), 2 / n) * (c < 0 ? -1 : 1)
        let y = pow(abs(s), 2 / n) * (s < 0 ? -1 : 1)
        let p = CGPoint(x: rect.midX + x * rect.width / 2, y: rect.midY + y * rect.height / 2)
        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    path.closeSubpath()
    return path
}

/// A disc painted with colours sweeping around its centre.
func conicDisc(px: Int, radius: CGFloat, stops: [(CGFloat, CGFloat, CGFloat)], rotation: CGFloat) -> CGImage {
    let ctx = context(px)
    let center = CGPoint(x: CGFloat(px) / 2, y: CGFloat(px) / 2)
    let steps = 720
    for i in 0..<steps {
        let t = CGFloat(i) / CGFloat(steps)
        let f = t * CGFloat(stops.count - 1)
        let k = min(Int(f), stops.count - 2)
        let u = f - CGFloat(k)
        let a = stops[k], b = stops[k + 1]
        ctx.setFillColor(color(a.0 + (b.0 - a.0) * u, a.1 + (b.1 - a.1) * u, a.2 + (b.2 - a.2) * u))
        let a0 = rotation + t * 2 * .pi
        let a1 = rotation + (CGFloat(i + 1) / CGFloat(steps)) * 2 * .pi + 0.01
        ctx.move(to: center)
        ctx.addArc(center: center, radius: radius, startAngle: a0, endAngle: a1, clockwise: false)
        ctx.closePath()
        ctx.fillPath()
    }
    return ctx.makeImage()!
}

func blurred(_ image: CGImage, radius: CGFloat) -> CGImage {
    let ci = CIImage(cgImage: image)
    let out = ci.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: ci.extent)
    return CIContext(options: [.workingColorSpace: space]).createCGImage(out, from: ci.extent, format: .RGBA8, colorSpace: space)!
}

func master(_ px: Int) -> CGImage {
    let s = CGFloat(px)
    let ctx = context(px)
    let full = CGRect(x: 0, y: 0, width: s, height: s)
    let plate = full.insetBy(dx: s * 0.098, dy: s * 0.098)
    let center = CGPoint(x: s / 2, y: s / 2)
    let shape = squircle(in: plate)

    // Soft shadow under the plate.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: color(0, 0, 0, 0.45))
    ctx.addPath(shape)
    ctx.setFillColor(color(0, 0, 0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    ctx.setFillColor(color(0, 0, 0))
    ctx.fill(full)

    // A faint lift in the middle so the black reads as depth rather than a hole.
    let lift = CGGradient(colorsSpace: space, colors: [color(0.075, 0.075, 0.11), color(0, 0, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(lift, startCenter: center, startRadius: 0, endCenter: center, endRadius: s * 0.46, options: [])

    // Corona: a wide soft halo plus a tighter, brighter one.
    let palette: [(CGFloat, CGFloat, CGFloat)] = [(1, 0.62, 0.25), (1, 0.3, 0.5), (0.5, 0.4, 1), (0.25, 0.75, 1), (1, 0.62, 0.25)]
    let wide = blurred(conicDisc(px: px, radius: s * 0.275, stops: palette, rotation: -.pi * 0.35), radius: s * 0.062)
    ctx.setAlpha(0.95)
    ctx.draw(wide, in: full)
    let tight = blurred(conicDisc(px: px, radius: s * 0.232, stops: palette, rotation: -.pi * 0.35), radius: s * 0.02)
    ctx.setAlpha(0.9)
    ctx.setBlendMode(.screen)
    ctx.draw(tight, in: full)
    ctx.setBlendMode(.normal)
    ctx.setAlpha(1)

    // The thin white limb of light around the moon.
    let moon = s * 0.212
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.012, color: color(1, 0.95, 0.9, 0.9))
    ctx.setStrokeColor(color(1, 0.97, 0.94, 0.95))
    ctx.setLineWidth(s * 0.007)
    ctx.addArc(center: center, radius: moon + s * 0.002, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    // The moon.
    ctx.setFillColor(color(0, 0, 0))
    ctx.addArc(center: center, radius: moon, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
    ctx.fillPath()

    // Diamond ring: the first bead of sunlight at the upper right.
    let bead = CGPoint(x: center.x + cos(.pi / 4) * (moon + s * 0.004), y: center.y + sin(.pi / 4) * (moon + s * 0.004))
    let flare = CGGradient(colorsSpace: space, colors: [color(1, 1, 1, 1), color(1, 0.96, 0.9, 0.55), color(1, 0.9, 0.8, 0)] as CFArray, locations: [0, 0.22, 1])!
    ctx.drawRadialGradient(flare, startCenter: bead, startRadius: 0, endCenter: bead, endRadius: s * 0.052, options: [])
    ctx.restoreGState()

    // Hairline edge so the plate holds its shape on dark backgrounds.
    ctx.addPath(shape)
    ctx.setStrokeColor(color(1, 1, 1, 0.1))
    ctx.setLineWidth(s * 0.003)
    ctx.strokePath()
    return ctx.makeImage()!
}

func scaled(_ image: CGImage, to px: Int) -> CGImage {
    let ctx = context(px)
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()!
}

func write(_ image: CGImage, _ name: String) {
    let rep = NSBitmapImageRep(cgImage: image)
    let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
let big = master(1024)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = points * scale
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    write(px == 1024 ? big : scaled(big, to: px), name)
}
print("icon written to \(outDir)")

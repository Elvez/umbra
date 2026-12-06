import Foundation
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import ImageIO
import UniformTypeIdentifiers

// MARK: - Layout shared by the preview and the saved file

/// Where things sit in the finished picture, in "virtual" units in which the canvas's short side is always
/// 1000. Drawing markup in these units and scaling the context is what keeps the preview and the saved file
/// identical: text wraps at the same words whatever the pixel size.
struct OutputLayout {
    let canvas: CGSize          // the whole canvas
    let crop: CGRect            // the part of it that is kept
    let barHeight: CGFloat      // caption band, 0 when there is none
    let barTop: Bool

    var size: CGSize { CGSize(width: crop.width, height: crop.height + barHeight) }
    var imageRect: CGRect { CGRect(x: 0, y: barTop ? barHeight : 0, width: crop.width, height: crop.height) }
    var barRect: CGRect { CGRect(x: 0, y: barTop ? 0 : crop.height, width: crop.width, height: barHeight) }

    init(state: EditState, canvasPixels: CGSize, fullCanvas: Bool = false) {
        let k = Markup.side / max(min(canvasPixels.width, canvasPixels.height), 1)
        canvas = CGSize(width: canvasPixels.width * k, height: canvasPixels.height * k)
        let c = fullCanvas ? CGRect(x: 0, y: 0, width: 1, height: 1) : state.crop
        crop = CGRect(x: c.minX * canvas.width, y: c.minY * canvas.height, width: c.width * canvas.width, height: c.height * canvas.height)
        if !fullCanvas, let cap = state.caption, !cap.text.isEmpty {
            barHeight = Markup.captionHeight(cap, width: crop.width)
            barTop = cap.top
        } else {
            barHeight = 0
            barTop = true
        }
    }

    /// Canvas fraction → virtual canvas point.
    func point(_ n: CGPoint) -> CGPoint { CGPoint(x: n.x * canvas.width, y: n.y * canvas.height) }
}

// MARK: - Drawing markup and text

enum Markup {
    static let side: CGFloat = 1000

    // MARK: Text

    struct TextBlock {
        let lines: [(line: CTLine, origin: CGPoint)]    // baseline origins, y down, relative to the block's top-left
        let size: CGSize                                // the wrap box
        let used: CGSize                                // the ink, roughly
        let fontSize: CGFloat
    }

    static func block(_ string: String, font: NSFont, color: RGBA, wrap: CGFloat) -> TextBlock? {
        guard !string.isEmpty, wrap > 1 else { return nil }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        let attr = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color.nsColor, .paragraphStyle: para])
        let setter = CTFramesetterCreateWithAttributedString(attr)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                               CGSize(width: wrap, height: .greatestFiniteMagnitude), nil)
        let height = ceil(fit.height) + 2
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(x: 0, y: 0, width: wrap, height: height), transform: nil), nil)
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return nil }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        var widest: CGFloat = 0
        var out: [(CTLine, CGPoint)] = []
        for (line, o) in zip(lines, origins) {
            widest = max(widest, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            out.append((line, CGPoint(x: o.x, y: height - o.y)))
        }
        return TextBlock(lines: out, size: CGSize(width: wrap, height: height), used: CGSize(width: min(widest, wrap), height: height), fontSize: font.pointSize)
    }

    /// Draws a block with its top-left at `origin` in a y-down context. Outlines go down first, with round
    /// joins, so the letters sit cleanly on top.
    static func draw(_ block: TextBlock, at origin: CGPoint, outline: RGBA?, in ctx: CGContext) {
        func each(_ body: (CTLine) -> Void) {
            for (line, o) in block.lines {
                ctx.saveGState()
                ctx.translateBy(x: origin.x + o.x, y: origin.y + o.y)
                ctx.scaleBy(x: 1, y: -1)
                ctx.textMatrix = .identity
                ctx.textPosition = .zero
                body(line)
                ctx.restoreGState()
            }
        }
        if let outline {
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.setLineWidth(block.fontSize * 0.13)
            ctx.setStrokeColor(outline.cgColor)
            each { line in
                let path = CGMutablePath()
                for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    guard let any = attrs[kCTFontAttributeName as String] else { continue }
                    let font = any as! CTFont
                    let n = CTRunGetGlyphCount(run)
                    var glyphs = [CGGlyph](repeating: 0, count: n)
                    var positions = [CGPoint](repeating: .zero, count: n)
                    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                    CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                    for i in 0..<n {
                        if let g = CTFontCreatePathForGlyph(font, glyphs[i], nil) {
                            path.addPath(g, transform: CGAffineTransform(translationX: positions[i].x, y: positions[i].y))
                        }
                    }
                }
                ctx.addPath(path)
                ctx.strokePath()
            }
        }
        each { CTLineDraw($0, ctx) }
    }

    static func textBlock(_ a: Annotation, canvas: CGSize) -> TextBlock? {
        block(a.uppercase ? a.text.uppercased() : a.text, font: a.font.font(size: CGFloat(a.size) * side), color: a.color,
              wrap: CGFloat(a.wrap) * canvas.width)
    }

    private static func luminance(_ c: RGBA) -> Double { 0.299 * c.r + 0.587 * c.g + 0.114 * c.b }

    // MARK: Caption band

    private static func captionBlock(_ c: Caption, width: CGFloat) -> TextBlock? {
        block(c.text, font: c.font.font(size: CGFloat(c.size) * width), color: c.dark ? .white : .black, wrap: width * 0.92)
    }

    static func captionHeight(_ c: Caption, width: CGFloat) -> CGFloat {
        guard let b = captionBlock(c, width: width) else { return 0 }
        return ceil(b.size.height + width * 0.05)
    }

    // MARK: Everything on top of the photo

    /// Draws the caption band and the markup into a y-down context whose units are the layout's.
    static func draw(_ state: EditState, layout: OutputLayout, in ctx: CGContext) {
        if layout.barHeight > 0, let c = state.caption, let b = captionBlock(c, width: layout.crop.width) {
            let bar = layout.barRect
            ctx.setFillColor((c.dark ? RGBA.black : RGBA.white).cgColor)
            ctx.fill(bar)
            draw(b, at: CGPoint(x: bar.midX - b.size.width / 2, y: bar.midY - b.size.height / 2), outline: nil, in: ctx)
        }
        ctx.saveGState()
        ctx.clip(to: layout.imageRect)
        ctx.translateBy(x: layout.imageRect.minX - layout.crop.minX, y: layout.imageRect.minY - layout.crop.minY)
        for a in state.annotations where !a.kind.isRedaction { draw(a, canvas: layout.canvas, in: ctx) }
        ctx.restoreGState()
    }

    static func draw(_ a: Annotation, canvas: CGSize, in ctx: CGContext) {
        let pts = a.points.map { CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height) }
        guard let first = pts.first else { return }
        let lw = max(CGFloat(a.width) * side, 0.5)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setFillColor(a.color.cgColor)
        ctx.setLineWidth(lw)
        switch a.kind {
        case .pen, .highlighter:
            if a.kind == .highlighter {
                ctx.setAlpha(0.42)
                ctx.setLineWidth(lw * 3.2)
                ctx.setLineCap(.butt)
            }
            if pts.count == 1 {
                let r = (a.kind == .highlighter ? lw * 1.6 : lw / 2)
                ctx.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2))
                return
            }
            ctx.beginPath()
            ctx.move(to: first)
            for i in 1..<pts.count {
                let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
                if i == 1 { ctx.addLine(to: mid) } else { ctx.addQuadCurve(to: mid, control: pts[i - 1]) }
            }
            ctx.addLine(to: pts[pts.count - 1])
            ctx.strokePath()
        case .line:
            guard pts.count > 1 else { return }
            ctx.strokeLineSegments(between: [pts[0], pts[1]])
        case .arrow:
            guard pts.count > 1 else { return }
            let a0 = pts[0], a1 = pts[1]
            let dx = a1.x - a0.x, dy = a1.y - a0.y
            let len = max(hypot(dx, dy), 0.001)
            let ux = dx / len, uy = dy / len
            let head = min(max(lw * 4.4, 16), len * 0.6)
            let base = CGPoint(x: a1.x - ux * head, y: a1.y - uy * head)
            ctx.strokeLineSegments(between: [a0, CGPoint(x: a1.x - ux * head * 0.8, y: a1.y - uy * head * 0.8)])
            let hw = head * 0.52
            ctx.beginPath()
            ctx.move(to: a1)
            ctx.addLine(to: CGPoint(x: base.x - uy * hw, y: base.y + ux * hw))
            ctx.addLine(to: CGPoint(x: base.x + uy * hw, y: base.y - ux * hw))
            ctx.closePath()
            ctx.fillPath()
        case .rect, .ellipse:
            guard pts.count > 1 else { return }
            let r = CGRect(x: min(pts[0].x, pts[1].x), y: min(pts[0].y, pts[1].y), width: abs(pts[0].x - pts[1].x), height: abs(pts[0].y - pts[1].y))
            ctx.setLineJoin(.miter)
            if a.kind == .rect {
                if a.filled { ctx.fill(r) } else { ctx.stroke(r.insetBy(dx: lw / 2, dy: lw / 2)) }
            } else {
                if a.filled { ctx.fillEllipse(in: r) } else { ctx.strokeEllipse(in: r.insetBy(dx: lw / 2, dy: lw / 2)) }
            }
        case .text:
            guard let block = textBlock(a, canvas: canvas) else { return }
            if a.rotation != 0 {
                ctx.translateBy(x: first.x, y: first.y)
                ctx.rotate(by: CGFloat(a.rotation) * .pi / 180)
                ctx.translateBy(x: -first.x, y: -first.y)
            }
            let light = luminance(a.color) > 0.45
            if a.boxed {
                let pad = block.fontSize * 0.28
                let box = CGRect(x: first.x - block.used.width / 2 - pad, y: first.y - block.size.height / 2 - pad * 0.5,
                                 width: block.used.width + pad * 2, height: block.size.height + pad)
                ctx.setFillColor((light ? RGBA(r: 0, g: 0, b: 0, a: 0.82) : RGBA(r: 1, g: 1, b: 1, a: 0.94)).cgColor)
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: min(pad * 0.7, box.height / 2), cornerHeight: min(pad * 0.7, box.height / 2), transform: nil))
                ctx.fillPath()
            }
            draw(block, at: CGPoint(x: first.x - block.size.width / 2, y: first.y - block.size.height / 2),
                 outline: a.outline && !a.boxed ? (light ? .black : .white) : nil, in: ctx)
        case .blur, .pixelate:
            break
        }
    }

    // MARK: Picking

    /// The box around an annotation in virtual canvas units (before any text rotation).
    static func bounds(_ a: Annotation, canvas: CGSize) -> CGRect {
        let pts = a.points.map { CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height) }
        guard let first = pts.first else { return .zero }
        if a.kind == .text {
            let b = textBlock(a, canvas: canvas)
            let w = max(b?.used.width ?? 60, 40), h = max(b?.size.height ?? CGFloat(a.size) * side, 30)
            return CGRect(x: first.x - w / 2, y: first.y - h / 2, width: w, height: h)
        }
        var r = CGRect(origin: first, size: .zero)
        for p in pts.dropFirst() { r = r.union(CGRect(origin: p, size: .zero)) }
        let pad = a.kind.isBox ? 0 : max(CGFloat(a.width) * side * (a.kind == .highlighter ? 1.6 : 0.5), 4)
        return r.insetBy(dx: -pad, dy: -pad)
    }

    static func hit(_ a: Annotation, at p: CGPoint, canvas: CGSize, slop: CGFloat) -> Bool {
        let pts = a.points.map { CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height) }
        guard let first = pts.first else { return false }
        func near(_ a0: CGPoint, _ a1: CGPoint, _ limit: CGFloat) -> Bool {
            let dx = a1.x - a0.x, dy = a1.y - a0.y
            let l2 = dx * dx + dy * dy
            let t = l2 == 0 ? 0 : max(0, min(1, ((p.x - a0.x) * dx + (p.y - a0.y) * dy) / l2))
            return hypot(p.x - (a0.x + t * dx), p.y - (a0.y + t * dy)) <= limit
        }
        let lw = CGFloat(a.width) * side
        switch a.kind {
        case .text:
            var q = p
            if a.rotation != 0 {
                let t = -CGFloat(a.rotation) * .pi / 180
                let dx = p.x - first.x, dy = p.y - first.y
                q = CGPoint(x: first.x + dx * cos(t) - dy * sin(t), y: first.y + dx * sin(t) + dy * cos(t))
            }
            return bounds(a, canvas: canvas).insetBy(dx: -slop, dy: -slop).contains(q)
        case .rect, .ellipse, .blur, .pixelate:
            return bounds(a, canvas: canvas).insetBy(dx: -slop, dy: -slop).contains(p)
        case .line, .arrow:
            return pts.count > 1 && near(pts[0], pts[1], max(lw * (a.kind == .arrow ? 2 : 0.5), 0) + slop)
        case .pen, .highlighter:
            let limit = (a.kind == .highlighter ? lw * 1.6 : lw / 2) + slop
            if pts.count == 1 { return hypot(p.x - first.x, p.y - first.y) <= limit }
            for i in 1..<pts.count where near(pts[i - 1], pts[i], limit) { return true }
            return false
        }
    }
}

// MARK: - Image processing

enum EditError: LocalizedError {
    case cannotRead, cannotRender, cannotWrite

    var errorDescription: String? {
        switch self {
        case .cannotRead: return "The photo couldn’t be opened."
        case .cannotRender: return "The edited photo couldn’t be rendered."
        case .cannotWrite: return "The edited photo couldn’t be written."
        }
    }
}

/// Runs an edit through Core Image. One instance per editing session; safe to call from any thread.
final class EditEngine: @unchecked Sendable {
    let url: URL
    let baseTurns: Int                  // the view-only rotation the photo already had in the library
    let sourceSize: CGSize              // upright pixel size of the original, before that rotation

    private let proxy: CIImage
    private let context: CIContext
    private let lock = NSLock()
    private var autoFilters: [CIFilter]?
    private var sourceData: Data?

    static let proxyPixels = 2200

    /// `data` is used instead of the file when the photo is not an ordinary file on disk.
    init?(url: URL, data: Data? = nil, pixelSize: CGSize, rotation: Int) {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, opts) } ?? CGImageSourceCreateWithURL(url as CFURL, opts)
        guard let source else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: EditEngine.proxyPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else { return nil }
        self.url = url
        self.sourceData = data
        self.baseTurns = rotation
        self.sourceSize = pixelSize.width > 8 && pixelSize.height > 8 ? pixelSize : CGSize(width: cg.width, height: cg.height)
        self.proxy = CIImage(cgImage: cg)
        self.context = CIContext(options: [.cacheIntermediates: false])
    }

    /// Canvas size in original pixels for a state.
    func canvasPixels(_ s: EditState) -> CGSize {
        EditGeometry.canvasSize(source: sourceSize, turns: s.turns + baseTurns, straighten: s.straighten)
    }

    func layout(_ s: EditState, fullCanvas: Bool = false) -> OutputLayout {
        OutputLayout(state: s, canvasPixels: canvasPixels(s), fullCanvas: fullCanvas)
    }

    // MARK: Preview

    /// The photo with the edit applied, at screen size. Markup and the caption band are drawn separately.
    func preview(_ s: EditState, fullCanvas: Bool, original: Bool = false) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        var state = s
        if original {
            state = EditState()
            state.turns = s.turns; state.flipH = s.flipH; state.flipV = s.flipV; state.straighten = s.straighten; state.crop = s.crop
        }
        let out = process(proxy, state, cropped: !fullCanvas)
        return context.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Small renderings of every filter, for the filter picker.
    func filterSwatches(_ s: EditState, maxPixel: CGFloat = 220) -> [FilterPreset: CGImage] {
        lock.lock(); defer { lock.unlock() }
        var geo = EditState()
        geo.turns = s.turns; geo.flipH = s.flipH; geo.flipV = s.flipV; geo.straighten = s.straighten; geo.crop = s.crop
        let base = geometry(proxy, geo, cropped: true)
        let k = min(1, maxPixel / max(base.extent.width, base.extent.height, 1))
        let small = base.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let unit = min(small.extent.width, small.extent.height) / 1000
        var out: [FilterPreset: CGImage] = [:]
        for p in FilterPreset.allCases {
            let img = EditEngine.apply(p, to: small, unit: unit).cropped(to: small.extent)
            out[p] = context.createCGImage(img, from: small.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }
        return out
    }

    // MARK: Export

    /// Renders the edit at full size, markup included.
    func render(_ s: EditState) throws -> CGImage {
        lock.lock(); defer { lock.unlock() }
        let options: [CIImageOption: Any] = [.applyOrientationProperty: true]
        let loaded = sourceData.flatMap { CIImage(data: $0, options: options) } ?? CIImage(contentsOf: url, options: options)
        guard var full = loaded else { throw EditError.cannotRead }
        full = full.transformed(by: CGAffineTransform(translationX: -full.extent.minX, y: -full.extent.minY))
        let out = process(full, s, cropped: true)
        let space = full.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let photo = context.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: space) else { throw EditError.cannotRender }
        guard s.hasOverlay else { return photo }

        // Markup and the caption band, drawn with the same routine the preview uses.
        let layout = self.layout(s)
        let scale = CGFloat(photo.width) / max(layout.crop.width, 1)
        let bar = Int((layout.barHeight * scale).rounded())
        let w = photo.width, h = photo.height + bar
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw EditError.cannotRender }
        ctx.interpolationQuality = .high
        // The bitmap's origin is bottom-left; the photo sits below a top band or above a bottom one.
        ctx.draw(photo, in: CGRect(x: 0, y: layout.barTop ? 0 : bar, width: w, height: photo.height))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        Markup.draw(s, layout: layout, in: ctx)
        guard let done = ctx.makeImage() else { throw EditError.cannotRender }
        return done
    }

    /// File type an edit of `source` is saved as. Formats that can't be written become JPEG or PNG.
    static func outputType(for source: URL) -> (type: UTType, ext: String) {
        let ext = source.pathExtension
        switch ext.lowercased() {
        case "jpg", "jpeg": return (.jpeg, ext)
        case "png": return (.png, ext)
        case "heic", "heif": return (.heic, ext)
        case "tif", "tiff": return (.tiff, ext)
        case "gif", "bmp", "webp": return (.png, "png")
        default: return (.jpeg, "jpg")
        }
    }

    /// Writes an image, carrying the original's camera details, date and place across.
    static func write(_ image: CGImage, to url: URL, type: UTType, metadataFrom source: URL?, sourceData: Data? = nil, keepLocation: Bool = true) throws {
        var props: [CFString: Any] = [:]
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        let src = sourceData.flatMap { CGImageSourceCreateWithData($0 as CFData, opts) } ?? source.flatMap { CGImageSourceCreateWithURL($0 as CFURL, opts) }
        if let src, let old = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary] {
                if let d = old[key] { props[key] = d }
            }
            if keepLocation, let gps = old[kCGImagePropertyGPSDictionary] { props[kCGImagePropertyGPSDictionary] = gps }
            if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = image.width
                exif[kCGImagePropertyExifPixelYDimension] = image.height
                props[kCGImagePropertyExifDictionary] = exif
            }
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        props[kCGImagePropertyOrientation] = 1
        props[kCGImageDestinationLossyCompressionQuality] = 0.92
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw EditError.cannotWrite }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw EditError.cannotWrite }
    }

    // MARK: Pipeline

    private func process(_ source: CIImage, _ s: EditState, cropped: Bool) -> CIImage {
        var img = geometry(source, s, cropped: cropped)
        let extent = img.extent
        let unit = min(extent.width, extent.height) / 1000
        if s.hasLook {
            img = look(img, s, unit: unit).cropped(to: extent)
        }
        img = redact(img, s, cropped: cropped, unit: unit)
        return img.cropped(to: extent)
    }

    private func geometry(_ source: CIImage, _ s: EditState, cropped: Bool) -> CIImage {
        func home(_ i: CIImage) -> CIImage { i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY)) }
        var img = home(source)
        // Quarter turns and mirrors go through `oriented`, which keeps the pixel grid exact.
        switch (((s.turns + baseTurns) % 4) + 4) % 4 {
        case 1: img = home(img.oriented(.right))
        case 2: img = home(img.oriented(.down))
        case 3: img = home(img.oriented(.left))
        default: break
        }
        if s.flipH { img = home(img.oriented(.upMirrored)) }
        if s.flipV { img = home(img.oriented(.downMirrored)) }
        let w = img.extent.width, h = img.extent.height
        if abs(s.straighten) > 0.01 {
            let t = CGFloat(s.straighten) * .pi / 180
            let about = CGAffineTransform(translationX: w / 2, y: h / 2).rotated(by: -t).translatedBy(x: -w / 2, y: -h / 2)
            let k = EditGeometry.inscribedScale(width: w, height: h, degrees: s.straighten)
            let keep = CGRect(x: (w - w * k) / 2, y: (h - h * k) / 2, width: w * k, height: h * k)
            img = home(img.transformed(by: about).cropped(to: keep))
        }
        if cropped, s.hasCrop {
            let cw = img.extent.width, ch = img.extent.height
            var r = CGRect(x: s.crop.minX * cw, y: (1 - s.crop.maxY) * ch, width: s.crop.width * cw, height: s.crop.height * ch)
            r = CGRect(x: r.minX.rounded(), y: r.minY.rounded(), width: max(1, r.width.rounded()), height: max(1, r.height.rounded()))
            img = home(img.cropped(to: r.intersection(img.extent)))
        }
        return img
    }

    private func look(_ input: CIImage, _ s: EditState, unit: CGFloat) -> CIImage {
        var img = input
        let extent = input.extent
        func v(_ k: AdjustKey) -> Double { s.value(k) }

        if s.auto {
            if autoFilters == nil {
                let base = geometry(proxy, EditState(), cropped: false)
                autoFilters = base.autoAdjustmentFilters(options: [.redEye: false, .crop: false, .level: false])
            }
            for f in autoFilters ?? [] {
                f.setValue(img, forKey: kCIInputImageKey)
                img = f.outputImage ?? img
            }
        }

        if v(.exposure) != 0 {
            let f = CIFilter.exposureAdjust()
            f.inputImage = img
            f.ev = Float(v(.exposure) * 2)
            img = EditEngine.limit(f.outputImage ?? img)
        }

        // Tone and colour controls feel right on display-referred values, so step out of linear light for them.
        let tone = [AdjustKey.highlights, .shadows, .blackPoint, .fade].contains { v($0) != 0 }
        let controls = [AdjustKey.brightness, .contrast, .saturation].contains { v($0) != 0 }
        if tone || controls || v(.fade) != 0 {
            img = EditEngine.display(img) { g in
                var g = g
                if tone {
                    let f = CIFilter.toneCurve()
                    f.inputImage = g
                    let b = v(.blackPoint), fade = v(.fade)
                    f.point0 = CGPoint(x: max(0, b) * 0.12, y: max(0, -b) * 0.12 + fade * 0.16)
                    f.point1 = CGPoint(x: 0.25, y: 0.25 + v(.shadows) * 0.13 + fade * 0.07)
                    f.point2 = CGPoint(x: 0.5, y: 0.5 + fade * 0.02)
                    f.point3 = CGPoint(x: 0.75, y: 0.75 + v(.highlights) * 0.13 - fade * 0.02)
                    f.point4 = CGPoint(x: 1, y: 1 - fade * 0.06)
                    g = f.outputImage ?? g
                }
                if controls || v(.fade) != 0 {
                    let f = CIFilter.colorControls()
                    f.inputImage = g
                    f.brightness = Float(v(.brightness) * 0.25)
                    f.contrast = Float(1 + v(.contrast) * (v(.contrast) > 0 ? 0.5 : 0.4))
                    f.saturation = Float(max(0, 1 + v(.saturation) - v(.fade) * 0.18))
                    g = f.outputImage ?? g
                }
                return g
            }
        }

        if v(.vibrance) != 0 {
            let f = CIFilter.vibrance()
            f.inputImage = img
            f.amount = Float(v(.vibrance))
            img = EditEngine.limit(f.outputImage ?? img)
        }
        if v(.warmth) != 0 || v(.tint) != 0 {
            img = EditEngine.gains(img, r: 1 + v(.warmth) * 0.17 + v(.tint) * 0.05, g: 1 - v(.tint) * 0.09, b: 1 - v(.warmth) * 0.17 + v(.tint) * 0.05)
        }

        if s.filter != .none, s.filterAmount > 0.001 {
            let filtered = EditEngine.apply(s.filter, to: img, unit: unit).cropped(to: extent)
            if s.filterAmount >= 0.999 {
                img = filtered
            } else {
                let f = CIFilter.dissolveTransition()
                f.inputImage = img
                f.targetImage = filtered
                f.time = Float(s.filterAmount)
                img = f.outputImage ?? filtered
            }
        }

        if v(.noise) > 0 {
            let f = CIFilter.noiseReduction()
            f.inputImage = img.clampedToExtent()
            f.noiseLevel = Float(v(.noise) * 0.06)
            f.sharpness = 0.4
            img = (f.outputImage ?? img).cropped(to: extent)
        }
        if v(.definition) > 0 {
            let f = CIFilter.unsharpMask()
            f.inputImage = img.clampedToExtent()
            f.radius = Float(26 * unit)
            f.intensity = Float(v(.definition) * 0.6)
            img = (f.outputImage ?? img).cropped(to: extent)
        }
        if v(.sharpness) > 0 {
            let f = CIFilter.sharpenLuminance()
            f.inputImage = img.clampedToExtent()
            f.radius = Float(max(0.7, 1.5 * unit))
            f.sharpness = Float(v(.sharpness) * 1.1)
            img = (f.outputImage ?? img).cropped(to: extent)
        }
        if v(.vignette) != 0 {
            img = EditEngine.vignette(img, amount: v(.vignette))
        }
        if v(.grain) > 0 {
            img = EditEngine.grain(img, amount: v(.grain), unit: unit)
        }
        return img
    }

    /// Blurred and pixelated boxes: part of the picture itself, so they are done here and not as drawing.
    private func redact(_ input: CIImage, _ s: EditState, cropped: Bool, unit: CGFloat) -> CIImage {
        let marks = s.annotations.filter { $0.kind.isRedaction && $0.points.count > 1 }
        guard !marks.isEmpty else { return input }
        var img = input
        let extent = input.extent
        let crop = cropped ? s.crop : CGRect(x: 0, y: 0, width: 1, height: 1)
        for a in marks {
            func px(_ p: CGPoint) -> CGPoint {
                CGPoint(x: (p.x - crop.minX) / crop.width * extent.width, y: (1 - (p.y - crop.minY) / crop.height) * extent.height)
            }
            let p0 = px(a.points[0]), p1 = px(a.points[1])
            let region = CGRect(x: min(p0.x, p1.x), y: min(p0.y, p1.y), width: abs(p0.x - p1.x), height: abs(p0.y - p1.y)).intersection(extent)
            guard region.width >= 1, region.height >= 1 else { continue }
            let strength = CGFloat(max(0.2, a.width))
            let clamped = img.clampedToExtent()
            let fx: CIImage
            if a.kind == .blur {
                fx = clamped.applyingGaussianBlur(sigma: Double(max(2, 16 * unit * strength)))
            } else {
                let f = CIFilter.pixellate()
                f.inputImage = clamped
                f.scale = Float(max(4, 26 * unit * strength))
                f.center = CGPoint(x: region.midX, y: region.midY)
                fx = f.outputImage ?? clamped
            }
            img = fx.cropped(to: region).composited(over: img)
        }
        return img
    }

    // MARK: Building blocks

    /// Runs `body` on gamma-encoded values and returns to linear light afterwards. Values are kept inside
    /// the displayable range on the way in and out, so one strong control can't push colours somewhere the
    /// next control no longer reaches.
    private static func display(_ img: CIImage, _ body: (CIImage) -> CIImage) -> CIImage {
        limit(body(limit(img).applyingFilter("CILinearToSRGBToneCurve"))).applyingFilter("CISRGBToneCurveToLinear")
    }

    private static func limit(_ img: CIImage) -> CIImage {
        let f = CIFilter.colorClamp()
        f.inputImage = img
        f.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        f.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        return f.outputImage ?? img
    }

    private static func gains(_ img: CIImage, r: Double, g: Double, b: Double) -> CIImage {
        let f = CIFilter.colorMatrix()
        f.inputImage = img
        f.rVector = CIVector(x: CGFloat(r), y: 0, z: 0, w: 0)
        f.gVector = CIVector(x: 0, y: CGFloat(g), z: 0, w: 0)
        f.bVector = CIVector(x: 0, y: 0, z: CGFloat(b), w: 0)
        f.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        return limit(f.outputImage ?? img)
    }

    private static func controls(_ img: CIImage, saturation: Double = 1, contrast: Double = 1, brightness: Double = 0) -> CIImage {
        display(img) { g in
            let f = CIFilter.colorControls()
            f.inputImage = g
            f.saturation = Float(saturation)
            f.contrast = Float(contrast)
            f.brightness = Float(brightness)
            return f.outputImage ?? g
        }
    }

    /// Darkens (or, for negative amounts, lightens) towards the corners. Sized from the picture, not in pixels.
    private static func vignette(_ img: CIImage, amount: Double) -> CIImage {
        let e = img.extent
        // A round gradient drawn on a square the size of the long side, then squeezed to the picture's shape.
        let m = max(e.width, e.height)
        let g = CIFilter.radialGradient()
        g.center = CGPoint(x: m / 2, y: m / 2)
        g.radius0 = Float(m * 0.3)
        g.radius1 = Float(m * 0.78)
        g.color0 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
        g.color1 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
        guard let round = g.outputImage else { return img }
        let mask = round.transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY).scaledBy(x: e.width / m, y: e.height / m)).cropped(to: e)
        let f = CIFilter.exposureAdjust()
        f.inputImage = img
        f.ev = Float(amount > 0 ? -3.2 * amount : -1.6 * amount)
        guard let shifted = f.outputImage else { return img }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = shifted
        blend.backgroundImage = img
        blend.maskImage = mask
        return (blend.outputImage ?? img).cropped(to: e)
    }

    private static func grain(_ img: CIImage, amount: Double, unit: CGFloat) -> CIImage {
        let e = img.extent
        guard let noise = CIFilter.randomGenerator().outputImage else { return img }
        let a = CGFloat(amount * 0.42)
        let m = CIFilter.colorMatrix()
        m.inputImage = noise
        m.rVector = CIVector(x: a, y: 0, z: 0, w: 0)
        m.gVector = CIVector(x: a, y: 0, z: 0, w: 0)
        m.bVector = CIVector(x: a, y: 0, z: 0, w: 0)
        m.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        m.biasVector = CIVector(x: 0.5 - a / 2, y: 0.5 - a / 2, z: 0.5 - a / 2, w: 1)
        guard let grey = m.outputImage else { return img }
        let k = max(1, unit * 1.3)
        let sized = grey.transformed(by: CGAffineTransform(scaleX: k, y: k)).cropped(to: e)
        let blend = CIFilter.overlayBlendMode()
        blend.inputImage = sized
        blend.backgroundImage = img
        return (blend.outputImage ?? img).cropped(to: e)
    }

    static func apply(_ preset: FilterPreset, to img: CIImage, unit: CGFloat) -> CIImage {
        switch preset {
        case .none: return img
        case .vivid:
            let f = CIFilter.vibrance()
            f.inputImage = controls(img, saturation: 1.28, contrast: 1.1)
            f.amount = 0.35
            return f.outputImage ?? img
        case .dramatic: return vignette(controls(img, saturation: 0.82, contrast: 1.32, brightness: -0.02), amount: 0.45)
        case .warm: return gains(controls(img, saturation: 1.08), r: 1.14, g: 1.02, b: 0.84)
        case .cool: return gains(controls(img, saturation: 1.04), r: 0.86, g: 1.0, b: 1.15)
        case .mono: return img.applyingFilter("CIPhotoEffectMono")
        case .noir: return img.applyingFilter("CIPhotoEffectNoir")
        case .silver: return img.applyingFilter("CIPhotoEffectTonal")
        case .chrome: return img.applyingFilter("CIPhotoEffectChrome")
        case .fade: return img.applyingFilter("CIPhotoEffectFade")
        case .instant: return img.applyingFilter("CIPhotoEffectInstant")
        case .process: return img.applyingFilter("CIPhotoEffectProcess")
        case .transfer: return img.applyingFilter("CIPhotoEffectTransfer")
        case .sepia:
            let f = CIFilter.sepiaTone()
            f.inputImage = img
            f.intensity = 0.92
            return f.outputImage ?? img
        case .invert: return display(img) { $0.applyingFilter("CIColorInvert") }
        case .poster:
            return display(img) { g in
                let f = CIFilter.colorPosterize()
                f.inputImage = g
                f.levels = 5
                return f.outputImage ?? g
            }
        case .deepFry:
            // The over-cooked meme look: far too much colour, contrast and sharpening, then grit.
            let e = img.extent
            var out = gains(controls(img, saturation: 2.3, contrast: 1.55, brightness: 0.04), r: 1.16, g: 1.0, b: 0.8)
            let f = CIFilter.sharpenLuminance()
            f.inputImage = out.clampedToExtent()
            f.radius = Float(max(1, 2.4 * unit))
            f.sharpness = 2.6
            out = (f.outputImage ?? out).cropped(to: e)
            return grain(out, amount: 0.7, unit: unit)
        }
    }
}

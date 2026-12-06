import Foundation
import AppKit

// MARK: - Colours and fonts

/// A colour in sRGB, plain enough to live in the undo history.
struct RGBA: Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }

    static let white = RGBA(r: 1, g: 1, b: 1)
    static let black = RGBA(r: 0, g: 0, b: 0)
    static let red = RGBA(r: 1, g: 0.23, b: 0.19)
    static let orange = RGBA(r: 1, g: 0.58, b: 0)
    static let yellow = RGBA(r: 1, g: 0.84, b: 0.04)
    static let green = RGBA(r: 0.2, g: 0.84, b: 0.29)
    static let cyan = RGBA(r: 0.2, g: 0.78, b: 0.95)
    static let blue = RGBA(r: 0.04, g: 0.52, b: 1)
    static let purple = RGBA(r: 0.69, g: 0.32, b: 0.87)
    static let pink = RGBA(r: 1, g: 0.22, b: 0.5)

    static let palette: [RGBA] = [.white, .black, .red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink]
    static let paletteNames = ["White", "Black", "Red", "Orange", "Yellow", "Green", "Cyan", "Blue", "Purple", "Pink"]
}

enum FontChoice: String, CaseIterable, Identifiable {
    case impact, arialBlack, helvetica, rounded, futura, avenir, comic, marker, chalk, times, georgia, courier

    var id: String { rawValue }

    var title: String {
        switch self {
        case .impact: return "Impact"
        case .arialBlack: return "Arial Black"
        case .helvetica: return "Helvetica"
        case .rounded: return "Rounded"
        case .futura: return "Futura"
        case .avenir: return "Avenir"
        case .comic: return "Comic Sans"
        case .marker: return "Marker"
        case .chalk: return "Chalkboard"
        case .times: return "Times"
        case .georgia: return "Georgia"
        case .courier: return "Courier"
        }
    }

    private var postScriptNames: [String] {
        switch self {
        case .impact: return ["Impact", "HelveticaNeue-CondensedBlack"]
        case .arialBlack: return ["Arial-Black", "Arial-BoldMT"]
        case .helvetica: return ["HelveticaNeue-Bold", "Helvetica-Bold"]
        case .rounded: return []
        case .futura: return ["Futura-Bold", "Futura-Medium"]
        case .avenir: return ["AvenirNext-Heavy", "Avenir-Black"]
        case .comic: return ["ComicSansMS-Bold", "ComicSansMS"]
        case .marker: return ["MarkerFelt-Wide", "MarkerFelt-Thin"]
        case .chalk: return ["ChalkboardSE-Bold", "Chalkboard-Bold"]
        case .times: return ["TimesNewRomanPS-BoldMT", "Times-Bold"]
        case .georgia: return ["Georgia-Bold"]
        case .courier: return ["Courier-Bold", "CourierNewPS-BoldMT"]
        }
    }

    func font(size: CGFloat) -> NSFont {
        for name in postScriptNames {
            if let f = NSFont(name: name, size: size) { return f }
        }
        if self == .rounded, let d = NSFont.systemFont(ofSize: size, weight: .heavy).fontDescriptor.withDesign(.rounded),
           let f = NSFont(descriptor: d, size: size) { return f }
        return NSFont.systemFont(ofSize: size, weight: .heavy)
    }
}

// MARK: - Adjustments

enum AdjustGroup: String, CaseIterable {
    case light = "Light"
    case color = "Colour"
    case detail = "Detail"
    case effects = "Effects"
}

enum AdjustKey: String, CaseIterable, Identifiable {
    case exposure, brightness, contrast, highlights, shadows, blackPoint
    case saturation, vibrance, warmth, tint
    case sharpness, definition, noise
    case vignette, grain, fade

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exposure: return "Exposure"
        case .brightness: return "Brightness"
        case .contrast: return "Contrast"
        case .highlights: return "Highlights"
        case .shadows: return "Shadows"
        case .blackPoint: return "Black Point"
        case .saturation: return "Saturation"
        case .vibrance: return "Vibrance"
        case .warmth: return "Warmth"
        case .tint: return "Tint"
        case .sharpness: return "Sharpness"
        case .definition: return "Definition"
        case .noise: return "Noise Reduction"
        case .vignette: return "Vignette"
        case .grain: return "Grain"
        case .fade: return "Fade"
        }
    }

    var symbol: String {
        switch self {
        case .exposure: return "plusminus.circle"
        case .brightness: return "sun.max"
        case .contrast: return "circle.lefthalf.filled"
        case .highlights: return "circle.tophalf.filled"
        case .shadows: return "circle.bottomhalf.filled"
        case .blackPoint: return "circle.fill"
        case .saturation: return "drop.halffull"
        case .vibrance: return "sparkles"
        case .warmth: return "thermometer.medium"
        case .tint: return "eyedropper.halffull"
        case .sharpness: return "triangle"
        case .definition: return "square.stack.3d.down.right"
        case .noise: return "circle.dotted"
        case .vignette: return "smallcircle.filled.circle"
        case .grain: return "circle.grid.3x3"
        case .fade: return "circle.dashed"
        }
    }

    var group: AdjustGroup {
        switch self {
        case .exposure, .brightness, .contrast, .highlights, .shadows, .blackPoint: return .light
        case .saturation, .vibrance, .warmth, .tint: return .color
        case .sharpness, .definition, .noise: return .detail
        case .vignette, .grain, .fade: return .effects
        }
    }

    /// Two-sided sliders run −1…1 around a neutral middle; the rest run 0…1.
    var bipolar: Bool {
        switch self {
        case .sharpness, .definition, .noise, .grain, .fade: return false
        default: return true
        }
    }

    var range: ClosedRange<Double> { bipolar ? -1...1 : 0...1 }
}

enum FilterPreset: String, CaseIterable, Identifiable {
    case none, vivid, dramatic, warm, cool, mono, noir, silver, chrome, fade, instant, process, transfer, sepia, invert, poster, deepFry

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Original"
        case .vivid: return "Vivid"
        case .dramatic: return "Dramatic"
        case .warm: return "Warm"
        case .cool: return "Cool"
        case .mono: return "Mono"
        case .noir: return "Noir"
        case .silver: return "Silver"
        case .chrome: return "Chrome"
        case .fade: return "Fade"
        case .instant: return "Instant"
        case .process: return "Process"
        case .transfer: return "Transfer"
        case .sepia: return "Sepia"
        case .invert: return "Invert"
        case .poster: return "Poster"
        case .deepFry: return "Deep Fry"
        }
    }
}

enum AspectChoice: String, CaseIterable, Identifiable {
    case free, original, square, r4x3, r3x2, r16x9, r5x4, r7x5, r2x1

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: return "Free"
        case .original: return "Original"
        case .square: return "Square"
        case .r4x3: return "4 : 3"
        case .r3x2: return "3 : 2"
        case .r16x9: return "16 : 9"
        case .r5x4: return "5 : 4"
        case .r7x5: return "7 : 5"
        case .r2x1: return "2 : 1"
        }
    }

    /// Width over height in landscape, nil when unconstrained or taken from the photo.
    var landscape: Double? {
        switch self {
        case .free, .original: return nil
        case .square: return 1
        case .r4x3: return 4.0 / 3
        case .r3x2: return 3.0 / 2
        case .r16x9: return 16.0 / 9
        case .r5x4: return 5.0 / 4
        case .r7x5: return 7.0 / 5
        case .r2x1: return 2
        }
    }
}

// MARK: - Markup

enum MarkKind: String, CaseIterable {
    case pen, highlighter, line, arrow, rect, ellipse, text, blur, pixelate

    var isStroke: Bool { self == .pen || self == .highlighter }
    var isBox: Bool { self == .rect || self == .ellipse || self == .blur || self == .pixelate }
    var isRedaction: Bool { self == .blur || self == .pixelate }
    var hasTwoPoints: Bool { self == .line || self == .arrow || isBox }
}

/// Something drawn on top of the photo. Positions are fractions of the canvas (the photo after rotating and
/// straightening, before cropping), measured from the top-left, so they stay on the same spot of the photo
/// whatever size it is shown or saved at. Sizes are fractions of the canvas's short side.
struct Annotation: Identifiable, Equatable {
    var id = UUID()
    var kind: MarkKind
    var points: [CGPoint]
    var color = RGBA.red
    var width = 0.008               // stroke width; for blur and pixelate, the strength (1 = normal)
    var filled = false
    var text = ""
    var font = FontChoice.impact
    var size = 0.09
    var outline = true
    var boxed = false
    var uppercase = true
    var wrap = 0.9                  // wrap width as a fraction of the canvas width
    var rotation = 0.0              // degrees, text only
}

/// A band of text above or below the picture, the way captioned memes are laid out.
struct Caption: Equatable {
    var text = ""
    var top = true
    var dark = false
    var font = FontChoice.helvetica
    var size = 0.045                // of the picture's width
}

// MARK: - The whole edit

struct EditState: Equatable {
    var adjust: [AdjustKey: Double] = [:]
    var auto = false
    var filter = FilterPreset.none
    var filterAmount = 1.0

    var turns = 0                   // quarter turns clockwise
    var flipH = false
    var flipV = false
    var straighten = 0.0            // degrees, −45…45
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
    var aspect = AspectChoice.free
    var portrait = false

    var annotations: [Annotation] = []
    var caption: Caption?

    func value(_ k: AdjustKey) -> Double { adjust[k] ?? 0 }

    var hasCrop: Bool { crop.width < 0.9995 || crop.height < 0.9995 }
    var hasGeometry: Bool { turns % 4 != 0 || flipH || flipV || abs(straighten) > 0.01 || hasCrop }
    var hasLook: Bool { auto || filter != .none || adjust.values.contains { abs($0) > 0.0005 } }
    var hasOverlay: Bool { !annotations.isEmpty || !(caption?.text.isEmpty ?? true) }
    var isIdentity: Bool { !hasGeometry && !hasLook && !hasOverlay }

    // MARK: Geometry changes that keep the crop and the markup on the same part of the photo

    mutating func rotate(clockwise: Bool) {
        turns = ((turns + (clockwise ? 1 : 3)) % 4 + 4) % 4
        swap(&flipH, &flipV)
        func map(_ p: CGPoint) -> CGPoint { clockwise ? CGPoint(x: 1 - p.y, y: p.x) : CGPoint(x: p.y, y: 1 - p.x) }
        let a = map(CGPoint(x: crop.minX, y: crop.minY)), b = map(CGPoint(x: crop.maxX, y: crop.maxY))
        crop = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        for i in annotations.indices { annotations[i].points = annotations[i].points.map(map) }
        portrait.toggle()
    }

    mutating func flip(horizontal: Bool) {
        if horizontal { flipH.toggle() } else { flipV.toggle() }
        straighten = -straighten
        func map(_ p: CGPoint) -> CGPoint { horizontal ? CGPoint(x: 1 - p.x, y: p.y) : CGPoint(x: p.x, y: 1 - p.y) }
        crop = horizontal ? CGRect(x: 1 - crop.maxX, y: crop.minY, width: crop.width, height: crop.height)
                          : CGRect(x: crop.minX, y: 1 - crop.maxY, width: crop.width, height: crop.height)
        for i in annotations.indices {
            annotations[i].points = annotations[i].points.map(map)
            annotations[i].rotation = -annotations[i].rotation
        }
    }
}

// MARK: - Sizes

enum EditGeometry {
    /// The canvas in pixels: the source after quarter turns, shrunk to the largest upright rectangle of the
    /// same shape that fits inside it once it has been straightened.
    static func canvasSize(source: CGSize, turns: Int, straighten: Double) -> CGSize {
        let odd = ((turns % 4) + 4) % 4 % 2 == 1
        let w = odd ? source.height : source.width, h = odd ? source.width : source.height
        let k = inscribedScale(width: w, height: h, degrees: straighten)
        return CGSize(width: w * k, height: h * k)
    }

    static func inscribedScale(width w: CGFloat, height h: CGFloat, degrees: Double) -> CGFloat {
        let t = abs(degrees) * .pi / 180
        guard t > 0.0001, w > 0, h > 0 else { return 1 }
        let c = CGFloat(cos(t)), s = CGFloat(sin(t))
        return min(w / (w * c + h * s), h / (w * s + h * c))
    }

    /// The crop's shape (width over height in pixels) for a choice, nil when free.
    static func ratio(_ choice: AspectChoice, portrait: Bool, canvas: CGSize) -> Double? {
        switch choice {
        case .free: return nil
        case .original: return Double(canvas.width / max(canvas.height, 1))
        default:
            guard let r = choice.landscape else { return nil }
            return portrait ? 1 / r : r
        }
    }

    /// The largest crop of a given shape around the current one's centre that stays on the canvas.
    static func fit(crop: CGRect, ratio: Double, canvas: CGSize) -> CGRect {
        let rn = CGFloat(ratio) * canvas.height / max(canvas.width, 1)        // in normalised units
        var w = max(crop.width, 0.05), h = w / rn
        if h > 1 { h = 1; w = h * rn }
        if w > 1 { w = 1; h = w / rn }
        var x = crop.midX - w / 2, y = crop.midY - h / 2
        x = min(max(0, x), 1 - w)
        y = min(max(0, y), 1 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

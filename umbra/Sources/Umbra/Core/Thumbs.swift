import Foundation
import AppKit
import ImageIO
import AVFoundation
import CryptoKit
import UniformTypeIdentifiers

final class CGImageBox {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

/// Thumbnail and preview pipeline: ImageIO off the main thread, memory cache + disk cache.
final class Thumbs: @unchecked Sendable {
    static let shared = Thumbs()

    enum Tier: Int {
        case small = 360
        case large = 960

        /// Picks the tier for a cell whose longest side is `points` on a 2x display.
        static func forCell(_ size: CGSize, scale: CGFloat = 2) -> Tier {
            max(size.width, size.height) * scale <= 400 ? .small : .large
        }
    }

    private let mem = NSCache<NSString, CGImageBox>()
    private let previews = NSCache<NSString, CGImageBox>()
    private let queue = OperationQueue()
    private let previewQueue = OperationQueue()
    private(set) var dir: URL

    private init() {
        mem.totalCostLimit = 360 << 20
        previews.totalCostLimit = 900 << 20
        queue.maxConcurrentOperationCount = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 2))
        queue.qualityOfService = .userInitiated
        previewQueue.maxConcurrentOperationCount = 3
        previewQueue.qualityOfService = .userInteractive
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = caches.appendingPathComponent("com.funworkspace.umbra/thumbs", isDirectory: true)
        for t in ["360", "960"] {
            try? FileManager.default.createDirectory(at: dir.appendingPathComponent(t), withIntermediateDirectories: true)
        }
    }

    // MARK: Keys

    private func key(_ item: MediaItem, _ suffix: String) -> String { "\(item.cacheKey)|\(item.rotation)|\(suffix)" }

    private func diskURL(_ key: String, _ tier: Tier) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(tier.rawValue)/\(digest).jpg")
    }

    // MARK: Thumbnails

    /// Memory-only lookup, safe to call while building views.
    func cached(_ item: MediaItem, _ tier: Tier) -> CGImage? {
        mem.object(forKey: key(item, "\(tier.rawValue)") as NSString)?.image
    }

    /// Best thumbnail already in memory, any tier.
    func anyCached(_ item: MediaItem) -> CGImage? {
        cached(item, .large) ?? cached(item, .small)
    }

    func load(_ item: MediaItem, _ tier: Tier) async -> CGImage? {
        let k = key(item, "\(tier.rawValue)")
        if let hit = mem.object(forKey: k as NSString) { return hit.image }
        let flag = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
                queue.addOperation {
                    if flag.cancelled { cont.resume(returning: nil); return }
                    cont.resume(returning: self.produce(item, tier, key: k))
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }

    private func produce(_ item: MediaItem, _ tier: Tier, key k: String) -> CGImage? {
        if let hit = mem.object(forKey: k as NSString) { return hit.image }
        let file = diskURL(k, tier)
        if let img = Thumbs.decode(file) {
            store(img, k, in: mem)
            return img
        }
        guard var img = Thumbs.render(item.url, kind: item.kind, maxPixel: tier.rawValue) else { return nil }
        if item.rotation != 0 { img = Thumbs.rotate(img, quarterTurns: item.rotation) ?? img }
        Thumbs.write(img, to: file)
        store(img, k, in: mem)
        return img
    }

    // MARK: Previews (viewer / slideshow)

    func cachedPreview(_ item: MediaItem, maxPixel: Int) -> CGImage? {
        previews.object(forKey: key(item, "p\(maxPixel)") as NSString)?.image
    }

    /// A screen-sized (or larger) decode of the original. Never upscales.
    func preview(_ item: MediaItem, maxPixel: Int) async -> CGImage? {
        let k = key(item, "p\(maxPixel)")
        if let hit = previews.object(forKey: k as NSString) { return hit.image }
        let flag = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<CGImage?, Never>) in
                previewQueue.addOperation {
                    if flag.cancelled { cont.resume(returning: nil); return }
                    if let hit = self.previews.object(forKey: k as NSString) { cont.resume(returning: hit.image); return }
                    var img = Thumbs.render(item.url, kind: item.kind, maxPixel: maxPixel)
                    if let i = img, item.rotation != 0 { img = Thumbs.rotate(i, quarterTurns: item.rotation) ?? i }
                    if let img { self.store(img, k, in: self.previews) }
                    cont.resume(returning: img)
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }

    private func store(_ img: CGImage, _ k: String, in cache: NSCache<NSString, CGImageBox>) {
        cache.setObject(CGImageBox(img), forKey: k as NSString, cost: img.bytesPerRow * img.height)
    }

    func clearMemory() {
        mem.removeAllObjects()
        previews.removeAllObjects()
    }

    /// Removes every cached picture of one item, in memory and on disk (it was locked away).
    func forget(_ item: MediaItem) {
        previews.removeAllObjects()
        var copy = item
        for r in 0..<4 {
            copy.rotation = r
            for tier in [Tier.small, .large] {
                let k = key(copy, "\(tier.rawValue)")
                mem.removeObject(forKey: k as NSString)
                try? FileManager.default.removeItem(at: diskURL(k, tier))
            }
        }
    }

    static func jpeg(_ img: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    func clearDisk() {
        clearMemory()
        for t in ["360", "960"] {
            let d = dir.appendingPathComponent(t)
            try? FileManager.default.removeItem(at: d)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }

    var diskUsage: Int64 {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in en { total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return total
    }

    // MARK: Decoding

    static func render(_ url: URL, kind: MediaKind, maxPixel: Int) -> CGImage? {
        kind.isVideo ? videoFrame(url, maxPixel: maxPixel) : imageThumb(url, maxPixel: maxPixel)
    }

    static func imageThumb(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func videoFrame(_ url: URL, maxPixel: Int) -> CGImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        for t in [0.6, 0.0] {
            // Runs on a background queue, so waiting for the frame here is fine.
            final class Box: @unchecked Sendable { var image: CGImage? }
            let box = Box()
            let done = DispatchSemaphore(value: 0)
            gen.generateCGImageAsynchronously(for: CMTime(seconds: t, preferredTimescale: 600)) { image, _, _ in
                box.image = image
                done.signal()
            }
            if done.wait(timeout: .now() + 8) == .success, let img = box.image { return img }
        }
        return nil
    }

    static func decode(_ file: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func write(_ img: CGImage, to file: URL) {
        guard let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    /// Clockwise quarter turns.
    static func rotate(_ img: CGImage, quarterTurns q: Int) -> CGImage? {
        let q = ((q % 4) + 4) % 4
        if q == 0 { return img }
        let w = img.width, h = img.height
        let (nw, nh) = q % 2 == 0 ? (w, h) : (h, w)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: CGFloat(nw) / 2, y: CGFloat(nh) / 2)
        ctx.rotate(by: -CGFloat(q) * .pi / 2)
        ctx.draw(img, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return ctx.makeImage()
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var cancelled: Bool {
            lock.lock(); defer { lock.unlock() }
            return value
        }
        func cancel() {
            lock.lock(); value = true; lock.unlock()
        }
    }
}

// MARK: - Details for the info panel

struct MediaDetails {
    var rows: [(String, String)] = []
    var exposure: [(String, String)] = []       // symbol, value chips
    var latitude: Double?
    var longitude: Double?

    static func load(_ item: MediaItem) -> MediaDetails {
        var d = MediaDetails()
        let size = item.displaySize
        let mp = Double(item.pixelWidth * item.pixelHeight) / 1_000_000
        d.rows.append(("Dimensions", "\(Int(size.width)) × \(Int(size.height))" + (mp >= 0.1 && !item.kind.isVideo ? String(format: "  ·  %.1f MP", mp) : "")))
        d.rows.append(("Size", Fmt.bytes(item.fileSize)))
        d.rows.append(("Kind", item.url.pathExtension.uppercased() + (item.kind.isVideo ? " video" : item.kind == .raw ? " raw" : " image")))
        if item.kind.isVideo {
            d.rows.append(("Duration", Fmt.duration(item.duration)))
            return d
        }
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(item.url as CFURL, opts),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [CFString: Any] else { return d }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces)
        let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
        if let model {
            let full = (make != nil && !model.lowercased().hasPrefix(make!.lowercased().prefix(4))) ? "\(make!) \(model)" : model
            d.rows.append(("Camera", full))
        }
        if let lens = exif[kCGImagePropertyExifLensModel] as? String, !lens.isEmpty { d.rows.append(("Lens", lens)) }
        if let f = (exif[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue {
            d.exposure.append(("camera.metering.center.weighted", String(format: "%g mm", (f * 10).rounded() / 10)))
        }
        if let a = (exif[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue {
            d.exposure.append(("camera.aperture", String(format: "ƒ/%g", a)))
        }
        if let t = (exif[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue, t > 0 {
            d.exposure.append(("timer", t >= 1 ? String(format: "%g s", t) : "1/\(Int((1 / t).rounded())) s"))
        }
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first {
            d.exposure.append(("circle.lefthalf.filled", "ISO \(iso.intValue)"))
        }
        if let profile = props[kCGImagePropertyProfileName] as? String { d.rows.append(("Color", profile)) }
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let lat = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
           let lon = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue {
            d.latitude = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -lat : lat
            d.longitude = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lon : lon
        }
        return d
    }
}

/// 64-bin RGB histogram, each channel normalised to 0...1.
struct Histogram: Equatable {
    var r = [CGFloat](repeating: 0, count: 64)
    var g = [CGFloat](repeating: 0, count: 64)
    var b = [CGFloat](repeating: 0, count: 64)

    static func compute(_ image: CGImage) -> Histogram? {
        let w = 96, h = 96
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = { ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)); return ctx.data }()
        else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var hist = Histogram()
        for i in 0..<(w * h) {
            hist.r[Int(px[i * 4]) >> 2] += 1
            hist.g[Int(px[i * 4 + 1]) >> 2] += 1
            hist.b[Int(px[i * 4 + 2]) >> 2] += 1
        }
        // Normalise against a high percentile so one spike (pure black sky) doesn't flatten everything else.
        let all = (hist.r + hist.g + hist.b).sorted()
        let peak = max(all[Int(Double(all.count) * 0.97)], 1)
        hist.r = hist.r.map { min($0 / peak, 1) }
        hist.g = hist.g.map { min($0 / peak, 1) }
        hist.b = hist.b.map { min($0 / peak, 1) }
        return hist
    }
}

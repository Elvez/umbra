import Foundation
import ImageIO
import AVFoundation

/// One cached metadata row per media file (persisted in `.umbra/index.json`).
struct IndexEntry: Codable, Equatable {
    var rel: String
    var size: Int64
    var mtime: Double
    var w: Int
    var h: Int
    var date: Double
    var added: Double
    var dur: Double
    var kind: String
    var camera: String?
}

enum Scanner {
    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "webp", "avif", "jp2"]
    static let rawExts: Set<String> = ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "srw", "pef"]
    static let videoExts: Set<String> = ["mov", "mp4", "m4v", "3gp"]

    static func kind(forExtension ext: String) -> MediaKind? {
        let e = ext.lowercased()
        if e == "gif" { return .gif }
        if imageExts.contains(e) { return .photo }
        if rawExts.contains(e) { return .raw }
        if videoExts.contains(e) { return .video }
        return nil
    }

    static func isMedia(_ url: URL) -> Bool { kind(forExtension: url.pathExtension) != nil }

    struct Found {
        var rel: String
        var url: URL
        var kind: MediaKind
        var size: Int64
        var mtime: Double
        var created: Date
        var added: Date
    }

    struct Result {
        var entries: [IndexEntry]
        var folders: [String]
        var probed: Int
    }

    /// Walks the library folder. Hidden files (including our own `.umbra`) and packages are skipped.
    static func enumerate(root: URL) -> (files: [Found], folders: [String]) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return ([], []) }
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var files: [Found] = []
        var folders: [String] = []
        let keySet = Set(keys)
        for case let url as URL in en {
            let path = url.path
            guard path.hasPrefix(base) else { continue }
            let rel = String(path.dropFirst(base.count))
            guard let v = try? url.resourceValues(forKeys: keySet) else { continue }
            if v.isDirectory == true {
                folders.append(rel)
                continue
            }
            guard let kind = kind(forExtension: url.pathExtension) else { continue }
            let m = v.contentModificationDate ?? Date()
            let c = v.creationDate ?? m
            files.append(Found(rel: rel, url: url, kind: kind, size: Int64(v.fileSize ?? 0),
                               mtime: m.timeIntervalSince1970, created: c, added: v.addedToDirectoryDate ?? c))
        }
        return (files, folders)
    }

    /// Full scan: reuses cached rows for unchanged files and probes the rest in parallel.
    static func scan(root: URL, cache: [String: IndexEntry], progress: @escaping @Sendable (Int, Int) -> Void) async -> Result {
        let (files, folders) = enumerate(root: root)
        var entries = [IndexEntry?](repeating: nil, count: files.count)
        var pending: [Int] = []
        for (i, f) in files.enumerated() {
            if let c = cache[f.rel], c.size == f.size, abs(c.mtime - f.mtime) < 0.002, c.w > 0 {
                var e = c
                e.added = f.added.timeIntervalSince1970
                entries[i] = e
            } else {
                pending.append(i)
            }
        }
        if !pending.isEmpty {
            let total = pending.count
            let counter = Counter()
            let workers = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 1))
            progress(0, total)
            let jobs = pending
            await withTaskGroup(of: [(Int, IndexEntry)].self) { group in
                for w in 0..<workers {
                    group.addTask {
                        var out: [(Int, IndexEntry)] = []
                        var k = w
                        while k < jobs.count {
                            let i = jobs[k]
                            out.append((i, await probe(files[i])))
                            let n = counter.increment()
                            if n % 20 == 0 || n == total { progress(n, total) }
                            k += workers
                        }
                        return out
                    }
                }
                for await part in group {
                    for (i, e) in part { entries[i] = e }
                }
            }
        }
        return Result(entries: entries.compactMap { $0 }, folders: folders, probed: pending.count)
    }

    static func probe(_ f: Found) async -> IndexEntry {
        var e = IndexEntry(rel: f.rel, size: f.size, mtime: f.mtime, w: 0, h: 0,
                           date: f.created.timeIntervalSince1970, added: f.added.timeIntervalSince1970,
                           dur: 0, kind: f.kind.rawValue, camera: nil)
        if f.kind == .video {
            let asset = AVURLAsset(url: f.url)
            if let d = try? await asset.load(.duration), d.isNumeric { e.dur = d.seconds }
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (size, tf) = try? await track.load(.naturalSize, .preferredTransform) {
                let r = CGRect(origin: .zero, size: size).applying(tf)
                e.w = Int(abs(r.width).rounded())
                e.h = Int(abs(r.height).rounded())
            }
            if let item = try? await asset.load(.creationDate), let d = try? await item.load(.dateValue) {
                e.date = d.timeIntervalSince1970
            }
        } else {
            let opts = [kCGImageSourceShouldCache: false] as CFDictionary
            if let src = CGImageSourceCreateWithURL(f.url as CFURL, opts),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, opts) as? [CFString: Any] {
                var w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                var h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                let o = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                if o >= 5 { swap(&w, &h) }
                e.w = w
                e.h = h
                let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
                let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
                let stamp = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
                    ?? (exif?[kCGImagePropertyExifDateTimeDigitized] as? String)
                    ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
                if let stamp, let d = parseExifDate(stamp) { e.date = d.timeIntervalSince1970 }
                if let model = tiff?[kCGImagePropertyTIFFModel] as? String {
                    e.camera = model.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        if e.w <= 0 || e.h <= 0 { e.w = 4; e.h = 3 }
        return e
    }

    /// "yyyy:MM:dd HH:mm:ss" in local time, as cameras write it.
    static func parseExifDate(_ s: String) -> Date? {
        let parts = s.split(whereSeparator: { $0 == ":" || $0 == " " || $0 == "-" || $0 == "T" }).compactMap { Int($0.prefix(4)) }
        guard parts.count >= 3, parts[0] > 1900 else { return nil }
        var c = DateComponents()
        c.year = parts[0]; c.month = parts[1]; c.day = parts[2]
        c.hour = parts.count > 3 ? parts[3] : 12
        c.minute = parts.count > 4 ? parts[4] : 0
        c.second = parts.count > 5 ? parts[5] : 0
        return Calendar.current.date(from: c)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func increment() -> Int {
            lock.lock(); defer { lock.unlock() }
            n += 1
            return n
        }
    }
}

/// Watches the library folder (recursively) and reports changes made outside the app.
final class FSWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void

    init(url: URL, onChange: @escaping () -> Void) {
        self.onChange = onChange
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FSWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            // Our own bookkeeping lives in `.umbra`; ignore it so we never trigger ourselves.
            if count > 0 && (list.isEmpty || list.contains(where: { !$0.contains("/.umbra") })) {
                watcher.onChange()
            }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(nil, callback, &ctx, [url.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
            FSEventStreamStart(stream)
        }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}

import Foundation
import CoreGraphics

// MARK: - Media

enum MediaKind: String, Codable {
    case photo, video, gif, raw

    var isVideo: Bool { self == .video }
}

/// One file in the library. `id` is its path relative to the library root.
struct MediaItem: Identifiable, Hashable {
    let id: String
    var url: URL
    var name: String
    var folder: String          // relative directory, "" for the library root
    var kind: MediaKind
    var pixelWidth: Int
    var pixelHeight: Int
    var date: Date              // capture date (EXIF) or file creation date
    var added: Date
    var fileSize: Int64
    var mtime: Double
    var duration: Double        // seconds, videos only
    var camera: String?
    var favorite: Bool = false
    var rating: Int = 0
    var rotation: Int = 0       // quarter turns clockwise, 0...3 (view-only, never written to the file)

    /// Aspect ratio as displayed (after the user's rotation).
    var aspect: CGFloat {
        let w = CGFloat(max(pixelWidth, 1)), h = CGFloat(max(pixelHeight, 1))
        return rotation % 2 == 0 ? w / h : h / w
    }

    /// Stable across moves between folders: used for the thumbnail cache.
    var cacheKey: String { "\(fileSize)-\(Int(mtime * 1000))-\(name)" }

    var displaySize: CGSize {
        rotation % 2 == 0 ? CGSize(width: pixelWidth, height: pixelHeight) : CGSize(width: pixelHeight, height: pixelWidth)
    }
}

// MARK: - Albums (real folders inside the library)

struct Album: Identifiable, Hashable {
    let id: String              // relative folder path, e.g. "Family/Birthdays"
    var name: String
    var children: [Album]
    var directCount: Int
    var totalCount: Int
    var coverID: String?
    var newest: Date?
    var oldest: Date?

    var parentID: String { (id as NSString).deletingLastPathComponent }
    var depth: Int { id.split(separator: "/").count - 1 }
}

// MARK: - Navigation

enum Destination: Hashable {
    case all
    case favorites
    case videos
    case recents
    case albums
    case album(String)

    var title: String {
        switch self {
        case .all: return "Library"
        case .favorites: return "Favorites"
        case .videos: return "Videos"
        case .recents: return "Recently Added"
        case .albums: return "Albums"
        case .album(let p): return (p as NSString).lastPathComponent
        }
    }

    var symbol: String {
        switch self {
        case .all: return "photo.on.rectangle.angled"
        case .favorites: return "heart"
        case .videos: return "play.rectangle"
        case .recents: return "clock"
        case .albums: return "rectangle.stack"
        case .album: return "rectangle.stack"
        }
    }

    var storageKey: String {
        switch self {
        case .all: return "all"
        case .favorites: return "favorites"
        case .videos: return "videos"
        case .recents: return "recents"
        case .albums: return "albums"
        case .album(let p): return "album:" + p
        }
    }

    init(storageKey: String) {
        switch storageKey {
        case "favorites": self = .favorites
        case "videos": self = .videos
        case "recents": self = .recents
        case "albums": self = .albums
        default:
            if storageKey.hasPrefix("album:") { self = .album(String(storageKey.dropFirst(6))) } else { self = .all }
        }
    }
}

// MARK: - View options

enum SortMode: String, Codable, CaseIterable, Identifiable {
    case dateNewest, dateOldest, added, name, size
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dateNewest: return "Newest First"
        case .dateOldest: return "Oldest First"
        case .added: return "Recently Added"
        case .name: return "Name"
        case .size: return "File Size"
        }
    }
}

enum GroupMode: String, Codable, CaseIterable, Identifiable {
    case none, day, month, year
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "No Grouping"
        case .day: return "Days"
        case .month: return "Months"
        case .year: return "Years"
        }
    }
}

enum LayoutStyle: String, Codable, CaseIterable, Identifiable {
    case justified, square
    var id: String { rawValue }
    var title: String { self == .justified ? "Justified" : "Square Grid" }
}

enum KindFilter: String, Codable, CaseIterable, Identifiable {
    case all, photos, videos
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "All Media"
        case .photos: return "Photos Only"
        case .videos: return "Videos Only"
        }
    }
}

enum SlideTransition: String, Codable, CaseIterable, Identifiable {
    case kenBurns, crossfade, slide
    var id: String { rawValue }
    var title: String {
        switch self {
        case .kenBurns: return "Ken Burns"
        case .crossfade: return "Crossfade"
        case .slide: return "Slide"
        }
    }
}

enum AccentChoice: String, Codable, CaseIterable, Identifiable {
    case blue, indigo, purple, pink, red, orange, yellow, green, mint, white
    var id: String { rawValue }
}

/// A date-grouped run of items in the grid.
struct GridSection: Hashable {
    var title: String
    var subtitle: String
    var range: Range<Int>
}

// MARK: - Formatting helpers

enum Fmt {
    static let day: DateFormatter = make("EEEE, d MMMM yyyy")
    static let dayShort: DateFormatter = make("d MMM yyyy")
    static let month: DateFormatter = make("MMMM yyyy")
    static let year: DateFormatter = make("yyyy")
    static let time: DateFormatter = make("HH:mm")
    static let full: DateFormatter = make("d MMMM yyyy 'at' HH:mm")
    static let weekday: DateFormatter = make("EEEE")
    static let monthName: DateFormatter = make("MMMM")

    private static func make(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.dateFormat = f
        return d
    }

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func duration(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    static func count(_ n: Int, _ noun: String) -> String {
        "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")"
    }

    static func range(_ a: Date?, _ b: Date?) -> String {
        guard let a, let b else { return "" }
        let lo = min(a, b), hi = max(a, b)
        let cal = Calendar.current
        if cal.isDate(lo, inSameDayAs: hi) { return dayShort.string(from: lo) }
        if cal.component(.year, from: lo) == cal.component(.year, from: hi) {
            if cal.component(.month, from: lo) == cal.component(.month, from: hi) {
                return "\(cal.component(.day, from: lo))–\(dayShort.string(from: hi))"
            }
            let f = DateFormatter(); f.dateFormat = "d MMM"
            return "\(f.string(from: lo)) – \(dayShort.string(from: hi))"
        }
        return "\(year.string(from: lo)) – \(year.string(from: hi))"
    }
}

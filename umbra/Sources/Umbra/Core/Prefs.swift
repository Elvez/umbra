import Foundation
import Observation

/// Everything the user can tune. Stored as one JSON blob in UserDefaults.
struct Settings: Codable, Equatable {
    var libraryPath: String? = nil
    var recentLibraries: [String] = []
    var lastDestination: String = "all"

    var accent: AccentChoice = .blue
    var rowHeight: Double = 168          // thumbnail size (target row height in points)
    var gap: Double = 3
    var cornerRadius: Double = 3
    var layout: LayoutStyle = .justified
    var sort: SortMode = .dateNewest
    var group: GroupMode = .day
    var sidebarVisible: Bool = true
    var infoVisible: Bool = false
    var showFilenames: Bool = false

    var filmstrip: Bool = true
    var ambientGlow: Bool = true
    var autoplayVideo: Bool = true
    var wheelZooms: Bool = true          // mouse wheel zooms in the viewer (Picasa style)

    var slideInterval: Double = 4
    var slideTransition: SlideTransition = .kenBurns
    var slideShuffle: Bool = false
    var slideFullscreen: Bool = true

    // Privacy. The password itself lives with the library, never here.
    var autoLockMinutes: Int = 5         // 0 = never
    var lockOnSleep: Bool = true         // sleep, screen lock, screen saver
    var touchID: Bool = false
    var coverInBackground: Bool = false  // hide the window's contents while another app is in front
    var hideFromCapture: Bool = false    // leave the window out of screenshots and screen sharing
    var stripLocation: Bool = false      // photos leave Umbra without their GPS data

    static let minRow: Double = 64
    static let maxRow: Double = 420

    init() {}

    // Tolerant decoding: unknown / missing keys fall back to defaults so old settings never break a launch.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? d }
        let d = Settings()
        libraryPath = get(.libraryPath, d.libraryPath)
        recentLibraries = get(.recentLibraries, d.recentLibraries)
        lastDestination = get(.lastDestination, d.lastDestination)
        accent = get(.accent, d.accent)
        rowHeight = get(.rowHeight, d.rowHeight)
        gap = get(.gap, d.gap)
        cornerRadius = get(.cornerRadius, d.cornerRadius)
        layout = get(.layout, d.layout)
        sort = get(.sort, d.sort)
        group = get(.group, d.group)
        sidebarVisible = get(.sidebarVisible, d.sidebarVisible)
        infoVisible = get(.infoVisible, d.infoVisible)
        showFilenames = get(.showFilenames, d.showFilenames)
        filmstrip = get(.filmstrip, d.filmstrip)
        ambientGlow = get(.ambientGlow, d.ambientGlow)
        autoplayVideo = get(.autoplayVideo, d.autoplayVideo)
        wheelZooms = get(.wheelZooms, d.wheelZooms)
        slideInterval = get(.slideInterval, d.slideInterval)
        slideTransition = get(.slideTransition, d.slideTransition)
        slideShuffle = get(.slideShuffle, d.slideShuffle)
        slideFullscreen = get(.slideFullscreen, d.slideFullscreen)
        autoLockMinutes = get(.autoLockMinutes, d.autoLockMinutes)
        lockOnSleep = get(.lockOnSleep, d.lockOnSleep)
        touchID = get(.touchID, d.touchID)
        coverInBackground = get(.coverInBackground, d.coverInBackground)
        hideFromCapture = get(.hideFromCapture, d.hideFromCapture)
        stripLocation = get(.stripLocation, d.stripLocation)
    }
}

@Observable
final class Prefs {
    var s: Settings

    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private var lastSaved: Settings
    private static let key = "settings.v1"

    /// Test runs use their own defaults domain so they never leak into the real app's state.
    init(suite: String? = nil, reset: Bool = false) {
        let defaults = suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        if reset { defaults.removeObject(forKey: Prefs.key) }
        var initial = Settings()
        if let data = defaults.data(forKey: Prefs.key), let decoded = try? JSONDecoder().decode(Settings.self, from: data) {
            initial = decoded
        }
        store = defaults
        lastSaved = initial
        s = initial
    }

    func saveIfNeeded() {
        guard s != lastSaved else { return }
        lastSaved = s
        if let data = try? JSONEncoder().encode(s) { store.set(data, forKey: Prefs.key) }
    }

    func rememberLibrary(_ path: String) {
        s.libraryPath = path
        s.recentLibraries.removeAll { $0 == path }
        s.recentLibraries.insert(path, at: 0)
        if s.recentLibraries.count > 6 { s.recentLibraries.removeLast(s.recentLibraries.count - 6) }
        saveIfNeeded()
    }
}

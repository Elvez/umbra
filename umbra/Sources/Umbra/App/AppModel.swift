import SwiftUI
import CryptoKit
import AppKit
import AVFoundation
import Observation

enum FocusArea { case sidebar, content }

enum Modal: Equatable { case palette, albumPicker, prompt, confirm, shortcuts, settings, password }

struct Prompt {
    var title: String
    var message: String
    var placeholder: String
    var confirmTitle: String
    /// Returns an error message to keep the prompt open, or nil when done.
    var onSubmit: (String) -> String?
}

/// Return runs `onConfirm`; ⌘⌫ runs the (destructive) alternate when there is one.
struct Confirm {
    var title: String
    var message: String
    var confirmTitle: String
    var destructive = true
    var alternateTitle: String? = nil
    var onConfirm: () -> Void
    var onAlternate: (() -> Void)? = nil
}

struct Toast: Identifiable {
    let id = UUID()
    var symbol: String
    var text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var progress = false
}

struct PaletteEntry: Identifiable {
    let id: String
    var title: String
    var subtitle: String = ""
    var symbol: String
    var keys: [String] = []
    var coverID: String? = nil
    var run: () -> Void
}

struct SidebarRow: Identifiable, Equatable {
    var destination: Destination
    var depth: Int = 0
    var count: Int = 0
    var hasChildren = false
    var coverID: String? = nil
    var id: String { destination.storageKey }
}

struct SlideshowState {
    var items: [MediaItem]
    var index: Int
    var paused = false
    var enteredFullscreen = false
}

/// Where the grid currently is, kept outside observation so scrolling never invalidates views.
final class GridGeometry {
    var layout = GridLayout()
    var scrollY: CGFloat = 0
    var viewport: CGRect = .zero            // the grid's frame in window coordinates (top-left origin)
    var scrollTo: ((CGFloat, Bool) -> Void)?

    func frameInWindow(_ index: Int) -> CGRect? {
        guard layout.frames.indices.contains(index) else { return nil }
        return layout.frames[index].offsetBy(dx: viewport.minX, dy: viewport.minY - scrollY)
    }

    func isVisible(_ index: Int) -> Bool {
        guard let f = frameInWindow(index) else { return false }
        return f.intersects(viewport)
    }

    var firstVisibleIndex: Int? {
        let r = layout.itemRange(minY: scrollY + layout.topInset, maxY: scrollY + viewport.height)
        return r.isEmpty ? nil : r.lowerBound
    }
}

@MainActor
@Observable
final class VideoController {
    let player: AVPlayer
    let itemID: String
    var playing = false
    var time: Double = 0
    var duration: Double
    var muted = false

    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    init(item: MediaItem, autoplay: Bool) {
        itemID = item.id
        duration = item.duration
        player = AVPlayer(url: item.url)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds
                if self.duration <= 0, let d = self.player.currentItem?.duration, d.isNumeric { self.duration = d.seconds }
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.playing = false }
        }
        if autoplay { play() }
    }

    func play() {
        if duration > 0, time >= duration - 0.05 { player.seek(to: .zero) }
        player.play()
        playing = true
    }

    func pause() {
        player.pause()
        playing = false
    }

    func toggle() { playing ? pause() : play() }

    func seek(by seconds: Double) { seek(to: max(0, min(duration, time + seconds))) }

    func seek(to seconds: Double) {
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func toggleMute() {
        muted.toggle()
        player.isMuted = muted
    }

    func teardown() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
    }
}

@MainActor
@Observable
final class AppModel {
    let prefs: Prefs
    var library: Library?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var automation = false
    /// File panels are skipped in scripted runs unless the script asks for them.
    @ObservationIgnored var panelsEnabled = true

    // Navigation
    var destination: Destination = .all
    var expandedAlbums: Set<String> = []
    var focusArea: FocusArea = .content
    var sidebarFocus: Destination?
    var albumFocus: String?
    @ObservationIgnored var albumColumns = 4
    @ObservationIgnored private var backStack: [Destination] = []
    @ObservationIgnored private var forwardStack: [Destination] = []

    // Filters
    var searchText = ""
    var searchActive = false
    var kindFilter: KindFilter = .all
    var favoritesOnly = false
    var minRating = 0

    // What the grid shows
    private(set) var display: [MediaItem] = []
    private(set) var sections: [GridSection] = []
    private(set) var displayVersion = 0
    @ObservationIgnored private(set) var displayIndex: [String: Int] = [:]
    @ObservationIgnored private var lastDisplayKey: DisplayKey?
    @ObservationIgnored let grid = GridGeometry()

    // Selection
    var selection: Set<String> = []
    var focusID: String?
    @ObservationIgnored var anchorID: String?

    // Viewer
    var viewerPresented = false
    var viewerClosing = false
    var viewerIndex = 0
    var viewerZoom: CGFloat = 1
    var viewerPan: CGSize = .zero
    var chromeHidden = false
    var viewerDrag: CGFloat = 0             // live horizontal swipe offset
    var viewerPull: CGFloat = 0             // live pull-down-to-close distance
    var visibleSection = ""                 // date heading currently at the top of the grid
    @ObservationIgnored var gesture = GestureState()
    @ObservationIgnored private var lastTap: (id: String, time: TimeInterval)?
    var video: VideoController?
    @ObservationIgnored var viewerID: String?
    @ObservationIgnored var viewerFit: CGSize = .zero
    @ObservationIgnored var viewerBounds: CGSize = .zero

    // Slideshow
    var slideshow: SlideshowState?

    // Photo editor, open over everything else while a photo is being edited
    var editor: EditorModel?

    // Privacy
    var locked = false
    var hasPassword = false                 // the open (or waiting) library has a password
    var lockText = ""
    var lockBusy = false
    var lockError: String?
    var lockShake = 0
    var lockFocus = 0
    var lockRetryAt: Date?
    var covered = false                     // privacy cover while Umbra is in the background
    var passwordSheet: PasswordSheet?
    var pwCurrent = ""
    var pwNew = ""
    var pwAgain = ""
    var passwordBusy = false
    var passwordError: String?
    var vault: VaultModel?
    var lockedCount = 0                     // how many things are in the Locked Album
    @ObservationIgnored var pendingLibrary: URL?
    @ObservationIgnored var vaultKey: SymmetricKey?
    @ObservationIgnored var lockAttempts = 0
    @ObservationIgnored var touchIDBusy = false
    @ObservationIgnored var touchIDAutoTried = false
    @ObservationIgnored var lastActivity = Date()
    @ObservationIgnored var savedScroll: CGFloat?
    @ObservationIgnored var privacyWatch: [Any] = []

    // Overlays
    var modal: Modal?
    var prompt: Prompt?
    var promptText = ""
    var promptError: String?
    var confirm: Confirm?
    var paletteQuery = ""
    var paletteIndex = 0
    var toast: Toast?
    var dropTargeted = false
    @ObservationIgnored var undoStack: [(title: String, run: () -> Void)] = []
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored var pickerTargets: [String] = []

    init(prefs: Prefs) {
        self.prefs = prefs
    }

    var accent: Color { prefs.s.accent.color }

    // MARK: - Library

    /// `unlocked` means the password for this folder has just been checked.
    func openLibrary(at url: URL, unlocked: Bool = false, atLaunch: Bool = false) {
        if !unlocked, LibraryLock.exists(url) {
            askPassword(toOpen: url, atLaunch: atLaunch)
            return
        }
        if !unlocked { vaultKey = nil }
        closeVault()
        library?.close()
        Thumbs.shared.clearMemory()
        library = Library(root: url)
        hasPassword = LibraryLock.exists(url)
        lockedCount = Vault.count(root: url)
        prefs.rememberLibrary(url.path)
        backStack = []
        forwardStack = []
        selection = []
        focusID = nil
        searchText = ""
        destination = Destination(storageKey: prefs.s.lastDestination)
        if case .album(let p) = destination, library?.album(p) == nil { destination = .all }
        lastDisplayKey = nil
        refreshDisplay()
    }

    func closeLibrary() {
        closeVault()
        vaultKey = nil
        hasPassword = false
        lockedCount = 0
        library?.close()
        library = nil
        prefs.s.libraryPath = nil
        prefs.saveIfNeeded()
        lastDisplayKey = nil
        refreshDisplay()
    }

    func chooseLibrary() {
        guard panelsEnabled else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Choose the folder that holds your photos. Albums are folders inside it."
        if panel.runModal() == .OK, let url = panel.url { openLibrary(at: url) }
    }

    func createDefaultLibrary() {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        let url = pictures.appendingPathComponent("Umbra Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        openLibrary(at: url)
    }

    // MARK: - Display list

    private struct DisplayKey: Equatable {
        var lib: Int
        var dest: Destination
        var search: String
        var kind: KindFilter
        var fav: Bool
        var rating: Int
        var sort: SortMode
        var group: GroupMode
    }

    /// A cheap value that changes whenever the grid's contents might: views watch it to trigger `refreshDisplay()`.
    var displayToken: [AnyHashable] {
        [library?.version ?? -1, destination, searchText, kindFilter, favoritesOnly, minRating, prefs.s.sort, prefs.s.group]
    }

    var filtersActive: Bool { kindFilter != .all || favoritesOnly || minRating > 0 }

    func refreshDisplay() {
        let key = DisplayKey(lib: library?.version ?? -1, dest: destination, search: searchText, kind: kindFilter,
                             fav: favoritesOnly, rating: minRating, sort: prefs.s.sort, group: prefs.s.group)
        guard key != lastDisplayKey else { return }
        lastDisplayKey = key

        var list: [MediaItem] = []
        if let library {
            switch destination {
            case .all, .albums: list = library.items
            case .favorites: list = library.items.filter(\.favorite)
            case .videos: list = library.items.filter { $0.kind.isVideo }
            case .recents: list = Array(library.items.sorted { $0.added > $1.added }.prefix(400))
            case .album(let p): list = library.items(inAlbum: p)
            }
        }
        switch kindFilter {
        case .all: break
        case .photos: list = list.filter { !$0.kind.isVideo }
        case .videos: list = list.filter { $0.kind.isVideo }
        }
        if favoritesOnly { list = list.filter(\.favorite) }
        if minRating > 0 { list = list.filter { $0.rating >= minRating } }

        let tokens = searchText.lowercased().split(separator: " ").map(String.init)
        if !tokens.isEmpty {
            let cal = Calendar.current
            let months = Fmt.monthName.monthSymbols.map { $0.lowercased() }
            list = list.filter { it in
                let c = cal.dateComponents([.year, .month, .day], from: it.date)
                let hay = "\(it.id) \(c.year ?? 0) \(months[safe: (c.month ?? 1) - 1] ?? "") \(it.kind.rawValue) \(it.camera ?? "") \(it.favorite ? "favorite" : "")".lowercased()
                return tokens.allSatisfy { hay.contains($0) }
            }
        }

        let sort = destination == .recents ? SortMode.added : prefs.s.sort
        switch sort {
        case .dateNewest: if destination == .recents { list.sort { $0.date > $1.date } }
        case .dateOldest: list.reverse()
        case .added: if destination != .recents { list.sort { $0.added != $1.added ? $0.added > $1.added : $0.id < $1.id } }
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size: list.sort { $0.fileSize > $1.fileSize }
        }

        let dated = sort == .dateNewest || sort == .dateOldest
        sections = AppModel.makeSections(list, group: dated ? prefs.s.group : .none)
        display = list
        displayIndex = Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        displayVersion += 1

        // Keep selection, keyboard cursor and viewer pointing at things that still exist.
        if !selection.isEmpty { selection = selection.filter { displayIndex[$0] != nil } }
        if let f = focusID, displayIndex[f] == nil { focusID = nil }
        if viewerPresented {
            if let id = viewerID, let i = displayIndex[id] {
                if viewerIndex != i { viewerIndex = i }
            } else if display.isEmpty {
                viewerDidClose()
            } else {
                viewerIndex = min(viewerIndex, display.count - 1)
                viewerID = display[viewerIndex].id
                viewerZoom = 1
                viewerPan = .zero
                syncVideo()
            }
        }
    }

    private static func makeSections(_ list: [MediaItem], group: GroupMode) -> [GridSection] {
        guard !list.isEmpty else { return [] }
        guard group != .none else { return [GridSection(title: "", subtitle: "", range: 0..<list.count)] }
        let cal = Calendar.current
        let tz = TimeZone.current
        func bucket(_ d: Date) -> Int {
            switch group {
            case .day: return Int(((d.timeIntervalSinceReferenceDate + Double(tz.secondsFromGMT(for: d))) / 86400).rounded(.down))
            case .month:
                let c = cal.dateComponents([.year, .month], from: d)
                return (c.year ?? 0) * 12 + (c.month ?? 0)
            default: return cal.component(.year, from: d)
            }
        }
        func title(_ d: Date) -> (String, String) {
            switch group {
            case .day:
                if cal.isDateInToday(d) { return ("Today", Fmt.dayShort.string(from: d)) }
                if cal.isDateInYesterday(d) { return ("Yesterday", Fmt.dayShort.string(from: d)) }
                return (Fmt.dayShort.string(from: d), Fmt.weekday.string(from: d))
            case .month: return (Fmt.monthName.string(from: d), Fmt.year.string(from: d))
            default: return (Fmt.year.string(from: d), "")
            }
        }
        var out: [GridSection] = []
        var start = 0
        var current = bucket(list[0].date)
        for i in 1...list.count {
            let b = i < list.count ? bucket(list[i].date) : Int.min
            if b != current {
                let (t, s) = title(list[start].date)
                out.append(GridSection(title: t, subtitle: s, range: start..<i))
                start = i
                current = b
            }
        }
        return out
    }

    // MARK: - Navigation

    func navigate(to dest: Destination, record: Bool = true) {
        if viewerPresented { viewerDidClose() }
        guard dest != destination else { focusArea = .content; return }
        if record {
            backStack.append(destination)
            forwardStack = []
        }
        selection = []
        focusID = nil
        anchorID = nil
        withAnimation(Theme.swoosh) { destination = dest }
        if case .album(let p) = dest { expandAncestors(of: p) }
        prefs.s.lastDestination = dest.storageKey
        refreshDisplay()
    }

    var canGoBack: Bool { !backStack.isEmpty }

    func goBack() {
        guard let d = backStack.popLast() else { return }
        forwardStack.append(destination)
        navigate(to: d, record: false)
    }

    func goForward() {
        guard let d = forwardStack.popLast() else { return }
        backStack.append(destination)
        navigate(to: d, record: false)
    }

    private func expandAncestors(of path: String) {
        var p = (path as NSString).deletingLastPathComponent
        while !p.isEmpty {
            expandedAlbums.insert(p)
            p = (p as NSString).deletingLastPathComponent
        }
    }

    var currentAlbumPath: String? {
        if case .album(let p) = destination { return p }
        return nil
    }

    var currentAlbum: Album? { currentAlbumPath.flatMap { library?.album($0) } }

    var title: String {
        if case .album(let p) = destination { return library?.album(p)?.name ?? destination.title }
        return destination.title
    }

    var subtitle: String {
        guard library != nil else { return "" }
        if destination == .albums { return Fmt.count(library?.albums.count ?? 0, "album") }
        if display.isEmpty { return searchText.isEmpty ? "Nothing here yet" : "No results" }
        let videos = display.reduce(0) { $0 + ($1.kind.isVideo ? 1 : 0) }
        let photos = display.count - videos
        var parts: [String] = []
        if photos > 0 { parts.append(Fmt.count(photos, "photo")) }
        if videos > 0 { parts.append(Fmt.count(videos, "video")) }
        return parts.joined(separator: ", ")
    }

    /// Sidebar contents in display order, honouring which album folders are expanded.
    var sidebarRows: [SidebarRow] {
        guard let library else { return [] }
        var rows: [SidebarRow] = [
            SidebarRow(destination: .all, count: library.items.count),
            SidebarRow(destination: .favorites, count: library.items.reduce(0) { $0 + ($1.favorite ? 1 : 0) }),
            SidebarRow(destination: .videos, count: library.items.reduce(0) { $0 + ($1.kind.isVideo ? 1 : 0) }),
            SidebarRow(destination: .recents),
            SidebarRow(destination: .albums, count: library.albums.count),
        ]
        func walk(_ list: [Album], _ depth: Int) {
            for a in list {
                rows.append(SidebarRow(destination: .album(a.id), depth: depth, count: a.totalCount, hasChildren: !a.children.isEmpty, coverID: a.coverID))
                if expandedAlbums.contains(a.id) { walk(a.children, depth + 1) }
            }
        }
        walk(library.albums, 0)
        return rows
    }

    // MARK: - Selection and keyboard cursor

    /// Items an action applies to: the open photo, else the selection in display order.
    var targetIDs: [String] {
        if viewerPresented { return viewerItem.map { [$0.id] } ?? [] }
        guard !selection.isEmpty else { return [] }
        if selection.count == 1, let one = selection.first { return [one] }
        return display.compactMap { selection.contains($0.id) ? $0.id : nil }
    }

    var targetItems: [MediaItem] { targetIDs.compactMap { library?.item($0) } }

    func click(_ id: String, command: Bool, shift: Bool) {
        focusArea = .content
        if shift, let a = anchorID ?? focusID, let i = displayIndex[a], let j = displayIndex[id] {
            selection = Set(display[min(i, j)...max(i, j)].map(\.id))
        } else if command {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            anchorID = id
        } else {
            selection = [id]
            anchorID = id
        }
        focusID = id
    }

    /// A mouse click on a thumbnail: selects, and opens on a double-click.
    func tap(_ id: String) {
        let now = ProcessInfo.processInfo.systemUptime
        let f = NSEvent.modifierFlags
        let plain = !f.contains(.command) && !f.contains(.shift)
        if plain, let last = lastTap, last.id == id, now - last.time < NSEvent.doubleClickInterval {
            lastTap = nil
            openViewer(id)
            return
        }
        lastTap = (id, now)
        click(id, command: f.contains(.command), shift: f.contains(.shift))
    }

    /// Right-click acts on the selection if the photo is part of it, otherwise on that photo alone.
    func prepareContext(_ id: String) {
        if !selection.contains(id) { click(id, command: false, shift: false) }
    }

    func select(range: Range<Int>) {
        let ids = display[range.clamped(to: 0..<display.count)].map(\.id)
        selection = Set(ids)
        focusID = ids.first
        anchorID = ids.first
        focusArea = .content
    }

    func toggleSelected(_ id: String) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        focusID = id
        anchorID = id
    }

    func selectAll() {
        selection = Set(display.map(\.id))
    }

    enum Move { case left, right, up, down, home, end, pageUp, pageDown }

    func moveFocus(_ move: Move, extend: Bool) {
        guard !display.isEmpty else { return }
        guard let current = focusID.flatMap({ displayIndex[$0] }) else {
            let start = grid.firstVisibleIndex ?? 0
            setFocus(index: min(start, display.count - 1), extend: false)
            return
        }
        var next: Int?
        switch move {
        case .left: next = current - 1
        case .right: next = current + 1
        case .up: next = grid.layout.vertical(from: current, delta: -1)
        case .down: next = grid.layout.vertical(from: current, delta: 1)
        case .home: next = 0
        case .end: next = display.count - 1
        case .pageUp: next = grid.layout.page(from: current, viewport: grid.viewport.height, down: false) ?? 0
        case .pageDown: next = grid.layout.page(from: current, viewport: grid.viewport.height, down: true) ?? display.count - 1
        }
        guard let n = next, display.indices.contains(n) else { return }
        setFocus(index: n, extend: extend)
    }

    private func setFocus(index: Int, extend: Bool) {
        let id = display[index].id
        if extend, let a = anchorID ?? focusID, let i = displayIndex[a] {
            selection = Set(display[min(i, index)...max(i, index)].map(\.id))
        } else {
            selection = [id]
            anchorID = id
        }
        focusID = id
        reveal(id, animated: true)
    }

    /// Scrolls the grid just enough to bring an item into view.
    func reveal(_ id: String, animated: Bool) {
        guard let i = displayIndex[id], grid.layout.frames.indices.contains(i) else { return }
        let f = grid.layout.frames[i]
        let top = grid.scrollY + grid.layout.topInset
        let bottom = grid.scrollY + grid.viewport.height - 24
        var target: CGFloat?
        if f.minY < top { target = f.minY - grid.layout.topInset - 10 }
        else if f.maxY > bottom { target = f.maxY - grid.viewport.height + 34 }
        guard var y = target else { return }
        y = max(0, min(y, grid.layout.contentHeight - grid.viewport.height))
        grid.scrollTo?(y, animated)
        if !animated { grid.scrollY = y }
    }

    // MARK: - Viewer

    var viewerItem: MediaItem? { viewerPresented ? display[safe: viewerIndex] : nil }

    func openViewer(_ id: String? = nil) {
        guard !viewerPresented else { return }
        guard let id = id ?? focusID ?? selection.first ?? display.first?.id, let i = displayIndex[id] else { return }
        viewerIndex = i
        viewerID = id
        viewerZoom = 1
        viewerPan = .zero
        viewerDrag = 0
        viewerPull = 0
        viewerClosing = false
        chromeHidden = false
        viewerPresented = true
        syncVideo()
    }

    func closeViewer() {
        guard viewerPresented, !viewerClosing else { return }
        if let id = viewerItem?.id {
            selection = [id]
            focusID = id
            anchorID = id
            reveal(id, animated: false)
        }
        video?.pause()
        viewerClosing = true
    }

    /// Called by the viewer once its closing animation has landed.
    func viewerDidClose() {
        viewerPresented = false
        viewerClosing = false
        viewerZoom = 1
        viewerPan = .zero
        viewerID = nil
        video?.teardown()
        video = nil
    }

    func viewerStep(_ delta: Int) { viewerGo(to: viewerIndex + delta) }

    func viewerGo(to index: Int) {
        guard viewerPresented, !viewerClosing, display.indices.contains(index), index != viewerIndex else { return }
        withAnimation(Theme.swoosh) {
            viewerIndex = index
            viewerZoom = 1
            viewerPan = .zero
            viewerDrag = 0
        }
        viewerID = display[index].id
        syncVideo()
    }

    func syncVideo() {
        guard let it = viewerItem, it.kind.isVideo else {
            video?.teardown()
            video = nil
            return
        }
        if video?.itemID == it.id { return }
        video?.teardown()
        video = VideoController(item: it, autoplay: prefs.s.autoplayVideo && !automation)
    }

    /// Zoom factor at which one image pixel maps to one screen pixel.
    var actualSizeZoom: CGFloat {
        guard let it = viewerItem, viewerFit.width > 0 else { return 2 }
        let scale = window?.backingScaleFactor ?? 2
        return max(1.5, it.displaySize.width / (viewerFit.width * scale))
    }

    var maxZoom: CGFloat { max(8, actualSizeZoom * 3) }

    /// Zooms around a point given relative to the centre of the viewer.
    func zoom(to newZoom: CGFloat, around p: CGPoint = .zero, animated: Bool = false) {
        let z = max(1, min(maxZoom, newZoom))
        let ratio = z / max(viewerZoom, 0.001)
        var pan = CGSize(width: p.x - (p.x - viewerPan.width) * ratio, height: p.y - (p.y - viewerPan.height) * ratio)
        if z <= 1.001 { pan = .zero }
        let apply = {
            self.viewerZoom = z
            self.viewerPan = self.clampedPan(pan, zoom: z)
        }
        if animated { withAnimation(Theme.swoosh) { apply() } } else { apply() }
    }

    func clampedPan(_ pan: CGSize, zoom: CGFloat) -> CGSize {
        let mx = max(0, (viewerFit.width * zoom - viewerBounds.width) / 2)
        let my = max(0, (viewerFit.height * zoom - viewerBounds.height) / 2)
        return CGSize(width: max(-mx, min(mx, pan.width)), height: max(-my, min(my, pan.height)))
    }

    // MARK: - Slideshow

    func startSlideshow() {
        guard slideshow == nil else { stopSlideshow(); return }
        var pool: [MediaItem]
        var startID: String?
        if viewerPresented {
            pool = display
            startID = viewerItem?.id
        } else if selection.count > 1 {
            pool = display.filter { selection.contains($0.id) }
        } else {
            pool = display
            startID = focusID
        }
        pool = pool.filter { !$0.kind.isVideo }
        guard !pool.isEmpty else {
            showToast("photo", "No photos to play here")
            return
        }
        var index = startID.flatMap { id in pool.firstIndex { $0.id == id } } ?? 0
        if prefs.s.slideShuffle {
            let first = pool[index]
            pool.shuffle()
            if let i = pool.firstIndex(of: first) { pool.swapAt(0, i) }
            index = 0
        }
        var entered = false
        if prefs.s.slideFullscreen, !automation, let w = window, !w.styleMask.contains(.fullScreen) {
            w.toggleFullScreen(nil)
            entered = true
        }
        withAnimation(.easeInOut(duration: 0.5)) {
            slideshow = SlideshowState(items: pool, index: index, paused: false, enteredFullscreen: entered)
        }
    }

    func stopSlideshow() {
        guard let s = slideshow else { return }
        if s.enteredFullscreen, let w = window, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        // Leave the viewer (if open) on the photo the slideshow ended on.
        if viewerPresented, let id = s.items[safe: s.index]?.id, let i = displayIndex[id] {
            viewerIndex = i
            viewerID = id
            syncVideo()
        }
        withAnimation(.easeInOut(duration: 0.4)) { slideshow = nil }
    }

    func slideStep(_ delta: Int) {
        guard var s = slideshow, !s.items.isEmpty else { return }
        s.index = (s.index + delta + s.items.count) % s.items.count
        slideshow = s
    }

    // MARK: - Overlays

    func showToast(_ symbol: String, _ text: String, actionTitle: String? = nil, progress: Bool = false, action: (() -> Void)? = nil) {
        toastTask?.cancel()
        withAnimation(Theme.swoosh) {
            toast = Toast(symbol: symbol, text: text, actionTitle: actionTitle, action: action, progress: progress)
        }
        guard !progress else { return }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(action == nil ? 2.6 : 5))
            guard !Task.isCancelled else { return }
            withAnimation(Theme.swoosh) { self?.toast = nil }
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        withAnimation(Theme.swoosh) { toast = nil }
    }

    func present(_ m: Modal) {
        if m == .palette || m == .albumPicker {
            paletteQuery = ""
            paletteIndex = 0
        }
        withAnimation(Theme.swoosh) { modal = m }
    }

    func dismissModal() {
        withAnimation(Theme.quick) { modal = nil }
        prompt = nil
        confirm = nil
        promptError = nil
        passwordSheet = nil
        passwordError = nil
        passwordBusy = false
        pwCurrent = ""
        pwNew = ""
        pwAgain = ""
    }

    func ask(_ p: Prompt, initial: String = "") {
        prompt = p
        promptText = initial
        promptError = nil
        present(.prompt)
    }

    func ask(_ c: Confirm) {
        confirm = c
        present(.confirm)
    }

    func submitPrompt() {
        guard let p = prompt else { return }
        if let error = p.onSubmit(promptText) {
            withAnimation(Theme.quick) { promptError = error }
        } else {
            dismissModal()
        }
    }

    func runUndo() {
        guard let op = undoStack.popLast() else {
            showToast("arrow.uturn.backward", "Nothing to undo")
            return
        }
        op.run()
    }

    // MARK: - Debugging aid for scripted runs

    var debugSummary: String {
        let albums = library?.allAlbumsFlat.map { "\($0.id)=\($0.totalCount)" }.joined(separator: ",") ?? ""
        return "dest=\(destination.storageKey) items=\(display.count) sections=\(sections.count) sel=\(selection.count) focus=\(focusID ?? "-") "
            + "viewer=\(viewerPresented ? "\(viewerIndex):\(viewerItem?.id ?? "-")" : "off") zoom=\(String(format: "%.2f", viewerZoom)) "
            + "slideshow=\(slideshow.map { "\($0.index)/\($0.items.count)" } ?? "off") modal=\(modal.map { "\($0)" } ?? "-") "
            + "toast=\(toast?.text ?? "-") favs=\(library?.items.filter(\.favorite).count ?? 0) row=\(Int(prefs.s.rowHeight)) sidebar=\(prefs.s.sidebarVisible ? 1 : 0) info=\(prefs.s.infoVisible ? 1 : 0) "
            + "search=\(searchText) area=\(focusArea) video=\(video.map { $0.playing ? "playing@\(String(format: "%.1f", $0.time))" : "paused@\(String(format: "%.1f", $0.time))" } ?? "-") albums=[\(albums)]"
    }
}

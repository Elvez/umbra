import Foundation
import Observation

/// Things the user decides, stored in `<library>/.umbra/library.json`. Originals are never modified.
struct UserData: Codable, Equatable {
    var favorites: Set<String> = []
    var ratings: [String: Int] = [:]
    var rotations: [String: Int] = [:]
    var covers: [String: String] = [:]      // album path → item path

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        favorites = (try? c.decodeIfPresent(Set<String>.self, forKey: .favorites)) ?? []
        ratings = (try? c.decodeIfPresent([String: Int].self, forKey: .ratings)) ?? [:]
        rotations = (try? c.decodeIfPresent([String: Int].self, forKey: .rotations)) ?? [:]
        covers = (try? c.decodeIfPresent([String: String].self, forKey: .covers)) ?? [:]
    }
}

enum FileOps {
    /// A free file name in `dir`: "name.jpg", then "name 2.jpg", "name 3.jpg"… Never overwrites.
    static func uniqueURL(in dir: URL, name: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(name)
        guard fm.fileExists(atPath: candidate.path) else { return candidate }
        let ns = name as NSString
        let base = ns.deletingPathExtension, ext = ns.pathExtension
        var n = 2
        repeat {
            candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }

    static func sanitize(_ name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while s.hasPrefix(".") { s.removeFirst() }
        return String(s.prefix(120))
    }

    static func isDirectory(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }

    /// Copies media into `destDir`. Folders become sub-albums with their structure preserved.
    /// Files already inside the library are skipped. Returns the new file URLs.
    static func copyIn(_ sources: [URL], to destDir: URL, root: URL, progress: @escaping @Sendable (Int) -> Void) -> [URL] {
        let fm = FileManager.default
        let rootPrefix = root.path + "/"
        var made: [URL] = []
        func copyFile(_ src: URL, into dir: URL) {
            guard Scanner.isMedia(src), !src.path.hasPrefix(rootPrefix) else { return }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let dst = uniqueURL(in: dir, name: src.lastPathComponent)
            do {
                try fm.copyItem(at: src, to: dst)
                made.append(dst)
                progress(made.count)
            } catch {}
        }
        for src in sources {
            if isDirectory(src) {
                guard !src.path.hasPrefix(rootPrefix), src.path != root.path else { continue }
                let top = destDir.appendingPathComponent(sanitize(src.lastPathComponent), isDirectory: true)
                let base = src.path + "/"
                guard let en = fm.enumerator(at: src, includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let f as URL in en {
                    guard !isDirectory(f), f.path.hasPrefix(base) else { continue }
                    let relDir = (String(f.path.dropFirst(base.count)) as NSString).deletingLastPathComponent
                    copyFile(f, into: relDir.isEmpty ? top : top.appendingPathComponent(relDir, isDirectory: true))
                }
            } else {
                copyFile(src, into: destDir)
            }
        }
        return made
    }
}

@MainActor
@Observable
final class Library {
    let root: URL

    private(set) var items: [MediaItem] = []        // newest first
    private(set) var albums: [Album] = []            // top-level albums (folders)
    private(set) var version = 0
    private(set) var loaded = false
    private(set) var scanning = false
    private(set) var scanDone = 0
    private(set) var scanTotal = 0

    @ObservationIgnored private(set) var user = UserData()
    @ObservationIgnored private var index: [String: IndexEntry] = [:]
    @ObservationIgnored private var folders: Set<String> = []
    @ObservationIgnored private var byID: [String: Int] = [:]
    @ObservationIgnored private var albumsByID: [String: Album] = [:]
    @ObservationIgnored private var watcher: FSWatcher?
    @ObservationIgnored private var pendingRescan = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var metaDirCache: URL?

    var name: String { root.lastPathComponent }

    init(root: URL) {
        // The canonical path is what the file enumerator reports, so relative paths always line up.
        let canonical = (try? root.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
        self.root = canonical.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? root
        loadFromDisk()
        rebuild()
        watcher = FSWatcher(url: self.root) { [weak self] in
            Task { @MainActor in self?.rescanSoon() }
        }
        Task { await rescan() }
    }

    func close() {
        watcher?.stop()
        watcher = nil
        debounce?.cancel()
        saveUserNow()
    }

    // MARK: Lookup

    func item(_ id: String) -> MediaItem? { byID[id].map { items[$0] } }
    func album(_ id: String) -> Album? { albumsByID[id] }
    func url(forAlbum id: String) -> URL { id.isEmpty ? root : root.appendingPathComponent(id, isDirectory: true) }

    var allAlbumsFlat: [Album] {
        var out: [Album] = []
        func walk(_ list: [Album]) { for a in list { out.append(a); walk(a.children) } }
        walk(albums)
        return out
    }

    func items(inAlbum id: String) -> [MediaItem] {
        let prefix = id + "/"
        return items.filter { $0.folder == id || $0.folder.hasPrefix(prefix) }
    }

    // MARK: Persistence

    /// `.umbra` inside the library; falls back to Application Support when the folder is read-only.
    private var metaDir: URL {
        if let metaDirCache { return metaDirCache }
        let fm = FileManager.default
        var dir = root.appendingPathComponent(".umbra", isDirectory: true)
        if (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) == nil || !fm.isWritableFile(atPath: dir.path) {
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let stable = root.path.utf8.reduce(UInt64(5381)) { ($0 << 5) &+ $0 &+ UInt64($1) }
            dir = support.appendingPathComponent("Umbra/Libraries/\(stable)", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        metaDirCache = dir
        return dir
    }

    private func loadFromDisk() {
        let existing = root.appendingPathComponent(".umbra", isDirectory: true)
        guard FileManager.default.fileExists(atPath: existing.path) else { return }
        if let d = try? Data(contentsOf: existing.appendingPathComponent("library.json")),
           let u = try? JSONDecoder().decode(UserData.self, from: d) {
            user = u
        }
        if let d = try? Data(contentsOf: existing.appendingPathComponent("index.json")),
           let list = try? JSONDecoder().decode([IndexEntry].self, from: d) {
            index = Dictionary(list.map { ($0.rel, $0) }, uniquingKeysWith: { a, _ in a })
            for e in list {
                var p = (e.rel as NSString).deletingLastPathComponent
                while !p.isEmpty { folders.insert(p); p = (p as NSString).deletingLastPathComponent }
            }
        }
    }

    private func saveUserSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveUserNow()
        }
    }

    private func saveUserNow() {
        saveTask?.cancel()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(user) {
            try? d.write(to: metaDir.appendingPathComponent("library.json"), options: .atomic)
        }
    }

    private func saveIndex() {
        let list = Array(index.values)
        let url = metaDir.appendingPathComponent("index.json")
        Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(list) { try? d.write(to: url, options: .atomic) }
        }
    }

    // MARK: Scanning

    func rescanSoon() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await self?.rescan()
        }
    }

    func rescan() async {
        if scanning { pendingRescan = true; return }
        scanning = true
        repeat {
            pendingRescan = false
            let cache = index
            let root = self.root
            let report: @Sendable (Int, Int) -> Void = { [weak self] done, total in
                Task { @MainActor [weak self] in
                    self?.scanDone = done
                    self?.scanTotal = total
                }
            }
            let result = await Task.detached(priority: .userInitiated) {
                await Scanner.scan(root: root, cache: cache, progress: report)
            }.value
            let fresh = Dictionary(result.entries.map { ($0.rel, $0) }, uniquingKeysWith: { a, _ in a })
            let newFolders = Set(result.folders)
            let changed = fresh != index || newFolders != folders
            if changed || !loaded {
                index = fresh
                folders = newFolders
                rebuild()
            }
            if result.probed > 0 || changed { saveIndex() }
        } while pendingRescan
        scanning = false
        scanTotal = 0
        scanDone = 0
        loaded = true
    }

    /// Rebuilds the item list and album tree from the index.
    private func rebuild() {
        let rootURL = root
        var list: [MediaItem] = []
        list.reserveCapacity(index.count)
        for e in index.values {
            let ns = e.rel as NSString
            list.append(MediaItem(
                id: e.rel, url: rootURL.appendingPathComponent(e.rel), name: ns.lastPathComponent,
                folder: ns.deletingLastPathComponent, kind: MediaKind(rawValue: e.kind) ?? .photo,
                pixelWidth: e.w, pixelHeight: e.h, date: Date(timeIntervalSince1970: e.date),
                added: Date(timeIntervalSince1970: e.added), fileSize: e.size, mtime: e.mtime, duration: e.dur,
                camera: e.camera, favorite: user.favorites.contains(e.rel), rating: user.ratings[e.rel] ?? 0,
                rotation: user.rotations[e.rel] ?? 0))
        }
        list.sort { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id }
        items = list
        byID = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1.id, $0) })
        buildAlbums()
        version += 1
    }

    private func buildAlbums() {
        var direct: [String: [Int]] = [:]
        for (i, it) in items.enumerated() where !it.folder.isEmpty { direct[it.folder, default: []].append(i) }
        var all = folders
        for k in direct.keys {
            var p = k
            while !p.isEmpty { all.insert(p); p = (p as NSString).deletingLastPathComponent }
        }
        var kids: [String: [String]] = [:]
        for f in all { kids[(f as NSString).deletingLastPathComponent, default: []].append(f) }
        var flat: [String: Album] = [:]
        func make(_ rel: String) -> Album {
            let children = (kids[rel] ?? [])
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map(make)
            let mine = direct[rel] ?? []
            var newest = mine.first.map { items[$0].date }
            var oldest = mine.last.map { items[$0].date }
            for c in children {
                if let n = c.newest { newest = newest.map { max($0, n) } ?? n }
                if let o = c.oldest { oldest = oldest.map { min($0, o) } ?? o }
            }
            var cover = user.covers[rel].flatMap { byID[$0] != nil ? $0 : nil }
            if cover == nil { cover = mine.first.map { items[$0].id } }
            if cover == nil { cover = children.first(where: { $0.coverID != nil })?.coverID }
            let a = Album(id: rel, name: (rel as NSString).lastPathComponent, children: children,
                          directCount: mine.count, totalCount: mine.count + children.reduce(0) { $0 + $1.totalCount },
                          coverID: cover, newest: newest, oldest: oldest)
            flat[rel] = a
            return a
        }
        albums = (kids[""] ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map(make)
        albumsByID = flat
    }

    // MARK: User data

    private func patch(_ ids: [String], _ change: (inout MediaItem) -> Void) {
        var copy = items
        for id in ids { if let i = byID[id] { change(&copy[i]) } }
        items = copy
        version += 1
        saveUserSoon()
    }

    /// Favorites everything unless all are already favorites, in which case it clears them. Returns the new state.
    @discardableResult
    func toggleFavorite(_ ids: [String]) -> Bool {
        let value = !ids.allSatisfy { user.favorites.contains($0) }
        for id in ids { if value { user.favorites.insert(id) } else { user.favorites.remove(id) } }
        patch(ids) { $0.favorite = value }
        return value
    }

    func setRating(_ ids: [String], _ rating: Int) {
        let r = max(0, min(5, rating))
        for id in ids { if r == 0 { user.ratings[id] = nil } else { user.ratings[id] = r } }
        patch(ids) { $0.rating = r }
    }

    func rotate(_ ids: [String], by turns: Int) {
        var applied: [String: Int] = [:]
        for id in ids {
            guard let it = item(id), !it.kind.isVideo else { continue }
            let r = ((it.rotation + turns) % 4 + 4) % 4
            applied[id] = r
            if r == 0 { user.rotations[id] = nil } else { user.rotations[id] = r }
        }
        patch(Array(applied.keys)) { $0.rotation = applied[$0.id] ?? $0.rotation }
    }

    /// An edit was saved in place of a photo. The view-only rotation is now part of the picture, and the
    /// favorite, rating and cover marks follow the file if its name changed with its format.
    func adoptEdit(old: String, new: String) {
        user.rotations[old] = nil
        if new != old {
            if user.favorites.contains(old) { user.favorites.insert(new) }
            if let r = user.ratings[old] { user.ratings[new] = r }
            for (k, v) in user.covers where v == old { user.covers[k] = new }
        }
        saveUserSoon()
    }

    /// Marks for a file that is about to reappear in the folder (it came back from the Locked Album).
    func restoreMarks(_ id: String, favorite: Bool, rating: Int, rotation: Int) {
        if favorite { user.favorites.insert(id) }
        if rating > 0 { user.ratings[id] = min(5, rating) }
        let r = ((rotation % 4) + 4) % 4
        if r != 0 { user.rotations[id] = r }
        saveUserSoon()
    }

    /// Drops the marks of files that left the folder for good (they went into the Locked Album, which keeps its own copy).
    func forgetMarks(_ ids: [String]) {
        for id in ids {
            user.favorites.remove(id)
            user.ratings[id] = nil
            user.rotations[id] = nil
            for (k, v) in user.covers where v == id { user.covers[k] = nil }
        }
        saveUserSoon()
    }

    /// Sets the view-only rotation mark without touching the list; the next scan picks it up.
    func setRotation(_ id: String, _ turns: Int) {
        let r = ((turns % 4) + 4) % 4
        if r == 0 { user.rotations[id] = nil } else { user.rotations[id] = r }
        saveUserSoon()
    }

    func setCover(album: String, item: String) {
        user.covers[album] = item
        buildAlbums()
        version += 1
        saveUserSoon()
    }

    private func remap(from old: String, to new: String) {
        if user.favorites.remove(old) != nil { user.favorites.insert(new) }
        if let r = user.ratings.removeValue(forKey: old) { user.ratings[new] = r }
        if let r = user.rotations.removeValue(forKey: old) { user.rotations[new] = r }
        for (k, v) in user.covers where v == old { user.covers[k] = new }
        if var e = index.removeValue(forKey: old) {
            e.rel = new
            index[new] = e
        }
    }

    private func remapPrefix(from old: String, to new: String) {
        let prefix = old + "/"
        for rel in Array(index.keys) where rel.hasPrefix(prefix) {
            remap(from: rel, to: new + "/" + rel.dropFirst(prefix.count))
        }
        for (k, v) in user.covers where k == old || k.hasPrefix(prefix) {
            user.covers[k] = nil
            user.covers[k == old ? new : new + "/" + k.dropFirst(prefix.count)] = v
        }
        for f in folders where f == old || f.hasPrefix(prefix) {
            folders.remove(f)
            folders.insert(f == old ? new : new + "/" + f.dropFirst(prefix.count))
        }
    }

    private func forget(_ rel: String) {
        index[rel] = nil
    }

    // MARK: Albums

    enum OpError: LocalizedError {
        case emptyName, exists(String), failed(String)
        var errorDescription: String? {
            switch self {
            case .emptyName: return "Give the album a name."
            case .exists(let n): return "“\(n)” already exists."
            case .failed(let m): return m
            }
        }
    }

    @discardableResult
    func createAlbum(named raw: String, in parent: String = "") throws -> String {
        let name = FileOps.sanitize(raw)
        guard !name.isEmpty else { throw OpError.emptyName }
        let dir = url(forAlbum: parent).appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: dir.path) else { throw OpError.exists(name) }
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            throw OpError.failed(error.localizedDescription)
        }
        let rel = parent.isEmpty ? name : parent + "/" + name
        folders.insert(rel)
        buildAlbums()
        version += 1
        return rel
    }

    @discardableResult
    func renameAlbum(_ rel: String, to raw: String) throws -> String {
        let name = FileOps.sanitize(raw)
        guard !name.isEmpty else { throw OpError.emptyName }
        let parent = (rel as NSString).deletingLastPathComponent
        let newRel = parent.isEmpty ? name : parent + "/" + name
        guard newRel != rel else { return rel }
        let src = url(forAlbum: rel), dst = url(forAlbum: newRel)
        let caseOnly = src.path.lowercased() == dst.path.lowercased()
        if FileManager.default.fileExists(atPath: dst.path) && !caseOnly { throw OpError.exists(name) }
        do { try FileManager.default.moveItem(at: src, to: dst) } catch { throw OpError.failed(error.localizedDescription) }
        remapPrefix(from: rel, to: newRel)
        rebuild()
        saveUserSoon()
        saveIndex()
        return newRel
    }

    /// Moves the album folder to the Trash. With `keepItems`, its media is first moved up to the parent folder.
    /// Returns (original, trashed) so the caller can offer Undo.
    func deleteAlbum(_ rel: String, keepItems: Bool) -> (URL, URL)? {
        if keepItems {
            let parent = (rel as NSString).deletingLastPathComponent
            _ = move(items(inAlbum: rel).map(\.id), toAlbum: parent)
        }
        let src = url(forAlbum: rel)
        var out: NSURL?
        do { try FileManager.default.trashItem(at: src, resultingItemURL: &out) } catch { return nil }
        let prefix = rel + "/"
        for k in Array(index.keys) where k.hasPrefix(prefix) { forget(k) }
        folders = folders.filter { $0 != rel && !$0.hasPrefix(prefix) }
        rebuild()
        saveIndex()
        return (out as URL?).map { (src, $0) }
    }

    // MARK: Files

    /// Moves files into another album folder (or the library root for ""). Returns (old id, new id) pairs.
    @discardableResult
    func move(_ ids: [String], toAlbum album: String) -> [(String, String)] {
        let fm = FileManager.default
        let destDir = url(forAlbum: album)
        try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        var moved: [(String, String)] = []
        for id in ids {
            guard let it = item(id), it.folder != album else { continue }
            let dst = FileOps.uniqueURL(in: destDir, name: it.name)
            do {
                try fm.moveItem(at: it.url, to: dst)
                let newID = album.isEmpty ? dst.lastPathComponent : album + "/" + dst.lastPathComponent
                remap(from: id, to: newID)
                moved.append((id, newID))
            } catch {}
        }
        if !moved.isEmpty {
            if !album.isEmpty { folders.insert(album) }
            rebuild()
            saveUserSoon()
            saveIndex()
        }
        return moved
    }

    /// Moves files to the macOS Trash. Returns (original, trashed) pairs for Undo.
    func trash(_ ids: [String]) -> [(URL, URL)] {
        var out: [(URL, URL)] = []
        for id in ids {
            guard let it = item(id) else { continue }
            var res: NSURL?
            do {
                try FileManager.default.trashItem(at: it.url, resultingItemURL: &res)
                forget(id)
                if let t = res as URL? { out.append((it.url, t)) }
            } catch {}
        }
        rebuild()
        saveIndex()
        return out
    }

    func restore(_ pairs: [(URL, URL)]) async {
        let fm = FileManager.default
        for (original, trashed) in pairs where !fm.fileExists(atPath: original.path) {
            try? fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.moveItem(at: trashed, to: original)
        }
        await rescan()
    }

    /// Copies files and folders into the library. Returns the ids of the new items.
    func importFiles(_ urls: [URL], intoAlbum album: String, progress: @escaping @MainActor (Int) -> Void) async -> [String] {
        let destDir = url(forAlbum: album)
        let root = self.root
        let made = await Task.detached(priority: .userInitiated) {
            FileOps.copyIn(urls, to: destDir, root: root) { n in
                Task { @MainActor in progress(n) }
            }
        }.value
        await rescan()
        let prefix = root.path + "/"
        return made.compactMap { $0.path.hasPrefix(prefix) ? String($0.path.dropFirst(prefix.count)) : nil }
    }
}

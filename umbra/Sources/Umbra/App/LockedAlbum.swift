import SwiftUI
import AppKit
import AVFoundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// Feeds an encrypted video to the player piece by piece, decrypting in memory. Nothing is written to disk.
final class VaultVideoLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let reader: Sealed.Reader
    private let contentType: String
    private let work = DispatchQueue(label: "umbra.locked.video")
    let queue = DispatchQueue(label: "umbra.locked.video.requests")

    init(reader: Sealed.Reader, fileExtension: String) {
        self.reader = reader
        contentType = (UTType(filenameExtension: fileExtension) ?? .mpeg4Movie).identifier
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        work.async { [reader, contentType] in
            if let info = request.contentInformationRequest {
                info.contentType = contentType
                info.contentLength = reader.length
                info.isByteRangeAccessSupported = true
            }
            if let dr = request.dataRequest {
                var offset = max(dr.currentOffset, dr.requestedOffset)
                let end = dr.requestsAllDataToEndOfResource ? reader.length : min(reader.length, dr.requestedOffset + Int64(dr.requestedLength))
                while offset < end {
                    if request.isCancelled { return }
                    do {
                        let data = try reader.read(offset: offset, count: Int(min(Int64(256 << 10), end - offset)))
                        if data.isEmpty { break }
                        dr.respond(with: data)
                        offset += Int64(data.count)
                    } catch {
                        request.finishLoading(with: error)
                        return
                    }
                }
            }
            if !request.isCancelled { request.finishLoading() }
        }
        return true
    }
}

/// The Locked Album while it is open.
@MainActor
@Observable
final class VaultModel {
    @ObservationIgnored let vault: Vault
    @ObservationIgnored weak var app: AppModel?
    private(set) var items: [LockedItem] = []
    private(set) var unreadable = 0
    private(set) var loaded = false
    var selection: Set<String> = []
    var focusID: String?
    private(set) var viewing: String?
    private(set) var image: CGImage?
    private(set) var player: AVPlayer?
    private(set) var viewError: String?
    private(set) var busy: String?
    @ObservationIgnored var columns = 6
    @ObservationIgnored private var anchorID: String?
    @ObservationIgnored private var thumbs: [String: CGImage] = [:]
    @ObservationIgnored private var loader: VaultVideoLoader?
    @ObservationIgnored private var viewToken = 0

    init(vault: Vault, app: AppModel) {
        self.vault = vault
        self.app = app
    }

    func reload() async {
        let vault = self.vault
        let result = await Task.detached(priority: .userInitiated) { vault.list() }.value
        items = result.items
        unreadable = result.unreadable
        loaded = true
        let ids = Set(items.map(\.id))
        selection = selection.intersection(ids)
        thumbs = thumbs.filter { ids.contains($0.key) }
        if let f = focusID, !ids.contains(f) { focusID = nil }
        if focusID == nil { focusID = items.first?.id }
        if let v = viewing, !ids.contains(v) { closeViewer() }
        app?.lockedCount = items.count
    }

    func item(_ id: String?) -> LockedItem? { id.flatMap { id in items.first { $0.id == id } } }
    private func index(_ id: String?) -> Int? { id.flatMap { id in items.firstIndex { $0.id == id } } }

    func thumb(_ item: LockedItem) -> CGImage? {
        if let t = thumbs[item.id] { return t }
        guard let src = CGImageSourceCreateWithData(item.thumb as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        thumbs[item.id] = img
        return img
    }

    /// What a command applies to: the open photo, else the selection, else the one under the cursor.
    var targets: [LockedItem] {
        if let v = item(viewing) { return [v] }
        if !selection.isEmpty { return items.filter { selection.contains($0.id) } }
        return item(focusID).map { [$0] } ?? []
    }

    // MARK: Moving around

    func click(_ id: String, command: Bool, shift: Bool) {
        if shift, let a = index(anchorID ?? focusID), let b = index(id) {
            selection = Set(items[min(a, b)...max(a, b)].map(\.id))
        } else if command {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            anchorID = id
        } else {
            selection = [id]
            anchorID = id
        }
        focusID = id
    }

    func moveFocus(by delta: Int, extend: Bool) {
        guard !items.isEmpty else { return }
        let from = index(focusID) ?? 0
        let to = max(0, min(items.count - 1, from + delta))
        let id = items[to].id
        if extend, let a = index(anchorID ?? focusID) {
            selection = Set(items[min(a, to)...max(a, to)].map(\.id))
        } else {
            selection = [id]
            anchorID = id
        }
        focusID = id
    }

    // MARK: Looking at one

    func open(_ id: String? = nil) {
        guard let it = item(id ?? focusID) else { return }
        focusID = it.id
        selection = [it.id]
        anchorID = it.id
        show(it)
    }

    private func show(_ it: LockedItem) {
        viewToken += 1
        let token = viewToken
        player?.pause()
        player = nil
        loader = nil
        viewError = nil
        image = thumb(it)                 // something to look at while the real one is decrypted
        withAnimation(Theme.swoosh) { viewing = it.id }
        let vault = self.vault
        if it.video {
            do {
                let reader = try vault.reader(it)
                let l = VaultVideoLoader(reader: reader, fileExtension: (it.name as NSString).pathExtension)
                guard let url = URL(string: "umbra-locked://item/\(it.id).\((it.name as NSString).pathExtension.lowercased())") else { return }
                let asset = AVURLAsset(url: url)
                asset.resourceLoader.setDelegate(l, queue: l.queue)
                loader = l
                let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                player = p
                p.play()
            } catch {
                viewError = (error as? VaultError)?.errorDescription ?? error.localizedDescription
            }
            return
        }
        Task {
            let rotation = it.rotation
            let result = await Task.detached(priority: .userInitiated) { () -> Result<CGImage, Error> in
                Result {
                    let data = try vault.data(it)
                    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                 kCGImageSourceThumbnailMaxPixelSize: 5120, kCGImageSourceShouldCacheImmediately: true]
                    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                          var img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                        throw VaultError.damaged("This photo was unlocked but can’t be shown.")
                    }
                    if rotation != 0 { img = Thumbs.rotate(img, quarterTurns: rotation) ?? img }
                    return img
                }
            }.value
            guard token == viewToken else { return }
            switch result {
            case .success(let img): image = img
            case .failure(let e): viewError = (e as? VaultError)?.errorDescription ?? e.localizedDescription
            }
        }
    }

    func closeViewer() {
        viewToken += 1
        player?.pause()
        player = nil
        loader = nil
        viewError = nil
        withAnimation(Theme.swoosh) { viewing = nil }
        image = nil
    }

    func step(_ delta: Int) {
        guard let i = index(viewing) else { return }
        let to = i + delta
        guard to >= 0, to < items.count else { return }
        focusID = items[to].id
        selection = [items[to].id]
        anchorID = items[to].id
        show(items[to])
    }

    func teardown() {
        viewToken += 1
        player?.pause()
        player = nil
        loader = nil
        image = nil
        thumbs = [:]
    }

    // MARK: Commands

    /// Decrypts the chosen items back into the library, where they came from, and takes them out of the album.
    func moveBack() {
        let list = targets
        guard !list.isEmpty, busy == nil, let app, let library = app.library else { return }
        let what = list.count == 1 ? "“\(list[0].name)”" : "\(list.count) items"
        app.ask(Confirm(title: "Move \(what) Back to the Library?",
                        message: "\(list.count == 1 ? "It goes" : "They go") back to the album \(list.count == 1 ? "it" : "they") came from, as ordinary files that Finder and other apps can see.",
                        confirmTitle: "Move Back", destructive: false, onConfirm: { [weak self] in
            guard let self else { return }
            self.closeViewer()
            let vault = self.vault
            let root = library.root
            self.run("Moving back", list) { it in
                let dir = it.folder.isEmpty ? root : root.appendingPathComponent(it.folder, isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dst = FileOps.uniqueURL(in: dir, name: it.name)
                try vault.extract(it, to: dst)
                vault.remove(it)
                return dst
            } done: { pairs, failed in
                for (it, url) in pairs {
                    let rel = String(url.path.dropFirst(root.path.count + 1))
                    library.restoreMarks(rel, favorite: it.favorite, rating: it.rating, rotation: it.rotation)
                }
                library.rescanSoon()
                app.showToast(failed == nil ? "lock.open" : "exclamationmark.triangle",
                              failed ?? "\(Fmt.count(pairs.count, "item")) moved back to the library")
            }
        }))
    }

    /// Decrypted copies in a folder of the user's choosing. The items stay in the album.
    func export() {
        let list = targets
        guard !list.isEmpty, busy == nil, let app, app.panelsEnabled else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "Choose where to put \(list.count == 1 ? "an unlocked copy" : "unlocked copies of these \(list.count) items")."
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        export(list, to: dir)
    }

    func export(_ list: [LockedItem], to dir: URL) {
        guard let app else { return }
        let vault = self.vault
        run("Exporting", list) { it in
            let dst = FileOps.uniqueURL(in: dir, name: it.name)
            try vault.extract(it, to: dst)
            return dst
        } done: { pairs, failed in
            app.showToast(failed == nil ? "square.and.arrow.up.on.square" : "exclamationmark.triangle",
                          failed ?? "Exported \(Fmt.count(pairs.count, "item"))", actionTitle: failed == nil ? "Show" : nil) {
                NSWorkspace.shared.activateFileViewerSelecting(pairs.map(\.1))
            }
        }
    }

    func delete() {
        let list = targets
        guard !list.isEmpty, busy == nil, let app else { return }
        let what = list.count == 1 ? "“\(list[0].name)”" : "\(list.count) items"
        app.ask(Confirm(title: "Delete \(what) for Good?",
                        message: "Locked items don’t go to the Trash. This can’t be undone.",
                        confirmTitle: "Delete", onConfirm: { [weak self] in
            guard let self else { return }
            self.closeViewer()
            let vault = self.vault
            self.run("Deleting", list) { it in
                vault.remove(it)
                return vault.folder
            } done: { pairs, _ in
                app.showToast("trash", "\(Fmt.count(pairs.count, "item")) deleted")
            }
        }))
    }

    /// Runs a file job for each item away from the main thread, then reloads the album.
    private func run(_ verb: String, _ list: [LockedItem], _ job: @escaping @Sendable (LockedItem) throws -> URL,
                     done: @escaping @MainActor ([(LockedItem, URL)], String?) -> Void) {
        busy = "\(verb)…"
        Task {
            var pairs: [(LockedItem, URL)] = []
            var failed: String?
            for (n, it) in list.enumerated() {
                if list.count > 1 { busy = "\(verb) \(n + 1) of \(list.count)…" }
                let r = await Task.detached(priority: .userInitiated) { Result { try job(it) } }.value
                switch r {
                case .success(let url): pairs.append((it, url))
                case .failure(let e): failed = (e as? VaultError)?.errorDescription ?? e.localizedDescription
                }
                if failed != nil { break }
            }
            busy = nil
            await reload()
            done(pairs, failed)
        }
    }

    // MARK: Keyboard

    func handleKey(_ k: KeyStroke) -> Bool {
        if busy != nil { return true }
        var c = ""
        if case .char(let s) = k.key { c = s }
        if k.cmd {
            switch (k.key, c) {
            case (_, "a"):
                if viewing == nil { selection = Set(items.map(\.id)) }
                return true
            case (_, "e"): export(); return true
            case (.delete, _): delete(); return true
            case (_, "l"):
                if k.shift { return true }
                return false                      // ⌘L still locks Umbra
            case (_, "6"), (_, "w"): app?.closeVault(); return true
            case (_, "/"): app?.perform(.shortcuts); return true
            default: return k.ctrl ? false : true
            }
        }
        if viewing != nil {
            switch k.key {
            case .escape, .ret: closeViewer()
            case .left, .up, .pageUp: step(-1)
            case .right, .down, .pageDown: step(1)
            case .home: if let f = items.first { focusID = f.id; open(f.id) }
            case .end: if let l = items.last { focusID = l.id; open(l.id) }
            case .space:
                if let p = player { p.timeControlStatus == .paused ? p.play() : p.pause() } else { closeViewer() }
            case .delete: delete()
            default:
                switch c {
                case "u": moveBack()
                case "k": if let p = player { p.timeControlStatus == .paused ? p.play() : p.pause() }
                case "j": if let p = player { p.seek(to: CMTime(seconds: max(0, p.currentTime().seconds - 5), preferredTimescale: 600)) }
                case "l": if let p = player { p.seek(to: CMTime(seconds: p.currentTime().seconds + 5, preferredTimescale: 600)) }
                case "?": app?.perform(.shortcuts)
                default: break
                }
            }
            return true
        }
        switch k.key {
        case .escape:
            if selection.count > 1 { selection = focusID.map { [$0] } ?? [] } else { app?.closeVault() }
        case .ret, .space: open()
        case .left: moveFocus(by: -1, extend: k.shift)
        case .right: moveFocus(by: 1, extend: k.shift)
        case .up: moveFocus(by: -columns, extend: k.shift)
        case .down: moveFocus(by: columns, extend: k.shift)
        case .home: moveFocus(by: -items.count, extend: k.shift)
        case .end: moveFocus(by: items.count, extend: k.shift)
        case .pageUp: moveFocus(by: -columns * 4, extend: k.shift)
        case .pageDown: moveFocus(by: columns * 4, extend: k.shift)
        case .delete: delete()
        default:
            switch c {
            case "u": moveBack()
            case "?": app?.perform(.shortcuts)
            default: break
            }
        }
        return true
    }

    var debugSummary: String {
        "locked items=\(items.count) unreadable=\(unreadable) sel=\(selection.count) focus=\(item(focusID)?.name ?? "-") viewing=\(item(viewing)?.name ?? "-") "
            + "image=\(image.map { "\($0.width)x\($0.height)" } ?? "-") video=\(player.map { "\($0.timeControlStatus == .playing ? "playing" : "waiting")@\(String(format: "%.1f", $0.currentTime().seconds))" } ?? "-") "
            + "error=\(viewError ?? "-") busy=\(busy ?? "-") names=[\(items.map(\.name).joined(separator: ","))]"
    }
}

// MARK: - The app's side

extension AppModel {
    /// Runs `then` once the password has been given in this session (Touch ID alone does not open the album).
    private func withVaultKey(_ reason: String, then: @escaping @MainActor (SymmetricKey) -> Void) {
        guard let root = library?.root else { return }
        if !hasPassword {
            ask(Confirm(title: "Set a Password First", message: "The Locked Album is encrypted with your Umbra password, so it needs one.",
                        confirmTitle: "Set a Password…", destructive: false, onConfirm: { [weak self] in self?.setPassword() }))
            return
        }
        if let key = vaultKey {
            then(key)
            return
        }
        passwordSheet = PasswordSheet(kind: .enter, title: "Locked Album", message: reason, confirmTitle: "Continue") { [weak self] current, _ in
            guard let self else { return nil }
            let result = await Task.detached(priority: .userInitiated) { Result { try LibraryLock.open(root, password: current) } }.value
            switch result {
            case .success(let key):
                self.vaultKey = key
                self.dismissModal()
                then(key)
                return nil
            case .failure(let e):
                return (e as? VaultError)?.errorDescription ?? e.localizedDescription
            }
        }
        present(.password)
    }

    func openVault() {
        guard let library, !locked, editor == nil, vault == nil else { return }
        withVaultKey("Type your Umbra password to open the Locked Album.") { [weak self] key in
            guard let self else { return }
            if self.slideshow != nil { self.stopSlideshow() }
            if self.viewerPresented { self.viewerDidClose() }
            let v = VaultModel(vault: Vault(root: library.root, key: key), app: self)
            withAnimation(Theme.swoosh) { self.vault = v }
            Task { await v.reload() }
        }
    }

    func closeVault() {
        guard let v = vault else { return }
        v.teardown()
        withAnimation(Theme.swoosh) { vault = nil }
    }

    /// Encrypts the chosen photos and videos into the Locked Album and removes the originals from the folder.
    func lockAway() {
        let items = targetItems
        guard let library, !items.isEmpty, !locked, editor == nil else { return }
        withVaultKey("Type your Umbra password to lock \(items.count == 1 ? "this" : "these") away.") { [weak self] key in
            guard let self else { return }
            let what = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) Items"
            self.ask(Confirm(title: "Move \(what) to the Locked Album?",
                             message: "\(items.count == 1 ? "It is" : "They are") encrypted with your password and removed from the library folder, so Finder and other apps no longer see \(items.count == 1 ? "it" : "them"). Without the password \(items.count == 1 ? "it" : "they") can never be opened.",
                             confirmTitle: "Lock Away", destructive: false, onConfirm: { [weak self] in
                self?.runLockAway(items, library: library, key: key)
            }))
        }
    }

    private func runLockAway(_ items: [MediaItem], library: Library, key: SymmetricKey) {
        if viewerPresented { viewerDidClose() }
        let vault = Vault(root: library.root, key: key)
        showToast("lock.fill", "Locking \(Fmt.count(items.count, "item"))…", progress: true)
        Task {
            var done: [MediaItem] = []
            var failed: String?
            for (n, it) in items.enumerated() {
                if items.count > 1 { showToast("lock.fill", "Locking \(n + 1) of \(items.count)…", progress: true) }
                let thumb = await Thumbs.shared.load(it, .small).flatMap { Thumbs.jpeg($0, quality: 0.8) } ?? Data()
                let r = await Task.detached(priority: .userInitiated) { () -> Result<LockedItem, Error> in
                    Result {
                        let attrs = try FileManager.default.attributesOfItem(atPath: it.url.path)
                        let draft = LockedItem(id: "", name: it.name, folder: it.folder, video: it.kind.isVideo, byteSize: it.fileSize,
                                               date: it.date.timeIntervalSince1970,
                                               created: (attrs[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                                               modified: (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                                               lockedAt: Date().timeIntervalSince1970, width: it.pixelWidth, height: it.pixelHeight,
                                               duration: it.duration, favorite: it.favorite, rating: it.rating, rotation: it.rotation,
                                               sha256: "", thumb: thumb)
                        let locked = try vault.add(it.url, draft: draft)
                        // Only now, with a checked encrypted copy in place, does the original go.
                        try FileManager.default.removeItem(at: it.url)
                        return locked
                    }
                }.value
                switch r {
                case .success:
                    done.append(it)
                    Thumbs.shared.forget(it)
                case .failure(let e):
                    failed = (e as? VaultError)?.errorDescription ?? e.localizedDescription
                }
                if failed != nil { break }
            }
            library.forgetMarks(done.map(\.id))
            selection.subtract(done.map(\.id))
            if let f = focusID, done.contains(where: { $0.id == f }) { focusID = nil }
            await library.rescan()
            refreshDisplay()
            lockedCount = Vault.count(root: library.root)
            if let failed {
                showToast("exclamationmark.triangle", done.isEmpty ? failed : "\(Fmt.count(done.count, "item")) locked, then: \(failed)")
            } else {
                showToast("lock.fill", "\(Fmt.count(done.count, "item")) moved to the Locked Album", actionTitle: "Open") { self.openVault() }
            }
        }
    }
}

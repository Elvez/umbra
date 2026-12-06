import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension AppModel {
    var context: ActionContext {
        if slideshow != nil { return .slideshow }
        return viewerPresented ? .viewer : .browse
    }

    func isAvailable(_ a: Action) -> Bool {
        // Locked: nothing but full screen. No command may reach the library.
        if locked { return a == .toggleFullscreen }
        guard a.spec.context.contains(context) else { return false }
        if editor != nil { return [.shortcuts, .toggleFullscreen, .lock].contains(a) }
        if vault != nil { return [.shortcuts, .toggleFullscreen, .lock, .lockedAlbum].contains(a) }
        if library == nil { return [.palette, .shortcuts, .settings, .switchLibrary, .toggleFullscreen].contains(a) }
        switch a {
        case .lockAway: return !targetIDs.isEmpty
        case .favorite, .rate0, .rate1, .rate2, .rate3, .rate4, .rate5, .rotateCW, .rotateCCW, .moveToAlbum, .delete, .deleteNow,
             .copy, .export, .reveal, .share, .setWallpaper, .openExternally:
            return !targetIDs.isEmpty
        case .edit: return targetIDs.count == 1 && targetItems.first?.kind.isVideo == false
        case .setCover: return targetIDs.count == 1 && (targetItems.first.map { !$0.folder.isEmpty } ?? false)
        case .renameAlbum, .deleteAlbum: return actionAlbum != nil
        case .playPause, .seekBack, .seekForward, .mute: return video != nil
        case .back: return canGoBack
        default: return true
        }
    }

    /// The album an album-level command refers to: the keyboard-focused one, else the one being viewed.
    var actionAlbum: String? {
        if focusArea == .sidebar, case .album(let p)? = sidebarFocus { return p }
        if destination == .albums, let f = albumFocus { return f }
        return currentAlbumPath
    }

    // MARK: - Dispatch

    func perform(_ action: Action) {
        guard isAvailable(action) else { return }
        switch action {
        case .palette: modal == .palette ? dismissModal() : present(.palette)
        case .shortcuts: modal == .shortcuts ? dismissModal() : present(.shortcuts)
        case .settings: modal == .settings ? dismissModal() : present(.settings)
        case .search:
            withAnimation(Theme.swoosh) { searchActive = true }
        case .toggleSidebar:
            withAnimation(Theme.swoosh) { prefs.s.sidebarVisible.toggle() }
            if !prefs.s.sidebarVisible { focusArea = .content }
        case .toggleInfo:
            withAnimation(Theme.swoosh) { prefs.s.infoVisible.toggle() }
        case .toggleFullscreen: window?.toggleFullScreen(nil)
        case .importMedia: importWithPanel()
        case .newAlbum: promptNewAlbum()
        case .switchLibrary: chooseLibrary()
        case .rescan:
            Task { await library?.rescan() }
            showToast("arrow.clockwise", "Library refreshed")
        case .revealLibrary:
            if let root = library?.root { NSWorkspace.shared.activateFileViewerSelecting([root]) }
        case .undo: runUndo()

        case .goAll: navigate(to: .all)
        case .goFavorites: navigate(to: .favorites)
        case .goVideos: navigate(to: .videos)
        case .goRecents: navigate(to: .recents)
        case .goAlbums: navigate(to: .albums)
        case .back: goBack()
        case .forward: goForward()
        case .focusSwitch: switchFocus()

        case .open: openFocused()
        case .close: closeViewer()
        case .selectAll: selectAll()
        case .deselect: escapeBrowse()
        case .zoomIn: viewerPresented ? zoom(to: viewerZoom * 1.5, animated: true) : setRowHeight(prefs.s.rowHeight * 1.25)
        case .zoomOut: viewerPresented ? zoom(to: viewerZoom / 1.5, animated: true) : setRowHeight(prefs.s.rowHeight / 1.25)
        case .cycleGroup:
            let all = GroupMode.allCases
            prefs.s.group = all[(all.firstIndex(of: prefs.s.group)! + 1) % all.count]
            showToast("calendar", "Grouped by \(prefs.s.group.title.lowercased())")
        case .toggleLayout:
            prefs.s.layout = prefs.s.layout == .justified ? .square : .justified
            showToast("square.grid.2x2", prefs.s.layout.title)

        case .favorite: toggleFavorite()
        case .rate0: rate(0)
        case .rate1: rate(1)
        case .rate2: rate(2)
        case .rate3: rate(3)
        case .rate4: rate(4)
        case .rate5: rate(5)
        case .rotateCW: library?.rotate(targetIDs, by: 1)
        case .rotateCCW: library?.rotate(targetIDs, by: -1)
        case .moveToAlbum:
            pickerTargets = targetIDs
            present(.albumPicker)
        case .delete: confirmDelete()
        case .deleteNow: trashTargets()
        case .copy: copyTargets()
        case .paste: pasteFromClipboard()
        case .export: exportTargets()
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting(targetItems.map(\.url))
        case .share: shareTargets()
        case .setCover:
            if let it = targetItems.first {
                library?.setCover(album: it.folder, item: it.id)
                showToast("photo.badge.checkmark", "Cover updated")
            }
        case .setWallpaper: setWallpaper()
        case .openExternally: targetItems.forEach { NSWorkspace.shared.open($0.url) }
        case .edit: openEditor()
        case .renameAlbum: if let a = actionAlbum { promptRenameAlbum(a) }
        case .deleteAlbum: if let a = actionAlbum { confirmDeleteAlbum(a) }

        case .toggleZoom:
            zoom(to: viewerZoom > 1.01 ? 1 : actualSizeZoom, animated: true)
        case .toggleFilmstrip: withAnimation(Theme.swoosh) { prefs.s.filmstrip.toggle() }
        case .toggleChrome: withAnimation(Theme.fade) { chromeHidden.toggle() }

        case .slideshow: startSlideshow()
        case .playPause: video?.toggle()
        case .seekBack: video?.seek(by: -5)
        case .seekForward: video?.seek(by: 5)
        case .mute: video?.toggleMute()

        case .lock: lockNow()
        case .lockedAlbum: vault == nil ? openVault() : closeVault()
        case .lockAway: lockAway()
        }
        prefs.saveIfNeeded()
    }

    // MARK: - Browsing helpers

    func setRowHeight(_ h: Double) {
        prefs.s.rowHeight = max(Settings.minRow, min(Settings.maxRow, h))
    }

    private func openFocused() {
        if destination == .albums {
            if let a = albumFocus ?? library?.albums.first?.id { navigate(to: .album(a)) }
        } else {
            openViewer()
        }
    }

    private func escapeBrowse() {
        if !selection.isEmpty {
            selection = []
        } else if !searchText.isEmpty || searchActive {
            searchText = ""
            withAnimation(Theme.swoosh) { searchActive = false }
        } else if filtersActive {
            kindFilter = .all
            favoritesOnly = false
            minRating = 0
        } else if case .album = destination, canGoBack {
            goBack()
        }
    }

    private func switchFocus() {
        guard prefs.s.sidebarVisible else { return }
        if focusArea == .content {
            focusArea = .sidebar
            sidebarFocus = destination
        } else {
            focusArea = .content
        }
    }

    /// Arrow keys while the sidebar has the keyboard.
    func moveSidebarFocus(_ delta: Int) {
        let rows = sidebarRows
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.destination == (sidebarFocus ?? destination) } ?? 0
        let n = max(0, min(rows.count - 1, i + delta))
        sidebarFocus = rows[n].destination
        navigate(to: rows[n].destination)
        focusArea = .sidebar
    }

    func setExpanded(_ expanded: Bool) {
        guard case .album(let p) = sidebarFocus ?? destination else { return }
        withAnimation(Theme.quick) {
            if expanded { expandedAlbums.insert(p) } else { expandedAlbums.remove(p) }
        }
    }

    /// Arrow keys on the Albums overview. `columns` is how many cards fit per row right now.
    func moveAlbumFocus(dx: Int, dy: Int) {
        guard let albums = library?.albums, !albums.isEmpty else { return }
        let cols = max(1, albumColumns)
        let i = albums.firstIndex { $0.id == albumFocus } ?? -1
        guard i >= 0 else { albumFocus = albums[0].id; return }
        let n = i + dx + dy * cols
        if albums.indices.contains(n) { albumFocus = albums[n].id }
    }

    // MARK: - Organise

    private func toggleFavorite() {
        guard let library else { return }
        let ids = targetIDs
        let on = library.toggleFavorite(ids)
        if !viewerPresented {
            showToast(on ? "heart.fill" : "heart.slash", on ? (ids.count == 1 ? "Added to Favorites" : "\(ids.count) added to Favorites") : "Removed from Favorites")
        }
    }

    private func rate(_ n: Int) {
        library?.setRating(targetIDs, n)
        if !viewerPresented { showToast(n == 0 ? "star.slash" : "star.fill", n == 0 ? "Rating cleared" : String(repeating: "★", count: n)) }
    }

    private func confirmDelete() {
        let items = targetItems
        guard !items.isEmpty else { return }
        let what = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items"
        ask(Confirm(title: "Move \(what) to the Trash?",
                    message: "You can undo this with ⌘Z, or put the files back from the Trash in Finder.",
                    confirmTitle: "Move to Trash",
                    onConfirm: { [weak self] in self?.trashTargets() }))
    }

    func trashTargets() {
        guard let library else { return }
        let ids = targetIDs
        guard !ids.isEmpty else { return }
        // Keep the keyboard cursor in place: the neighbour slides into the gap.
        let nextFocus: String? = {
            guard !viewerPresented, let last = ids.last.flatMap({ displayIndex[$0] }) else { return nil }
            let remaining = display.indices.first { $0 > last && !ids.contains(display[$0].id) } ?? display.indices.last { !ids.contains(display[$0].id) }
            return remaining.map { display[$0].id }
        }()
        var pairs: [(URL, URL)] = []
        withAnimation(Theme.swoosh) {
            pairs = library.trash(ids)
            refreshDisplay()
        }
        if let nextFocus, displayIndex[nextFocus] != nil {
            focusID = nextFocus
            selection = [nextFocus]
            anchorID = nextFocus
        }
        guard !pairs.isEmpty else {
            showToast("exclamationmark.triangle", "Couldn’t move to the Trash")
            return
        }
        let undo = { [weak self] in
            Task { @MainActor in
                await self?.library?.restore(pairs)
                self?.showToast("arrow.uturn.backward", pairs.count == 1 ? "Restored" : "\(pairs.count) items restored")
            }
            return ()
        }
        pushUndo("Move to Trash", undo)
        showToast("trash", pairs.count == 1 ? "Moved to Trash" : "\(pairs.count) items moved to Trash", actionTitle: "Undo") { [weak self] in
            self?.runUndo()
        }
    }

    func pushUndo(_ title: String, _ run: @escaping () -> Void) {
        undoStack.append((title, run))
        if undoStack.count > 30 { undoStack.removeFirst() }
    }

    func moveItems(_ ids: [String], toAlbum album: String) {
        guard let library, !ids.isEmpty else { return }
        var moved: [(String, String)] = []
        withAnimation(Theme.swoosh) {
            moved = library.move(ids, toAlbum: album)
            refreshDisplay()
        }
        guard !moved.isEmpty else { return }
        let name = album.isEmpty ? "Library" : (album as NSString).lastPathComponent
        let undo = { [weak self] in
            guard let self, let library = self.library else { return }
            withAnimation(Theme.swoosh) {
                for (old, new) in moved { library.move([new], toAlbum: (old as NSString).deletingLastPathComponent) }
                self.refreshDisplay()
            }
            self.showToast("arrow.uturn.backward", "Move undone")
        }
        pushUndo("Move", undo)
        showToast("rectangle.stack.badge.plus", moved.count == 1 ? "Moved to “\(name)”" : "\(moved.count) items moved to “\(name)”", actionTitle: "Undo") { [weak self] in
            self?.runUndo()
        }
    }

    private func copyTargets() {
        let urls = outgoingURLs(targetItems).map { $0 as NSURL }
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls)
        showToast("doc.on.doc", urls.count == 1 ? "Copied" : "\(urls.count) items copied")
    }

    private func pasteFromClipboard() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            importURLs(urls, intoAlbum: nil)
        } else if let library, let image = NSImage(pasteboard: pb), let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let dir = library.url(forAlbum: currentAlbumPath ?? "")
            let url = FileOps.uniqueURL(in: dir, name: "Pasted \(f.string(from: Date())).png")
            if (try? png.write(to: url)) != nil {
                library.rescanSoon()
                showToast("doc.on.clipboard", "Pasted image added")
            }
        } else {
            showToast("doc.on.clipboard", "Nothing to paste")
        }
    }

    private func exportTargets() {
        let items = targetItems
        guard !items.isEmpty, panelsEnabled else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "Choose where to copy \(items.count == 1 ? "this original" : "these \(items.count) originals")."
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        var n = 0
        var kept = 0
        for it in items {
            let r = copyOut(it, to: FileOps.uniqueURL(in: dir, name: it.name))
            if r.done { n += 1 }
            if r.locationKept { kept += 1 }
        }
        let note = kept > 0 ? " (\(kept) kept \(kept == 1 ? "its" : "their") location: RAW files can’t be rewritten)" : ""
        showToast("square.and.arrow.up.on.square", "Exported \(Fmt.count(n, "item"))\(note)", actionTitle: "Show") {
            NSWorkspace.shared.activateFileViewerSelecting([dir])
        }
    }

    private func shareTargets() {
        guard let view = window?.contentView, !automation else { return }
        let urls = outgoingURLs(targetItems)
        guard !urls.isEmpty else { return }
        let p = view.convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        NSSharingServicePicker(items: urls).show(relativeTo: NSRect(x: p.x, y: p.y, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    private func setWallpaper() {
        guard let it = targetItems.first, !it.kind.isVideo else { return }
        for screen in NSScreen.screens { try? NSWorkspace.shared.setDesktopImageURL(it.url, for: screen, options: [:]) }
        showToast("desktopcomputer", "Desktop picture set")
    }

    // MARK: - Import

    private func importWithPanel() {
        guard library != nil, panelsEnabled else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie, .folder]
        panel.prompt = "Add"
        panel.message = "Photos and videos are copied into \(currentAlbum.map { "“\($0.name)”" } ?? "your library"). Folders become albums."
        if panel.runModal() == .OK { importURLs(panel.urls, intoAlbum: nil) }
    }

    /// Adds files to the library. Things already inside the library are moved instead of copied.
    func importURLs(_ urls: [URL], intoAlbum album: String?) {
        guard let library, !urls.isEmpty, !locked else { return }
        let target = album ?? currentAlbumPath ?? ""
        let prefix = library.root.path + "/"
        let canonical = urls.map { u -> URL in
            ((try? u.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath).map { URL(fileURLWithPath: $0) } ?? u
        }
        let inside = canonical.filter { $0.path.hasPrefix(prefix) }
        let outside = canonical.filter { !$0.path.hasPrefix(prefix) }
        if !inside.isEmpty {
            // A drag from the grid: move the whole selection if the dragged photo is part of it.
            var ids = inside.map { String($0.path.dropFirst(prefix.count)) }.filter { library.item($0) != nil }
            if ids.count == 1, selection.contains(ids[0]), selection.count > 1 { ids = targetIDs }
            moveItems(ids, toAlbum: target)
        }
        guard !outside.isEmpty else { return }
        let name = target.isEmpty ? library.name : (target as NSString).lastPathComponent
        showToast("arrow.down.circle", "Adding to “\(name)”…", progress: true)
        Task { [weak self] in
            let made = await library.importFiles(outside, intoAlbum: target) { [weak self] n in
                self?.toast?.text = "Adding \(n.formatted()) to “\(name)”…"
            }
            guard let self else { return }
            self.refreshDisplay()
            if made.isEmpty {
                self.showToast("exclamationmark.triangle", "No photos or videos found to add")
            } else {
                self.showToast("checkmark.circle.fill", "Added \(Fmt.count(made.count, "item")) to “\(name)”", actionTitle: self.destination == .recents ? nil : "Show") { [weak self] in
                    self?.navigate(to: .recents)
                    self?.dismissToast()
                }
            }
        }
    }

    // MARK: - Albums

    func promptNewAlbum(moving ids: [String] = [], parent: String? = nil) {
        guard library != nil else { return }
        let parentPath = parent ?? (destination == .albums ? "" : currentAlbumPath ?? "")
        let inside = parentPath.isEmpty ? "" : " in “\((parentPath as NSString).lastPathComponent)”"
        ask(Prompt(title: "New Album",
                   message: ids.isEmpty ? "Albums are folders in your library\(inside)." : "\(Fmt.count(ids.count, "item")) will move into it.",
                   placeholder: "Album name", confirmTitle: "Create",
                   onSubmit: { [weak self] name in
                       guard let self, let library = self.library else { return nil }
                       do {
                           let rel = try library.createAlbum(named: name, in: parentPath)
                           if ids.isEmpty {
                               self.showToast("rectangle.stack.badge.plus", "Created “\((rel as NSString).lastPathComponent)”")
                               if self.destination == .albums { self.albumFocus = rel } else { self.navigate(to: .album(rel)) }
                           } else {
                               self.moveItems(ids, toAlbum: rel)
                           }
                           return nil
                       } catch {
                           return error.localizedDescription
                       }
                   }))
    }

    func promptRenameAlbum(_ path: String) {
        guard let album = library?.album(path) else { return }
        ask(Prompt(title: "Rename Album", message: "This renames the folder on disk.", placeholder: "Album name", confirmTitle: "Rename",
                   onSubmit: { [weak self] name in
                       guard let self, let library = self.library else { return nil }
                       do {
                           let new = try library.renameAlbum(path, to: name)
                           if case .album(let p) = self.destination, p == path || p.hasPrefix(path + "/") {
                               self.destination = .album(new + p.dropFirst(path.count))
                               self.prefs.s.lastDestination = self.destination.storageKey
                           }
                           if self.albumFocus == path { self.albumFocus = new }
                           if case .album(let p)? = self.sidebarFocus, p == path { self.sidebarFocus = .album(new) }
                           if self.expandedAlbums.remove(path) != nil { self.expandedAlbums.insert(new) }
                           self.refreshDisplay()
                           return nil
                       } catch {
                           return error.localizedDescription
                       }
                   }), initial: album.name)
    }

    func confirmDeleteAlbum(_ path: String) {
        guard let album = library?.album(path) else { return }
        let finish: (Bool) -> Void = { [weak self] keep in
            guard let self, let library = self.library else { return }
            if case .album(let p) = self.destination, p == path || p.hasPrefix(path + "/") {
                self.navigate(to: .albums, record: false)
            }
            let pair = withAnimation(Theme.swoosh) { library.deleteAlbum(path, keepItems: keep) }
            self.refreshDisplay()
            if self.albumFocus == path { self.albumFocus = nil }
            guard let pair else {
                self.showToast("exclamationmark.triangle", "Couldn’t delete “\(album.name)”")
                return
            }
            if keep {
                self.showToast("trash", "Deleted “\(album.name)”, photos kept")
            } else {
                self.pushUndo("Delete Album") { [weak self] in
                    Task { @MainActor in
                        await self?.library?.restore([pair])
                        self?.showToast("arrow.uturn.backward", "Restored “\(album.name)”")
                    }
                }
                self.showToast("trash", "Moved “\(album.name)” to Trash", actionTitle: "Undo") { [weak self] in self?.runUndo() }
            }
        }
        if album.totalCount == 0 && album.children.isEmpty {
            finish(false)
            return
        }
        ask(Confirm(title: "Delete “\(album.name)”?",
                    message: "The album holds \(Fmt.count(album.totalCount, "item")). Keep the photos and remove only the album, or move everything to the Trash.",
                    confirmTitle: "Keep Photos", destructive: false, alternateTitle: "Move All to Trash",
                    onConfirm: { finish(true) }, onAlternate: { finish(false) }))
    }

    // MARK: - Command palette

    /// Rows for the palette or the album picker, filtered by what has been typed.
    var paletteEntries: [PaletteEntry] {
        let q = paletteQuery.trimmingCharacters(in: .whitespaces).lowercased()
        var entries: [PaletteEntry] = []
        let albums = library?.allAlbumsFlat ?? []
        if modal == .albumPicker {
            let ids = pickerTargets
            for a in albums {
                entries.append(PaletteEntry(id: "album:" + a.id, title: a.name, subtitle: a.depth > 0 ? a.parentID : Fmt.count(a.totalCount, "item"),
                                            symbol: "rectangle.stack", coverID: a.coverID) { [weak self] in self?.moveItems(ids, toAlbum: a.id) })
            }
            entries.append(PaletteEntry(id: "root", title: "Library (No Album)", subtitle: "Move out of any album", symbol: "photo.on.rectangle.angled") { [weak self] in
                self?.moveItems(ids, toAlbum: "")
            })
            entries = AppModel.rank(entries, q)
            let typed = paletteQuery.trimmingCharacters(in: .whitespaces)
            let createTitle = typed.isEmpty ? "New Album…" : "Create Album “\(typed)”"
            entries.append(PaletteEntry(id: "new", title: createTitle, symbol: "plus") { [weak self] in
                guard let self, let library = self.library else { return }
                if typed.isEmpty {
                    self.promptNewAlbum(moving: ids, parent: "")
                } else if let rel = try? library.createAlbum(named: typed) {
                    self.moveItems(ids, toAlbum: rel)
                } else {
                    self.showToast("exclamationmark.triangle", "Couldn’t create “\(typed)”")
                }
            })
            return entries
        }
        for s in Action.specs where s.action != .palette && isAvailableForPalette(s.action) {
            entries.append(PaletteEntry(id: s.action.rawValue, title: s.title, subtitle: s.category.rawValue, symbol: s.symbol, keys: Array(s.keyLabels.prefix(1))) { [weak self] in
                self?.perform(s.action)
            })
        }
        for a in albums {
            entries.append(PaletteEntry(id: "go:" + a.id, title: a.name, subtitle: a.depth > 0 ? "Album in \(a.parentID)" : "Album", symbol: "rectangle.stack", coverID: a.coverID) { [weak self] in
                self?.navigate(to: .album(a.id))
            })
        }
        return AppModel.rank(entries, q)
    }

    /// The palette is shown on top of browse or viewer; availability is judged as if it were closed.
    private func isAvailableForPalette(_ a: Action) -> Bool { isAvailable(a) }

    /// Subsequence match with a bonus for prefixes and word starts.
    private static func rank(_ entries: [PaletteEntry], _ q: String) -> [PaletteEntry] {
        guard !q.isEmpty else { return entries }
        var scored: [(Int, Int, PaletteEntry)] = []
        for (n, e) in entries.enumerated() {
            let t = e.title.lowercased()
            var score = 0
            if t.hasPrefix(q) { score = 1000 }
            else if t.contains(" " + q) { score = 800 }
            else if t.contains(q) { score = 600 }
            else {
                var i = t.startIndex
                var matched = 0
                for ch in q {
                    guard let r = t[i...].firstIndex(of: ch) else { matched = -1; break }
                    i = t.index(after: r)
                    matched += 1
                }
                if matched > 0 { score = 100 + matched }
            }
            if score > 0 { scored.append((score, n, e)) }
        }
        return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.map(\.2)
    }

    func runPaletteSelection() {
        let entries = paletteEntries
        guard let e = entries[safe: paletteIndex] ?? entries.first else { return }
        dismissModal()
        e.run()
    }
}

// MARK: - Keyboard

/// One place decides what every key does, so the whole app is drivable without a mouse.
extension AppModel {
    /// Returns true when the key was consumed.
    func handleKey(_ k: KeyStroke, editingText: Bool) -> Bool {
        noteActivity()
        if locked { return handleLockKey(k, editingText: editingText) }
        if let modal { return handleModalKey(k, modal, editingText: editingText) }
        if k.cmd, !k.shift, !k.opt, !k.ctrl, k.key == .char("l"), hasPassword {
            lockNow()
            return true
        }
        if let editor { return editor.handleKey(k, editingText: editingText) }
        if let vault { return vault.handleKey(k) }

        if editingText {
            // The search field: let typing through, but give it a way out.
            switch k.key {
            case .escape:
                searchText = ""
                withAnimation(Theme.swoosh) { searchActive = false }
                window?.makeFirstResponder(nil)
                return true
            case .ret, .down, .tab:
                window?.makeFirstResponder(nil)
                focusArea = .content
                if focusID == nil, let first = display.first?.id {
                    focusID = first
                    selection = [first]
                    anchorID = first
                }
                return true
            default:
                return k.cmd && !["a", "c", "v", "x", "z"].contains(charOf(k)) ? runBound(k, in: .browse) : false
            }
        }

        if library == nil {
            // Welcome screen: Return picks a folder.
            if k.key == .ret { chooseLibrary(); return true }
            return runBound(k, in: .browse)
        }
        if slideshow != nil { return handleSlideshowKey(k) }
        if viewerPresented { return handleViewerKey(k) }
        if focusArea == .sidebar, handleSidebarKey(k) { return true }
        if destination == .albums, focusArea == .content, handleAlbumsKey(k) { return true }
        if focusArea == .content, destination != .albums, handleGridKey(k) { return true }
        return runBound(k, in: .browse)
    }

    private func charOf(_ k: KeyStroke) -> String {
        if case .char(let c) = k.key { return c }
        return ""
    }

    private func runBound(_ k: KeyStroke, in ctx: ActionContext) -> Bool {
        guard let a = Action.lookup(k, in: ctx) else { return false }
        perform(a)
        return true
    }

    private func handleGridKey(_ k: KeyStroke) -> Bool {
        guard !k.ctrl, !k.opt else { return false }
        if k.cmd {
            switch k.key {
            case .up: moveFocus(.home, extend: k.shift); return true
            case .down: moveFocus(.end, extend: k.shift); return true
            default: return false
            }
        }
        switch k.key {
        case .left: moveFocus(.left, extend: k.shift)
        case .right: moveFocus(.right, extend: k.shift)
        case .up: moveFocus(.up, extend: k.shift)
        case .down: moveFocus(.down, extend: k.shift)
        case .home: moveFocus(.home, extend: k.shift)
        case .end: moveFocus(.end, extend: k.shift)
        case .pageUp: moveFocus(.pageUp, extend: k.shift)
        case .pageDown: moveFocus(.pageDown, extend: k.shift)
        default: return false
        }
        return true
    }

    private func handleAlbumsKey(_ k: KeyStroke) -> Bool {
        guard !k.cmd, !k.ctrl, !k.opt else { return false }
        switch k.key {
        case .left: moveAlbumFocus(dx: -1, dy: 0)
        case .right: moveAlbumFocus(dx: 1, dy: 0)
        case .up: moveAlbumFocus(dx: 0, dy: -1)
        case .down: moveAlbumFocus(dx: 0, dy: 1)
        case .delete: if let a = albumFocus { confirmDeleteAlbum(a) }
        default: return false
        }
        return true
    }

    private func handleSidebarKey(_ k: KeyStroke) -> Bool {
        guard !k.cmd, !k.ctrl, !k.opt else { return false }
        switch k.key {
        case .up: moveSidebarFocus(-1)
        case .down: moveSidebarFocus(1)
        case .right:
            if case .album(let p)? = sidebarFocus, let a = library?.album(p), !a.children.isEmpty, !expandedAlbums.contains(p) {
                setExpanded(true)
            } else {
                focusArea = .content
            }
        case .left: setExpanded(false)
        case .ret, .space: focusArea = .content
        case .delete: if case .album(let p)? = sidebarFocus { confirmDeleteAlbum(p) }
        default: return false
        }
        return true
    }

    private func handleViewerKey(_ k: KeyStroke) -> Bool {
        if !k.cmd && !k.ctrl && !k.opt {
            switch k.key {
            case .left, .up, .pageUp:
                if k.shift, video != nil { video?.seek(by: -5) } else { viewerStep(-1) }
                return true
            case .right, .down, .pageDown:
                if k.shift, video != nil { video?.seek(by: 5) } else { viewerStep(1) }
                return true
            case .home: viewerGo(to: 0); return true
            case .end: viewerGo(to: display.count - 1); return true
            case .space:
                if video != nil { video?.toggle() } else { closeViewer() }
                return true
            default: break
            }
        }
        return runBound(k, in: .viewer)
    }

    private func handleSlideshowKey(_ k: KeyStroke) -> Bool {
        switch k.key {
        case .escape: stopSlideshow()
        case .space: slideshow?.paused.toggle()
        case .left: slideStep(-1)
        case .right: slideStep(1)
        case .up: prefs.s.slideInterval = max(1, prefs.s.slideInterval - 1); prefs.saveIfNeeded()
        case .down: prefs.s.slideInterval = min(30, prefs.s.slideInterval + 1); prefs.saveIfNeeded()
        default: return runBound(k, in: .slideshow)
        }
        return true
    }

    private func handleModalKey(_ k: KeyStroke, _ modal: Modal, editingText: Bool) -> Bool {
        if k.key == .escape {
            if !passwordBusy { dismissModal() }
            return true
        }
        switch modal {
        case .palette, .albumPicker:
            let count = paletteEntries.count
            switch k.key {
            case .down: paletteIndex = count == 0 ? 0 : min(count - 1, paletteIndex + 1); return true
            case .up: paletteIndex = max(0, paletteIndex - 1); return true
            case .ret: runPaletteSelection(); return true
            default:
                if k.cmd, charOf(k) == "k" { dismissModal(); return true }
                return !editingText
            }
        case .prompt:
            if k.key == .ret { submitPrompt(); return true }
            return !editingText
        case .confirm:
            if k.key == .ret, let c = confirm {
                dismissModal()
                c.onConfirm()
            } else if k.key == .delete, k.cmd, let c = confirm, let alt = c.onAlternate {
                dismissModal()
                alt()
            }
            return true
        case .shortcuts:
            if charOf(k) == "?" || (k.cmd && charOf(k) == "/") { dismissModal() }
            return true
        case .settings:
            if k.cmd, charOf(k) == "," { dismissModal(); return true }
            return !editingText
        case .password:
            if k.key == .ret { submitPassword(); return true }
            // Tab moves between the fields; typing goes to them.
            return !editingText && k.key != .tab
        }
    }
}

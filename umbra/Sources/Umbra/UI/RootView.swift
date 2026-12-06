import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        GeometryReader { geo in
            // The title bar strip: our top bar is drawn inside it, level with the traffic lights.
            let top = max(geo.safeAreaInsets.top, Theme.topBarHeight - 4)
            ZStack {
                Color.black
                if model.locked {
                    // Locked: the library, viewer, editor and every sheet are out of the window entirely.
                    LockScreen()
                        .zIndex(100)
                        .transition(.opacity)
                } else {
                    if model.library == nil {
                        WelcomeView()
                            .transition(.opacity)
                    } else {
                        BrowseView(topInset: top)
                            .transition(.opacity)
                    }
                    if model.viewerPresented {
                        ViewerView(topInset: top)
                            .zIndex(10)
                    }
                    if model.slideshow != nil {
                        SlideshowView()
                            .zIndex(20)
                            .transition(.opacity)
                    }
                    if let vault = model.vault {
                        VaultView(vault: vault, topInset: top)
                            .zIndex(24)
                            .transition(.opacity.combined(with: .scale(scale: 1.03)))
                    }
                    if let editor = model.editor {
                        EditorView(editor: editor, topInset: top)
                            .zIndex(25)
                            .transition(.opacity.combined(with: .scale(scale: 1.03)))
                    }
                    OverlayHost()
                        .zIndex(30)
                    if model.covered {
                        PrivacyCover()
                            .zIndex(90)
                            .transition(.opacity)
                    }
                }
            }
            .coordinateSpace(name: "root")
            .ignoresSafeArea()
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .tint(model.accent)
        .onChange(of: model.displayToken) { model.refreshDisplay() }
        .onChange(of: model.prefs.s) { model.prefs.saveIfNeeded() }
        .onChange(of: model.prefs.s.hideFromCapture) { model.applyCaptureSetting() }
        .onChange(of: model.editor == nil && model.vault == nil && !model.locked && (model.viewerPresented && model.chromeHidden || model.slideshow != nil)) { _, hide in
            (model.window as? MainWindow)?.setTrafficLights(hidden: hide)
        }
        .onDrop(of: [.fileURL], isTargeted: $model.dropTargeted) { providers in
            guard model.acceptsFiles else { return false }
            DropLoader.urls(from: providers) { urls in
                if model.library == nil, let dir = urls.first(where: { FileOps.isDirectory($0) }) {
                    model.openLibrary(at: dir)
                } else {
                    model.importURLs(urls, intoAlbum: nil)
                }
            }
            return true
        }
        .animation(Theme.swoosh, value: model.library == nil)
    }
}

/// Collects file URLs out of a drop.
enum DropLoader {
    static func urls(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let box = Box()
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { box.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = box.urls
            MainActor.assumeIsolated { completion(urls) }
        }
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [URL] = []
        func add(_ u: URL) { lock.lock(); list.append(u); lock.unlock() }
        var urls: [URL] { lock.lock(); defer { lock.unlock() }; return list }
    }
}

/// Sidebar, content and inspector side by side.
struct BrowseView: View {
    @Environment(AppModel.self) private var model
    let topInset: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            if model.prefs.s.sidebarVisible {
                Sidebar(topInset: topInset)
                    .frame(width: Theme.sidebarWidth)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            ZStack(alignment: .top) {
                content
                TopBar(height: topInset)
                SelectionBar()
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            if model.prefs.s.infoVisible {
                InfoPanel(item: model.focusID.flatMap { model.library?.item($0) }, count: model.selection.count, topInset: topInset)
                    .frame(width: Theme.infoWidth)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        let arrive = AnyTransition.asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.975)).combined(with: .offset(y: 10)),
            removal: .identity)
        if model.destination == .albums {
            AlbumsOverview(topInset: topInset)
                .transition(arrive)
        } else if model.display.isEmpty {
            EmptyState()
                .id("empty-" + model.destination.storageKey)
                .transition(arrive)
        } else {
            MediaGrid(topInset: topInset, headerHeight: model.currentAlbum?.children.isEmpty == false ? SubAlbumStrip.height : 0)
                .id(model.destination.storageKey)
                .transition(arrive)
        }
    }
}

// MARK: - Top bar

struct TopBar: View {
    @Environment(AppModel.self) private var model
    let height: CGFloat
    @FocusState private var searchFocused: Bool

    private var fullscreen: Bool { model.window?.styleMask.contains(.fullScreen) ?? false }

    var body: some View {
        HStack(spacing: 8) {
            IconButton(symbol: "sidebar.left", help: Action.toggleSidebar.hint) { model.perform(.toggleSidebar) }
            if model.canGoBack {
                IconButton(symbol: "chevron.left", help: Action.back.hint) { model.perform(.back) }
                    .transition(.scale.combined(with: .opacity))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(model.visibleSection.isEmpty || model.destination == .albums ? model.subtitle : model.visibleSection)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .animation(Theme.fade, value: model.visibleSection)
            }
            .padding(.leading, 4)
            .allowsHitTesting(false)
            Spacer(minLength: 12)
            if model.scanBusy {
                ScanPill()
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            controls
        }
        .padding(.leading, model.prefs.s.sidebarVisible || fullscreen ? 12 : 86)
        .padding(.trailing, 12)
        .frame(height: height)
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                LinearGradient(stops: [.init(color: .black.opacity(0.92), location: 0), .init(color: .black.opacity(0.7), location: 0.55), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: height + 30)
                    .allowsHitTesting(false)
                WindowDragArea().frame(height: height)
            }
        }
        .animation(Theme.swoosh, value: model.canGoBack)
        .animation(Theme.swoosh, value: model.scanBusy)
    }

    private var controls: some View {
        @Bindable var model = model
        return HStack(spacing: 1) {
            if model.destination != .albums {
                search
                filterMenu
                viewMenu
                IconButton(symbol: "minus.magnifyingglass", help: "Smaller Thumbnails   ⌘−") { model.perform(.zoomOut) }
                IconButton(symbol: "plus.magnifyingglass", help: "Bigger Thumbnails   ⌘+") { model.perform(.zoomIn) }
                IconButton(symbol: "play.fill", help: Action.slideshow.hint) { model.perform(.slideshow) }
            } else {
                IconButton(symbol: "rectangle.stack.badge.plus", help: Action.newAlbum.hint) { model.perform(.newAlbum) }
            }
            IconButton(symbol: "plus", help: Action.importMedia.hint) { model.perform(.importMedia) }
            IconButton(symbol: "command", help: Action.palette.hint) { model.perform(.palette) }
            if model.destination != .albums {
                IconButton(symbol: "sidebar.right", help: Action.toggleInfo.hint, active: model.prefs.s.infoVisible) { model.perform(.toggleInfo) }
            }
        }
        .padding(.horizontal, 5)
        .frame(height: 38)
        .glass(Capsule())
    }

    private var search: some View {
        @Bindable var model = model
        return HStack(spacing: 4) {
            IconButton(symbol: "magnifyingglass", help: Action.search.hint, active: model.searchActive && model.searchText.isEmpty == false) {
                withAnimation(Theme.swoosh) { model.searchActive.toggle() }
                if !model.searchActive { model.searchText = "" }
            }
            if model.searchActive {
                TextField("Search names, albums, dates…", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                    .frame(width: 190)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                if !model.searchText.isEmpty {
                    IconButton(symbol: "xmark.circle.fill", help: "Clear", size: 22) { model.searchText = "" }
                }
            }
        }
        .onChange(of: model.searchActive, initial: true) { _, on in searchFocused = on }
        .onChange(of: searchFocused) { _, on in
            if !on, model.searchText.isEmpty { withAnimation(Theme.swoosh) { model.searchActive = false } }
        }
    }

    private var filterMenu: some View {
        @Bindable var model = model
        return Menu {
            Picker("Show", selection: $model.kindFilter) {
                ForEach(KindFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Toggle("Favorites Only", isOn: $model.favoritesOnly)
            Picker("Rating", selection: $model.minRating) {
                Text("Any Rating").tag(0)
                ForEach(1...5, id: \.self) { n in Text(String(repeating: "★", count: n) + (n < 5 ? " & up" : "")).tag(n) }
            }
        } label: {
            MenuGlyph(symbol: model.filtersActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                      tint: model.filtersActive ? model.accent : nil)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Filter")
    }

    private var viewMenu: some View {
        @Bindable var prefs = model.prefs
        return Menu {
            Picker("Sort", selection: $prefs.s.sort) {
                ForEach(SortMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Group", selection: $prefs.s.group) {
                ForEach(GroupMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Layout", selection: $prefs.s.layout) {
                ForEach(LayoutStyle.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            Toggle("Show File Names", isOn: $prefs.s.showFilenames)
        } label: {
            MenuGlyph(symbol: "arrow.up.arrow.down")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Sort, Group and Layout")
    }
}

/// Icon used as a pull-down menu's label, matching `IconButton`.
struct MenuGlyph: View {
    let symbol: String
    var tint: Color? = nil
    @State private var hover = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13.8, weight: .medium))
            .foregroundStyle(tint ?? Theme.text.opacity(hover ? 1 : 0.82))
            .frame(width: 30, height: 30)
            .background(Circle().fill(Color.white.opacity(hover ? 0.11 : 0)))
            .contentShape(Circle())
            .onHover { hover = $0 }
    }
}

private struct ScanPill: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lib = model.library
        HStack(spacing: 7) {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.7)
                .frame(width: 14, height: 14)
            Text((lib?.scanTotal ?? 0) > 0 ? "Indexing \((lib?.scanDone ?? 0).formatted()) of \((lib?.scanTotal ?? 0).formatted())" : "Indexing…")
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.text2)
        }
        .padding(.horizontal, 11)
        .frame(height: 28)
        .glass(Capsule())
    }
}

extension AppModel {
    /// Only worth showing for scans that actually read new files.
    var scanBusy: Bool { (library?.scanning ?? false) && (library?.scanTotal ?? 0) > 40 }
}

// MARK: - Selection bar

/// Floats up from the bottom while photos are selected.
struct SelectionBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let n = model.selection.count
        ZStack {
            if n > 0, model.destination != .albums, !model.viewerPresented {
                HStack(spacing: 2) {
                    Text("\(n.formatted()) selected")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.text)
                        .contentTransition(.numericText())
                        .padding(.leading, 12)
                        .padding(.trailing, 6)
                    IconButton(symbol: "heart", help: Action.favorite.hint) { model.perform(.favorite) }
                    IconButton(symbol: "rotate.right", help: Action.rotateCW.hint) { model.perform(.rotateCW) }
                    if n == 1 {
                        IconButton(symbol: "slider.horizontal.3", help: Action.edit.hint) { model.perform(.edit) }
                    }
                    IconButton(symbol: "rectangle.stack.badge.plus", help: Action.moveToAlbum.hint) { model.perform(.moveToAlbum) }
                    IconButton(symbol: "square.and.arrow.up", help: Action.share.hint) { model.perform(.share) }
                    IconButton(symbol: "play.fill", help: Action.slideshow.hint) { model.perform(.slideshow) }
                    IconButton(symbol: "trash", help: Action.delete.hint) { model.perform(.delete) }
                    Rectangle().fill(Theme.hairline).frame(width: 1, height: 18).padding(.horizontal, 4)
                    IconButton(symbol: "xmark", help: "Deselect   Esc") { model.selection = [] }
                }
                .padding(.horizontal, 6)
                .frame(height: 42)
                .glass(Capsule())
                .shadow(color: .black.opacity(0.6), radius: 18, y: 8)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(Theme.bouncy, value: n > 0)
        .animation(Theme.quick, value: n)
    }
}

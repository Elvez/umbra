import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A small rounded thumbnail for an album cover (or any item id).
struct CoverThumb: View {
    @Environment(AppModel.self) private var model
    let itemID: String?
    var tier: Thumbs.Tier = .small
    var placeholder = "rectangle.stack"

    @State private var image: CGImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(white: 0.075)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity)
                } else {
                    Image(systemName: placeholder)
                        .font(.system(size: min(geo.size.width, geo.size.height) * 0.3, weight: .light))
                        .foregroundStyle(Theme.text3)
                }
            }
        }
        .task(id: (itemID ?? "") + "\(model.library?.version ?? 0)") {
            guard let id = itemID, let item = model.library?.item(id) else {
                image = nil
                return
            }
            if let hit = Thumbs.shared.cached(item, tier) { image = hit; return }
            let loaded = await Thumbs.shared.load(item, tier)
            guard !Task.isCancelled else { return }
            withAnimation(Theme.fade) { image = loaded }
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    let topInset: CGFloat
    @State private var albumsHover = false

    var body: some View {
        let rows = model.sidebarRows
        VStack(alignment: .leading, spacing: 0) {
            WindowDragArea()
                .frame(height: topInset)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 1) {
                    heading("Library")
                    ForEach(rows.prefix(4)) { SidebarRowView(row: $0) }
                    HStack {
                        heading("Albums")
                        Spacer()
                        IconButton(symbol: "plus", help: Action.newAlbum.hint, size: 22) { model.promptNewAlbum(parent: "") }
                            .opacity(albumsHover ? 1 : 0.45)
                            .padding(.trailing, 6)
                            .padding(.top, 14)
                    }
                    .onHover { albumsHover = $0 }
                    ForEach(rows.dropFirst(4)) { SidebarRowView(row: $0) }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            LockedAlbumRow()
            LibraryChip()
        }
        .background(Color.black)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .kerning(0.8)
            .foregroundStyle(Theme.text3)
            .padding(.leading, 10)
            .padding(.top, 18)
            .padding(.bottom, 5)
    }
}

/// The way into the Locked Album. It sits apart from the albums because it is not a folder you can see in Finder.
private struct LockedAlbumRow: View {
    @Environment(AppModel.self) private var model
    @State private var hover = false

    var body: some View {
        Button { model.perform(.lockedAlbum) } label: {
            HStack(spacing: 9) {
                Image(systemName: model.hasPassword ? "lock.fill" : "lock.open")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.hasPassword ? model.accent : Theme.text2)
                    .frame(width: 20)
                Text("Locked Album")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text.opacity(0.9))
                Spacer(minLength: 4)
                if model.lockedCount > 0 {
                    Text("\(model.lockedCount)")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.text3)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .onHover { hover = $0 }
        .help(Action.lockedAlbum.hint)
    }
}

private struct SidebarRowView: View {
    @Environment(AppModel.self) private var model
    let row: SidebarRow
    @State private var hover = false
    @State private var dropTarget = false

    private var albumPath: String? {
        if case .album(let p) = row.destination { return p }
        return nil
    }

    var body: some View {
        let selected = model.destination == row.destination
        let keyboard = model.focusArea == .sidebar && (model.sidebarFocus ?? model.destination) == row.destination
        HStack(spacing: 8) {
            if let path = albumPath {
                Group {
                    if row.hasChildren {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.text3)
                            .rotationEffect(.degrees(model.expandedAlbums.contains(path) ? 90 : 0))
                            .frame(width: 14, height: 22)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(Theme.quick) {
                                    if model.expandedAlbums.contains(path) { model.expandedAlbums.remove(path) } else { model.expandedAlbums.insert(path) }
                                }
                            }
                    } else {
                        Color.clear.frame(width: 14, height: 22)
                    }
                }
                .padding(.leading, CGFloat(row.depth) * 14 - 4)
                CoverThumb(itemID: row.coverID)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                Image(systemName: selected && row.destination == .favorites ? "heart.fill" : row.destination.symbol)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(selected ? model.accent : Theme.text2)
                    .frame(width: 22, height: 22)
                    .padding(.leading, 2)
            }
            Text(albumPath.map { ($0 as NSString).lastPathComponent } ?? (row.destination == .albums ? "All Albums" : row.destination.title))
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.text : Theme.text.opacity(0.82))
                .lineLimit(1)
            Spacer(minLength: 4)
            if row.count > 0 {
                Text(row.count.formatted())
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.text3)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 31)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(dropTarget ? model.accent.opacity(0.35) : Color.white.opacity(selected ? 0.11 : (hover ? 0.05 : 0)))
        )
        .overlay {
            if keyboard {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(model.accent, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            model.sidebarFocus = row.destination
            model.navigate(to: row.destination)
            model.focusArea = .content
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in
            let target: String? = albumPath ?? (row.destination == .all ? "" : nil)
            guard let target else { return false }
            DropLoader.urls(from: providers) { model.importURLs($0, intoAlbum: target) }
            return true
        }
        .contextMenu {
            if let path = albumPath {
                Button("Rename…") { model.promptRenameAlbum(path) }
                Button("New Album Inside…") { model.promptNewAlbum(parent: path) }
                Button("Show in Finder") {
                    if let lib = model.library { NSWorkspace.shared.activateFileViewerSelecting([lib.url(forAlbum: path)]) }
                }
                Divider()
                Button("Delete Album…") { model.confirmDeleteAlbum(path) }
            }
        }
        .animation(Theme.fade, value: hover)
        .animation(Theme.quick, value: selected)
    }
}

/// The library switcher pinned to the bottom of the sidebar.
private struct LibraryChip: View {
    @Environment(AppModel.self) private var model
    @State private var hover = false

    var body: some View {
        let lib = model.library
        Menu {
            Section("Library") {
                Button("Show in Finder") { model.perform(.revealLibrary) }
                Button("Refresh") { model.perform(.rescan) }
            }
            let others = model.prefs.s.recentLibraries.filter { $0 != lib?.root.path && FileOps.isDirectory(URL(fileURLWithPath: $0)) }
            if !others.isEmpty {
                Section("Recent") {
                    ForEach(others, id: \.self) { path in
                        Button((path as NSString).lastPathComponent) { model.openLibrary(at: URL(fileURLWithPath: path)) }
                    }
                }
            }
            Divider()
            Button("Open Another Library…") { model.perform(.switchLibrary) }
            Button("Close Library") { model.closeLibrary() }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text2)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(lib?.name ?? "No Library")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(lib.map { ($0.root.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? "")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.text3)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.text3)
            }
            .padding(.horizontal, 9)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(hover ? 0.09 : 0.05)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hover = $0 }
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
        .padding(.top, 6)
    }
}

// MARK: - Albums overview

struct AlbumsOverview: View {
    @Environment(AppModel.self) private var model
    let topInset: CGFloat

    var body: some View {
        let albums = model.library?.albums ?? []
        GeometryReader { geo in
            let side: CGFloat = 26
            let spacing: CGFloat = 22
            let cols = max(2, Int((geo.size.width - side * 2 + spacing) / (210 + spacing)))
            let _ = { model.albumColumns = cols }()
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    if albums.isEmpty {
                        emptyState
                            .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: cols), spacing: 26) {
                            ForEach(albums) { album in
                                AlbumCard(album: album, focused: model.albumFocus == album.id && model.focusArea == .content)
                                    .id(album.id)
                                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                            }
                        }
                        .padding(.horizontal, side)
                        .padding(.top, topInset + 18)
                        .padding(.bottom, 60)
                    }
                }
                .onChange(of: model.albumFocus) { _, id in
                    if let id { withAnimation(Theme.quick) { proxy.scrollTo(id) } }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack")
                .font(.system(size: 44, weight: .thin))
                .foregroundStyle(Theme.text3)
            Text("No Albums Yet")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.text)
            Text("An album is a folder inside your library. Make one, then move photos into it with M.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            Button("New Album") { model.perform(.newAlbum) }
                .buttonStyle(PillButtonStyle(prominent: true, accent: model.accent))
                .padding(.top, 6)
        }
    }
}

/// An album drawn as a small stack of prints: the cover on top, two sheets peeking out behind.
struct AlbumCard: View {
    @Environment(AppModel.self) private var model
    let album: Album
    var focused = false
    var compact = false

    @State private var hover = false
    @State private var dropTarget = false

    var body: some View {
        let radius: CGFloat = compact ? 10 : 14
        let lifted = hover || focused || dropTarget
        VStack(alignment: .leading, spacing: compact ? 7 : 10) {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(white: 0.13))
                    .padding(.horizontal, compact ? 12 : 20)
                    .offset(y: lifted ? -14 : -10)
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color(white: 0.21))
                    .padding(.horizontal, compact ? 6 : 10)
                    .offset(y: lifted ? -7 : -5)
                CoverThumb(itemID: album.coverID, tier: compact ? .small : .large)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(focused || dropTarget ? model.accent : Color.white.opacity(0.08), lineWidth: focused || dropTarget ? 2.5 : 0.5)
                    }
                    .shadow(color: .black.opacity(0.7), radius: lifted ? 16 : 6, y: lifted ? 10 : 3)
            }
            .aspectRatio(compact ? 1.25 : 1.2, contentMode: .fit)
            .scaleEffect(lifted ? 1.025 : 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(album.name)
                    .font(.system(size: compact ? 12 : 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(compact ? "\(album.totalCount.formatted())" : subtitle)
                    .font(.system(size: compact ? 10.5 : 12).monospacedDigit())
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .padding(.top, 10)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            model.albumFocus = album.id
            model.navigate(to: .album(album.id))
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in
            DropLoader.urls(from: providers) { model.importURLs($0, intoAlbum: album.id) }
            return true
        }
        .contextMenu {
            Button("Open") { model.navigate(to: .album(album.id)) }
            Button("Rename…") { model.promptRenameAlbum(album.id) }
            Button("New Album Inside…") { model.promptNewAlbum(parent: album.id) }
            Button("Show in Finder") {
                if let lib = model.library { NSWorkspace.shared.activateFileViewerSelecting([lib.url(forAlbum: album.id)]) }
            }
            Divider()
            Button("Delete Album…") { model.confirmDeleteAlbum(album.id) }
        }
        .animation(Theme.bouncy, value: lifted)
    }

    private var subtitle: String {
        var s = Fmt.count(album.totalCount, "item")
        if !album.children.isEmpty { s += "  ·  " + Fmt.count(album.children.count, "album") }
        let range = Fmt.range(album.oldest, album.newest)
        if !range.isEmpty, album.children.isEmpty { s += "  ·  " + range }
        return s
    }
}

/// Albums nested inside the one being viewed, as a scrolling row above its photos.
struct SubAlbumStrip: View {
    static let height: CGFloat = 148
    let album: Album

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(album.children) { child in
                    AlbumCard(album: child, compact: true)
                        .frame(width: 124)
                }
            }
            .padding(.horizontal, 18)
        }
        .scrollIndicators(.never)
        .frame(height: SubAlbumStrip.height - 8, alignment: .top)
    }
}

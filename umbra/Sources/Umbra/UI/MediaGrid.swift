import SwiftUI
import AppKit

/// Remembers the last computed layout so body re-evaluations (selection, hover…) don't recompute it.
final class LayoutCache {
    private var key: (Int, GridLayout.Config)?
    private var value = GridLayout()

    func layout(version: Int, config: GridLayout.Config, items: [MediaItem], sections: [GridSection]) -> GridLayout {
        if let key, key.0 == version, key.1 == config { return value }
        value = GridLayout.compute(aspects: items.map(\.aspect), sections: sections, config: config)
        key = (version, config)
        return value
    }
}

/// The part of the settings that changes thumbnail geometry.
private struct GridLook: Equatable {
    var rowHeight: Double
    var gap: Double
    var style: LayoutStyle
}

struct MediaGrid: View {
    @Environment(AppModel.self) private var model
    let topInset: CGFloat
    var headerHeight: CGFloat = 0        // room for the sub-album strip, which scrolls with the photos

    @State private var band = 0
    @State private var position = ScrollPosition(edge: .top)
    @State private var look: GridLook?
    @State private var fade: CGFloat = 1
    @State private var swapScale: CGFloat = 1
    @State private var swapAnchor: UnitPoint = .center
    @State private var swapTask: Task<Void, Never>?
    @State private var cache = LayoutCache()

    private var desiredLook: GridLook {
        GridLook(rowHeight: model.prefs.s.rowHeight, gap: model.prefs.s.gap, style: model.prefs.s.layout)
    }

    private func config(_ look: GridLook, width: CGFloat) -> GridLayout.Config {
        let grouped = model.sections.first.map { !$0.title.isEmpty } ?? false
        return GridLayout.Config(width: width, rowHeight: look.rowHeight, gap: look.gap, style: look.style,
                                 topInset: topInset + 8 + headerHeight, bottomInset: 96, sideInset: 14, headerHeight: grouped ? 46 : 0)
    }

    var body: some View {
        GeometryReader { geo in
            let current = look ?? desiredLook
            let layout = cache.layout(version: model.displayVersion, config: config(current, width: geo.size.width),
                                      items: model.display, sections: model.sections)
            let _ = publish(layout, frame: geo.frame(in: .named("root")))
            ScrollView(.vertical) {
                GridCanvas(layout: layout, band: band, viewportHeight: geo.size.height, stripTop: headerHeight > 0 ? topInset + 4 : nil)
                    .frame(width: geo.size.width, height: max(layout.contentHeight, geo.size.height), alignment: .topLeading)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, y in
                model.grid.scrollY = y
                let b = Int((y / 120).rounded(.down))
                if b != band { band = b }
            }
            .opacity(fade)
            .scaleEffect(swapScale, anchor: swapAnchor)
            .onChange(of: desiredLook) { old, new in swap(from: old, to: new, size: geo.size) }
            .onChange(of: band, initial: true) { updateVisibleSection() }
            .onChange(of: model.displayVersion) { updateVisibleSection() }
            .onAppear {
                if look == nil { look = desiredLook }
                model.grid.scrollTo = { y, animated in
                    if animated {
                        withAnimation(Theme.quick) { position.scrollTo(y: y) }
                    } else {
                        position.scrollTo(y: y)
                    }
                }
            }
        }
    }

    private func publish(_ layout: GridLayout, frame: CGRect) {
        model.grid.layout = layout
        model.grid.viewport = frame
    }

    private func updateVisibleSection() {
        let y = model.grid.scrollY + topInset + 60
        var title = ""
        if model.grid.scrollY > 40, let s = model.grid.layout.sectionIndex(atY: y), let sec = model.sections[safe: s] {
            title = sec.subtitle.isEmpty || sec.title.count > 9 ? sec.title : "\(sec.title) \(sec.subtitle)"
        }
        if title != model.visibleSection { model.visibleSection = title }
    }

    /// Changing thumbnail size: the grid dips out while scaling toward the new size, re-lays out around
    /// the same photo, and settles back in. The scroll jump happens while it is invisible.
    private func swap(from old: GridLook, to new: GridLook, size: CGSize) {
        guard look != nil else { look = new; return }
        let g = model.grid
        let anchor: Int? = {
            if let f = model.focusID, let i = model.displayIndex[f], g.isVisible(i) { return i }
            return g.firstVisibleIndex
        }()
        let anchorFrame = anchor.flatMap { g.layout.frames[safe: $0] }
        let screenY = anchorFrame.map { $0.minY - g.scrollY }
        let ratio = CGFloat(new.rowHeight / max(old.rowHeight, 1))
        if let f = anchorFrame, let sy = screenY, size.width > 0, size.height > 0 {
            swapAnchor = UnitPoint(x: f.midX / size.width, y: (sy + f.height / 2) / size.height)
        }
        swapTask?.cancel()
        let alreadyHidden = fade < 0.05
        if !alreadyHidden {
            withAnimation(.easeIn(duration: 0.1)) {
                fade = 0
                swapScale = pow(ratio, 0.3)
            }
        }
        swapTask = Task { @MainActor in
            if !alreadyHidden { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            look = new
            let next = cache.layout(version: model.displayVersion, config: config(new, width: size.width),
                                    items: model.display, sections: model.sections)
            if let a = anchor, let sy = screenY, let f = next.frames[safe: a] {
                let y = max(0, min(f.minY - sy, next.contentHeight - size.height))
                position.scrollTo(y: y)
                model.grid.scrollY = y
                band = Int((y / 120).rounded(.down))
            }
            swapScale = pow(ratio, -0.3)
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            withAnimation(Theme.swoosh) {
                fade = 1
                swapScale = 1
            }
        }
    }
}

/// Only the rows near the viewport exist as views; everything else is just numbers in the layout.
private struct GridCanvas: View {
    @Environment(AppModel.self) private var model
    let layout: GridLayout
    let band: Int
    let viewportHeight: CGFloat
    var stripTop: CGFloat? = nil

    var body: some View {
        let y0 = CGFloat(band) * 120
        let minY = y0 - viewportHeight * 0.75
        let maxY = y0 + viewportHeight * 1.75 + 120
        let items = model.display
        let range = layout.itemRange(minY: minY, maxY: maxY).clamped(to: 0..<min(items.count, layout.frames.count))
        let s = model.prefs.s
        let heroID = model.viewerPresented ? model.viewerItem?.id : nil
        let multi = model.selection.count > 1

        ZStack(alignment: .topLeading) {
            Color.clear
            if let stripTop, let album = model.currentAlbum, !album.children.isEmpty {
                SubAlbumStrip(album: album)
                    .frame(width: layout.width, alignment: .leading)
                    .offset(y: stripTop)
            }
            ForEach(layout.headers.filter { $0.rect.maxY >= minY && $0.rect.minY <= maxY }, id: \.section) { h in
                if let sec = model.sections[safe: h.section] {
                    SectionHeader(section: sec)
                        .frame(width: h.rect.width, height: h.rect.height, alignment: .bottomLeading)
                        .offset(x: h.rect.minX, y: h.rect.minY)
                }
            }
            ForEach(Array(zip(range, items[range])), id: \.1.id) { index, item in
                let f = layout.frames[index]
                ThumbCell(item: item, size: f.size,
                          selected: model.selection.contains(item.id),
                          focused: model.focusID == item.id && (multi || model.focusArea == .content),
                          anySelected: !model.selection.isEmpty,
                          hidden: heroID == item.id,
                          radius: s.cornerRadius, accent: model.accent, showName: s.showFilenames)
                    .frame(width: f.width, height: f.height)
                    .offset(x: f.minX, y: f.minY)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
    }
}

private struct SectionHeader: View {
    @Environment(AppModel.self) private var model
    let section: GridSection
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(section.title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.text)
            Text(section.subtitle)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.text2)
            Spacer()
            Text(hover ? "Select" : "\(section.range.count)")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(hover ? model.accent : Theme.text3)
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 9)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.select(range: section.range) }
        .help("Select everything in this group")
    }
}

/// One thumbnail. Loads its own image, off the main thread, and cancels when it scrolls away.
struct ThumbCell: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem
    let size: CGSize
    let selected: Bool
    let focused: Bool
    let anySelected: Bool
    let hidden: Bool
    let radius: Double
    let accent: Color
    let showName: Bool

    @State private var image: CGImage?
    @State private var hover = false

    private var tier: Thumbs.Tier { Thumbs.Tier.forCell(size) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            Theme.placeholder
            if let image = image ?? Thumbs.shared.anyCached(item) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .transition(.opacity)
            }
            if hover && !selected { Color.white.opacity(0.07) }
            badges
        }
        .clipShape(shape)
        .scaleEffect(selected ? 0.9 : 1)
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: radius + 3, style: .continuous)
                    .strokeBorder(accent, lineWidth: focused ? 3 : 2)
                    .shadow(color: accent.opacity(focused ? 0.7 : 0), radius: 8)
            }
        }
        .overlay(alignment: .topLeading) { checkmark }
        .opacity(hidden ? 0 : 1)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.tap(item.id) }
        .onDrag { NSItemProvider(object: (model.outgoingURLs([item]).first ?? item.url) as NSURL) }
        .contextMenu { ItemMenu(item: item) }
        .animation(Theme.bouncy, value: selected)
        .animation(Theme.fade, value: hover)
        .task(id: "\(item.cacheKey)|\(item.rotation)|\(tier.rawValue)") {
            if let hit = Thumbs.shared.cached(item, tier) {
                image = hit
                return
            }
            let loaded = await Thumbs.shared.load(item, tier)
            guard !Task.isCancelled, let loaded else { return }
            withAnimation(.easeOut(duration: 0.18)) { image = loaded }
        }
    }

    @ViewBuilder
    private var checkmark: some View {
        if selected || (hover && anySelected) {
            Button {
                model.toggleSelected(item.id)
            } label: {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.9), selected ? accent : Color.clear)
                    .shadow(color: .black.opacity(0.5), radius: 3)
                    .padding(selected ? 10 : 6)
            }
            .buttonStyle(.plain)
            .transition(.scale(scale: 0.5).combined(with: .opacity))
        }
    }

    private var badges: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if showName {
                Text(item.name)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 7)
                    .padding(.bottom, 2)
            }
            HStack(spacing: 5) {
                if item.favorite {
                    Image(systemName: "heart.fill").font(.system(size: 11, weight: .bold))
                }
                if item.rating > 0 {
                    HStack(spacing: 1.5) {
                        Image(systemName: "star.fill").font(.system(size: 8.5, weight: .bold))
                        Text("\(item.rating)").font(.system(size: 10.5, weight: .bold, design: .rounded))
                    }
                }
                Spacer(minLength: 0)
                if item.kind.isVideo {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill").font(.system(size: 8))
                        Text(Fmt.duration(item.duration)).font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(.black.opacity(0.55)))
                } else if item.kind == .gif || item.kind == .raw {
                    Text(item.kind == .gif ? "GIF" : "RAW")
                        .font(.system(size: 9, weight: .heavy))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.55)))
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
            .padding(6)
        }
        .background(alignment: .bottom) {
            if showName || item.favorite || item.rating > 0 {
                LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .bottom, endPoint: .top)
                    .frame(height: showName ? 52 : 34)
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

/// Right-click menu for a photo. Acts on the whole selection when the photo is part of it.
struct ItemMenu: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem

    private func run(_ a: Action) {
        model.prepareContext(item.id)
        model.perform(a)
    }

    private func entry(_ a: Action, _ title: String? = nil) -> some View {
        Button {
            run(a)
        } label: {
            Label(title ?? a.title, systemImage: a.symbol)
        }
    }

    var body: some View {
        entry(.open)
        Divider()
        entry(.favorite, item.favorite ? "Remove from Favorites" : "Favorite")
        Menu {
            ForEach([Action.rate5, .rate4, .rate3, .rate2, .rate1], id: \.self) { a in
                Button(String(repeating: "★", count: Int(a.rawValue.suffix(1)) ?? 0)) { run(a) }
            }
            Divider()
            Button("Clear Rating") { run(.rate0) }
        } label: {
            Label("Rating", systemImage: "star")
        }
        if !item.kind.isVideo {
            entry(.edit)
            entry(.rotateCW)
            entry(.rotateCCW)
        }
        Divider()
        entry(.moveToAlbum)
        entry(.lockAway)
        if !item.folder.isEmpty { entry(.setCover) }
        Divider()
        entry(.copy)
        entry(.share)
        entry(.export)
        entry(.reveal)
        entry(.openExternally)
        if !item.kind.isVideo { entry(.setWallpaper) }
        Divider()
        entry(.deleteNow, "Move to Trash")
    }
}

/// What the content area shows when there is nothing to show.
struct EmptyState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let (symbol, title, hint): (String, String, String) = {
            if !model.searchText.isEmpty { return ("magnifyingglass", "No Results", "Nothing matches “\(model.searchText)”. Press Esc to clear the search.") }
            if model.filtersActive { return ("line.3.horizontal.decrease.circle", "Nothing Matches the Filter", "Press Esc to clear the filter.") }
            switch model.destination {
            case .favorites: return ("heart", "No Favorites Yet", "Press F on any photo to keep it here.")
            case .videos: return ("play.rectangle", "No Videos", "Videos you add to the library show up here.")
            case .album: return ("rectangle.stack", "This Album Is Empty", "Drop photos here, or press ⌘⇧I to add some.")
            default: return ("photo.on.rectangle.angled", "Your Library Is Empty", "Drop photos or folders anywhere in this window, or press ⌘⇧I.")
            }
        }()
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .thin))
                .foregroundStyle(Theme.text3)
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Theme.text)
            Text(hint)
                .font(.system(size: 13))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            if model.searchText.isEmpty, !model.filtersActive, model.destination != .favorites, model.destination != .videos {
                Button("Add Photos & Videos…") { model.perform(.importMedia) }
                    .buttonStyle(PillButtonStyle(prominent: true, accent: model.accent))
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

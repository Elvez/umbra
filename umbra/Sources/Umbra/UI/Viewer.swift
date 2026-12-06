import SwiftUI
import AppKit
import AVFoundation

/// The full-window viewer. A photo opens by flying out of its thumbnail and closes by flying back.
struct ViewerView: View {
    @Environment(AppModel.self) private var model
    let topInset: CGFloat

    @State private var progress: CGFloat = 0        // 0 = sitting in the grid, 1 = fully open
    @State private var source: CGRect?               // the thumbnail's frame in window coordinates
    @State private var pointerActive = true
    @State private var idleTask: Task<Void, Never>?
    @State private var panStart: CGSize?
    @State private var opened = false                // true once the opening flight has landed

    private var chromeVisible: Bool { pointerActive && !model.chromeHidden && progress > 0.5 && !model.viewerClosing }

    var body: some View {
        GeometryReader { geo in
            let infoWidth = model.prefs.s.infoVisible ? Theme.infoWidth : 0
            let bounds = CGRect(x: 0, y: 0, width: max(geo.size.width - infoWidth, 200), height: geo.size.height)
            let pull = model.viewerPull
            ZStack(alignment: .topLeading) {
                Color.black
                    .opacity(Double(progress) * Double(1 - min(pull / 500, 0.55)))
                    .contentShape(Rectangle())
                    .onTapGesture { model.closeViewer() }
                pages(bounds)
                    .frame(width: bounds.width, height: bounds.height)
                    .clipped()
                    .allowsHitTesting(!model.viewerClosing)
                ViewerChrome(bounds: bounds, topInset: topInset)
                    .frame(width: bounds.width, height: bounds.height)
                    .opacity(chromeVisible ? 1 : 0)
                    .allowsHitTesting(chromeVisible)
                    // Controls wait for the photo to cover the grid's own title bar before fading in.
                    .animation(.easeInOut(duration: 0.25).delay(chromeVisible && progress < 1.01 && !opened ? 0.2 : 0), value: chromeVisible)
                if model.prefs.s.infoVisible {
                    InfoPanel(item: model.viewerItem, count: 1, topInset: topInset)
                        .frame(width: Theme.infoWidth, height: geo.size.height)
                        .offset(x: bounds.width)
                        .opacity(Double(progress))
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .onContinuousHover { _ in wake() }
            .onAppear {
                model.viewerBounds = bounds.size
                source = thumbnailFrame()
                withAnimation(Theme.swoosh, completionCriteria: .logicallyComplete) { progress = 1 } completion: { opened = true }
                wake()
            }
            .onChange(of: bounds.size, initial: true) { _, s in model.viewerBounds = s }
            .onChange(of: model.viewerClosing) { _, closing in if closing { close() } }
            .onChange(of: model.viewerIndex) { wake(brief: true) }
        }
    }

    /// Where the current photo's thumbnail is on screen right now, if the grid is showing it.
    private func thumbnailFrame() -> CGRect? {
        let g = model.grid
        guard model.destination != .albums, let f = g.frameInWindow(model.viewerIndex), f.intersects(g.viewport) else { return nil }
        return f
    }

    private func close() {
        idleTask?.cancel()
        source = thumbnailFrame()
        withAnimation(Theme.swoosh, completionCriteria: .logicallyComplete) {
            progress = 0
            model.viewerZoom = 1
            model.viewerPan = .zero
            model.viewerPull = 0
            model.viewerDrag = 0
        } completion: {
            model.viewerDidClose()
        }
    }

    /// Shows the controls, then lets them fade once the pointer rests.
    private func wake(brief: Bool = false) {
        if !brief, !pointerActive { pointerActive = true }
        idleTask?.cancel()
        idleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            pointerActive = false
            if NSApp.isActive, !model.automation { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    private func pages(_ bounds: CGRect) -> some View {
        let items = model.display
        let i = model.viewerIndex
        let lo = max(0, i - 1), hi = min(items.count - 1, i + 1)
        let visible = lo <= hi ? Array(zip(lo...hi, items[lo...hi])) : []
        let pull = model.viewerPull
        return ZStack {
            ForEach(visible, id: \.1.id) { index, item in
                let current = index == i
                ViewerPage(item: item, isCurrent: current, bounds: bounds, source: current ? source : nil, progress: progress)
                    .offset(x: CGFloat(index - i) * (bounds.width + 48) + model.viewerDrag)
                    .opacity(current ? (source == nil ? Double(progress) : 1) : Double(progress))
            }
        }
        .scaleEffect(1 - min(pull / 1100, 0.22))
        .offset(y: pull * 0.55)
        .gesture(drag(bounds))
    }

    /// Mouse drag: pan when zoomed in, otherwise flick between photos or pull down to close.
    private func drag(_ bounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { v in
                if model.viewerZoom > 1.01 {
                    if panStart == nil { panStart = model.viewerPan }
                    let s = panStart ?? .zero
                    model.viewerPan = model.clampedPan(CGSize(width: s.width + v.translation.width, height: s.height + v.translation.height), zoom: model.viewerZoom)
                } else if abs(v.translation.width) >= abs(v.translation.height) || model.viewerDrag != 0 {
                    var x = v.translation.width
                    if (x > 0 && model.viewerIndex == 0) || (x < 0 && model.viewerIndex == model.display.count - 1) { x *= 0.3 }
                    model.viewerDrag = x
                } else {
                    model.viewerPull = max(0, v.translation.height)
                }
            }
            .onEnded { v in
                panStart = nil
                if model.viewerZoom > 1.01 { return }
                let x = v.predictedEndTranslation.width
                if model.viewerDrag != 0 {
                    if x < -bounds.width * 0.18, model.viewerIndex < model.display.count - 1 { model.viewerStep(1) }
                    else if x > bounds.width * 0.18, model.viewerIndex > 0 { model.viewerStep(-1) }
                    else { withAnimation(Theme.swoosh) { model.viewerDrag = 0 } }
                } else if model.viewerPull > 110 {
                    model.closeViewer()
                } else {
                    withAnimation(Theme.swoosh) { model.viewerPull = 0 }
                }
            }
    }
}

/// One photo or video in the viewer.
private struct ViewerPage: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem
    let isCurrent: Bool
    let bounds: CGRect
    let source: CGRect?
    let progress: CGFloat

    @State private var preview: CGImage?
    @State private var full: CGImage?

    /// Screen-sized decode: sharp at fit, cheap to hold in memory.
    private static let previewPixels: Int = {
        let px = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 2880
        return Int(min(max(px, 2048), 6016))
    }()

    private var fit: CGRect {
        // Small images are not blown up beyond 2x; everything else fits the window.
        let natural = item.displaySize
        let fitted = bounds.fitting(aspect: item.aspect)
        let cap = max(natural.width * 2, 240)
        guard fitted.width > cap else { return fitted }
        let s = cap / fitted.width
        return CGRect(x: bounds.midX - fitted.width * s / 2, y: bounds.midY - fitted.height * s / 2, width: fitted.width * s, height: fitted.height * s)
    }

    var body: some View {
        let fit = self.fit
        let start = source ?? fit.insetBy(dx: fit.width * 0.05, dy: fit.height * 0.05)
        let rect = start.lerp(to: fit, progress)
        let image = full ?? preview ?? Thumbs.shared.cachedPreview(item, maxPixel: ViewerPage.previewPixels) ?? Thumbs.shared.anyCached(item)
        let zoom = isCurrent ? model.viewerZoom : 1
        let pan = isCurrent ? model.viewerPan : .zero
        let radius = (1 - progress) * model.prefs.s.cornerRadius
        let _ = publish(fit)

        ZStack {
            if model.prefs.s.ambientGlow, isCurrent, let glow = Thumbs.shared.anyCached(item) {
                Image(decorative: glow, scale: 1)
                    .resizable()
                    .frame(width: 160, height: 160 / max(item.aspect, 0.3))
                    .blur(radius: 26)
                    .scaleEffect(fit.width / 160 * 1.12)
                    .opacity(0.42 * Double(progress) * (zoom > 1.01 ? 0 : 1))
                    .position(fit.center)
                    .allowsHitTesting(false)
            }
            ZStack {
                Color(white: 0.04)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(zoom > 2.5 ? .none : .high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: rect.width, height: rect.height)
                        .clipped()
                }
                if isCurrent, progress > 0.98 {
                    if item.kind.isVideo, let video = model.video, video.itemID == item.id {
                        PlayerView(player: video.player)
                    } else if item.kind == .gif, item.rotation == 0 {
                        AnimatedImage(url: item.url)
                    }
                }
            }
            .frame(width: rect.width, height: rect.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture(count: 2).onEnded { tap in
                guard isCurrent else { return }
                if item.kind.isVideo { model.video?.toggle(); return }
                let p = CGPoint(x: (tap.location.x - rect.width / 2) * zoom + pan.width + (fit.midX - bounds.midX),
                                y: (tap.location.y - rect.height / 2) * zoom + pan.height + (fit.midY - bounds.midY))
                model.zoom(to: zoom > 1.01 ? 1 : model.actualSizeZoom, around: p, animated: true)
            })
            .simultaneousGesture(TapGesture().onEnded {
                if isCurrent, item.kind.isVideo { model.video?.toggle() }
            })
            .scaleEffect(zoom)
            .offset(pan)
            .position(rect.center)
            .contextMenu { if isCurrent { ItemMenu(item: item) } }
        }
        .task(id: "\(item.cacheKey)|\(item.rotation)") {
            full = nil
            preview = Thumbs.shared.cachedPreview(item, maxPixel: ViewerPage.previewPixels)
            if preview == nil {
                let img = await Thumbs.shared.preview(item, maxPixel: ViewerPage.previewPixels)
                guard !Task.isCancelled else { return }
                preview = img
            }
        }
        .task(id: isCurrent && zoom > 1.25 && !item.kind.isVideo) {
            // Zoomed in past what the screen-sized decode can show: fetch the original pixels.
            guard isCurrent, zoom > 1.25, !item.kind.isVideo, full == nil else { return }
            guard max(item.pixelWidth, item.pixelHeight) > ViewerPage.previewPixels else { return }
            let img = await Thumbs.shared.preview(item, maxPixel: 12000)
            guard !Task.isCancelled else { return }
            full = img
        }
    }

    private func publish(_ fit: CGRect) {
        if isCurrent { model.viewerFit = fit.size }
    }
}

// MARK: - Video and GIF surfaces

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    final class Surface: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer = CALayer()
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        // Clicks belong to the SwiftUI gestures around us.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Surface {
        let v = Surface()
        v.playerLayer.player = player
        return v
    }

    func updateNSView(_ v: Surface, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}

struct AnimatedImage: NSViewRepresentable {
    let url: URL

    final class Surface: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Surface {
        let v = Surface()
        v.imageScaling = .scaleProportionallyUpOrDown
        v.animates = true
        v.image = NSImage(contentsOf: url)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }

    func updateNSView(_ v: Surface, context: Context) {}
}

// MARK: - Controls

private struct ViewerChrome: View {
    @Environment(AppModel.self) private var model
    let bounds: CGRect
    let topInset: CGFloat

    private var fullscreen: Bool { model.window?.styleMask.contains(.fullScreen) ?? false }

    var body: some View {
        let item = model.viewerItem
        ZStack {
            // Legibility gradients; the photo stays full-bleed underneath.
            VStack {
                LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom).frame(height: 96)
                Spacer()
                LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).frame(height: 130)
            }
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar(item)
                Spacer()
                if let video = model.video, item?.kind.isVideo == true {
                    VideoControls(video: video)
                        .padding(.bottom, 10)
                }
                if model.prefs.s.filmstrip {
                    Filmstrip(width: bounds.width)
                        .padding(.bottom, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            HStack {
                EdgeArrow(symbol: "chevron.left", enabled: model.viewerIndex > 0) { model.viewerStep(-1) }
                Spacer()
                EdgeArrow(symbol: "chevron.right", enabled: model.viewerIndex < model.display.count - 1) { model.viewerStep(1) }
            }
            .padding(.horizontal, 14)

            if model.viewerZoom > 1.01 {
                Text("\(Int((model.viewerZoom / model.actualSizeZoom * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .glass(Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, topInset + 14)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .allowsHitTesting(false)
            }
        }
        .animation(Theme.quick, value: model.viewerZoom > 1.01)
    }

    private func topBar(_ item: MediaItem?) -> some View {
        HStack(spacing: 10) {
            IconButton(symbol: "chevron.left", help: "Back to Grid   Esc", size: 34) { model.closeViewer() }
                .glass(Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(item?.name ?? "")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.map { "\(Fmt.full.string(from: $0.date))   ·   \(model.viewerIndex + 1) of \(model.display.count.formatted())" } ?? "")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
            }
            .shadow(color: .black.opacity(0.7), radius: 6)
            .allowsHitTesting(false)
            Spacer(minLength: 10)
            HStack(spacing: 1) {
                IconButton(symbol: item?.favorite == true ? "heart.fill" : "heart", help: Action.favorite.hint,
                           tint: item?.favorite == true ? Color(red: 1, green: 0.27, blue: 0.35) : nil) { model.perform(.favorite) }
                if item?.kind.isVideo == false {
                    IconButton(symbol: "rotate.right", help: Action.rotateCW.hint) { model.perform(.rotateCW) }
                    IconButton(symbol: "slider.horizontal.3", help: Action.edit.hint) { model.perform(.edit) }
                    IconButton(symbol: model.viewerZoom > 1.01 ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass", help: Action.toggleZoom.hint) { model.perform(.toggleZoom) }
                }
                IconButton(symbol: "rectangle.stack.badge.plus", help: Action.moveToAlbum.hint) { model.perform(.moveToAlbum) }
                IconButton(symbol: "square.and.arrow.up", help: Action.share.hint) { model.perform(.share) }
                IconButton(symbol: "play.fill", help: Action.slideshow.hint) { model.perform(.slideshow) }
                IconButton(symbol: "trash", help: Action.delete.hint) { model.perform(.delete) }
                IconButton(symbol: "sidebar.right", help: Action.toggleInfo.hint, active: model.prefs.s.infoVisible) { model.perform(.toggleInfo) }
            }
            .padding(.horizontal, 5)
            .frame(height: 38)
            .glass(Capsule())
        }
        .padding(.leading, fullscreen ? 14 : 86)
        .padding(.trailing, 12)
        .frame(height: topInset)
        .background(WindowDragArea())
    }
}

private struct EdgeArrow: View {
    let symbol: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        IconButton(symbol: symbol, size: 40, action: action)
            .glass(Circle())
            .opacity(enabled ? 1 : 0)
            .allowsHitTesting(enabled)
    }
}

/// The strip of neighbours along the bottom. The current photo is wider and stays centred.
private struct Filmstrip: View {
    @Environment(AppModel.self) private var model
    let width: CGFloat

    var body: some View {
        let items = model.display
        let current = model.viewerIndex
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        FilmCell(item: item, current: index == current)
                            .id(item.id)
                            .onTapGesture { model.viewerGo(to: index) }
                    }
                }
                .padding(.horizontal, max(width / 2 - 60, 20))
                .frame(height: 52)
            }
            .scrollIndicators(.never)
            .onChange(of: current, initial: true) { _, i in
                guard let id = items[safe: i]?.id else { return }
                withAnimation(Theme.swoosh) { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .frame(width: min(width - 120, 760), height: 60)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                   .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct FilmCell: View {
    let item: MediaItem
    let current: Bool
    @State private var image: CGImage?
    @State private var hover = false

    var body: some View {
        let w: CGFloat = current ? min(max(44 * item.aspect, 34), 84) : 30
        ZStack {
            Color(white: 0.08)
            if let image = image ?? Thumbs.shared.cached(item, .small) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: w, height: 44)
                    .clipped()
            }
        }
        .frame(width: w, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(current ? 0.9 : 0), lineWidth: 1.5))
        .opacity(current || hover ? 1 : 0.55)
        .padding(.horizontal, current ? 7 : 0)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(Theme.swoosh, value: current)
        .task(id: item.cacheKey + "\(item.rotation)") {
            if let hit = Thumbs.shared.cached(item, .small) { image = hit; return }
            let loaded = await Thumbs.shared.load(item, .small)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

private struct VideoControls: View {
    let video: VideoController
    @State private var scrubbing: Double?

    var body: some View {
        let duration = max(video.duration, 0.01)
        let time = scrubbing ?? video.time
        HStack(spacing: 10) {
            IconButton(symbol: video.playing ? "pause.fill" : "play.fill", help: "Play or Pause   Space", size: 32) { video.toggle() }
            Text(Fmt.duration(time))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.text2)
                .frame(width: 38, alignment: .trailing)
            GeometryReader { geo in
                let fraction = CGFloat(min(max(time / duration, 0), 1))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18)).frame(height: 4)
                    Capsule().fill(Color.white).frame(width: max(4, geo.size.width * fraction), height: 4)
                    Circle().fill(Color.white).frame(width: 12, height: 12)
                        .offset(x: geo.size.width * fraction - 6)
                        .shadow(color: .black.opacity(0.5), radius: 3)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let t = Double(min(max(v.location.x / max(geo.size.width, 1), 0), 1)) * duration
                        scrubbing = t
                        video.seek(to: t)
                    }
                    .onEnded { _ in scrubbing = nil })
            }
            .frame(height: 24)
            Text("-" + Fmt.duration(max(duration - time, 0)))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.text2)
                .frame(width: 44, alignment: .leading)
            IconButton(symbol: video.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", help: Action.mute.hint, size: 32) { video.toggleMute() }
        }
        .padding(.horizontal, 8)
        .frame(width: 440, height: 44)
        .glass(Capsule())
    }
}

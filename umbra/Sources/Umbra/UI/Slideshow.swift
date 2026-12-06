import SwiftUI
import AppKit

/// Full-window slideshow with Ken Burns, crossfade or slide transitions.
struct SlideshowView: View {
    @Environment(AppModel.self) private var model
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?

    static let pixels: Int = {
        let px = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 2880
        return Int(min(max(px, 2048), 6016))
    }()

    var body: some View {
        let s = model.slideshow
        let style = model.prefs.s.slideTransition
        let interval = model.prefs.s.slideInterval
        GeometryReader { geo in
            ZStack {
                Color.black
                if let s, let item = s.items[safe: s.index] {
                    Slide(item: item, size: geo.size, kenBurns: style == .kenBurns, duration: interval + 1.6, seed: s.index, paused: s.paused)
                        .id("\(s.index)|\(item.id)")
                        .transition(style == .slide
                            ? .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading))
                            : .opacity)
                    if !s.paused {
                        SlideProgress(duration: interval)
                            .id("p\(s.index)")
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                    controls(s, item: item)
                        .opacity(controlsVisible ? 1 : 0)
                        .animation(.easeInOut(duration: 0.3), value: controlsVisible)
                }
            }
            .animation(style == .slide ? Theme.swoosh : .easeInOut(duration: 1.2), value: s?.index)
            .contentShape(Rectangle())
            .onContinuousHover { _ in wake() }
            .onTapGesture { wake() }
        }
        .onAppear { wake() }
        .task(id: "\(s?.index ?? -1)|\(s?.paused ?? true)|\(interval)") {
            guard let s = model.slideshow, !s.paused, s.items.count > 1 else { return }
            // Decode the next photo ahead of time so the transition never stutters.
            let next = s.items[(s.index + 1) % s.items.count]
            async let warm = Thumbs.shared.preview(next, maxPixel: SlideshowView.pixels)
            try? await Task.sleep(for: .seconds(interval))
            _ = await warm
            guard !Task.isCancelled else { return }
            model.slideStep(1)
        }
    }

    private func wake() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            controlsVisible = false
            if NSApp.isActive, !model.automation { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    private func controls(_ s: SlideshowState, item: MediaItem) -> some View {
        VStack {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("\(s.index + 1) of \(s.items.count.formatted())   ·   \(Fmt.dayShort.string(from: item.date))")
                        .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2)
                }
                .shadow(color: .black.opacity(0.8), radius: 6)
                Spacer()
                if s.paused {
                    Text("Paused")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 12).frame(height: 28)
                        .glass(Capsule())
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 22)
            Spacer()
            HStack(spacing: 2) {
                IconButton(symbol: "backward.fill", help: "Previous   ←", size: 36) { model.slideStep(-1) }
                IconButton(symbol: s.paused ? "play.fill" : "pause.fill", help: "Play or Pause   Space", size: 40) { model.slideshow?.paused.toggle() }
                IconButton(symbol: "forward.fill", help: "Next   →", size: 36) { model.slideStep(1) }
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 20).padding(.horizontal, 6)
                IconButton(symbol: "minus", help: "Faster   ↑", size: 28) { model.prefs.s.slideInterval = max(1, model.prefs.s.slideInterval - 1) }
                Text("\(Int(model.prefs.s.slideInterval)) s")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.text)
                    .frame(width: 34)
                IconButton(symbol: "plus", help: "Slower   ↓", size: 28) { model.prefs.s.slideInterval = min(30, model.prefs.s.slideInterval + 1) }
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 20).padding(.horizontal, 6)
                Menu {
                    ForEach(SlideTransition.allCases) { t in
                        Button {
                            model.prefs.s.slideTransition = t
                        } label: {
                            if model.prefs.s.slideTransition == t { Label(t.title, systemImage: "checkmark") } else { Text(t.title) }
                        }
                    }
                } label: {
                    MenuGlyph(symbol: "wand.and.stars")
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("Transition")
                IconButton(symbol: "xmark", help: "End Slideshow   Esc", size: 36) { model.stopSlideshow() }
            }
            .padding(.horizontal, 8)
            .frame(height: 52)
            .glass(Capsule())
            .padding(.bottom, 30)
        }
    }
}

/// A thin line that fills over the life of one slide.
private struct SlideProgress: View {
    let duration: Double
    @State private var filled = false

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Color.white.opacity(0.4))
                .frame(width: filled ? geo.size.width : 0, height: 2)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: 2)
        .onAppear { withAnimation(.linear(duration: duration)) { filled = true } }
        .allowsHitTesting(false)
    }
}

private struct Slide: View {
    let item: MediaItem
    let size: CGSize
    let kenBurns: Bool
    let duration: Double
    let seed: Int
    let paused: Bool

    @State private var image: CGImage?
    @State private var moved = false

    var body: some View {
        let fit = CGRect(origin: .zero, size: size).fitting(aspect: item.aspect)
        // Alternate between pushing in and pulling out, drifting toward a different corner each time.
        let zoomIn = seed % 2 == 0
        // The photo moves inside its own frame, so its edges stay still and nothing uncovers.
        let dx: CGFloat = [-1, 1, 1, -1][abs(seed) % 4] * fit.width * 0.02
        let dy: CGFloat = [-1, -1, 1, 1][abs(seed) % 4] * fit.height * 0.02
        let from: CGFloat = zoomIn ? 1.05 : 1.16
        let to: CGFloat = zoomIn ? 1.16 : 1.05
        ZStack {
            if let image = image ?? Thumbs.shared.cachedPreview(item, maxPixel: SlideshowView.pixels) ?? Thumbs.shared.anyCached(item) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: fit.width, height: fit.height)
                    .scaleEffect(kenBurns ? (moved ? to : from) : 1)
                    .offset(x: kenBurns ? (moved ? dx : -dx) : 0, y: kenBurns ? (moved ? dy : -dy) : 0)
                    .frame(width: fit.width, height: fit.height)
                    .clipped()
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .background(Color.black)
        .onAppear {
            guard kenBurns, !paused else { return }
            withAnimation(.linear(duration: duration)) { moved = true }
        }
        .task(id: item.id) {
            if let hit = Thumbs.shared.cachedPreview(item, maxPixel: SlideshowView.pixels) { image = hit; return }
            let loaded = await Thumbs.shared.preview(item, maxPixel: SlideshowView.pixels)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

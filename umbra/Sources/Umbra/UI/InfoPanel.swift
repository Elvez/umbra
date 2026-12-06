import SwiftUI
import AppKit

/// The inspector on the right: what the photo is, how it was shot, and where it lives.
struct InfoPanel: View {
    @Environment(AppModel.self) private var model
    let item: MediaItem?
    let count: Int
    let topInset: CGFloat

    @State private var details = MediaDetails()
    @State private var histogram: Histogram?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                Color.clear.frame(height: topInset - 14)
                if count > 1 {
                    multiple
                } else if let item {
                    single(item)
                } else {
                    placeholder
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .background(Color.black)
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(width: 1)
        }
        .task(id: (item?.id ?? "") + "\(item?.rotation ?? 0)") {
            guard let item else { return }
            let d = await Task.detached(priority: .userInitiated) { MediaDetails.load(item) }.value
            guard !Task.isCancelled else { return }
            details = d
            let thumb = await Thumbs.shared.load(item, .small)
            guard !Task.isCancelled, let thumb else { return }
            let h = await Task.detached(priority: .utility) { Histogram.compute(thumb) }.value
            guard !Task.isCancelled else { return }
            withAnimation(Theme.swoosh) { histogram = h }
        }
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "info.circle")
                .font(.system(size: 30, weight: .thin))
                .foregroundStyle(Theme.text3)
            Text("Select a photo to see its details")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private var multiple: some View {
        let items = model.targetItems
        let total = items.reduce(Int64(0)) { $0 + $1.fileSize }
        return VStack(alignment: .leading, spacing: 14) {
            Text("\(count.formatted()) Items Selected")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.text)
            rows([("Total Size", Fmt.bytes(total)),
                  ("Dates", Fmt.range(items.map(\.date).min(), items.map(\.date).max())),
                  ("Favorites", "\(items.filter(\.favorite).count)")])
        }
    }

    @ViewBuilder
    private func single(_ item: MediaItem) -> some View {
        if !model.viewerPresented {
            CoverThumb(itemID: item.id, tier: .large, placeholder: "photo")
                .aspectRatio(min(max(item.aspect, 0.8), 1.9), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        VStack(alignment: .leading, spacing: 4) {
            Text(item.name)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
                .textSelection(.enabled)
            Text(Fmt.day.string(from: item.date))
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.text2)
            Text(Fmt.time.string(from: item.date))
                .font(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(Theme.text3)
        }

        HStack(spacing: 10) {
            Button {
                model.library?.toggleFavorite([item.id])
            } label: {
                Image(systemName: item.favorite ? "heart.fill" : "heart")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(item.favorite ? Color(red: 1, green: 0.27, blue: 0.35) : Theme.text2)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.07)))
            }
            .buttonStyle(.plain)
            .help(Action.favorite.hint)
            HStack(spacing: 3) {
                ForEach(1...5, id: \.self) { n in
                    Image(systemName: n <= item.rating ? "star.fill" : "star")
                        .font(.system(size: 14))
                        .foregroundStyle(n <= item.rating ? Color(red: 1, green: 0.8, blue: 0.2) : Theme.text3)
                        .contentShape(Rectangle())
                        .onTapGesture { model.library?.setRating([item.id], n == item.rating ? 0 : n) }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Capsule().fill(Color.white.opacity(0.07)))
            .help("Rate   1–5, 0 to clear")
        }

        if let histogram, !item.kind.isVideo {
            HistogramView(histogram: histogram)
                .frame(height: 62)
                .transition(.opacity)
        }

        if !details.exposure.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(details.exposure, id: \.1) { symbol, value in
                    HStack(spacing: 6) {
                        Image(systemName: symbol)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.text3)
                        Text(value)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
                }
            }
        }

        rows(details.rows)

        if let lat = details.latitude, let lon = details.longitude {
            VStack(alignment: .leading, spacing: 8) {
                label("Location")
                HStack {
                    Text(String(format: "%.4f°, %.4f°", lat, lon))
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Open in Maps") {
                        if let url = URL(string: "maps://?ll=\(lat),\(lon)&q=\(lat),\(lon)") { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(model.accent)
                }
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            label("Album")
            HStack {
                Image(systemName: item.folder.isEmpty ? "photo.on.rectangle.angled" : "rectangle.stack")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text2)
                Text(item.folder.isEmpty ? "Library (no album)" : item.folder.replacingOccurrences(of: "/", with: " › "))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                Spacer()
            }
            HStack(spacing: 14) {
                if !item.folder.isEmpty, model.currentAlbumPath != item.folder {
                    Button("Go to Album") { model.navigate(to: .album(item.folder)) }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(model.accent)
        }
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .kerning(0.8)
            .foregroundStyle(Theme.text3)
    }

    private func rows(_ list: [(String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.offset) { i, row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.0)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.text2)
                    Spacer(minLength: 12)
                    Text(row.1)
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.text)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 8)
                if i < list.count - 1 { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
            }
        }
    }
}

/// RGB histogram drawn as three additive curves, so overlaps glow toward white.
struct HistogramView: View {
    let histogram: Histogram

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.04))
            Canvas { ctx, size in
                ctx.blendMode = .plusLighter
                for (values, color) in [(histogram.r, Color(red: 1, green: 0.23, blue: 0.19)),
                                        (histogram.g, Color(red: 0.2, green: 0.84, blue: 0.29)),
                                        (histogram.b, Color(red: 0.04, green: 0.52, blue: 1))] {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: size.height))
                    for (i, v) in values.enumerated() {
                        let x = size.width * CGFloat(i) / CGFloat(values.count - 1)
                        path.addLine(to: CGPoint(x: x, y: size.height - v * (size.height - 4)))
                    }
                    path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.closeSubpath()
                    ctx.fill(path, with: .color(color.opacity(0.75)))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

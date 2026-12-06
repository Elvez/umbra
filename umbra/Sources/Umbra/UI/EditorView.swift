import SwiftUI
import AppKit

/// The photo editor: the picture on the left, the controls for the current tab on the right.
struct EditorView: View {
    @Environment(AppModel.self) private var model
    let editor: EditorModel
    let topInset: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                VStack(spacing: 0) {
                    EditorTopBar(editor: editor, height: topInset, width: geo.size.width)
                    HStack(spacing: 0) {
                        EditorCanvas(editor: editor, accent: model.accent)
                        EditorPanel(editor: editor)
                            .frame(width: 304)
                    }
                    EditorHints(editor: editor)
                }
                if editor.saving {
                    Color.black.opacity(0.45)
                    ProgressView().controlSize(.large)
                }
            }
        }
    }
}

// MARK: - Top bar

private struct EditorTopBar: View {
    @Environment(AppModel.self) private var model
    let editor: EditorModel
    let height: CGFloat
    let width: CGFloat

    private var fullscreen: Bool { model.window?.styleMask.contains(.fullScreen) ?? false }

    var body: some View {
        HStack(spacing: 10) {
            IconButton(symbol: "xmark", help: "Close Editor   Esc", size: 34) { model.requestCloseEditor() }
                .glass(Circle())
            if width >= 1040 {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Editing")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.text2)
                    Text(editor.item.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: 170, alignment: .leading)
                .allowsHitTesting(false)
            }
            Spacer(minLength: 6)
            tabs
            Spacer(minLength: 6)
            HStack(spacing: 1) {
                IconButton(symbol: "arrow.uturn.backward", help: "Undo   ⌘Z", tint: editor.canUndo ? nil : Theme.text3) { editor.undo() }
                IconButton(symbol: "arrow.uturn.forward", help: "Redo   ⇧⌘Z", tint: editor.canRedo ? nil : Theme.text3) { editor.redo() }
                IconButton(symbol: "circle.lefthalf.striped.horizontal", help: "Compare with the Original   \\", active: editor.comparing) { editor.toggleCompare() }
                IconButton(symbol: "arrow.counterclockwise", help: "Reset All Edits   ⌘⌫", tint: editor.dirty ? nil : Theme.text3) { editor.resetAll() }
            }
            .padding(.horizontal, 5)
            .frame(height: 38)
            .glass(Capsule())
            Button(width >= 1100 ? "Replace Original" : "Replace") { model.confirmReplaceOriginal() }
                .buttonStyle(PillButtonStyle())
                .fixedSize()
                .help("Replace the Original   ⇧⌘S")
            Button("Save Copy") { model.saveEdit(replace: false) }
                .buttonStyle(PillButtonStyle(prominent: true, accent: model.accent))
                .fixedSize()
                .help("Save as a New Photo   ⌘S")
        }
        .padding(.leading, fullscreen ? 14 : 86)
        .padding(.trailing, 12)
        .frame(height: height)
        .background(WindowDragArea())
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(EditorTab.allCases) { t in
                let on = editor.tab == t
                Button {
                    withAnimation(Theme.quick) { editor.setTab(t) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: t.symbol)
                            .font(.system(size: 13, weight: .medium))
                        if width >= 1330 {
                            Text(t.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    .foregroundStyle(on ? Color.black : Theme.text.opacity(0.85))
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(on ? model.accent : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("\(t.title)   \(t.rawValue + 1)")
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 38)
        .glass(Capsule())
    }
}

// MARK: - Canvas

private struct EditorCanvas: View {
    let editor: EditorModel
    let accent: Color
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let d = editor.display
            let size = d.layout.size
            let fit = CGRect(origin: .zero, size: geo.size).insetBy(dx: 30, dy: 24).fitting(aspect: size.width / max(size.height, 1))
            let scale = fit.width / max(size.width, 1)
            let img = d.layout.imageRect
            let map: (CGPoint) -> CGPoint = { loc in
                let vx = (loc.x - fit.minX) / scale - img.minX + d.layout.crop.minX
                let vy = (loc.y - fit.minY) / scale - img.minY + d.layout.crop.minY
                return CGPoint(x: vx / d.layout.canvas.width, y: vy / d.layout.canvas.height)
            }
            ZStack(alignment: .topLeading) {
                Color.clear
                if let cg = editor.shown?.image {
                    Image(decorative: cg, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: img.width * scale, height: img.height * scale)
                        .offset(x: fit.minX + img.minX * scale, y: fit.minY + img.minY * scale)
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Canvas { ctx, _ in
                    draw(d, fit: fit, scale: scale, in: &ctx)
                }
                .allowsHitTesting(false)
                if editor.comparing {
                    Text("Original")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .glass(Capsule())
                        .offset(x: fit.minX + 10, y: fit.minY + 10)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { g in
                    if !dragging {
                        dragging = true
                        editor.pointerDown(map(g.startLocation), slop: 10 / max(scale, 0.0001))
                    }
                    editor.pointerDrag(map(g.location), shift: NSEvent.modifierFlags.contains(.shift))
                }
                .onEnded { g in
                    // A very quick flick can end before any change was reported.
                    if !dragging {
                        editor.pointerDown(map(g.startLocation), slop: 10 / max(scale, 0.0001))
                        editor.pointerDrag(map(g.location), shift: NSEvent.modifierFlags.contains(.shift))
                    }
                    dragging = false
                    editor.pointerUp()
                })
        }
        .clipped()
    }

    private func draw(_ d: EditorModel.Display, fit: CGRect, scale: CGFloat, in ctx: inout GraphicsContext) {
        let layout = d.layout
        let img = layout.imageRect
        ctx.withCGContext { cg in
            cg.saveGState()
            cg.translateBy(x: fit.minX, y: fit.minY)
            cg.scaleBy(x: scale, y: scale)
            Markup.draw(d.state, layout: layout, in: cg)
            cg.restoreGState()
        }
        func view(_ p: CGPoint) -> CGPoint {
            CGPoint(x: fit.minX + (p.x - layout.crop.minX + img.minX) * scale, y: fit.minY + (p.y - layout.crop.minY + img.minY) * scale)
        }

        if d.full, editor.tab == .crop {
            let c = d.state.crop
            let a = view(CGPoint(x: c.minX * layout.canvas.width, y: c.minY * layout.canvas.height))
            let b = view(CGPoint(x: c.maxX * layout.canvas.width, y: c.maxY * layout.canvas.height))
            let r = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            var dim = Path(fit)
            dim.addRect(r)
            ctx.fill(dim, with: .color(.black.opacity(0.62)), style: FillStyle(eoFill: true))
            var thirds = Path()
            for i in 1...2 {
                let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
                thirds.move(to: CGPoint(x: x, y: r.minY))
                thirds.addLine(to: CGPoint(x: x, y: r.maxY))
                thirds.move(to: CGPoint(x: r.minX, y: y))
                thirds.addLine(to: CGPoint(x: r.maxX, y: y))
            }
            ctx.stroke(thirds, with: .color(.white.opacity(0.32)), lineWidth: 0.5)
            ctx.stroke(Path(r), with: .color(.white.opacity(0.9)), lineWidth: 1)
            // Corner brackets and edge grips.
            let arm = min(20, r.width / 3, r.height / 3)
            var grips = Path()
            for (x, sx) in [(r.minX, 1.0), (r.maxX, -1.0)] {
                for (y, sy) in [(r.minY, 1.0), (r.maxY, -1.0)] {
                    grips.move(to: CGPoint(x: x + arm * sx, y: y))
                    grips.addLine(to: CGPoint(x: x, y: y))
                    grips.addLine(to: CGPoint(x: x, y: y + arm * sy))
                }
            }
            let half = arm * 0.55
            for y in [r.minY, r.maxY] {
                grips.move(to: CGPoint(x: r.midX - half, y: y))
                grips.addLine(to: CGPoint(x: r.midX + half, y: y))
            }
            for x in [r.minX, r.maxX] {
                grips.move(to: CGPoint(x: x, y: r.midY - half))
                grips.addLine(to: CGPoint(x: x, y: r.midY + half))
            }
            ctx.stroke(grips, with: .color(.white), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        }

        guard editor.tab == .markup || editor.tab == .meme, let id = editor.selectedID,
              let a = d.state.annotations.first(where: { $0.id == id }) else { return }
        let canvas = layout.canvas
        let box = Markup.bounds(a, canvas: canvas)
        var corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
        if a.kind == .text, a.rotation != 0, let c = a.points.first.map({ CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height) }) {
            let t = CGFloat(a.rotation) * .pi / 180
            corners = corners.map { p in
                let dx = p.x - c.x, dy = p.y - c.y
                return CGPoint(x: c.x + dx * cos(t) - dy * sin(t), y: c.y + dx * sin(t) + dy * cos(t))
            }
        }
        var outline = Path()
        outline.addLines(corners.map(view))
        outline.closeSubpath()
        let handles = EditorModel.handles(a, canvas: canvas, lift: 26 / max(scale, 0.0001)).map(view)
        if a.kind == .text, handles.count > 1 {
            let top = view(CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2))
            outline.move(to: top)
            outline.addLine(to: handles[1])
        }
        ctx.stroke(outline, with: .color(.black.opacity(0.55)), lineWidth: 2.5)
        ctx.stroke(outline, with: .color(.white), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        for h in handles {
            let dot = Path(ellipseIn: CGRect(x: h.x - 5.5, y: h.y - 5.5, width: 11, height: 11))
            ctx.fill(dot, with: .color(.white))
            ctx.stroke(dot, with: .color(accent), lineWidth: 2)
        }
    }
}

// MARK: - Controls shared by the panels

/// A slider drawn to match the rest of the app. Snaps to its resting value; a double-click returns to it.
struct EditSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    var neutral: Double = 0
    var tint: Color = .white
    let onChange: (Double) -> Void
    var onEnd: () -> Void = {}

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width - 14, 1)
            let span = range.upperBound - range.lowerBound
            let t = CGFloat((min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span)
            let t0 = CGFloat((neutral - range.lowerBound) / span)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12)).frame(height: 4)
                Capsule().fill(tint)
                    .frame(width: abs(t - t0) * w + (t == t0 ? 0 : 4), height: 4)
                    .offset(x: 7 + min(t, t0) * w - (t == t0 ? 0 : 2))
                if t0 > 0.01 {
                    Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1, height: 8).offset(x: 7 + t0 * w)
                }
                Circle().fill(Color.white)
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                    .offset(x: t * w)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    var v = range.lowerBound + Double(max(0, min(1, (g.location.x - 7) / w))) * span
                    if abs(v - neutral) < span * 0.018 { v = neutral }
                    onChange(v)
                }
                .onEnded { _ in onEnd() })
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                onChange(neutral)
                onEnd()
            })
        }
        .frame(height: 20)
    }
}

private struct PanelSection<Content: View>: View {
    @Environment(AppModel.self) private var model
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .kerning(0.8)
                .foregroundStyle(model.accent)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A small labelled button; `active` shows a setting that is on.
private struct Chip: View {
    @Environment(AppModel.self) private var model
    var title: String = ""
    var symbol: String? = nil
    var key: String? = nil
    var active = false
    var help: String = ""
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                }
                if !title.isEmpty {
                    Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                if let key {
                    Text(key).font(.system(size: 10, weight: .semibold, design: .rounded)).opacity(0.55)
                }
            }
            .foregroundStyle(active ? Color.black : Theme.text)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(active ? model.accent : Color.white.opacity(hover ? 0.14 : 0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

private struct SliderRow: View {
    @Environment(AppModel.self) private var model
    let title: String
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    var neutral: Double? = nil
    let onChange: (Double) -> Void
    let onEnd: () -> Void

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.text.opacity(0.9))
                Spacer()
                Text(label).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.text2)
            }
            EditSlider(value: value, range: range, neutral: neutral ?? range.lowerBound, tint: model.accent, onChange: onChange, onEnd: onEnd)
        }
    }
}

private struct ColorRow: View {
    let editor: EditorModel

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(RGBA.palette.enumerated()), id: \.offset) { i, c in
                let on = editor.currentColor == c
                Circle()
                    .fill(Color(nsColor: c.nsColor))
                    .frame(width: 19, height: 19)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 0.5))
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: on ? 2 : 0).padding(-3.5))
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { editor.setColor(c) }
                    .help(RGBA.paletteNames[i])
            }
        }
        .frame(height: 28)
    }
}

/// Text, font and style of the selected piece of text.
private struct TextStyleSection: View {
    @Environment(AppModel.self) private var model
    let editor: EditorModel
    let item: Annotation
    var focus: FocusState<TextTarget?>.Binding

    var body: some View {
        @Bindable var editor = editor
        let sticker = editor.isSticker(item)
        PanelSection(title: sticker ? "Sticker" : "Text") {
            if !sticker {
                TextField("Type here", text: $editor.selectedText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...4)
                    .focused(focus, equals: .annotation)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(focus.wrappedValue == .annotation ? model.accent : Color.white.opacity(0.1), lineWidth: focus.wrappedValue == .annotation ? 1.5 : 0.5))
                HStack(spacing: 6) {
                    Menu {
                        ForEach(FontChoice.allCases) { f in
                            Button(f.title) { editor.update(item.id) { $0.font = f } }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.font.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).opacity(0.6)
                        }
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 9)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .help("Font   F")
                    Chip(symbol: "textformat.size.larger", active: item.uppercase, help: "All Capitals   U") { editor.update(item.id) { $0.uppercase.toggle() } }
                        .frame(width: 38)
                    Chip(symbol: "character.textbox", active: item.outline, help: "Outline   O") { editor.update(item.id) { $0.outline.toggle() } }
                        .frame(width: 38)
                    Chip(symbol: "rectangle.fill", active: item.boxed, help: "Background Box   G") { editor.update(item.id) { $0.boxed.toggle() } }
                        .frame(width: 38)
                }
                ColorRow(editor: editor)
            }
            SliderRow(title: "Size", label: "\(Int((item.size * 1000).rounded()))", value: item.size, range: 0.012...0.4,
                      onChange: { v in editor.update(item.id, key: "size") { $0.size = v } }, onEnd: { editor.commit() })
            SliderRow(title: "Tilt", label: "\(Int(item.rotation.rounded()))°", value: item.rotation, range: -180...180, neutral: 0,
                      onChange: { v in editor.update(item.id, key: "tilt") { $0.rotation = v.rounded() } }, onEnd: { editor.commit() })
        }
    }
}

private struct SelectionActions: View {
    let editor: EditorModel

    var body: some View {
        HStack(spacing: 6) {
            Chip(title: "Duplicate", help: "Duplicate   ⌘D") { editor.duplicateSelected() }
            Chip(title: "To Front", help: "Bring to Front") { editor.bringSelectedToFront() }
            Chip(title: "Delete", help: "Delete   ⌫") { editor.deleteSelected() }
        }
    }
}

// MARK: - Panels

private struct EditorPanel: View {
    let editor: EditorModel
    @FocusState private var focus: TextTarget?

    var body: some View {
        Group {
            switch editor.tab {
            case .adjust: AdjustPanel(editor: editor)
            case .filters: FiltersPanel(editor: editor)
            case .crop: CropPanel(editor: editor)
            case .markup: MarkupPanel(editor: editor, focus: $focus)
            case .meme: MemePanel(editor: editor, focus: $focus)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(white: 0.035), ignoresSafeAreaEdges: [])
        .overlay(alignment: .leading) { Rectangle().fill(Theme.hairline).frame(width: 0.5) }
        .onChange(of: editor.focusRequest) {
            let target = editor.focusTarget
            Task { @MainActor in
                // The field may only just have been added to the panel.
                try? await Task.sleep(for: .milliseconds(70))
                focus = target
            }
        }
    }
}

private struct AdjustPanel: View {
    @Environment(AppModel.self) private var model
    let editor: EditorModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    Group {
                        if let h = editor.histogram {
                            HistogramView(histogram: h)
                        } else {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.04))
                        }
                    }
                    .frame(height: 64)
                    Chip(title: "Auto Enhance", symbol: "wand.and.stars", key: "A", active: editor.state.auto) { editor.toggleAuto() }
                    ForEach(AdjustGroup.allCases, id: \.self) { group in
                        PanelSection(title: group.rawValue) {
                            VStack(spacing: 2) {
                                ForEach(AdjustKey.allCases.filter { $0.group == group }) { key in
                                    AdjustRow(editor: editor, key: key)
                                        .id(key)
                                }
                            }
                            .padding(.horizontal, -8)
                        }
                    }
                }
                .padding(16)
            }
            .onChange(of: editor.focusAdjust) { _, key in
                withAnimation(Theme.quick) { proxy.scrollTo(key, anchor: .center) }
            }
        }
    }
}

private struct AdjustRow: View {
    @Environment(AppModel.self) private var model
    let editor: EditorModel
    let key: AdjustKey

    var body: some View {
        let v = editor.state.value(key)
        let focused = editor.focusAdjust == key
        let n = Int((v * 100).rounded())
        VStack(spacing: 2) {
            HStack(spacing: 7) {
                Image(systemName: key.symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(focused ? model.accent : Theme.text2)
                    .frame(width: 16)
                Text(key.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.text.opacity(0.92))
                Spacer()
                Text(n > 0 && key.bipolar ? "+\(n)" : "\(n)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(n == 0 ? Theme.text3 : Theme.text)
            }
            EditSlider(value: v, range: key.range, neutral: 0, tint: model.accent,
                       onChange: { x in
                           editor.focusAdjust = key
                           editor.set(key, x)
                       }, onEnd: { editor.commit() })
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(focused ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { editor.focusAdjust = key }
    }
}

private struct FiltersPanel: View {
    @Environment(AppModel.self) private var model
    let editor: EditorModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    SliderRow(title: "Strength", label: "\(Int((editor.state.filterAmount * 100).rounded()))%", value: editor.state.filterAmount, range: 0...1,
                              onChange: { editor.setFilterAmount($0) }, onEnd: { editor.commit() })
                        .opacity(editor.state.filter == .none ? 0.4 : 1)
                        .disabled(editor.state.filter == .none)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                        ForEach(FilterPreset.allCases) { f in
                            let on = editor.state.filter == f
                            VStack(spacing: 5) {
                                Color(white: 0.08)
                                    .frame(height: 62)
                                    .frame(maxWidth: .infinity)
                                    .overlay {
                                        if let cg = editor.swatches[f] {
                                            Image(decorative: cg, scale: 1).resizable().scaledToFill()
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(on ? model.accent : Color.white.opacity(0.08), lineWidth: on ? 2.5 : 0.5))
                                Text(f.title)
                                    .font(.system(size: 11, weight: on ? .semibold : .regular))
                                    .foregroundStyle(on ? Theme.text : Theme.text2)
                                    .lineLimit(1)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { editor.setFilter(f) }
                            .id(f)
                        }
                    }
                }
                .padding(16)
            }
            .onChange(of: editor.state.filter) { _, f in
                withAnimation(Theme.quick) { proxy.scrollTo(f, anchor: .center) }
            }
        }
    }
}

private struct CropPanel: View {
    let editor: EditorModel

    var body: some View {
        let s = editor.state
        let px = editor.engine.canvasPixels(s)
        let fixed = s.aspect != .free && s.aspect != .original && s.aspect != .square
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                PanelSection(title: "Shape") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(AspectChoice.allCases) { a in
                            Chip(title: a.title, active: s.aspect == a) { editor.setAspect(a) }
                        }
                    }
                    HStack(spacing: 6) {
                        Chip(title: "Landscape", symbol: "rectangle", active: fixed && !s.portrait) { if s.portrait { editor.togglePortrait() } }
                        Chip(title: "Portrait", symbol: "rectangle.portrait", active: fixed && s.portrait) { if !s.portrait { editor.togglePortrait() } }
                    }
                    .opacity(fixed ? 1 : 0.4)
                    .disabled(!fixed)
                }
                PanelSection(title: "Straighten") {
                    SliderRow(title: "Angle", label: String(format: "%+.1f°", s.straighten), value: s.straighten, range: -45...45, neutral: 0,
                              onChange: { editor.setStraighten($0) }, onEnd: { editor.commit() })
                }
                PanelSection(title: "Rotate and Flip") {
                    HStack(spacing: 6) {
                        Chip(symbol: "rotate.left", help: "Rotate Left   ⇧R") { editor.rotate(clockwise: false) }
                        Chip(symbol: "rotate.right", help: "Rotate Right   R") { editor.rotate(clockwise: true) }
                        Chip(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", active: s.flipH, help: "Flip Horizontally   H") { editor.flip(horizontal: true) }
                        Chip(symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down", active: s.flipV, help: "Flip Vertically   V") { editor.flip(horizontal: false) }
                    }
                }
                PanelSection(title: "Result") {
                    Text("\(Int((s.crop.width * px.width).rounded()).formatted()) × \(Int((s.crop.height * px.height).rounded()).formatted()) pixels")
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.text2)
                    Chip(title: "Reset Crop and Rotation", key: "⇧0") { editor.resetCrop(everything: true) }
                }
            }
            .padding(16)
        }
    }
}

private struct MarkupPanel: View {
    @Environment(AppModel.self) private var model
    let editor: EditorModel
    var focus: FocusState<TextTarget?>.Binding

    var body: some View {
        let sel = editor.selected
        let redacting = sel?.kind.isRedaction == true || (sel == nil && editor.tool.kind?.isRedaction == true)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                PanelSection(title: "Tools") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                        ForEach(EditorTool.allCases) { t in
                            ToolCell(tool: t, active: editor.tool == t) {
                                editor.tool = t
                                if t != .select { editor.select(nil) }
                            }
                        }
                    }
                }
                if let sel, sel.kind == .text {
                    TextStyleSection(editor: editor, item: sel, focus: focus)
                } else {
                    PanelSection(title: redacting ? "Hide" : "Stroke") {
                        if redacting {
                            SliderRow(title: "Strength", label: "\(Int((editor.currentStrength * 100).rounded()))%", value: editor.currentStrength, range: 0.2...4,
                                      onChange: { editor.setStrength($0) }, onEnd: { editor.commit() })
                        } else {
                            ColorRow(editor: editor)
                            SliderRow(title: "Thickness", label: "\(Int((editor.currentWidth * 1000).rounded()))", value: editor.currentWidth, range: 0.0015...0.05,
                                      onChange: { editor.setWidth($0) }, onEnd: { editor.commit() })
                            Chip(title: "Fill Shapes", symbol: "circle.fill", key: "F", active: editor.currentFill) { editor.toggleFill() }
                        }
                    }
                }
                if sel != nil {
                    SelectionActions(editor: editor)
                }
                Text(editor.state.annotations.isEmpty
                     ? "Pick a tool and drag on the photo. With the keyboard: pick a tool, then press Return to add it in the middle."
                     : "\(Fmt.count(editor.state.annotations.count, "item")) on the photo. Tab steps through them.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
        }
    }
}

private struct ToolCell: View {
    @Environment(AppModel.self) private var model
    let tool: EditorTool
    let active: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: tool.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .frame(height: 18)
                Text(tool.key.uppercased())
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .opacity(0.55)
            }
            .foregroundStyle(active ? Color.black : Theme.text)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(active ? model.accent : Color.white.opacity(hover ? 0.14 : 0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("\(tool.title)   \(tool.key.uppercased())")
    }
}

private struct MemePanel: View {
    @Environment(AppModel.self) private var model
    let editor: EditorModel
    var focus: FocusState<TextTarget?>.Binding

    var body: some View {
        @Bindable var editor = editor
        let sel = editor.selected
        let caption = editor.state.caption
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                PanelSection(title: "Meme Text") {
                    HStack(spacing: 6) {
                        Chip(title: "Top", key: "T") { editor.memeText(top: true) }
                        Chip(title: "Bottom", key: "B") { editor.memeText(top: false) }
                        Chip(title: "New", key: "N") { editor.addText("TEXT", at: CGPoint(x: editor.state.crop.midX, y: editor.state.crop.midY), meme: true) }
                    }
                }
                if let sel, sel.kind == .text {
                    TextStyleSection(editor: editor, item: sel, focus: focus)
                    SelectionActions(editor: editor)
                }
                PanelSection(title: "Caption Band") {
                    TextField("Text above or below the photo", text: $editor.captionText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .lineLimit(1...4)
                        .focused(focus, equals: .caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(focus.wrappedValue == .caption ? model.accent : Color.white.opacity(0.1), lineWidth: focus.wrappedValue == .caption ? 1.5 : 0.5))
                    HStack(spacing: 6) {
                        Chip(title: caption?.top == false ? "Below" : "Above", symbol: caption?.top == false ? "arrow.down.to.line" : "arrow.up.to.line", help: "Above or Below   ⇧K") {
                            editor.updateCaption { $0.top.toggle() }
                        }
                        Chip(title: caption?.dark == true ? "Dark" : "Light", symbol: "circle.lefthalf.filled", help: "Light or Dark Band   D") {
                            editor.updateCaption { $0.dark.toggle() }
                        }
                    }
                    SliderRow(title: "Size", label: "\(Int(((caption?.size ?? 0.045) * 1000).rounded()))", value: caption?.size ?? 0.045, range: 0.02...0.12,
                              onChange: { v in editor.updateCaption("caption-size") { $0.size = v } }, onEnd: { editor.commit() })
                }
                PanelSection(title: "Stickers") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 8), spacing: 2) {
                        ForEach(EditorModel.stickers, id: \.self) { e in
                            StickerCell(emoji: e) { editor.addSticker(e) }
                        }
                    }
                }
                PanelSection(title: "Look") {
                    Chip(title: "Deep Fry", symbol: "flame", key: "Y", active: editor.state.filter == .deepFry) {
                        editor.setFilter(editor.state.filter == .deepFry ? .none : .deepFry)
                    }
                }
            }
            .padding(16)
        }
    }
}

private struct StickerCell: View {
    let emoji: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(emoji)
                .font(.system(size: 20))
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(hover ? 0.14 : 0)))
                .scaleEffect(hover ? 1.15 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Theme.quick) { hover = h } }
    }
}

// MARK: - Key hints

/// The keys that matter for the current tab, along the bottom.
private struct EditorHints: View {
    let editor: EditorModel

    private var hints: [(String, String)] {
        switch editor.tab {
        case .adjust:
            return [("↑ ↓", "Choose"), ("← →", "Adjust"), ("⇧", "Big steps"), ("⌥", "Fine"), ("0", "Reset"), ("A", "Auto"), ("\\", "Compare")]
        case .filters:
            return [("← → ↑ ↓", "Choose"), ("− +", "Strength"), ("0", "None"), ("\\", "Compare")]
        case .crop:
            return [("Arrows", "Move"), ("⇧ Arrows", "Resize"), ("[ ]", "Straighten"), ("R", "Rotate"), ("H V", "Flip"), ("A", "Shape"), ("X", "Portrait"), ("0", "Reset")]
        case .markup:
            return [("V P H L A R O T B X", "Tools"), ("↩", "Add or edit"), ("⇥", "Next item"), ("Arrows", "Move"), ("− +", "Size"), ("[ ]", "Thickness"), ("C", "Colour"), ("F", "Fill"), ("⌫", "Delete")]
        case .meme:
            return [("T B N", "Text"), ("↩", "Edit"), ("K", "Caption"), ("S", "Sticker"), ("F", "Font"), ("U O G", "Caps, outline, box"), ("C", "Colour"), (", .", "Tilt"), ("− +", "Size"), ("Y", "Deep fry")]
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(hints, id: \.1) { keys, label in hint(keys, label) }
                }
                .padding(.leading, 16)
            }
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 16)
            HStack(spacing: 14) {
                hint("1–5", "Tabs")
                hint("⌘Z", "Undo")
                hint("⌘S", "Save copy")
                hint("?", "All keys")
            }
            .padding(.trailing, 16)
        }
        .frame(height: 36)
        .background(Color(white: 0.035), ignoresSafeAreaEdges: [])
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }

    private func hint(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            KeyCap(label: keys)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.text3)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

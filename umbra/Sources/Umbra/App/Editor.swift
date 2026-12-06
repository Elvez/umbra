import SwiftUI
import AppKit
import Observation

enum EditorTab: Int, CaseIterable, Identifiable {
    case adjust, filters, crop, markup, meme

    var id: Int { rawValue }
    var title: String { ["Adjust", "Filters", "Crop", "Markup", "Meme"][rawValue] }
    var symbol: String { ["slider.horizontal.3", "camera.filters", "crop.rotate", "pencil.tip.crop.circle", "face.smiling"][rawValue] }
}

enum EditorTool: String, CaseIterable, Identifiable {
    case select, pen, highlighter, line, arrow, rect, ellipse, text, blur, pixelate

    var id: String { rawValue }
    var kind: MarkKind? { self == .select ? nil : MarkKind(rawValue: rawValue) }

    var title: String {
        switch self {
        case .select: return "Select"
        case .pen: return "Pen"
        case .highlighter: return "Highlighter"
        case .line: return "Line"
        case .arrow: return "Arrow"
        case .rect: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .text: return "Text"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate"
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        case .blur: return "drop"
        case .pixelate: return "square.grid.3x3.fill"
        }
    }

    var key: String {
        switch self {
        case .select: return "v"
        case .pen: return "p"
        case .highlighter: return "h"
        case .line: return "l"
        case .arrow: return "a"
        case .rect: return "r"
        case .ellipse: return "o"
        case .text: return "t"
        case .blur: return "b"
        case .pixelate: return "x"
        }
    }
}

enum TextTarget: Hashable { case annotation, caption }

/// One editing session: the edit itself, its undo history, the live preview, and every way of changing it.
/// Buttons, pointer and keyboard all end up in the same methods.
@MainActor
@Observable
final class EditorModel {
    struct Shown {
        var image: CGImage
        var state: EditState
        var full: Bool
    }

    /// What the canvas should draw right now. While a new picture is still rendering after a change of shape,
    /// the old picture is shown with the layout it was made for, so nothing is ever stretched.
    struct Display {
        var state: EditState
        var layout: OutputLayout
        var full: Bool
        var stale: Bool
    }

    let item: MediaItem
    @ObservationIgnored let engine: EditEngine
    @ObservationIgnored weak var app: AppModel?

    private(set) var state = EditState()
    private(set) var tab = EditorTab.adjust
    private(set) var shown: Shown?
    private(set) var histogram: Histogram?
    private(set) var swatches: [FilterPreset: CGImage] = [:]
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var focusRequest = 0
    private(set) var focusTarget = TextTarget.annotation

    var focusAdjust = AdjustKey.exposure
    var tool = EditorTool.select
    var selectedID: UUID?
    var color = RGBA.red
    var strokeWidth = 0.008
    var strength = 1.0
    var fill = false
    var comparing = false
    var saving = false

    @ObservationIgnored private var undoStack: [EditState] = []
    @ObservationIgnored private var redoStack: [EditState] = []
    @ObservationIgnored private var coalesce: String?
    @ObservationIgnored private var coalesceTime: TimeInterval = 0
    @ObservationIgnored private var rendering = false
    @ObservationIgnored private var renderAgain = false
    @ObservationIgnored private var lastRender: (state: EditState, full: Bool, original: Bool)?
    @ObservationIgnored private var swatchKey: EditState?

    static let stickers = ["😂", "🤣", "😭", "💀", "🔥", "💯", "👀", "🙏", "😎", "🤡", "🥶", "🤯", "😡", "🥺", "😍", "🤔",
                           "👍", "👎", "👏", "💪", "🎉", "❤️", "💔", "⭐️", "✅", "❌", "⚠️", "💩", "👑", "🧠", "🚀", "💸"]

    init(item: MediaItem, engine: EditEngine, app: AppModel) {
        self.item = item
        self.engine = engine
        self.app = app
        let c = engine.canvasPixels(state)
        state.portrait = c.height > c.width
        scheduleRender()
    }

    var dirty: Bool { !state.isIdentity }
    var selected: Annotation? { selectedID.flatMap { id in state.annotations.first { $0.id == id } } }

    // MARK: - Changing the edit

    /// Applies a change and records it for undo. Changes sharing a `key` (a slider being dragged, a word being
    /// typed) collapse into one undo step; `window` limits how long apart they may be.
    func mutate(_ key: String? = nil, window: Double? = nil, _ body: (inout EditState) -> Void) {
        var next = state
        body(&next)
        guard next != state else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let joins = key != nil && key == coalesce && (window.map { now - coalesceTime < $0 } ?? true)
        if !joins {
            undoStack.append(state)
            if undoStack.count > 100 { undoStack.removeFirst() }
        }
        coalesce = key
        coalesceTime = now
        redoStack = []
        state = next
        stateChanged()
    }

    /// Ends the current run of joined changes, so the next one is its own undo step.
    func commit() { coalesce = nil }

    private func stateChanged() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        if let id = selectedID, !state.annotations.contains(where: { $0.id == id }) { selectedID = nil }
        scheduleRender()
        if tab == .filters { refreshSwatches() }
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(state)
        state = prev
        coalesce = nil
        stateChanged()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(state)
        state = next
        coalesce = nil
        stateChanged()
    }

    func resetAll() {
        let portrait = state.portrait
        mutate {
            $0 = EditState()
            $0.portrait = portrait
        }
        selectedID = nil
    }

    func setTab(_ t: EditorTab) {
        guard t != tab else { return }
        coalesce = nil
        tab = t
        if t != .markup && t != .meme { selectedID = nil }
        if t == .meme { tool = .select }
        scheduleRender()
        if t == .filters { refreshSwatches() }
    }

    func toggleCompare() {
        comparing.toggle()
        scheduleRender()
    }

    // MARK: - Preview

    var display: Display {
        let wantFull = tab == .crop
        if let shown, shown.full != wantFull || !EditorModel.sameFrame(shown.state, state, full: wantFull) {
            return Display(state: shown.state, layout: engine.layout(shown.state, fullCanvas: shown.full), full: shown.full, stale: true)
        }
        return Display(state: state, layout: engine.layout(state, fullCanvas: wantFull), full: wantFull, stale: false)
    }

    private static func sameFrame(_ a: EditState, _ b: EditState, full: Bool) -> Bool {
        a.turns == b.turns && a.flipH == b.flipH && a.flipV == b.flipV && a.straighten == b.straighten && (full || a.crop == b.crop)
    }

    /// The parts of an edit that change the photo's pixels (markup and captions are drawn on top, live).
    private static func pixels(of s: EditState, full: Bool) -> EditState {
        var k = s
        k.annotations = s.annotations.filter { $0.kind.isRedaction }
        k.caption = nil
        k.aspect = .free
        k.portrait = false
        if full { k.crop = CGRect(x: 0, y: 0, width: 1, height: 1) }
        return k
    }

    private func scheduleRender() {
        let full = tab == .crop
        let key = EditorModel.pixels(of: state, full: full)
        if let last = lastRender, last.state == key, last.full == full, last.original == comparing { return }
        if rendering {
            renderAgain = true
            return
        }
        rendering = true
        lastRender = (key, full, comparing)
        let snapshot = state, original = comparing, engine = self.engine
        Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) {
                engine.preview(snapshot, fullCanvas: full, original: original)
            }.value
            guard let self else { return }
            if let image { self.shown = Shown(image: image, state: snapshot, full: full) }
            self.rendering = false
            if self.renderAgain {
                self.renderAgain = false
                self.scheduleRender()
            } else {
                self.updateHistogram()
            }
        }
    }

    private func updateHistogram() {
        guard tab == .adjust, let image = shown?.image else { return }
        Task { [weak self] in
            let h = await Task.detached(priority: .utility) { Histogram.compute(image) }.value
            self?.histogram = h
        }
    }

    private func refreshSwatches() {
        var key = EditState()
        key.turns = state.turns
        key.flipH = state.flipH
        key.flipV = state.flipV
        key.straighten = state.straighten
        key.crop = state.crop
        guard key != swatchKey else { return }
        swatchKey = key
        let engine = self.engine
        Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { engine.filterSwatches(key) }.value
            guard let self, self.swatchKey == key else { return }
            self.swatches = made
        }
    }

    // MARK: - Adjust and filters

    func set(_ key: AdjustKey, _ value: Double) {
        let v = min(key.range.upperBound, max(key.range.lowerBound, value))
        mutate("adjust-" + key.rawValue) { $0.adjust[key] = abs(v) < 0.0005 ? nil : v }
    }

    func nudge(_ key: AdjustKey, by delta: Double) {
        let v = min(key.range.upperBound, max(key.range.lowerBound, ((state.value(key) + delta) * 100).rounded() / 100))
        mutate("adjust-" + key.rawValue, window: 1.5) { $0.adjust[key] = abs(v) < 0.0005 ? nil : v }
    }

    func toggleAuto() { mutate { $0.auto.toggle() } }

    func setFilter(_ f: FilterPreset) {
        mutate {
            $0.filter = f
            if f == .none { $0.filterAmount = 1 }
        }
    }

    func stepFilter(_ delta: Int) {
        let all = FilterPreset.allCases
        let i = all.firstIndex(of: state.filter) ?? 0
        setFilter(all[max(0, min(all.count - 1, i + delta))])
    }

    func setFilterAmount(_ v: Double, window: Double? = nil) {
        mutate("filter-amount", window: window) { $0.filterAmount = min(1, max(0, v)) }
    }

    // MARK: - Crop and rotate

    private var ratio: Double? { EditGeometry.ratio(state.aspect, portrait: state.portrait, canvas: engine.canvasPixels(state)) }

    func setAspect(_ a: AspectChoice) {
        mutate { s in
            s.aspect = a
            let canvas = engine.canvasPixels(s)
            if let r = EditGeometry.ratio(a, portrait: s.portrait, canvas: canvas) {
                var base = s.crop
                if a == .original { base = CGRect(x: 0, y: 0, width: 1, height: 1) }
                // Start from the widest crop of that shape around the current centre.
                base = CGRect(x: base.midX - 0.5, y: base.midY - 0.5, width: 1, height: 1)
                s.crop = EditGeometry.fit(crop: base, ratio: r, canvas: canvas)
            }
        }
    }

    func cycleAspect(_ delta: Int) {
        let all = AspectChoice.allCases
        let i = all.firstIndex(of: state.aspect) ?? 0
        setAspect(all[(i + delta + all.count) % all.count])
    }

    func togglePortrait() {
        mutate { s in
            s.portrait.toggle()
            let canvas = engine.canvasPixels(s)
            if let r = EditGeometry.ratio(s.aspect, portrait: s.portrait, canvas: canvas), s.aspect != .original {
                s.crop = EditGeometry.fit(crop: CGRect(x: s.crop.midX - 0.5, y: s.crop.midY - 0.5, width: 1, height: 1), ratio: r, canvas: canvas)
            }
        }
    }

    func setStraighten(_ degrees: Double, window: Double? = nil) {
        mutate("straighten", window: window) { $0.straighten = min(45, max(-45, (degrees * 10).rounded() / 10)) }
    }

    func rotate(clockwise: Bool) { mutate { $0.rotate(clockwise: clockwise) } }
    func flip(horizontal: Bool) { mutate { $0.flip(horizontal: horizontal) } }

    func resetCrop(everything: Bool) {
        mutate { s in
            s.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
            s.straighten = 0
            s.aspect = .free
            if everything {
                // Undo the turns and mirrors one at a time so the markup follows the photo back.
                if s.flipH { s.flip(horizontal: true) }
                if s.flipV { s.flip(horizontal: false) }
                while s.turns % 4 != 0 { s.rotate(clockwise: false) }
            }
        }
    }

    func moveCrop(dx: Double, dy: Double) {
        mutate("crop-move", window: 1.5) { s in
            let c = s.crop
            s.crop = CGRect(x: min(max(0, c.minX + dx), 1 - c.width), y: min(max(0, c.minY + dy), 1 - c.height), width: c.width, height: c.height)
        }
    }

    /// Grows or shrinks the crop around its centre. With a fixed shape, either direction scales the whole box.
    func resizeCrop(dw: Double, dh: Double) {
        mutate("crop-size", window: 1.5) { s in
            let c = s.crop
            let canvas = engine.canvasPixels(s)
            if let r = EditGeometry.ratio(s.aspect, portrait: s.portrait, canvas: canvas) {
                let grow = dw != 0 ? dw : dh
                let w = min(1, max(0.05, c.width + grow))
                s.crop = EditGeometry.fit(crop: CGRect(x: c.midX - w / 2, y: c.midY - 0.01, width: w, height: 0.02), ratio: r, canvas: canvas)
            } else {
                let w = min(1, max(0.05, c.width + dw)), h = min(1, max(0.05, c.height + dh))
                s.crop = CGRect(x: min(max(0, c.midX - w / 2), 1 - w), y: min(max(0, c.midY - h / 2), 1 - h), width: w, height: h)
            }
        }
    }

    // MARK: - Markup

    func select(_ id: UUID?) {
        selectedID = id
        coalesce = nil
    }

    func update(_ id: UUID, key: String? = nil, window: Double? = nil, _ body: (inout Annotation) -> Void) {
        mutate(key.map { $0 + id.uuidString }, window: window) { s in
            if let i = s.annotations.firstIndex(where: { $0.id == id }) { body(&s.annotations[i]) }
        }
    }

    var currentColor: RGBA { selected?.color ?? color }

    func setColor(_ c: RGBA) {
        color = c
        if let id = selectedID { update(id) { $0.color = c } }
    }

    func cycleColor(_ delta: Int) {
        let all = RGBA.palette
        let i = all.firstIndex(of: currentColor) ?? -1
        setColor(all[(i + delta + all.count) % all.count])
    }

    private var selectedStroke: Annotation? { selected.flatMap { $0.kind == .text || $0.kind.isRedaction ? nil : $0 } }
    private var selectedRedaction: Annotation? { selected.flatMap { $0.kind.isRedaction ? $0 : nil } }

    var currentWidth: Double { selectedStroke?.width ?? strokeWidth }

    func setWidth(_ w: Double, window: Double? = nil) {
        let v = min(0.08, max(0.0015, w))
        strokeWidth = v
        if let a = selectedStroke { update(a.id, key: "width", window: window) { $0.width = v } }
    }

    var currentStrength: Double { selectedRedaction?.width ?? strength }

    func setStrength(_ s: Double, window: Double? = nil) {
        let v = min(4, max(0.2, s))
        strength = v
        if let a = selectedRedaction { update(a.id, key: "strength", window: window) { $0.width = v } }
    }

    var currentFill: Bool { selected.flatMap { $0.kind == .rect || $0.kind == .ellipse ? $0.filled : nil } ?? fill }

    func toggleFill() {
        let v = !currentFill
        fill = v
        if let a = selected, a.kind == .rect || a.kind == .ellipse { update(a.id) { $0.filled = v } }
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        mutate { $0.annotations.removeAll { $0.id == id } }
    }

    func duplicateSelected() {
        guard var copy = selected else { return }
        copy.id = UUID()
        copy.points = copy.points.map { CGPoint(x: $0.x + 0.03, y: $0.y + 0.03) }
        mutate { $0.annotations.append(copy) }
        selectedID = copy.id
    }

    func bringSelectedToFront() {
        guard let id = selectedID else { return }
        mutate { s in
            if let i = s.annotations.firstIndex(where: { $0.id == id }) { s.annotations.append(s.annotations.remove(at: i)) }
        }
    }

    func cycleSelection(_ delta: Int) {
        let all = state.annotations
        guard !all.isEmpty else { return }
        let i = selectedID.flatMap { id in all.firstIndex { $0.id == id } }
        let n = i.map { ($0 + delta + all.count) % all.count } ?? (delta > 0 ? 0 : all.count - 1)
        select(all[n].id)
        tool = .select
    }

    func nudgeSelected(dx: Double, dy: Double) {
        guard let id = selectedID else { return }
        update(id, key: "nudge", window: 1.5) { a in
            a.points = a.points.map { CGPoint(x: min(1.3, max(-0.3, $0.x + dx)), y: min(1.3, max(-0.3, $0.y + dy))) }
        }
    }

    /// Bigger or smaller: the type size for text, the whole shape otherwise.
    func scaleSelected(_ f: Double) {
        guard let a = selected else {
            setWidth(strokeWidth * f)
            return
        }
        if a.kind == .text {
            update(a.id, key: "scale", window: 1.5) { $0.size = min(0.8, max(0.012, $0.size * f)) }
            return
        }
        let xs = a.points.map(\.x), ys = a.points.map(\.y)
        let cx = ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2, cy = ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2
        update(a.id, key: "scale", window: 1.5) { m in
            m.points = m.points.map { CGPoint(x: cx + ($0.x - cx) * f, y: cy + ($0.y - cy) * f) }
        }
    }

    func rotateSelected(by degrees: Double) {
        guard let a = selected, a.kind == .text else { return }
        update(a.id, key: "rotate", window: 1.5) { m in
            var r = m.rotation + degrees
            if r > 180 { r -= 360 }
            if r < -180 { r += 360 }
            m.rotation = r
        }
    }

    private var cropCentre: CGPoint { CGPoint(x: state.crop.midX, y: state.crop.midY) }

    /// How big the kept part of the photo is next to the whole canvas, so new text suits what will be saved.
    private var cropShort: Double {
        let px = engine.canvasPixels(state)
        let c = state.crop
        return Double(min(c.width * px.width, c.height * px.height) / max(min(px.width, px.height), 1))
    }

    /// Adds something from the keyboard: the current tool's shape, in the middle of the photo.
    func addDefaultShape() {
        guard let kind = tool.kind else { return }
        if kind == .text {
            addText("Text", at: cropCentre, meme: false)
            return
        }
        let c = state.crop
        let w = c.width * 0.3, h = c.height * 0.22
        var a: Annotation
        if kind.isStroke {
            a = Annotation(kind: kind, points: [CGPoint(x: c.midX - w / 2, y: c.midY), CGPoint(x: c.midX + w / 2, y: c.midY)])
        } else if kind == .line || kind == .arrow {
            a = Annotation(kind: kind, points: [CGPoint(x: c.midX - w / 2, y: c.midY + h / 2), CGPoint(x: c.midX + w / 2, y: c.midY - h / 2)])
        } else {
            a = Annotation(kind: kind, points: [CGPoint(x: c.midX - w / 2, y: c.midY - h / 2), CGPoint(x: c.midX + w / 2, y: c.midY + h / 2)])
        }
        a.color = color
        a.width = kind.isRedaction ? strength : strokeWidth
        a.filled = fill && (kind == .rect || kind == .ellipse)
        mutate { $0.annotations.append(a) }
        selectedID = a.id
        tool = .select
    }

    // MARK: - Text, memes and stickers

    @discardableResult
    func addText(_ text: String, at n: CGPoint, meme: Bool, edit: Bool = true) -> UUID {
        var a = Annotation(kind: .text, points: [n])
        a.text = text
        a.wrap = Double(state.crop.width) * 0.92
        if meme {
            a.font = .impact
            a.color = .white
            a.outline = true
            a.uppercase = true
            a.size = 0.1 * cropShort
        } else {
            a.font = .helvetica
            a.color = color
            a.outline = false
            a.uppercase = false
            a.size = 0.06 * cropShort
        }
        mutate { $0.annotations.append(a) }
        selectedID = a.id
        tool = .select
        if edit { beginTextEdit(.annotation) }
        return a.id
    }

    /// The classic layout: one line across the top, one across the bottom. Picks up the line already there.
    func memeText(top: Bool) {
        let c = state.crop
        let y = c.minY + c.height * (top ? 0.12 : 0.88)
        if let existing = state.annotations.first(where: {
            $0.kind == .text && !isSticker($0) && abs(($0.points.first?.y ?? -9) - y) < c.height * 0.08 && abs(($0.points.first?.x ?? -9) - c.midX) < c.width * 0.25
        }) {
            select(existing.id)
            beginTextEdit(.annotation)
            return
        }
        addText(top ? "TOP TEXT" : "BOTTOM TEXT", at: CGPoint(x: c.midX, y: y), meme: true)
    }

    func isSticker(_ a: Annotation) -> Bool { a.kind == .text && EditorModel.stickers.contains(a.text) }

    func addSticker(_ emoji: String) {
        var a = Annotation(kind: .text, points: [cropCentre])
        a.text = emoji
        a.font = .helvetica
        a.color = .white
        a.outline = false
        a.uppercase = false
        a.size = 0.2 * cropShort
        mutate { $0.annotations.append(a) }
        selectedID = a.id
        tool = .select
    }

    /// From the keyboard: adds a sticker, or swaps the selected one for the next in the list.
    func cycleSticker(_ delta: Int) {
        let all = EditorModel.stickers
        if let a = selected, isSticker(a), let i = all.firstIndex(of: a.text) {
            update(a.id, key: "sticker", window: 2) { $0.text = all[(i + delta + all.count) % all.count] }
        } else {
            addSticker(all[0])
        }
    }

    var selectedText: String {
        get { selected?.text ?? "" }
        set {
            guard let id = selectedID else { return }
            update(id, key: "text") { $0.text = newValue }
        }
    }

    var captionText: String {
        get { state.caption?.text ?? "" }
        set {
            mutate("caption-text") { s in
                var c = s.caption ?? Caption()
                c.text = newValue
                s.caption = c
            }
        }
    }

    func updateCaption(_ key: String? = nil, _ body: (inout Caption) -> Void) {
        mutate(key) { s in
            var c = s.caption ?? Caption()
            body(&c)
            s.caption = c
        }
    }

    func removeCaption() { mutate { $0.caption = nil } }

    func beginTextEdit(_ target: TextTarget) {
        if target == .annotation, selected?.kind != .text { return }
        coalesce = nil
        focusTarget = target
        focusRequest += 1
    }

    func endTextEditing() {
        coalesce = nil
        if app?.window?.firstResponder is NSTextView { app?.window?.makeFirstResponder(nil) }
    }

    // MARK: - Pointer

    private enum Drag {
        case none, compare, cropMove, cropHandle(Int), stroke(UUID), shape(UUID), move(UUID), handle(UUID, Int)
    }

    @ObservationIgnored private var drag = Drag.none
    @ObservationIgnored private var dragStart = CGPoint.zero
    @ObservationIgnored private var dragStartVirtual = CGPoint.zero
    @ObservationIgnored private var dragOrigin = EditState()
    @ObservationIgnored private var undoDepthAtDown = 0
    @ObservationIgnored private var lastClick: (id: UUID, time: TimeInterval)?

    /// How far above a text box its rotation handle floats, in the same units as `slop`.
    static func handleLift(slop: CGFloat) -> CGFloat { slop * 2.6 }

    /// Grab points of a selected item, in virtual canvas units.
    static func handles(_ a: Annotation, canvas: CGSize, lift: CGFloat) -> [CGPoint] {
        let pts = a.points.map { CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height) }
        guard let first = pts.first else { return [] }
        switch a.kind {
        case .line, .arrow:
            return pts.count > 1 ? [pts[0], pts[1]] : []
        case .rect, .ellipse, .blur, .pixelate:
            guard pts.count > 1 else { return [] }
            let r = CGRect(x: min(pts[0].x, pts[1].x), y: min(pts[0].y, pts[1].y), width: abs(pts[0].x - pts[1].x), height: abs(pts[0].y - pts[1].y))
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        case .text:
            let b = Markup.bounds(a, canvas: canvas)
            let t = CGFloat(a.rotation) * .pi / 180
            func turn(_ p: CGPoint) -> CGPoint {
                let dx = p.x - first.x, dy = p.y - first.y
                return CGPoint(x: first.x + dx * cos(t) - dy * sin(t), y: first.y + dx * sin(t) + dy * cos(t))
            }
            return [turn(CGPoint(x: b.maxX, y: b.maxY)), turn(CGPoint(x: b.midX, y: b.minY - lift))]
        case .pen, .highlighter:
            return []
        }
    }

    private func clamp(_ n: CGPoint) -> CGPoint { CGPoint(x: min(1, max(0, n.x)), y: min(1, max(0, n.y))) }

    /// `n` is the pointer as a fraction of the canvas; `slop` is how close counts as a hit, in virtual units.
    func pointerDown(_ n: CGPoint, slop: CGFloat) {
        guard !saving else { return }
        endTextEditing()
        let d = display
        drag = .none
        guard !d.stale else { return }
        coalesce = nil
        dragStart = n
        dragOrigin = state
        undoDepthAtDown = undoStack.count
        let canvas = d.layout.canvas
        let p = CGPoint(x: n.x * canvas.width, y: n.y * canvas.height)
        dragStartVirtual = p
        switch tab {
        case .adjust, .filters:
            // Press and hold the photo to see it without the adjustments.
            if state.hasLook, !comparing {
                comparing = true
                drag = .compare
                scheduleRender()
            }
        case .crop:
            drag = cropHit(p, canvas: canvas, slop: slop)
        case .markup, .meme:
            markDown(n, p, canvas: canvas, slop: slop)
        }
    }

    private func cropHit(_ p: CGPoint, canvas: CGSize, slop: CGFloat) -> Drag {
        let c = state.crop
        let r = CGRect(x: c.minX * canvas.width, y: c.minY * canvas.height, width: c.width * canvas.width, height: c.height * canvas.height)
        let grab = slop * 1.8
        for (h, x, y) in [(0, r.minX, r.minY), (2, r.maxX, r.minY), (4, r.maxX, r.maxY), (6, r.minX, r.maxY)] where hypot(p.x - x, p.y - y) <= grab {
            return .cropHandle(h)
        }
        if abs(p.y - r.minY) <= slop, p.x > r.minX, p.x < r.maxX { return .cropHandle(1) }
        if abs(p.x - r.maxX) <= slop, p.y > r.minY, p.y < r.maxY { return .cropHandle(3) }
        if abs(p.y - r.maxY) <= slop, p.x > r.minX, p.x < r.maxX { return .cropHandle(5) }
        if abs(p.x - r.minX) <= slop, p.y > r.minY, p.y < r.maxY { return .cropHandle(7) }
        return r.contains(p) ? .cropMove : .none
    }

    private func markDown(_ n: CGPoint, _ p: CGPoint, canvas: CGSize, slop: CGFloat) {
        switch tool {
        case .select:
            if let a = selected,
               let h = EditorModel.handles(a, canvas: canvas, lift: EditorModel.handleLift(slop: slop)).firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= slop * 1.3 }) {
                drag = .handle(a.id, h)
                return
            }
            guard let hit = state.annotations.last(where: { Markup.hit($0, at: p, canvas: canvas, slop: slop * 0.6) }) else {
                selectedID = nil
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let twice = lastClick.map { $0.id == hit.id && now - $0.time < NSEvent.doubleClickInterval } ?? false
            lastClick = (hit.id, now)
            select(hit.id)
            if twice, hit.kind == .text {
                beginTextEdit(.annotation)
                return
            }
            drag = .move(hit.id)
        case .text:
            addText("Text", at: clamp(n), meme: tab == .meme)
        default:
            guard let kind = tool.kind else { return }
            let c = clamp(n)
            var a = Annotation(kind: kind, points: kind.isStroke ? [c] : [c, c])
            a.color = color
            a.width = kind.isRedaction ? strength : strokeWidth
            a.filled = fill && (kind == .rect || kind == .ellipse)
            mutate("gesture") { $0.annotations.append(a) }
            if kind.isStroke {
                selectedID = nil
                drag = .stroke(a.id)
            } else {
                selectedID = a.id
                drag = .shape(a.id)
            }
        }
    }

    func pointerDrag(_ n: CGPoint, shift: Bool) {
        let canvas = engine.layout(state, fullCanvas: true).canvas
        func index(_ id: UUID) -> Int? { state.annotations.firstIndex { $0.id == id } }
        switch drag {
        case .none, .compare:
            break
        case .cropMove:
            let o = dragOrigin.crop
            let x = min(max(0, o.minX + n.x - dragStart.x), 1 - o.width), y = min(max(0, o.minY + n.y - dragStart.y), 1 - o.height)
            mutate("gesture") { $0.crop = CGRect(x: x, y: y, width: o.width, height: o.height) }
        case .cropHandle(let h):
            cropDragged(h, to: clamp(n), canvas: canvas)
        case .stroke(let id):
            guard let i = index(id), let last = state.annotations[i].points.last else { return }
            let c = clamp(n)
            if hypot((c.x - last.x) * canvas.width, (c.y - last.y) * canvas.height) > 1.6 {
                mutate("gesture") { $0.annotations[i].points.append(c) }
            }
        case .shape(let id):
            guard let i = index(id) else { return }
            var e = clamp(n)
            if shift { e = constrained(from: dragStart, to: e, kind: state.annotations[i].kind, canvas: canvas) }
            mutate("gesture") { $0.annotations[i].points[1] = e }
        case .move(let id):
            guard let i = index(id), let o = dragOrigin.annotations.first(where: { $0.id == id }) else { return }
            let dx = n.x - dragStart.x, dy = n.y - dragStart.y
            mutate("gesture") { $0.annotations[i].points = o.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
        case .handle(let id, let h):
            guard let i = index(id), let o = dragOrigin.annotations.first(where: { $0.id == id }) else { return }
            switch o.kind {
            case .line, .arrow:
                guard o.points.count > 1 else { return }
                var e = n
                if shift { e = constrained(from: o.points[1 - h], to: n, kind: o.kind, canvas: canvas) }
                mutate("gesture") { $0.annotations[i].points[h] = e }
            case .rect, .ellipse, .blur, .pixelate:
                guard o.points.count > 1 else { return }
                let l = min(o.points[0].x, o.points[1].x), r = max(o.points[0].x, o.points[1].x)
                let t = min(o.points[0].y, o.points[1].y), b = max(o.points[0].y, o.points[1].y)
                let anchors = [CGPoint(x: r, y: b), CGPoint(x: l, y: b), CGPoint(x: l, y: t), CGPoint(x: r, y: t)]
                var e = n
                if shift { e = constrained(from: anchors[h], to: n, kind: o.kind, canvas: canvas) }
                mutate("gesture") { $0.annotations[i].points = [anchors[h], e] }
            case .text:
                let c = CGPoint(x: o.points[0].x * canvas.width, y: o.points[0].y * canvas.height)
                let p = CGPoint(x: n.x * canvas.width, y: n.y * canvas.height)
                if h == 0 {
                    let d0 = max(hypot(dragStartVirtual.x - c.x, dragStartVirtual.y - c.y), 1)
                    let k = Double(hypot(p.x - c.x, p.y - c.y) / d0)
                    mutate("gesture") { $0.annotations[i].size = min(0.8, max(0.012, o.size * k)) }
                } else {
                    var deg = Double(atan2(p.y - c.y, p.x - c.x)) * 180 / .pi + 90
                    if deg > 180 { deg -= 360 }
                    for snap in [-180.0, -90, 0, 90, 180] where abs(deg - snap) < 3 { deg = snap }
                    mutate("gesture") { $0.annotations[i].rotation = deg }
                }
            case .pen, .highlighter:
                break
            }
        }
    }

    /// With Shift: squares and circles, and lines at multiples of 45°.
    private func constrained(from a: CGPoint, to b: CGPoint, kind: MarkKind, canvas: CGSize) -> CGPoint {
        let dx = (b.x - a.x) * canvas.width, dy = (b.y - a.y) * canvas.height
        if kind == .line || kind == .arrow {
            let step = CGFloat.pi / 4
            let angle = (atan2(dy, dx) / step).rounded() * step
            let len = hypot(dx, dy)
            return CGPoint(x: a.x + cos(angle) * len / canvas.width, y: a.y + sin(angle) * len / canvas.height)
        }
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: a.x + (dx < 0 ? -side : side) / canvas.width, y: a.y + (dy < 0 ? -side : side) / canvas.height)
    }

    private func cropDragged(_ h: Int, to n: CGPoint, canvas: CGSize) {
        let o = dragOrigin.crop
        let minSide: CGFloat = 0.04
        let left = [0, 6, 7].contains(h), right = [2, 3, 4].contains(h), top = [0, 1, 2].contains(h), bottom = [4, 5, 6].contains(h)
        var l = o.minX, r = o.maxX, t = o.minY, b = o.maxY
        if left { l = min(n.x, r - minSide) }
        if right { r = max(n.x, l + minSide) }
        if top { t = min(n.y, b - minSide) }
        if bottom { b = max(n.y, t + minSide) }
        var rect = CGRect(x: l, y: t, width: r - l, height: b - t)
        if let ratio {
            let rn = CGFloat(ratio) * canvas.height / max(canvas.width, 1)       // the shape in canvas fractions
            if (left || right) && (top || bottom) {
                let ax = left ? o.maxX : o.minX, ay = top ? o.maxY : o.minY
                var w = rect.width, hh = rect.height
                if w / rn > hh { hh = w / rn } else { w = hh * rn }
                let k = min(1, (left ? ax : 1 - ax) / w, (top ? ay : 1 - ay) / hh)
                w *= k
                hh *= k
                rect = CGRect(x: left ? ax - w : ax, y: top ? ay - hh : ay, width: w, height: hh)
            } else if left || right {
                var w = rect.width, hh = w / rn
                let room = 2 * min(o.midY, 1 - o.midY)
                if hh > room {
                    hh = room
                    w = hh * rn
                }
                let ax = left ? o.maxX : o.minX
                rect = CGRect(x: left ? ax - w : ax, y: o.midY - hh / 2, width: w, height: hh)
            } else {
                var hh = rect.height, w = hh * rn
                let room = 2 * min(o.midX, 1 - o.midX)
                if w > room {
                    w = room
                    hh = w / rn
                }
                let ay = top ? o.maxY : o.minY
                rect = CGRect(x: o.midX - w / 2, y: top ? ay - hh : ay, width: w, height: hh)
            }
        }
        mutate("gesture") { $0.crop = rect }
    }

    func pointerUp() {
        defer {
            drag = .none
            coalesce = nil
        }
        switch drag {
        case .compare:
            comparing = false
            scheduleRender()
        case .shape(let id):
            guard let a = state.annotations.first(where: { $0.id == id }), a.points.count > 1 else { return }
            let canvas = engine.layout(state, fullCanvas: true).canvas
            let size = hypot((a.points[1].x - a.points[0].x) * canvas.width, (a.points[1].y - a.points[0].y) * canvas.height)
            if size < 8 {
                // A click rather than a drag: nothing worth keeping.
                state = dragOrigin
                if undoStack.count > undoDepthAtDown { undoStack.removeLast(undoStack.count - undoDepthAtDown) }
                selectedID = nil
                stateChanged()
            } else {
                tool = .select
            }
        default:
            break
        }
    }

    // MARK: - Keyboard

    /// Every key while the editor is open. Returns true when the key was used.
    func handleKey(_ k: KeyStroke, editingText: Bool) -> Bool {
        if saving { return true }
        var c = ""
        if case .char(let s) = k.key { c = s }

        if editingText {
            switch k.key {
            case .escape, .tab:
                endTextEditing()
                return true
            case .ret:
                if k.opt || k.shift {
                    // A line break inside the text.
                    if let field = app?.window?.firstResponder as? NSTextView {
                        field.insertNewlineIgnoringFieldEditor(nil)
                    } else {
                        NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                    }
                    return true
                }
                endTextEditing()
                if k.cmd { app?.saveEdit(replace: false) }
                return true
            default:
                if k.cmd, c == "s" {
                    endTextEditing()
                    if k.shift { app?.confirmReplaceOriginal() } else { app?.saveEdit(replace: false) }
                    return true
                }
                return false
            }
        }

        if k.cmd {
            if k.ctrl { return false }
            switch k.key {
            case .ret: app?.saveEdit(replace: false)
            case .delete: resetAll()
            case .char("s"): if k.shift { app?.confirmReplaceOriginal() } else { app?.saveEdit(replace: false) }
            case .char("z"): if k.shift { redo() } else { undo() }
            case .char("d"): duplicateSelected()
            case .char("/"): app?.perform(.shortcuts)
            default: return false
            }
            return true
        }
        if k.ctrl { return false }

        switch k.key {
        case .escape:
            if selectedID != nil { select(nil) }
            else if tool != .select { tool = .select }
            else { app?.requestCloseEditor() }
            return true
        case .char("?"):
            app?.perform(.shortcuts)
            return true
        case .char("\\"):
            toggleCompare()
            return true
        case .char(let d) where !k.opt && ["1", "2", "3", "4", "5"].contains(d):
            if let t = EditorTab(rawValue: (Int(d) ?? 1) - 1) { setTab(t) }
            return true
        default:
            break
        }

        switch tab {
        case .adjust: adjustKey(k, c)
        case .filters: filterKey(k, c)
        case .crop: cropKey(k, c)
        case .markup: if !markKey(k, c) { toolKey(k, c) }
        case .meme: if !markKey(k, c) { memeKey(k, c) }
        }
        return true
    }

    private func adjustKey(_ k: KeyStroke, _ c: String) {
        let all = AdjustKey.allCases
        let i = all.firstIndex(of: focusAdjust) ?? 0
        let step = k.opt ? 0.01 : (k.shift ? 0.25 : 0.05)
        switch k.key {
        case .up: focusAdjust = all[max(0, i - 1)]
        case .down: focusAdjust = all[min(all.count - 1, i + 1)]
        case .left: nudge(focusAdjust, by: -step)
        case .right: nudge(focusAdjust, by: step)
        case .delete, .char("0"): mutate { $0.adjust[focusAdjust] = nil }
        case .char("a"): toggleAuto()
        default: break
        }
    }

    private func filterKey(_ k: KeyStroke, _ c: String) {
        switch k.key {
        case .left: stepFilter(-1)
        case .right: stepFilter(1)
        case .up: stepFilter(-3)
        case .down: stepFilter(3)
        case .char("-"), .char("["): setFilterAmount(state.filterAmount - 0.1, window: 1.5)
        case .char("="), .char("]"): setFilterAmount(state.filterAmount + 0.1, window: 1.5)
        case .delete, .char("0"): setFilter(.none)
        default: break
        }
    }

    private func cropKey(_ k: KeyStroke, _ c: String) {
        let step = k.opt ? 0.002 : 0.01
        switch k.key {
        case .left: if k.shift { resizeCrop(dw: -0.02, dh: 0) } else { moveCrop(dx: -step, dy: 0) }
        case .right: if k.shift { resizeCrop(dw: 0.02, dh: 0) } else { moveCrop(dx: step, dy: 0) }
        case .up: if k.shift { resizeCrop(dw: 0, dh: 0.02) } else { moveCrop(dx: 0, dy: -step) }
        case .down: if k.shift { resizeCrop(dw: 0, dh: -0.02) } else { moveCrop(dx: 0, dy: step) }
        case .char("["): setStraighten(state.straighten - 0.5, window: 1.5)
        case .char("]"): setStraighten(state.straighten + 0.5, window: 1.5)
        case .char("{"): setStraighten(state.straighten - 5, window: 1.5)
        case .char("}"): setStraighten(state.straighten + 5, window: 1.5)
        case .char("r"): rotate(clockwise: !k.shift)
        case .char("h"): flip(horizontal: true)
        case .char("v"): flip(horizontal: false)
        case .char("a"): cycleAspect(k.shift ? -1 : 1)
        case .char("x"): togglePortrait()
        case .delete, .char("0"): resetCrop(everything: k.shift)
        default: break
        }
    }

    /// Keys that act on the selected item, shared by Markup and Meme. False when the key is something else.
    private func markKey(_ k: KeyStroke, _ c: String) -> Bool {
        let step = k.opt ? 0.001 : (k.shift ? 0.025 : 0.005)
        switch k.key {
        case .tab:
            cycleSelection(k.shift ? -1 : 1)
        case .left where selectedID != nil: nudgeSelected(dx: -step, dy: 0)
        case .right where selectedID != nil: nudgeSelected(dx: step, dy: 0)
        case .up where selectedID != nil: nudgeSelected(dx: 0, dy: -step)
        case .down where selectedID != nil: nudgeSelected(dx: 0, dy: step)
        case .delete where selectedID != nil: deleteSelected()
        case .ret:
            if selected?.kind == .text { beginTextEdit(.annotation) }
            else if selectedID == nil, tab == .markup, tool != .select { addDefaultShape() }
        case .char("="): scaleSelected(1.1)
        case .char("-"): scaleSelected(1 / 1.1)
        case .char("]"):
            if selectedRedaction != nil || (selectedID == nil && tool.kind?.isRedaction == true) { setStrength(currentStrength * 1.2, window: 1.5) }
            else { setWidth(currentWidth * 1.2, window: 1.5) }
        case .char("["):
            if selectedRedaction != nil || (selectedID == nil && tool.kind?.isRedaction == true) { setStrength(currentStrength / 1.2, window: 1.5) }
            else { setWidth(currentWidth / 1.2, window: 1.5) }
        case .char(","): rotateSelected(by: -5)
        case .char("."): rotateSelected(by: 5)
        case .char("c"): cycleColor(k.shift ? -1 : 1)
        default:
            return false
        }
        return true
    }

    private func toolKey(_ k: KeyStroke, _ c: String) {
        if c == "f" {
            toggleFill()
            return
        }
        guard !k.shift, !k.opt, let t = EditorTool.allCases.first(where: { $0.key == c }) else { return }
        tool = t
        if t != .select { select(nil) }
    }

    private func memeKey(_ k: KeyStroke, _ c: String) {
        func style(_ body: (inout Annotation) -> Void) {
            if let a = selected, a.kind == .text { update(a.id, body) }
        }
        switch c {
        case "t": memeText(top: true)
        case "b": memeText(top: false)
        case "n": addText("TEXT", at: cropCentre, meme: true)
        case "k":
            if k.shift { updateCaption { $0.top.toggle() } } else { beginTextEdit(.caption) }
        case "d": updateCaption { $0.dark.toggle() }
        case "u": style { $0.uppercase.toggle() }
        case "o": style { $0.outline.toggle() }
        case "g": style { $0.boxed.toggle() }
        case "f":
            let all = FontChoice.allCases
            style { a in
                let i = all.firstIndex(of: a.font) ?? 0
                a.font = all[(i + (k.shift ? -1 : 1) + all.count) % all.count]
            }
        case "s": cycleSticker(k.shift ? -1 : 1)
        case "y": setFilter(state.filter == .deepFry ? .none : .deepFry)
        default: break
        }
    }

    // MARK: - For scripted runs

    /// True once the picture on screen matches the edit.
    var settled: Bool { !rendering && !renderAgain && shown != nil && !display.stale }

    /// What the canvas shows, as one picture, so a scripted run can check a saved file against the preview.
    func composite() -> CGImage? {
        guard let shown else { return nil }
        let d = display
        let layout = d.layout
        let scale = CGFloat(shown.image.width) / max(layout.imageRect.width, 1)
        let w = Int((layout.size.width * scale).rounded()), h = Int((layout.size.height * scale).rounded())
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let img = layout.imageRect
        ctx.draw(shown.image, in: CGRect(x: img.minX * scale, y: CGFloat(h) - img.maxY * scale, width: img.width * scale, height: img.height * scale))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        Markup.draw(d.state, layout: layout, in: ctx)
        return ctx.makeImage()
    }

    var debugSummary: String {
        let adj = state.adjust.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key.rawValue)=\(String(format: "%.2f", $0.value))" }.joined(separator: ",")
        let c = state.crop
        let sel = selected.map { "\($0.kind.rawValue):\($0.text)" } ?? "-"
        return "editor tab=\(tab.title) tool=\(tool.rawValue) adj=[\(adj)] auto=\(state.auto) filter=\(state.filter.rawValue)@\(String(format: "%.2f", state.filterAmount)) "
            + "turns=\(state.turns) flip=\(state.flipH ? "h" : "")\(state.flipV ? "v" : "") straighten=\(state.straighten) "
            + "crop=\(String(format: "%.3f,%.3f,%.3f,%.3f", c.minX, c.minY, c.width, c.height)) aspect=\(state.aspect.rawValue) "
            + "marks=\(state.annotations.count) selected=\(sel) caption=\(state.caption?.text ?? "-") undo=\(undoStack.count) redo=\(redoStack.count) "
            + "dirty=\(dirty) focus=\(focusAdjust.rawValue) color=\(RGBA.paletteNames[RGBA.palette.firstIndex(of: currentColor) ?? 0]) shown=\(shown.map { "\($0.image.width)x\($0.image.height)" } ?? "-")"
    }
}

// MARK: - Opening, closing and saving

extension AppModel {
    /// False while something is on screen that new files shouldn't be dropped into.
    var acceptsFiles: Bool { editor == nil && vault == nil && !locked }

    func openEditor() {
        guard editor == nil, vault == nil, !locked, let item = targetItems.first, targetIDs.count == 1, !item.kind.isVideo else { return }
        let size = CGSize(width: item.pixelWidth, height: item.pixelHeight)
        Task { [weak self] in
            let engine = await Task.detached(priority: .userInitiated) {
                EditEngine(url: item.url, pixelSize: size, rotation: item.rotation)
            }.value
            guard let self, self.editor == nil, !self.locked else { return }
            guard let engine else {
                self.showToast("exclamationmark.triangle", "“\(item.name)” can’t be edited")
                return
            }
            self.video?.pause()
            let made = EditorModel(item: item, engine: engine, app: self)
            withAnimation(Theme.swoosh) { self.editor = made }
        }
    }

    func requestCloseEditor() {
        guard let editor, !editor.saving else { return }
        guard editor.dirty else {
            closeEditor()
            return
        }
        ask(Confirm(title: "Discard your edits?",
                    message: "The changes to “\(editor.item.name)” haven’t been saved.",
                    confirmTitle: "Discard Edits",
                    onConfirm: { [weak self] in self?.closeEditor() }))
    }

    func closeEditor() {
        editor?.endTextEditing()
        withAnimation(Theme.swoosh) { editor = nil }
    }

    func confirmReplaceOriginal() {
        guard let editor, !editor.saving else { return }
        guard editor.dirty else {
            showToast("checkmark.circle", "Nothing has been changed yet")
            return
        }
        ask(Confirm(title: "Replace “\(editor.item.name)”?",
                    message: "The edited photo takes its place. The original goes to the Trash, and ⌘Z brings it back.",
                    confirmTitle: "Replace Original",
                    onConfirm: { [weak self] in self?.saveEdit(replace: true) }))
    }

    /// Renders the edit at full size and writes it next to the original, or in its place.
    func saveEdit(replace: Bool) {
        guard let editor, let library, !editor.saving else { return }
        guard editor.dirty else {
            showToast("checkmark.circle", "Nothing has been changed yet")
            return
        }
        editor.endTextEditing()
        editor.saving = true
        let item = editor.item, state = editor.state, engine = editor.engine
        let dir = item.url.deletingLastPathComponent()
        let out = EditEngine.outputType(for: item.url)
        let base = (item.name as NSString).deletingPathExtension
        showToast("square.and.arrow.down", "Saving…", progress: true)

        Task { [weak self] in
            let written: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let image = try engine.render(state)
                    // A replacement is written under a hidden name first, so the original is only touched once it exists.
                    let dest = replace ? dir.appendingPathComponent(".umbra-edit-\(UUID().uuidString).\(out.ext)")
                                       : FileOps.uniqueURL(in: dir, name: "\(base) edited.\(out.ext)")
                    try EditEngine.write(image, to: dest, type: out.type, metadataFrom: item.url)
                    // Photos without a capture date are sorted by when the file was made: keep the original's.
                    if let made = (try? item.url.resourceValues(forKeys: [.creationDateKey]))?.creationDate {
                        try? FileManager.default.setAttributes([.creationDate: made], ofItemAtPath: dest.path)
                    }
                    return .success(dest)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            let fail: (String) -> Void = { message in
                self.editor?.saving = false
                self.showToast("exclamationmark.triangle", message)
            }
            guard case .success(var dest) = written else {
                if case .failure(let e) = written { fail(e.localizedDescription) }
                return
            }

            if replace {
                let fm = FileManager.default
                var trashedRef: NSURL?
                do { try fm.trashItem(at: item.url, resultingItemURL: &trashedRef) } catch {
                    try? fm.removeItem(at: dest)
                    fail("The original couldn’t be moved to the Trash, so nothing was replaced")
                    return
                }
                let sameType = out.ext.lowercased() == item.url.pathExtension.lowercased()
                let final = sameType ? item.url : FileOps.uniqueURL(in: dir, name: "\(base).\(out.ext)")
                do { try fm.moveItem(at: dest, to: final) } catch {
                    if let t = trashedRef as URL? { try? fm.moveItem(at: t, to: item.url) }
                    try? fm.removeItem(at: dest)
                    fail("The edited photo couldn’t be put in place; the original is back where it was")
                    return
                }
                dest = final
                let newID = self.relativeID(of: final, in: library)
                library.adoptEdit(old: item.id, new: newID)
                if let trashed = trashedRef as URL? {
                    let oldTurns = item.rotation
                    self.pushUndo("Replace Original") { [weak self] in
                        Task { @MainActor in
                            guard let self, let library = self.library else { return }
                            try? FileManager.default.trashItem(at: final, resultingItemURL: nil)
                            library.setRotation(item.id, oldTurns)
                            await library.restore([(item.url, trashed)])
                            self.refreshDisplay()
                            self.showToast("arrow.uturn.backward", "Original restored")
                        }
                    }
                }
            }

            await library.rescan()
            self.refreshDisplay()
            let id = self.relativeID(of: dest, in: library)
            self.closeEditor()
            if self.displayIndex[id] != nil {
                if self.viewerPresented, let i = self.displayIndex[id] {
                    self.viewerIndex = i
                    self.viewerID = id
                    self.viewerZoom = 1
                    self.viewerPan = .zero
                    self.syncVideo()
                } else {
                    self.selection = [id]
                    self.focusID = id
                    self.anchorID = id
                    self.reveal(id, animated: false)
                }
            }
            if replace {
                self.showToast("checkmark.circle.fill", "Replaced “\(item.name)”", actionTitle: "Undo") { [weak self] in self?.runUndo() }
            } else {
                self.showToast("checkmark.circle.fill", "Saved as “\(dest.lastPathComponent)”")
            }
        }
    }

    private func relativeID(of url: URL, in library: Library) -> String {
        let prefix = library.root.path + "/"
        return url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : url.lastPathComponent
    }
}

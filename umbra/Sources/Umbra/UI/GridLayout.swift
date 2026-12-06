import Foundation
import CoreGraphics

/// Every thumbnail's frame, computed up front. Because the whole layout is known analytically we can
/// virtualise the grid ourselves, navigate it by keyboard, and know where any photo sits for the
/// open/close animation without asking the view tree.
struct GridLayout {
    struct Row {
        var y: CGFloat
        var height: CGFloat
        var range: Range<Int>
    }

    struct Header {
        var rect: CGRect
        var section: Int
    }

    var frames: [CGRect] = []
    var rows: [Row] = []
    var headers: [Header] = []
    var contentHeight: CGFloat = 0
    var width: CGFloat = 0
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0

    struct Config: Equatable {
        var width: CGFloat
        var rowHeight: CGFloat
        var gap: CGFloat
        var style: LayoutStyle
        var topInset: CGFloat
        var bottomInset: CGFloat
        var sideInset: CGFloat
        var headerHeight: CGFloat
    }

    static func compute(aspects: [CGFloat], sections: [GridSection], config c: Config) -> GridLayout {
        var out = GridLayout()
        out.width = c.width
        out.topInset = c.topInset
        out.bottomInset = c.bottomInset
        out.frames = [CGRect](repeating: .zero, count: aspects.count)
        let W = max(c.width - c.sideInset * 2, 120)
        var y = c.topInset

        for (si, section) in sections.enumerated() {
            if c.headerHeight > 0 && !section.title.isEmpty {
                out.headers.append(Header(rect: CGRect(x: c.sideInset, y: y, width: W, height: c.headerHeight), section: si))
                y += c.headerHeight
            }
            let lo = section.range.lowerBound, hi = section.range.upperBound
            guard lo < hi else { continue }

            if c.style == .square {
                let cols = max(2, Int(((W + c.gap) / (c.rowHeight + c.gap)).rounded(.down)))
                let cell = (W - c.gap * CGFloat(cols - 1)) / CGFloat(cols)
                var i = lo
                while i < hi {
                    let end = min(i + cols, hi)
                    for k in i..<end {
                        out.frames[k] = CGRect(x: c.sideInset + CGFloat(k - i) * (cell + c.gap), y: y, width: cell, height: cell)
                    }
                    out.rows.append(Row(y: y, height: cell, range: i..<end))
                    y += cell + c.gap
                    i = end
                }
            } else {
                var start = lo
                var sum: CGFloat = 0
                var i = lo
                var previous: CGFloat?
                while i < hi {
                    sum += min(max(aspects[i], 0.42), 3.2)
                    let n = CGFloat(i - start + 1)
                    let natural = sum * c.rowHeight + c.gap * (n - 1)
                    let isLast = i == hi - 1
                    if natural >= W || isLast {
                        // Full rows stretch to the edge; a short last row matches the row above it.
                        var h = (W - c.gap * (n - 1)) / sum
                        let justified = natural >= W || natural > W * 0.82
                        if !justified { h = min(previous ?? c.rowHeight, c.rowHeight) }
                        h = min(h, c.rowHeight * 1.9)
                        previous = h
                        var x = c.sideInset
                        for k in start...i {
                            let w = min(max(aspects[k], 0.42), 3.2) * h
                            out.frames[k] = CGRect(x: x, y: y, width: w, height: h)
                            x += w + c.gap
                        }
                        out.rows.append(Row(y: y, height: h, range: start..<(i + 1)))
                        y += h + c.gap
                        start = i + 1
                        sum = 0
                    }
                    i += 1
                }
            }
            y += c.headerHeight > 0 ? 18 : 0
        }
        out.contentHeight = y + c.bottomInset
        return out
    }

    // MARK: Queries

    /// Rows intersecting the vertical band, found by binary search.
    func rowRange(minY: CGFloat, maxY: CGFloat) -> Range<Int> {
        guard !rows.isEmpty else { return 0..<0 }
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rows[mid].y + rows[mid].height < minY { lo = mid + 1 } else { hi = mid }
        }
        let first = lo
        hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rows[mid].y <= maxY { lo = mid + 1 } else { hi = mid }
        }
        return first..<max(first, lo)
    }

    func itemRange(minY: CGFloat, maxY: CGFloat) -> Range<Int> {
        let r = rowRange(minY: minY, maxY: maxY)
        guard !r.isEmpty else { return 0..<0 }
        return rows[r.lowerBound].range.lowerBound..<rows[r.upperBound - 1].range.upperBound
    }

    func row(of index: Int) -> Int? {
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rows[mid].range.upperBound <= index { lo = mid + 1 } else { hi = mid }
        }
        return lo < rows.count && rows[lo].range.contains(index) ? lo : nil
    }

    /// The item in the neighbouring row that sits closest to this one horizontally.
    func vertical(from index: Int, delta: Int) -> Int? {
        guard let r = row(of: index) else { return nil }
        let target = r + delta
        guard target >= 0, target < rows.count, frames.indices.contains(index) else { return nil }
        let x = frames[index].midX
        var best: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for k in rows[target].range {
            let f = frames[k]
            let d = x < f.minX ? f.minX - x : (x > f.maxX ? x - f.maxX : 0)
            if d < bestDistance { bestDistance = d; best = k }
        }
        return best
    }

    /// Moves roughly one viewport up or down, keeping the column.
    func page(from index: Int, viewport: CGFloat, down: Bool) -> Int? {
        guard let r = row(of: index), frames.indices.contains(index) else { return nil }
        let goal = rows[r].y + (down ? viewport : -viewport) * 0.85
        var target = r
        if down {
            while target < rows.count - 1 && rows[target].y < goal { target += 1 }
        } else {
            while target > 0 && rows[target].y > goal { target -= 1 }
        }
        guard target != r else { return nil }
        return vertical(from: index, delta: target - r)
    }

    func index(at p: CGPoint) -> Int? {
        let r = rowRange(minY: p.y, maxY: p.y)
        for ri in r {
            for k in rows[ri].range where frames[k].contains(p) { return k }
        }
        return nil
    }

    /// The first header at or above `y` — the section the viewport is currently showing.
    func sectionIndex(atY y: CGFloat) -> Int? {
        guard !headers.isEmpty else { return nil }
        var lo = 0, hi = headers.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if headers[mid].rect.minY <= y { lo = mid + 1 } else { hi = mid }
        }
        return headers[max(0, lo - 1)].section
    }
}

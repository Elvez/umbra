import SwiftUI
import AppKit

/// Scratch state for gestures in flight. Not observed: it changes on every trackpad event.
struct GestureState {
    var swipe: CGSize = .zero
    var axis = 0                 // 0 undecided, 1 horizontal, 2 vertical
    var pinch: CGFloat = 0
    var wheel: CGFloat = 0
}

extension AppModel {
    /// Trackpad and mouse-wheel input that SwiftUI doesn't surface. Returns true when consumed.
    func handlePointerEvent(_ e: NSEvent) -> Bool {
        guard modal == nil, slideshow == nil, library != nil, editor == nil, vault == nil, !locked else { return false }
        switch e.type {
        case .scrollWheel: return viewerPresented ? viewerScroll(e) : gridScroll(e)
        case .magnify: return viewerPresented ? viewerMagnify(e) : gridMagnify(e)
        case .smartMagnify:
            guard viewerPresented, overPhoto(e) else { return false }
            zoom(to: viewerZoom > 1.01 ? 1 : actualSizeZoom, around: pointer(e), animated: true)
            return true
        default: return false
        }
    }

    /// Pointer position relative to the centre of the photo area, y down.
    private func pointer(_ e: NSEvent) -> CGPoint {
        let h = window?.contentView?.frame.height ?? 0
        let p = e.locationInWindow
        return CGPoint(x: p.x - viewerBounds.width / 2, y: (h - p.y) - viewerBounds.height / 2)
    }

    /// False over the filmstrip and the info panel, which scroll on their own.
    private func overPhoto(_ e: NSEvent) -> Bool {
        let h = window?.contentView?.frame.height ?? 0
        let p = e.locationInWindow
        if p.x > viewerBounds.width { return false }
        if prefs.s.filmstrip, !chromeHidden, p.y < 92 { return false }
        return p.y < h
    }

    // MARK: Viewer

    private func viewerScroll(_ e: NSEvent) -> Bool {
        guard !viewerClosing, overPhoto(e) else { return false }
        let precise = e.hasPreciseScrollingDeltas
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY

        // Mouse wheel (or ⌘ + scroll): zoom at the pointer, the way Picasa did.
        if e.modifierFlags.contains(.command) || (!precise && prefs.s.wheelZooms) {
            guard dy != 0 else { return true }
            let factor = precise ? exp(dy * 0.012) : exp(max(-4, min(4, dy)) * 0.11)
            zoom(to: viewerZoom * factor, around: pointer(e), animated: !precise)
            return true
        }
        if !precise {
            gesture.wheel += dy
            if abs(gesture.wheel) >= 1 {
                viewerStep(gesture.wheel > 0 ? -1 : 1)
                gesture.wheel = 0
            }
            return true
        }

        // Trackpad: pan when zoomed in, otherwise swipe between photos or pull down to close.
        if viewerZoom > 1.01 {
            viewerPan = clampedPan(CGSize(width: viewerPan.width + dx, height: viewerPan.height + dy), zoom: viewerZoom)
            return true
        }
        if e.phase == .began {
            gesture.swipe = .zero
            gesture.axis = 0
        }
        if e.phase == .began || e.phase == .changed {
            gesture.swipe.width += dx
            gesture.swipe.height += dy
            if gesture.axis == 0, abs(gesture.swipe.width) > 5 || abs(gesture.swipe.height) > 5 {
                gesture.axis = abs(gesture.swipe.width) >= abs(gesture.swipe.height) ? 1 : 2
            }
            if gesture.axis == 1 {
                var x = gesture.swipe.width
                // Rubber band at the ends of the list.
                if (x > 0 && viewerIndex == 0) || (x < 0 && viewerIndex == display.count - 1) { x *= 0.3 }
                viewerDrag = x
            } else if gesture.axis == 2 {
                viewerPull = max(0, gesture.swipe.height)
            }
        } else if e.phase == .ended || e.phase == .cancelled {
            let s = gesture.swipe
            let axis = gesture.axis
            gesture.swipe = .zero
            gesture.axis = 0
            if axis == 1 {
                if s.width < -70, viewerIndex < display.count - 1 { viewerStep(1) }
                else if s.width > 70, viewerIndex > 0 { viewerStep(-1) }
                else { withAnimation(Theme.swoosh) { viewerDrag = 0 } }
            } else if axis == 2 {
                if s.height > 90 { closeViewer() } else { withAnimation(Theme.swoosh) { viewerPull = 0 } }
            }
        }
        return true
    }

    private func viewerMagnify(_ e: NSEvent) -> Bool {
        guard !viewerClosing, overPhoto(e) else { return false }
        zoom(to: viewerZoom * (1 + e.magnification), around: pointer(e))
        if e.phase == .ended || e.phase == .cancelled, viewerZoom < 1.04 { zoom(to: 1, animated: true) }
        return true
    }

    // MARK: Grid

    private func gridScroll(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.contains(.command), destination != .albums else { return false }
        gesture.pinch += e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.12)
        stepThumbnailSize()
        return true
    }

    private func gridMagnify(_ e: NSEvent) -> Bool {
        guard destination != .albums else { return false }
        if e.phase == .began { gesture.pinch = 0 }
        gesture.pinch += e.magnification
        stepThumbnailSize()
        return true
    }

    /// Pinching moves thumbnail size in clear steps, each with its own transition.
    private func stepThumbnailSize() {
        if gesture.pinch > 0.2 {
            gesture.pinch = 0
            setRowHeight(prefs.s.rowHeight * 1.25)
            prefs.saveIfNeeded()
        } else if gesture.pinch < -0.2 {
            gesture.pinch = 0
            setRowHeight(prefs.s.rowHeight / 1.25)
            prefs.saveIfNeeded()
        }
    }
}

import SwiftUI
import AppKit

/// Pure-black surfaces, white type in three weights of opacity, one accent.
enum Theme {
    static let bg = Color.black
    static let raised = Color(white: 0.055)
    static let raised2 = Color(white: 0.09)
    static let hairline = Color.white.opacity(0.09)
    static let text = Color.white.opacity(0.94)
    static let text2 = Color.white.opacity(0.6)
    static let text3 = Color.white.opacity(0.36)
    static let placeholder = Color(white: 0.045)

    /// The signature motion: quick to leave, soft to land.
    static let swoosh = Animation.spring(response: 0.46, dampingFraction: 0.84)
    static let quick = Animation.spring(response: 0.3, dampingFraction: 0.86)
    static let bouncy = Animation.spring(response: 0.36, dampingFraction: 0.68)
    static let fade = Animation.easeOut(duration: 0.2)

    static let sidebarWidth: CGFloat = 236
    static let infoWidth: CGFloat = 300
    static let topBarHeight: CGFloat = 56
}

extension AccentChoice {
    var color: Color {
        switch self {
        case .blue: return Color(red: 0.04, green: 0.52, blue: 1.0)
        case .indigo: return Color(red: 0.37, green: 0.36, blue: 0.9)
        case .purple: return Color(red: 0.75, green: 0.35, blue: 0.95)
        case .pink: return Color(red: 1.0, green: 0.22, blue: 0.37)
        case .red: return Color(red: 1.0, green: 0.27, blue: 0.23)
        case .orange: return Color(red: 1.0, green: 0.62, blue: 0.04)
        case .yellow: return Color(red: 1.0, green: 0.84, blue: 0.04)
        case .green: return Color(red: 0.19, green: 0.82, blue: 0.35)
        case .mint: return Color(red: 0.39, green: 0.9, blue: 0.89)
        case .white: return Color(white: 0.96)
        }
    }

    var title: String { rawValue.capitalized }
}

// MARK: - Glass

private struct GlassBackground<S: Shape>: ViewModifier {
    let shape: S
    var interactive: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.07), lineWidth: 0.5).allowsHitTesting(false))
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.1), lineWidth: 0.5).allowsHitTesting(false))
        }
    }
}

extension View {
    /// Liquid Glass on macOS 26+, a thin material before that.
    func glass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(GlassBackground(shape: shape, interactive: interactive))
    }

    /// A solid, nearly black panel for sheets that need to read clearly over photos.
    func panel(radius: CGFloat = 18) -> some View {
        self
            .background(Color(white: 0.06).opacity(0.96), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .glass(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .shadow(color: .black.opacity(0.7), radius: 40, y: 18)
    }

    @ViewBuilder
    func `if`<T: View>(_ condition: Bool, _ transform: (Self) -> T) -> some View {
        if condition { transform(self) } else { self }
    }
}

// MARK: - Small controls

/// Round icon button with a hover wash. The tooltip carries the keyboard shortcut.
struct IconButton: View {
    let symbol: String
    var help: String = ""
    var size: CGFloat = 30
    var active: Bool = false
    var tint: Color? = nil
    let action: () -> Void

    @State private var hover = false
    @State private var pressed = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(tint ?? (active ? Color.white : Theme.text.opacity(hover ? 1 : 0.82)))
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(active ? 0.18 : (hover ? 0.11 : 0))))
                .contentShape(Circle())
                .scaleEffect(pressed ? 0.9 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !pressed { withAnimation(Theme.quick) { pressed = true } } }
            .onEnded { _ in withAnimation(Theme.bouncy) { pressed = false } })
        .help(help)
        .animation(Theme.fade, value: hover)
        .animation(Theme.fade, value: active)
    }
}

/// A keyboard key, drawn as a little cap.
struct KeyCap: View {
    let label: String
    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(Theme.text2)
            .padding(.horizontal, 6)
            .frame(minWidth: 22, minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Color.white.opacity(0.1), lineWidth: 0.5))
    }
}

struct PillButtonStyle: ButtonStyle {
    var prominent = false
    var accent: Color = .white
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(prominent ? (destructive ? Color.white : Color.black) : Theme.text)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .background(Capsule().fill(prominent ? (destructive ? Color(red: 1, green: 0.27, blue: 0.23) : accent) : Color.white.opacity(0.1)))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Theme.quick, value: configuration.isPressed)
    }
}

/// Lets the bare background of the top bar drag the window, and double-click zoom it.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }

    /// The largest rect with `aspect` that fits inside this one, centred.
    func fitting(aspect: CGFloat) -> CGRect {
        guard width > 0, height > 0, aspect > 0 else { return self }
        var w = width, h = width / aspect
        if h > height { h = height; w = height * aspect }
        return CGRect(x: midX - w / 2, y: midY - h / 2, width: w, height: h)
    }

    func lerp(to other: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: minX + (other.minX - minX) * t, y: minY + (other.minY - minY) * t,
               width: width + (other.width - width) * t, height: height + (other.height - height) * t)
    }
}

extension Collection {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}

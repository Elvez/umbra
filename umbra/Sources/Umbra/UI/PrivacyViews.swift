import SwiftUI
import AppKit
import AVKit

// MARK: - Lock screen

/// All there is to see while Umbra is locked. Nothing from the library is drawn behind it.
struct LockScreen: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        let blocked = model.lockBusy || model.lockWaiting
        ZStack {
            Color.black
            WindowDragArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .frame(width: 92, height: 92)
                    .background(Circle().fill(Color.white.opacity(0.07)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
                VStack(spacing: 6) {
                    Text("Umbra is Locked")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text("Enter your password to see your photos.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text2)
                }
                HStack(spacing: 8) {
                    SecureField("Password", text: $model.lockText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($focused)
                        .disabled(blocked)
                        .padding(.horizontal, 16)
                        .frame(width: 250, height: 40)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                        .overlay(Capsule().strokeBorder(focused ? model.accent : Color.white.opacity(0.12), lineWidth: focused ? 1.5 : 0.5))
                    Button { model.submitUnlock() } label: {
                        Group {
                            if model.lockBusy {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.right").font(.system(size: 14, weight: .bold))
                            }
                        }
                        .foregroundStyle(Color.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(model.accent.opacity(model.lockText.isEmpty || blocked ? 0.35 : 1)))
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.lockText.isEmpty || blocked)
                    .help("Unlock   ↩")
                }
                .modifier(Shake(animatableData: CGFloat(model.lockShake)))
                Group {
                    if let until = model.lockRetryAt, until > Date() {
                        TimelineView(.periodic(from: .now, by: 1)) { t in
                            Text("Too many tries. Try again in \(max(1, Int(until.timeIntervalSince(t.date).rounded(.up)))) s.")
                        }
                    } else if let error = model.lockError {
                        Text(error)
                    } else {
                        Text(" ")
                    }
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.38))
                .frame(height: 18)
                if model.prefs.s.touchID, model.touchIDReady {
                    Button { model.unlockWithTouchID() } label: {
                        Label("Use Touch ID", systemImage: "touchid")
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
            .offset(y: -20)
        }
        .onAppear { focused = true }
        .onChange(of: model.lockFocus) { focused = true }
        .onChange(of: blocked) { _, b in if !b { focused = true } }
    }
}

private struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 9 * sin(animatableData * .pi * 4), y: 0))
    }
}

/// Shown over everything while another app is in front, when that setting is on.
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 12) {
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Theme.text3)
                Text("Hidden while Umbra is in the background")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text3)
            }
        }
    }
}

// MARK: - Password sheet

struct PasswordSheetView: View {
    @Environment(AppModel.self) private var model
    private enum Field { case current, new, again }
    @FocusState private var focus: Field?

    var body: some View {
        @Bindable var model = model
        let sheet = model.passwordSheet
        let kind = sheet?.kind ?? .enter
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 13) {
                Image(systemName: kind == .remove ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(model.accent)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(model.accent.opacity(0.16)))
                VStack(alignment: .leading, spacing: 5) {
                    Text(sheet?.title ?? "")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(sheet?.message ?? "")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 8) {
                if kind != .set {
                    field(kind == .change ? "Current password" : "Password", $model.pwCurrent, .current)
                }
                if kind == .set || kind == .change {
                    field("New password", $model.pwNew, .new)
                    field("New password again", $model.pwAgain, .again)
                }
            }
            if let error = model.passwordError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(red: 1, green: 0.4, blue: 0.36))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            HStack(spacing: 10) {
                if model.passwordBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { if !model.passwordBusy { model.dismissModal() } }
                    .buttonStyle(PillButtonStyle())
                Button(sheet?.confirmTitle ?? "OK") { model.submitPassword() }
                    .buttonStyle(PillButtonStyle(prominent: true, accent: model.accent))
                    .disabled(model.passwordBusy)
            }
            .padding(.top, 2)
        }
        .padding(22)
        .frame(width: 430)
        .panel(radius: 20)
        .onAppear { focus = kind == .set ? .new : .current }
        .onChange(of: model.passwordError) { _, e in if e != nil, kind != .set { focus = .current } }
    }

    private func field(_ title: String, _ text: Binding<String>, _ f: Field) -> some View {
        SecureField(title, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .focused($focus, equals: f)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(focus == f ? model.accent : Color.white.opacity(0.1), lineWidth: focus == f ? 1.5 : 0.5))
    }
}

// MARK: - Locked Album

struct VaultView: View {
    let vault: VaultModel
    let topInset: CGFloat
    @Environment(AppModel.self) private var model
    @State private var lastTap: (id: String, time: TimeInterval)?

    private var fullscreen: Bool { model.window?.styleMask.contains(.fullScreen) ?? false }

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 0) {
                topBar
                Rectangle().fill(Theme.hairline).frame(height: 0.5)
                if !vault.loaded {
                    ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if vault.items.isEmpty {
                    empty
                } else {
                    grid
                }
                hints
            }
            if vault.viewing != nil {
                viewer.transition(.opacity)
            }
            if let busy = vault.busy {
                Color.black.opacity(0.5)
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 18)
                .frame(height: 44)
                .panel(radius: 22)
            }
        }
    }

    private var topBar: some View {
        let n = vault.targets.count
        return HStack(spacing: 10) {
            IconButton(symbol: "xmark", help: "Close the Locked Album   Esc", size: 34) { model.closeVault() }
                .glass(Circle())
            Image(systemName: "lock.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(model.accent)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 1) {
                Text("Locked Album")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(vault.loaded ? "\(Fmt.count(vault.items.count, "item")), encrypted with your password" : "Unlocking…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
            }
            Spacer(minLength: 10)
            if n > 0, vault.viewing == nil {
                Text(n == 1 ? "1 selected" : "\(n) selected")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
                    .fixedSize()
            }
            Button("Move Back") { vault.moveBack() }
                .buttonStyle(PillButtonStyle()).fixedSize().disabled(n == 0).help("Unlock and return to the library   U")
            Button("Export…") { vault.export() }
                .buttonStyle(PillButtonStyle()).fixedSize().disabled(n == 0).help("Save an unlocked copy somewhere else   ⌘E")
            Button("Delete") { vault.delete() }
                .buttonStyle(PillButtonStyle()).fixedSize().disabled(n == 0).help("Delete for good   ⌫")
        }
        .padding(.leading, fullscreen ? 14 : 86)
        .padding(.trailing, 12)
        .frame(height: topInset)
        .opacity(vault.viewing == nil ? 1 : 0)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.rectangle.stack")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.text3)
            Text("Nothing is locked away yet")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("Select photos or videos in the library and press ⇧⌘L (or right-click, Move to Locked Album).\nThey are encrypted with your password and leave the library folder.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
            if vault.unreadable > 0 {
                Text("\(Fmt.count(vault.unreadable, "item")) here can’t be opened with this password record.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.38))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var grid: some View {
        GeometryReader { geo in
            let gap: CGFloat = 6, pad: CGFloat = 16
            let cols = max(1, Int((geo.size.width - 2 * pad + gap) / (158 + gap)))
            let cell = floor((geo.size.width - 2 * pad - gap * CGFloat(cols - 1)) / CGFloat(cols))
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(cell), spacing: gap), count: cols), spacing: gap) {
                        ForEach(vault.items) { it in
                            cellView(it, size: cell).id(it.id)
                        }
                    }
                    .padding(pad)
                    if vault.unreadable > 0 {
                        Text("\(Fmt.count(vault.unreadable, "more item")) can’t be opened with this password record.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.text3)
                            .padding(.bottom, 16)
                    }
                }
                .onChange(of: vault.focusID) { _, id in
                    if let id { withAnimation(Theme.quick) { proxy.scrollTo(id) } }
                }
            }
            .onAppear { vault.columns = cols }
            .onChange(of: cols) { _, c in vault.columns = c }
        }
    }

    private func cellView(_ it: LockedItem, size: CGFloat) -> some View {
        let selected = vault.selection.contains(it.id)
        let focused = vault.focusID == it.id
        return ZStack {
            Theme.placeholder
            if let cg = vault.thumb(it) {
                Image(decorative: cg, scale: 1).resizable().interpolation(.medium).scaledToFill()
            } else {
                Image(systemName: it.video ? "film" : "photo").font(.system(size: 22)).foregroundStyle(Theme.text3)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if it.video {
                Label(Fmt.duration(it.duration), systemImage: "play.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).frame(height: 18)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .padding(6)
            }
        }
        .overlay {
            if selected || focused {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(model.accent.opacity(selected ? 1 : 0.55), lineWidth: selected ? 3 : 2)
                    .padding(-3)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            let now = ProcessInfo.processInfo.systemUptime
            let flags = NSEvent.modifierFlags
            if let l = lastTap, l.id == it.id, now - l.time < NSEvent.doubleClickInterval, !flags.contains(.command), !flags.contains(.shift) {
                lastTap = nil
                vault.open(it.id)
            } else {
                lastTap = (it.id, now)
                vault.click(it.id, command: flags.contains(.command), shift: flags.contains(.shift))
            }
        }
    }

    private var viewer: some View {
        let it = vault.item(vault.viewing)
        return ZStack {
            Color.black
            if let p = vault.player {
                PlayerSurface(player: p)
                    .padding(.top, topInset)
                    .padding(.bottom, 44)
            } else if let cg = vault.image {
                Image(decorative: cg, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(.top, topInset + 6)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 50)
            }
            if let error = vault.viewError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.38))
                    .padding(.horizontal, 18).frame(minHeight: 44)
                    .panel(radius: 14)
            }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    IconButton(symbol: "chevron.left", help: "Back to the Locked Album   Esc", size: 34) { vault.closeViewer() }
                        .glass(Circle())
                    Image(systemName: "lock.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(model.accent)
                    Text(it?.name ?? "")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 10)
                    Button("Move Back") { vault.moveBack() }.buttonStyle(PillButtonStyle()).fixedSize().help("Unlock and return to the library   U")
                    Button("Export…") { vault.export() }.buttonStyle(PillButtonStyle()).fixedSize().help("Save an unlocked copy somewhere else   ⌘E")
                    Button("Delete") { vault.delete() }.buttonStyle(PillButtonStyle()).fixedSize().help("Delete for good   ⌫")
                }
                .padding(.leading, fullscreen ? 14 : 86)
                .padding(.trailing, 12)
                .frame(height: topInset)
                Spacer()
                hintRow([("← →", "Previous, next"), ("Esc", "Back"), ("U", "Move back"), ("⌘E", "Export"), ("⌫", "Delete")]
                        + (it?.video == true ? [("Space", "Play, pause"), ("J L", "5 s back, forward")] : []))
            }
        }
    }

    private var hints: some View {
        hintRow([("Arrows", "Move"), ("⇧Arrows", "Select more"), ("↩", "Open"), ("⌘A", "All"), ("U", "Move back to library"),
                 ("⌘E", "Export a copy"), ("⌫", "Delete for good"), ("⌘L", "Lock Umbra"), ("Esc", "Close")])
    }

    private func hintRow(_ items: [(String, String)]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(items, id: \.0) { key, label in
                    HStack(spacing: 6) {
                        KeyCap(label: key)
                        Text(label).font(.system(size: 11.5)).foregroundStyle(Theme.text3).lineLimit(1).fixedSize()
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 38)
        .background(Color(white: 0.035), ignoresSafeAreaEdges: [])
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }
}

/// AVKit's player view, for a video that is being decrypted as it plays.
private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .floating
        v.videoGravity = .resizeAspect
        v.allowsPictureInPicturePlayback = false
        v.player = player
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}

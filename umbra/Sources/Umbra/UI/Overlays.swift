import SwiftUI
import AppKit

/// Everything that floats above the app: drop target, toasts and the modal sheets.
struct OverlayHost: View {
    @Environment(AppModel.self) private var model

    private var toastLift: CGFloat {
        if model.editor != nil || model.vault != nil { return 50 }
        if model.viewerPresented { return model.prefs.s.filmstrip ? 96 : 26 }
        return model.selection.isEmpty || model.destination == .albums ? 22 : 74
    }

    var body: some View {
        ZStack {
            if model.dropTargeted, model.acceptsFiles {
                DropOverlay()
                    .transition(.opacity.combined(with: .scale(scale: 1.02)))
            }
            if let toast = model.toast, model.slideshow == nil {
                ToastView(toast: toast)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, toastLift)
                    .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.92)))
            }
            if let modal = model.modal {
                Color.black.opacity(0.6)
                    .contentShape(Rectangle())
                    .onTapGesture { if !model.passwordBusy { model.dismissModal() } }
                    .transition(.opacity)
                sheet(modal)
                    .transition(.scale(scale: 0.95).combined(with: .opacity).combined(with: .offset(y: -10)))
            }
        }
        .animation(Theme.quick, value: model.dropTargeted)
        .animation(Theme.swoosh, value: toastLift)
    }

    @ViewBuilder
    private func sheet(_ modal: Modal) -> some View {
        switch modal {
        case .palette, .albumPicker:
            PaletteView(picker: modal == .albumPicker)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 110)
        case .prompt:
            PromptView()
        case .confirm:
            ConfirmView()
        case .shortcuts:
            ShortcutsView()
        case .settings:
            SettingsView()
        case .password:
            PasswordSheetView()
        }
    }
}

private struct DropOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let target = model.library == nil ? "Open as Library" : "Add to “\(model.currentAlbum?.name ?? model.library?.name ?? "Library")”"
        ZStack {
            Color.black.opacity(0.72)
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(model.accent, style: StrokeStyle(lineWidth: 2.5, dash: [10, 8]))
                .padding(18)
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(model.accent)
                    .symbolEffect(.bounce, options: .repeating)
                Text(target)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(model.library == nil ? "Drop a folder to use it as your library." : "Photos and videos are copied in. Folders become albums.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.text2)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct ToastView: View {
    @Environment(AppModel.self) private var model
    let toast: Toast

    var body: some View {
        HStack(spacing: 9) {
            if toast.progress {
                ProgressView().controlSize(.small).scaleEffect(0.75).frame(width: 16, height: 16)
            } else {
                Image(systemName: toast.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.accent)
            }
            Text(toast.text)
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            if let title = toast.actionTitle, let action = toast.action {
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 16)
                Button(title) {
                    model.dismissToast()
                    action()
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(model.accent)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .glass(Capsule())
        .shadow(color: .black.opacity(0.6), radius: 16, y: 6)
    }
}

// MARK: - Command palette and album picker

private struct PaletteView: View {
    @Environment(AppModel.self) private var model
    let picker: Bool
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        let entries = model.paletteEntries
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: picker ? "rectangle.stack.badge.plus" : "command")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.text2)
                TextField(picker ? "Move \(Fmt.count(model.pickerTargets.count, "item")) to album…" : "Search commands and albums…", text: $model.paletteQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($focused)
                KeyCap(label: "Esc")
            }
            .padding(.horizontal, 18)
            .frame(height: 56)
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { i, entry in
                            PaletteRow(entry: entry, selected: i == model.paletteIndex)
                                .id(entry.id)
                                .onTapGesture {
                                    model.paletteIndex = i
                                    model.runPaletteSelection()
                                }
                        }
                        if entries.isEmpty {
                            Text("No matches")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.text3)
                                .padding(.vertical, 26)
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 372)
                .onChange(of: model.paletteIndex) { _, i in
                    if let id = entries[safe: i]?.id { proxy.scrollTo(id) }
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            HStack(spacing: 14) {
                hint(["↑", "↓"], "Navigate")
                hint(["↩"], picker ? "Move Here" : "Run")
                Spacer()
                Text(picker ? "Type a new name to create an album" : "\(entries.count) results")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text3)
            }
            .padding(.horizontal, 16)
            .frame(height: 38)
        }
        .frame(width: 600)
        .panel(radius: 18)
        .onAppear { focused = true }
        .onChange(of: model.paletteQuery) { model.paletteIndex = 0 }
    }

    private func hint(_ keys: [String], _ text: String) -> some View {
        HStack(spacing: 5) {
            ForEach(keys, id: \.self) { KeyCap(label: $0) }
            Text(text).font(.system(size: 11)).foregroundStyle(Theme.text3)
        }
    }
}

private struct PaletteRow: View {
    @Environment(AppModel.self) private var model
    let entry: PaletteEntry
    let selected: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if entry.coverID != nil {
                    CoverThumb(itemID: entry.coverID)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    Image(systemName: entry.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(selected ? Color.white : Theme.text2)
                }
            }
            .frame(width: 28, height: 28)
            Text(entry.title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Text(entry.subtitle)
                .font(.system(size: 12))
                .foregroundStyle(selected ? Color.white.opacity(0.7) : Theme.text3)
                .lineLimit(1)
            Spacer(minLength: 8)
            ForEach(entry.keys, id: \.self) { KeyCap(label: $0) }
        }
        .padding(.horizontal, 10)
        .frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(selected ? model.accent.opacity(0.85) : Color.white.opacity(hover ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

// MARK: - Prompt and confirmation

private struct PromptView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        let p = model.prompt
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(p?.title ?? "")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(p?.message ?? "")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField(p?.placeholder ?? "", text: $model.promptText)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($focused)
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(focused ? model.accent : Color.white.opacity(0.1), lineWidth: focused ? 1.5 : 0.5))
            if let error = model.promptError {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(red: 1, green: 0.4, blue: 0.36))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { model.dismissModal() }
                    .buttonStyle(PillButtonStyle())
                Button(p?.confirmTitle ?? "OK") { model.submitPrompt() }
                    .buttonStyle(PillButtonStyle(prominent: true, accent: model.accent))
            }
            .padding(.top, 2)
        }
        .padding(22)
        .frame(width: 400)
        .panel(radius: 20)
        .onAppear { focused = true }
    }
}

private struct ConfirmView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let c = model.confirm
        VStack(spacing: 14) {
            Image(systemName: c?.destructive == true || c?.alternateTitle != nil ? "trash.circle.fill" : "questionmark.circle.fill")
                .font(.system(size: 42, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color(red: 1, green: 0.32, blue: 0.28))
            Text(c?.title ?? "")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
            Text(c?.message ?? "")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                Button {
                    let run = c?.onConfirm
                    model.dismissModal()
                    run?()
                } label: {
                    HStack {
                        Text(c?.confirmTitle ?? "OK")
                        Text("↩").opacity(0.55)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(prominent: true, accent: model.accent, destructive: c?.destructive == true))
                if let alt = c?.alternateTitle {
                    Button {
                        let run = c?.onAlternate
                        model.dismissModal()
                        run?()
                    } label: {
                        HStack {
                            Text(alt).foregroundStyle(Color(red: 1, green: 0.4, blue: 0.36))
                            Text("⌘⌫").opacity(0.45)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PillButtonStyle())
                }
                Button {
                    model.dismissModal()
                } label: {
                    HStack {
                        Text("Cancel")
                        Text("Esc").opacity(0.45)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle())
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 340)
        .panel(radius: 22)
    }
}

// MARK: - Keyboard shortcuts

private struct ShortcutsView: View {
    @Environment(AppModel.self) private var model

    private func entries(_ category: ActionCategory) -> [(String, [String])] {
        var out = Action.extraShortcuts.filter { $0.0 == category }.map { ($0.1, $0.2) }
        out += Action.specs.filter { $0.category == category && !$0.keys.isEmpty }.map { ($0.title, $0.keyLabels) }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Keyboard Shortcuts")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text("Everything is also in the command palette")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text3)
                KeyCap(label: "⌘K")
                IconButton(symbol: "xmark", help: "Close   Esc", size: 28) { model.dismissModal() }
                    .padding(.leading, 6)
            }
            .padding(.horizontal, 24)
            .frame(height: 62)
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 28) {
                    // Whatever is on screen comes first.
                    if model.editor != nil {
                        column([.editor, .browse, .viewer])
                        column([.organise, .privacy])
                        column([.general, .navigate, .playback])
                    } else if model.vault != nil {
                        column([.privacy, .browse, .viewer])
                        column([.organise, .editor])
                        column([.general, .navigate, .playback])
                    } else {
                        column([.browse, .viewer])
                        column([.organise, .editor])
                        column([.general, .navigate, .playback, .privacy])
                    }
                }
                .padding(24)
            }
        }
        .frame(width: 940, height: 640)
        .panel(radius: 22)
    }

    private func column(_ categories: [ActionCategory]) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(categories, id: \.self) { cat in
                VStack(alignment: .leading, spacing: 7) {
                    Text(cat.rawValue.uppercased())
                        .font(.system(size: 10.5, weight: .semibold))
                        .kerning(0.8)
                        .foregroundStyle(model.accent)
                        .padding(.bottom, 2)
                    ForEach(entries(cat), id: \.0) { title, keys in
                        HStack(spacing: 4) {
                            Text(title)
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.text.opacity(0.86))
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            ForEach(keys, id: \.self) { KeyCap(label: $0) }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - Settings

private struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var cacheSize: Int64 = 0

    var body: some View {
        @Bindable var prefs = model.prefs
        VStack(spacing: 0) {
            HStack {
                Text("Settings")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.text)
                Spacer()
                IconButton(symbol: "xmark", help: "Close   Esc", size: 28) { model.dismissModal() }
            }
            .padding(.horizontal, 24)
            .frame(height: 62)
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 24) {
                    group("Privacy") {
                        if model.library == nil {
                            note("Open a library to set a password for it.")
                        } else if model.hasPassword {
                            row("Password") {
                                HStack(spacing: 8) {
                                    Button("Lock Now") { model.lockNow() }.buttonStyle(PillButtonStyle()).help("Lock Umbra   ⌘L")
                                    Button("Change…") { model.changePassword() }.buttonStyle(PillButtonStyle())
                                    Button("Turn Off…") { model.removePassword() }.buttonStyle(PillButtonStyle())
                                }
                            }
                            row("Lock when idle for") {
                                Picker("", selection: $prefs.s.autoLockMinutes) {
                                    ForEach(AutoLock.choices, id: \.minutes) { Text($0.title).tag($0.minutes) }
                                }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 300)
                            }
                            row("Lock when the Mac sleeps or the screen locks") { toggle($prefs.s.lockOnSleep) }
                            if model.touchIDReady {
                                row("Unlock with Touch ID") { toggle($prefs.s.touchID) }
                            }
                            row("Locked Album  ·  \(Fmt.count(model.lockedCount, "item"))") {
                                Button("Open") { model.dismissModal(); model.openVault() }.buttonStyle(PillButtonStyle()).help("Locked Album   ⌘6")
                            }
                        } else {
                            row("Password") {
                                Button("Set a Password…") { model.setPassword() }
                                    .buttonStyle(PillButtonStyle(prominent: true, accent: model.accent))
                            }
                            note("With a password, Umbra asks for it before showing this library, can lock itself when you step away, and gains a Locked Album for photos that should be encrypted.")
                        }
                        row("Hide Umbra while it is in the background") { toggle($prefs.s.coverInBackground) }
                        row("Keep Umbra out of screenshots and screen sharing") { toggle($prefs.s.hideFromCapture) }
                        row("Remove location from photos I export, share, copy or drag out") { toggle($prefs.s.stripLocation) }
                        if model.hasPassword {
                            note("The password belongs to this library folder and locks Umbra, not the folder: the photos in it are ordinary files that Finder can still open. Only the Locked Album is encrypted. Touch ID opens Umbra; the Locked Album always wants the password. There is no password reset.")
                        }
                    }
                    group("Appearance") {
                        row("Accent") {
                            HStack(spacing: 7) {
                                ForEach(AccentChoice.allCases) { c in
                                    Circle().fill(c.color)
                                        .frame(width: 20, height: 20)
                                        .overlay(Circle().strokeBorder(Color.white, lineWidth: prefs.s.accent == c ? 2 : 0).padding(-3))
                                        .contentShape(Circle().inset(by: -4))
                                        .onTapGesture { withAnimation(Theme.quick) { prefs.s.accent = c } }
                                        .help(c.title)
                                }
                            }
                        }
                        row("Layout") {
                            Picker("", selection: $prefs.s.layout) {
                                ForEach(LayoutStyle.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 220)
                        }
                        row("Thumbnail size") { slider($prefs.s.rowHeight, Settings.minRow...Settings.maxRow, step: 4, label: "\(Int(prefs.s.rowHeight)) pt") }
                        row("Spacing") { slider($prefs.s.gap, 0...14, step: 1, label: "\(Int(prefs.s.gap)) pt") }
                        row("Corner radius") { slider($prefs.s.cornerRadius, 0...18, step: 1, label: "\(Int(prefs.s.cornerRadius)) pt") }
                        row("Show file names") { toggle($prefs.s.showFilenames) }
                    }
                    group("Viewer") {
                        row("Filmstrip") { toggle($prefs.s.filmstrip) }
                        row("Ambient glow behind the photo") { toggle($prefs.s.ambientGlow) }
                        row("Play videos automatically") { toggle($prefs.s.autoplayVideo) }
                        row("Mouse wheel zooms (off: goes to next photo)") { toggle($prefs.s.wheelZooms) }
                    }
                    group("Slideshow") {
                        row("Seconds per photo") { slider($prefs.s.slideInterval, 1...20, step: 1, label: "\(Int(prefs.s.slideInterval)) s") }
                        row("Transition") {
                            Picker("", selection: $prefs.s.slideTransition) {
                                ForEach(SlideTransition.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                        }
                        row("Shuffle") { toggle($prefs.s.slideShuffle) }
                        row("Enter full screen") { toggle($prefs.s.slideFullscreen) }
                    }
                    group("Library") {
                        row(model.library.map { ($0.root.path as NSString).abbreviatingWithTildeInPath } ?? "No library open") {
                            HStack(spacing: 8) {
                                if model.library != nil {
                                    Button("Show") { model.perform(.revealLibrary) }.buttonStyle(PillButtonStyle())
                                }
                                Button("Change…") {
                                    model.dismissModal()
                                    model.chooseLibrary()
                                }
                                .buttonStyle(PillButtonStyle())
                            }
                        }
                        row("Thumbnail cache  ·  \(Fmt.bytes(cacheSize))") {
                            Button("Clear") {
                                Thumbs.shared.clearDisk()
                                cacheSize = 0
                                model.showToast("trash", "Thumbnail cache cleared")
                            }
                            .buttonStyle(PillButtonStyle())
                        }
                        note("Albums are ordinary folders inside the library. Favorites, ratings and rotations are kept in a hidden “.umbra” folder there. Your files change only when you ask: saving an edit over the original, or moving a photo to the Locked Album.")
                    }
                }
                .padding(24)
            }
        }
        .frame(width: 600, height: 660)
        .panel(radius: 22)
        .task { cacheSize = await Task.detached { Thumbs.shared.diskUsage }.value }
    }

    private func group<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .kerning(0.8)
                .foregroundStyle(model.accent)
                .padding(.bottom, 4)
            content()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.text3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
    }

    private func row<C: View>(_ title: String, @ViewBuilder control: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.text.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            control()
        }
        .frame(minHeight: 34)
    }

    private func toggle(_ value: Binding<Bool>) -> some View {
        Toggle("", isOn: value).toggleStyle(.switch).labelsHidden().controlSize(.small).tint(model.accent)
    }

    private func slider(_ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double, label: String) -> some View {
        HStack(spacing: 10) {
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
                .frame(width: 180)
                .tint(model.accent)
            Text(label)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.text2)
                .frame(width: 46, alignment: .trailing)
        }
    }
}

import AppKit
import SwiftUI

/// The main window: transparent title bar over a full-size, pure black content view.
final class MainWindow: NSWindow {
    private var forwardTarget: NSView?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Height of the title bar strip that AppKit would otherwise keep for itself.
    var titlebarHeight: CGFloat {
        guard let content = contentView else { return 0 }
        return max(0, content.frame.height - contentLayoutRect.height)
    }

    /// AppKit swallows clicks in the title bar strip. Our top bar lives there, so mouse events in that
    /// strip (other than on the traffic lights) are handed straight to the SwiftUI content.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if let content = contentView, inTitlebarStrip(event), let hit = content.hitTest(event.locationInWindow) {
                forwardTarget = hit
                hit.mouseDown(with: event)
                return
            }
        case .leftMouseDragged:
            if let t = forwardTarget { t.mouseDragged(with: event); return }
        case .leftMouseUp:
            if let t = forwardTarget {
                forwardTarget = nil
                t.mouseUp(with: event)
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    private func inTitlebarStrip(_ event: NSEvent) -> Bool {
        guard !styleMask.contains(.fullScreen), let content = contentView else { return false }
        let p = event.locationInWindow
        guard p.y > content.frame.height - titlebarHeight else { return false }
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let b = standardWindowButton(kind), !b.isHidden, b.alphaValue > 0.01,
               b.convert(b.bounds, to: nil).insetBy(dx: -6, dy: -6).contains(p) { return false }
        }
        return true
    }

    func setTrafficLights(hidden: Bool) {
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = standardWindowButton(kind) else { continue }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                b.animator().alphaValue = hidden ? 0 : 1
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: MainWindow!
    private var model: AppModel!
    private var monitors: [Any] = []
    private let env = ProcessInfo.processInfo.environment

    private var scripted: Bool { env["UMBRA_SCRIPT"] != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let prefs = Prefs(suite: scripted ? (env["UMBRA_SUITE"] ?? "com.funworkspace.umbra.automation") : nil,
                          reset: scripted && env["UMBRA_KEEP"] == nil)
        model = AppModel(prefs: prefs)
        model.automation = scripted
        model.panelsEnabled = !scripted || env["UMBRA_PANELS"] != nil

        let size = NSSize(width: 1360, height: 860)
        window = MainWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Umbra"
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 820, height: 540)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        // An empty unified toolbar gives the taller title bar, so the traffic lights sit level with our top bar.
        let toolbar = NSToolbar(identifier: "main")
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none

        model.window = window
        let host = NSHostingView(rootView: RootView().environment(model))
        host.sizingOptions = []
        window.contentView = host
        window.center()
        if !scripted { window.setFrameAutosaveName("UmbraMainWindow") }

        buildMenu()
        installMonitors()

        LocationScrubber.emptyOutbox()
        // A library with a password comes up locked: nothing of it is loaded until the password is given.
        if let path = env["UMBRA_LIBRARY"] ?? prefs.s.libraryPath, FileOps.isDirectory(URL(fileURLWithPath: path)) {
            model.openLibrary(at: URL(fileURLWithPath: path), atLaunch: true)
        }
        model.startPrivacyWatch()

        if scripted {
            // Test runs stay out of the way: no Dock icon, no focus stealing.
            NSApp.setActivationPolicy(.accessory)
            window.orderBack(nil)
            Automation(model: model, window: window).run(scriptPath: env["UMBRA_SCRIPT"]!)
        } else {
            NSApp.setActivationPolicy(.regular)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if model.locked { model.unlockWithTouchID(auto: true) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        model.prefs.saveIfNeeded()
        model.library?.close()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Folders dropped on the Dock icon open as a library; files are added to the current one.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard model.acceptsFiles else {
            NSSound.beep()
            return
        }
        if let dir = urls.first(where: { FileOps.isDirectory($0) }), model.library == nil {
            model.openLibrary(at: dir)
        } else {
            model.importURLs(urls, intoAlbum: nil)
        }
    }

    // MARK: Input

    private func installMonitors() {
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard let self, e.window === self.window, let key = KeyStroke(event: e) else { return e }
            let editing = self.window.firstResponder is NSTextView
            return self.model.handleKey(key, editingText: editing) ? nil : e
        }) { monitors.append(m) }

        // Any sign of life restarts the auto-lock countdown.
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .mouseMoved, .leftMouseDragged, .scrollWheel], handler: { [weak self] e in
            self?.model.noteActivity()
            return e
        }) { monitors.append(m) }

        if let m = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify], handler: { [weak self] e in
            guard let self, e.window === self.window else { return e }
            return self.model.handlePointerEvent(e) ? nil : e
        }) { monitors.append(m) }
    }

    // MARK: Menu bar

    @objc func runAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = Action(rawValue: raw) else { return }
        model.perform(action)
    }

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Umbra",
            .credits: NSAttributedString(string: "A pure black gallery for your photos,\nwith an editor and a lock.",
                                         attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 11)]),
        ])
    }

    private func item(_ action: Action, title: String? = nil) -> NSMenuItem {
        let spec = action.spec
        let it = NSMenuItem(title: title ?? spec.title, action: #selector(runAction(_:)), keyEquivalent: "")
        it.target = self
        it.representedObject = action.rawValue
        // Show a shortcut in the menu. The key monitor is what actually handles it.
        if let k = spec.keys.first(where: { $0.cmd }) ?? spec.keys.first {
            var mask: NSEvent.ModifierFlags = []
            if k.cmd { mask.insert(.command) }
            if k.shift { mask.insert(.shift) }
            if k.opt { mask.insert(.option) }
            if k.ctrl { mask.insert(.control) }
            switch k.key {
            case .char(let c): it.keyEquivalent = c
            case .ret: it.keyEquivalent = "\r"
            case .delete: it.keyEquivalent = "\u{8}"
            case .space: it.keyEquivalent = " "
            case .tab: it.keyEquivalent = "\t"
            case .escape: it.keyEquivalent = "\u{1b}"
            case .left: it.keyEquivalent = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
            case .right: it.keyEquivalent = String(UnicodeScalar(NSRightArrowFunctionKey)!)
            case .up: it.keyEquivalent = String(UnicodeScalar(NSUpArrowFunctionKey)!)
            case .down: it.keyEquivalent = String(UnicodeScalar(NSDownArrowFunctionKey)!)
            case .f2: it.keyEquivalent = String(UnicodeScalar(NSF2FunctionKey)!)
            default: break
            }
            it.keyEquivalentModifierMask = mask
        }
        return it
    }

    private func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let m = NSMenu(title: title)
        m.autoenablesItems = false
        items.forEach(m.addItem)
        top.submenu = m
        return top
    }

    private func buildMenu() {
        let sep = { NSMenuItem.separator() }
        let main = NSMenu()

        let about = NSMenuItem(title: "About Umbra", action: #selector(showAbout(_:)), keyEquivalent: "")
        about.target = self
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        main.addItem(menu("Umbra", [
            about, sep(),
            item(.settings, title: "Settings…"), sep(),
            item(.lock), item(.lockedAlbum), sep(),
            services, sep(),
            NSMenuItem(title: "Hide Umbra", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            hideOthers,
            NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""), sep(),
            NSMenuItem(title: "Quit Umbra", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ]))

        main.addItem(menu("File", [
            item(.newAlbum), item(.importMedia), sep(),
            item(.export), item(.share), sep(),
            item(.reveal), item(.openExternally), sep(),
            item(.switchLibrary), item(.revealLibrary), item(.rescan), sep(),
            NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
        ]))

        // Standard editing items keep working inside text fields; elsewhere the key monitor takes the same keys.
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        main.addItem(menu("Edit", [
            NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"), redo, sep(),
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"), sep(),
            item(.search), item(.palette),
        ]))

        main.addItem(menu("Image", [
            item(.open), item(.toggleInfo), sep(),
            item(.favorite), item(.rate5), item(.rate4), item(.rate3), item(.rate2), item(.rate1), item(.rate0), sep(),
            item(.edit), item(.rotateCW), item(.rotateCCW), sep(),
            item(.moveToAlbum), item(.lockAway), item(.setCover), item(.setWallpaper), sep(),
            item(.delete), item(.deleteNow),
        ]))

        main.addItem(menu("View", [
            item(.goAll), item(.goFavorites), item(.goVideos), item(.goRecents), item(.goAlbums), sep(),
            item(.back), item(.forward), sep(),
            item(.toggleSidebar), item(.zoomIn), item(.zoomOut), item(.cycleGroup), item(.toggleLayout), sep(),
            item(.toggleZoom), item(.toggleFilmstrip), item(.toggleChrome), sep(),
            item(.slideshow), item(.playPause), sep(),
            item(.toggleFullscreen, title: "Enter or Exit Full Screen"),
        ]))

        let windowMenu = menu("Window", [
            NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
            NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""),
        ])
        main.addItem(windowMenu)
        NSApp.windowsMenu = windowMenu.submenu

        main.addItem(menu("Help", [item(.shortcuts)]))
        NSApp.mainMenu = main
    }
}

// The delegate is held here for the life of the process (NSApplication keeps only a weak reference).
private var appDelegate: AppDelegate?

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    appDelegate = delegate
    app.delegate = delegate
    app.run()
}

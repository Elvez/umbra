import AppKit
import SwiftUI

/// Scripted runs for checking the app end to end: set `UMBRA_SCRIPT` to a text file of commands.
/// Keys go through the same router as a real keyboard, clicks through the same window event path.
///
///     wait 0.5 | snap /path/out.png | key cmd+k | act favorite | nav album:Family | select 3 | open 3
///     click 400 300 | dblclick 400 300 | text hello | scroll 1200 | size 1400 900 | import /path | log | quit
@MainActor
final class Automation {
    let model: AppModel
    let window: MainWindow

    init(model: AppModel, window: MainWindow) {
        self.model = model
        self.window = window
    }

    func run(scriptPath: String) {
        let text = (try? String(contentsOfFile: scriptPath, encoding: .utf8)) ?? "log\nquit"
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        Task { @MainActor in
            // Let the first scan and layout settle.
            for _ in 0..<100 where model.library != nil && model.library?.loaded != true {
                try? await Task.sleep(for: .milliseconds(50))
            }
            model.refreshDisplay()
            try? await Task.sleep(for: .milliseconds(400))
            for line in lines { await execute(line) }
            NSApp.terminate(nil)
        }
    }

    private func execute(_ line: String) async {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let cmd = parts[0]
        let arg = parts.count > 1 ? parts[1] : ""
        let nums = arg.split(separator: " ").compactMap { Double($0) }
        switch cmd {
        case "wait":
            try? await Task.sleep(for: .milliseconds(Int((nums.first ?? 0.3) * 1000)))
        case "snap":
            snapshot(of: window, to: arg)
        case "snapmodal":
            if let w = NSApp.modalWindow { snapshot(of: w, to: arg) } else { print("snapmodal: no modal window") }
        case "key":
            if let k = KeyStroke(arg) {
                let handled = model.handleKey(k, editingText: false)
                if !handled { print("key \(arg): unhandled") }
            } else {
                print("key \(arg): cannot parse")
            }
        case "act":
            if let a = Action(rawValue: arg) { model.perform(a) } else { print("act \(arg): unknown") }
        case "nav":
            model.navigate(to: Destination(storageKey: arg))
        case "select":
            if let it = model.display[safe: Int(nums.first ?? 0)] { model.click(it.id, command: false, shift: false) }
        case "addselect":
            if let it = model.display[safe: Int(nums.first ?? 0)] { model.click(it.id, command: true, shift: false) }
        case "open":
            if let it = model.display[safe: Int(nums.first ?? 0)] {
                model.click(it.id, command: false, shift: false)
                model.openViewer(it.id)
            }
        case "click", "dblclick":
            if nums.count >= 2 { click(x: nums[0], y: nums[1], count: cmd == "dblclick" ? 2 : 1) }
        case "text":
            if model.modal == .prompt { model.promptText = arg }
            else if model.modal != nil { model.paletteQuery = arg; model.paletteIndex = 0 }
            else if let editor = model.editor { editor.selectedText = arg.replacingOccurrences(of: "\\n", with: "\n") }
            else { model.searchText = arg }
            model.refreshDisplay()
        case "edit":
            // Let the preview catch up first, as a person would before pointing at something.
            for _ in 0..<150 where model.editor?.settled == false { try? await Task.sleep(for: .milliseconds(20)) }
            editorCommand(arg)
        case "drag":
            for _ in 0..<150 where model.editor?.settled == false { try? await Task.sleep(for: .milliseconds(20)) }
            if nums.count >= 4 { await drag(from: CGPoint(x: nums[0], y: nums[1]), to: CGPoint(x: nums[2], y: nums[3]), shift: nums.count > 4) }
        case "scroll":
            model.grid.scrollTo?(nums.first ?? 0, false)
        case "size":
            if nums.count >= 2 {
                var f = window.frame
                f.size = NSSize(width: nums[0], height: nums[1])
                window.setFrame(f, display: true)
            }
        case "zoom":
            model.zoom(to: nums.first ?? 1, animated: true)
        case "import":
            model.importURLs([URL(fileURLWithPath: arg)], intoAlbum: nil)
        case "move":
            model.moveItems(model.targetIDs, toAlbum: arg == "-" ? "" : arg)
        case "set":
            apply(setting: arg)
        case "press":
            await press(arg)
        case "type":
            for ch in arg { await press(String(ch), raw: true) }
        case "focus":
            window.makeKey()
        case "panel":
            // `panel cancel` dismisses an open file panel. macOS draws these in a separate service and does not
            // let an app confirm one from code, so choosing a folder in the panel can only be done by hand.
            guard let panel = NSApp.modalWindow as? NSOpenPanel else { print("panel \(arg): no panel is open"); break }
            if arg == "cancel" { panel.cancel(nil) } else { print("panel \(arg): only cancel is supported") }
        case "wheel":
            // A mouse-wheel notch (line units, so not "precise"), handed to the same handler the monitor calls.
            if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(nums.first ?? 1), wheel2: 0, wheel3: 0) {
                // Aim it at a point in the window (default: a little left of centre, over the photo).
                let f = window.frame
                let x = nums.count >= 3 ? nums[1] : f.width * 0.4
                let y = nums.count >= 3 ? nums[2] : f.height * 0.5
                let screenH = NSScreen.screens.first?.frame.height ?? 0
                cg.location = CGPoint(x: f.minX + x, y: screenH - (f.maxY - y))
                cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
                cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
                if let e = NSEvent(cgEvent: cg) {
                    print("wheel handled:", model.handlePointerEvent(e), "inWindow:", e.window === window, "at:", e.locationInWindow)
                }
            }
        case "openlib":
            model.openLibrary(at: URL(fileURLWithPath: arg))
        case "exportto":
            // What Export does once a folder has been chosen (the folder panel itself cannot be driven).
            let dir = URL(fileURLWithPath: arg)
            for it in model.targetItems {
                let r = model.copyOut(it, to: FileOps.uniqueURL(in: dir, name: it.name))
                print("EXPORT \(it.name) done=\(r.done) locationKept=\(r.locationKept)")
            }
        case "outgoing":
            // What Share, Copy and dragging hand to other apps.
            for (it, url) in zip(model.targetItems, model.outgoingURLs(model.targetItems)) {
                print("OUTGOING \(it.name) original=\(url == it.url) location=\(LocationScrubber.hasLocation(url)) path=\(url.path)")
            }
        case "lock":
            await lockCommand(arg)
        case "vault":
            await vaultCommand(arg)
        case "capture":
            // A real screen capture and nothing else, to see what other apps would get of this window.
            try? FileManager.default.removeItem(atPath: arg)
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", arg]
            try? task.run()
            task.waitUntilExit()
            print("CAPTURE status=\(task.terminationStatus) file=\(FileManager.default.fileExists(atPath: arg)) sharing=\(window.sharingType == .none ? "none" : "readOnly")")
        case "log":
            print("LOCK locked=\(model.locked) password=\(model.hasPassword) key=\(model.vaultKey != nil) busy=\(model.lockBusy) error=\(model.lockError ?? "-") "
                  + "waiting=\(model.lockWaiting) covered=\(model.covered) pending=\(model.pendingLibrary != nil) sheet=\(model.passwordSheet?.title ?? "-") "
                  + "sheetError=\(model.passwordError ?? "-") lockedCount=\(model.lockedCount) editor=\(model.editor != nil)")
            if let v = model.vault { print("VAULT", v.debugSummary) }
            if let editor = model.editor { print("EDITOR", editor.debugSummary) }
            print("STATE", model.debugSummary, "responder=\(window.firstResponder is NSTextView ? "text" : "window")",
                  "panel=\(NSApp.modalWindow.map { String(describing: type(of: $0)) } ?? "none")",
                  "keys->\(type(of: keyTarget))", "library=\(model.library?.root.lastPathComponent ?? "-")")
        case "quit":
            model.prefs.saveIfNeeded()
            NSApp.terminate(nil)
        default:
            print("unknown command:", line)
        }
    }

    /// `edit tab crop | adj exposure 0.4 | filter noir 0.8 | aspect square | straighten 5 | rotate | flip h |
    /// crop x y w h | tool arrow | down x y | move x y | up | caption text | sticker 🔥 | save | replace`
    /// Pointer positions are fractions of the canvas, the same units the editor itself works in.
    private func editorCommand(_ arg: String) {
        guard let editor = model.editor else { print("edit \(arg): the editor is not open"); return }
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let rest = parts.count > 1 ? parts[1] : ""
        let words = rest.split(separator: " ").map(String.init)
        let nums = words.compactMap { Double($0) }
        switch parts.first ?? "" {
        case "tab":
            if let t = EditorTab.allCases.first(where: { $0.title.lowercased() == rest }) { editor.setTab(t) } else { print("edit tab \(rest): unknown") }
        case "adj":
            if let k = words.first.flatMap({ AdjustKey(rawValue: $0) }), let v = nums.first { editor.set(k, v); editor.commit() } else { print("edit adj \(rest): unknown") }
        case "auto": editor.toggleAuto()
        case "filter":
            if let f = words.first.flatMap({ FilterPreset(rawValue: $0) }) {
                editor.setFilter(f)
                if let v = nums.first { editor.setFilterAmount(v); editor.commit() }
            } else { print("edit filter \(rest): unknown") }
        case "aspect":
            if let a = AspectChoice(rawValue: rest) { editor.setAspect(a) } else { print("edit aspect \(rest): unknown") }
        case "portrait": editor.togglePortrait()
        case "straighten": editor.setStraighten(nums.first ?? 0); editor.commit()
        case "rotate": editor.rotate(clockwise: rest != "ccw")
        case "flip": editor.flip(horizontal: rest != "v")
        case "crop":
            if nums.count == 4 { editor.mutate { $0.crop = CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3]) } }
        case "tool":
            if let t = EditorTool(rawValue: rest) { editor.tool = t } else { print("edit tool \(rest): unknown") }
        case "color":
            if let i = RGBA.paletteNames.firstIndex(where: { $0.lowercased() == rest }) { editor.setColor(RGBA.palette[i]) }
        case "down": if nums.count >= 2 { editor.pointerDown(CGPoint(x: nums[0], y: nums[1]), slop: 12) }
        case "move": if nums.count >= 2 { editor.pointerDrag(CGPoint(x: nums[0], y: nums[1]), shift: nums.count > 2) }
        case "up": editor.pointerUp()
        case "caption": editor.captionText = rest.replacingOccurrences(of: "\\n", with: "\n"); editor.commit()
        case "sticker": editor.addSticker(rest)
        case "top": editor.memeText(top: true)
        case "bottom": editor.memeText(top: false)
        case "undo": editor.undo()
        case "redo": editor.redo()
        case "dump":
            if let cg = editor.composite() {
                try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: rest))
            } else { print("edit dump: nothing to write") }
        case "save": model.saveEdit(replace: false)
        case "replace": model.saveEdit(replace: true)
        default: print("edit \(arg): unknown")
        }
    }

    private func settle(_ busy: @escaping () -> Bool) async {
        try? await Task.sleep(for: .milliseconds(30))
        for _ in 0..<400 where busy() { try? await Task.sleep(for: .milliseconds(25)) }
        try? await Task.sleep(for: .milliseconds(60))
    }

    /// `lock now | try <password> | touch | idle <seconds> | sleep | cover on|off | sheet <current>|<new>|<again> |
    /// set | change | remove` — the triggers a script cannot produce by itself (idle time, sleep, a fingerprint).
    private func lockCommand(_ arg: String) async {
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let rest = parts.count > 1 ? parts[1] : ""
        switch parts.first ?? "" {
        case "now": model.lockNow()
        case "try":
            model.lockText = rest
            model.submitUnlock()
            await settle { self.model.lockBusy }
        case "touch": model.finishUnlock(key: nil)          // what a matching fingerprint leads to
        case "idle":
            model.lastActivity = Date().addingTimeInterval(-(Double(rest) ?? 0))
            model.idleCheck()
        case "sleep": model.systemWentAway()
        case "cover": withAnimation(nil) { model.covered = rest == "on" }
        case "set": model.setPassword()
        case "change": model.changePassword()
        case "remove": model.removePassword()
        case "sheet":
            let f = rest.components(separatedBy: "|")
            model.pwCurrent = f[safe: 0] ?? ""
            model.pwNew = f[safe: 1] ?? ""
            model.pwAgain = f[safe: 2] ?? ""
            model.submitPassword()
            await settle { self.model.passwordBusy }
        default: print("lock \(arg): unknown")
        }
    }

    /// `vault open | close | add | select <n> [more] | view <n> | back | moveback | delete | export <folder> | wait`
    private func vaultCommand(_ arg: String) async {
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let rest = parts.count > 1 ? parts[1] : ""
        switch parts.first ?? "" {
        case "open": model.openVault()
        case "close": model.closeVault()
        case "add": model.lockAway()
        default:
            guard let v = model.vault else { print("vault \(arg): the Locked Album is not open"); return }
            switch parts.first ?? "" {
            case "select":
                let w = rest.split(separator: " ")
                if let n = w.first.flatMap({ Int($0) }), let it = v.items[safe: n] { v.click(it.id, command: w.count > 1, shift: false) }
            case "view": if let it = v.items[safe: Int(rest) ?? 0] { v.open(it.id) }
            case "back": v.closeViewer()
            case "moveback": v.moveBack()
            case "delete": v.delete()
            case "export": v.export(v.targets, to: URL(fileURLWithPath: rest))
            case "wait": break
            default: print("vault \(arg): unknown")
            }
        }
        await settle { self.model.vault?.busy != nil || self.model.vault?.loaded == false || self.model.toast?.progress == true }
    }

    /// A real mouse drag through the window, in window points from the top-left.
    private func drag(from a: CGPoint, to b: CGPoint, shift: Bool) async {
        let h = window.contentView?.frame.height ?? 0
        // The view under the pointer gets the whole drag, as AppKit would arrange for a real one. The events go to
        // the view directly: a window that is not frontmost treats a mouse-down as "bring me forward" and drops it.
        let target = window.contentView?.hitTest(NSPoint(x: a.x, y: h - a.y))
        if ProcessInfo.processInfo.environment["UMBRA_TRACE"] != nil {
            print("TRACE drag target:", target.map { String(describing: type(of: $0)).prefix(40) } ?? "nil", "active:", NSApp.isActive, "key:", window.isKeyWindow)
        }
        func send(_ type: NSEvent.EventType, _ p: CGPoint) {
            guard let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: h - p.y), modifierFlags: shift ? [.shift] : [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            switch type {
            case .leftMouseDown: target?.mouseDown(with: e)
            case .leftMouseDragged: target?.mouseDragged(with: e)
            default: target?.mouseUp(with: e)
            }
        }
        send(.leftMouseDown, a)
        for i in 1...8 {
            try? await Task.sleep(for: .milliseconds(16))
            let t = CGFloat(i) / 8
            send(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        try? await Task.sleep(for: .milliseconds(16))
        send(.leftMouseUp, b)
        try? await Task.sleep(for: .milliseconds(40))
    }

    private func apply(setting: String) {
        let kv = setting.split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { return }
        switch kv[0] {
        case "group": if let g = GroupMode(rawValue: kv[1]) { model.prefs.s.group = g }
        case "sort": if let s = SortMode(rawValue: kv[1]) { model.prefs.s.sort = s }
        case "layout": if let l = LayoutStyle(rawValue: kv[1]) { model.prefs.s.layout = l }
        case "row": if let r = Double(kv[1]) { model.prefs.s.rowHeight = r }
        case "accent": if let a = AccentChoice(rawValue: kv[1]) { model.prefs.s.accent = a }
        case "info": model.prefs.s.infoVisible = kv[1] == "1"
        case "sidebar": model.prefs.s.sidebarVisible = kv[1] == "1"
        case "transition": if let t = SlideTransition(rawValue: kv[1]) { model.prefs.s.slideTransition = t }
        case "interval": if let d = Double(kv[1]) { model.prefs.s.slideInterval = d }
        case "autolock": if let m = Int(kv[1]) { model.prefs.s.autoLockMinutes = m }
        case "locksleep": model.prefs.s.lockOnSleep = kv[1] == "1"
        case "touchid": model.prefs.s.touchID = kv[1] == "1"
        case "striplocation": model.prefs.s.stripLocation = kv[1] == "1"
        case "hidecapture":
            model.prefs.s.hideFromCapture = kv[1] == "1"
            model.applyCaptureSetting()
        default: print("unknown setting:", kv[0])
        }
        model.refreshDisplay()
    }

    /// Captures just this window. Falls back to an in-process render if screen capture isn't permitted.
    private func snapshot(of window: NSWindow, to path: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", path]
        try? task.run()
        task.waitUntilExit()
        if task.terminationStatus != 0 || !FileManager.default.fileExists(atPath: path),
           let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }

    private static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50, " ": 49, "?": 44, "_": 27, "+": 24,
    ]

    /// Posts a real key event through the application's queue, so it takes the same path as the keyboard:
    /// the key monitor first, then whatever has focus. Like the keyboard, it goes to a file panel when one is up.
    private func press(_ spec: String, raw: Bool = false) async {
        var flags: NSEvent.ModifierFlags = []
        var code: UInt16 = 0
        var chars = ""
        if raw {
            let lower = spec.lowercased()
            guard let c = Automation.keyCodes[lower] else { print("type \(spec): no key code"); return }
            code = c
            chars = spec
            if spec != lower || spec == "?" || spec == "_" || spec == "+" { flags.insert(.shift) }
        } else {
            guard let k = KeyStroke(spec) else { print("press \(spec): cannot parse"); return }
            if k.cmd { flags.insert(.command) }
            if k.shift { flags.insert(.shift) }
            if k.opt { flags.insert(.option) }
            if k.ctrl { flags.insert(.control) }
            switch k.key {
            case .left: (code, chars) = (123, "\u{F702}")
            case .right: (code, chars) = (124, "\u{F703}")
            case .down: (code, chars) = (125, "\u{F701}")
            case .up: (code, chars) = (126, "\u{F700}")
            case .ret: (code, chars) = (36, "\r")
            case .tab: (code, chars) = (48, "\t")
            case .space: (code, chars) = (49, " ")
            case .delete: (code, chars) = (51, "\u{7F}")
            case .escape: (code, chars) = (53, "\u{1B}")
            case .home: (code, chars) = (115, "\u{F729}")
            case .end: (code, chars) = (119, "\u{F72B}")
            case .pageUp: (code, chars) = (116, "\u{F72C}")
            case .pageDown: (code, chars) = (121, "\u{F72D}")
            case .f2: (code, chars) = (120, "\u{F705}")
            case .char(let c):
                guard let kc = Automation.keyCodes[c] else { print("press \(spec): no key code"); return }
                code = kc
                chars = c
                if c == "?" { flags.insert(.shift) }
            }
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: keyTarget.windowNumber, context: nil, characters: chars,
                                        charactersIgnoringModifiers: chars.lowercased(), isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
        try? await Task.sleep(for: .milliseconds(70))
    }

    /// Where the keyboard is pointing: the app window, or a file panel (and any sheet on it) while one is up.
    private var keyTarget: NSWindow {
        var w: NSWindow = NSApp.modalWindow ?? window
        while let sheet = w.attachedSheet { w = sheet }
        if let child = w.childWindows?.last(where: { $0.isVisible && $0.canBecomeKey }) { w = child }
        return w
    }

    /// A synthetic click at window coordinates measured from the top-left.
    private func click(x: Double, y: Double, count: Int) {
        let h = window.contentView?.frame.height ?? 0
        let p = NSPoint(x: x, y: h - y)
        let target = window.contentView?.hitTest(p)
        for n in 1...count {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) {
                    // Straight to the view: a window that is not frontmost swallows the first mouse-down.
                    if NSApp.isActive, window.isKeyWindow { window.sendEvent(e) }
                    else if type == .leftMouseDown { target?.mouseDown(with: e) } else { target?.mouseUp(with: e) }
                }
            }
        }
    }
}

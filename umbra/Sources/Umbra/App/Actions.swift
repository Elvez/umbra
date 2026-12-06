import AppKit

/// A key press, normalised so shortcuts can be compared and displayed.
struct KeyStroke: Hashable {
    enum Key: Hashable {
        case char(String)
        case left, right, up, down, ret, tab, space, delete, escape, home, end, pageUp, pageDown, f2
    }

    var key: Key
    var cmd = false
    var shift = false
    var opt = false
    var ctrl = false

    init(_ key: Key, cmd: Bool = false, shift: Bool = false, opt: Bool = false, ctrl: Bool = false) {
        self.key = key
        self.cmd = cmd
        self.shift = shift
        self.opt = opt
        self.ctrl = ctrl
    }

    init?(event e: NSEvent) {
        let f = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        cmd = f.contains(.command)
        opt = f.contains(.option)
        ctrl = f.contains(.control)
        shift = f.contains(.shift)
        switch e.keyCode {
        case 36, 76: key = .ret
        case 48: key = .tab
        case 49: key = .space
        case 51, 117: key = .delete
        case 53: key = .escape
        case 123: key = .left
        case 124: key = .right
        case 125: key = .down
        case 126: key = .up
        case 115: key = .home
        case 119: key = .end
        case 116: key = .pageUp
        case 121: key = .pageDown
        case 120: key = .f2
        default:
            guard let ch = e.charactersIgnoringModifiers?.lowercased().first else { return nil }
            var c = String(ch)
            if c == "+" { c = "=" }
            if c == "_" { c = "-" }
            key = .char(c)
            if !ch.isLetter { shift = false }     // "?" already says shift was down
        }
    }

    /// Parses "cmd+shift+o", "space", "left", "?"…
    init?(_ spec: String) {
        var parts = spec.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if spec.hasSuffix("+") { parts = Array(parts.dropLast(2)) + ["="] }
        guard let name = parts.last, !name.isEmpty else { return nil }
        for m in parts.dropLast() {
            switch m {
            case "cmd": cmd = true
            case "shift": shift = true
            case "opt": opt = true
            case "ctrl": ctrl = true
            default: return nil
            }
        }
        switch name {
        case "left": key = .left
        case "right": key = .right
        case "up": key = .up
        case "down": key = .down
        case "return": key = .ret
        case "tab": key = .tab
        case "space": key = .space
        case "delete": key = .delete
        case "esc": key = .escape
        case "home": key = .home
        case "end": key = .end
        case "pageup": key = .pageUp
        case "pagedown": key = .pageDown
        case "f2": key = .f2
        default: key = .char(name)
        }
    }

    /// "⌘⇧O" style, for menus, tooltips and the shortcut sheet.
    var display: String {
        var s = ""
        if ctrl { s += "⌃" }
        if opt { s += "⌥" }
        if shift { s += "⇧" }
        if cmd { s += "⌘" }
        switch key {
        case .char(let c): s += c == "=" ? "+" : (c == "-" ? "−" : c.uppercased())
        case .left: s += "←"
        case .right: s += "→"
        case .up: s += "↑"
        case .down: s += "↓"
        case .ret: s += "↩"
        case .tab: s += "⇥"
        case .space: s += "Space"
        case .delete: s += "⌫"
        case .escape: s += "Esc"
        case .home: s += "Home"
        case .end: s += "End"
        case .pageUp: s += "PgUp"
        case .pageDown: s += "PgDn"
        case .f2: s += "F2"
        }
        return s
    }
}

struct ActionContext: OptionSet, Hashable {
    let rawValue: Int
    static let browse = ActionContext(rawValue: 1)
    static let viewer = ActionContext(rawValue: 2)
    static let slideshow = ActionContext(rawValue: 4)
    static let any: ActionContext = [.browse, .viewer]
    static let everywhere: ActionContext = [.browse, .viewer, .slideshow]
}

enum ActionCategory: String, CaseIterable {
    case general = "General"
    case navigate = "Go To"
    case browse = "Browsing"
    case organise = "Organise"
    case viewer = "Viewer"
    case playback = "Video & Slideshow"
    case editor = "Photo Editor"
    case privacy = "Privacy"
}

/// Every command in the app. Keyboard, menus, buttons, the command palette and test scripts all go through this.
enum Action: String, CaseIterable {
    case palette, shortcuts, settings, search, toggleSidebar, toggleInfo, toggleFullscreen
    case importMedia, newAlbum, switchLibrary, rescan, revealLibrary, undo
    case goAll, goFavorites, goVideos, goRecents, goAlbums, back, forward, focusSwitch
    case open, close, selectAll, deselect, zoomIn, zoomOut, cycleGroup, toggleLayout
    case favorite, rate0, rate1, rate2, rate3, rate4, rate5, rotateCW, rotateCCW
    case moveToAlbum, delete, deleteNow, copy, paste, export, reveal, share, setCover, setWallpaper, openExternally, edit
    case renameAlbum, deleteAlbum
    case toggleZoom, toggleFilmstrip, toggleChrome
    case slideshow, playPause, seekBack, seekForward, mute
    case lock, lockedAlbum, lockAway
}

struct ActionSpec {
    let action: Action
    let title: String
    let symbol: String
    let category: ActionCategory
    let keys: [KeyStroke]
    let context: ActionContext

    init(_ action: Action, _ title: String, _ symbol: String, _ category: ActionCategory, _ keys: [String] = [], _ context: ActionContext = .any) {
        self.action = action
        self.title = title
        self.symbol = symbol
        self.category = category
        self.keys = keys.compactMap { KeyStroke($0) }
        self.context = context
    }

    var keyLabels: [String] { keys.map(\.display) }
    var primaryKey: String { keys.first?.display ?? "" }
}

extension Action {
    static let specs: [ActionSpec] = [
        // General
        ActionSpec(.palette, "Command Palette", "command", .general, ["cmd+k"]),
        ActionSpec(.shortcuts, "Keyboard Shortcuts", "keyboard", .general, ["?", "cmd+/"]),
        ActionSpec(.settings, "Settings", "gearshape", .general, ["cmd+,"]),
        ActionSpec(.search, "Search", "magnifyingglass", .general, ["cmd+f", "/"], .browse),
        ActionSpec(.toggleSidebar, "Show or Hide Sidebar", "sidebar.left", .general, ["ctrl+cmd+s", "cmd+\\"], .browse),
        ActionSpec(.toggleInfo, "Show or Hide Info", "info.circle", .general, ["i", "cmd+i"]),
        ActionSpec(.toggleFullscreen, "Full Screen", "arrow.up.left.and.arrow.down.right", .general, ["ctrl+cmd+f"], .everywhere),
        ActionSpec(.importMedia, "Add Photos & Videos…", "plus", .general, ["cmd+shift+i", "cmd+o"], .browse),
        ActionSpec(.newAlbum, "New Album", "rectangle.stack.badge.plus", .general, ["cmd+n"], .browse),
        ActionSpec(.switchLibrary, "Open Another Library…", "folder", .general, ["cmd+shift+o"], .browse),
        ActionSpec(.rescan, "Refresh Library", "arrow.clockwise", .general, ["cmd+r"], .browse),
        ActionSpec(.revealLibrary, "Show Library Folder in Finder", "folder.badge.gearshape", .general, [], .browse),
        ActionSpec(.undo, "Undo", "arrow.uturn.backward", .general, ["cmd+z"]),

        // Go To
        ActionSpec(.goAll, "Library", "photo.on.rectangle.angled", .navigate, ["cmd+1"]),
        ActionSpec(.goFavorites, "Favorites", "heart", .navigate, ["cmd+2"]),
        ActionSpec(.goVideos, "Videos", "play.rectangle", .navigate, ["cmd+3"]),
        ActionSpec(.goRecents, "Recently Added", "clock", .navigate, ["cmd+4"]),
        ActionSpec(.goAlbums, "Albums", "rectangle.stack", .navigate, ["cmd+5"]),
        ActionSpec(.back, "Back", "chevron.left", .navigate, ["cmd+["], .browse),
        ActionSpec(.forward, "Forward", "chevron.right", .navigate, ["cmd+]"], .browse),
        ActionSpec(.focusSwitch, "Jump Between Sidebar and Photos", "arrow.left.arrow.right", .navigate, ["tab"], .browse),

        // Browsing
        ActionSpec(.open, "Open", "arrow.up.left.and.arrow.down.right", .browse, ["return", "space"], .browse),
        ActionSpec(.selectAll, "Select All", "checkmark.circle", .browse, ["cmd+a"], .browse),
        ActionSpec(.deselect, "Deselect, Clear Search, Go Back", "xmark.circle", .browse, ["esc"], .browse),
        ActionSpec(.zoomIn, "Zoom In", "plus.magnifyingglass", .browse, ["=", "cmd+="]),
        ActionSpec(.zoomOut, "Zoom Out", "minus.magnifyingglass", .browse, ["-", "cmd+-"]),
        ActionSpec(.cycleGroup, "Change Grouping", "calendar", .browse, ["g"], .browse),
        ActionSpec(.toggleLayout, "Switch Grid Layout", "square.grid.2x2", .browse, ["l"], .browse),

        // Organise
        ActionSpec(.favorite, "Favorite", "heart", .organise, ["f"]),
        ActionSpec(.rate1, "Rate 1 Star", "star", .organise, ["1"]),
        ActionSpec(.rate2, "Rate 2 Stars", "star", .organise, ["2"]),
        ActionSpec(.rate3, "Rate 3 Stars", "star", .organise, ["3"]),
        ActionSpec(.rate4, "Rate 4 Stars", "star", .organise, ["4"]),
        ActionSpec(.rate5, "Rate 5 Stars", "star", .organise, ["5"]),
        ActionSpec(.rate0, "Clear Rating", "star.slash", .organise, ["0"]),
        ActionSpec(.rotateCW, "Rotate Clockwise", "rotate.right", .organise, ["r"]),
        ActionSpec(.rotateCCW, "Rotate Counterclockwise", "rotate.left", .organise, ["shift+r"]),
        ActionSpec(.moveToAlbum, "Move to Album…", "rectangle.stack.badge.plus", .organise, ["m"]),
        ActionSpec(.delete, "Move to Trash…", "trash", .organise, ["delete"]),
        ActionSpec(.deleteNow, "Move to Trash Immediately", "trash", .organise, ["cmd+delete"]),
        ActionSpec(.copy, "Copy", "doc.on.doc", .organise, ["cmd+c"]),
        ActionSpec(.paste, "Paste Photos", "doc.on.clipboard", .organise, ["cmd+v"], .browse),
        ActionSpec(.export, "Export Originals…", "square.and.arrow.up.on.square", .organise, ["cmd+e"]),
        ActionSpec(.reveal, "Show in Finder", "folder", .organise, ["cmd+shift+r"]),
        ActionSpec(.share, "Share…", "square.and.arrow.up", .organise, ["cmd+shift+s"]),
        ActionSpec(.openExternally, "Open in Default App", "arrow.up.forward.app", .organise, ["cmd+shift+return"]),
        ActionSpec(.setCover, "Use as Album Cover", "photo.badge.checkmark", .organise),
        ActionSpec(.setWallpaper, "Set as Desktop Picture", "desktopcomputer", .organise),
        ActionSpec(.edit, "Edit Photo…", "slider.horizontal.3", .editor, ["e"]),
        ActionSpec(.renameAlbum, "Rename Album", "pencil", .organise, ["f2"], .browse),
        ActionSpec(.deleteAlbum, "Delete Album…", "trash", .organise, [], .browse),

        // Viewer
        ActionSpec(.close, "Close Viewer", "xmark", .viewer, ["esc", "return"], .viewer),
        ActionSpec(.toggleZoom, "Zoom to 100% or Fit", "1.magnifyingglass", .viewer, ["z"], .viewer),
        ActionSpec(.toggleFilmstrip, "Show or Hide Filmstrip", "film", .viewer, ["t"], .viewer),
        ActionSpec(.toggleChrome, "Show or Hide Controls", "eye.slash", .viewer, ["h"], .viewer),

        // Video & slideshow
        ActionSpec(.slideshow, "Play Slideshow", "play.fill", .playback, ["s", "cmd+return"], .everywhere),
        ActionSpec(.playPause, "Play or Pause Video", "playpause", .playback, ["k"], .viewer),
        ActionSpec(.seekBack, "Back 5 Seconds", "gobackward.5", .playback, ["j"], .viewer),
        ActionSpec(.seekForward, "Forward 5 Seconds", "goforward.5", .playback, ["l"], .viewer),
        ActionSpec(.mute, "Mute Video", "speaker.slash", .playback, ["shift+m"], .viewer),

        // Privacy
        ActionSpec(.lock, "Lock Umbra", "lock", .privacy, ["cmd+l"], .everywhere),
        ActionSpec(.lockedAlbum, "Locked Album", "lock.rectangle.stack", .privacy, ["cmd+6"]),
        ActionSpec(.lockAway, "Move to Locked Album…", "lock.doc", .privacy, ["cmd+shift+l"]),
    ]

    static let specByAction: [Action: ActionSpec] = Dictionary(uniqueKeysWithValues: specs.map { ($0.action, $0) })

    var spec: ActionSpec { Action.specByAction[self]! }
    var title: String { spec.title }
    var symbol: String { spec.symbol }

    /// Tooltip text: "Favorite  F".
    var hint: String {
        let k = spec.primaryKey
        return k.isEmpty ? spec.title : "\(spec.title)   \(k)"
    }

    private static let browseMap = bindings(for: .browse)
    private static let viewerMap = bindings(for: .viewer)
    private static let slideshowMap = bindings(for: .slideshow)

    private static func bindings(for ctx: ActionContext) -> [KeyStroke: Action] {
        var map: [KeyStroke: Action] = [:]
        for s in specs where s.context.contains(ctx) {
            for k in s.keys where map[k] == nil { map[k] = s.action }
        }
        return map
    }

    static func lookup(_ key: KeyStroke, in ctx: ActionContext) -> Action? {
        switch ctx {
        case .viewer: return viewerMap[key]
        case .slideshow: return slideshowMap[key]
        default: return browseMap[key]
        }
    }

    /// Keys that are handled in code rather than bound to a single action, listed in the shortcut sheet.
    static let extraShortcuts: [(ActionCategory, String, [String])] = [
        (.browse, "Move Between Photos", ["←", "→", "↑", "↓"]),
        (.browse, "Extend Selection", ["⇧←", "⇧→", "⇧↑", "⇧↓"]),
        (.browse, "Page Up or Down", ["PgUp", "PgDn"]),
        (.browse, "First or Last Photo", ["Home", "End"]),
        (.browse, "Resize Thumbnails", ["Pinch", "⌘Scroll"]),
        (.viewer, "Previous or Next", ["←", "→"]),
        (.viewer, "First or Last", ["Home", "End"]),
        (.viewer, "Zoom at Pointer", ["Scroll", "Pinch"]),
        (.viewer, "Close Photo, or Pause Video", ["Space"]),
        (.viewer, "Pan a Zoomed Photo", ["Drag", "Scroll"]),
        (.viewer, "Swipe Down to Close", ["Trackpad"]),
        (.playback, "Play or Pause", ["Space"]),
        (.playback, "Slideshow: Faster or Slower", ["↑", "↓"]),
        (.editor, "Adjust, Filters, Crop, Markup, Meme", ["1", "2", "3", "4", "5"]),
        (.editor, "Save as a New Photo", ["⌘S"]),
        (.editor, "Replace the Original", ["⇧⌘S"]),
        (.editor, "Undo or Redo an Edit", ["⌘Z", "⇧⌘Z"]),
        (.editor, "Compare with the Original", ["\\"]),
        (.editor, "Reset All Edits", ["⌘⌫"]),
        (.editor, "Deselect, then Close the Editor", ["Esc"]),
        (.editor, "Keys for Each Tool", ["Shown Under the Photo"]),
        (.privacy, "Locked Album: Move Back", ["U"]),
        (.privacy, "Locked Album: Export a Copy", ["⌘E"]),
        (.privacy, "Locked Album: Delete for Good", ["⌫"]),
        (.privacy, "Password and Auto-Lock Settings", ["⌘,"]),
    ]
}

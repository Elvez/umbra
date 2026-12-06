import SwiftUI
import AppKit
import CryptoKit
import LocalAuthentication
import ImageIO

/// A sheet that asks for a password: to set one, change it, take it off, or open something.
struct PasswordSheet {
    enum Kind { case set, change, remove, enter }
    var kind: Kind
    var title: String
    var message: String
    var confirmTitle: String
    /// Gets what was typed. Returns the problem to show, or nil when everything went through.
    var run: @MainActor (_ current: String, _ new: String) async -> String?
}

enum AutoLock {
    static let choices: [(minutes: Int, title: String)] = [(0, "Never"), (1, "1 min"), (5, "5 min"), (15, "15 min"), (60, "1 hour")]
}

// MARK: - Locking Umbra

extension AppModel {
    /// The folder whose password applies right now: the open library, or the one waiting behind the lock screen.
    var lockRoot: URL? { library?.root ?? pendingLibrary }

    private func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        await Task.detached(priority: .userInitiated) { Result { try work() } }.value
    }

    private func message(_ error: Error) -> String {
        (error as? VaultError)?.errorDescription ?? error.localizedDescription
    }

    /// A library with a password was asked for. At launch the whole window locks; later, a sheet asks.
    func askPassword(toOpen url: URL, atLaunch: Bool) {
        if atLaunch {
            pendingLibrary = url
            hasPassword = true
            lockText = ""
            lockError = nil
            locked = true
            return
        }
        passwordSheet = PasswordSheet(kind: .enter, title: "“\(url.lastPathComponent)” Has a Password",
                                      message: "Type the password for this library to open it.", confirmTitle: "Open") { [weak self] current, _ in
            guard let self else { return nil }
            switch await self.offMain({ try LibraryLock.open(url, password: current) }) {
            case .success(let key):
                self.vaultKey = key
                self.openLibrary(at: url, unlocked: true)
                return nil
            case .failure(let e):
                return self.message(e)
            }
        }
        present(.password)
    }

    func submitPassword() {
        guard let sheet = passwordSheet, !passwordBusy else { return }
        func fail(_ text: String) { withAnimation(Theme.quick) { passwordError = text } }
        if sheet.kind != .set, pwCurrent.isEmpty { fail("Type the password."); return }
        if sheet.kind == .set || sheet.kind == .change {
            if pwNew.count < 4 { fail("Use at least 4 characters."); return }
            if pwNew != pwAgain { fail("The two new passwords don’t match."); return }
        }
        passwordBusy = true
        passwordError = nil
        let current = pwCurrent, new = pwNew
        Task {
            let problem = await sheet.run(current, new)
            passwordBusy = false
            if let problem {
                if sheet.kind != .set { pwCurrent = "" }
                fail(problem)
            } else if modal == .password {
                dismissModal()
            }
        }
    }

    func setPassword() {
        guard let root = library?.root, !hasPassword else { return }
        passwordSheet = PasswordSheet(kind: .set, title: "Set a Password",
                                      message: "Umbra will ask for it when it opens this library and after it locks. Keep it somewhere safe: there is no reset, and a forgotten password means the Locked Album can never be opened.",
                                      confirmTitle: "Set Password") { [weak self] _, new in
            guard let self else { return nil }
            switch await self.offMain({ try LibraryLock.create(root, password: new) }) {
            case .success(let key):
                self.vaultKey = key
                self.hasPassword = true
                self.lastActivity = Date()
                self.showToast("lock.fill", "Password set")
                return nil
            case .failure(let e):
                return self.message(e)
            }
        }
        present(.password)
    }

    func changePassword() {
        guard let root = library?.root, hasPassword else { return }
        passwordSheet = PasswordSheet(kind: .change, title: "Change Password",
                                      message: "The Locked Album stays as it is and opens with the new password from now on.",
                                      confirmTitle: "Change Password") { [weak self] current, new in
            guard let self else { return nil }
            let result = await self.offMain { () throws -> SymmetricKey in
                let key = try LibraryLock.open(root, password: current)
                try LibraryLock.rewrap(root, key: key, password: new)
                // Prove the new password works before saying so.
                _ = try LibraryLock.open(root, password: new)
                return key
            }
            switch result {
            case .success(let key):
                self.vaultKey = key
                self.showToast("lock.rotation", "Password changed")
                return nil
            case .failure(let e):
                return self.message(e)
            }
        }
        present(.password)
    }

    func removePassword() {
        guard let root = library?.root, hasPassword else { return }
        if Vault.count(root: root) > 0 {
            ask(Confirm(title: "The Locked Album Isn’t Empty", message: "The password is what opens it. Move everything back to the library (or delete it) first, then turn the password off.",
                        confirmTitle: "Open Locked Album", destructive: false, onConfirm: { [weak self] in self?.openVault() }))
            return
        }
        passwordSheet = PasswordSheet(kind: .remove, title: "Turn Off Password",
                                      message: "Umbra will open this library without asking.", confirmTitle: "Turn Off") { [weak self] current, _ in
            guard let self else { return nil }
            let result = await self.offMain { () throws -> Bool in
                _ = try LibraryLock.open(root, password: current)
                try LibraryLock.remove(root)
                return true
            }
            switch result {
            case .success:
                self.vaultKey = nil
                self.hasPassword = false
                self.lockedCount = 0
                self.showToast("lock.open", "Password turned off")
                return nil
            case .failure(let e):
                return self.message(e)
            }
        }
        present(.password)
    }

    /// Hides everything at once. Nothing of the library is drawn until the password (or Touch ID) is given.
    func lockNow() {
        guard !locked, lockRoot != nil else { return }
        guard hasPassword else {
            // Nothing to lock with yet: offer to set a password.
            if library != nil, editor == nil, modal == nil { setPassword() }
            return
        }
        savedScroll = grid.scrollY
        if slideshow != nil {
            stopSlideshow()
            slideshow = nil
        }
        video?.pause()
        if viewerPresented {
            if let id = viewerItem?.id {
                selection = [id]
                focusID = id
                anchorID = id
            }
            viewerDidClose()
        }
        dismissModal()
        dismissToast()
        closeVault()
        vaultKey = nil
        dropTargeted = false
        (NSApp.modalWindow as? NSSavePanel)?.cancel(nil)
        window?.makeFirstResponder(nil)
        Thumbs.shared.clearMemory()
        lockText = ""
        lockError = nil
        touchIDAutoTried = false
        locked = true
    }

    var lockWaiting: Bool { (lockRetryAt ?? .distantPast) > Date() }

    func submitUnlock() {
        guard locked, !lockBusy, !lockWaiting, let root = lockRoot else { return }
        let typed = lockText
        guard !typed.isEmpty else { return }
        lockBusy = true
        lockError = nil
        Task {
            let result = await offMain { try LibraryLock.open(root, password: typed) }
            lockBusy = false
            switch result {
            case .success(let key):
                finishUnlock(key: key)
            case .failure(let e):
                if !LibraryLock.exists(root) {
                    // The password record was removed from the folder while Umbra was locked: there is nothing left to check against.
                    hasPassword = false
                    finishUnlock(key: nil)
                    return
                }
                lockText = ""
                lockAttempts += 1
                lockError = message(e)
                withAnimation(.linear(duration: 0.4)) { lockShake += 1 }
                if lockAttempts >= 3 {
                    // Each further miss doubles the wait: 2, 4, 8 … up to a minute.
                    let wait = min(60, pow(2, Double(lockAttempts - 2)))
                    let until = Date().addingTimeInterval(wait)
                    lockRetryAt = until
                    Task {
                        try? await Task.sleep(for: .seconds(wait))
                        if lockRetryAt == until { lockRetryAt = nil }
                    }
                }
            }
        }
    }

    /// `key` is nil after Touch ID: Umbra opens, but the Locked Album still wants the password.
    func finishUnlock(key: SymmetricKey?) {
        guard locked else { return }
        vaultKey = key
        lockAttempts = 0
        lockRetryAt = nil
        lockError = nil
        lockText = ""
        lastActivity = Date()
        if let url = pendingLibrary {
            pendingLibrary = nil
            openLibrary(at: url, unlocked: true)
        }
        withAnimation(Theme.swoosh) { locked = false }
        if let y = savedScroll {
            savedScroll = nil
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                grid.scrollTo?(y, false)
            }
        }
    }

    var touchIDReady: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    /// `auto` is the prompt Umbra offers by itself when it comes to the front while locked. It is offered once
    /// per lock, so cancelling it leaves the password field alone instead of asking again and again.
    func unlockWithTouchID(auto: Bool = false) {
        guard locked, prefs.s.touchID, !automation, !touchIDBusy else { return }
        if auto {
            guard !touchIDAutoTried else { return }
            touchIDAutoTried = true
        }
        let ctx = LAContext()
        ctx.localizedCancelTitle = "Use Password"
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return }
        touchIDBusy = true
        ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "unlock Umbra") { [weak self] ok, _ in
            Task { @MainActor in
                self?.touchIDBusy = false
                if ok { self?.finishUnlock(key: nil) } else { self?.lockFocus += 1 }
            }
        }
    }

    func handleLockKey(_ k: KeyStroke, editingText: Bool) -> Bool {
        switch k.key {
        case .ret:
            submitUnlock()
            return true
        case .escape:
            lockText = ""
            lockError = nil
            return true
        default:
            // ⌘Q, ⌘H, ⌘M and ⌘V still reach the system; every Umbra command is switched off while locked.
            if k.cmd { return false }
            if !editingText {
                lockFocus += 1
                return true
            }
            return false
        }
    }

    // MARK: Watching for reasons to lock

    func noteActivity() { lastActivity = Date() }

    func startPrivacyWatch() {
        let timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.idleCheck() }
        }
        privacyWatch.append(timer)
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            privacyWatch.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.systemWentAway() }
            })
        }
        let dn = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"] {
            privacyWatch.append(dn.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.systemWentAway() }
            })
        }
        let nc = NotificationCenter.default
        privacyWatch.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.appActiveChanged(false) }
        })
        privacyWatch.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.appActiveChanged(true) }
        })
        applyCaptureSetting()
    }

    func idleCheck(now: Date = Date()) {
        let minutes = prefs.s.autoLockMinutes
        guard minutes > 0, hasPassword, !locked else { return }
        // Watching a slideshow or a video is not being away.
        if slideshow.map({ !$0.paused }) == true || video?.playing == true {
            lastActivity = now
            return
        }
        if now.timeIntervalSince(lastActivity) >= Double(minutes) * 60 { lockNow() }
    }

    /// The Mac went to sleep, the screen locked or the screen saver started.
    func systemWentAway() {
        if prefs.s.lockOnSleep, hasPassword { lockNow() }
    }

    func appActiveChanged(_ active: Bool) {
        if active {
            lastActivity = Date()
            if covered { withAnimation(Theme.fade) { covered = false } }
            if locked { unlockWithTouchID(auto: true) }
        } else if prefs.s.coverInBackground, !automation {
            covered = true
        }
    }

    /// Asks macOS to leave the window out of screenshots, recordings and screen sharing.
    func applyCaptureSetting() {
        window?.sharingType = prefs.s.hideFromCapture ? .none : .readOnly
    }

    // MARK: Things leaving Umbra

    /// Copies a file out of the library. With "Remove location" on, photos go out without their GPS data.
    /// `locationKept` is true when a photo's location could not be taken out (RAW files).
    func copyOut(_ item: MediaItem, to dst: URL) -> (done: Bool, locationKept: Bool) {
        if prefs.s.stripLocation, !item.kind.isVideo, LocationScrubber.hasLocation(item.url) {
            if LocationScrubber.copyWithoutLocation(item.url, to: dst) { return (true, false) }
            return ((try? FileManager.default.copyItem(at: item.url, to: dst)) != nil, true)
        }
        return ((try? FileManager.default.copyItem(at: item.url, to: dst)) != nil, false)
    }

    /// What to hand to other apps (share, copy, drag): the files themselves, or location-free copies.
    func outgoingURLs(_ items: [MediaItem]) -> [URL] {
        guard prefs.s.stripLocation, items.contains(where: { !$0.kind.isVideo && LocationScrubber.hasLocation($0.url) }) else {
            return items.map(\.url)
        }
        let base = LocationScrubber.outbox
        let dir = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return items.map { it in
            guard !it.kind.isVideo, LocationScrubber.hasLocation(it.url) else { return it.url }
            let dst = FileOps.uniqueURL(in: dir, name: it.name)
            return LocationScrubber.copyWithoutLocation(it.url, to: dst) ? dst : it.url
        }
    }
}

/// Takes the GPS data out of a copy of a photo. The picture itself is not recompressed where the format allows.
enum LocationScrubber {
    /// Where location-free copies wait while another app picks them up. Emptied each time Umbra starts.
    static var outbox: URL { FileManager.default.temporaryDirectory.appendingPathComponent("com.funworkspace.umbra.outbox", isDirectory: true) }

    static func emptyOutbox() { try? FileManager.default.removeItem(at: outbox) }

    static func hasLocation(_ url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return false }
        return props[kCGImagePropertyGPSDictionary] != nil
    }

    static func copyWithoutLocation(_ url: URL, to dst: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(src) else { return false }
        let count = CGImageSourceGetCount(src)
        guard count >= 1 else { return false }
        let before = facts(url)
        // First choice: rewrite only the metadata, leaving the compressed picture exactly as it is. The GPS tags are
        // taken out one by one; everything else (orientation, date, camera) is handed back unchanged.
        if count == 1, let dest = CGImageDestinationCreateWithURL(dst as CFURL, type, 1, nil) {
            let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil).flatMap { CGImageMetadataCreateMutableCopy($0) } ?? CGImageMetadataCreateMutable()
            var paths: [String] = []
            CGImageMetadataEnumerateTagsUsingBlock(meta, nil, [kCGImageMetadataEnumerateRecursively: true] as CFDictionary) { path, _ in
                if (path as String).lowercased().contains("gps") { paths.append(path as String) }
                return true
            }
            for p in paths { CGImageMetadataRemoveTagWithPath(meta, nil, p as CFString) }
            var error: Unmanaged<CFError>?
            let options = [kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: false] as CFDictionary
            let ok = CGImageDestinationCopyImageSource(dest, src, options, &error)
            error?.release()
            if ok, clean(dst, like: before) { return true }
        }
        try? FileManager.default.removeItem(at: dst)
        // Otherwise write the picture again at high quality without the location.
        if let dest = CGImageDestinationCreateWithURL(dst as CFURL, type, count, nil) {
            let options = [kCGImagePropertyGPSDictionary: kCFNull as Any, kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary
            for i in 0..<count { CGImageDestinationAddImageFromSource(dest, src, i, options) }
            if CGImageDestinationFinalize(dest), clean(dst, like: before) { return true }
        }
        try? FileManager.default.removeItem(at: dst)
        return false
    }

    /// The things a location-free copy must still agree on with its original.
    private static func facts(_ url: URL) -> [String] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return [] }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any]
        return ["\(p[kCGImagePropertyPixelWidth] ?? 0)", "\(p[kCGImagePropertyPixelHeight] ?? 0)", "\(p[kCGImagePropertyOrientation] ?? 1)",
                "\(exif?[kCGImagePropertyExifDateTimeOriginal] ?? "")"]
    }

    /// True when the copy has no location and kept its size, orientation and capture date.
    private static func clean(_ copy: URL, like original: [String]) -> Bool {
        !hasLocation(copy) && !original.isEmpty && facts(copy) == original
    }
}

import Foundation
import CryptoKit
import CommonCrypto

enum VaultError: LocalizedError {
    case wrongPassword
    case damaged(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .wrongPassword: return "That password isn’t right."
        case .damaged(let what): return what
        case .failed(let what): return what
        }
    }
}

/// The small pieces of cryptography everything else is built from.
enum Crypto {
    /// PBKDF2 rounds for a new password. Each wrong guess costs an attacker this much work.
    static let iterations = 600_000

    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            var g = SystemRandomNumberGenerator()
            for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max, using: &g) }
        }
        return Data(bytes)
    }

    /// PBKDF2-HMAC-SHA256. Slow on purpose: call it away from the main thread.
    static func passwordKey(_ password: String, salt: Data, iterations: Int) -> SymmetricKey? {
        // The same text must always give the same bytes, however the keyboard composed it.
        let pw = Array(password.precomposedStringWithCanonicalMapping.utf8).map { Int8(bitPattern: $0) }
        let saltBytes = [UInt8](salt)
        var out = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw, pw.count, saltBytes, saltBytes.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(max(1, iterations)), &out, out.count)
        return status == kCCSuccess ? SymmetricKey(data: out) : nil
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// What is written to `<library>/.umbra-locked/key.json`. The password itself is never stored: it unwraps
/// a random master key, and the wrapping fails (AES-GCM) when the password is wrong.
struct KeyRecord: Codable {
    var version = 1
    var kdf = "pbkdf2-hmac-sha256"
    var iterations: Int
    var salt: Data
    var wrappedKey: Data
}

/// The password that belongs to one library folder.
enum LibraryLock {
    static let folderName = ".umbra-locked"
    private static let context = Data("umbra-master-key-1".utf8)

    static func folder(_ root: URL) -> URL { root.appendingPathComponent(folderName, isDirectory: true) }
    static func keyFile(_ root: URL) -> URL { folder(root).appendingPathComponent("key.json") }
    static func exists(_ root: URL) -> Bool { FileManager.default.fileExists(atPath: keyFile(root).path) }

    private static func wrap(_ master: SymmetricKey, password: String) throws -> KeyRecord {
        let salt = Crypto.random(16)
        guard let kek = Crypto.passwordKey(password, salt: salt, iterations: Crypto.iterations) else {
            throw VaultError.failed("The password couldn’t be prepared.")
        }
        let raw = master.withUnsafeBytes { Data($0) }
        guard let sealed = try AES.GCM.seal(raw, using: kek, authenticating: context).combined else {
            throw VaultError.failed("The password couldn’t be saved.")
        }
        return KeyRecord(iterations: Crypto.iterations, salt: salt, wrappedKey: sealed)
    }

    private static func write(_ record: KeyRecord, root: URL) throws {
        let dir = folder(root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let note = dir.appendingPathComponent("READ ME.txt")
        if !FileManager.default.fileExists(atPath: note.path) {
            let text = """
            This folder belongs to Umbra.

            It holds the password record for this library (key.json) and the photos and videos in the
            Locked Album, encrypted.

            Deleting this folder removes the password from the library and PERMANENTLY deletes everything
            in the Locked Album. There is no way to open those photos without key.json and the password.
            """
            try? text.write(to: note, atomically: true, encoding: .utf8)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(record).write(to: keyFile(root), options: .atomic)
        // Read it back: a record that cannot be read later would lock the owner out.
        guard let back = try? JSONDecoder().decode(KeyRecord.self, from: Data(contentsOf: keyFile(root))),
              back.wrappedKey == record.wrappedKey, back.salt == record.salt else {
            throw VaultError.failed("The password couldn’t be saved to this folder.")
        }
    }

    /// Puts a password on a library that has none. Returns the new master key.
    static func create(_ root: URL, password: String) throws -> SymmetricKey {
        guard !exists(root) else { throw VaultError.failed("This library already has a password.") }
        let master = SymmetricKey(size: .bits256)
        try write(try wrap(master, password: password), root: root)
        return master
    }

    /// Checks a password. Returns the master key, or throws `wrongPassword`.
    static func open(_ root: URL, password: String) throws -> SymmetricKey {
        guard let data = try? Data(contentsOf: keyFile(root)) else {
            throw VaultError.damaged("The password record for this library is missing.")
        }
        guard let record = try? JSONDecoder().decode(KeyRecord.self, from: data) else {
            throw VaultError.damaged("The password record for this library can’t be read.")
        }
        guard let kek = Crypto.passwordKey(password, salt: record.salt, iterations: record.iterations),
              let box = try? AES.GCM.SealedBox(combined: record.wrappedKey),
              let raw = try? AES.GCM.open(box, using: kek, authenticating: context), raw.count == 32 else {
            throw VaultError.wrongPassword
        }
        return SymmetricKey(data: raw)
    }

    /// Changes the password. The master key stays the same, so nothing in the Locked Album is rewritten.
    static func rewrap(_ root: URL, key: SymmetricKey, password: String) throws {
        try write(try wrap(key, password: password), root: root)
    }

    /// Takes the password off. Only allowed while the Locked Album is empty.
    static func remove(_ root: URL) throws {
        guard Vault.count(root: root) == 0 else {
            throw VaultError.failed("Move everything out of the Locked Album first.")
        }
        try FileManager.default.removeItem(at: folder(root))
    }
}

/// Encrypted files. A big file is cut into pieces that are sealed one by one (AES-256-GCM), so a video can be
/// played from the middle without decrypting all of it and nothing is ever written to disk unencrypted.
///
/// Layout: 40-byte header, then for each piece its ciphertext followed by a 16-byte tag.
/// Header: "UMBRA1\0\0" · piece size (UInt32 LE) · plain length (UInt64 LE) · 16 random bytes · 4 spare bytes.
/// Each file has its own key (HKDF of the master key and the random bytes); the piece number is the nonce and
/// the header is authenticated with every piece, so pieces cannot be swapped, dropped or cut short unnoticed.
enum Sealed {
    static let pieceSize = 1 << 20
    static let headerSize = 40
    static let tagSize = 16
    private static let magic = Data("UMBRA1\0\0".utf8)
    private static let smallMagic = Data("UMBRM1\0\0".utf8)

    struct Header {
        let length: UInt64
        let piece: Int
        let salt: Data
        let bytes: Data

        init(length: UInt64) {
            self.length = length
            piece = Sealed.pieceSize
            salt = Crypto.random(16)
            var b = Sealed.magic
            withUnsafeBytes(of: UInt32(piece).littleEndian) { b.append(contentsOf: $0) }
            withUnsafeBytes(of: length.littleEndian) { b.append(contentsOf: $0) }
            b.append(salt)
            b.append(contentsOf: [0, 0, 0, 0])
            bytes = b
        }

        init(parsing data: Data) throws {
            let d = Data(data)
            guard d.count == Sealed.headerSize, d.prefix(8) == Sealed.magic else {
                throw VaultError.damaged("This isn’t an Umbra locked file.")
            }
            let p = d.subdata(in: 8..<12).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            let l = d.subdata(in: 12..<20).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
            piece = Int(UInt32(littleEndian: p))
            length = UInt64(littleEndian: l)
            guard piece >= 4096, piece <= 64 << 20 else { throw VaultError.damaged("The locked file has a damaged header.") }
            salt = d.subdata(in: 20..<36)
            bytes = d
        }

        var pieceCount: Int { max(1, Int((length + UInt64(piece) - 1) / UInt64(piece))) }
        var sealedSize: UInt64 { UInt64(Sealed.headerSize) + length + UInt64(pieceCount * Sealed.tagSize) }

        func plainSize(ofPiece i: Int) -> Int {
            let start = UInt64(i) * UInt64(piece)
            return start >= length ? 0 : Int(min(UInt64(piece), length - start))
        }
    }

    static func derived(_ master: SymmetricKey, salt: Data, purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: master, salt: salt, info: Data(purpose.utf8), outputByteCount: 32)
    }

    private static func nonce(_ index: Int) throws -> AES.GCM.Nonce {
        var b = [UInt8](repeating: 0, count: 12)
        let v = UInt64(index)
        for i in 0..<8 { b[11 - i] = UInt8((v >> (8 * UInt64(i))) & 0xff) }
        return try AES.GCM.Nonce(data: b)
    }

    /// Reads exactly `count` bytes unless the file ends first.
    private static func readFull(_ h: FileHandle, _ count: Int) throws -> Data {
        var out = Data()
        while out.count < count {
            guard let more = try h.read(upToCount: count - out.count), !more.isEmpty else { break }
            out.append(more)
        }
        return out
    }

    /// Encrypts `src` into `dst`. Returns the SHA-256 and length of what was read, for checking afterwards.
    static func seal(file src: URL, to dst: URL, master: SymmetricKey) throws -> (sha256: String, length: Int64) {
        let size = (try FileManager.default.attributesOfItem(atPath: src.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let header = Header(length: size)
        let key = derived(master, salt: header.salt, purpose: "umbra-data")
        let input = try FileHandle(forReadingFrom: src)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: dst.path, contents: nil) else {
            throw VaultError.failed("Couldn’t write to the Locked Album.")
        }
        let out = try FileHandle(forWritingTo: dst)
        defer { try? out.close() }
        try out.write(contentsOf: header.bytes)
        var hasher = SHA256()
        for i in 0..<header.pieceCount {
            let want = header.plainSize(ofPiece: i)
            let plain = try readFull(input, want)
            guard plain.count == want else { throw VaultError.failed("The file changed while it was being locked.") }
            hasher.update(data: plain)
            let box = try AES.GCM.seal(plain, using: key, nonce: nonce(i), authenticating: header.bytes)
            try out.write(contentsOf: box.ciphertext)
            try out.write(contentsOf: box.tag)
        }
        guard try readFull(input, 1).isEmpty else { throw VaultError.failed("The file changed while it was being locked.") }
        try out.synchronize()
        return (Crypto.hex(hasher.finalize()), Int64(size))
    }

    /// Random access into a sealed file.
    final class Reader {
        let header: Header
        private let key: SymmetricKey
        private let handle: FileHandle
        private var cache: (index: Int, data: Data)?

        var length: Int64 { Int64(header.length) }

        init(url: URL, master: SymmetricKey) throws {
            handle = try FileHandle(forReadingFrom: url)
            do {
                header = try Header(parsing: try Sealed.readFull(handle, Sealed.headerSize))
                let actual = try handle.seekToEnd()
                guard actual == header.sealedSize else { throw VaultError.damaged("A locked file is incomplete.") }
            } catch {
                try? handle.close()
                throw error
            }
            key = Sealed.derived(master, salt: header.salt, purpose: "umbra-data")
        }

        deinit { try? handle.close() }

        func piece(_ i: Int) throws -> Data {
            if let c = cache, c.index == i { return c.data }
            guard i >= 0, i < header.pieceCount else { throw VaultError.damaged("A locked file is incomplete.") }
            let want = header.plainSize(ofPiece: i)
            try handle.seek(toOffset: UInt64(Sealed.headerSize) + UInt64(i) * UInt64(header.piece + Sealed.tagSize))
            let raw = try Sealed.readFull(handle, want + Sealed.tagSize)
            guard raw.count == want + Sealed.tagSize else { throw VaultError.damaged("A locked file is incomplete.") }
            let box = try AES.GCM.SealedBox(nonce: Sealed.nonce(i), ciphertext: raw.prefix(want), tag: raw.suffix(Sealed.tagSize))
            guard let plain = try? AES.GCM.open(box, using: key, authenticating: header.bytes) else {
                throw VaultError.damaged("A locked file is damaged, or was locked with a different password record.")
            }
            cache = (i, plain)
            return plain
        }

        func read(offset: Int64, count: Int) throws -> Data {
            guard offset >= 0, count > 0, offset < length else { return Data() }
            let end = min(length, offset + Int64(count))
            var out = Data(capacity: Int(end - offset))
            var pos = offset
            while pos < end {
                let i = Int(pos / Int64(header.piece))
                let p = try piece(i)
                let start = Int(pos - Int64(i) * Int64(header.piece))
                let take = min(p.count - start, Int(end - pos))
                guard take > 0 else { break }
                out.append(p.subdata(in: start..<(start + take)))
                pos += Int64(take)
            }
            return out
        }

        /// Every piece in order.
        func forEachPiece(_ body: (Data) throws -> Void) throws {
            for i in 0..<header.pieceCount {
                try autoreleasepool { try body(try piece(i)) }
            }
            cache = nil
        }
    }

    /// Decrypts everything without keeping it, to prove the sealed copy is complete and readable.
    static func digest(of url: URL, master: SymmetricKey) throws -> (sha256: String, length: Int64) {
        let r = try Reader(url: url, master: master)
        var hasher = SHA256()
        var n: Int64 = 0
        try r.forEachPiece { hasher.update(data: $0); n += Int64($0.count) }
        return (Crypto.hex(hasher.finalize()), n)
    }

    /// One small thing (an item's details and thumbnail) sealed in one go.
    static func sealSmall(_ plain: Data, master: SymmetricKey) throws -> Data {
        let salt = Crypto.random(16)
        let head = smallMagic + salt
        let key = derived(master, salt: salt, purpose: "umbra-meta")
        guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: head).combined else {
            throw VaultError.failed("Couldn’t write to the Locked Album.")
        }
        return head + sealed
    }

    static func openSmall(_ data: Data, master: SymmetricKey) throws -> Data {
        let d = Data(data)
        guard d.count > 24 + 28, d.prefix(8) == smallMagic else { throw VaultError.damaged("A locked item can’t be read.") }
        let head = d.prefix(24)
        let key = derived(master, salt: d.subdata(in: 8..<24), purpose: "umbra-meta")
        guard let box = try? AES.GCM.SealedBox(combined: d.suffix(from: 24)),
              let plain = try? AES.GCM.open(box, using: key, authenticating: head) else {
            throw VaultError.damaged("A locked item can’t be read.")
        }
        return plain
    }
}

/// One photo or video in the Locked Album. Everything here, the name included, is stored encrypted.
struct LockedItem: Codable, Identifiable {
    var id: String
    var name: String
    var folder: String          // the album it came from, so it can go back there
    var video: Bool
    var byteSize: Int64
    var date: Double            // capture date
    var created: Double         // the file's own dates, put back when it leaves the Locked Album
    var modified: Double
    var lockedAt: Double
    var width: Int
    var height: Int
    var duration: Double
    var favorite: Bool
    var rating: Int
    var rotation: Int
    var sha256: String
    var thumb: Data             // small JPEG
}

/// The Locked Album of one library: `<library>/.umbra-locked/items`, two encrypted files per photo.
final class Vault: @unchecked Sendable {
    let folder: URL
    private let key: SymmetricKey

    init(root: URL, key: SymmetricKey) {
        folder = Vault.itemsFolder(root)
        self.key = key
    }

    static func itemsFolder(_ root: URL) -> URL { LibraryLock.folder(root).appendingPathComponent("items", isDirectory: true) }

    /// How many things are locked away. Needs no password.
    static func count(root: URL) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: itemsFolder(root).path)) ?? []
        return names.filter { $0.hasSuffix(".meta") }.count
    }

    private func dataURL(_ id: String) -> URL { folder.appendingPathComponent(id + ".data") }
    private func metaURL(_ id: String) -> URL { folder.appendingPathComponent(id + ".meta") }

    /// Everything in the album, newest first. Items that cannot be read are counted, not listed.
    func list() -> (items: [LockedItem], unreadable: Int) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var out: [LockedItem] = []
        var bad = 0
        for n in names where n.hasSuffix(".meta") {
            guard let raw = try? Data(contentsOf: folder.appendingPathComponent(n)),
                  let plain = try? Sealed.openSmall(raw, master: key),
                  let item = try? JSONDecoder().decode(LockedItem.self, from: plain),
                  FileManager.default.fileExists(atPath: dataURL(item.id).path) else {
                bad += 1
                continue
            }
            out.append(item)
        }
        out.sort { ($0.date, $0.id) > ($1.date, $1.id) }
        return (out, bad)
    }

    /// Encrypts a file into the album and proves the encrypted copy decrypts to the same bytes.
    /// The original is not touched: the caller removes it only after this returns.
    func add(_ url: URL, draft: LockedItem) throws -> LockedItem {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var item = draft
        item.id = UUID().uuidString.lowercased()
        let tmpData = folder.appendingPathComponent(item.id + ".data.tmp")
        let tmpMeta = folder.appendingPathComponent(item.id + ".meta.tmp")
        do {
            let sealed = try Sealed.seal(file: url, to: tmpData, master: key)
            let check = try Sealed.digest(of: tmpData, master: key)
            guard check.sha256 == sealed.sha256, check.length == sealed.length else {
                throw VaultError.failed("The locked copy didn’t match the original, so nothing was changed.")
            }
            item.sha256 = sealed.sha256
            item.byteSize = sealed.length
            let meta = try Sealed.sealSmall(try JSONEncoder().encode(item), master: key)
            try meta.write(to: tmpMeta, options: .atomic)
            let back = try JSONDecoder().decode(LockedItem.self, from: try Sealed.openSmall(try Data(contentsOf: tmpMeta), master: key))
            guard back.id == item.id, back.sha256 == item.sha256 else {
                throw VaultError.failed("The locked copy couldn’t be read back, so nothing was changed.")
            }
            try fm.moveItem(at: tmpData, to: dataURL(item.id))
            try fm.moveItem(at: tmpMeta, to: metaURL(item.id))
            return item
        } catch {
            try? fm.removeItem(at: tmpData)
            try? fm.removeItem(at: tmpMeta)
            try? fm.removeItem(at: dataURL(item.id))
            throw error
        }
    }

    func reader(_ item: LockedItem) throws -> Sealed.Reader {
        try Sealed.Reader(url: dataURL(item.id), master: key)
    }

    /// The whole file in memory (photos).
    func data(_ item: LockedItem) throws -> Data {
        let r = try reader(item)
        var out = Data(capacity: Int(r.length))
        try r.forEachPiece { out.append($0) }
        return out
    }

    /// Decrypts to `dst` (which must not exist yet) and checks the result against the fingerprint taken when
    /// the item was locked. The item stays in the album.
    func extract(_ item: LockedItem, to dst: URL) throws {
        let fm = FileManager.default
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".umbra-unlock-\(item.id).tmp")
        try? fm.removeItem(at: tmp)
        guard fm.createFile(atPath: tmp.path, contents: nil) else { throw VaultError.failed("Couldn’t write to “\(dst.deletingLastPathComponent().lastPathComponent)”.") }
        do {
            let out = try FileHandle(forWritingTo: tmp)
            var hasher = SHA256()
            do {
                let r = try reader(item)
                try r.forEachPiece {
                    hasher.update(data: $0)
                    try out.write(contentsOf: $0)
                }
                try out.synchronize()
                try out.close()
            } catch {
                try? out.close()
                throw error
            }
            guard Crypto.hex(hasher.finalize()) == item.sha256 else {
                throw VaultError.damaged("“\(item.name)” didn’t come out the way it went in, so it was left in the Locked Album.")
            }
            try fm.moveItem(at: tmp, to: dst)
            var attrs: [FileAttributeKey: Any] = [:]
            if item.created > 0 { attrs[.creationDate] = Date(timeIntervalSince1970: item.created) }
            if item.modified > 0 { attrs[.modificationDate] = Date(timeIntervalSince1970: item.modified) }
            if !attrs.isEmpty { try? fm.setAttributes(attrs, ofItemAtPath: dst.path) }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// Deletes an item for good.
    func remove(_ item: LockedItem) {
        try? FileManager.default.removeItem(at: metaURL(item.id))
        try? FileManager.default.removeItem(at: dataURL(item.id))
    }
}

import Crypto
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Encrypted, content-addressed file storage.
///
/// File layout: 8-byte magic, 32-byte salt, then AES-256-GCM chunks of up to
/// 1 MiB plaintext plus a 16-byte tag. The nonce is the chunk number and a
/// last-chunk flag, so reordering, cutting and tampering are all detected.
/// File names are a keyed hash, so they do not reveal what a file is.
public struct MediaStore {
    static let magic = Data("MSGARC01".utf8)
    static let chunk = 1 << 20
    static let headerSize = 40

    let root: URL
    let contentKey: SymmetricKey
    let nameKey: SymmetricKey

    init(root: URL, key: MasterKey) throws {
        self.root = root
        contentKey = key.derive("media")
        nameKey = key.derive("media-name")
        do {
            try FileManager.default.createDirectory(at: root.appendingPathComponent("tmp"), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw ArchiveError.cannotWrite(root.path) }
    }

    /// Only for reading. Makes no folders.
    init(checking root: URL, key: MasterKey) throws {
        self.root = root
        contentKey = key.derive("media")
        nameKey = key.derive("media-name")
    }

    /// The same archive's files in another folder, such as its backup. Only for reading.
    func reading(at other: URL) -> MediaStore { MediaStore(root: other, contentKey: contentKey, nameKey: nameKey) }
    private init(root: URL, contentKey: SymmetricKey, nameKey: SymmetricKey) { (self.root, self.contentKey, self.nameKey) = (root, contentKey, nameKey) }

    public struct Stored: Equatable, Sendable {
        public let sha256: String
        public let size: Int64
    }

    /// The source could not be read, or changed while it was read. Retry later.
    struct SourceUnreadable: Error { let reason: String }

    public func url(for sha256: String) -> URL {
        let name = hex(HMAC<SHA256>.authenticationCode(for: Data(sha256.utf8), using: nameKey))
        return root.appendingPathComponent(String(name.prefix(2))).appendingPathComponent(name)
    }

    private func fileKey(_ salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: contentKey, salt: salt, info: Data("file".utf8), outputByteCount: 32)
    }

    private func nonce(_ index: UInt64, last: Bool) throws -> AES.GCM.Nonce {
        var d = Data(count: 12)
        for i in 0..<8 { d[i] = UInt8(truncatingIfNeeded: index >> UInt64(56 - 8 * i)) }
        d[11] = last ? 1 : 0
        return try AES.GCM.Nonce(data: d)
    }

    func store(_ source: URL) throws -> Stored {
        let before = try state(source)
        guard let input = try? FileHandle(forReadingFrom: source) else { throw SourceUnreadable(reason: "cannot open") }
        defer { try? input.close() }

        let temp = root.appendingPathComponent("tmp").appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let output = try? FileHandle(forWritingTo: temp) else { throw ArchiveError.cannotWrite(temp.path) }
        defer { try? output.close(); try? FileManager.default.removeItem(at: temp) }
        func write(_ d: Data) throws {
            do { try output.write(contentsOf: d) } catch { throw ArchiveError.cannotWrite(temp.path) }
        }

        let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, key = fileKey(salt)
        var hash = SHA256(), size: Int64 = 0, index: UInt64 = 0
        try write(Self.magic + salt)
        var current = try readChunk(input)
        while true {
            let next = current.count == Self.chunk ? try readChunk(input) : Data()
            hash.update(data: current)
            size += Int64(current.count)
            let box = try AES.GCM.seal(current, using: key, nonce: nonce(index, last: next.isEmpty))
            try write(box.ciphertext + box.tag)
            if next.isEmpty { break }
            current = next
            index += 1
        }
        do { try output.synchronize() } catch { throw ArchiveError.cannotWrite(temp.path) }
        guard try state(source) == before, size == before.size else { throw SourceUnreadable(reason: "changed while copying") }

        let stored = Stored(sha256: hex(hash.finalize()), size: size), destination = url(for: stored.sha256)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            guard rename(temp.path, destination.path) == 0 else { throw ArchiveError.cannotWrite(destination.path) }
        }
        return stored
    }

    /// Decrypts in chunks and checks every byte against the checksum.
    public func read(_ sha256: String, _ consume: (Data) throws -> Void) throws {
        let url = url(for: sha256), damaged = ArchiveError.damagedMedia(url.lastPathComponent)
        guard let input = try? FileHandle(forReadingFrom: url), let size = try? state(url).size else { throw damaged }
        defer { try? input.close() }
        guard let header = try input.read(upToCount: Self.headerSize), header.count == Self.headerSize,
              header.prefix(8) == Self.magic else { throw damaged }
        let key = fileKey(Data(header.suffix(32)))
        var left = size - Int64(Self.headerSize), index: UInt64 = 0, hash = SHA256()
        guard left >= 16 else { throw damaged }
        while left > 0 {
            let want = Int(min(left, Int64(Self.chunk + 16)))
            guard want >= 16, let part = try input.read(upToCount: want), part.count == want else { throw damaged }
            left -= Int64(want)
            guard let box = try? AES.GCM.SealedBox(nonce: nonce(index, last: left == 0), ciphertext: part.dropLast(16), tag: part.suffix(16)),
                  let plain = try? AES.GCM.open(box, using: key) else { throw damaged }
            hash.update(data: plain)
            try consume(plain)
            index += 1
        }
        guard hex(hash.finalize()) == sha256 else { throw damaged }
    }

    /// Writes a decrypted copy, for opening or exporting a file.
    public func export(_ sha256: String, to destination: URL) throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let out = try? FileHandle(forWritingTo: destination) else { throw ArchiveError.cannotWrite(destination.path) }
        do {
            try read(sha256) { try out.write(contentsOf: $0) }
            try out.close()
        } catch {
            try? out.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    func removeLeftovers() {
        let tmp = root.appendingPathComponent("tmp")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? [] {
            try? FileManager.default.removeItem(at: tmp.appendingPathComponent(name))
        }
    }

    private func readChunk(_ h: FileHandle) throws -> Data {
        var data = Data()
        do {
            while data.count < Self.chunk, let more = try h.read(upToCount: Self.chunk - data.count), !more.isEmpty { data.append(more) }
        } catch { throw SourceUnreadable(reason: "read failed") }
        return data
    }

    private struct State: Equatable { let size: Int64; let modified: Date }

    private func state(_ url: URL) throws -> State {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (a[.size] as? NSNumber)?.int64Value, let date = a[.modificationDate] as? Date
        else { throw SourceUnreadable(reason: "not found") }
        return State(size: size, modified: date)
    }
}

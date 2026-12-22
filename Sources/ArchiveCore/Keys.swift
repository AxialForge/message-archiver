import Crypto
import Foundation
#if canImport(Security)
import Security
#endif

/// The one secret that opens an archive. Every other key is derived from it.
public struct MasterKey: Equatable, Sendable {
    let bytes: Data

    public init() { bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    public init(bytes: Data) throws {
        guard bytes.count == 32 else { throw ArchiveError.badRecoveryKey }
        self.bytes = bytes
    }

    func derive(_ purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: bytes),
                               info: Data("message-archiver/v1/\(purpose)".utf8), outputByteCount: 32)
    }

    var databaseKey: Data { derive("database").withUnsafeBytes { Data($0) } }

    // MARK: Recovery key: base32 of the key plus a 3-byte checksum, in groups of 4.

    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789") // no I, O, 0 or 1

    public var recoveryKey: String {
        var out: [Character] = [], buffer = 0, bits = 0
        // 35 bytes are exactly 56 characters, so nothing is left over.
        for byte in bytes + Data(SHA256.hash(data: bytes)).prefix(3) {
            buffer = (buffer << 8 | Int(byte)) & 0xFFFF
            bits += 8
            while bits >= 5 { bits -= 5; out.append(Self.alphabet[buffer >> bits & 31]) }
        }
        return stride(from: 0, to: out.count, by: 4).map { String(out[$0..<($0 + 4)]) }.joined(separator: "-")
    }

    public init(recoveryKey: String) throws {
        let letters = recoveryKey.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard letters.count == 56 else { throw ArchiveError.badRecoveryKey }
        var data = Data(), buffer = 0, bits = 0
        for c in letters {
            guard let v = Self.alphabet.firstIndex(of: c) else { throw ArchiveError.badRecoveryKey }
            buffer = (buffer << 5 | v) & 0xFFFF
            bits += 5
            if bits >= 8 { bits -= 8; data.append(UInt8(buffer >> bits & 255)) }
        }
        let key = Data(data.prefix(32))
        guard Data(Data(SHA256.hash(data: key)).prefix(3)) == Data(data.suffix(3)) else { throw ArchiveError.badRecoveryKey }
        bytes = key
    }
}

public protocol KeyStore {
    func load() throws -> MasterKey?
    func save(_ key: MasterKey) throws
}

/// Holds the recovery key in a private file. For tests and Linux, not for daily use.
public struct FileKeyStore: KeyStore {
    let url: URL
    public init(_ url: URL) { self.url = url }

    public func load() throws -> MasterKey? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try MasterKey(recoveryKey: String(contentsOf: url, encoding: .utf8))
    }

    public func save(_ key: MasterKey) throws {
        // Never replace a key: that would lock its archive for good.
        guard !FileManager.default.fileExists(atPath: url.path),
              FileManager.default.createFile(atPath: url.path, contents: Data((key.recoveryKey + "\n").utf8),
                                             attributes: [.posixPermissions: 0o600])
        else { throw ArchiveError.cannotWrite(url.path) }
    }
}

#if canImport(Security)
/// Holds the key in the login Keychain, one item per archive ID.
/// The menu bar agent must read it while the window is locked, so do not add a
/// user-presence requirement here: Touch ID guards the window, not this item.
public struct KeychainKeyStore: KeyStore {
    let account: String
    let service = "message-archiver.archive-key"
    public init(archiveID: String) { account = archiveID }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func load() throws -> MasterKey? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw ArchiveError.keychain(status) }
        return try MasterKey(bytes: data)
    }

    public func save(_ key: MasterKey) throws {
        var q = query
        q[kSecValueData as String] = key.bytes
        q[kSecAttrLabel as String] = "Message Archiver key"
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw ArchiveError.keychain(status) }
    }
}
#endif

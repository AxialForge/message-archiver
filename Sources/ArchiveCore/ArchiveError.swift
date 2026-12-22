import Foundation

public enum ArchiveError: Error, CustomStringConvertible, Equatable {
    case noAccess(String)
    case sourceNotFound(String)
    case unsupportedSource(missing: [String])
    case wrongKey
    case keyMissing
    case badRecoveryKey
    case keychain(Int32)
    case alreadyRunning
    case archiveExists(String)
    case newerArchive(Int64)
    case cannotWrite(String)
    case damagedMedia(String)
    case noSuchConversation(Int64)
    case noSuchAddress(String)
    case labelName(String)
    case notABackup(String)
    case unreachable(String)
    case cannotRead(String)
    case damagedCopy(String)
    case noSpace(needed: Int64)

    public var description: String {
        switch self {
        case .noAccess(let p):
            return "Cannot read \(p). Turn on Full Disk Access for this app in System Settings > Privacy & Security, then reopen it."
        case .sourceNotFound(let p): return "Not found: \(p)."
        case .unsupportedSource(let m):
            return "The database has a layout this version does not know (missing \(m.joined(separator: ", "))). The archive was not changed."
        case .wrongKey: return "The key does not open this archive."
        case .keyMissing: return "This archive's key was not found. Enter the recovery key."
        case .badRecoveryKey: return "That recovery key is not valid. Check it for typing mistakes."
        case .keychain(let s): return "Keychain error \(s)."
        case .alreadyRunning: return "Another check is already writing to this archive."
        case .archiveExists(let p): return "There is already an archive in \(p)."
        case .newerArchive(let v): return "This archive was made by a newer version of the app (format \(v))."
        case .cannotWrite(let p): return "Cannot write to \(p). The disk may be full or read-only."
        case .damagedMedia(let n): return "Stored media file \(n) is damaged or missing."
        case .noSuchConversation(let id): return "No conversation \(id)."
        case .noSuchAddress(let a): return "No address \(a)."
        case .labelName(let n): return n.isEmpty ? "A category needs a name." : "There is already a category called \(n)."
        case .notABackup(let p): return "There is no Message Archiver backup in \(p)."
        case .unreachable(let p): return "\(p) cannot be reached right now."
        case .cannotRead(let p): return "Cannot read \(p)."
        case .damagedCopy(let n): return "\(n) did not copy correctly. Try again. If it keeps happening, check that drive."
        case .noSpace(let n): return "There is not enough free space. About \(n / 1_000_000 + 1) MB is needed."
        }
    }
}

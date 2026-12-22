import Foundation

/// Turns a restore point into a new archive folder. Never writes to an existing one.
public final class Restorer {
    private let set: BackupSet, key: MasterKey
    public var progress: (Int, Int) -> Void = { _, _ in }
    public var isCancelled: () -> Bool = { false }

    /// Throws `wrongKey` right away if the key does not belong to this backup.
    public init(_ set: BackupSet, key: MasterKey) throws {
        (self.set, self.key) = (set, key)
        // A damaged restore point looks just like a wrong key, so the first whole one decides.
        if let whole = set.newestWhole() { _ = try open(set.database(of: whole)) }
    }

    private func open(_ url: URL) throws -> Database {
        // A copy on this Mac: SQLite should not work on a network drive.
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("MessageArchiver-restore-" + UUID().uuidString + ".db")
        defer { try? FileManager.default.removeItem(at: work) }
        _ = try Files.copy(url, to: work, isCancelled: isCancelled)
        let db = try Database(path: work.path, mode: .readOnly, key: key.databaseKey)
        do { _ = try db.integer("SELECT COUNT(*) FROM sqlite_master") } catch let e as DatabaseError where e.code == 26 { throw ArchiveError.wrongKey }
        return db
    }

    public struct Result: Equatable, Sendable {
        public let folder: URL, messages: Int
        /// Media that was missing from the backup or damaged. The rest is fine.
        public let lostMedia: Int
    }

    /// `folder` must not exist yet. Every restored file is decrypted once to prove it is whole.
    public func restore(_ s: BackupSet.Snapshot, to folder: URL) throws -> Result {
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw ArchiveError.archiveExists(folder.path) }
        let work = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + " (unfinished \(UUID().uuidString.prefix(8)))")
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { throw ArchiveError.cannotWrite(work.path) }
        do {
            let target = work.appendingPathComponent("archive.db")
            guard try Files.copy(set.database(of: s), to: target, isCancelled: isCancelled) == s.sha256 else { throw ArchiveError.damagedCopy(s.name) }
            _ = try Files.copy(set.folder.appendingPathComponent("archive.json"), to: work.appendingPathComponent("archive.json"))
            let messages: Int, lost: Int
            do {
                let archive = try Archive.open(at: work, key: key)
                guard try archive.db.isSound() else { throw ArchiveError.damagedCopy(s.name) }
                messages = Int(try archive.db.integer("SELECT COUNT(*) FROM message"))
                lost = try restoreMedia(to: archive)
                try archive.db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            }
            do { try FileManager.default.moveItem(at: work, to: folder) } catch { throw ArchiveError.cannotWrite(folder.path) }
            return Result(folder: folder, messages: messages, lostMedia: lost)
        } catch {
            try? FileManager.default.removeItem(at: work) // made above, by us
            throw error
        }
    }

    private func restoreMedia(to archive: Archive) throws -> Int {
        let wanted = try archive.db.rows("SELECT DISTINCT sha256 FROM attachment_file ORDER BY sha256") { $0.text(0) ?? "" }
        var places: [String: (URL, BackupSet.Pack.Entry)] = [:]
        if set.style == .packs { for (url, pack) in set.packs() { for e in pack.entries { places[e.name] = (url, e) } } }
        var lost = 0
        for (n, sha) in wanted.enumerated() {
            if isCancelled() { throw Cancelled() }
            let target = archive.media.url(for: sha)
            do {
                if set.style == .files { _ = try Files.copy(set.file(named: target.lastPathComponent), to: target, isCancelled: isCancelled) } else {
                    guard let (pack, e) = places[target.lastPathComponent] else { throw ArchiveError.damagedMedia(target.lastPathComponent) }
                    let writer = try Files.Writer(target)
                    do {
                        try Files.read(pack, from: e.offset, length: e.size) { try writer.write($0) }
                        _ = try writer.finish()
                    } catch { writer.abandon(); throw error }
                }
                try archive.media.read(sha) { _ in }
            } catch let e as ArchiveError {
                // One bad file must not cost the rest. A full disk must stop it.
                if case .cannotWrite = e { throw e }
                // So must a drive that is no longer there. Everything after this would count as lost.
                guard set.isReachable else { throw ArchiveError.unreachable(set.folder.path) }
                try? FileManager.default.removeItem(at: target)
                lost += 1
            }
            progress(n + 1, wanted.count)
        }
        return lost
    }

    /// Reads the whole backup and names what is wrong. Slow on purpose.
    public func verify() throws -> [String] {
        var problems: [String] = []
        let all = set.snapshots()
        if all.isEmpty { problems.append("There is no complete restore point.") }
        var wanted = Set<String>()
        let store = try MediaStore(checking: set.mediaFolder, key: key)
        for s in all {
            if isCancelled() { throw Cancelled() }
            guard try Files.hash(set.database(of: s), isCancelled: isCancelled) == s.sha256 else { problems.append("Restore point \(s.name) is damaged."); continue }
            try open(set.database(of: s)).each("SELECT DISTINCT sha256 FROM attachment_file") { wanted.insert($0.text(0) ?? "") }
        }
        if set.style == .packs {
            var good = Set<String>()
            for (n, (url, pack)) in set.packs().enumerated() {
                if try Files.hash(url, isCancelled: isCancelled) == pack.sha256 { good.formUnion(pack.entries.map(\.name)) } else { problems.append("\(url.lastPathComponent) is damaged.") }
                progress(n + 1, set.packs().count)
            }
            let lost = wanted.count { !good.contains(store.url(for: $0).lastPathComponent) }
            if lost > 0 { problems.append("\(lost) media files are missing or damaged.") }
        } else {
            var lost = 0
            for (n, sha) in wanted.sorted().enumerated() {
                if isCancelled() { throw Cancelled() }
                do { try store.read(sha) { _ in } } catch { lost += 1 }
                progress(n + 1, wanted.count)
            }
            if lost > 0 { problems.append("\(lost) media files are missing or damaged.") }
        }
        return problems
    }
}

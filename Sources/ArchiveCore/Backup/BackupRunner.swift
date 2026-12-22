import Foundation

/// Makes one restore point. Safe to stop at any time: media already copied is not copied again.
public final class BackupRunner {
    public struct Result: Equatable, Sendable {
        public let set: URL, snapshot: BackupSet.Snapshot, copiedFiles: Int, copiedBytes: Int64
    }

    private let archive: Archive, parent: URL, style: BackupSet.Style
    /// Bytes copied and bytes to copy.
    public var progress: (Int64, Int64) -> Void = { _, _ in }
    public var isCancelled: () -> Bool = { false }
    var now = Date()
    var packSize: Int64 = 500_000_000
    var calendar = Calendar.current

    /// `style` is for a new backup. One that exists keeps the style it has.
    public init(archive: Archive, into parent: URL, style: BackupSet.Style) { (self.archive, self.parent, self.style) = (archive, parent, style) }

    public func run() throws -> Result {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isFolder), isFolder.boolValue else { throw ArchiveError.unreachable(parent.path) }
        let inside = parent.resolvingSymlinksInPath().path + "/", own = archive.folder.resolvingSymlinksInPath().path + "/"
        guard !inside.hasPrefix(own) else { throw ArchiveError.cannotWrite(parent.path) }

        // The snapshot is made and checked on this Mac. SQLite is not safe on network drives.
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("MessageArchiver-backup-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let local = work.appendingPathComponent("archive.db")
        try archive.db.backUp(to: local.path, key: archive.databaseKey)
        let snapshot = try Database(path: local.path, mode: .readOnly, key: archive.databaseKey)
        guard try snapshot.isSound() else { throw ArchiveError.damagedCopy("archive.db") }

        let set = try BackupSet.prepare(in: parent, archive: archive, style: style)
        clearLeftovers(set)

        // Media first, so that a snapshot never refers to a file the backup lacks.
        let shas = try snapshot.rows("SELECT DISTINCT sha256 FROM attachment_file ORDER BY sha256") { $0.text(0) ?? "" }
        let present = set.style == .packs ? Set(set.packs().flatMap { $0.pack.entries.map(\.name) }) : []
        var todo: [(url: URL, size: Int64)] = [], missing = 0
        for sha in shas {
            let url = archive.media.url(for: sha), name = url.lastPathComponent, there = set.style == .files ? Files.size(set.file(named: name)) : nil
            guard let size = Files.size(url) else {
                // Gone from the archive. Fine if the backup still has it.
                if !(present.contains(name) || there != nil) { missing += 1 }
                continue
            }
            if set.style == .packs ? present.contains(name) : there == size { continue }
            // Before anything in the backup is replaced, the archive's own copy has to prove itself. It may be the damaged one.
            if there != nil, (try? archive.media.read(sha) { _ in }) == nil {
                if (try? archive.media.reading(at: set.mediaFolder).read(sha) { _ in }) == nil { missing += 1 }
                continue
            }
            todo.append((url, size))
        }
        let total = todo.reduce(0) { $0 + $1.size } + (Files.size(local) ?? 0)
        try checkSpace(for: total)

        var done: Int64 = 0
        progress(0, total)
        func step(_ bytes: Int64) { done += bytes; progress(min(done, total), total) }
        if set.style == .files {
            for file in todo {
                _ = try Files.copy(file.url, to: set.file(named: file.url.lastPathComponent), isCancelled: isCancelled)
                step(file.size)
            }
        } else { try writePacks(todo, to: set, step) }

        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withFullDate, .withTime]
        var name = stamp.string(from: now).replacingOccurrences(of: ":", with: ""), n = 1
        while FileManager.default.fileExists(atPath: set.snapshotsFolder.appendingPathComponent(name + ".db").path) { n += 1; name = String(name.prefix(17)) + "-\(n)" }
        let sha = try Files.copy(local, to: set.snapshotsFolder.appendingPathComponent(name + ".db"), isCancelled: isCancelled)
        let made = BackupSet.Snapshot(
            name: name, createdAt: Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)), messages: Int(try snapshot.integer("SELECT COUNT(*) FROM message")),
            calls: Int(try snapshot.integer("SELECT COUNT(*) FROM call")), mediaFiles: shas.count - missing, missingMedia: missing,
            size: Files.size(local) ?? 0, sha256: sha)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        // Written last. From here on the restore point counts.
        do { try encoder.encode(made).write(to: set.snapshotsFolder.appendingPathComponent(name + ".json"), options: .atomic) } catch { throw ArchiveError.cannotWrite(set.folder.path) }
        progress(total, total)
        set.prune(calendar: calendar)
        return Result(set: set.folder, snapshot: made, copiedFiles: todo.count, copiedBytes: todo.reduce(0) { $0 + $1.size })
    }

    private func writePacks(_ files: [(url: URL, size: Int64)], to set: BackupSet, _ step: (Int64) -> Void) throws {
        var rest = files[...]
        while !rest.isEmpty {
            let name = "pack-" + UUID().uuidString.lowercased(), writer = try Files.Writer(set.packsFolder.appendingPathComponent(name + ".pack"))
            var entries: [BackupSet.Pack.Entry] = []
            do {
                while let file = rest.first, entries.isEmpty || writer.size + file.size <= packSize {
                    let start = writer.size
                    try Files.read(file.url) { if isCancelled() { throw Cancelled() }; try writer.write($0) }
                    guard writer.size - start == file.size else { throw ArchiveError.cannotRead(file.url.path) }
                    entries.append(.init(name: file.url.lastPathComponent, offset: start, size: file.size))
                    rest = rest.dropFirst()
                    step(file.size)
                }
                let size = writer.size, sha = try writer.finish(isCancelled: isCancelled)
                do {
                    try JSONEncoder().encode(BackupSet.Pack(sha256: sha, size: size, entries: entries)).write(to: set.packsFolder.appendingPathComponent(name + ".json"), options: .atomic)
                } catch { throw ArchiveError.cannotWrite(set.packsFolder.path) }
            } catch { writer.abandon(); throw error }
        }
    }

    /// Half-written files of an interrupted backup. Only names this code makes.
    private func clearLeftovers(_ set: BackupSet) {
        guard let all = FileManager.default.enumerator(at: set.folder, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in all where url.lastPathComponent.hasSuffix(BackupSet.partial) { try? FileManager.default.removeItem(at: url) }
        let listed = Set(set.names(in: set.packsFolder, ending: ".json").map { $0.dropLast(5) })
        for pack in set.names(in: set.packsFolder, ending: ".pack") where pack.hasPrefix("pack-") && !listed.contains(pack.dropLast(5)) {
            try? FileManager.default.removeItem(at: set.packsFolder.appendingPathComponent(pack))
        }
    }

    private func checkSpace(for bytes: Int64) throws {
        #if canImport(Darwin)
        // Network drives may report nothing. Then the copy itself will tell.
        guard let free = (try? parent.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity, free > 0 else { return }
        if Int64(free) < bytes + 50_000_000 { throw ArchiveError.noSpace(needed: bytes) }
        #endif
    }
}

extension BackupSet {
    func file(named name: String) -> URL { mediaFolder.appendingPathComponent(String(name.prefix(2))).appendingPathComponent(name) }
}

extension Database {
    /// SQLite's own backup: consistent, also while a check is writing.
    func backUp(to path: String, key: Data) throws {
        let target = try Database(path: path, key: key)
        try copyPages(to: target)
        // One plain file, that opens without its -wal companion.
        _ = try target.rows("PRAGMA journal_mode = DELETE") { $0.text(0) }
    }

    func isSound() throws -> Bool {
        try rows("PRAGMA cipher_integrity_check") { $0.text(0) }.isEmpty && rows("PRAGMA integrity_check") { $0.text(0) } == ["ok"]
    }
}

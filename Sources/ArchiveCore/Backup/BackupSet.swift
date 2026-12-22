import Crypto
import Foundation

/// A backup in some folder. Everything in it is encrypted with the archive's own key, so the recovery key opens it.
///
///     Message Archiver Backup/
///       backup.json                 which archive, and how media is stored
///       archive.json                needed to open a restored archive
///       snapshots/<time>.db, .json  the database at that time. The .json is written last: without it, the snapshot does not count
///       media/ab/abcd...            `files`: the archive's encrypted files as they are
///       packs/<name>.pack, .json    `packs`: many of those files in one, for cloud drives. The .json lists what is inside
public struct BackupSet: Equatable, Sendable {
    public enum Style: String, Codable, Sendable { case files, packs }
    struct Info: Codable, Equatable { let archive: String, format: Int, style: Style }

    public struct Snapshot: Codable, Equatable, Sendable, Identifiable {
        public let name: String, createdAt: Date
        public let messages, calls, mediaFiles: Int
        /// Media the archive lists but could not be copied, because the stored file is damaged or gone.
        public let missingMedia: Int
        let size: Int64, sha256: String
        public var id: String { name }
    }

    struct Pack: Codable, Equatable {
        struct Entry: Codable, Equatable { let name: String, offset: Int64, size: Int64 }
        let sha256: String, size: Int64, entries: [Entry]
    }

    public let folder: URL
    let info: Info
    public var archiveID: String { info.archive }
    public var style: Style { info.style }

    var snapshotsFolder: URL { folder.appendingPathComponent("snapshots") }
    var mediaFolder: URL { folder.appendingPathComponent("media") }
    var packsFolder: URL { folder.appendingPathComponent("packs") }

    static let folderName = "Message Archiver Backup", partial = ".partial"

    /// Opens a backup folder, or the folder that holds one.
    public init(at url: URL) throws {
        if let set = Self(exactly: url) { self = set; return }
        guard let inside = Self.all(in: url).first else { throw ArchiveError.notABackup(url.path) }
        self = inside
    }

    private init?(exactly url: URL) {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("backup.json")), let info = try? JSONDecoder().decode(Info.self, from: data) else { return nil }
        (folder, self.info) = (url, info)
    }

    public static func all(in parent: URL) -> [BackupSet] {
        ((try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []).filter { $0.hasPrefix(folderName) }.sorted()
            .compactMap { BackupSet(exactly: parent.appendingPathComponent($0)) }
    }

    /// The backup of this archive in `parent`. Made if there is none. Another archive's backup is left alone.
    static func prepare(in parent: URL, archive: Archive, style: Style) throws -> BackupSet {
        if let known = all(in: parent).first(where: { $0.archiveID == archive.id }) {
            guard known.info.format == 1 else { throw ArchiveError.newerArchive(Int64(known.info.format)) }
            return known
        }
        guard let n = (1...99).first(where: { !FileManager.default.fileExists(atPath: parent.appendingPathComponent($0 == 1 ? folderName : "\(folderName) \($0)").path) })
        else { throw ArchiveError.cannotWrite(parent.path) }
        let folder = parent.appendingPathComponent(n == 1 ? folderName : "\(folderName) \(n)"), info = Info(archive: archive.id, format: 1, style: style)
        do {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("snapshots"), withIntermediateDirectories: true)
            try Data(contentsOf: archive.folder.appendingPathComponent("archive.json")).write(to: folder.appendingPathComponent("archive.json"), options: .atomic)
            try JSONEncoder().encode(info).write(to: folder.appendingPathComponent("backup.json"), options: .atomic)
        } catch { throw ArchiveError.cannotWrite(folder.path) }
        guard let set = BackupSet(exactly: folder) else { throw ArchiveError.cannotWrite(folder.path) }
        return set
    }

    /// Complete ones only, newest first.
    public func snapshots() -> [Snapshot] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return names(in: snapshotsFolder, ending: ".json").compactMap { name in
            (try? Data(contentsOf: snapshotsFolder.appendingPathComponent(name))).flatMap { try? decoder.decode(Snapshot.self, from: $0) }
        }
        .filter { FileManager.default.fileExists(atPath: database(of: $0).path) }
        .sorted { ($0.createdAt, $0.name) > ($1.createdAt, $1.name) }
    }

    /// The newest one that reads back as it was written.
    func newestWhole() -> Snapshot? { snapshots().first { (try? Files.hash(database(of: $0))) == $0.sha256 } }

    var isReachable: Bool { FileManager.default.fileExists(atPath: folder.path) }

    func database(of s: Snapshot) -> URL { snapshotsFolder.appendingPathComponent(s.name + ".db") }

    func names(in folder: URL, ending: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(ending) }.sorted()
    }

    /// Packs whose file is really there, with its full size.
    func packs() -> [(url: URL, pack: Pack)] {
        names(in: packsFolder, ending: ".json").compactMap { name in
            let file = packsFolder.appendingPathComponent(String(name.dropLast(5)) + ".pack")
            guard let data = try? Data(contentsOf: packsFolder.appendingPathComponent(name)), let pack = try? JSONDecoder().decode(Pack.self, from: data),
                  Files.size(file) == pack.size else { return nil }
            return (file, pack)
        }
    }

    /// Everything the backup holds, in bytes.
    public func size() -> Int64 {
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return all.reduce(0) { $0 + Int64(((try? ($1 as? URL)?.resourceValues(forKeys: [.fileSizeKey]))?.fileSize) ?? 0) }
    }

    // MARK: Retention

    /// Keeps the newest of each of the last 7 days, 4 weeks and 12 months that have one.
    static func kept(_ all: [Snapshot], calendar: Calendar = .current) -> Set<String> {
        let sorted = all.sorted { ($0.createdAt, $0.name) > ($1.createdAt, $1.name) }
        var keep = Set<String>()
        for (count, parts) in [(7, Set<Calendar.Component>([.year, .month, .day])), (4, [.yearForWeekOfYear, .weekOfYear]), (12, [.year, .month])] {
            var seen = Set<DateComponents>()
            for s in sorted where seen.count < count && seen.insert(calendar.dateComponents(parts, from: s.createdAt)).inserted { keep.insert(s.name) }
        }
        return keep
    }

    /// Removes snapshots that are no longer kept. Never touches media.
    func prune(calendar: Calendar = .current) {
        let all = snapshots(), keep = Self.kept(all, calendar: calendar)
        for s in all where !keep.contains(s.name) {
            // The list first: a database without it does not count as a snapshot.
            try? FileManager.default.removeItem(at: snapshotsFolder.appendingPathComponent(s.name + ".json"))
            try? FileManager.default.removeItem(at: database(of: s))
        }
    }
}

public struct Cancelled: Error { public init() {} }

/// Copying with a checksum, in pieces.
enum Files {
    static func size(_ url: URL) -> Int64? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size].flatMap { ($0 as? NSNumber)?.int64Value } }

    /// Reads `length` bytes, or to the end.
    static func read(_ url: URL, from offset: Int64 = 0, length: Int64? = nil, cached: Bool = true, _ body: (Data) throws -> Void) throws {
        guard let input = try? FileHandle(forReadingFrom: url) else { throw ArchiveError.cannotRead(url.path) }
        defer { try? input.close() }
        #if canImport(Darwin)
        if !cached { _ = fcntl(input.fileDescriptor, F_NOCACHE, 1) }
        #endif
        var left = length ?? .max
        do {
            try input.seek(toOffset: UInt64(offset))
            while left > 0, let data = try input.read(upToCount: Int(min(left, 1 << 20))), !data.isEmpty {
                left -= Int64(data.count)
                try body(data)
            }
        } catch let e as Cancelled { throw e } catch let e as ArchiveError { throw e } catch { throw ArchiveError.cannotRead(url.path) }
        if let length, left > 0, length > 0 { throw ArchiveError.cannotRead(url.path) }
    }

    static func hash(_ url: URL, isCancelled: () -> Bool = { false }) throws -> String {
        var h = SHA256()
        try read(url, cached: false) { if isCancelled() { throw Cancelled() }; h.update(data: $0) }
        return hex(h.finalize())
    }

    /// A file that gets its real name only once it is complete and reads back the same.
    final class Writer {
        private let handle: FileHandle, temp: URL, final: URL
        private var hash = SHA256()
        private(set) var size: Int64 = 0

        init(_ url: URL) throws {
            (final, temp) = (url, url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + BackupSet.partial))
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]), let h = try? FileHandle(forWritingTo: temp)
            else { throw ArchiveError.cannotWrite(url.path) }
            handle = h
        }

        func write(_ data: Data) throws {
            do { try handle.write(contentsOf: data) } catch { throw ArchiveError.cannotWrite(final.path) }
            hash.update(data: data)
            size += Int64(data.count)
        }

        func finish(isCancelled: () -> Bool = { false }) throws -> String {
            do { try handle.synchronize(); try handle.close() } catch { throw ArchiveError.cannotWrite(final.path) }
            let sha = hex(hash.finalize())
            guard Files.size(temp) == size, try Files.hash(temp, isCancelled: isCancelled) == sha else { throw ArchiveError.damagedCopy(final.lastPathComponent) }
            guard rename(temp.path, final.path) == 0 else { throw ArchiveError.cannotWrite(final.path) }
            return sha
        }

        func abandon() {
            try? handle.close()
            try? FileManager.default.removeItem(at: temp)
        }
    }

    static func copy(_ source: URL, to target: URL, isCancelled: () -> Bool = { false }) throws -> String {
        let writer = try Writer(target)
        do {
            try read(source) { if isCancelled() { throw Cancelled() }; try writer.write($0) }
            return try writer.finish(isCancelled: isCancelled)
        } catch { writer.abandon(); throw error }
    }
}

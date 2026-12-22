import ArchiveTestSupport
import Foundation
import XCTest
@testable import ArchiveCore

final class BackupTests: XCTestCase {
    private var root: URL!, drive: URL!, fixture: Fixture!, archive: Archive!, key: MasterKey!
    private let maya = "+12165550142"
    private var folder: URL { root.appendingPathComponent("archive") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        drive = root.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        fixture = try Fixture(at: root.appendingPathComponent("home"))
        let file = root.appendingPathComponent("key")
        (archive, key) = try Archive.create(at: folder) { _ in FileKeyStore(file) }
        let c = try fixture.chat(maya)
        for i in 0..<6 {
            try fixture.message("m\(i)", in: c, text: "secret words \(i)")
            try fixture.attachment("a\(i)", on: "m\(i)", name: "\(i).jpg", data: data(i))
        }
        try fixture.call("c", maya, type: 1, seconds: 60)
        try check()
    }
    override func tearDownWithError() throws {
        (archive, fixture) = (nil, nil)
        try FileManager.default.removeItem(at: root)
    }
    private func data(_ i: Int) -> Data { Data((0..<40_000).map { UInt8(truncatingIfNeeded: $0 &* (i + 3) ^ ($0 >> 7)) }) }
    private func check() throws { try Importer(archive: archive, paths: fixture.paths).run() }
    @discardableResult private func backUp(_ style: BackupSet.Style = .files, at date: Date = Date(), _ setup: (BackupRunner) -> Void = { _ in }) throws -> BackupRunner.Result {
        let r = BackupRunner(archive: archive, into: drive, style: style)
        r.now = date
        r.packSize = 100_000 // about two files each
        setup(r)
        return try r.run()
    }
    private func all(_ ending: String) -> [URL] {
        (FileManager.default.enumerator(at: drive, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.lastPathComponent.hasSuffix(ending) }
    }

    /// The Mac is gone: no archive, no key file. Only the drive and the written-down recovery key.
    func testRestoreWithOnlyTheRecoveryKey() throws {
        for style in [BackupSet.Style.files, .packs] {
            let place = root.appendingPathComponent("only-" + style.rawValue)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let runner = BackupRunner(archive: archive, into: place, style: style)
            runner.packSize = 100_000
            _ = try runner.run()
        }
        let written = key.recoveryKey, id = archive.id
        archive = nil
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.removeItem(at: root.appendingPathComponent("key"))
        for style in ["files", "packs"] {
            let set = try BackupSet(at: root.appendingPathComponent("only-" + style)), new = root.appendingPathComponent("new-" + style)
            let r = try Restorer(set, key: MasterKey(recoveryKey: written)).restore(XCTUnwrap(set.snapshots().first), to: new)
            XCTAssertEqual([r.messages, r.lostMedia], [6, 0], style)
            let back = try Archive.open(at: new, key: MasterKey(recoveryKey: written))
            XCTAssertEqual(back.id, id)
            XCTAssertEqual(try back.verify(), [])
            XCTAssertEqual(try back.search("words").count, 6)
            XCTAssertEqual(try back.calls().count, 1)
            for i in 0..<6 {
                var bytes = Data()
                try back.media.read(XCTUnwrap(back.attachments(for: "m\(i)").first?.files.first?.sha256)) { bytes.append($0) }
                XCTAssertEqual(bytes, data(i))
            }
            // It goes on collecting where it left off, without duplicates.
            XCTAssertEqual(try Importer(archive: back, paths: fixture.paths).run().newMessages, 0)
        }
        archive = try Archive.create(at: folder) { _ in FileKeyStore(root.appendingPathComponent("key")) }.archive
    }

    func testOnlyNewMediaIsCopied() throws {
        for style in [BackupSet.Style.files, .packs] {
            try? FileManager.default.removeItem(at: drive)
            try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
            XCTAssertEqual(try backUp(style).copiedFiles, 6)
            XCTAssertEqual(try backUp(style).copiedFiles, 0)
            XCTAssertEqual(try BackupSet(at: drive).snapshots().count, 1, "one per day is kept")
        }
        XCTAssertEqual(all(".pack").count, 3)
        try fixture.message("new", in: "iMessage;-;" + maya, text: "x")
        try fixture.attachment("anew", on: "new", name: "n", data: data(9))
        try check()
        XCTAssertEqual(try backUp(.files).copiedFiles, 1)
        XCTAssertEqual(try BackupSet(at: drive).style, .packs, "a backup keeps its style")
    }

    func testNothingReadableInTheBackup() throws {
        try backUp()
        try backUp(.packs) { _ in }
        for url in all("") where Files.size(url) ?? 0 > 0 && !url.hasDirectoryPath {
            let bytes = try Data(contentsOf: url)
            for word in ["secret words", "2165550142", ".jpg", "SQLite format"] { XCTAssertNil(bytes.range(of: Data(word.utf8)), "\(word) in \(url.lastPathComponent)") }
        }
    }

    func testCancelAndCrashLeaveNoFalseRestorePoint() throws {
        for style in [BackupSet.Style.files, .packs] {
            try? FileManager.default.removeItem(at: drive)
            try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
            var asked = 0
            XCTAssertThrowsError(try backUp(style) { $0.isCancelled = { asked += 1; return asked > 8 } }) { XCTAssertTrue($0 is Cancelled) }
            XCTAssertEqual(try BackupSet(at: drive).snapshots(), [])
            XCTAssertEqual(all(BackupSet.partial), [])
            // What a killed app leaves behind.
            let set = try BackupSet(at: drive)
            try FileManager.default.createDirectory(at: set.packsFolder, withIntermediateDirectories: true)
            try Data(count: 50).write(to: set.snapshotsFolder.appendingPathComponent("x.db" + BackupSet.partial))
            try Data(count: 50).write(to: set.packsFolder.appendingPathComponent("pack-dead.pack"))
            let r = try backUp(style)
            XCTAssertLessThan(r.copiedFiles, 7)
            XCTAssertEqual(all(BackupSet.partial) + all("pack-dead.pack"), [])
            XCTAssertEqual(try Restorer(BackupSet(at: drive), key: key).verify(), [])
        }
    }

    /// Unplugging must stop a restore. It used to end as a success, with everything after that moment missing.
    func testADriveThatDisappearsStopsTheRestore() throws {
        for style in [BackupSet.Style.files, .packs] {
            let place = root.appendingPathComponent("gone-" + style.rawValue), target = root.appendingPathComponent("half-" + style.rawValue)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let runner = BackupRunner(archive: archive, into: place, style: style)
            runner.packSize = 100_000
            _ = try runner.run()
            let set = try BackupSet(at: place), r = try Restorer(set, key: key)
            r.progress = { done, _ in if done == 1 { try? FileManager.default.moveItem(at: place, to: place.appendingPathExtension("away")) } }
            XCTAssertThrowsError(try r.restore(XCTUnwrap(set.snapshots().first), to: target)) { XCTAssertEqual($0 as? ArchiveError, .unreachable(set.folder.path)) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            // Plugged in again, it works, also if something was left behind.
            try FileManager.default.moveItem(at: place.appendingPathExtension("away"), to: place)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + " (unfinished)"), withIntermediateDirectories: true)
            XCTAssertEqual(try Restorer(set, key: key).restore(XCTUnwrap(set.snapshots().first), to: target).lostMedia, 0)
        }
    }

    func testADamagedArchiveNeverReplacesAGoodBackup() throws {
        try backUp(at: Date() - 60)
        let mine = try XCTUnwrap((FileManager.default.enumerator(at: folder.appendingPathComponent("media"), includingPropertiesForKeys: nil)?.allObjects as? [URL])?.first { !$0.hasDirectoryPath })
        let set = try BackupSet(at: drive), theirs = set.file(named: mine.lastPathComponent), good = try Data(contentsOf: mine)
        try good.prefix(500).write(to: mine)
        var r = try backUp()
        XCTAssertEqual([r.copiedFiles, r.snapshot.missingMedia], [0, 0])
        XCTAssertEqual(try Restorer(set, key: key).verify(), [], "the backup still has the good one")
        // Both are damaged: the backup says so.
        try good.prefix(400).write(to: theirs)
        r = try backUp(at: Date() + 60)
        XCTAssertEqual([r.copiedFiles, r.snapshot.missingMedia], [0, 1])
        // The other way round, the archive's good copy still replaces the bad one.
        try good.write(to: mine)
        r = try backUp(at: Date() + 120)
        XCTAssertEqual([r.copiedFiles, r.snapshot.missingMedia], [1, 0])
        XCTAssertEqual(try Restorer(set, key: key).verify(), [])
    }

    /// A damaged database cannot be told from a wrong key by opening it.
    func testADamagedNewestRestorePointDoesNotBlameTheKey() throws {
        try backUp(at: Date() - 3 * 86_400)
        try backUp()
        let set = try BackupSet(at: drive), points = set.snapshots()
        XCTAssertEqual(points.count, 2)
        var bytes = try Data(contentsOf: set.database(of: points[0]))
        bytes[100] ^= 1
        try bytes.write(to: set.database(of: points[0]))
        let back = try Restorer(set, key: key).restore(points[1], to: root.appendingPathComponent("older"))
        XCTAssertEqual([back.messages, back.lostMedia], [6, 0])
        XCTAssertThrowsError(try Restorer(set, key: MasterKey())) { XCTAssertEqual($0 as? ArchiveError, .wrongKey) }
    }

    func testDamageIsFoundAndCostsOnlyThatFile() throws {
        for style in [BackupSet.Style.files, .packs] {
            try? FileManager.default.removeItem(at: drive)
            try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
            try backUp(style)
            let set = try BackupSet(at: drive), victim = try XCTUnwrap(style == .files ? all("").first { $0.path.contains("/media/") && !$0.hasDirectoryPath } : all(".pack").first)
            var bytes = try Data(contentsOf: victim)
            bytes[100] ^= 1
            try bytes.write(to: victim)
            let r = try Restorer(set, key: key)
            XCTAssertFalse(try r.verify().isEmpty)
            let back = try r.restore(XCTUnwrap(set.snapshots().first), to: root.appendingPathComponent("r-" + style.rawValue))
            XCTAssertEqual([back.messages, back.lostMedia], [6, 1])
        }
        let set = try BackupSet(at: drive), db = try XCTUnwrap(all(".db").first)
        var bytes = try Data(contentsOf: db)
        bytes[bytes.count / 2] ^= 1
        try bytes.write(to: db)
        XCTAssertFalse(try set.snapshots().isEmpty)
        let to = root.appendingPathComponent("never")
        XCTAssertThrowsError(try Restorer(set, key: key).restore(set.snapshots()[0], to: to))
        XCTAssertFalse(FileManager.default.fileExists(atPath: to.path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix("never") }, "nothing half-done is left")
    }

    func testWrongKeyAndExistingFolderAreRefused() throws {
        try backUp()
        let set = try BackupSet(at: drive)
        XCTAssertThrowsError(try Restorer(set, key: MasterKey())) { XCTAssertEqual($0 as? ArchiveError, .wrongKey) }
        XCTAssertThrowsError(try Restorer(set, key: key).restore(set.snapshots()[0], to: folder)) { XCTAssertEqual($0 as? ArchiveError, .archiveExists(folder.path)) }
        XCTAssertThrowsError(try BackupSet(at: root.appendingPathComponent("home")))
        XCTAssertThrowsError(try BackupRunner(archive: archive, into: root.appendingPathComponent("unplugged"), style: .files).run()) {
            XCTAssertEqual($0 as? ArchiveError, .unreachable(root.appendingPathComponent("unplugged").path))
        }
        XCTAssertThrowsError(try BackupRunner(archive: archive, into: folder, style: .files).run(), "a backup inside the archive is no backup")
    }

    func testTwoArchivesCanShareADrive() throws {
        try backUp()
        let file = root.appendingPathComponent("key2"), other = try Archive.create(at: root.appendingPathComponent("other")) { _ in FileKeyStore(file) }.archive
        _ = try BackupRunner(archive: other, into: drive, style: .files).run()
        XCTAssertEqual(Set(BackupSet.all(in: drive).map(\.archiveID)), [archive.id, other.id])
        XCTAssertEqual(try backUp().set.lastPathComponent, "Message Archiver Backup")
    }

    func testRetention() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func snap(_ day: Int) -> BackupSet.Snapshot {
            .init(name: "\(day)", createdAt: start - Double(day) * 86_400, messages: 0, calls: 0, mediaFiles: 0, missingMedia: 0, size: 0, sha256: "")
        }
        let kept = BackupSet.kept((0..<500).map(snap), calendar: calendar)
        XCTAssertTrue(Set((0..<7).map(String.init)).isSubset(of: kept), "the last 7 days")
        XCTAssertTrue((18...23).contains(kept.count), "\(kept.count)")
        XCTAssertGreaterThan(kept.compactMap(Int.init).max()!, 320, "about a year back")
        XCTAssertEqual(BackupSet.kept([snap(400)], calendar: calendar), ["400"], "an old one is kept if it is all there is")

        for day in stride(from: 40, through: 0, by: -1) { try backUp(at: start - Double(day) * 86_400) { $0.calendar = calendar } }
        let left = try BackupSet(at: drive).snapshots()
        XCTAssertLessThan(left.count, 13)
        XCTAssertEqual(left.first?.createdAt, start)
        XCTAssertEqual(all(".db").count, left.count)
        XCTAssertEqual(try Restorer(BackupSet(at: drive), key: key).verify(), [])
    }

    func testABackupWhileAnotherConnectionWrites() throws {
        let writer = try Archive.open(at: folder, key: key)
        try writer.db.execute("BEGIN IMMEDIATE")
        try writer.db.run("INSERT INTO sender_mark VALUES ('half', 1, 1)")
        try backUp()
        try writer.db.execute("COMMIT")
        let set = try BackupSet(at: drive), new = root.appendingPathComponent("n")
        _ = try Restorer(set, key: key).restore(set.snapshots()[0], to: new)
        XCTAssertEqual(try Archive.open(at: new, key: key).marks(), [:], "only finished work is backed up")
    }
}

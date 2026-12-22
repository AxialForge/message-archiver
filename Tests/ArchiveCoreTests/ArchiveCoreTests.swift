import ArchiveTestSupport
import Foundation
import XCTest
@testable import ArchiveCore

final class ArchiveCoreTests: XCTestCase {
    private var root: URL!
    private var fixture: Fixture!
    private var archive: Archive!
    private var key: MasterKey!
    private let maya = "+12165550142", mayaMail = "maya@example.com"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        fixture = try Fixture(at: root.appendingPathComponent("home"))
        let file = root.appendingPathComponent("key")
        (archive, key) = try Archive.create(at: folder) { _ in FileKeyStore(file) }
    }

    override func tearDownWithError() throws {
        (archive, fixture) = (nil, nil)
        try FileManager.default.removeItem(at: root)
    }

    private var folder: URL { root.appendingPathComponent("archive") }
    private struct Crash: Error {}

    @discardableResult private func check(_ setup: (Importer) -> Void = { _ in }) throws -> RunSummary {
        let i = Importer(archive: archive, paths: fixture.paths)
        setup(i)
        return try i.run()
    }
    private func text(_ guid: String) throws -> String? { try archive.db.first("SELECT text FROM message WHERE guid = ?", [.text(guid)]) { $0.text(0) } ?? nil }
    private func isMarkedDeleted(_ guid: String) throws -> Bool { try archive.db.integer("SELECT deleted_seen_at IS NOT NULL FROM message WHERE guid = ?", .text(guid)) == 1 }
    private func bytes(_ n: Int, seed: Int = 7) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: ($0 &* 31) ^ ($0 >> 8) ^ seed) }) }

    // MARK: Importing

    func testImportsEveryKindOfText() throws {
        let c = try fixture.chat(maya), long = String(repeating: "é long 🎉 ", count: 40), huge = String(repeating: "x", count: 40_000)
        try fixture.message("plain", in: c, from: maya, text: "Did the brackets hold?")
        try fixture.message("body", in: c, body: "short body")
        try fixture.message("long", in: c, body: long)
        try fixture.message("huge", in: c, body: huge)
        try fixture.message("nul", in: c, text: "a\0b")
        XCTAssertEqual(try check().newMessages, 5)
        XCTAssertEqual(try text("plain"), "Did the brackets hold?")
        XCTAssertEqual(try text("body"), "short body")
        XCTAssertEqual(try text("long"), long.trimmingCharacters(in: .whitespaces))
        XCTAssertEqual(try text("huge"), huge)
        XCTAssertEqual(try text("nul"), "a\0b")
        let first = try XCTUnwrap(archive.messages(in: 1).first)
        XCTAssertEqual(first.sender, maya)
        XCTAssertEqual(first.sentAt, (780_000_060 + 978_307_200) * 1000)
    }

    func testDamagedAttributedBodyDoesNotCrash() {
        let good = Fixture_typedStream("hello")
        XCTAssertEqual(AttributedBody.text(good), "hello")
        for n in 0..<good.count { _ = AttributedBody.text(good.prefix(n)) }
        XCTAssertNil(AttributedBody.text(Data("NSString+".utf8)))
        XCTAssertNil(AttributedBody.text(Data("NSString+".utf8) + Data([0x82, 0xFF, 0xFF, 0xFF, 0xFF])))
    }
    private func Fixture_typedStream(_ s: String) -> Data {
        Data([4, 11]) + Data("streamtypedNSString".utf8) + Data([1, 0x94, 0x84, 1, 0x2B, UInt8(s.utf8.count)]) + Data(s.utf8) + Data([0x86])
    }

    func testSecondRunAddsNothing() throws {
        let c = try fixture.chat(maya)
        try fixture.message("a", in: c, text: "one")
        try fixture.attachment("A", on: "a", name: "p.jpg", data: bytes(10))
        try fixture.call("C", maya, type: 8, seconds: 60)
        try check()
        XCTAssertEqual(try check(), RunSummary())
    }

    func testIMessageAndSMSWithOnePersonShareAConversation() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "blue")
        try fixture.message("b", in: fixture.chat(maya, service: "SMS"), text: "green")
        try check()
        XCTAssertEqual(try archive.conversations().map(\.messageCount), [2])
    }

    func testMessageWithoutAChatIsKept() throws {
        try fixture.message("a", in: nil, text: "lost?")
        try check()
        XCTAssertEqual(try text("a"), "lost?")
    }

    func testReactionsAndReplies() throws {
        let c = try fixture.chat(maya)
        try fixture.message("a", in: c, text: "look")
        try fixture.message("r1", in: c, from: maya, text: "Loved “look”", reactTo: "p:0/a", reactType: 2000)
        try fixture.message("r2", in: c, text: "Reacted", reactTo: "bp:a", reactType: 2006, emoji: "🔥")
        try fixture.message("b", in: c, from: maya, text: "nice", replyTo: "a")
        try check()
        XCTAssertEqual(try archive.messages(in: 1).map(\.guid), ["a", "b"])
        XCTAssertEqual(try archive.messages(in: 1).last?.replyTo, "a")
        XCTAssertEqual(try archive.reactions(to: "a").map(\.reactEmoji), [nil, "🔥"])
        try fixture.message("r3", in: c, from: maya, text: "Removed", reactTo: "p:0/a", reactType: 3000)
        try check()
        XCTAssertEqual(try archive.reactions(to: "a").map(\.guid), ["r2"])
    }

    func testSourceIsNeverChanged() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "one")
        try fixture.db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let before = try Data(contentsOf: URL(fileURLWithPath: fixture.paths.messages))
        try check()
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: fixture.paths.messages)), before)
    }

    func testMessagesCanWriteWhileAnImportReads() throws {
        let c = try fixture.chat(maya)
        try fixture.message("a", in: c, text: "one")
        try check { i in
            i.checkpoint = { if $0 == "before commit" { try self.fixture.message("b", in: c, text: "arrived meanwhile") } }
        }
        XCTAssertNil(try text("b"))
        XCTAssertEqual(try check().newMessages, 1)
    }

    // MARK: Deleting, editing, unsending

    func testDeletedMessagesStay() throws {
        let c = try fixture.chat(maya)
        try fixture.message("a", in: c, text: "one")
        try fixture.message("b", in: c, text: "two")
        try check()
        try fixture.moveToRecentlyDeleted("a")
        try check()
        XCTAssertTrue(try isMarkedDeleted("a"))
        try fixture.deleteForGood("a")
        try check()
        XCTAssertEqual(try text("a"), "one")
        XCTAssertTrue(try isMarkedDeleted("a"))
        XCTAssertFalse(try isMarkedDeleted("b"))
        XCTAssertEqual(try archive.status().deletedButKept, 1)
    }

    func testRecentlyDeletedMessagesAreRescued() throws {
        let c = try fixture.chat(maya)
        try fixture.message("a", in: c, text: "deleted before the first run")
        try fixture.moveToRecentlyDeleted("a")
        try check()
        XCTAssertEqual(try archive.messages(in: 1).map(\.text), ["deleted before the first run"])
        XCTAssertTrue(try isMarkedDeleted("a"))
    }

    func testDeletionMarkIsRemovedWhenAMessageReturns() throws {
        let c = try fixture.chat(maya)
        try fixture.message("a", in: c, text: "one")
        try fixture.message("b", in: c, text: "two")
        try check()
        try fixture.deleteForGood("a")
        try check()
        try fixture.message("a", in: c, text: "one")
        XCTAssertEqual(try check().newMessages, 0)
        XCTAssertFalse(try isMarkedDeleted("a"))
    }

    func testEmptySourceMarksNothing() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "one")
        try check()
        try fixture.deleteForGood("a")
        XCTAssertEqual(try check().notes.count, 1)
        XCTAssertFalse(try isMarkedDeleted("a"))
    }

    func testEditsKeepOldVersionsAndUnsendingKeepsText() throws {
        let c = try fixture.chat(maya)
        try fixture.message("a", in: c, from: maya, text: "dinner at 7")
        try check()
        try fixture.edit("a", to: "dinner at 7:30")
        XCTAssertEqual(try check().changedMessages, 1)
        try fixture.unsend("a")
        try check()
        let m = try XCTUnwrap(archive.messages(in: 1).first)
        XCTAssertEqual(m.text, "dinner at 7:30")
        XCTAssertNotNil(m.editedAt)
        XCTAssertNotNil(m.unsentAt)
        XCTAssertEqual(try archive.versions(of: m.id).map(\.text), ["dinner at 7"])
        XCTAssertTrue(try archive.search("7:30").count == 1 && archive.search("unsent").isEmpty)
    }

    func testArchiveRefusesDeletes() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "one")
        try check()
        XCTAssertThrowsError(try archive.db.execute("DELETE FROM message"))
        XCTAssertEqual(try text("a"), "one")
    }

    // MARK: Media

    func testMissingMediaIsRetriedAndExpiredMediaStays() throws {
        try fixture.message("a", in: fixture.chat(maya), from: maya)
        let url = try fixture.attachment("A", on: "a", name: "Audio Message.caf", data: nil)
        XCTAssertEqual(try check().missingMedia, 1)
        XCTAssertEqual(try archive.missingAttachments().map(\.name), ["Audio Message.caf"])
        try bytes(5000).write(to: url)
        let second = try check()
        XCTAssertEqual([second.newMedia, second.missingMedia], [1, 0])
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(try check().missingMedia, 0)
        let file = try XCTUnwrap(archive.attachments(for: "a").first?.files.first)
        var read = Data()
        try archive.media.read(file.sha256) { read += $0 }
        XCTAssertEqual(read, bytes(5000))
    }

    func testSameFileIsStoredOnceAndBundlesAreKeptWhole() throws {
        let c = try fixture.chat(maya)
        for g in ["a", "b", "c"] { try fixture.message(g, in: c, text: g) }
        try fixture.attachment("A", on: "a", name: "p.jpg", data: bytes(100))
        try fixture.attachment("B", on: "b", name: "copy.jpg", data: bytes(100))
        let bundle = try fixture.attachment("C", on: "c", name: "Notes.pages", data: nil)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Data"), withIntermediateDirectories: true)
        try bytes(5, seed: 1).write(to: bundle.appendingPathComponent("index"))
        try bytes(6, seed: 2).write(to: bundle.appendingPathComponent("Data/one"))
        XCTAssertEqual(try check().newMedia, 3)
        XCTAssertEqual(try archive.status().mediaFiles, 3)
        XCTAssertEqual(try archive.attachments(for: "c").first?.files.map(\.path), ["Data/one", "index"])
        let out = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        XCTAssertEqual(try archive.exportMedia(to: out), 4)
    }

    func testExportedNamesCannotEscapeTheFolder() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "x")
        try fixture.attachment("A", on: "a", name: "../../evil.sh", data: bytes(3))
        try check()
        let out = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        _ = try archive.exportMedia(to: out)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), ["1-.._.._evil.sh"])
    }

    func testMediaRoundTripAtChunkEdges() throws {
        let mib = MediaStore.chunk
        for n in [0, 1, mib - 1, mib, mib + 1, 2 * mib, 2 * mib + 17] {
            let url = root.appendingPathComponent("f\(n)")
            try bytes(n).write(to: url)
            let stored = try archive.media.store(url)
            XCTAssertEqual(stored.size, Int64(n))
            var read = Data()
            try archive.media.read(stored.sha256) { read += $0 }
            XCTAssertEqual(read, bytes(n), "\(n) bytes")
        }
    }

    func testDamageToMediaIsDetected() throws {
        let url = root.appendingPathComponent("f"), mib = MediaStore.chunk
        try bytes(2 * mib + 5).write(to: url)
        let sha = try archive.media.store(url).sha256, stored = archive.media.url(for: sha), good = try Data(contentsOf: stored)
        var flipped = good; flipped[5000] ^= 1
        let cut = good.prefix(40 + mib + 16), a = good[40..<(40 + mib + 16)], b = good[(40 + mib + 16)..<(40 + 2 * (mib + 16))]
        let swapped = good.prefix(40) + b + a + good.suffix(from: 40 + 2 * (mib + 16))
        for bad in [flipped, Data(cut), swapped, Data(good.prefix(10)), Data()] {
            try bad.write(to: stored)
            XCTAssertThrowsError(try archive.media.read(sha) { _ in })
        }
        try good.write(to: stored)
        XCTAssertNoThrow(try archive.media.read(sha) { _ in })
    }

    // MARK: Crashes and bad sources

    func testCrashAtAnyPointLosesNothing() throws {
        let c = try fixture.chat(maya)
        for i in 0..<5 {
            try fixture.message("m\(i)", in: c, text: "t\(i)")
            try fixture.attachment("A\(i)", on: "m\(i)", name: "\(i).jpg", data: bytes(50, seed: i))
        }
        XCTAssertThrowsError(try check { $0.checkpoint = { if $0 == "before commit" { throw Crash() } } })
        XCTAssertEqual(try archive.status().messages, 0)
        XCTAssertNil(try archive.status().archivedThrough)
        XCTAssertThrowsError(try check { $0.checkpoint = { if $0 == "messages saved" { throw Crash() } } })
        var files = 0
        XCTAssertThrowsError(try check { $0.checkpoint = { if $0 == "media file saved" { files += 1; if files == 3 { throw Crash() } } } })
        XCTAssertNotNil(try archive.status().lastProblem)
        XCTAssertEqual(try check().newMedia, 2)
        let s = try archive.status()
        XCTAssertEqual([s.messages, s.mediaFiles, s.missingMedia], [5, 5, 0])
        XCTAssertNil(s.lastProblem)
        XCTAssertEqual(try archive.verify(), [])
    }

    func testUnknownLayoutStopsBeforeTouchingTheArchive() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "one")
        try check()
        try fixture.db.execute("ALTER TABLE message RENAME COLUMN date TO sent_date")
        XCTAssertThrowsError(try check()) { XCTAssertEqual($0 as? ArchiveError, .unsupportedSource(missing: ["message.date"])) }
        XCTAssertEqual(try text("a"), "one")
        XCTAssertFalse(try isMarkedDeleted("a"))
    }

    func testOlderMacOSWithoutRecentlyDeletedWorks() throws {
        let old = try Fixture(at: root.appendingPathComponent("old"), recentlyDeletedTable: false)
        try old.message("a", in: old.chat(maya), text: "one")
        XCTAssertEqual(try Importer(archive: archive, paths: old.paths).run().newMessages, 1)
    }

    func testMissingDatabase() {
        XCTAssertThrowsError(try Importer(archive: archive, paths: SourcePaths(home: "/nowhere")).run()) {
            XCTAssertEqual($0 as? ArchiveError, .sourceNotFound("/nowhere/Library/Messages/chat.db"))
        }
    }

    func testLargeFilesCanWaitForPower() throws {
        let c = try fixture.chat(maya)
        for (name, size) in [("small", 100), ("large", 5000)] {
            try fixture.message(name, in: c, text: name)
            try fixture.attachment("a-" + name, on: name, name: name, data: bytes(size))
        }
        // A bundle counts as one: three files of 400 bytes are over the limit together.
        try fixture.message("bundle", in: c, text: "bundle")
        let bundle = try fixture.attachment("a-bundle", on: "bundle", name: "b.pvt", data: nil)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        for i in 0..<3 { try bytes(400, seed: i).write(to: bundle.appendingPathComponent("\(i)")) }

        let waiting = try check { $0.postpone = { $0 > 1000 } }
        XCTAssertEqual([waiting.newMedia, waiting.postponedMedia, waiting.missingMedia], [1, 2, 2])
        XCTAssertEqual(try archive.status().postponedMedia, 2)
        XCTAssertEqual(try archive.attachments(for: "bundle").first?.files, [])

        let plugged = try check()
        XCTAssertEqual([plugged.newMedia, plugged.postponedMedia, plugged.missingMedia], [2, 0, 0])
        XCTAssertEqual(try archive.attachments(for: "bundle").first?.files.count, 3)
    }

    func testAMissingFileIsNotCalledPostponed() throws {
        try fixture.message("m", in: fixture.chat(maya), text: "x")
        try fixture.attachment("a", on: "m", name: "a", data: nil)
        let s = try check { $0.postpone = { _ in true } }
        XCTAssertEqual([s.missingMedia, s.postponedMedia], [1, 0])
    }

    // MARK: Lock

    func testOnlyNeverOpensUnlocked() {
        for rule in LockRule.allCases {
            XCTAssertEqual(rule.locks(on: .launched), rule != .never)
            XCTAssertEqual(rule.locks(on: .leftMac), rule != .never)
            XCTAssertEqual(rule.locks(on: .windowClosed), rule == .closingWindow)
        }
        XCTAssertEqual(LockRule.allCases.map(\.idleLimit), [300, 60, nil, nil])
    }

    func testAMissingOrDamagedLockSettingLocks() {
        for bad in [nil, "", "0", "Never", "none"] { XCTAssertEqual(LockRule(stored: bad), .fiveMinutes) }
        for rule in LockRule.allCases { XCTAssertEqual(LockRule(stored: rule.rawValue), rule) }
    }

    func testLooserRulesAreRecognized() {
        let order: [LockRule] = [.oneMinute, .fiveMinutes, .closingWindow, .never]
        for (i, a) in order.enumerated() { for (j, b) in order.enumerated() { XCTAssertEqual(a.isLooser(than: b), i > j) } }
    }

    // MARK: Schedule

    func testAnOverdueCheckIsDue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), s = CheckSchedule(interval: 900)
        func good(_ ago: TimeInterval) -> CheckSchedule.Attempt { .init(startedAt: now - ago, succeeded: true) }
        XCTAssertTrue(s.isDue(after: nil, now: now), "never checked")
        XCTAssertFalse(s.isDue(after: good(899), now: now))
        XCTAssertTrue(s.isDue(after: good(900), now: now))
        XCTAssertTrue(s.isDue(after: good(2 * 86_400), now: now), "two days off")
        XCTAssertTrue(s.isDue(after: good(-3600), now: now), "the clock was set back")
        XCTAssertEqual(s.next(after: good(300), now: now), now + 600)
    }

    func testPausedAndManualAreNeverDue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for s in [CheckSchedule(interval: nil), CheckSchedule(interval: 60, isPaused: true)] {
            XCTAssertFalse(s.isDue(after: nil, now: now))
            XCTAssertNil(s.next(after: .init(startedAt: now - 86_400, succeeded: false), now: now))
        }
    }

    func testAFailedCheckIsRetriedSooner() {
        let now = Date(timeIntervalSince1970: 1_800_000_000), failed = CheckSchedule.Attempt(startedAt: now, succeeded: false)
        XCTAssertEqual(CheckSchedule(interval: 86_400).next(after: failed, now: now), now + 900)
        XCTAssertEqual(CheckSchedule(interval: 60).next(after: failed, now: now), now + 60)
    }

    func testLastRunFeedsTheSchedule() throws {
        XCTAssertNil(try archive.lastRun())
        try fixture.message("m", in: fixture.chat(maya), text: "x")
        try check { $0.now = { 1_000 } }
        XCTAssertEqual(try archive.lastRun(), .init(id: 1, trigger: "manual", startedAt: 1_000, status: "ok", newMessages: 1, newMedia: 0, missingMedia: 0, note: nil))
        XCTAssertThrowsError(try check { $0.checkpoint = { _ in throw Crash() } })
        XCTAssertEqual(try archive.lastRun()?.attempt.succeeded, false)
    }

    func testOnlyOneWriterAtATime() throws {
        let other = try Archive.open(at: folder, key: key), lock = try other.lock()
        XCTAssertThrowsError(try check()) { XCTAssertEqual($0 as? ArchiveError, .alreadyRunning) }
        withExtendedLifetime(lock) {}
    }

    // MARK: Merging

    func testMergeKeepsCollectingAndSplitRestores() throws {
        let phone = try fixture.chat(maya), mail = try fixture.chat(mayaMail)
        try fixture.message("a", in: phone, text: "one")
        try fixture.message("b", in: mail, text: "two")
        try fixture.message("c", in: phone, text: "three")
        try check()
        XCTAssertEqual(try archive.conversations().count, 2)
        try archive.merge(2, into: 1)
        XCTAssertEqual(try archive.messages(in: 1).map(\.text), ["one", "two", "three"])
        try fixture.message("d", in: mail, text: "four")
        try check()
        XCTAssertEqual(try archive.conversations().map(\.messageCount), [4])
        try archive.split(mayaMail)
        XCTAssertEqual(try archive.messages(in: 1).map(\.text), ["one", "three"])
        XCTAssertEqual(try archive.messages(in: 2).map(\.text), ["two", "four"])
        XCTAssertThrowsError(try archive.merge(99, into: 1))
        XCTAssertThrowsError(try archive.split("nobody"))
    }

    // MARK: Reading

    func testPagingCoversEverythingOnce() throws {
        let c = try fixture.chat(maya), mail = try fixture.chat(mayaMail)
        for i in 0..<57 { try fixture.message("m\(i)", in: i % 3 == 0 ? mail : c, text: "\(i)") }
        try check()
        try archive.merge(2, into: 1)
        var all: [String] = [], page = try archive.messages(in: 1, limit: 10)
        while !page.isEmpty {
            all = page.map(\.text) + all
            page = try archive.messages(in: 1, before: page[0].cursor, limit: 10)
        }
        XCTAssertEqual(all, (0..<57).map(String.init))
    }

    func testPagingForwardCoversEverythingOnce() throws {
        let c = try fixture.chat(maya), mail = try fixture.chat(mayaMail)
        for i in 0..<57 { try fixture.message("m\(i)", in: i % 3 == 0 ? mail : c, text: "\(i)") }
        try check()
        try archive.merge(2, into: 1)
        let first = try XCTUnwrap(archive.message(guid: "m0"))
        var all = [first], page = try archive.messages(in: 1, after: first.cursor, limit: 10)
        while let last = page.last {
            all += page
            page = try archive.messages(in: 1, after: last.cursor, limit: 10)
        }
        XCTAssertEqual(all.map(\.text), (0..<57).map(String.init))
        XCTAssertNil(try archive.message(guid: "nothing"))
    }

    func testMediaListAndDetailsFollowAMerge() throws {
        let c = try fixture.chat(maya), mail = try fixture.chat(mayaMail), other = try fixture.chat("+15550001")
        for (i, chat) in [c, mail, other].enumerated() {
            try fixture.message("m\(i)", in: chat, text: "\(i)")
            try fixture.attachment("a\(i)", on: "m\(i)", name: "\(i).jpg", data: i == 1 ? nil : bytes(100, seed: i))
        }
        try fixture.message("like", in: mail, reactTo: "p:0/m1", reactType: 2000) // not counted
        try fixture.moveToRecentlyDeleted("m0")
        try check()
        try archive.merge(2, into: 1)
        XCTAssertEqual(try archive.media(in: 1).map(\.attachment.name), ["1.jpg", "0.jpg"])
        XCTAssertEqual(try archive.media(in: 1).map(\.attachment.isSaved), [false, true])
        XCTAssertEqual(try archive.media(in: 1, limit: 1, offset: 1).map(\.attachment.name), ["0.jpg"])
        let d = try archive.details(of: 1), oldest = try XCTUnwrap(archive.message(guid: "m0"))
        XCTAssertEqual(d, .init(firstMessageAt: oldest.sentAt, messages: 2, deletedButKept: 1, addresses: [maya, mayaMail]))
    }

    func testSorting() throws {
        try fixture.message("a", in: fixture.chat("+15550002"), text: "x")
        try fixture.message("b", in: fixture.chat("+15550001"), text: "x")
        try fixture.message("c", in: fixture.chat("chat9", people: ["+15550001", "+15550002"], name: "Lake", group: true), text: "x")
        try check()
        let names = ["+15550002": "Alex", "+15550001": "Zoe"]
        func order(_ s: Archive.Sort) throws -> [String] { try archive.conversations(sort: s) { names[$0] }.map { $0.addresses[0] } }
        XCTAssertEqual(try order(.recent), ["chat9", "+15550001", "+15550002"])
        XCTAssertEqual(try order(.name), ["+15550002", "chat9", "+15550001"])
        XCTAssertEqual(try order(.number), ["+15550001", "+15550002", "chat9"])
    }

    func testSearchHandlesAnyInput() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "Parking code is on the café invite")
        try check()
        XCTAssertEqual(try archive.search("park").count, 1)
        XCTAssertEqual(try archive.search("CAFE inv").count, 1)
        XCTAssertEqual(try archive.search("code missing").count, 0)
        for odd in ["", "\"", "a* OR", "NEAR(", "-", "col:x", "'; DROP TABLE message"] { XCTAssertNoThrow(try archive.search(odd)) }
    }

    func testCallsStayAfterHistoryDropsThem() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "x")
        try fixture.call("C1", maya, type: 8, seconds: 1440)
        try fixture.call("C2", maya, type: 1, seconds: 0)
        XCTAssertEqual(try check().newCalls, 2)
        try Database(path: fixture.paths.calls).execute("DELETE FROM ZCALLRECORD")
        try check()
        XCTAssertEqual(try archive.calls().map(\.kind), ["phone", "facetime-video"])
        XCTAssertEqual(try archive.calls().map(\.answered), [false, true])
        try Database(path: fixture.paths.calls).execute("DROP TABLE ZCALLRECORD")
        XCTAssertEqual(try check().notes.count, 1) // noted, not fatal
    }

    func testStatusAndGaps() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "x")
        let day: Int64 = 86_400_000
        for t in [0, day / 2, 3 * day] { try check { $0.now = { 1_000 + t } } }
        XCTAssertEqual(try archive.status().archivedThrough, 1_000 + 3 * day)
        XCTAssertEqual(try archive.gaps().map(\.from), [1_000 + day / 2])
    }

    // MARK: Encryption

    func testNothingReadableOnDisk() throws {
        let c = try fixture.chat(maya)
        try fixture.message("a", in: c, text: "SECRETWORD")
        try fixture.attachment("A", on: "a", name: "p.jpg", data: Data("SECRETPHOTO".utf8))
        try check()
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        XCTAssertTrue(files.contains("archive.db"))
        for f in files {
            guard let d = try? Data(contentsOf: folder.appendingPathComponent(f)) else { continue }
            for secret in ["SECRETWORD", "SECRETPHOTO", maya, "SQLite format 3"] { XCTAssertNil(d.range(of: Data(secret.utf8)), "\(secret) in \(f)") }
        }
    }

    func testWrongAndMissingKeys() throws {
        XCTAssertThrowsError(try Archive.open(at: folder, key: MasterKey())) { XCTAssertEqual($0 as? ArchiveError, .wrongKey) }
        XCTAssertThrowsError(try Archive.open(at: folder) { _ in FileKeyStore(self.root.appendingPathComponent("no")) }) { XCTAssertEqual($0 as? ArchiveError, .keyMissing) }
        XCTAssertThrowsError(try Archive.create(at: folder) { _ in FileKeyStore(self.root.appendingPathComponent("k2")) })
    }

    func testRecoveryKeyOpensTheArchive() throws {
        try fixture.message("a", in: fixture.chat(maya), text: "one")
        try check()
        let typed = " " + key.recoveryKey.lowercased().replacingOccurrences(of: "-", with: " ")
        let reopened = try Archive.open(at: folder, key: MasterKey(recoveryKey: typed))
        XCTAssertEqual(try reopened.messages(in: 1).map(\.text), ["one"])
        for _ in 0..<50 { let k = MasterKey(); XCTAssertEqual(try MasterKey(recoveryKey: k.recoveryKey), k) }
        var typo = Array(key.recoveryKey); typo[0] = typo[0] == "A" ? "B" : "A"
        for bad in [String(typo), "", "ABCD", key.recoveryKey + "A", "0" + key.recoveryKey.dropFirst()] { XCTAssertThrowsError(try MasterKey(recoveryKey: bad)) }
    }
}

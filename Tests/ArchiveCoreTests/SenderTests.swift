import ArchiveTestSupport
import Foundation
import XCTest
@testable import ArchiveCore

final class SenderTests: XCTestCase {
    private var root: URL!, fixture: Fixture!, archive: Archive!, key: MasterKey!
    private let maya = "+12165550142", mail = "maya@example.com", junk = "+13125550100"
    private var folder: URL { root.appendingPathComponent("archive") }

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
    private func check() throws { try Importer(archive: archive, paths: fixture.paths).run() }
    private func chat(_ id: Int64) throws -> Archive.Conversation { try XCTUnwrap(archive.conversations().first { $0.id == id }) }

    func testSenderKeys() {
        XCTAssertEqual(Set(["+12165550142", "(216) 555-0142", "1-216-555-0142"].map(Archive.senderKey)), ["2165550142"])
        XCTAssertEqual(Archive.senderKey("55544"), "55544")
        XCTAssertEqual(Archive.senderKey("Maya@Example.com"), "maya@example.com")
        // A group ID holds digits too. It must never match a phone number.
        XCTAssertEqual(Archive.senderKey("chat882165550142"), "chat882165550142")
    }

    func testCategories() {
        func c(_ mark: Bool?, _ contact: Bool, _ contacted: Bool, _ flagged: Bool) -> SenderCategory { .of(mark: mark, isContact: contact, hasContacted: contacted, isFlagged: flagged) }
        XCTAssertEqual(c(nil, false, false, false), .unknown)
        XCTAssertEqual(c(nil, false, false, true), .spam)
        XCTAssertEqual(c(nil, true, false, true), .known, "a contact is never filed as spam by itself")
        XCTAssertEqual(c(nil, false, true, true), .known)
        XCTAssertEqual(c(true, true, true, false), .spam, "the user decides")
        XCTAssertEqual(c(false, false, false, true), .known)
    }

    func testAppleFilterAndRepliesAreRead() throws {
        let a = try fixture.chat(maya), b = try fixture.chat(junk), sms = try fixture.chat(junk, service: "SMS")
        try fixture.message("1", in: a, text: "hi")
        try fixture.message("2", in: b, from: junk, text: "win")
        try fixture.message("3", in: sms, from: junk, text: "win again")
        try fixture.set("is_filtered", .int(2), onChat: b)
        try check()
        XCTAssertEqual([try chat(1).isFlagged, try chat(1).hasReplied], [false, true])
        XCTAssertEqual([try chat(2).isFlagged, try chat(2).hasReplied], [true, false], "flagged although its SMS half is not")
        try fixture.set("is_filtered", .int(1), onChat: b)
        try check()
        XCTAssertFalse(try chat(2).isFlagged, "1 only means unknown sender")
    }

    func testOlderDatabasesWithoutFilterColumnsWork() throws {
        try fixture.message("1", in: fixture.chat(maya), text: "hi")
        try fixture.db.execute("ALTER TABLE chat DROP COLUMN is_filtered; ALTER TABLE chat DROP COLUMN is_blackholed")
        try check()
        XCTAssertFalse(try chat(1).isFlagged)
    }

    func testMarksCoverEverySpellingAndCanBeUndone() throws {
        try fixture.message("1", in: fixture.chat(junk), from: junk, text: "win")
        try check()
        XCTAssertNil(try chat(1).mark)
        try archive.mark(["(312) 555-0100"], spam: true)
        XCTAssertEqual(try chat(1).mark, true)
        try archive.mark([junk], spam: false)
        XCTAssertEqual(try chat(1).mark, false)
        try check()
        XCTAssertEqual(try chat(1).mark, false, "a check does not touch marks")
        try archive.mark([junk], spam: nil)
        XCTAssertNil(try chat(1).mark)
    }

    func testCallFieldsAndFlags() throws {
        try fixture.call("a", maya, type: 1, seconds: 60)
        try fixture.call("b", junk, type: 1, seconds: 0)
        try fixture.call("c", "+13125550101", type: 1, seconds: 0)
        try fixture.set("ZLOCATION", .text("Cleveland, OH"), onCall: "a")
        try fixture.set("ZNAME", .text("Spam Risk"), onCall: "b")
        try fixture.set("ZJUNKCONFIDENCE", .int(2), onCall: "c")
        try fixture.message("1", in: fixture.chat(maya), text: "x")
        try check()
        let calls = try archive.calls()
        XCTAssertEqual(calls.map(\.isFlagged), [true, true, false])
        XCTAssertEqual(calls.last?.fields["ZLOCATION"], "Cleveland, OH")
        let fields = Dictionary(uniqueKeysWithValues: try archive.callFields().map { ($0.name, $0.count) })
        XCTAssertEqual([fields["ZLOCATION"], fields["ZNAME"], fields["ZADDRESS"], fields["ZREAD"]], [1, 1, 3, nil])
    }

    func testMergeSuggestions() throws {
        for (i, a) in [maya, mail, junk, "2165550199", "+12165550199"].enumerated() { try fixture.message("\(i)", in: fixture.chat(a), text: "x") }
        try fixture.message("g", in: fixture.chat("chat1", people: [maya, junk], group: true), text: "x")
        try check()
        let card = [Archive.senderKey(maya): "card", mail: "card"]
        func suggest() throws -> [[Int64]] { try archive.mergeSuggestions(among: archive.conversations()) { card[Archive.senderKey($0)] } }
        XCTAssertEqual(try suggest(), [[1, 2], [4, 5]])
        try archive.keepApart([2, 1])
        XCTAssertEqual(try suggest(), [[4, 5]])
        try archive.merge(5, into: 4)
        XCTAssertEqual(try suggest(), [])
        XCTAssertEqual(try archive.threads(in: 4).map(\.isMergedIn), [false, true])
        XCTAssertEqual(try archive.threads(in: 4).map(\.messages), [1, 1])
        try archive.split("+12165550199")
        XCTAssertEqual(try archive.threads(in: 4).map(\.chatKey), ["2165550199"])
    }

    /// The owner's archive was made in format 1. Opening it must add to it and lose nothing.
    func testAFormat1ArchiveIsUpgradedInPlace() throws {
        let old = root.appendingPathComponent("old")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data(#"{"format":1,"id":"X"}"#.utf8).write(to: old.appendingPathComponent("archive.json"))
        do {
            let db = try Database(path: old.appendingPathComponent("archive.db").path, key: key.derive("database").withUnsafeBytes { Data($0) })
            try db.execute(Archive.schema1 + "PRAGMA user_version = 1;")
            try db.execute("""
                INSERT INTO run (id, trigger, started_at, status) VALUES (1, 'manual', 5, 'ok');
                INSERT INTO conversation VALUES (1, 'Kept title', 1);
                INSERT INTO address VALUES ('\(maya)', 1, 1, 'Maya', 0, NULL);
                INSERT INTO message (guid, chat_key, sent_at, is_from_me, text, source_rowid, fingerprint, raw, first_run) VALUES ('m', '\(maya)', 9, 1, 'old words', 1, 1, '{}', 1);
                INSERT INTO call (source_id, address, started_at, duration, kind, outgoing, answered, raw, first_run) VALUES ('c', '\(maya)', 9, 1, 'phone', 1, 1, '{"ZREAD":1}', 1);
                """)
        }
        for _ in 0..<2 { // the second opening has nothing to upgrade
            let a = try Archive.open(at: old, key: key)
            XCTAssertEqual(try a.db.integer("PRAGMA user_version"), 3)
            XCTAssertEqual(try a.conversations().map(\.title), ["Kept title"])
            XCTAssertEqual(try a.search("old").count, 1)
            XCTAssertEqual(try a.calls().first?.fields, ["ZREAD": "1"])
            XCTAssertEqual(try a.verify(), [])
            XCTAssertEqual(try a.labels().map(\.name), ["Personal", "Work", "Services", "Security"])
        }
    }
}

import ArchiveTestSupport
import Foundation
import XCTest
@testable import ArchiveCore

final class SafetyTests: XCTestCase {
    private var root: URL!, fixture: Fixture!, archive: Archive!
    private let maya = "+12165550142"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var ms: Int64 { Int64(now.timeIntervalSince1970 * 1000) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        fixture = try Fixture(at: root.appendingPathComponent("home"))
        let file = root.appendingPathComponent("key")
        archive = try Archive.create(at: root.appendingPathComponent("archive")) { _ in FileKeyStore(file) }.archive
    }
    override func tearDownWithError() throws {
        (archive, fixture) = (nil, nil)
        try FileManager.default.removeItem(at: root)
    }
    private func check(at time: Int64? = nil) throws {
        let i = Importer(archive: archive, paths: fixture.paths)
        if let time { i.now = { time } }
        try i.run()
    }

    private var good: SafetyReport.Facts {
        .init(lastMessageAt: ms - 5_000_000, lastChangeAt: ms - 4_000_000, missingFiles: 0, lostFiles: 0, archivedThrough: ms - 60_000, lastCheckWasGood: true)
    }
    private func backup(started: TimeInterval? = -3600, verified: TimeInterval? = -1800, sameDisk: Bool = false) -> SafetyReport.Backup {
        .init(name: "Drive", startedAt: started.map { now + $0 }, verifiedAt: verified.map { now + $0 }, isOnSameDisk: sameDisk)
    }
    private func failed(_ f: SafetyReport.Facts, _ b: [SafetyReport.Backup]) -> [SafetyReport.Kind] { SafetyReport.evaluate(f, backups: b, now: now).checks.filter { !$0.passed }.map(\.kind) }

    func testEveryDoubtMeansNo() {
        XCTAssertTrue(SafetyReport.evaluate(good, backups: [backup()], now: now).isSafe)
        func facts(_ change: (inout SafetyReport.Facts) -> Void) -> SafetyReport.Facts { var f = good; change(&f); return f }
        XCTAssertEqual(failed(facts { $0.archivedThrough = nil }, [backup()]), [.archived])
        XCTAssertEqual(failed(facts { $0.lastCheckWasGood = false }, [backup()]), [.archived])
        XCTAssertEqual(failed(facts { $0.lastMessageAt = ms }, [backup()]), [.archived], "a message after the check")
        XCTAssertEqual(failed(facts { $0.archivedThrough = ms - 90_000_000 }, [backup()]), [.archived], "an old check")
        XCTAssertEqual(failed(facts { $0.archivedThrough = ms + 5000 }, [backup()]), [.archived], "the clock was changed")
        XCTAssertEqual(failed(facts { $0.missingFiles = 1 }, [backup()]), [.files])
        XCTAssertEqual(failed(facts { $0.lostFiles = 1 }, [backup()]), [.files])
        XCTAssertEqual(failed(good, []), [.backup])
        XCTAssertEqual(failed(good, [backup(sameDisk: true)]), [.backup])
        XCTAssertEqual(failed(good, [backup(started: nil)]), [.backup])
        XCTAssertEqual(failed(good, [backup(verified: nil)]), [.backup])
        XCTAssertEqual(failed(good, [backup(verified: -31 * 86_400)]), [.backup])
        XCTAssertEqual(failed(good, [backup(started: 60)]), [.backup], "a backup from the future")
    }

    func testABackupMustStartAfterTheLastChange() {
        var f = good
        f.lastChangeAt = ms - 3_600_000
        XCTAssertEqual(failed(f, [backup(started: -3600)]), [.backup], "the same moment is not after")
        XCTAssertEqual(failed(f, [backup(started: -3600.001)]), [.backup])
        XCTAssertEqual(failed(f, [backup(started: -3599.99)]), [])
        // One good place is enough, but one place has to pass everything by itself.
        XCTAssertEqual(failed(f, [backup(started: -9000), backup(started: -10)]), [])
        XCTAssertEqual(failed(f, [backup(started: -9000, verified: -10), backup(started: -10, verified: nil)]), [.backup])
    }

    func testFactsComeFromTheArchive() throws {
        let c = try fixture.chat(maya), other = try fixture.chat("+12165550111")
        try fixture.message("a", in: c, text: "one")
        try fixture.attachment("f", on: "a", name: "f.jpg", data: Data(count: 100))
        try fixture.attachment("g", on: "a", name: "g.jpg", data: nil)
        try fixture.attachment("p", on: "a", name: "p.pluginPayloadAttachment", data: nil)
        try fixture.message("z", in: other, text: "x")
        try check(at: 1_790_000_000_000)
        var f = try archive.safetyFacts(of: 1)
        XCTAssertEqual([f.missingFiles, f.lostFiles], [1, 0], "a piece of a link preview does not count")
        XCTAssertEqual(f.lastChangeAt, 1_790_000_000_000)
        XCTAssertTrue(f.lastCheckWasGood)

        // Another chat's news does not touch this one. An edit does.
        try fixture.message("z2", in: other, text: "y")
        try check(at: 1_790_000_100_000)
        XCTAssertEqual(try archive.safetyFacts(of: 1).lastChangeAt, 1_790_000_000_000)
        try fixture.edit("a", to: "two")
        try check(at: 1_790_000_200_000)
        XCTAssertEqual(try archive.safetyFacts(of: 1).lastChangeAt, 1_790_000_200_000)

        let sha = try XCTUnwrap(archive.attachments(for: "a").first { $0.name == "f.jpg" }?.files.first?.sha256)
        try FileManager.default.removeItem(at: archive.media.url(for: sha))
        f = try archive.safetyFacts(of: 1)
        XCTAssertEqual(f.lostFiles, 1)

        XCTAssertThrowsError(try { let i = Importer(archive: archive, paths: fixture.paths); i.checkpoint = { _ in throw Cancelled() }; try i.run() }())
        XCTAssertFalse(try archive.safetyFacts(of: 1).lastCheckWasGood)
    }

    // MARK: Search filters and gallery

    func testFilters() throws {
        let c = try fixture.chat(maya), s = try fixture.chat("+12165550111")
        try fixture.message("1", in: c, from: maya, text: "lake photo")
        try fixture.attachment("p", on: "1", name: "a.HEIC", mime: "image/heic", data: Data(count: 5))
        try fixture.message("2", in: c, text: "lake link https://example.com")
        try fixture.message("3", in: s, from: "+12165550111", text: "a voice")
        try fixture.attachment("v", on: "3", name: "Audio Message.caf", mime: "", data: Data(count: 6))
        try fixture.message("4", in: s, from: "+12165550111", text: "a file")
        try fixture.attachment("d", on: "4", name: "plan.pdf", mime: "application/pdf", data: Data(count: 7))
        try fixture.attachment("x", on: "4", name: "q.pluginPayloadAttachment", mime: "", data: Data(count: 8))
        try check()
        func find(_ text: String = "", _ change: (inout SearchFilter) -> Void) throws -> [String] {
            var f = SearchFilter(); change(&f)
            return try archive.search(text, f).map(\.message.guid)
        }
        XCTAssertEqual(try find { _ in }, [], "nothing asked, nothing found")
        XCTAssertEqual(try find { $0.kind = .photo }, ["1"])
        XCTAssertEqual(try find { $0.kind = .audio }, ["3"], "by its ending, without a type")
        XCTAssertEqual(try find { $0.kind = .file }, ["4"])
        XCTAssertEqual(try find { $0.kind = .link }, ["2"])
        XCTAssertEqual(try find { $0.kind = .video }, [])
        XCTAssertEqual(try find("lake") { $0.fromMe = true }, ["2"])
        XCTAssertEqual(try find("lake") { $0.senders = [maya] }, ["1"])
        XCTAssertEqual(try find { $0.senders = [] }, [])
        XCTAssertEqual(try find { $0.senders = ["' OR 1=1 --"] }, [])
        let t = try XCTUnwrap(archive.message(guid: "3")).sentAt
        XCTAssertEqual(try find { ($0.from, $0.to) = (t, t + 1) }, ["3"])
        XCTAssertEqual(try archive.senders(), ["+12165550111", maya])

        XCTAssertEqual(try archive.media(nil).map(\.attachment.name), ["plan.pdf", "Audio Message.caf", "a.HEIC"])
        XCTAssertEqual(try archive.media(.photo).map(\.conversation), [1])
        XCTAssertEqual(try archive.media(nil, without: [2]).map(\.attachment.name), ["a.HEIC"])
    }

    func testTheListSaysWhenTheLastMessageIsAFile() throws {
        let c = try fixture.chat(maya)
        try fixture.message("1", in: c, text: "\u{FFFC}")
        try check()
        XCTAssertEqual(try archive.conversations()[0].preview, "")
        try fixture.message("2", in: c, text: "\u{FFFC}")
        try fixture.attachment("a", on: "2", name: "a.jpg", data: Data(count: 3))
        try check()
        XCTAssertEqual(try archive.conversations()[0].preview, "Attachment")
    }

    // MARK: Exporting everything

    func testExportEverything() throws {
        let out = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try fixture.message("1", in: fixture.chat(maya, name: "Same"), from: maya, text: "one")
        try fixture.message("2", in: fixture.chat("+12165550111", name: "Same"), text: "two")
        try fixture.message("3", in: fixture.chat("+13125550100", name: "<Spam>"), text: "three")
        try fixture.call("c", maya, type: 1, seconds: 61)
        try fixture.call("d", "+13125550100", type: 1, seconds: 0)
        try fixture.set("ZNAME", .text("=HYPERLINK(\"x\")"), onCall: "d")
        try check()
        for format in ExportOptions.Format.allCases {
            var o = ExportOptions()
            o.format = format
            let r = try ArchiveExporter(archive: archive, options: o, skip: [3]) { $0 == self.maya ? "Maya, \"M\"" : nil }.run(into: out)
            XCTAssertEqual(r.messages, 2)
            let folders = try FileManager.default.contentsOfDirectory(atPath: r.folder.path).sorted()
            XCTAssertEqual(folders, (format == .webPage ? ["Same", "Same 2", "calls.csv", "index.html"] : ["Same", "Same 2", "calls.csv"]))
            let csv = try String(contentsOf: r.folder.appendingPathComponent("calls.csv"), encoding: .utf8)
            XCTAssertFalse(csv.contains("555"), "no numbers unless asked for")
            XCTAssertTrue(csv.contains("\"Maya, \"\"M\"\"\",phone,incoming,61,answered"))
            if format == .webPage {
                let index = try String(contentsOf: r.file, encoding: .utf8)
                XCTAssertTrue(index.contains("href=\"Same%202/index.html\""))
                XCTAssertFalse(index.contains("Spam"))
            }
        }
        var o = ExportOptions()
        o.includesAddresses = true
        let csv = try String(contentsOf: ArchiveExporter(archive: archive, options: o).run(into: out).folder.appendingPathComponent("calls.csv"), encoding: .utf8)
        XCTAssertTrue(csv.contains(",+13125550100,"))
        XCTAssertTrue(csv.contains("\"'=HYPERLINK"), "a caller's name must not run as a formula")
        let before = try FileManager.default.contentsOfDirectory(atPath: out.path).count
        let e = ArchiveExporter(archive: archive, options: o)
        var asked = 0
        e.isCancelled = { asked += 1; return asked > 3 }
        XCTAssertThrowsError(try e.run(into: out))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).count, before, "nothing is left behind")
    }

    func testUnnamedPeopleKeepOneNumberEverywhere() throws {
        let out = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try fixture.message("1", in: fixture.chat(maya), from: maya, text: "from maya")
        try fixture.message("2", in: fixture.chat("+12165550111"), from: "+12165550111", text: "from sam")
        let g = try fixture.chat("chat7", people: [maya, "+12165550111"], group: true)
        try fixture.message("3", in: g, from: "+12165550111", text: "sam again")
        try fixture.call("c", "(216) 555-0111", type: 1, seconds: 61)
        try check()
        var o = ExportOptions()
        o.format = .json
        let r = try ArchiveExporter(archive: archive, options: o).run(into: out)
        var who: [String: Set<String>] = [:]
        for f in try FileManager.default.subpathsOfDirectory(atPath: r.folder.path) where f.hasSuffix(".json") {
            let o = try JSONSerialization.jsonObject(with: Data(contentsOf: r.folder.appendingPathComponent(f))) as? [String: Any]
            for m in o?["messages"] as? [[String: Any]] ?? [] { who[m["from"] as? String ?? "", default: []].insert(m["text"] as? String ?? "") }
        }
        XCTAssertEqual(Set(who.values), [["from maya"], ["from sam", "sam again"]])
        let sam = try XCTUnwrap(who.first { $0.value.contains("from sam") }?.key)
        XCTAssertTrue(try String(contentsOf: r.folder.appendingPathComponent("calls.csv"), encoding: .utf8).contains("," + sam + ",phone"))
    }

    // MARK: New versions

    func testNewVersions() {
        func read(_ tag: String, url: String = "https://github.com/AxialForge/message-archiver/releases/tag/v1", more: String = "", current: String = "0.9.0") -> String? {
            NewVersion.read(Data(#"{"tag_name":"\#(tag)","html_url":"\#(url)"\#(more)}"#.utf8), current: current)?.version
        }
        XCTAssertEqual(read("v0.10.0"), "0.10.0", "ten is more than nine")
        XCTAssertEqual(read("v1.0"), "1.0")
        for tag in ["v0.9.0", "v0.9", "0.8.9", "v1.0-beta", "latest", "", "v1..2", "v99999999.0"] { XCTAssertNil(read(tag), tag) }
        XCTAssertNil(read("v2.0", url: "https://evil.example/message-archiver"))
        XCTAssertNil(read("v2.0", url: "https://github.com/AxialForge/message-archiver.evil/releases/"))
        XCTAssertNil(read("v2.0", more: #","prerelease":true"#))
        XCTAssertNil(NewVersion.read(Data("<html>".utf8), current: "0.9.0"))
    }
}

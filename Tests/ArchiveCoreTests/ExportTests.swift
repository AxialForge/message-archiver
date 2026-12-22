import ArchiveTestSupport
import Foundation
import XCTest
@testable import ArchiveCore
#if canImport(PDFKit)
import PDFKit
#endif

final class ExportTests: XCTestCase {
    private var root: URL!, out: URL!, fixture: Fixture!, archive: Archive!
    private let maya = "+12165550142", sam = "+12165550111"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        out = root.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        fixture = try Fixture(at: root.appendingPathComponent("home"))
        let key = root.appendingPathComponent("key")
        archive = try Archive.create(at: root.appendingPathComponent("archive")) { _ in FileKeyStore(key) }.archive
    }

    override func tearDownWithError() throws {
        (archive, fixture) = (nil, nil)
        try FileManager.default.removeItem(at: root)
    }

    private func export(_ format: ExportOptions.Format, names: [String: String] = [:], _ change: (inout ExportOptions) -> Void = { _ in },
                        setup: (ConversationExporter) -> Void = { _ in }) throws -> ConversationExporter.Result {
        var o = ExportOptions()
        o.format = format
        change(&o)
        let e = ConversationExporter(archive: archive, conversation: 1, options: o) { names[$0] }
        setup(e)
        return try e.run(into: out)
    }
    private func check() throws { try Importer(archive: archive, paths: fixture.paths).run() }
    private func text(_ r: ConversationExporter.Result) throws -> String { try String(contentsOf: r.file, encoding: .utf8) }
    private func messages(_ r: ConversationExporter.Result) throws -> [[String: Any]] {
        let o = try JSONSerialization.jsonObject(with: Data(contentsOf: r.file)) as? [String: Any]
        return try XCTUnwrap(o?["messages"] as? [[String: Any]])
    }

    func testMessagesCannotBecomeCode() throws {
        let c = try fixture.chat(maya, name: "<b>Maya</b>")
        try fixture.message("a", in: c, from: maya, text: "<script>alert('x')</script> & \"quotes\"")
        try fixture.message("b", in: c, from: maya, text: "see https://example.com/?a=1&b=\"><img src=x> and javascript:alert(1)")
        try fixture.attachment("f", on: "b", name: "\"><script>.txt", mime: "text/plain", data: Data("hi".utf8))
        try check()
        let html = try text(export(.webPage))
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<img src=x"))
        XCTAssertFalse(html.contains("<b>Maya"))
        XCTAssertFalse(html.contains("href=\"javascript"))
        XCTAssertTrue(html.contains("&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt; &amp; &quot;quotes&quot;"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com/?a=1&amp;b=\" rel="))
        XCTAssertTrue(html.contains("default-src 'none'"))
    }

    func testLinksStopBeforePunctuation() {
        XCTAssertEqual(WebPageWriter.linked("(https://a.com/b). 🎉 HTTP://c.org!"),
                       "(<a href=\"https://a.com/b\" rel=\"noreferrer noopener\">https://a.com/b</a>). 🎉 <a href=\"HTTP://c.org\" rel=\"noreferrer noopener\">HTTP://c.org</a>!")
        XCTAssertEqual(WebPageWriter.linked("http:// nothing"), "http:// nothing")
    }

    func testMediaIsWrittenAndLinked() throws {
        let c = try fixture.chat(maya, name: "Maya"), data = Data((0..<3000).map { UInt8($0 & 255) })
        try fixture.message("a", in: c, text: "x")
        try fixture.attachment("1", on: "a", name: "../../a #1?.pdf", mime: "application/pdf", data: data)
        try fixture.attachment("2", on: "a", name: "gone.mov", mime: "video/quicktime", data: nil)
        try check()
        var written: [URL] = []
        let r = try export(.webPage) { $0.didWriteFile = { written.append($0) } }
        XCTAssertEqual([r.messages, r.mediaFiles, r.missingFiles], [1, 1, 1])
        let files = try FileManager.default.contentsOfDirectory(at: r.folder.appendingPathComponent("media"), includingPropertiesForKeys: nil)
        XCTAssertEqual(files.map(\.lastPathComponent), ["1-.._.._a #1?.pdf"])
        XCTAssertEqual(try Data(contentsOf: files[0]), data)
        XCTAssertEqual(written.count, 1)
        let html = try text(r)
        XCTAssertTrue(html.contains("href=\"media/1-.._.._a%20%231%3F.pdf\""))
        XCTAssertTrue(html.contains("gone.mov, not in the archive yet"))

        let without = try export(.webPage) { $0.includesMedia = false }
        XCTAssertFalse(FileManager.default.fileExists(atPath: without.folder.appendingPathComponent("media").path))
        XCTAssertTrue(try text(without).contains("left out of this export"))
    }

    func testNumbersStayOutUnlessAskedFor() throws {
        let c = try fixture.chat("chat1", people: [maya, sam], group: true)
        try fixture.message("a", in: c, from: maya, text: "hello")
        try fixture.message("b", in: c, from: sam, text: "hi")
        try fixture.message("c", in: c, from: sam, reactTo: "p:0/a", reactType: 2001)
        try check()
        for format in [ExportOptions.Format.webPage, .json] {
            let r = try export(format, names: [maya: "Maya"]), all = try text(r) + r.folder.path
            XCTAssertFalse(all.contains("216555"), "\(format)")
            XCTAssertTrue(all.contains("Maya") && all.contains("Person 1"))
            XCTAssertTrue(try text(export(format, names: [maya: "Maya"]) { $0.includesAddresses = true }).contains(sam))
        }
        XCTAssertNil(try messages(export(.json))[0]["original"])
        XCTAssertNotNil(try messages(export(.json) { $0.includesAddresses = true })[0]["original"])
    }

    func testATitledChatNamesItsOnePerson() throws {
        try fixture.message("a", in: fixture.chat(maya, name: "Maya Torres"), from: maya, text: "hi")
        try check()
        XCTAssertEqual(try messages(export(.json))[0]["from"] as? String, "Maya Torres")
        let html = try text(export(.webPage))
        XCTAssertTrue(html.contains("With Maya Torres"))
        XCTAssertFalse(html.contains("Person 1") || html.contains("216555"))
    }

    func testDeletedItemsLeaveNoTrace() throws {
        let c = try fixture.chat(maya, name: "Maya")
        try fixture.message("keep", in: c, from: maya, text: "visible")
        try fixture.message("secret", in: c, from: maya, text: "deleted words")
        try fixture.message("unsent", in: c, from: maya, text: "unsent words")
        try fixture.message("reply", in: c, text: "ok", replyTo: "secret")
        try check()
        try fixture.moveToRecentlyDeleted("secret")
        try fixture.unsend("unsent")
        try check()
        for format in [ExportOptions.Format.webPage, .json] {
            let r = try export(format) { $0.includesDeleted = false }, all = try text(r)
            XCTAssertEqual(r.messages, 2)
            XCTAssertFalse(all.contains("deleted words") || all.contains("unsent words"), "\(format)")
            XCTAssertTrue(all.contains("left out"), "it says so")
            let full = try text(export(format))
            XCTAssertTrue(full.contains("deleted words") && full.contains("unsent words"))
        }
    }

    func testDatesAndEstimate() throws {
        let c = try fixture.chat(maya, name: "Maya")
        for i in 0..<450 { try fixture.message("m\(i)", in: c, text: "\(i)") }
        try fixture.attachment("a", on: "m5", name: "a", data: Data(count: 10))
        try check()
        let times = try archive.messages(in: 1, limit: 1000).map(\.sentAt)
        let r = try export(.json) { ($0.from, $0.to) = (times[5], times[300]) }
        XCTAssertEqual(try messages(r).map { $0["text"] as? String }, (5..<300).map(String.init))
        var o = ExportOptions()
        XCTAssertEqual(try archive.exportEstimate(of: 1, o), .init(messages: 450, mediaFiles: 1, mediaBytes: 10))
        (o.from, o.to) = (times[6], times[300])
        XCTAssertEqual(try archive.exportEstimate(of: 1, o), .init(messages: 294, mediaFiles: 0, mediaBytes: 0))
        XCTAssertEqual(try export(.webPage).messages, 450)
    }

    func testNothingIsOverwrittenAndCancelCleansUp() throws {
        try fixture.message("a", in: fixture.chat(maya, name: "a/b"), text: "x")
        try check()
        let mine = out.appendingPathComponent("a_b")
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine.appendingPathComponent("index.html"))
        XCTAssertEqual(try export(.webPage).folder.lastPathComponent, "a_b 2")
        XCTAssertEqual(try export(.webPage).folder.lastPathComponent, "a_b 3")
        XCTAssertEqual(try String(contentsOf: mine.appendingPathComponent("index.html"), encoding: .utf8), "mine")
        XCTAssertThrowsError(try export(.webPage) { $0.isCancelled = { true } }) { XCTAssertTrue($0 is ConversationExporter.Cancelled) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted(), ["a_b", "a_b 2", "a_b 3"])
    }

    func testJSONKeepsEarlierVersionsAndReactions() throws {
        let c = try fixture.chat(maya, name: "Maya")
        try fixture.message("a", in: c, text: "first")
        try fixture.message("r", in: c, from: maya, reactTo: "p:0/a", reactType: 2000)
        try check()
        try fixture.edit("a", to: "second")
        try check()
        let m = try messages(export(.json))
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(m[0]["text"] as? String, "second")
        XCTAssertEqual((m[0]["earlier_versions"] as? [[String: Any]])?.first?["text"] as? String, "first")
        XCTAssertEqual((m[0]["reactions"] as? [[String: Any]])?.first?["reaction"] as? String, "❤️")
    }

    func testLinkPreviewPartsAreLeftOutOfPagesAndCounts() throws {
        try fixture.message("a", in: fixture.chat(maya, name: "Maya"), text: "https://example.com")
        try fixture.attachment("1", on: "a", name: "X1.pluginPayloadAttachment", mime: "", data: Data(count: 50))
        try check()
        var o = ExportOptions()
        XCTAssertEqual(try archive.exportEstimate(of: 1, o).mediaFiles, 0)
        XCTAssertEqual(try export(.webPage).mediaFiles, 0)
        XCTAssertEqual(try archive.media(in: 1).count, 0)
        o.format = .json
        XCTAssertEqual(try archive.exportEstimate(of: 1, o).mediaFiles, 1, "JSON keeps everything")
        XCTAssertEqual(try export(.json).mediaFiles, 1)
    }

    func testSafeNames() {
        XCTAssertEqual(Archive.safeName("../../etc/passwd"), "_.._.._etc_passwd")
        XCTAssertEqual(Archive.safeName(".hidden"), "_.hidden")
        XCTAssertEqual(Archive.safeName("photo\u{202E}gpj.exe"), "photo_gpj.exe")
        XCTAssertEqual(Archive.safeName(" \n"), "_")
        XCTAssertEqual(Archive.safeName(""), "file")
        XCTAssertTrue(Archive.safeName(String(repeating: "x", count: 300) + ".jpg").hasSuffix("x.jpg"))
    }

    #if canImport(PDFKit)
    func testPDFHoldsEveryWord() throws {
        let c = try fixture.chat(maya, name: "Maya")
        for i in 0..<120 { try fixture.message("m\(i)", in: c, from: i % 2 == 0 ? maya : nil, text: "word\(i)x") }
        // Longer than two pages, so it has to be split.
        try fixture.message("long", in: c, from: maya, text: (0..<2500).map { "n\($0)e" }.joined(separator: " "))
        try fixture.message("emoji", in: c, text: "👩‍👩‍👧 done")
        try check()
        let r = try export(.pdf), pdf = try XCTUnwrap(PDFDocument(url: r.file))
        XCTAssertGreaterThan(pdf.pageCount, 5)
        let words = Set(try XCTUnwrap(pdf.string).split(whereSeparator: \.isWhitespace).map(String.init))
        XCTAssertEqual((0..<120).filter { !words.contains("word\($0)x") }, [])
        XCTAssertEqual((0..<2500).filter { !words.contains("n\($0)e") }, [])
        XCTAssertFalse(try XCTUnwrap(pdf.string).contains("216555"))
    }
    #endif
}

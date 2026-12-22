import ArchiveTestSupport
import Foundation
import XCTest
@testable import ArchiveCore

final class LabelTests: XCTestCase {
    private var root: URL!, fixture: Fixture!, archive: Archive!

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
    private func check() throws { try Importer(archive: archive, paths: fixture.paths).run() }

    func testAutomatedAddresses() {
        for a in ["55544", "+18335550160", "8005550199", "AMAZON", "noreply@bank.example"] { XCTAssertTrue(SenderSignal.isAutomated(a), a) }
        for a in ["+12165550142", "maya@example.com", "chat882165550142", "+448005550199", "2165550142"] { XCTAssertFalse(SenderSignal.isAutomated(a), a) }
    }

    func testSignals() {
        func s(_ a: String, _ texts: [String], _ replied: Bool = false) -> SenderSignal { .of(address: a, texts: texts, hasReplied: replied) }
        for t in ["Your verification code is 482913", "482913 is your Example code", "G-204817 is your code", "Example: new sign-in from Ohio. Not you?", "Use one-time passcode 3391 to log in", "Security code: 9921"] {
            XCTAssertEqual(s("55544", [t]), .security, t)
        }
        for t in ["Your bill of $84.20 is ready", "Your package arrives today", "Reminder: appointment Jan 6 at 8:15 AM. Reply C to confirm"] { XCTAssertEqual(s("55544", [t]), .service, t) }
        XCTAssertEqual(s("55544", ["Your code is 48291", "Sale!", "Sale!", "Sale!"]), .service, "mostly not codes")
        XCTAssertEqual(s("+12165550142", ["Door code is 4821"], true), .none, "a friend")
        XCTAssertEqual(s("+12165550142", ["Hi, is this Jordan?"]), .none)
        XCTAssertEqual(s("+12165550142", ["Big sale. Reply STOP to end"]), .service)
    }

    func testAutomaticKinds() {
        func k(contact: Bool = false, company: Bool = false, group: Bool = false, contacted: Bool = false, _ s: SenderSignal = .none) -> Archive.Label.Kind? {
            .automatic(isContact: contact, isCompany: company, isGroup: group, hasContacted: contacted, signal: s)
        }
        XCTAssertEqual(k(contact: true, .service), .personal, "a person in Contacts stays personal")
        XCTAssertEqual(k(contact: true, company: true), .services)
        XCTAssertEqual(k(contact: true, company: true, .security), .security)
        XCTAssertEqual(k(contacted: true), .personal)
        XCTAssertEqual(k(contacted: true, .service), .services, "replying C to a reminder does not make it a friend")
        XCTAssertNil(k())
        XCTAssertNil(k(group: true))
    }

    func testChoicesCoverTextsAndCallsAndCanBeUndone() throws {
        try fixture.message("1", in: fixture.chat("+12165550142"), text: "x")
        try fixture.message("2", in: fixture.chat("55544"), from: "55544", text: "Your code is 48213")
        try check()
        func c(_ id: Int64) throws -> Archive.Conversation { try XCTUnwrap(archive.conversations().first { $0.id == id }) }
        XCTAssertEqual(try c(2).signal, .security)
        let gym = try archive.addLabel(" Gym ", color: "green")
        XCTAssertEqual(try archive.labels().last?.name, "Gym")
        XCTAssertThrowsError(try archive.addLabel("gym", color: "red"))
        XCTAssertThrowsError(try archive.addLabel("  ", color: "red"))
        try archive.setLabel(gym, for: ["(216) 555-0142"])
        try check()
        XCTAssertEqual(try c(1).labelID, gym)
        XCTAssertEqual(try archive.senderLabels(), ["2165550142": gym])
        try archive.changeLabel(gym, name: "Climbing", color: "green")
        try archive.removeLabel(gym)
        XCTAssertNil(try c(1).labelID)
        try archive.removeLabel(1)
        XCTAssertEqual(try archive.labels().count, 4, "built-in ones stay")
    }
}

import ArchiveCore
import Foundation

/// Builds a made-up home folder with a Messages database and call history,
/// laid out like Apple's. Use it instead of real data, always.
public final class Fixture {
    public let home: URL
    public let db: Database
    public var paths: SourcePaths { SourcePaths(home: home.path) }
    private var clock: Int64 = 780_000_000 // seconds since 2001: September 2025

    public init(at home: URL, recentlyDeletedTable: Bool = true) throws {
        self.home = home
        let messages = home.appendingPathComponent("Library/Messages")
        let calls = home.appendingPathComponent("Library/Application Support/CallHistoryDB")
        for folder in [messages.appendingPathComponent("Attachments"), calls] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        db = try Database(path: messages.appendingPathComponent("chat.db").path)
        try db.execute("""
            PRAGMA journal_mode = WAL;
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL, text TEXT, handle_id INTEGER DEFAULT 0,
              service TEXT, attributedBody BLOB, date INTEGER, date_read INTEGER, date_delivered INTEGER, is_from_me INTEGER DEFAULT 0,
              item_type INTEGER DEFAULT 0, group_title TEXT, thread_originator_guid TEXT, associated_message_guid TEXT,
              associated_message_type INTEGER DEFAULT 0, associated_message_emoji TEXT, balloon_bundle_id TEXT,
              date_edited INTEGER DEFAULT 0, date_retracted INTEGER DEFAULT 0, message_summary_info BLOB, payload_data BLOB,
              is_sent INTEGER DEFAULT 1, is_delivered INTEGER DEFAULT 1, is_read INTEGER DEFAULT 0, error INTEGER DEFAULT 0);
            CREATE TABLE chat (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL, chat_identifier TEXT, display_name TEXT,
              is_filtered INTEGER DEFAULT 0, is_blackholed INTEGER DEFAULT 0);
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT NOT NULL, service TEXT);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER, PRIMARY KEY (chat_id, message_id));
            CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
            CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL, filename TEXT, uti TEXT, mime_type TEXT,
              transfer_name TEXT, total_bytes INTEGER);
            CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
            """)
        if recentlyDeletedTable {
            try db.execute("CREATE TABLE chat_recoverable_message_join (chat_id INTEGER, message_id INTEGER, delete_date INTEGER, ck_sync_state INTEGER)")
        }
        let callDB = try Database(path: paths.calls)
        try callDB.execute("""
            CREATE TABLE ZCALLRECORD (Z_PK INTEGER PRIMARY KEY, ZANSWERED INTEGER, ZCALLTYPE INTEGER, ZORIGINATED INTEGER, ZDATE TIMESTAMP,
              ZDURATION FLOAT, ZADDRESS VARCHAR, ZSERVICE_PROVIDER VARCHAR, ZUNIQUE_ID VARCHAR,
              ZNAME VARCHAR, ZLOCATION VARCHAR, ZISO_COUNTRY_CODE VARCHAR, ZJUNKCONFIDENCE INTEGER, ZREAD INTEGER)
            """)
    }

    private func id(_ sql: String, _ value: String) throws -> Int64 { try db.integer(sql, .text(value)) }

    @discardableResult
    public func chat(_ identifier: String, people: [String]? = nil, service: String = "iMessage", name: String = "", group: Bool = false) throws -> String {
        let guid = "\(service);\(group ? "+" : "-");\(identifier)"
        try db.run("INSERT INTO chat (guid, chat_identifier, display_name) VALUES (?,?,?)", .text(guid), .text(identifier), .text(name))
        let chat = db.lastInsertID
        for person in people ?? [identifier] {
            var handle = try id("SELECT ROWID FROM handle WHERE id = ?", person)
            if handle == 0 { try db.run("INSERT INTO handle (id, service) VALUES (?,?)", .text(person), .text(service)); handle = db.lastInsertID }
            try db.run("INSERT INTO chat_handle_join VALUES (?,?)", .int(chat), .int(handle))
        }
        return guid
    }

    /// `from` nil means sent by the owner of the Mac. `body` fills only attributedBody, as newer macOS versions do.
    public func message(_ guid: String, in chat: String?, from: String? = nil, text: String? = nil, body: String? = nil,
                        replyTo: String? = nil, reactTo: String? = nil, reactType: Int64 = 0, emoji: String? = nil) throws {
        clock += 60
        let handle = try from.map { try id("SELECT ROWID FROM handle WHERE id = ?", $0) } ?? 0
        try db.run("""
            INSERT INTO message (guid, text, attributedBody, handle_id, service, date, is_from_me, thread_originator_guid,
              associated_message_guid, associated_message_type, associated_message_emoji) VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """, .text(guid), text.map { .text($0) } ?? .null, body.map { .blob(Self.typedStream($0)) } ?? .null, .int(handle),
            .text(chat?.hasPrefix("SMS") == true ? "SMS" : "iMessage"), .int(clock * 1_000_000_000), .int(from == nil ? 1 : 0),
            replyTo.map { .text($0) } ?? .null, reactTo.map { .text($0) } ?? .null, .int(reactType), emoji.map { .text($0) } ?? .null)
        let row = db.lastInsertID
        if let chat {
            try db.run("INSERT INTO chat_message_join VALUES (?,?,?)", .int(try id("SELECT ROWID FROM chat WHERE guid = ?", chat)), .int(row), .int(clock))
        }
    }

    /// Pass `data` nil for a file that is still in iCloud.
    @discardableResult
    public func attachment(_ guid: String, on message: String, name: String, mime: String = "image/jpeg", data: Data?) throws -> URL {
        let path = "Library/Messages/Attachments/\(guid)/file-\(guid)"
        try db.run("INSERT INTO attachment (guid, filename, mime_type, transfer_name, total_bytes) VALUES (?,?,?,?,?)",
                   .text(guid), .text("~/" + path), .text(mime), .text(name), .int(Int64(data?.count ?? 0)))
        let a = db.lastInsertID
        try db.run("INSERT INTO message_attachment_join VALUES (?,?)", .int(try id("SELECT ROWID FROM message WHERE guid = ?", message)), .int(a))
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data?.write(to: url)
        return url
    }

    /// Imitates deleting in Messages: first to Recently Deleted, then for good.
    public func moveToRecentlyDeleted(_ guid: String) throws {
        try db.run("INSERT INTO chat_recoverable_message_join SELECT chat_id, message_id, ?, 1 FROM chat_message_join WHERE message_id = (SELECT ROWID FROM message WHERE guid = ?)", .int(clock), .text(guid))
        try db.run("DELETE FROM chat_message_join WHERE message_id = (SELECT ROWID FROM message WHERE guid = ?)", .text(guid))
    }

    public func deleteForGood(_ guid: String) throws {
        for table in ["chat_message_join", "chat_recoverable_message_join"] {
            try db.run("DELETE FROM \(table) WHERE message_id = (SELECT ROWID FROM message WHERE guid = ?)", .text(guid))
        }
        try db.run("DELETE FROM message WHERE guid = ?", .text(guid))
    }

    public func edit(_ guid: String, to text: String) throws {
        clock += 60
        try db.run("UPDATE message SET text = NULL, attributedBody = ?, date_edited = ? WHERE guid = ?", .blob(Self.typedStream(text)), .int(clock * 1_000_000_000), .text(guid))
    }

    public func unsend(_ guid: String) throws {
        clock += 60
        try db.run("UPDATE message SET text = NULL, attributedBody = NULL, date_retracted = ? WHERE guid = ?", .int(clock * 1_000_000_000), .text(guid))
    }

    /// Sets a field of a chat or a call, as Apple's own software would.
    public func set(_ column: String, _ value: SQLValue, onChat guid: String) throws { try db.run("UPDATE chat SET \(column) = ? WHERE guid = ?", value, .text(guid)) }
    public func set(_ column: String, _ value: SQLValue, onCall id: String) throws {
        try Database(path: paths.calls).run("UPDATE ZCALLRECORD SET \(column) = ? WHERE ZUNIQUE_ID = ?", value, .text(id))
    }

    public func call(_ id: String, _ address: String, type: Int64, seconds: Double, outgoing: Bool = false) throws {
        clock += 60
        try Database(path: paths.calls).run("INSERT INTO ZCALLRECORD (ZANSWERED, ZCALLTYPE, ZORIGINATED, ZDATE, ZDURATION, ZADDRESS, ZSERVICE_PROVIDER, ZUNIQUE_ID) VALUES (?,?,?,?,?,?,?,?)",
            .int(seconds > 0 ? 1 : 0), .int(type), .int(outgoing ? 1 : 0), .real(Double(clock)), .real(seconds), .text(address),
            .text(type == 1 ? "com.apple.Telephony" : "com.apple.FaceTime"), .text(id))
    }

    /// The part of Apple's typedstream format that wraps the text.
    static func typedStream(_ s: String) -> Data {
        let text = Data(s.utf8), n = text.count
        var size = Data([UInt8(truncatingIfNeeded: n)])
        if n >= 0x80 { size = Data([0x81, UInt8(n & 255), UInt8(n >> 8 & 255)]) }
        if n > 0x7FFF { size = Data([0x82] + (0..<4).map { UInt8(n >> (8 * $0) & 255) }) }
        var out = Data([0x04, 0x0B])
        out += Data("streamtyped".utf8)
        out += Data([0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84, 0x12])
        out += Data("NSAttributedString".utf8)
        out += Data([0x00, 0x84, 0x84, 0x08])
        out += Data("NSObject".utf8)
        out += Data([0x00, 0x85, 0x92, 0x84, 0x84, 0x84, 0x08])
        out += Data("NSString".utf8)
        out += Data([0x01, 0x94, 0x84, 0x01, 0x2B])
        out += size
        out += text
        out += Data([0x86, 0x84, 0x02, 0x69, 0x49])
        return out
    }
}

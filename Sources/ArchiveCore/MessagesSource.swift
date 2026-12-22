import Foundation

/// Reads Apple's Messages database. Opens it read-only and never writes.
///
/// The layout is undocumented. `checkLayout` stops a run before it touches the
/// archive if something essential is gone. Optional columns may come and go.
final class MessagesSource {
    let db: Database
    private var messageColumns: Set<String> = []

    static let required: [String: [String]] = [
        "message": ["guid", "text", "date", "is_from_me", "handle_id", "service"],
        "chat": ["guid", "chat_identifier", "display_name"],
        "handle": ["id"],
        "chat_message_join": ["chat_id", "message_id"],
        "chat_handle_join": ["chat_id", "handle_id"],
        "attachment": ["guid", "filename", "transfer_name", "mime_type"],
        "message_attachment_join": ["message_id", "attachment_id"],
    ]

    init(path: String) throws {
        // Without Full Disk Access, macOS may refuse the folder or hide the file.
        let folder = (path as NSString).deletingLastPathComponent
        if FileManager.default.fileExists(atPath: folder),
           (try? FileManager.default.contentsOfDirectory(atPath: folder)) == nil { throw ArchiveError.noAccess(path) }
        guard FileManager.default.fileExists(atPath: path) else { throw ArchiveError.sourceNotFound(path) }
        do {
            db = try Database(path: path, mode: .readOnly)
            // One read transaction: a consistent view that does not block Messages.
            try db.execute("BEGIN")
            _ = try db.integer("SELECT COUNT(*) FROM sqlite_master")
        } catch let e as DatabaseError where [3, 14, 23].contains(e.code & 0xFF) { // PERM, CANTOPEN, AUTH
            throw ArchiveError.noAccess(path)
        }
    }

    func checkLayout() throws {
        var missing: [String] = []
        for (table, columns) in Self.required.sorted(by: { $0.key < $1.key }) {
            let found = try db.columns(of: table)
            missing += found.isEmpty ? [table] : columns.filter { !found.contains($0) }.map { "\(table).\($0)" }
        }
        guard missing.isEmpty else { throw ArchiveError.unsupportedSource(missing: missing) }
        messageColumns = try db.columns(of: "message")
    }

    struct Chat { let rowID: Int64, key: String, displayName: String, guid: String, isGroup: Bool, handles: [String], filter: Int64, isFlagged: Bool }

    func chats() throws -> [Chat] {
        var handles: [Int64: [String]] = [:]
        try db.each("SELECT j.chat_id, h.id FROM chat_handle_join j JOIN handle h ON h.ROWID = j.handle_id ORDER BY h.id") {
            if let id = $0.text(1) { handles[$0.int(0), default: []].append(id) }
        }
        // Optional and undocumented. `is_filtered` is 0 for normal chats and 1 for unknown senders. Higher is junk.
        let columns = try db.columns(of: "chat")
        func column(_ name: String) -> String { columns.contains(name) ? "COALESCE(\(name), 0)" : "0" }
        var spam = Set<Int64>()
        if messageColumns.contains("is_spam") {
            try db.each("SELECT DISTINCT j.chat_id FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID WHERE m.is_spam = 1") { spam.insert($0.int(0)) }
        }
        return try db.rows("SELECT ROWID, chat_identifier, display_name, guid, \(column("is_filtered")), \(column("is_blackholed")) FROM chat ORDER BY ROWID") {
            let guid = $0.text(3) ?? "", identifier = $0.text(1) ?? "", people = handles[$0.int(0)] ?? []
            // iMessage and SMS threads with one person share an identifier, so
            // keying on it joins them, as the Messages app does.
            return Chat(rowID: $0.int(0), key: identifier.isEmpty ? guid : identifier, displayName: $0.text(2) ?? "",
                        guid: guid, isGroup: guid.contains(";+;") || people.count > 1, handles: people,
                        filter: $0.int(4), isFlagged: $0.int(4) > 1 || $0.int(5) == 1 || spam.contains($0.int(0)))
        }
    }

    /// message ROWID -> chat ROWID. Recently Deleted is a separate table in newer macOS versions.
    func chatLinks() throws -> (live: [Int64: Int64], recentlyDeleted: [Int64: Int64]) {
        var live: [Int64: Int64] = [:], deleted: [Int64: Int64] = [:]
        try db.each("SELECT message_id, MIN(chat_id) FROM chat_message_join GROUP BY message_id") { live[$0.int(0)] = $0.int(1) }
        if try db.columns(of: "chat_recoverable_message_join").isSuperset(of: ["chat_id", "message_id"]) {
            try db.each("SELECT message_id, MIN(chat_id) FROM chat_recoverable_message_join GROUP BY message_id") { deleted[$0.int(0)] = $0.int(1) }
        }
        return (live, deleted)
    }

    /// Cheap columns that change when a message does. Used to skip unchanged rows.
    private static let volatile = [
        "date", "date_read", "date_delivered", "date_played", "date_edited", "date_retracted", "is_sent", "is_delivered",
        "is_read", "error", "item_type", "expire_state", "associated_message_type", "cache_has_attachments",
    ]
    private static let volatileSizes = ["text", "attributedBody", "message_summary_info", "payload_data"]

    func eachSummary(_ body: (_ rowID: Int64, _ guid: String, _ fingerprint: Int64) throws -> Void) throws {
        let columns = Self.volatile.filter(messageColumns.contains)
            + Self.volatileSizes.filter(messageColumns.contains).map { "length(\($0))" }
        try db.each("SELECT ROWID, guid, \(columns.joined(separator: ", ")) FROM message ORDER BY ROWID") { row in
            guard let guid = row.text(1) else { return }
            var h = Fingerprint()
            for i in 2..<(2 + columns.count) { h.add(row.isNull(i) ? Int64.min : row.int(i)) }
            try body(row.int(0), guid, h.value)
        }
    }

    struct Message {
        let sender: String?, values: [String: SQLValue]
        func int(_ c: String) -> Int64 { if case .int(let v)? = values[c] { return v }; return 0 }
        func text(_ c: String) -> String? { if case .text(let v)? = values[c], !v.isEmpty { return v }; return nil }
        func blob(_ c: String) -> Data? { if case .blob(let v)? = values[c] { return v }; return nil }
    }

    private lazy var fullRow = Result {
        try db.prepare("SELECT h.id, m.* FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id WHERE m.ROWID = ?")
    }

    func message(rowID: Int64) throws -> Message? {
        let s = try fullRow.get()
        try s.bind([.int(rowID)])
        defer { s.reset() }
        guard try s.step() else { return nil }
        var values: [String: SQLValue] = [:]
        for i in 1..<s.columnCount { values[s.columnName(i)] = s.value(i) }
        return Message(sender: s.text(0), values: values)
    }

    struct Attachment { let guid: String, messageGUID: String, path: String?, name: String, mime: String?, uti: String?, size: Int64? }

    func attachments() throws -> [Attachment] {
        let c = try db.columns(of: "attachment")
        return try db.rows("""
            SELECT a.guid, m.guid, a.filename, a.transfer_name, a.mime_type,
              \(c.contains("uti") ? "a.uti" : "NULL"), \(c.contains("total_bytes") ? "a.total_bytes" : "NULL")
            FROM message_attachment_join j JOIN attachment a ON a.ROWID = j.attachment_id
            JOIN message m ON m.ROWID = j.message_id ORDER BY a.ROWID
            """) {
            let path = $0.text(2)
            let name = [$0.text(3), path.map { ($0 as NSString).lastPathComponent }].compactMap { $0 }.first { !$0.isEmpty } ?? "file"
            return Attachment(guid: $0.text(0) ?? "", messageGUID: $0.text(1) ?? "", path: path, name: name,
                              mime: $0.text(4), uti: $0.text(5), size: $0.optionalInt(6))
        }
    }
}

/// FNV-1a. Not for security, only to notice a change.
struct Fingerprint {
    private var h: UInt64 = 0xcbf2_9ce4_8422_2325
    mutating func add(_ v: Int64) {
        var x = UInt64(bitPattern: v)
        for _ in 0..<8 { h = (h ^ (x & 0xFF)) &* 0x100_0000_01b3; x >>= 8 }
    }
    var value: Int64 { Int64(bitPattern: h) }
}

enum AppleTime {
    static let epoch: Int64 = 978_307_200 // 2001-01-01 UTC in Unix seconds

    /// Messages stores nanoseconds since 2001, or seconds in very old rows.
    static func unixMilliseconds(_ v: Int64) -> Int64? {
        guard v > 0 else { return nil }
        return v > 100_000_000_000 ? v / 1_000_000 + epoch * 1000 : (v + epoch) * 1000
    }
}

/// `attributedBody` is an archived NSAttributedString in the old "typedstream"
/// format. Newer macOS versions often fill only this and leave `text` empty.
enum AttributedBody {
    static func text(_ data: Data?) -> String? {
        guard let data, let marker = data.range(of: Data("NSString".utf8)) else { return nil }
        let b = [UInt8](data[marker.upperBound...])
        guard let plus = b.prefix(16).firstIndex(of: 0x2B), plus + 1 < b.count else { return nil }
        var p = plus + 2, size = Int(b[plus + 1])
        let wide = size == 0x81 ? 2 : size == 0x82 ? 4 : 0
        if wide > 0 {
            guard p + wide <= b.count else { return nil }
            size = (0..<wide).reduce(0) { $0 | Int(b[p + $1]) << (8 * $1) }
            p += wide
        }
        guard p + size <= b.count else { return nil }
        return String(decoding: b[p..<(p + size)], as: UTF8.self)
    }
}

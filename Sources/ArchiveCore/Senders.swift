import Foundation

/// Sorts senders and callers. A mark by the user always wins, and a contact or anyone
/// the user has written to or called is never filed as spam by the app itself.
public enum SenderCategory: String, CaseIterable, Sendable {
    case known, unknown, spam

    public static func of(mark: Bool?, isContact: Bool, hasContacted: Bool, isFlagged: Bool) -> SenderCategory {
        if let mark { return mark ? .spam : .known }
        if isContact || hasContacted { return .known }
        return isFlagged ? .spam : .unknown
    }
}

extension Archive {
    /// One key for the many ways a number is written. Numbers compare by their last 10 digits.
    /// Short codes, names such as "AMAZON", emails and group IDs stay whole.
    public static func senderKey(_ handle: String) -> String {
        guard !handle.contains(where: \.isLetter), !handle.contains("@") else { return handle.lowercased() }
        let digits = handle.filter(\.isNumber)
        return digits.isEmpty ? handle : String(digits.suffix(10))
    }

    /// True: spam. False: the user said it is not. Applies to texts and calls alike.
    public func marks() throws -> [String: Bool] {
        Dictionary(try db.rows("SELECT sender, is_spam FROM sender_mark") { ($0.text(0) ?? "", $0.int(1) == 1) }, uniquingKeysWith: { a, _ in a })
    }

    /// Nil takes the mark away.
    public func mark(_ senders: [String], spam: Bool?) throws {
        try db.transaction {
            for sender in Set(senders.map(Self.senderKey)) {
                if let spam {
                    try db.run("INSERT INTO sender_mark (sender, is_spam, marked_at) VALUES (?1, ?2, ?3) ON CONFLICT(sender) DO UPDATE SET is_spam = ?2, marked_at = ?3",
                               .text(sender), .int(spam ? 1 : 0), .int(nowMilliseconds()))
                } else { try db.run("DELETE FROM sender_mark WHERE sender = ?", .text(sender)) }
            }
        }
    }

    // MARK: Call fields

    /// Every field Apple filled in for at least one call, with the number of calls that have it.
    public func callFields() throws -> [(name: String, count: Int)] {
        try db.rows("SELECT j.key, COUNT(*) FROM call, json_each(call.raw) j WHERE j.type NOT IN ('object', 'array') GROUP BY j.key ORDER BY COUNT(*) DESC, j.key") {
            ($0.text(0) ?? "", Int($0.int(1)))
        }
    }

    static func fields(fromRaw raw: String) -> [String: String] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return [:] }
        return object.compactMapValues { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
    }

    // MARK: Threads and merge suggestions

    /// One phone number, email or group inside a conversation.
    public struct Thread: Equatable, Sendable, Identifiable {
        public let chatKey: String, messages: Int64, firstAt, lastAt: Int64?
        /// It was merged in from another conversation, and can be sent back.
        public let isMergedIn: Bool
        public var id: String { chatKey }
    }

    public func conversation(ofAddress chatKey: String) throws -> Int64? {
        try db.first("SELECT conversation_id FROM address WHERE chat_key = ?", [.text(chatKey)]) { $0.int(0) }
    }

    public func threads(in conversation: Int64) throws -> [Thread] {
        try db.rows("SELECT chat_key, home_conversation_id <> conversation_id FROM address WHERE conversation_id = ? ORDER BY 2, chat_key", [.int(conversation)]) { a in
            let key = a.text(0) ?? ""
            return try db.first("""
                SELECT COUNT(*), MIN(NULLIF(sent_at, 0)), MAX(NULLIF(sent_at, 0)) FROM message WHERE chat_key = ? AND react_type NOT BETWEEN 2000 AND 3999
                """, [.text(key)]) {
                Thread(chatKey: key, messages: $0.int(0), firstAt: $0.optionalInt(1), lastAt: $0.optionalInt(2), isMergedIn: a.int(1) == 1)
            }!
        }
    }

    /// Conversations with one person that belong together: the same contact card, or the same
    /// number written differently. Pairs the user chose to keep apart are left out.
    public func mergeSuggestions(among list: [Conversation], contactFor: (String) -> String?) throws -> [[Int64]] {
        let apart = Set(try db.rows("SELECT a, b FROM kept_apart") { [$0.int(0), $0.int(1)] })
        var groups: [String: [Int64]] = [:]
        for c in list where !c.isGroup {
            let owners = Set(c.addresses.map { a in contactFor(a).map { "contact " + $0 } ?? "number " + Self.senderKey(a) })
            // Already a mix of people: do not guess.
            if owners.count == 1 { groups[owners.first!, default: []].append(c.id) }
        }
        return groups.values.map { $0.sorted() }.filter { ids in
            ids.count > 1 && ids.indices.contains { i in ids[(i + 1)...].contains { !apart.contains([ids[i], $0]) } }
        }.sorted { $0[0] < $1[0] }
    }

    public func keepApart(_ ids: [Int64]) throws {
        let ids = ids.sorted()
        try db.transaction {
            for (i, a) in ids.enumerated() { for b in ids[(i + 1)...] { try db.run("INSERT OR IGNORE INTO kept_apart (a, b) VALUES (?, ?)", .int(a), .int(b)) } }
        }
    }
}

extension Archive.Call {
    /// The iPhone, a blocking app or the carrier called it junk. The field names are Apple's and undocumented.
    public var isFlagged: Bool {
        func number(_ f: String) -> Double { fields[f].flatMap(Double.init) ?? 0 }
        if number("ZJUNKCONFIDENCE") > 0 || number("ZBLOCKEDBYEXTENSION") > 0 { return true }
        let name = (fields["ZNAME"] ?? "").lowercased()
        return ["spam", "scam", "telemarket", "robocall", "fraud"].contains { name.contains($0) }
    }
}

extension Archive.Attachment {
    /// A piece of a link preview. Messages stores these as files, but they mean nothing on their own.
    public var isLinkPreviewPart: Bool { name.lowercased().hasSuffix(".pluginpayloadattachment") }
}

import Foundation

// Queries that only a viewer needs.
extension Archive {
    /// One attachment with the time of its message, for a chat's media tab.
    public struct MediaItem: Equatable, Sendable, Identifiable {
        public let attachment: Attachment
        public let sentAt: Int64
        public let conversation: Int64
        public var id: Int64 { attachment.id }
    }

    /// Newest first.
    public func media(in conversation: Int64, limit: Int = 200, offset: Int = 0) throws -> [MediaItem] {
        try media(where: "a.conversation_id = ?", [.int(conversation)], limit: limit, offset: offset)
    }

    func media(where condition: String, _ values: [SQLValue], limit: Int, offset: Int) throws -> [MediaItem] {
        let found = try db.rows("""
            SELECT t.id, m.sent_at, a.conversation_id FROM attachment t JOIN message m ON m.guid = t.message_guid JOIN address a USING (chat_key)
            WHERE \(condition) AND t.name NOT LIKE '%.pluginPayloadAttachment' ORDER BY m.sent_at DESC, t.id DESC LIMIT \(limit) OFFSET \(offset)
            """, values) { (id: $0.int(0), sentAt: $0.int(1), conversation: $0.int(2)) }
        return try found.compactMap { row in
            try attachments("id = ?", [.int(row.id)]).first.map { MediaItem(attachment: $0, sentAt: row.sentAt, conversation: row.conversation) }
        }
    }

    public func firstMessageAt() throws -> Int64? { try db.first("SELECT MIN(sent_at) FROM message WHERE sent_at > 0") { $0.optionalInt(0) } ?? nil }

    public struct Details: Equatable, Sendable {
        public let firstMessageAt: Int64?
        public let messages, deletedButKept: Int64
        public let addresses: [String]
    }

    public func details(of conversation: Int64) throws -> Details {
        let addresses = try db.rows("SELECT chat_key FROM address WHERE conversation_id = ? ORDER BY chat_key", [.int(conversation)]) { $0.text(0) ?? "" }
        var first: Int64?, count: Int64 = 0, kept: Int64 = 0
        for key in addresses {
            // Rows without a date are stored as 0 and would read as 1970.
            if let at = try db.first("SELECT MIN(sent_at) FROM message WHERE chat_key = ? AND sent_at > 0", [.text(key)], { $0.optionalInt(0) }) ?? nil {
                first = min(first ?? at, at)
            }
            // Reactions are rows too, but nobody counts them as messages.
            count += try db.integer("SELECT COUNT(*) FROM message WHERE chat_key = ? AND react_type NOT BETWEEN 2000 AND 3999", .text(key))
            kept += try db.integer("SELECT COUNT(*) FROM message WHERE chat_key = ? AND deleted_seen_at IS NOT NULL AND react_type NOT BETWEEN 2000 AND 3999", .text(key))
        }
        return Details(firstMessageAt: first, messages: count, deletedButKept: kept, addresses: addresses)
    }
}

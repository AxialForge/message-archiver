import Foundation

/// Narrows a search. Also works without any words.
public struct SearchFilter: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case photo, video, audio, file, link }
    public var kind: Kind?
    /// Unix milliseconds. `from` is included, `to` is not.
    public var from, to: Int64?
    /// Senders as stored, from `senders()`. Nil: anyone.
    public var senders: [String]?
    public var fromMe: Bool?
    public init() {}
    public var isActive: Bool { self != SearchFilter() }

    /// The type Messages stored, or the file's ending if there is none.
    static func condition(_ kind: Kind) -> String {
        func type(_ mime: String, _ endings: [String]) -> String {
            "(t.mime LIKE '\(mime)/%' OR (COALESCE(t.mime, '') = '' AND (" + endings.map { "t.name LIKE '%.\($0)'" }.joined(separator: " OR ") + ")))"
        }
        let photo = type("image", ["heic", "heif", "jpg", "jpeg", "png", "gif", "webp", "tiff"]), video = type("video", ["mov", "mp4", "m4v"])
        let audio = type("audio", ["caf", "amr", "m4a", "mp3", "wav"])
        switch kind {
        case .photo: return photo
        case .video: return video
        case .audio: return audio
        case .file, .link: return "NOT (\(photo) OR \(video) OR \(audio)) AND t.name NOT LIKE '%.pluginPayloadAttachment'"
        }
    }
}

extension Archive {
    /// Everyone who ever sent something, as stored.
    public func senders() throws -> [String] { try db.rows("SELECT DISTINCT sender FROM message WHERE sender IS NOT NULL ORDER BY sender") { $0.text(0) ?? "" } }

    /// All words must match, and everything the filter asks for. Newest first.
    public func search(_ text: String, _ filter: SearchFilter, limit: Int = 200) throws -> [(message: Message, conversation: Int64)] {
        let words = Self.matchWords(text)
        guard words != nil || filter.isActive else { return [] }
        var conditions = ["m.react_type NOT BETWEEN 2000 AND 3999", "m.item_type = 0"], values: [SQLValue] = []
        if let words { conditions.append("m.id IN (SELECT rowid FROM message_fts WHERE message_fts MATCH ?)"); values.append(.text(words)) }
        if let from = filter.from { conditions.append("m.sent_at >= ?"); values.append(.int(from)) }
        if let to = filter.to { conditions.append("m.sent_at < ?"); values.append(.int(to)) }
        if let me = filter.fromMe { conditions.append("m.is_from_me = ?"); values.append(.int(me ? 1 : 0)) }
        if let senders = filter.senders {
            // Bound one by one: names of senders come from other people.
            conditions.append("m.is_from_me = 0 AND m.sender IN (" + senders.map { _ in "?" }.joined(separator: ",") + ")")
            values += senders.map { .text($0) }
        }
        switch filter.kind {
        case nil: break
        case .link: conditions.append("(m.text LIKE '%http://%' OR m.text LIKE '%https://%')")
        case let kind?: conditions.append("EXISTS (SELECT 1 FROM attachment t WHERE t.message_guid = m.guid AND \(SearchFilter.condition(kind)))")
        }
        return try db.rows("""
            SELECT \(Self.columns), a.conversation_id FROM message m JOIN address a USING (chat_key)
            WHERE \(conditions.joined(separator: " AND ")) ORDER BY m.sent_at DESC, m.id DESC LIMIT \(limit)
            """, values) { (Self.message($0), $0.int(20)) }
    }

    static func matchWords(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return words.isEmpty ? nil : words.joined(separator: " ") + "*"
    }

    /// Media of every chat, newest first.
    public func media(_ kind: SearchFilter.Kind?, without conversations: [Int64] = [], limit: Int = 200, offset: Int = 0) throws -> [MediaItem] {
        try media(where: "a.conversation_id NOT IN (\(conversations.map(String.init).joined(separator: ",")))" + (kind.map { " AND " + SearchFilter.condition($0) } ?? ""),
                  [], limit: limit, offset: offset)
    }
}

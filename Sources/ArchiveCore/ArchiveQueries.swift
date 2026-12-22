import Foundation

// Everything the viewer needs to read, plus merge and split.
extension Archive {
    public enum Sort: String, CaseIterable, Sendable { case recent, name, number }

    public struct Conversation: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let title: String?       // set by the user, or a group's name
        public let addresses: [String]  // the merged chat keys
        public let participants: [String]
        public let isGroup: Bool
        public let messageCount: Int64
        public let lastMessageAt: Int64
        public let preview: String
        /// Messages treats it as junk.
        public let isFlagged: Bool
        /// The user has written in it.
        public let hasReplied: Bool
        /// The user's own decision, if there is one.
        public let mark: Bool?
        /// The category the user chose.
        public let labelID: Int64?
        public let signal: SenderSignal
    }

    /// `nameFor` turns a phone number or email into a contact name. That is the
    /// app's job (Contacts framework), so the engine stays free of it.
    public func conversations(sort: Sort = .recent, nameFor: (String) -> String? = { _ in nil }) throws -> [Conversation] {
        var people: [Int64: [String]] = [:], keys: [Int64: [String]] = [:], names: [Int64: String] = [:], groups = Set<Int64>()
        try db.each("SELECT DISTINCT a.conversation_id, p.handle FROM participant p JOIN address a USING (chat_key) ORDER BY p.handle") {
            people[$0.int(0), default: []].append($0.text(1) ?? "")
        }
        // Counts and latest messages come from the (chat_key, sent_at) index.
        struct Summary { var count: Int64 = 0, at = Int64.min, preview = "", isFlagged = false, hasReplied = false, mark: Bool?, label: Int64?, signal = SenderSignal.none }
        var summaries: [Int64: Summary] = [:]
        let decided = try marks(), chosen = try senderLabels(), mine = try db.prepare("SELECT 1 FROM message WHERE chat_key = ? AND is_from_me = 1 LIMIT 1")
        let count = try db.prepare("SELECT COUNT(*) FROM message WHERE chat_key = ?")
        let last = try db.prepare("SELECT sent_at, text FROM message WHERE chat_key = ? AND react_type NOT BETWEEN 2000 AND 3999 ORDER BY sent_at DESC, source_rowid DESC LIMIT 1")
        try db.each("SELECT conversation_id, chat_key, display_name, is_group, is_flagged FROM address ORDER BY chat_key") {
            let id = $0.int(0), key = $0.text(1) ?? ""
            keys[id, default: []].append(key)
            if let n = $0.text(2), !n.isEmpty { names[id] = n }
            if $0.int(3) == 1 { groups.insert(id) }
            var s = summaries[id] ?? Summary()
            try count.bind([.text(key)])
            if try count.step() { s.count += count.int(0) }
            try last.bind([.text(key)])
            if try last.step(), last.int(0) > s.at { s.at = last.int(0); s.preview = last.text(1) ?? "" }
            if $0.int(4) == 1 { s.isFlagged = true }
            try mine.bind([.text(key)])
            if try !s.hasReplied && mine.step() { s.hasReplied = true }
            if let m = decided[Self.senderKey(key)] { s.mark = m || s.mark == true }
            s.label = s.label ?? chosen[Self.senderKey(key)]
            if $0.int(3) == 0, s.signal == .none { s.signal = try signal(for: key, hasReplied: s.hasReplied) }
            summaries[id] = s
        }
        var list: [Conversation] = []
        try db.each("SELECT id, title FROM conversation") {
            let id = $0.int(0)
            guard let s = summaries[id], s.count > 0 else { return }
            list.append(Conversation(id: id, title: $0.text(1) ?? names[id], addresses: keys[id] ?? [], participants: people[id] ?? [],
                                     isGroup: groups.contains(id), messageCount: s.count, lastMessageAt: max(s.at, 0), preview: s.preview,
                                     isFlagged: s.isFlagged, hasReplied: s.hasReplied, mark: s.mark, labelID: s.label, signal: s.signal))
        }
        func label(_ c: Conversation) -> String {
            c.title ?? (c.participants.isEmpty ? c.addresses : c.participants).map { nameFor($0) ?? $0 }.joined(separator: ", ")
        }
        switch sort {
        case .recent: return list.sorted { ($0.lastMessageAt, $1.id) > ($1.lastMessageAt, $0.id) }
        case .number: return list.sorted { ($0.addresses.first ?? "", $0.id) < ($1.addresses.first ?? "", $1.id) }
        case .name:
            return list.map { (label($0), $0) }.sorted {
                let order = $0.0.compare($1.0, options: [.caseInsensitive, .numeric, .diacriticInsensitive])
                return order == .orderedSame ? $0.1.id < $1.1.id : order == .orderedAscending
            }.map(\.1)
        }
    }

    public struct Message: Equatable, Sendable, Identifiable {
        public let id: Int64, guid: String, chatKey: String, sentAt: Int64, sender: String?, isFromMe: Bool
        public let service: String?, text: String, itemType: Int64, groupTitle: String?
        public let replyTo: String?, reactTo: String?, reactType: Int64, reactEmoji: String?
        public let deliveredAt, readAt, editedAt, unsentAt, deletedSeenAt: Int64?
        let sourceRow: Int64
        public var cursor: Cursor { Cursor(sentAt: sentAt, sourceRow: sourceRow, id: id) }
    }

    /// Marks a place in a conversation, for loading the page before it.
    public struct Cursor: Equatable, Sendable { let sentAt: Int64, sourceRow: Int64, id: Int64 }

    private static let columns = """
        m.id, m.guid, m.chat_key, m.sent_at, m.sender, m.is_from_me, m.service, m.text, m.item_type, m.group_title, m.reply_to,
        m.react_to, m.react_type, m.react_emoji, m.delivered_at, m.read_at, m.edited_at, m.unsent_at, m.deleted_seen_at, m.source_rowid
        """

    private static func message(_ r: Statement) -> Message {
        Message(id: r.int(0), guid: r.text(1) ?? "", chatKey: r.text(2) ?? "", sentAt: r.int(3), sender: r.text(4),
                isFromMe: r.int(5) == 1, service: r.text(6), text: r.text(7) ?? "", itemType: r.int(8), groupTitle: r.text(9),
                replyTo: r.text(10), reactTo: r.text(11), reactType: r.int(12), reactEmoji: r.text(13),
                deliveredAt: r.optionalInt(14), readAt: r.optionalInt(15), editedAt: r.optionalInt(16),
                unsentAt: r.optionalInt(17), deletedSeenAt: r.optionalInt(18), sourceRow: r.int(19))
    }

    /// One page, oldest first. Pass the first message's `cursor` to get the page before it.
    /// Reactions are left out: fetch them with `reactions(to:)`.
    public func messages(in conversation: Int64, before: Cursor? = nil, limit: Int = 100) throws -> [Message] {
        // One indexed query per address, then join: stays fast in very long chats.
        var page: [Message] = []
        for key in try db.rows("SELECT chat_key FROM address WHERE conversation_id = ?", [.int(conversation)], { $0.text(0) ?? "" }) {
            var values: [SQLValue] = [.text(key)], condition = ""
            if let before {
                condition = "AND m.sent_at <= ? AND (m.sent_at, m.source_rowid, m.id) < (?, ?, ?)"
                values += [.int(before.sentAt), .int(before.sentAt), .int(before.sourceRow), .int(before.id)]
            }
            page += try db.rows("""
                SELECT \(Self.columns) FROM message m WHERE m.chat_key = ? \(condition) AND m.react_type NOT BETWEEN 2000 AND 3999
                ORDER BY m.sent_at DESC, m.source_rowid DESC, m.id DESC LIMIT \(limit)
                """, values, Self.message)
        }
        page.sort { ($0.sentAt, $0.sourceRow, $0.id) < ($1.sentAt, $1.sourceRow, $1.id) }
        return Array(page.suffix(limit))
    }

    /// The page that follows `after`, oldest first. For reading on from a search result.
    public func messages(in conversation: Int64, after: Cursor, limit: Int = 100) throws -> [Message] {
        var page: [Message] = []
        for key in try db.rows("SELECT chat_key FROM address WHERE conversation_id = ?", [.int(conversation)], { $0.text(0) ?? "" }) {
            page += try db.rows("""
                SELECT \(Self.columns) FROM message m WHERE m.chat_key = ? AND m.sent_at >= ? AND (m.sent_at, m.source_rowid, m.id) > (?, ?, ?)
                AND m.react_type NOT BETWEEN 2000 AND 3999 ORDER BY m.sent_at, m.source_rowid, m.id LIMIT \(limit)
                """, [.text(key), .int(after.sentAt), .int(after.sentAt), .int(after.sourceRow), .int(after.id)], Self.message)
        }
        page.sort { ($0.sentAt, $0.sourceRow, $0.id) < ($1.sentAt, $1.sourceRow, $1.id) }
        return Array(page.prefix(limit))
    }

    public func message(guid: String) throws -> Message? {
        try db.first("SELECT \(Self.columns) FROM message m WHERE m.guid = ?", [.text(guid)], Self.message)
    }

    /// Reactions still standing on a message, one per person. Types 2000 to 2999 add one, 3000 to 3999 remove it.
    public func reactions(to guid: String) throws -> [Message] {
        var latest: [String: Message] = [:]
        for m in try db.rows("""
            SELECT \(Self.columns) FROM message m WHERE m.react_to = ? AND m.react_type BETWEEN 2000 AND 3999 ORDER BY m.sent_at, m.source_rowid
            """, [.text(guid)], Self.message) {
            latest[m.isFromMe ? "me" : m.sender ?? ""] = m.reactType < 3000 ? m : nil
        }
        return latest.values.sorted { ($0.sentAt, $0.id) < ($1.sentAt, $1.id) }
    }

    public func versions(of messageID: Int64) throws -> [(replacedAt: Int64, text: String)] {
        try db.rows("SELECT replaced_at, text FROM message_version WHERE message_id = ? ORDER BY id", [.int(messageID)]) { ($0.int(0), $0.text(1) ?? "") }
    }

    /// All words must match. The last one may be a beginning ("park" finds "parking").
    public func search(_ text: String, limit: Int = 200) throws -> [(message: Message, conversation: Int64)] {
        let words = text.split(whereSeparator: \.isWhitespace).map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        guard !words.isEmpty else { return [] }
        return try db.rows("""
            SELECT \(Self.columns), a.conversation_id FROM message_fts f JOIN message m ON m.id = f.rowid JOIN address a USING (chat_key)
            WHERE message_fts MATCH ? AND m.react_type NOT BETWEEN 2000 AND 3999 ORDER BY m.sent_at DESC LIMIT \(limit)
            """, [.text(words.joined(separator: " ") + "*")]) { (Self.message($0), $0.int(20)) }
    }

    public struct Attachment: Equatable, Sendable, Identifiable {
        public let id: Int64, messageGUID: String, name: String, mime: String?
        /// False: still in iCloud, or otherwise not on this Mac yet.
        public let isSaved: Bool
        public let problem: String?
        public let files: [File]
        public struct File: Equatable, Sendable { public let path: String, sha256: String, size: Int64 }
    }

    public func attachments(for messageGUID: String) throws -> [Attachment] { try attachments("message_guid = ?", [.text(messageGUID)]) }
    public func missingAttachments() throws -> [Attachment] { try attachments("saved_at IS NULL", []) }

    func attachments(_ condition: String, _ values: [SQLValue]) throws -> [Attachment] {
        try db.rows("SELECT id, message_guid, name, mime, saved_at IS NOT NULL, last_problem FROM attachment WHERE \(condition) ORDER BY id", values) { r in
            let files = try db.rows("SELECT path, sha256, size FROM attachment_file WHERE attachment_id = ? ORDER BY path", [.int(r.int(0))]) {
                Attachment.File(path: $0.text(0) ?? "", sha256: $0.text(1) ?? "", size: $0.int(2))
            }
            return Attachment(id: r.int(0), messageGUID: r.text(1) ?? "", name: r.text(2) ?? "", mime: r.text(3),
                              isSaved: r.int(4) == 1, problem: r.text(5), files: files)
        }
    }

    /// Writes decrypted copies as "<attachment id>-<name>". Names come from other
    /// people's messages, so path characters are removed.
    public func exportMedia(to folder: URL) throws -> Int {
        var count = 0
        for a in try attachments("saved_at IS NOT NULL", []) {
            for (n, f) in a.files.enumerated() {
                let raw = f.path.isEmpty ? a.name : "\(n)-" + (f.path as NSString).lastPathComponent
                try media.export(f.sha256, to: folder.appendingPathComponent("\(a.id)-" + Self.safeName(raw, hasPrefix: true)))
                count += 1
            }
        }
        return count
    }

    public struct Call: Equatable, Sendable, Identifiable {
        public let id: Int64, address: String?, startedAt: Int64, duration: Double, kind: String, outgoing: Bool, answered: Bool
        /// Apple's own fields, as text. See `callFields`.
        public let fields: [String: String]
    }

    public func calls(limit: Int = 500) throws -> [Call] {
        try db.rows("SELECT id, address, started_at, duration, kind, outgoing, answered, raw FROM call ORDER BY started_at DESC LIMIT \(limit)") {
            Call(id: $0.int(0), address: $0.text(1), startedAt: $0.int(2), duration: $0.double(3), kind: $0.text(4) ?? "",
                 outgoing: $0.int(5) == 1, answered: $0.int(6) == 1, fields: Self.fields(fromRaw: $0.text(7) ?? ""))
        }
    }

    // MARK: Merge and split

    /// Moves every address of `source` into `target`. Later messages follow the address.
    public func merge(_ source: Int64, into target: Int64) throws {
        try db.transaction {
            for id in [source, target] where try db.integer("SELECT COUNT(*) FROM address WHERE conversation_id = ?", .int(id)) == 0 {
                throw ArchiveError.noSuchConversation(id)
            }
            try db.run("UPDATE address SET conversation_id = ? WHERE conversation_id = ?", .int(target), .int(source))
        }
    }

    /// Sends one address back to the conversation it started in.
    public func split(_ chatKey: String) throws {
        guard try db.integer("SELECT COUNT(*) FROM address WHERE chat_key = ?", .text(chatKey)) == 1 else { throw ArchiveError.noSuchAddress(chatKey) }
        try db.run("UPDATE address SET conversation_id = home_conversation_id WHERE chat_key = ?", .text(chatKey))
    }

    /// Pass nil to go back to the group's or contact's own name.
    public func rename(_ conversation: Int64, to title: String?) throws {
        try db.run("UPDATE conversation SET title = ? WHERE id = ?", .optional(title), .int(conversation))
    }

    // MARK: Status

    public struct Status: Equatable, Sendable {
        /// `postponedMedia` is the part of `missingMedia` that waits for power.
        public let messages, mediaFiles, mediaBytes, missingMedia, postponedMedia, calls, deletedButKept: Int64
        /// Start of the last good check. Messages synced to this Mac by then are
        /// archived, apart from any missing media.
        public let archivedThrough: Int64?
        public let lastProblem: String?
    }

    public func status() throws -> Status {
        let last = try db.first("SELECT status, note FROM run WHERE status <> 'running' ORDER BY id DESC LIMIT 1") { ($0.text(0), $0.text(1)) }
        return Status(
            messages: try db.integer("SELECT COUNT(*) FROM message"),
            mediaFiles: try db.integer("SELECT COUNT(DISTINCT sha256) FROM attachment_file"),
            mediaBytes: try db.integer("SELECT COALESCE(SUM(size), 0) FROM (SELECT DISTINCT sha256, size FROM attachment_file)"),
            missingMedia: try db.integer("SELECT COUNT(*) FROM attachment WHERE saved_at IS NULL"),
            postponedMedia: try db.integer("SELECT COUNT(*) FROM attachment WHERE saved_at IS NULL AND last_problem = ?", .text(Importer.postponed)),
            calls: try db.integer("SELECT COUNT(*) FROM call"),
            deletedButKept: try db.integer("SELECT COUNT(*) FROM message WHERE deleted_seen_at IS NOT NULL"),
            archivedThrough: try db.first("SELECT started_at FROM run WHERE status = 'ok' ORDER BY id DESC LIMIT 1") { $0.int(0) },
            lastProblem: last?.0 == "ok" ? nil : last?.1 ?? last?.0)
    }

    public struct Run: Equatable, Sendable, Identifiable {
        public let id: Int64
        /// "manual", "app", "timer", "wake", "launch", "reminder" and so on.
        public let trigger: String
        public let startedAt: Int64
        /// "ok", "failed", "interrupted", or "running" (also after a crash).
        public let status: String
        public let newMessages, newMedia, missingMedia: Int64
        public let note: String?
        public var attempt: CheckSchedule.Attempt {
            .init(startedAt: Date(timeIntervalSince1970: Double(startedAt) / 1000), succeeded: status == "ok")
        }
    }

    public func lastRun() throws -> Run? { try runs(limit: 1).first }

    /// Newest first.
    public func runs(limit: Int) throws -> [Run] {
        try db.rows("SELECT id, trigger, started_at, status, new_messages, new_media, missing_media, note FROM run ORDER BY id DESC LIMIT \(limit)") {
            Run(id: $0.int(0), trigger: $0.text(1) ?? "", startedAt: $0.int(2), status: $0.text(3) ?? "",
                newMessages: $0.int(4), newMedia: $0.int(5), missingMedia: $0.int(6), note: $0.text(7))
        }
    }

    /// Stretches with no good check, when a deletion could have been missed.
    public func gaps(longerThan hours: Double = 24) throws -> [(from: Int64, to: Int64)] {
        var previous: Int64?, out: [(from: Int64, to: Int64)] = []
        try db.each("SELECT started_at, finished_at FROM run WHERE status = 'ok' ORDER BY id") {
            if let p = previous, Double($0.int(0) - p) > hours * 3_600_000 { out.append((p, $0.int(0))) }
            previous = $0.int(1)
        }
        return out
    }

    /// Checks the database and every stored file. Slow: it reads everything.
    public func verify() throws -> [String] {
        var problems = try db.rows("PRAGMA cipher_integrity_check") { $0.text(0) ?? "" }
        problems += try db.rows("PRAGMA integrity_check") { $0.text(0) ?? "" }.filter { $0 != "ok" }
        for sha in try db.rows("SELECT DISTINCT sha256 FROM attachment_file", [], { $0.text(0) ?? "" }) {
            do { try media.read(sha) { _ in } } catch { problems.append("\(error)") }
        }
        return problems
    }
}

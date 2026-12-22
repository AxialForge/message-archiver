import Foundation

/// Where the source data lives. Defaults are the current user's own files.
public struct SourcePaths: Sendable {
    public var messages: String
    public var calls: String
    public var home: String

    public init(messages: String? = nil, calls: String? = nil, home: String = NSHomeDirectory()) {
        self.home = home
        self.messages = messages ?? home + "/Library/Messages/chat.db"
        self.calls = calls ?? home + "/Library/Application Support/CallHistoryDB/CallHistory.storedata"
    }
}

public struct RunSummary: Equatable, Sendable {
    public var newMessages = 0, changedMessages = 0, newMedia = 0, newCalls = 0, missingMedia = 0
    /// The part of `missingMedia` that was left for later on purpose.
    public var postponedMedia = 0
    public var notes: [String] = []
}

/// Copies whatever is new from the Mac into the archive. Safe to run at any
/// time, any number of times, and safe to kill at any point.
public final class Importer {
    let archive: Archive
    let paths: SourcePaths
    private var db: Database { archive.db }
    /// Asked for each new file, with its size in bytes. True leaves it for a later check,
    /// for example a large file while on battery. It counts as missing until then.
    public var postpone: (Int64) -> Bool = { _ in false }
    static let postponed = "waiting for power"
    var now: () -> Int64 = nowMilliseconds
    /// Tests throw from here to imitate a crash.
    var checkpoint: (String) throws -> Void = { _ in }

    public init(archive: Archive, paths: SourcePaths = SourcePaths()) {
        self.archive = archive
        self.paths = paths
    }

    @discardableResult
    public func run(trigger: String = "manual") throws -> RunSummary {
        let lock = try archive.lock()
        defer { withExtendedLifetime(lock) {} }
        archive.media.removeLeftovers()
        try db.run("UPDATE run SET status = 'interrupted' WHERE status = 'running'")
        try db.run("INSERT INTO run (trigger, started_at, status) VALUES (?, ?, 'running')", .text(trigger), .int(now()))
        let run = db.lastInsertID
        var summary = RunSummary()
        func record(_ status: String) throws {
            try db.run("""
                UPDATE run SET status = ?, finished_at = ?, new_messages = ?, changed_messages = ?, new_media = ?,
                  new_calls = ?, missing_media = ?, note = ? WHERE id = ?
                """, .text(status), .int(now()), .int(Int64(summary.newMessages)), .int(Int64(summary.changedMessages)),
                .int(Int64(summary.newMedia)), .int(Int64(summary.newCalls)), .int(Int64(summary.missingMedia)),
                summary.notes.isEmpty ? .null : .text(summary.notes.joined(separator: "\n")), .int(run))
        }
        do {
            let attachments = try importMessages(run: run, &summary)
            try checkpoint("messages saved")
            try importMedia(attachments, &summary)
            importCalls(run: run, &summary)
            try record("ok")
            return summary
        } catch {
            summary.notes.append("\(error)")
            try? record("failed")
            throw error
        }
    }

    // MARK: Messages

    private func importMessages(run: Int64, _ summary: inout RunSummary) throws -> [MessagesSource.Attachment] {
        let source = try MessagesSource(path: paths.messages)
        try source.checkLayout()
        let chats = try source.chats(), links = try source.chatLinks()
        let keyByRow = Dictionary(chats.map { ($0.rowID, $0.key) }, uniquingKeysWith: { a, _ in a })

        struct Known { let id: Int64, fingerprint: Int64, deleted: Bool }
        var known: [String: Known] = [:]
        try db.each("SELECT guid, id, fingerprint, deleted_seen_at IS NOT NULL FROM message") {
            known[$0.text(0) ?? ""] = Known(id: $0.int(1), fingerprint: $0.int(2), deleted: $0.int(3) == 1)
        }

        // Messages, chats and deletion marks land together or not at all.
        var new = 0, changed = 0
        try db.transaction {
            for chat in chats { try save(chat) }
            // iMessage and SMS with one person share an address, so take the stronger of the two.
            var filters: [String: (filter: Int64, isFlagged: Bool)] = [:]
            for c in chats { filters[c.key] = (max(c.filter, filters[c.key]?.filter ?? 0), c.isFlagged || filters[c.key]?.isFlagged == true) }
            for (key, f) in filters {
                try db.run("UPDATE address SET apple_filter = ?1, is_flagged = ?2 WHERE chat_key = ?3 AND (apple_filter <> ?1 OR is_flagged <> ?2)",
                           .int(f.filter), .int(f.isFlagged ? 1 : 0), .text(key))
            }
            let insert = try db.prepare("""
                INSERT INTO message (guid, chat_key, sent_at, sender, is_from_me, service, text, item_type, group_title,
                  reply_to, react_to, react_type, react_emoji, balloon, delivered_at, read_at, edited_at, unsent_at,
                  deleted_seen_at, source_rowid, fingerprint, raw, first_run)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """)
            let mark = try db.prepare("UPDATE message SET deleted_seen_at = ? WHERE id = ?")
            var seen = Set<String>()
            seen.reserveCapacity(known.count)

            try source.eachSummary { rowID, guid, fingerprint in
                guard seen.insert(guid).inserted else { return }
                let liveChat = links.live[rowID].flatMap { keyByRow[$0] }
                let deletedChat = liveChat == nil ? links.recentlyDeleted[rowID].flatMap { keyByRow[$0] } : nil
                let isDeleted = deletedChat != nil
                if let old = known[guid] {
                    if old.fingerprint != fingerprint, let m = try source.message(rowID: rowID) {
                        try update(old.id, m, fingerprint: fingerprint)
                        changed += 1
                    }
                    if old.deleted != isDeleted { try mark.run([isDeleted ? .int(now()) : .null, .int(old.id)]) }
                    return
                }
                guard let m = try source.message(rowID: rowID) else { return }
                // Rarely a message has no chat at all. Keep it anyway.
                let key: String
                if let chat = liveChat ?? deletedChat { key = chat } else {
                    key = m.sender ?? "unknown"
                    try ensureAddress(key, displayName: "", isGroup: false, guid: nil)
                }
                let f = Fields(m)
                try insert.run([
                    .text(guid), .text(key), .int(f.sentAt), .optional(m.sender), .int(m.int("is_from_me")),
                    .optional(m.text("service")), .text(f.text), .int(m.int("item_type")), .optional(m.text("group_title")),
                    .optional(m.text("thread_originator_guid")), .optional(f.reactTo), .int(m.int("associated_message_type")),
                    .optional(m.text("associated_message_emoji")), .optional(m.text("balloon_bundle_id")),
                    .optional(f.deliveredAt), .optional(f.readAt), .optional(f.editedAt), .optional(f.unsentAt),
                    isDeleted ? .int(now()) : .null, .int(rowID), .int(fingerprint), .text(f.raw), .int(run)])
                new += 1
            }

            // Archived, but no longer in Messages: deleted there, kept here.
            if seen.isEmpty, !known.isEmpty {
                summary.notes.append("Messages is empty on this Mac. It may still be syncing, so nothing was marked as deleted.")
            } else {
                for (guid, old) in known where !old.deleted && !seen.contains(guid) { try mark.run([.int(now()), .int(old.id)]) }
            }
            try checkpoint("before commit")
        }
        summary.newMessages = new
        summary.changedMessages = changed
        return try source.attachments()
    }

    private struct Fields {
        let sentAt: Int64, text: String, reactTo: String?, raw: String
        let deliveredAt, readAt, editedAt, unsentAt: Int64?

        init(_ m: MessagesSource.Message) {
            sentAt = AppleTime.unixMilliseconds(m.int("date")) ?? 0
            deliveredAt = AppleTime.unixMilliseconds(m.int("date_delivered"))
            readAt = AppleTime.unixMilliseconds(m.int("date_read"))
            editedAt = AppleTime.unixMilliseconds(m.int("date_edited"))
            unsentAt = AppleTime.unixMilliseconds(m.int("date_retracted"))
            // U+FFFC marks where an attachment sits in the text.
            text = (m.text("text") ?? AttributedBody.text(m.blob("attributedBody")) ?? "")
                .replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            // "p:0/GUID" (one part of a message) or "bp:GUID"
            reactTo = m.text("associated_message_guid")?.split(whereSeparator: { "/:".contains($0) }).last.map(String.init)
            raw = RawRow.json(m.values)
        }
    }

    private func update(_ id: Int64, _ m: MessagesSource.Message, fingerprint: Int64) throws {
        let f = Fields(m)
        let old = try db.first("SELECT text, raw FROM message WHERE id = ?", [.int(id)]) { ($0.text(0) ?? "", $0.text(1) ?? "") } ?? ("", "")
        if !old.0.isEmpty, !f.text.isEmpty, old.0 != f.text {
            try db.run("INSERT INTO message_version (message_id, replaced_at, text, raw) VALUES (?,?,?,?)",
                       .int(id), .int(now()), .text(old.0), .text(old.1))
        }
        // An unsent message arrives blank. Keep its text and its original fields.
        let blanked = f.text.isEmpty && !old.0.isEmpty
        try db.run("""
            UPDATE message SET text = ?, raw = ?, fingerprint = ?, delivered_at = COALESCE(?, delivered_at),
              read_at = COALESCE(?, read_at), edited_at = COALESCE(?, edited_at), unsent_at = COALESCE(?, unsent_at) WHERE id = ?
            """, .text(blanked ? old.0 : f.text), .text(blanked ? old.1 : f.raw), .int(fingerprint), .optional(f.deliveredAt),
            .optional(f.readAt), .optional(f.editedAt), .optional(f.unsentAt), .int(id))
    }

    private func save(_ chat: MessagesSource.Chat) throws {
        try ensureAddress(chat.key, displayName: chat.displayName, isGroup: chat.isGroup, guid: chat.guid)
        for handle in chat.handles {
            try db.run("INSERT OR IGNORE INTO participant (chat_key, handle) VALUES (?, ?)", .text(chat.key), .text(handle))
        }
    }

    private func ensureAddress(_ key: String, displayName: String, isGroup: Bool, guid: String?) throws {
        if try db.integer("SELECT COUNT(*) FROM address WHERE chat_key = ?", .text(key)) == 0 {
            try db.run("INSERT INTO conversation (created_at) VALUES (?)", .int(now()))
            let c = SQLValue.int(db.lastInsertID)
            try db.run("""
                INSERT INTO address (chat_key, conversation_id, home_conversation_id, display_name, is_group, source_guid)
                VALUES (?,?,?,?,?,?)
                """, .text(key), c, c, .text(displayName), .int(isGroup ? 1 : 0), .optional(guid))
        } else if !displayName.isEmpty {
            try db.run("UPDATE address SET display_name = ?1 WHERE chat_key = ?2 AND display_name <> ?1", .text(displayName), .text(key))
        }
    }

    // MARK: Media

    private func importMedia(_ attachments: [MessagesSource.Attachment], _ summary: inout RunSummary) throws {
        var saved = Set<String>()
        try db.each("SELECT guid, message_guid FROM attachment WHERE saved_at IS NOT NULL") {
            saved.insert(($0.text(0) ?? "") + "\n" + ($0.text(1) ?? ""))
        }
        for a in attachments where !saved.contains(a.guid + "\n" + a.messageGUID) {
            var files: [(String, MediaStore.Stored)] = [], problem: String?
            do { files = try storeFiles(a) } catch let e as MediaStore.SourceUnreadable { problem = e.reason }
            // Each file is on disk before its row is written, so a crash here only repeats work.
            try db.transaction {
                try db.run("""
                    INSERT INTO attachment (guid, message_guid, name, mime, uti, expected_size) VALUES (?,?,?,?,?,?)
                    ON CONFLICT(guid, message_guid) DO NOTHING
                    """, .text(a.guid), .text(a.messageGUID), .text(a.name), .optional(a.mime), .optional(a.uti), .optional(a.size))
                let id = SQLValue.int(try db.integer("SELECT id FROM attachment WHERE guid = ? AND message_guid = ?", .text(a.guid), .text(a.messageGUID)))
                for (path, file) in files {
                    try db.run("INSERT OR IGNORE INTO attachment_file (attachment_id, path, sha256, size) VALUES (?,?,?,?)",
                               id, .text(path), .text(file.sha256), .int(file.size))
                }
                try db.run("UPDATE attachment SET saved_at = ?, last_problem = ? WHERE id = ?",
                           problem == nil ? .int(now()) : .null, .optional(problem), id)
            }
            if problem == nil { summary.newMedia += 1 }
            try checkpoint("media file saved")
        }
        summary.postponedMedia = Int(try db.integer("SELECT COUNT(*) FROM attachment WHERE saved_at IS NULL AND last_problem = ?", .text(Self.postponed)))
        summary.missingMedia = Int(try db.integer("SELECT COUNT(*) FROM attachment WHERE saved_at IS NULL"))
    }

    private func storeFiles(_ a: MessagesSource.Attachment) throws -> [(String, MediaStore.Stored)] {
        guard var path = a.path, !path.isEmpty else { throw MediaStore.SourceUnreadable(reason: "no file listed") }
        if path.hasPrefix("~/") { path = paths.home + path.dropFirst(1) }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else {
            throw MediaStore.SourceUnreadable(reason: "not on this Mac")
        }
        let root = URL(fileURLWithPath: path)
        let names = isFolder.boolValue ? ((try? FileManager.default.subpathsOfDirectory(atPath: path)) ?? []).sorted() : [""]
        var files: [(name: String, url: URL)] = [], size: Int64 = 0
        for name in names {
            let url = name.isEmpty ? root : root.appendingPathComponent(name)
            let facts = try? FileManager.default.attributesOfItem(atPath: url.path)
            // The parts of a bundle must be plain files. A single attachment is always tried.
            guard name.isEmpty || facts?[.type] as? FileAttributeType == .typeRegular else { continue }
            size += (facts?[.size] as? NSNumber)?.int64Value ?? 0
            files.append((name, url))
        }
        if postpone(size) { throw MediaStore.SourceUnreadable(reason: Self.postponed) }
        return try files.map { ($0.name, try archive.media.store($0.url)) }
    }

    // MARK: Calls

    /// Call history is a bonus: a problem with it is noted and never fails the run.
    private func importCalls(run: Int64, _ summary: inout RunSummary) {
        guard FileManager.default.fileExists(atPath: paths.calls) else { return }
        do {
            let calls = try CallSource.calls(path: paths.calls)
            summary.newCalls = try db.transaction {
                let before = try db.integer("SELECT COUNT(*) FROM call")
                let insert = try db.prepare("""
                    INSERT INTO call (source_id, address, started_at, duration, kind, outgoing, answered, raw, first_run)
                    VALUES (?,?,?,?,?,?,?,?,?) ON CONFLICT(source_id) DO UPDATE SET
                      duration = MAX(duration, excluded.duration), answered = MAX(answered, excluded.answered)
                    """)
                for c in calls {
                    try insert.run([.text(c.id), .optional(c.address), .int(c.startedAt), .real(c.duration), .text(c.kind),
                                    .int(c.outgoing ? 1 : 0), .int(c.answered ? 1 : 0), .text(c.raw), .int(run)])
                }
                return Int(try db.integer("SELECT COUNT(*) FROM call") - before)
            }
        } catch { summary.notes.append("Calls were skipped: \(error)") }
    }
}

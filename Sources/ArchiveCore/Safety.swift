import Foundation

/// Answers one question: if this chat is deleted from Messages now, is everything still here, and in a backup?
/// Every doubt counts as no.
public struct SafetyReport: Equatable, Sendable {
    public enum Kind: Sendable { case archived, files, backup }
    public struct Check: Equatable, Sendable, Identifiable {
        public let kind: Kind, passed: Bool, detail: String
        public var id: Kind { kind }
    }
    public let checks: [Check]
    public var isSafe: Bool { checks.count == 3 && checks.allSatisfy(\.passed) }

    /// What the archive knows about one conversation.
    public struct Facts: Equatable, Sendable {
        public var lastMessageAt: Int64
        /// When the archive last gained anything of this chat: a message, an edit or a file.
        public var lastChangeAt: Int64
        /// Attachments that were never copied.
        public var missingFiles: Int
        /// Copied once, but the stored file is gone or empty.
        public var lostFiles: Int
        /// Start of the last good check, and whether the latest check was good.
        public var archivedThrough: Int64?
        public var lastCheckWasGood: Bool
    }

    /// What is known about one backup place.
    public struct Backup: Equatable, Sendable {
        public let name: String
        /// Start of the newest finished backup. Anything archived after this moment is not in it.
        public let startedAt: Date?
        /// When the whole backup was last read back without a problem.
        public let verifiedAt: Date?
        public let isOnSameDisk: Bool
        public init(name: String, startedAt: Date?, verifiedAt: Date?, isOnSameDisk: Bool) {
            (self.name, self.startedAt, self.verifiedAt, self.isOnSameDisk) = (name, startedAt, verifiedAt, isOnSameDisk)
        }
    }

    /// A check older than this may have missed something. A verification older than this has to be done again.
    static let checkAge: TimeInterval = 86_400, verifyAge: TimeInterval = 30 * 86_400

    public static func evaluate(_ f: Facts, backups: [Backup], now: Date = Date()) -> SafetyReport {
        let nowMS = Int64(now.timeIntervalSince1970 * 1000)
        let archived: Check = if let through = f.archivedThrough, f.lastCheckWasGood {
            if through > nowMS || nowMS - through > Int64(checkAge * 1000) { .init(kind: .archived, passed: false, detail: "The last good check is more than a day old. Check again first.") }
            else if through < f.lastMessageAt { .init(kind: .archived, passed: false, detail: "There are messages newer than the last check. Check again first.") }
            else { .init(kind: .archived, passed: true, detail: "Every message on this Mac at the last check is archived.") }
        } else { .init(kind: .archived, passed: false, detail: "The last check did not finish. Check again first.") }

        let files: Check = if f.lostFiles > 0 { .init(kind: .files, passed: false, detail: "\(f.lostFiles) stored \(f.lostFiles == 1 ? "file is" : "files are") missing from the archive folder.") }
            else if f.missingFiles > 0 { .init(kind: .files, passed: false, detail: "\(f.missingFiles) \(f.missingFiles == 1 ? "file is" : "files are") not saved yet. Open this chat in Messages so \(f.missingFiles == 1 ? "it downloads" : "they download"), then check again.") }
            else { .init(kind: .files, passed: true, detail: "All photos, videos and files are saved.") }

        return SafetyReport(checks: [archived, files, backup(f, backups, now)])
    }

    private static func backup(_ f: Facts, _ all: [Backup], _ now: Date) -> Check {
        func no(_ text: String) -> Check { .init(kind: .backup, passed: false, detail: text) }
        let elsewhere = all.filter { !$0.isOnSameDisk }
        if elsewhere.isEmpty { return no(all.isEmpty ? "There is no backup." : "The only backup is on the same disk as the archive.") }
        let current = elsewhere.filter { b in b.startedAt.map { $0 <= now && Int64($0.timeIntervalSince1970 * 1000) > f.lastChangeAt } ?? false }
        if current.isEmpty { return no("No backup has the latest of this chat yet. Back up again first.") }
        guard let good = current.first(where: { b in b.verifiedAt.map { $0 <= now && now.timeIntervalSince($0) < verifyAge } ?? false }) else {
            return no("The backup has not been verified in the last 30 days. Click Verify under Backup.")
        }
        return .init(kind: .backup, passed: true, detail: "It is in the backup on \(good.name), which was verified.")
    }
}

extension Archive {
    public func safetyFacts(of conversation: Int64) throws -> SafetyReport.Facts {
        var f = SafetyReport.Facts(lastMessageAt: 0, lastChangeAt: 0, missingFiles: 0, lostFiles: 0, archivedThrough: try status().archivedThrough,
                                   lastCheckWasGood: try lastRun()?.status == "ok")
        for key in try db.rows("SELECT chat_key FROM address WHERE conversation_id = ?", [.int(conversation)], { $0.text(0) ?? "" }) {
            let k = SQLValue.text(key)
            f.lastMessageAt = max(f.lastMessageAt, try db.integer("SELECT COALESCE(MAX(sent_at), 0) FROM message WHERE chat_key = ?", k))
            // A run without an end was cut short. Then nothing newer than now can prove anything.
            f.lastChangeAt = max(f.lastChangeAt,
                try db.integer("SELECT COALESCE(MAX(COALESCE(r.finished_at, r.started_at)), 0) FROM run r WHERE r.id IN (SELECT DISTINCT first_run FROM message WHERE chat_key = ?)", k),
                try db.integer("SELECT COALESCE(MAX(v.replaced_at), 0) FROM message_version v JOIN message m ON m.id = v.message_id WHERE m.chat_key = ?", k),
                try db.integer("SELECT COALESCE(MAX(t.saved_at), 0) FROM attachment t JOIN message m ON m.guid = t.message_guid WHERE m.chat_key = ?", k))
            f.missingFiles += Int(try db.integer("""
                SELECT COUNT(*) FROM attachment t JOIN message m ON m.guid = t.message_guid WHERE m.chat_key = ? AND t.saved_at IS NULL AND t.name NOT LIKE '%.pluginPayloadAttachment'
                """, k))
            for (sha, size) in try db.rows("""
                SELECT DISTINCT f.sha256, f.size FROM attachment_file f JOIN attachment t ON t.id = f.attachment_id JOIN message m ON m.guid = t.message_guid WHERE m.chat_key = ?
                """, [k], { ($0.text(0) ?? "", $0.int(1)) }) {
                // Encrypted files are a little larger than what they hold.
                if (Files.size(media.url(for: sha)) ?? 0) <= size { f.lostFiles += 1 }
            }
        }
        return f
    }
}

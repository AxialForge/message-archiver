import Foundation

/// What an automatic sender's texts look like.
public enum SenderSignal: String, Sendable {
    case none, service, security

    /// Short codes, toll-free numbers, names such as "AMAZON" and no-reply addresses. People do not write from these.
    public static func isAutomated(_ address: String) -> Bool {
        let a = address.lowercased()
        if a.contains("@") { return ["noreply", "no-reply", "donotreply", "do-not-reply", "notification", "alerts@", "alert@"].contains { a.contains($0) } }
        if a.contains(where: \.isLetter) { return !a.hasPrefix("chat") }
        let digits = a.filter(\.isNumber)
        if (3...6).contains(digits.count) { return true }
        return digits.count >= 10 && ["800", "833", "844", "855", "866", "877", "888"].contains(String(digits.suffix(10).prefix(3)))
            && (digits.count == 10 || digits.count == 11 && digits.hasPrefix("1"))
    }

    private static let code = try! NSRegularExpression(pattern: #"""
        \b(verification|security|access|log-?\s?in|sign-?\s?in|one-?\s?time|authentication|authorization)\b.{0,20}\b(code|passcode|pin|password)\b
        |\b(passcode|otp|2fa)\b|\bcode\b\D{0,20}\b\d{4,8}\b|\b\d{4,8}\b.{0,30}\bcode\b|\bG-\d{6}\b
        |\b(new|unusual|suspicious)\s(sign-?\s?in|log-?\s?in|activity)\b|\bfraud\salert\b|\bpassword\s(was|has\sbeen)\s(changed|reset)\b
        """#, options: [.caseInsensitive, .allowCommentsAndWhitespace, .dotMatchesLineSeparators])
    private static let optOut = try! NSRegularExpression(pattern: #"\b(reply|text|send)\s+"?stop\b|\bstop\s+to\s+(end|opt|cancel|unsubscribe)|\bmsg\s?&\s?data\b|\bunsubscribe\b"#, options: .caseInsensitive)

    /// `texts` are the latest ones from the sender. `hasReplied` keeps a friend who texts a door code out of this.
    public static func of(address: String, texts: [String], hasReplied: Bool) -> SenderSignal {
        let automated = isAutomated(address)
        guard automated || !hasReplied else { return .none }
        func hits(_ r: NSRegularExpression) -> Int { texts.count { r.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil } }
        let codes = hits(code)
        if codes > 0, codes * 2 >= texts.count { return .security }
        return automated || hits(optOut) > 0 ? .service : .none
    }
}

extension Archive {
    /// A category for texts and calls.
    public struct Label: Equatable, Hashable, Sendable, Identifiable {
        public enum Kind: String, Sendable { case personal, work, services, security }
        public let id: Int64
        public let name: String, color: String
        /// The four built-in ones. The app sorts senders into these by itself, apart from work.
        public let kind: Kind?
    }

    public func labels() throws -> [Label] {
        try db.rows("SELECT id, name, color, kind FROM label ORDER BY position, id") {
            Label(id: $0.int(0), name: $0.text(1) ?? "", color: $0.text(2) ?? "", kind: $0.text(3).flatMap(Label.Kind.init))
        }
    }

    @discardableResult
    public func addLabel(_ name: String, color: String) throws -> Int64 {
        try db.run("INSERT INTO label (name, color, position) VALUES (?, ?, (SELECT COALESCE(MAX(position), 0) + 1 FROM label))", .text(try unusedLabelName(name)), .text(color))
        return db.lastInsertID
    }

    public func changeLabel(_ id: Int64, name: String, color: String) throws {
        try db.run("UPDATE label SET name = ?, color = ? WHERE id = ?", .text(try unusedLabelName(name, except: id)), .text(color), .int(id))
    }

    /// Senders in it go back to automatic sorting. The built-in ones stay.
    public func removeLabel(_ id: Int64) throws {
        try db.transaction {
            guard try db.integer("SELECT COUNT(*) FROM label WHERE id = ? AND kind IS NULL", .int(id)) == 1 else { return }
            try db.run("DELETE FROM sender_label WHERE label_id = ?", .int(id))
            try db.run("DELETE FROM label WHERE id = ?", .int(id))
        }
    }

    private func unusedLabelName(_ name: String, except id: Int64 = 0) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, try db.integer("SELECT COUNT(*) FROM label WHERE name = ? AND id <> ?", .text(clean), .int(id)) == 0 else { throw ArchiveError.labelName(clean) }
        return clean
    }

    /// The user's own choices, by `senderKey`. They cover texts and calls.
    public func senderLabels() throws -> [String: Int64] {
        Dictionary(try db.rows("SELECT sender, label_id FROM sender_label") { ($0.text(0) ?? "", $0.int(1)) }, uniquingKeysWith: { a, _ in a })
    }

    /// Nil goes back to automatic sorting.
    public func setLabel(_ id: Int64?, for senders: [String]) throws {
        try db.transaction {
            for sender in Set(senders.map(Self.senderKey)) {
                if let id { try db.run("INSERT INTO sender_label (sender, label_id) VALUES (?1, ?2) ON CONFLICT(sender) DO UPDATE SET label_id = ?2", .text(sender), .int(id)) }
                else { try db.run("DELETE FROM sender_label WHERE sender = ?", .text(sender)) }
            }
        }
    }

    /// Reads the latest texts of one address.
    func signal(for chatKey: String, hasReplied: Bool) throws -> SenderSignal {
        let texts = try db.rows("""
            SELECT text FROM message WHERE chat_key = ? AND is_from_me = 0 AND react_type NOT BETWEEN 2000 AND 3999 AND text <> '' ORDER BY sent_at DESC LIMIT 20
            """, [.text(chatKey)]) { $0.text(0) ?? "" }
        return .of(address: chatKey, texts: texts, hasReplied: hasReplied)
    }
}

extension Archive.Label.Kind {
    /// Where a sender goes if the user has not decided. Work is never guessed.
    public static func automatic(isContact: Bool, isCompany: Bool, isGroup: Bool, hasContacted: Bool, signal: SenderSignal) -> Self? {
        if isGroup { return isContact || hasContacted ? .personal : nil }
        if isContact, !isCompany { return .personal }
        switch signal {
        case .security: return .security
        case .service: return .services
        case .none: return isCompany ? .services : hasContacted ? .personal : nil
        }
    }
}

import ArchiveCore
import Foundation

/// One message, ready to draw.
struct MessageRow: Identifiable, Equatable, Sendable {
    let message: Archive.Message
    let sender: String?       // only in groups
    let quote: String?
    let reactions: String?
    let attachments: [Archive.Attachment]
    var day: String?          // set on the first message of a day
    var gap: String?          // set on the first message after a gap in checks
    var calls: [CallItem] = [] // between the message before and this one
    var id: Int64 { message.id }
}

struct ConversationItem: Identifiable, Equatable, Sendable {
    let id: Int64
    let name: String
    let preview: String
    let lastMessageAt: Int64
    let messageCount: Int64
    let isGroup: Bool
    let people: Int
    /// Phone numbers, emails or group IDs.
    let addresses: [String]
    let category: SenderCategory
    let mark: Bool?
    let label: Archive.Label?
    /// False: the app sorted it.
    let isLabelChosen: Bool
}

struct CallItem: Identifiable, Equatable, Sendable {
    let id: Int64
    let name: String
    let address: String
    let number: String
    let type: String
    let direction: String
    let startedAt: Int64
    let duration: Double
    let result: String
    let isMissed: Bool
    let category: SenderCategory
    let mark: Bool?
    let label: Archive.Label?
    let isLabelChosen: Bool
    let isPhone: Bool
    let fields: [String: String]
}

struct MergeGroup: Identifiable, Equatable, Sendable {
    let conversations: [ConversationItem], threads: [Int64: [Archive.Thread]]
    var id: [Int64] { conversations.map(\.id) }
}

struct MissingFile: Identifiable, Equatable, Sendable {
    let id: Int64, name: String, reason: String, conversation: Int64?, guid: String, sentAt: Int64
}

/// Everything the lists show, read in one go so the parts agree with each other.
struct Library: Equatable, Sendable {
    var labels: [Archive.Label] = []
    var conversations: [ConversationItem] = []
    var calls: [CallItem] = []
    var callFields: [CallField] = []
    var suggestions: [MergeGroup] = []
    var merged: [MergeGroup] = []
    var missing: [MissingFile] = []
    var runs: [Archive.Run] = []
    var gaps: [Gap] = []
}

struct SearchHit: Identifiable, Equatable, Sendable {
    let id: Int64, guid: String, conversation: Int64, text: String, sentAt: Int64
}

struct Gap: Equatable, Sendable { let from: Int64, to: Int64 }

/// Database reads, off the main thread. An `Archive` belongs to one thread at a time; the actor sees to that.
actor ArchiveReader {
    private nonisolated(unsafe) let archive: Archive // only `id`, a constant, is read from outside
    init(_ archive: Archive) { self.archive = archive }
    nonisolated var archiveID: String { archive.id }

    func library(sort: Archive.Sort, names: NameBook) throws -> Library {
        let list = try archive.conversations(sort: sort, nameFor: names.name(for:)), marks = try archive.marks()
        var out = Library()
        out.labels = try archive.labels()
        let chosen = try archive.senderLabels(), byLabel = Dictionary(uniqueKeysWithValues: out.labels.map { ($0.id, $0) })
        func automatic(_ kind: Archive.Label.Kind?) -> Archive.Label? { kind.flatMap { k in out.labels.first { $0.kind == k } } }
        out.conversations = list.map { c in
            // A contact makes the whole conversation known, also in a group.
            let isContact = (c.participants + c.addresses).contains { names.name(for: $0) != nil }
            return ConversationItem(id: c.id, name: names.title(c.title, addresses: c.addresses, participants: c.participants),
                                    preview: c.preview, lastMessageAt: c.lastMessageAt, messageCount: c.messageCount, isGroup: c.isGroup,
                                    people: c.participants.count, addresses: c.addresses,
                                    category: .of(mark: c.mark, isContact: isContact, hasContacted: c.hasReplied, isFlagged: c.isFlagged), mark: c.mark,
                                    label: c.labelID.flatMap { byLabel[$0] } ?? automatic(.automatic(
                                        isContact: isContact, isCompany: c.addresses.contains(where: names.isCompany), isGroup: c.isGroup, hasContacted: c.hasReplied, signal: c.signal)),
                                    isLabelChosen: c.labelID != nil)
        }
        let byID = Dictionary(out.conversations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        // Anyone the user has called or written to is known in the call log too.
        let calls = try archive.calls(limit: 20_000)
        var contacted = Set(calls.filter(\.outgoing).compactMap(\.address).map(Archive.senderKey))
        for c in list where c.hasReplied && !c.isGroup { contacted.formUnion(c.addresses.map(Archive.senderKey)) }
        // A caller takes the category of their texts.
        var textLabels: [String: Archive.Label] = [:]
        for c in out.conversations where !c.isGroup { for a in c.addresses { textLabels[Archive.senderKey(a)] = c.label } }
        out.calls = calls.map { c in
            let key = c.address.map(Archive.senderKey), mark = key.flatMap { marks[$0] }, own = key.flatMap { chosen[$0] }.flatMap { byLabel[$0] }
            let isContact = c.address.flatMap(names.name(for:)) != nil
            let sorted = key.flatMap { textLabels[$0] } ?? automatic(.automatic(
                isContact: isContact, isCompany: c.address.map(names.isCompany) ?? false, isGroup: false, hasContacted: key.map(contacted.contains) ?? false,
                signal: c.address.map(SenderSignal.isAutomated) == true ? .service : .none))
            return CallItem(id: c.id, name: c.address.map { names.name(for: $0) ?? c.fields["ZNAME"] ?? Format.phone($0) } ?? c.fields["ZNAME"] ?? "No caller ID",
                            address: c.address ?? "", number: c.address.map(Format.phone) ?? "", type: Self.typeName(c.kind), direction: c.outgoing ? "Outgoing" : "Incoming",
                            startedAt: c.startedAt, duration: c.duration, result: c.answered ? "Answered" : c.outgoing ? "No answer" : "Missed",
                            isMissed: !c.answered && !c.outgoing,
                            category: .of(mark: mark, isContact: isContact, hasContacted: key.map(contacted.contains) ?? false, isFlagged: c.isFlagged),
                            mark: mark, label: own ?? sorted, isLabelChosen: own != nil, isPhone: c.kind == "phone", fields: c.fields)
        }
        out.callFields = try archive.callFields().map { CallField(name: $0.name, count: $0.count) }

        func group(_ ids: [Int64]) throws -> MergeGroup {
            MergeGroup(conversations: ids.compactMap { byID[$0] }, threads: Dictionary(uniqueKeysWithValues: try ids.map { ($0, try archive.threads(in: $0)) }))
        }
        out.suggestions = try archive.mergeSuggestions(among: list, contactFor: names.card(for:)).map(group)
        out.merged = try list.filter { $0.addresses.count > 1 }.map { try group([$0.id]) }
        out.missing = try archive.missingAttachments().map { a in
            let m = try archive.message(guid: a.messageGUID)
            return MissingFile(id: a.id, name: a.name, reason: a.problem ?? "", conversation: try m.flatMap { try archive.conversation(ofAddress: $0.chatKey) },
                               guid: a.messageGUID, sentAt: m?.sentAt ?? 0)
        }.sorted { $0.sentAt > $1.sentAt }
        out.runs = try archive.runs(limit: 200)
        out.gaps = try gaps()
        return out
    }

    private static func typeName(_ kind: String) -> String {
        switch kind {
        case "phone": "Phone"
        case "facetime-video": "FaceTime video"
        case "facetime-audio": "FaceTime audio"
        case "facetime": "FaceTime"
        default: "Other"
        }
    }

    // MARK: The user's decisions

    func mark(_ senders: [String], spam: Bool?) throws { try archive.mark(senders, spam: spam) }
    func setLabel(_ id: Int64?, for senders: [String]) throws { try archive.setLabel(id, for: senders) }
    func addLabel(_ name: String, color: String) throws -> Int64 { try archive.addLabel(name, color: color) }
    func changeLabel(_ id: Int64, name: String, color: String) throws { try archive.changeLabel(id, name: name, color: color) }
    func removeLabel(_ id: Int64) throws { try archive.removeLabel(id) }
    func merge(_ ids: [Int64], into target: Int64) throws { for id in ids where id != target { try archive.merge(id, into: target) } }
    func split(_ address: String) throws { try archive.split(address) }
    func keepApart(_ ids: [Int64]) throws { try archive.keepApart(ids) }

    enum Page: Sendable { case latest, before(Archive.Cursor), after(Archive.Cursor) }

    func page(_ page: Page, of conversation: Int64, isGroup: Bool, names: NameBook, limit: Int = 100) throws -> [MessageRow] {
        let list: [Archive.Message]
        switch page {
        case .latest: list = try archive.messages(in: conversation, limit: limit)
        case .before(let c): list = try archive.messages(in: conversation, before: c, limit: limit)
        case .after(let c): list = try archive.messages(in: conversation, after: c, limit: limit)
        }
        return try list.map { try row($0, isGroup: isGroup, names: names) }
    }

    func row(guid: String, isGroup: Bool, names: NameBook) throws -> MessageRow? {
        try archive.message(guid: guid).map { try row($0, isGroup: isGroup, names: names) }
    }

    private func row(_ m: Archive.Message, isGroup: Bool, names: NameBook) throws -> MessageRow {
        let reactions = try archive.reactions(to: m.guid).map {
            "\($0.reactionSymbol) from \($0.isFromMe ? "me" : names.label(for: $0.sender ?? "someone"))"
        }
        let quoted = try m.replyTo.flatMap { try archive.message(guid: $0) }
        return MessageRow(message: m, sender: isGroup && !m.isFromMe ? names.label(for: m.sender ?? "Unknown") : nil,
                          quote: quoted.map { $0.text.isEmpty ? "Attachment" : $0.text },
                          reactions: reactions.isEmpty ? nil : reactions.joined(separator: ", "),
                          attachments: try archive.attachments(for: m.guid).filter { !$0.isLinkPreviewPart })
    }

    /// `person` is part of a name or number.
    func search(_ text: String, _ choices: SearchChoices, names: NameBook) throws -> [SearchHit] {
        var filter = choices.filter
        let person = choices.person.trimmingCharacters(in: .whitespaces)
        if choices.who == .someone, !person.isEmpty {
            let digits = person.contains(where: \.isLetter) ? "" : person.filter(\.isNumber)
            filter.senders = try archive.senders().filter {
                names.name(for: $0)?.localizedStandardContains(person) == true || $0.localizedStandardContains(person) || digits.count >= 3 && $0.filter(\.isNumber).contains(digits)
            }
        }
        return try archive.search(text, filter).map { hit in
            let m = hit.message, isFile = m.text.isEmpty ? try !archive.attachments(for: m.guid).isEmpty : false
            return SearchHit(id: m.id, guid: m.guid, conversation: hit.conversation, text: isFile ? "Attachment" : m.text, sentAt: m.sentAt)
        }
    }

    func gallery(_ kind: SearchFilter.Kind?, without: [Int64], offset: Int) throws -> [Archive.MediaItem] { try archive.media(kind, without: without, offset: offset) }
    func firstMessageAt() throws -> Int64? { try archive.firstMessageAt() }
    func safetyFacts(of conversation: Int64) throws -> SafetyReport.Facts { try archive.safetyFacts(of: conversation) }
    func exportEstimate(without: Set<Int64>, _ o: ExportOptions) throws -> Archive.ExportEstimate {
        try archive.conversations().filter { !without.contains($0.id) }.map { try archive.exportEstimate(of: $0.id, o) }
            .reduce(.init(messages: 0, mediaFiles: 0, mediaBytes: 0)) { .init(messages: $0.messages + $1.messages, mediaFiles: $0.mediaFiles + $1.mediaFiles, mediaBytes: $0.mediaBytes + $1.mediaBytes) }
    }
    func media(in conversation: Int64, offset: Int) throws -> [Archive.MediaItem] { try archive.media(in: conversation, limit: 200, offset: offset) }
    func details(of conversation: Int64) throws -> Archive.Details { try archive.details(of: conversation) }
    func exportEstimate(of conversation: Int64, _ o: ExportOptions) throws -> Archive.ExportEstimate { try archive.exportEstimate(of: conversation, o) }
    func versions(of message: Int64) throws -> [String] { try archive.versions(of: message).map(\.text) }
    func status() throws -> (Archive.Status, Archive.Run?) { (try archive.status(), try archive.lastRun()) }
    func gaps() throws -> [Gap] { try archive.gaps().map { Gap(from: $0.from, to: $0.to) } }
}

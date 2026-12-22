import Foundation

/// One object with a `messages` array. Times are ISO 8601 in UTC.
final class JSONWriter: ExportWriter {
    let fileName = "messages.json"
    private let out: TextFile
    private let options: ExportOptions
    private var isFirst = true
    private let clock: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init(folder: URL, header: ConversationExporter.Header, options: ExportOptions) throws {
        out = try TextFile(folder.appendingPathComponent(fileName))
        self.options = options
        let info = try Self.text(["title": header.title, "people": header.people, "exported_at": clock.string(from: header.exportedAt),
                                  "notes": header.notes, "app": "Message Archiver", "format": 1])
        try out.write("{\n\"info\": \(info),\n\"messages\": [")
    }

    func add(_ i: ConversationExporter.Item) throws {
        let m = i.message
        var o: [String: Any] = ["id": m.guid, "from": i.sender, "from_me": m.isFromMe, "text": m.text]
        func put(_ key: String, _ value: Any?) { if let value { o[key] = value } }
        func time(_ ms: Int64?) -> String? { ms.map { clock.string(from: Date(timeIntervalSince1970: Double($0) / 1000)) } }
        put("sent_at", m.sentAt > 0 ? time(m.sentAt) : nil)
        put("service", m.service)
        put("reply_to", m.replyTo)
        put("delivered_at", time(m.deliveredAt))
        put("read_at", time(m.readAt))
        put("edited_at", time(m.editedAt))
        put("unsent_at", time(m.unsentAt))
        put("deleted_from_messages_seen_at", time(m.deletedSeenAt))
        put("notice", i.notice)
        if options.includesAddresses { put("address", m.sender) }
        if !i.versions.isEmpty { o["earlier_versions"] = i.versions.map { ["text": $0.text, "replaced_at": time($0.replacedAt)!] } }
        if !i.reactions.isEmpty {
            o["reactions"] = i.reactions.map { r in
                var x: [String: Any] = ["from": r.from, "reaction": r.symbol, "at": time(r.at)!]
                if let a = r.address { x["address"] = a }
                return x
            }
        }
        if !i.files.isEmpty {
            o["attachments"] = i.files.map { f in
                var x: [String: Any] = ["name": f.name, "size": f.size, "archived": f.isSaved]
                if let v = f.mime { x["type"] = v }
                if let v = f.path { x["file"] = v }
                return x
            }
        }
        // Apple's own fields, exactly as they were read.
        if let raw = i.raw { put("original", try? JSONSerialization.jsonObject(with: Data(raw.utf8))) }
        try out.write((isFirst ? "\n" : ",\n") + Self.text(o))
        isFirst = false
    }

    func finish() throws {
        try out.write("\n]\n}\n")
        try out.close()
    }

    private static func text(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }
}

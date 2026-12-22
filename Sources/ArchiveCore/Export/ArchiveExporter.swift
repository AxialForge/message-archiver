import Foundation

/// Exports every chat, and the call log, into one new folder. Uses `ConversationExporter` for each chat.
public final class ArchiveExporter {
    private let archive: Archive, options: ExportOptions, nameFor: (String) -> String?, skip: Set<Int64>
    private let people = UnnamedPeople()
    public var progress: (Int, Int) -> Void = { _, _ in }
    public var isCancelled: () -> Bool = { false }
    public var didWriteFile: (URL) -> Void = { _ in }
    var now = Date()

    /// `skip`: conversations to leave out, such as spam.
    public init(archive: Archive, options: ExportOptions, skip: Set<Int64> = [], nameFor: @escaping (String) -> String? = { _ in nil }) {
        (self.archive, self.options, self.skip, self.nameFor) = (archive, options, skip, nameFor)
    }

    public func run(into parent: URL) throws -> ConversationExporter.Result {
        let chats = try archive.conversations().filter { !skip.contains($0.id) }
        let total = try chats.reduce(0) { $0 + (try archive.exportEstimate(of: $1.id, options).messages) }
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        day.locale = Locale(identifier: "en_US_POSIX")
        let name = "Message Archive Export " + day.string(from: now)
        func unused(_ name: String) throws -> URL {
            for n in 1...999 {
                let url = parent.appendingPathComponent(n == 1 ? name : "\(name) \(n)")
                if !FileManager.default.fileExists(atPath: url.path) { return url }
            }
            throw ArchiveError.cannotWrite(parent.path)
        }
        let work = try unused(name + " (unfinished)")
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) } catch { throw ArchiveError.cannotWrite(work.path) }
        do {
            var done = 0, files = 0, missing = 0, list: [(title: String, path: String, messages: Int, last: Int64)] = []
            for chat in chats {
                if isCancelled() { throw ConversationExporter.Cancelled() }
                guard try archive.exportEstimate(of: chat.id, options).messages > 0 else { continue }
                let one = ConversationExporter(archive: archive, conversation: chat.id, options: options, known: chat, people: people, nameFor: nameFor)
                one.isCancelled = isCancelled
                one.didWriteFile = didWriteFile
                one.now = now
                one.progress = { [progress] n, _ in progress(min(done + n, total), total) }
                let r = try one.run(into: work)
                (done, files, missing) = (done + r.messages, files + r.mediaFiles, missing + r.missingFiles)
                list.append((one.title, r.folder.lastPathComponent + "/" + r.file.lastPathComponent, r.messages, chat.lastMessageAt))
            }
            try writeCalls(to: work.appendingPathComponent("calls.csv"))
            var first = work.appendingPathComponent("calls.csv")
            if options.format == .webPage {
                first = work.appendingPathComponent("index.html")
                try writeIndex(list, to: first)
            }
            let final = try unused(name)
            do { try FileManager.default.moveItem(at: work, to: final) } catch { throw ArchiveError.cannotWrite(final.path) }
            return .init(folder: final, file: final.appendingPathComponent(first.lastPathComponent), messages: done, mediaFiles: files, missingFiles: missing)
        } catch {
            try? FileManager.default.removeItem(at: work) // made above, by us
            throw error
        }
    }

    private func writeIndex(_ list: [(title: String, path: String, messages: Int, last: Int64)], to url: URL) throws {
        let e = WebPageWriter.escape, day = DateFormatter()
        (day.dateStyle, day.timeStyle) = (.medium, .none)
        let out = try TextFile(url)
        try out.write("""
            <!doctype html>
            <html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
            <meta name="viewport" content="width=device-width, initial-scale=1"><title>Message archive</title><style>
            :root{color-scheme:light dark}body{margin:0 auto;max-width:760px;padding:24px;font:15px/1.5 -apple-system,system-ui,sans-serif}
            table{border-collapse:collapse;width:100%}td,th{text-align:left;padding:8px 12px 8px 0;border-bottom:1px solid #8884;overflow-wrap:anywhere}td:nth-child(2){text-align:right}
            </style></head><body><h1>Message archive</h1><p>Exported from Message Archiver on \(e(day.string(from: now))). \(options.includesDeleted ? "" : "Items deleted or unsent in Messages are left out. ")<a href="calls.csv">Call log</a></p>
            <table><tr><th>Chat</th><th>Messages</th><th>Last message</th></tr>

            """)
        for c in list {
            let link = e(c.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")
            try out.write("<tr><td><a href=\"\(link)\">\(e(c.title))</a></td><td>\(c.messages)</td><td>\(c.last > 0 ? e(day.string(from: Date(timeIntervalSince1970: Double(c.last) / 1000))) : "")</td></tr>\n")
        }
        try out.write("</table></body></html>\n")
        try out.close()
    }

    /// A table for Numbers or Excel.
    private func writeCalls(to url: URL) throws {
        let clock = ISO8601DateFormatter(), out = try TextFile(url)
        try out.write("When,Name" + (options.includesAddresses ? ",Number" : "") + ",Type,Direction,Seconds,Result\n")
        for c in try archive.calls(limit: 1_000_000) where c.startedAt >= options.from ?? .min && c.startedAt < options.to ?? .max {
            let address = c.address ?? "", known = c.address.flatMap(nameFor)
            var row = [clock.string(from: Date(timeIntervalSince1970: Double(c.startedAt) / 1000)), known ?? (address.isEmpty ? "No caller ID" : options.includesAddresses ? c.fields["ZNAME"] ?? "" : people.name(for: address))]
            if options.includesAddresses { row.append(address) }
            row += [c.kind, c.outgoing ? "outgoing" : "incoming", String(Int(c.duration.rounded())), c.answered ? "answered" : c.outgoing ? "no answer" : "missed"]
            try out.write(row.map(Self.cell).joined(separator: ",") + "\n")
        }
        try out.close()
    }

    /// Caller names come from strangers. A spreadsheet would run one that starts like a formula.
    static func cell(_ s: String) -> String {
        let isNumber = s.dropFirst().allSatisfy(\.isNumber) && s.count > 1
        let safe = s.first.map { "=+-@\t\r".contains($0) } == true && !isNumber ? "'" + s : s
        return safe.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : safe
    }
}

import Foundation

public struct ExportOptions: Equatable, Sendable {
    public enum Format: String, CaseIterable, Sendable { case webPage, pdf, json }
    public var format = Format.webPage
    /// Unix milliseconds. `from` is included, `to` is not. Nil means no limit.
    public var from, to: Int64?
    public var includesMedia = true
    /// Messages deleted or unsent in the Messages app, and any trace of them in replies.
    public var includesDeleted = true
    /// Off: people without a contact name become "Person 1", and Apple's original fields are left out, because they hold numbers.
    public var includesAddresses = false
    public init() {}
}

/// Writes one conversation to a new folder. The result is NOT encrypted.
/// Never writes over anything: work goes to "<name> (unfinished)", which gets its final name at the end.
public final class ConversationExporter {
    public struct Result: Equatable, Sendable {
        public let folder: URL, file: URL
        public let messages, mediaFiles: Int
        /// Attachments the archive does not have yet.
        public let missingFiles: Int
    }
    public struct Cancelled: Error {}

    struct Header {
        let title: String, people: [String], exportedAt: Date, notes: [String]
    }
    struct Item {
        struct File { let name: String, mime: String?, size: Int64, path: String?, isSaved: Bool, preview: String?, image: Data? }
        struct Reaction { let from: String, address: String?, symbol: String, at: Int64 }
        let message: Archive.Message, sender: String, isGroup: Bool, quote: String?
        let reactions: [Reaction], files: [File], versions: [(replacedAt: Int64, text: String)], raw: String?
        /// A name change or a person joining, not something somebody wrote.
        var notice: String? {
            guard message.itemType != 0 else { return nil }
            return message.groupTitle.map { "Conversation named “\($0)”" } ?? "Conversation changed"
        }
        /// Said in place of a message with nothing to show.
        var placeholder: String? {
            guard notice == nil, message.text.isEmpty, files.isEmpty else { return nil }
            return message.unsentAt != nil ? "Unsent before it was archived" : "App or handwritten message, not shown"
        }
        var marks: [String] {
            var out: [String] = []
            if message.isFromMe {
                if message.readAt != nil { out.append("read") } else if message.deliveredAt != nil { out.append("delivered") }
            }
            if let s = message.service, s != "iMessage" { out.append(s) }
            if message.editedAt != nil { out.append("edited") }
            if message.unsentAt != nil { out.append("unsent") }
            if message.deletedSeenAt != nil { out.append("deleted from Messages") }
            return out + reactions.map { "\($0.symbol) from \($0.from)" }
        }
    }

    private let archive: Archive
    private let conversation: Int64
    private let options: ExportOptions
    private let nameFor: (String) -> String?
    private var titled: [String: String] = [:]
    private let people: UnnamedPeople
    /// Called now and then with messages done and messages in all.
    public var progress: (Int, Int) -> Void = { _, _ in }
    public var isCancelled: () -> Bool = { false }
    /// Called for each file that came from a message.
    public var didWriteFile: (URL) -> Void = { _ in }
    var now = Date()
    var timeZone = TimeZone.current

    /// `known` saves looking the conversation up again, when many are exported.
    private let known: Archive.Conversation?
    private(set) var title = ""

    public init(archive: Archive, conversation: Int64, options: ExportOptions, known: Archive.Conversation? = nil, people: UnnamedPeople = UnnamedPeople(),
                nameFor: @escaping (String) -> String? = { _ in nil }) {
        self.people = people
        self.known = known
        self.archive = archive
        self.conversation = conversation
        self.options = options
        self.nameFor = nameFor
    }

    public func run(into parent: URL) throws -> Result {
        guard let chat = try known ?? archive.conversations().first(where: { $0.id == conversation }) else { throw ArchiveError.noSuchConversation(conversation) }
        let handles = chat.participants.isEmpty ? chat.addresses : chat.participants
        // With one person, the conversation's own title already says who it is.
        if !chat.isGroup, !options.includesAddresses, let name = chat.title { for h in handles { titled[h] = name } }
        let labels = handles.map(label), title = chat.title ?? labels.joined(separator: ", ")
        self.title = title
        var notes: [String] = []
        if options.from != nil || options.to != nil { notes.append("Only part of the conversation, by date.") }
        if !options.includesDeleted { notes.append("Items deleted or unsent in Messages are left out.") }
        if !options.includesMedia { notes.append("Photos, videos and files are left out.") }
        let listed = options.includesAddresses ? zip(labels, handles).map { $0 == $1 ? $0 : "\($0) (\($1))" } : labels
        let header = Header(title: title, people: listed, exportedAt: now, notes: notes)

        let name = Archive.safeName(title, limit: 60)
        let work = try makeFolder(name + " (unfinished)", in: parent)
        do {
            let writer: ExportWriter
            switch options.format {
            case .webPage: writer = try WebPageWriter(folder: work, header: header, timeZone: timeZone)
            case .json: writer = try JSONWriter(folder: work, header: header, options: options)
            case .pdf:
                #if canImport(AppKit)
                writer = try PDFWriter(folder: work, header: header, timeZone: timeZone)
                #else
                throw ArchiveError.cannotWrite("PDF")
                #endif
            }
            let counts = try writeAll(to: writer, folder: work, isGroup: chat.isGroup)
            try writer.finish()
            let final = try unusedURL(name, in: parent)
            do { try FileManager.default.moveItem(at: work, to: final) } catch { throw ArchiveError.cannotWrite(final.path) }
            return Result(folder: final, file: final.appendingPathComponent(writer.fileName),
                          messages: counts.messages, mediaFiles: counts.files, missingFiles: counts.missing)
        } catch {
            try? FileManager.default.removeItem(at: work) // made above, by us
            throw error
        }
    }

    private func writeAll(to writer: ExportWriter, folder: URL, isGroup: Bool) throws -> (messages: Int, files: Int, missing: Int) {
        let total = try archive.exportEstimate(of: conversation, options).messages
        var done = 0, files = 0, missing = 0
        var cursor = Archive.Cursor(sentAt: options.from.map { $0 - 1 } ?? .min, sourceRow: .max, id: .max)
        paging: while true {
            let page = try archive.messages(in: conversation, after: cursor, limit: 200)
            guard let last = page.last else { break }
            cursor = last.cursor
            for m in page {
                if isCancelled() { throw Cancelled() }
                if let to = options.to, m.sentAt >= to { break paging }
                guard includes(m) else { continue }
                try inPool {
                    let item = try item(m, folder: folder, isGroup: isGroup)
                    files += item.files.filter { $0.path != nil || $0.image != nil }.count
                    missing += item.files.filter { !$0.isSaved }.count
                    try writer.add(item)
                }
                done += 1
                if done % 50 == 0 { progress(done, max(total, done)) }
            }
        }
        progress(done, done)
        return (done, files, missing)
    }

    private func includes(_ m: Archive.Message) -> Bool { options.includesDeleted || (m.deletedSeenAt == nil && m.unsentAt == nil) }

    private func label(_ handle: String) -> String {
        nameFor(handle) ?? titled[handle] ?? (options.includesAddresses ? handle : people.name(for: handle))
    }

    private func item(_ m: Archive.Message, folder: URL, isGroup: Bool) throws -> Item {
        let replied = try m.replyTo.flatMap { try archive.message(guid: $0) }
        let reactions = try archive.reactions(to: m.guid).filter(includes).map {
            Item.Reaction(from: $0.isFromMe ? "me" : $0.sender.map(label) ?? "someone", address: options.includesAddresses ? $0.sender : nil,
                          symbol: $0.reactionSymbol, at: $0.sentAt)
        }
        let isJSON = options.format == .json
        return Item(message: m, sender: m.isFromMe ? "Me" : m.sender.map(label) ?? "Unknown", isGroup: isGroup,
                    quote: replied.map { !includes($0) ? "Message left out" : $0.text.isEmpty ? "Attachment" : $0.text },
                    reactions: reactions, files: try archive.attachments(for: m.guid).filter { isJSON || !$0.isLinkPreviewPart }.flatMap { try write($0, folder: folder) },
                    versions: isJSON ? try archive.versions(of: m.id) : [],
                    raw: isJSON && options.includesAddresses ? try archive.db.first("SELECT raw FROM message WHERE id = ?", [.int(m.id)]) { $0.text(0) } ?? nil : nil)
    }

    private static let shownByBrowsers: Set<String> = ["jpg", "jpeg", "png", "gif", "webp"]
    private static let largestImage: Int64 = 150_000_000

    private func write(_ a: Archive.Attachment, folder: URL) throws -> [Item.File] {
        let size = a.files.reduce(0) { $0 + $1.size }
        guard a.isSaved, options.includesMedia else {
            return [.init(name: a.name, mime: a.mime, size: size, path: nil, isSaved: a.isSaved, preview: nil, image: nil)]
        }
        let media = folder.appendingPathComponent("media")
        return try a.files.enumerated().map { n, f in
            let name = f.path.isEmpty ? a.name : (f.path as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension.lowercased()
            let isImage = a.mime?.hasPrefix("image/") == true || ["heic", "heif"].contains(ext) || Self.shownByBrowsers.contains(ext)
            var jpeg: Data?
            if isImage, f.size <= Self.largestImage, options.format == .pdf || (options.format == .webPage && !Self.shownByBrowsers.contains(ext)) {
                var data = Data()
                try archive.media.read(f.sha256) { data.append($0) }
                jpeg = ImagePreview.jpeg(from: data, longestSide: options.format == .pdf ? 1200 : 1600)
            }
            // A PDF holds its pictures itself.
            if options.format == .pdf, let jpeg { return .init(name: name, mime: a.mime, size: f.size, path: nil, isSaved: true, preview: nil, image: jpeg) }

            do { try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { throw ArchiveError.cannotWrite(media.path) }
            let stem = a.files.count > 1 ? "\(a.id)-\(n)-" : "\(a.id)-", file = stem + Archive.safeName(name, hasPrefix: true)
            let url = media.appendingPathComponent(file)
            try archive.media.export(f.sha256, to: url)
            didWriteFile(url)
            var preview: String?
            if let jpeg {
                preview = "media/\(stem)preview.jpg"
                try Self.create(folder.appendingPathComponent(preview!), with: jpeg)
            } else if isImage, options.format == .webPage, Self.shownByBrowsers.contains(ext) { preview = "media/" + file }
            return .init(name: name, mime: a.mime, size: f.size, path: "media/" + file, isSaved: true, preview: preview, image: nil)
        }
    }

    // MARK: Files

    static func create(_ url: URL, with data: Data = Data()) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw ArchiveError.cannotWrite(url.path) }
    }

    private func unusedURL(_ name: String, in parent: URL) throws -> URL {
        for n in 1...999 {
            let url = parent.appendingPathComponent(n == 1 ? name : "\(name) \(n)")
            if !FileManager.default.fileExists(atPath: url.path) { return url }
        }
        throw ArchiveError.cannotWrite(parent.path)
    }

    private func makeFolder(_ name: String, in parent: URL) throws -> URL {
        let url = try unusedURL(name, in: parent)
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) } catch { throw ArchiveError.cannotWrite(url.path) }
        return url
    }

    private func inPool(_ body: () throws -> Void) throws {
        #if canImport(ObjectiveC)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }
}

/// "Person 1", "Person 2" and so on for people without a name. Shared by all parts of one export,
/// so one person is called the same everywhere and two people never share a number.
public final class UnnamedPeople {
    private var names: [String: String] = [:]
    public init() {}
    func name(for handle: String) -> String {
        let key = Archive.senderKey(handle)
        if names[key] == nil { names[key] = "Person \(names.count + 1)" }
        return names[key]!
    }
}

protocol ExportWriter {
    var fileName: String { get }
    func add(_ item: ConversationExporter.Item) throws
    func finish() throws
}

/// Text output in pieces, so a long chat does not fill the memory.
final class TextFile {
    private let handle: FileHandle, path: String
    private var buffer = Data()

    init(_ url: URL) throws {
        try ConversationExporter.create(url)
        guard let h = try? FileHandle(forWritingTo: url) else { throw ArchiveError.cannotWrite(url.path) }
        (handle, path) = (h, url.path)
    }

    func write(_ text: String) throws {
        buffer.append(contentsOf: text.utf8)
        if buffer.count > 1 << 18 { try flush() }
    }

    private func flush() throws {
        do { try handle.write(contentsOf: buffer) } catch { throw ArchiveError.cannotWrite(path) }
        buffer.removeAll(keepingCapacity: true)
    }

    func close() throws {
        try flush()
        do { try handle.close() } catch { throw ArchiveError.cannotWrite(path) }
    }
}

extension Archive {
    /// A file name made from somebody else's text: no path parts, no hidden files, no characters that disguise the extension.
    /// `hasPrefix`: the caller puts something in front, so a leading dot does no harm.
    public static func safeName(_ name: String, limit: Int = 80, hasPrefix: Bool = false) -> String {
        let cleaned = String(String.UnicodeScalarView(name.unicodeScalars.map { s in
            let isBad = "/\\:".unicodeScalars.contains(s) || s.value < 32 || s.value == 127 || (0x2028...0x202E).contains(s.value) || (0x2066...0x2069).contains(s.value)
            return isBad ? "_" : s
        }))
        // Keep the end: it has the extension. A title keeps its beginning.
        let short = (cleaned as NSString).pathExtension.isEmpty ? String(cleaned.prefix(limit)) : String(cleaned.suffix(limit))
        let trimmed = short.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "file" : trimmed.hasPrefix(".") && !hasPrefix ? "_" + trimmed : trimmed
    }

    public struct ExportEstimate: Equatable, Sendable {
        public let messages, mediaFiles: Int, mediaBytes: Int64
        public init(messages: Int, mediaFiles: Int, mediaBytes: Int64) { (self.messages, self.mediaFiles, self.mediaBytes) = (messages, mediaFiles, mediaBytes) }
    }

    public func exportEstimate(of conversation: Int64, _ o: ExportOptions) throws -> ExportEstimate {
        let from = "FROM message m JOIN address a USING (chat_key) "
        let condition = " WHERE a.conversation_id = ? AND m.sent_at >= ? AND m.sent_at < ? AND m.react_type NOT BETWEEN 2000 AND 3999"
            + (o.includesDeleted ? "" : " AND m.deleted_seen_at IS NULL AND m.unsent_at IS NULL")
        let values: [SQLValue] = [.int(conversation), .int(o.from ?? .min), .int(o.to ?? .max)]
        let messages = try db.first("SELECT COUNT(*) " + from + condition, values) { Int($0.int(0)) } ?? 0
        guard o.includesMedia else { return .init(messages: messages, mediaFiles: 0, mediaBytes: 0) }
        return try db.first("SELECT COUNT(*), COALESCE(SUM(f.size), 0) " + from
            + "JOIN attachment t ON t.message_guid = m.guid JOIN attachment_file f ON f.attachment_id = t.id" + condition
            + (o.format == .json ? "" : " AND t.name NOT LIKE '%.pluginPayloadAttachment'"), values) {
            .init(messages: messages, mediaFiles: Int($0.int(0)), mediaBytes: $0.int(1))
        } ?? .init(messages: messages, mediaFiles: 0, mediaBytes: 0)
    }
}

extension Archive.Message {
    public var reactionSymbol: String {
        switch reactType {
        case 2000: "❤️"
        case 2001: "👍"
        case 2002: "👎"
        case 2003: "😂"
        case 2004: "‼️"
        case 2005: "❓"
        default: reactEmoji ?? "Sticker"
        }
    }
}

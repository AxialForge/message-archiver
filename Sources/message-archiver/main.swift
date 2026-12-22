import ArchiveCore
import Foundation

let usage = """
message-archiver <command> [options]

  run                    archive anything new (creates the archive the first time)
  status                 what is archived, and how far
  list [--sort recent|name|number]
  show <conversation>    print the latest messages
  search <words>
  calls                  print the latest calls
  missing                attachments not on this Mac yet
  export-media <folder>  write decrypted copies of all media
  export <conversation> <folder> [--format web|pdf|json]
                         write one conversation, not encrypted
  backup <folder> [--packs yes]
                         make a restore point in that folder, encrypted
  restore <backup> <new folder>
                         needs only the backup and the recovery key (in --key-file)
  export-all <folder>    every chat and the call log, not encrypted
  merge <from> <into>    join two conversations
  split <address>        undo a merge for one address
  verify                 check every stored file
  recovery-key           print the key that opens this archive

  --archive <folder>     default ~/Message Archive
  --messages <file>      default ~/Library/Messages/chat.db
  --calls <file>         default the Mac's call history
  --home <folder>        what "~" means in attachment paths
  --key-file <file>      keep the key in a file, not the Keychain (testing only)
"""

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

var options: [String: String] = [:], words: [String] = []
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let a = arguments.removeFirst()
    if a.hasPrefix("--") {
        guard ["--archive", "--messages", "--calls", "--home", "--key-file", "--sort", "--format", "--packs"].contains(a), !arguments.isEmpty else { fail(usage) }
        options[a] = arguments.removeFirst()
    } else { words.append(a) }
}
guard let command = words.first else { fail(usage) }
let rest = Array(words.dropFirst())
let folder = URL(fileURLWithPath: options["--archive"] ?? NSHomeDirectory() + "/Message Archive")

func keyStore(_ id: String) -> KeyStore {
    if let file = options["--key-file"] { return FileKeyStore(URL(fileURLWithPath: file)) }
    #if canImport(Security)
    return KeychainKeyStore(archiveID: id)
    #else
    fail("Use --key-file on this system.")
    #endif
}

let clock = DateFormatter()
clock.dateFormat = "yyyy-MM-dd HH:mm"
func date(_ ms: Int64) -> String { clock.string(from: Date(timeIntervalSince1970: Double(ms) / 1000)) }
func number(_ i: Int) -> Int64 {
    guard rest.count > i, let n = Int64(rest[i]) else { fail(usage) }
    return n
}
func line(_ m: Archive.Message) -> String {
    var marks: [String] = []
    if m.editedAt != nil { marks.append("edited") }
    if m.unsentAt != nil { marks.append("unsent") }
    if m.deletedSeenAt != nil { marks.append("deleted from Messages, kept here") }
    return "\(date(m.sentAt))  \(m.isFromMe ? "Me" : m.sender ?? "?"): \(m.text)" + (marks.isEmpty ? "" : "  [\(marks.joined(separator: ", "))]")
}

do {
    if command == "restore" {
        guard rest.count == 2, let file = options["--key-file"], let key = try FileKeyStore(URL(fileURLWithPath: file)).load() else { fail(usage) }
        let set = try BackupSet(at: URL(fileURLWithPath: rest[0]))
        guard let newest = set.snapshots().first else { fail("There is no complete restore point.") }
        let r = try Restorer(set, key: key).restore(newest, to: URL(fileURLWithPath: rest[1]))
        print("Restored \(r.messages) messages to \(r.folder.path). \(r.lostMedia) media files could not be restored.")
        exit(0)
    }
    let archive: Archive
    if Archive.exists(at: folder) {
        archive = try Archive.open(at: folder, keyStore: keyStore)
    } else {
        guard command == "run" else { fail("No archive at \(folder.path). Use 'run' to create one.") }
        let made = try Archive.create(at: folder, keyStore: keyStore)
        archive = made.archive
        print("New archive: \(folder.path)\n\nRecovery key. Store it away from this Mac:\n\n  \(made.key.recoveryKey)\n")
    }

    switch command {
    case "run":
        let paths = SourcePaths(messages: options["--messages"], calls: options["--calls"], home: options["--home"] ?? NSHomeDirectory())
        let s = try Importer(archive: archive, paths: paths).run()
        print("Messages: \(s.newMessages) new, \(s.changedMessages) changed")
        print("Media:    \(s.newMedia) saved, \(s.missingMedia) missing")
        print("Calls:    \(s.newCalls) new")
        s.notes.forEach { print("Note: \($0)") }
        if s.missingMedia > 0 { print("Missing files are probably still in iCloud. Open those chats in Messages, then run again before deleting anything.") }
    case "status":
        let s = try archive.status()
        print("Archived through: \(s.archivedThrough.map(date) ?? "never")")
        print("Messages: \(s.messages) (\(s.deletedButKept) deleted from Messages, kept here)")
        print("Media:    \(s.mediaFiles) files, \(s.mediaBytes / 1_000_000) MB, \(s.missingMedia) missing")
        print("Calls:    \(s.calls)")
        if let p = s.lastProblem { print("Last check did not finish: \(p)") }
        for g in try archive.gaps() { print("No check between \(date(g.from)) and \(date(g.to))") }
    case "list":
        guard let sort = Archive.Sort(rawValue: options["--sort"] ?? "recent") else { fail(usage) }
        for c in try archive.conversations(sort: sort) {
            print("\(c.id)\t\(c.messageCount)\t\(date(c.lastMessageAt))\t\(c.title ?? c.participants.joined(separator: ", "))\t[\(c.addresses.joined(separator: ", "))]")
        }
    case "show": for m in try archive.messages(in: number(0)) { print(line(m)) }
    case "search":
        for hit in try archive.search(rest.joined(separator: " ")) { print("[\(hit.conversation)] \(line(hit.message))") }
    case "calls":
        for c in try archive.calls() {
            print("\(date(c.startedAt))  \(c.kind)  \(c.outgoing ? "to" : "from") \(c.address ?? "unknown")  \(c.answered ? "\(Int(c.duration)) s" : "not answered")")
        }
    case "missing": for a in try archive.missingAttachments() { print("\(a.name)\t\(a.problem ?? "")") }
    case "merge": try archive.merge(number(0), into: number(1)); print("Merged.")
    case "split":
        guard let key = rest.first else { fail(usage) }
        try archive.split(key)
        print("Split.")
    case "export-media":
        guard let target = rest.first else { fail(usage) }
        let out = URL(fileURLWithPath: target)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        print("\(try archive.exportMedia(to: out)) files written to \(out.path). They are not encrypted.")
    case "export":
        guard rest.count == 2, let format = ["web": ExportOptions.Format.webPage, "pdf": .pdf, "json": .json][options["--format"] ?? "web"] else { fail(usage) }
        var o = ExportOptions()
        (o.format, o.includesAddresses) = (format, true) // no contact names here, so numbers are all there is
        let out = URL(fileURLWithPath: rest[1])
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let r = try ConversationExporter(archive: archive, conversation: number(0), options: o).run(into: out)
        print("\(r.messages) messages and \(r.mediaFiles) files written to \(r.folder.path). They are not encrypted.")
        if r.missingFiles > 0 { print("\(r.missingFiles) files are not in the archive yet.") }
    case "export-all":
        guard let target = rest.first, let format = ["web": ExportOptions.Format.webPage, "pdf": .pdf, "json": .json][options["--format"] ?? "web"] else { fail(usage) }
        var o = ExportOptions()
        (o.format, o.includesAddresses) = (format, true)
        let r = try ArchiveExporter(archive: archive, options: o).run(into: URL(fileURLWithPath: target))
        print("\(r.messages) messages and \(r.mediaFiles) files written to \(r.folder.path). They are not encrypted.")
    case "backup":
        guard let target = rest.first else { fail(usage) }
        let r = try BackupRunner(archive: archive, into: URL(fileURLWithPath: target), style: options["--packs"] == nil ? .files : .packs).run()
        print("Restore point \(r.snapshot.name): \(r.snapshot.messages) messages, \(r.copiedFiles) new media files copied to \(r.set.path)")
        if r.snapshot.missingMedia > 0 { print("\(r.snapshot.missingMedia) media files are damaged or gone.") }
    case "verify":
        let problems = try archive.verify()
        problems.forEach { print($0) }
        if !problems.isEmpty { fail("\(problems.count) problems found.") }
        print("Everything checks out.")
    case "recovery-key":
        guard let key = try keyStore(archive.id).load() else { throw ArchiveError.keyMissing }
        print(key.recoveryKey)
    default: fail(usage)
    }
} catch { fail("\(error)") }

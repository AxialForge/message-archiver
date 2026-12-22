import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One archive folder: `archive.db` (encrypted), `media/` (encrypted), `archive.json` (its ID, not secret).
public final class Archive {
    public let folder: URL
    public let id: String
    public let db: Database
    public let media: MediaStore
    let databaseKey: Data

    static let schemaVersion: Int64 = 3
    private static let info = "archive.json"

    /// Creates an archive and saves its key. Show `key.recoveryKey` to the user once.
    public static func create(at folder: URL, keyStore: (String) -> KeyStore) throws -> (archive: Archive, key: MasterKey) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw ArchiveError.cannotWrite(folder.path) }
        guard !exists(at: folder), !FileManager.default.fileExists(atPath: folder.appendingPathComponent("archive.db").path)
        else { throw ArchiveError.archiveExists(folder.path) }
        let id = UUID().uuidString, key = MasterKey()
        try keyStore(id).save(key)
        // The ID is written before the database, so an interrupted setup can still be opened.
        do {
            try JSONSerialization.data(withJSONObject: ["id": id, "format": 1], options: [.sortedKeys])
                .write(to: folder.appendingPathComponent(info), options: .atomic)
        } catch { throw ArchiveError.cannotWrite(folder.path) }
        return (try Archive(folder: folder, id: id, key: key), key)
    }

    public static func exists(at folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(info).path)
    }

    public static func open(at folder: URL, keyStore: (String) -> KeyStore) throws -> Archive {
        let id = try archiveID(at: folder)
        guard let key = try keyStore(id).load() else { throw ArchiveError.keyMissing }
        return try Archive(folder: folder, id: id, key: key)
    }

    public static func open(at folder: URL, key: MasterKey) throws -> Archive {
        try Archive(folder: folder, id: archiveID(at: folder), key: key)
    }

    private static func archiveID(at folder: URL) throws -> String {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(info)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = object["id"] as? String
        else { throw ArchiveError.sourceNotFound(folder.path) }
        return id
    }

    private init(folder: URL, id: String, key: MasterKey) throws {
        self.folder = folder
        self.id = id
        let path = folder.appendingPathComponent("archive.db").path
        databaseKey = key.databaseKey
        db = try Database(path: path, key: databaseKey)
        do { _ = try db.integer("SELECT COUNT(*) FROM sqlite_master") } catch let e as DatabaseError where e.code == 26 { // NOTADB
            throw ArchiveError.wrongKey
        }
        chmod(path, 0o600)
        media = try MediaStore(root: folder.appendingPathComponent("media"), key: key)
        try db.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON")
        let version = try db.integer("PRAGMA user_version")
        guard version <= Self.schemaVersion else { throw ArchiveError.newerArchive(version) }
        if version < 1 { try db.transaction { try db.execute(Self.schema1 + "PRAGMA user_version = 1;") } }
        if version < 2 { try db.transaction { try db.execute(Self.schema2 + "PRAGMA user_version = 2;") } }
        if version < 3 { try db.transaction { try db.execute(Self.schema3 + "PRAGMA user_version = 3;") } }
        // Later formats: add `if version < 4 { ... }`. Never edit an older step: real archives use them.
    }

    /// One writer at a time, across processes. Released when dropped, or when the process dies.
    func lock() throws -> AnyObject {
        final class Lock { let fd: Int32; init(_ fd: Int32) { self.fd = fd }; deinit { close(fd) } }
        let fd = openForLock(folder.appendingPathComponent(".lock").path)
        guard fd >= 0 else { throw ArchiveError.cannotWrite(folder.path) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw ArchiveError.alreadyRunning }
        return Lock(fd)
    }

    // A message belongs to an address (`chat_key`), and an address to a conversation.
    // Merging only repoints addresses, so it can be undone exactly.
    static let schema3 = """
    -- Categories. `kind` marks the four the app sorts into by itself.
    CREATE TABLE label (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE, color TEXT NOT NULL, kind TEXT UNIQUE, position INTEGER NOT NULL);
    INSERT INTO label (name, color, kind, position) VALUES ('Personal', 'blue', 'personal', 1), ('Work', 'purple', 'work', 2),
      ('Services', 'teal', 'services', 3), ('Security', 'red', 'security', 4);
    CREATE TABLE sender_label (sender TEXT PRIMARY KEY, label_id INTEGER NOT NULL REFERENCES label(id));

    """

    static let schema2 = """
    -- What Messages itself thinks of a chat: its own filter number, and whether that means junk.
    ALTER TABLE address ADD COLUMN apple_filter INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE address ADD COLUMN is_flagged INTEGER NOT NULL DEFAULT 0;
    -- What the user decided, by sender, for texts and calls.
    CREATE TABLE sender_mark (sender TEXT PRIMARY KEY, is_spam INTEGER NOT NULL, marked_at INTEGER NOT NULL);
    CREATE TABLE kept_apart (a INTEGER NOT NULL, b INTEGER NOT NULL, PRIMARY KEY (a, b));

    """

    static let schema1 = """
    CREATE TABLE conversation (id INTEGER PRIMARY KEY, title TEXT, created_at INTEGER NOT NULL);
    CREATE TABLE address (
      chat_key TEXT PRIMARY KEY,
      conversation_id INTEGER NOT NULL REFERENCES conversation(id),
      home_conversation_id INTEGER NOT NULL REFERENCES conversation(id),
      display_name TEXT NOT NULL DEFAULT '', is_group INTEGER NOT NULL DEFAULT 0, source_guid TEXT);
    CREATE INDEX address_conversation ON address(conversation_id);
    CREATE TABLE participant (chat_key TEXT NOT NULL REFERENCES address(chat_key), handle TEXT NOT NULL, PRIMARY KEY (chat_key, handle));

    CREATE TABLE run (
      id INTEGER PRIMARY KEY, trigger TEXT NOT NULL, started_at INTEGER NOT NULL, finished_at INTEGER,
      status TEXT NOT NULL, new_messages INTEGER NOT NULL DEFAULT 0, changed_messages INTEGER NOT NULL DEFAULT 0,
      new_media INTEGER NOT NULL DEFAULT 0, new_calls INTEGER NOT NULL DEFAULT 0,
      missing_media INTEGER NOT NULL DEFAULT 0, note TEXT);

    -- All times are Unix milliseconds.
    CREATE TABLE message (
      id INTEGER PRIMARY KEY, guid TEXT NOT NULL UNIQUE,
      chat_key TEXT NOT NULL REFERENCES address(chat_key),
      sent_at INTEGER NOT NULL, sender TEXT, is_from_me INTEGER NOT NULL, service TEXT,
      text TEXT NOT NULL DEFAULT '', item_type INTEGER NOT NULL DEFAULT 0, group_title TEXT,
      reply_to TEXT, react_to TEXT, react_type INTEGER NOT NULL DEFAULT 0, react_emoji TEXT, balloon TEXT,
      delivered_at INTEGER, read_at INTEGER, edited_at INTEGER, unsent_at INTEGER,
      deleted_seen_at INTEGER, source_rowid INTEGER NOT NULL, fingerprint INTEGER NOT NULL,
      raw TEXT NOT NULL, first_run INTEGER NOT NULL REFERENCES run(id));
    CREATE INDEX message_order ON message(chat_key, sent_at, source_rowid);
    CREATE INDEX message_reactions ON message(react_to) WHERE react_to IS NOT NULL;
    CREATE TABLE message_version (
      id INTEGER PRIMARY KEY, message_id INTEGER NOT NULL REFERENCES message(id),
      replaced_at INTEGER NOT NULL, text TEXT NOT NULL, raw TEXT NOT NULL);
    CREATE INDEX message_version_of ON message_version(message_id);

    CREATE TABLE attachment (
      id INTEGER PRIMARY KEY, guid TEXT NOT NULL, message_guid TEXT NOT NULL REFERENCES message(guid),
      name TEXT NOT NULL, mime TEXT, uti TEXT, expected_size INTEGER,
      saved_at INTEGER, last_problem TEXT, UNIQUE (guid, message_guid));
    CREATE INDEX attachment_message ON attachment(message_guid);
    CREATE INDEX attachment_missing ON attachment(id) WHERE saved_at IS NULL;
    -- Normally one row with an empty path. Bundles (folders) get one row per file inside.
    CREATE TABLE attachment_file (
      attachment_id INTEGER NOT NULL REFERENCES attachment(id), path TEXT NOT NULL,
      sha256 TEXT NOT NULL, size INTEGER NOT NULL, PRIMARY KEY (attachment_id, path));
    CREATE INDEX attachment_file_hash ON attachment_file(sha256);

    CREATE TABLE call (
      id INTEGER PRIMARY KEY, source_id TEXT NOT NULL UNIQUE, address TEXT, started_at INTEGER NOT NULL,
      duration REAL NOT NULL, kind TEXT NOT NULL, outgoing INTEGER NOT NULL, answered INTEGER NOT NULL,
      raw TEXT NOT NULL, first_run INTEGER NOT NULL REFERENCES run(id));
    CREATE INDEX call_started ON call(started_at);

    CREATE VIRTUAL TABLE message_fts USING fts5(text, content='message', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
    CREATE TRIGGER message_fts_insert AFTER INSERT ON message BEGIN
      INSERT INTO message_fts(rowid, text) VALUES (new.id, new.text); END;
    CREATE TRIGGER message_fts_update AFTER UPDATE OF text ON message BEGIN
      INSERT INTO message_fts(message_fts, rowid, text) VALUES ('delete', old.id, old.text);
      INSERT INTO message_fts(rowid, text) VALUES (new.id, new.text); END;

    -- The archive never loses history, even if app code has a bug.
    CREATE TRIGGER message_keep BEFORE DELETE ON message BEGIN SELECT RAISE(ABORT, 'archived messages cannot be deleted'); END;
    CREATE TRIGGER version_keep BEFORE DELETE ON message_version BEGIN SELECT RAISE(ABORT, 'archived versions cannot be deleted'); END;
    CREATE TRIGGER file_keep BEFORE DELETE ON attachment_file BEGIN SELECT RAISE(ABORT, 'archived files cannot be deleted'); END;
    CREATE TRIGGER call_keep BEFORE DELETE ON call BEGIN SELECT RAISE(ABORT, 'archived calls cannot be deleted'); END;

    """
}

private func openForLock(_ path: String) -> Int32 { open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600) }

func nowMilliseconds() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

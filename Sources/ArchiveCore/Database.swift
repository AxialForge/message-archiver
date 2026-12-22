import CSQLCipher
import Foundation

public enum SQLValue: Equatable, Sendable {
    case null
    case int(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    static func optional(_ v: String?) -> SQLValue { v.map { .text($0) } ?? .null }
    static func optional(_ v: Int64?) -> SQLValue { v.map { .int($0) } ?? .null }
}

public struct DatabaseError: Error, CustomStringConvertible, Sendable {
    public let code: Int32
    public let message: String
    public var description: String { "SQLite error \(code): \(message)" }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A small wrapper over SQLite. Use one instance from one thread at a time.
public final class Database {
    let handle: OpaquePointer

    /// Once per process. SQLite says it is ready before SQLCipher has finished setting itself up, so two threads
    /// that open their first database at the same instant could fail.
    private static let started: Int32 = sqlite3_initialize()

    public enum Mode { case readOnly, readWrite }

    /// - Parameter key: 32 raw bytes for an encrypted database, nil for a plain one.
    public init(path: String, mode: Mode = .readWrite, key: Data? = nil) throws {
        guard Self.started == SQLITE_OK else { throw DatabaseError(code: Self.started, message: "SQLite did not start") }
        var h: OpaquePointer?
        let flags = mode == .readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let rc = sqlite3_open_v2(path, &h, flags | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let h else {
            let message = h.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close_v2(h)
            throw DatabaseError(code: rc, message: message)
        }
        handle = h
        sqlite3_busy_timeout(h, 10_000)
        if let key {
            // SQLCipher logs to the console by default. Errors are thrown here instead.
            sqlite3_exec(h, "PRAGMA cipher_log_level = NONE", nil, nil, nil)
            let spec = "x'" + hex(key) + "'"
            let keyed = sqlite3_key_v2(h, "main", spec, Int32(spec.utf8.count))
            guard keyed == SQLITE_OK else { throw error(keyed) }
        }
    }

    deinit { sqlite3_close_v2(handle) }

    func error(_ code: Int32) -> DatabaseError {
        DatabaseError(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }

    public func execute(_ sql: String) throws {
        let rc = sqlite3_exec(handle, sql, nil, nil, nil)
        guard rc == SQLITE_OK else { throw error(rc) }
    }

    public func prepare(_ sql: String) throws -> Statement { try Statement(self, sql) }

    public func run(_ sql: String, _ values: SQLValue...) throws { try prepare(sql).run(values) }

    /// Calls `body` once per row.
    public func each(_ sql: String, _ values: [SQLValue] = [], _ body: (Statement) throws -> Void) throws {
        let s = try prepare(sql)
        try s.bind(values)
        while try s.step() { try body(s) }
    }

    public func rows<T>(_ sql: String, _ values: [SQLValue] = [], _ map: (Statement) throws -> T) throws -> [T] {
        var out: [T] = []
        try each(sql, values) { out.append(try map($0)) }
        return out
    }

    public func first<T>(_ sql: String, _ values: [SQLValue] = [], _ map: (Statement) throws -> T) throws -> T? {
        let s = try prepare(sql)
        try s.bind(values)
        return try s.step() ? map(s) : nil
    }

    public func integer(_ sql: String, _ values: SQLValue...) throws -> Int64 {
        try first(sql, values) { $0.int(0) } ?? 0
    }

    public var lastInsertID: Int64 { sqlite3_last_insert_rowid(handle) }

    /// Everything in `body` lands, or none of it does.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// Copies the whole database through SQLite's backup interface.
    func copyPages(to target: Database) throws {
        guard let b = sqlite3_backup_init(target.handle, "main", handle, "main") else { throw target.error(sqlite3_errcode(target.handle)) }
        var rc = SQLITE_OK
        repeat {
            rc = sqlite3_backup_step(b, 1000)
            if rc == SQLITE_BUSY || rc == SQLITE_LOCKED { sqlite3_sleep(50) }
        } while rc == SQLITE_OK || rc == SQLITE_BUSY || rc == SQLITE_LOCKED
        sqlite3_backup_finish(b)
        guard rc == SQLITE_DONE else { throw target.error(rc) }
    }

    public func columns(of table: String) throws -> Set<String> {
        Set(try rows("SELECT name FROM pragma_table_info(?)", [.text(table)]) { $0.text(0) ?? "" })
    }
}

public final class Statement {
    private let db: Database
    private let handle: OpaquePointer

    init(_ db: Database, _ sql: String) throws {
        var s: OpaquePointer?
        let rc = sqlite3_prepare_v2(db.handle, sql, -1, &s, nil)
        guard rc == SQLITE_OK, let s else { throw db.error(rc) }
        self.db = db
        handle = s
    }

    deinit { sqlite3_finalize(handle) }

    public func bind(_ values: [SQLValue]) throws {
        sqlite3_reset(handle)
        sqlite3_clear_bindings(handle)
        for (n, value) in values.enumerated() {
            let i = Int32(n + 1)
            let rc: Int32
            switch value {
            case .null: rc = sqlite3_bind_null(handle, i)
            case .int(let v): rc = sqlite3_bind_int64(handle, i, v)
            case .real(let v): rc = sqlite3_bind_double(handle, i, v)
            // Explicit length, so text holding a NUL is not cut short.
            case .text(let v): rc = sqlite3_bind_text(handle, i, v, Int32(v.utf8.count), transient)
            case .blob(let v):
                rc = v.isEmpty ? sqlite3_bind_zeroblob(handle, i, 0)
                    : v.withUnsafeBytes { sqlite3_bind_blob(handle, i, $0.baseAddress, Int32($0.count), transient) }
            }
            guard rc == SQLITE_OK else { throw db.error(rc) }
        }
    }

    public func step() throws -> Bool {
        let rc = sqlite3_step(handle)
        if rc == SQLITE_ROW { return true }
        if rc == SQLITE_DONE { return false }
        throw db.error(rc)
    }

    public func run(_ values: [SQLValue]) throws {
        try bind(values)
        while try step() {}
        sqlite3_reset(handle)
    }

    public func reset() { sqlite3_reset(handle) }

    public var columnCount: Int { Int(sqlite3_column_count(handle)) }
    public func columnName(_ i: Int) -> String { String(cString: sqlite3_column_name(handle, Int32(i))) }
    public func isNull(_ i: Int) -> Bool { sqlite3_column_type(handle, Int32(i)) == SQLITE_NULL }
    public func int(_ i: Int) -> Int64 { sqlite3_column_int64(handle, Int32(i)) }
    public func optionalInt(_ i: Int) -> Int64? { isNull(i) ? nil : int(i) }
    public func double(_ i: Int) -> Double { sqlite3_column_double(handle, Int32(i)) }

    public func text(_ i: Int) -> String? {
        guard let p = sqlite3_column_text(handle, Int32(i)) else { return nil }
        let n = Int(sqlite3_column_bytes(handle, Int32(i)))
        return String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
    }

    public func blob(_ i: Int) -> Data? {
        guard !isNull(i) else { return nil }
        guard let p = sqlite3_column_blob(handle, Int32(i)) else { return Data() }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(handle, Int32(i))))
    }

    public func value(_ i: Int) -> SQLValue {
        switch sqlite3_column_type(handle, Int32(i)) {
        case SQLITE_INTEGER: return .int(int(i))
        case SQLITE_FLOAT: return .real(double(i))
        case SQLITE_TEXT: return .text(text(i) ?? "")
        case SQLITE_BLOB: return .blob(blob(i) ?? Data())
        default: return .null
        }
    }
}

func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    let digits = Array("0123456789abcdef".utf8)
    var out: [UInt8] = []
    for b in bytes { out.append(digits[Int(b >> 4)]); out.append(digits[Int(b & 15)]) }
    return String(decoding: out, as: UTF8.self)
}

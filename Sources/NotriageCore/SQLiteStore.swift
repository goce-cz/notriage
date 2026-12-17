import Foundation
import SQLite3

/// Error thrown by SQLiteStore, carrying SQLite's own message.
public struct SQLiteError: Error, CustomStringConvertible, LocalizedError {
    public var operation: String
    public var code: Int32
    public var message: String
    public var description: String { "SQLite error \(code) during \(operation): \(message)" }
    public var errorDescription: String? { description }
}

/// StateStore backed by a SQLite file, using the system SQLite.
///
/// Threading: one connection, no internal locking. Use an instance from one thread at a time
/// (e.g. only from the main actor, or behind your own serial queue).
///
/// Dates are stored as REAL seconds since 1970-01-01 UTC (`timeIntervalSince1970`). This round-trips whole-second
/// dates (what Codable ISO 8601 produces) exactly, and finer dates to well under a microsecond.
///
/// Schema version is kept in `PRAGMA user_version` (currently 2: version 2 added the sent_to_agent columns). A file with a newer version is refused.
public final class SQLiteStore: StateStore {
    public static let schemaVersion: Int32 = 2
    private var db: OpaquePointer?

    /// ~/Library/Application Support/Notriage/state.sqlite
    public static func defaultPath() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Notriage").appendingPathComponent("state.sqlite").path
    }

    /// Opens (creating if needed) the database at `path`, creating parent directories and the table.
    public init(path: String) throws {
        let dir = (path as NSString).deletingLastPathComponent
        if !dir.isEmpty {
            do { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
            catch { throw SQLiteError(operation: "create directory \(dir)", code: -1, message: error.localizedDescription) }
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        if rc != SQLITE_OK {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(handle)
            throw SQLiteError(operation: "open \(path)", code: rc, message: msg)
        }
        db = handle
        sqlite3_busy_timeout(handle, 2000)
        try migrate()
    }

    deinit { sqlite3_close(db) }

    private func migrate() throws {
        let version = try queryInt("PRAGMA user_version")
        if version > Self.schemaVersion {
            throw SQLiteError(operation: "migrate", code: -1, message: "database schema version \(version) is newer than supported \(Self.schemaVersion)")
        }
        if version < 1 {
            try exec("""
                BEGIN;
                CREATE TABLE IF NOT EXISTS item_state (
                    key TEXT PRIMARY KEY NOT NULL,
                    snoozed_until REAL,
                    snoozed_at REAL,
                    checks_when_snoozed TEXT,
                    done_at REAL,
                    last_seen_at REAL
                );
                PRAGMA user_version = 1;
                COMMIT;
                """)
        }
        if version < 2 {
            try exec("""
                BEGIN;
                ALTER TABLE item_state ADD COLUMN sent_to_agent TEXT;
                ALTER TABLE item_state ADD COLUMN sent_to_agent_at REAL;
                PRAGMA user_version = 2;
                COMMIT;
                """)
        }
    }

    public func get(_ key: String) throws -> ItemState? {
        let stmt = try prepare("SELECT key, snoozed_until, snoozed_at, checks_when_snoozed, done_at, last_seen_at, sent_to_agent, sent_to_agent_at FROM item_state WHERE key = ?")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, key)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW else { throw error("get", rc) }
        return try row(stmt)
    }

    public func put(_ state: ItemState) throws {
        let stmt = try prepare("""
            INSERT OR REPLACE INTO item_state (key, snoozed_until, snoozed_at, checks_when_snoozed, done_at, last_seen_at,
                                              sent_to_agent, sent_to_agent_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, 1, state.key)
        try bind(stmt, 2, state.snoozedUntil)
        try bind(stmt, 3, state.snoozedAt)
        try bind(stmt, 4, state.checksWhenSnoozed?.rawValue)
        try bind(stmt, 5, state.doneAt)
        try bind(stmt, 6, state.lastSeenAt)
        try bind(stmt, 7, state.sentToAgent?.rawValue)
        try bind(stmt, 8, state.sentToAgentAt)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else { throw error("put", rc) }
    }

    public func all() throws -> [String: ItemState] {
        let stmt = try prepare("SELECT key, snoozed_until, snoozed_at, checks_when_snoozed, done_at, last_seen_at, sent_to_agent, sent_to_agent_at FROM item_state")
        defer { sqlite3_finalize(stmt) }
        var result: [String: ItemState] = [:]
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error("all", rc) }
            let s = try row(stmt)
            result[s.key] = s
        }
        return result
    }

    // MARK: - Helpers

    private func row(_ stmt: OpaquePointer) throws -> ItemState {
        guard let keyText = sqlite3_column_text(stmt, 0) else { throw SQLiteError(operation: "read row", code: -1, message: "NULL key") }
        var checks: CheckState?
        if let raw = sqlite3_column_text(stmt, 3) {
            let s = String(cString: raw)
            guard let c = CheckState(rawValue: s) else { throw SQLiteError(operation: "read row", code: -1, message: "unknown checks_when_snoozed value '\(s)'") }
            checks = c
        }
        // An unknown provider (written by a newer version) reads as no mark rather than failing the whole row.
        let provider = sqlite3_column_text(stmt, 6).flatMap { AgentProvider(rawValue: String(cString: $0)) }
        return ItemState(key: String(cString: keyText), snoozedUntil: date(stmt, 1), snoozedAt: date(stmt, 2),
                         checksWhenSnoozed: checks, doneAt: date(stmt, 4), lastSeenAt: date(stmt, 5),
                         sentToAgent: provider, sentToAgentAt: provider == nil ? nil : date(stmt, 7))
    }

    private func date(_ stmt: OpaquePointer, _ col: Int32) -> Date? {
        sqlite3_column_type(stmt, col) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, col))
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func bind(_ stmt: OpaquePointer, _ i: Int32, _ value: String?) throws {
        let rc = value.map { sqlite3_bind_text(stmt, i, $0, -1, Self.transient) } ?? sqlite3_bind_null(stmt, i)
        guard rc == SQLITE_OK else { throw error("bind", rc) }
    }

    private func bind(_ stmt: OpaquePointer, _ i: Int32, _ value: Date?) throws {
        let rc = value.map { sqlite3_bind_double(stmt, i, $0.timeIntervalSince1970) } ?? sqlite3_bind_null(stmt, i)
        guard rc == SQLITE_OK else { throw error("bind", rc) }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            sqlite3_finalize(stmt)
            throw error("prepare", rc)
        }
        return stmt
    }

    private func exec(_ sql: String) throws {
        var errmsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errmsg)
        if rc != SQLITE_OK {
            let msg = errmsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errmsg)
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw SQLiteError(operation: "exec", code: rc, message: msg)
        }
    }

    private func queryInt(_ sql: String) throws -> Int32 {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_ROW else { throw error(sql, rc) }
        return sqlite3_column_int(stmt, 0)
    }

    private func error(_ op: String, _ rc: Int32) -> SQLiteError {
        SQLiteError(operation: op, code: rc, message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection")
    }
}

import Foundation
import SQLite3
import Testing
@testable import NotriageCore

/// A fresh path inside a not-yet-existing nested temp directory.
func tempDBPath() -> (dir: URL, path: String) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notriage-tests-\(UUID().uuidString)")
    return (dir, dir.appendingPathComponent("nested/deeper/state.sqlite").path)
}

let whole = Date(timeIntervalSince1970: 1_800_000_000)

@Test func sqliteCreatesDirectoriesAndRoundTrips() throws {
    let (dir, path) = tempDBPath()
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = try SQLiteStore(path: path)
    #expect(FileManager.default.fileExists(atPath: path))
    #expect(try store.all().isEmpty)
    #expect(try store.get("acme/app#1") == nil)

    let full = ItemState(key: "acme/app#1", snoozedUntil: whole.addingTimeInterval(3600), snoozedAt: whole,
                         checksWhenSnoozed: .failure, doneAt: whole.addingTimeInterval(-60), lastSeenAt: whole.addingTimeInterval(1))
    let sparse = ItemState(key: "acme/app#2", lastSeenAt: whole)
    let empty = ItemState(key: "acme/app#3")
    for s in [full, sparse, empty] { try store.put(s) }

    #expect(try store.get(full.key) == full)
    #expect(try store.get(sparse.key) == sparse)
    #expect(try store.get(empty.key) == empty)
    #expect(try store.all() == [full.key: full, sparse.key: sparse, empty.key: empty])

    // Replace: fields set to nil must come back nil.
    let replaced = ItemState(key: full.key, doneAt: whole.addingTimeInterval(7200))
    try store.put(replaced)
    #expect(try store.get(full.key) == replaced)
    #expect(try store.all().count == 3)

    for c in [CheckState.success, .pending, .failure] {
        let s = ItemState(key: "acme/app#4", checksWhenSnoozed: c)
        try store.put(s)
        #expect(try store.get(s.key) == s)
    }

    // Reopen the file and read again.
    let expected = try store.all()
    let reopened = try SQLiteStore(path: path)
    #expect(try reopened.all() == expected)
    #expect(try reopened.get(full.key) == replaced)
}

@Test func sqliteRoundTripsCodableISODates() throws {
    let (dir, path) = tempDBPath()
    defer { try? FileManager.default.removeItem(at: dir) }
    let json = #"{"key":"o/r#7","snoozedUntil":"2027-03-29T07:00:00Z","snoozedAt":"2026-12-15T08:30:59Z","doneAt":"1999-01-01T00:00:00Z"}"#
    let decoded = try JSONDecoder.triage.decode(ItemState.self, from: Data(json.utf8))
    let store = try SQLiteStore(path: path)
    try store.put(decoded)
    let back = try #require(try SQLiteStore(path: path).get("o/r#7"))
    #expect(back == decoded)
    #expect(try JSONEncoder.triage.encode(back) == JSONEncoder.triage.encode(decoded))

    // Sub-second dates survive to well under a millisecond.
    let frac = ItemState(key: "o/r#8", lastSeenAt: Date(timeIntervalSince1970: 1_800_000_000.123456))
    try store.put(frac)
    let f = try #require(try store.get("o/r#8")?.lastSeenAt)
    #expect(abs(f.timeIntervalSince1970 - 1_800_000_000.123456) < 1e-5)
}

@Test func sqliteSetsSchemaVersion() throws {
    let (dir, path) = tempDBPath()
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try SQLiteStore(path: path)
    var db: OpaquePointer?
    #expect(sqlite3_open(path, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    #expect(sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil) == SQLITE_OK)
    defer { sqlite3_finalize(stmt) }
    #expect(sqlite3_step(stmt) == SQLITE_ROW)
    #expect(sqlite3_column_int(stmt, 0) == SQLiteStore.schemaVersion)
}

@Test func sqliteRefusesNewerSchema() throws {
    let (dir, path) = tempDBPath()
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try SQLiteStore(path: path)
    var db: OpaquePointer?
    sqlite3_open(path, &db)
    sqlite3_exec(db, "PRAGMA user_version = 99", nil, nil, nil)
    sqlite3_close(db)
    #expect(throws: SQLiteError.self) { try SQLiteStore(path: path) }
}

@Test func sqliteThrowsOnUnopenablePath() throws {
    let (dir, _) = tempDBPath()
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // The path is a directory, not a database file.
    #expect(throws: SQLiteError.self) { try SQLiteStore(path: dir.path) }
}

@Test func sqliteDefaultPath() {
    let p = SQLiteStore.defaultPath()
    #expect(p.hasSuffix("/Library/Application Support/Notriage/state.sqlite"))
    #expect(p.hasPrefix(NSHomeDirectory()))
}

import Foundation
import SQLite3
import Testing
@testable import NotriageCore

// "Address": the "sent to agent" mark in the state store and the agents settings. Uses `tempDBPath` and `whole`
// from SQLiteStoreTests.swift and `decodeSettings` from SettingsTests.swift.

@Test func sqliteRoundTripsSentToAgent() throws {
    let (dir, path) = tempDBPath()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try SQLiteStore(path: path)
    let sent = ItemState(key: "acme/app#1", sentToAgent: .codex, sentToAgentAt: whole)
    let both = ItemState(key: "acme/app#2", doneAt: whole, sentToAgent: .claude, sentToAgentAt: whole.addingTimeInterval(5))
    try store.put(sent)
    try store.put(both)
    #expect(try store.get(sent.key) == sent)
    #expect(try store.all()[both.key] == both)
    // Replacing with no mark clears it.
    try store.put(ItemState(key: sent.key))
    #expect(try store.get(sent.key) == ItemState(key: sent.key))
}

@Test func sqliteMigratesVersion1Databases() throws {
    let (dir, path) = tempDBPath()
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    // A database as version 1 wrote it, with one row.
    var db: OpaquePointer?
    #expect(sqlite3_open(path, &db) == SQLITE_OK)
    let v1 = """
        CREATE TABLE item_state (key TEXT PRIMARY KEY NOT NULL, snoozed_until REAL, snoozed_at REAL, checks_when_snoozed TEXT,
                                 done_at REAL, last_seen_at REAL);
        INSERT INTO item_state (key, snoozed_until, done_at) VALUES ('acme/app#7', 1800000000, 1799999000);
        PRAGMA user_version = 1;
        """
    #expect(sqlite3_exec(db, v1, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)

    let store = try SQLiteStore(path: path)
    let old = try store.get("acme/app#7")
    #expect(old == ItemState(key: "acme/app#7", snoozedUntil: whole, doneAt: whole.addingTimeInterval(-1000)))
    try store.put(ItemState(key: "acme/app#8", sentToAgent: .claude, sentToAgentAt: whole))
    #expect(try store.get("acme/app#8")?.sentToAgent == .claude)
    // Opening again does not migrate twice.
    let again = try SQLiteStore(path: path)
    #expect(try again.all().count == 2)
}

@Test func markDoneClearsTheAgentMark() {
    var s = ItemState(key: "a#1", snoozedUntil: whole, sentToAgent: .codex, sentToAgentAt: whole)
    s.markDone(at: whole.addingTimeInterval(60))
    #expect(s.doneAt == whole.addingTimeInterval(60) && s.sentToAgent == nil && s.sentToAgentAt == nil && s.snoozedUntil == whole)
}

@Test func agentSettingsDefaults() {
    let a = Settings().agents
    #expect(a.addressEnabled && a.claudeEnabled && a.codexEnabled && !a.fullTextSearch)
    #expect(a.prompt == "Triage the following notification(s) and suggest actions")
    #expect(a.folders.isEmpty && a.terminalApp == nil)
    #expect(a.enabledProviders == [.claude, .codex])
    #expect(a.resumeIn == .whereCreated && a.resumesWhereCreated)
}

@Test func agentSettingsOldFilesLoadWithDefaults() throws {
    #expect(try decodeSettings(#"{"ai": {"provider": "off"}}"#).agents == Settings.Agents())
    #expect(try decodeSettings(#"{"agents": {}}"#).agents == Settings.Agents())
    let s = try decodeSettings(#"{"agents": {"codexEnabled": false, "folders": [{"repo": "Acme/Web", "path": "/w"}]}}"#)
    #expect(s.agents.enabledProviders == [.claude] && s.agents.addressEnabled)
    #expect(s.agents.folder(for: "acme/web") == "/w" && s.agents.folder(for: "acme/api") == nil)
    #expect(throws: (any Error).self) { try decodeSettings(#"{"agents": {"addressEnabled": "yes"}}"#) }
    #expect(try decodeSettings(#"{"agents": {"resumeIn": "terminal"}}"#).agents.resumeIn == .terminal)
    #expect(try decodeSettings(#"{"agents": {"resumeIn": "elsewhere"}}"#).agents.resumeIn == .whereCreated)
}

@Test func agentSettingsRoundTrip() throws {
    var s = Settings()
    s.agents.addressEnabled = false
    s.agents.claudeEnabled = false
    s.agents.prompt = "Line one\nLine two"
    s.agents.fullTextSearch = true
    s.agents.terminalApp = "com.googlecode.iterm2"
    s.agents.resumeIn = .terminal
    s.agents.setFolder("/a", for: "acme/api")
    s.agents.setFolder("/b", for: "ACME/api")   // replaces, case-insensitively
    s.agents.setFolder("/w", for: "acme/web")
    #expect(s.agents.folders == [.init(repo: "acme/api", path: "/b"), .init(repo: "acme/web", path: "/w")])
    #expect(try SettingsStore.decode(SettingsStore.encode(s)) == s)
}

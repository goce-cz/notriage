import Foundation
import Testing
@testable import NotriageCore

// Fixture homes with both session layouts. Nothing here touches the real ~/.claude or ~/.codex, except the
// opt-in benchmark at the end (NOTRIAGE_AGENT_BENCH=1), which only reads.

private func jsonValue(_ v: Any) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes]), encoding: .utf8)!
}

private struct FixtureHome {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("notriage-agents-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    @discardableResult
    func write(_ rel: String, _ lines: [String], modified: Date) -> URL {
        let f = url.appendingPathComponent(rel)
        try! FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! (lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).write(to: f, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: f.path)
        return f
    }
    func remove() { try? FileManager.default.removeItem(at: url) }
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

// Claude lines
private func cUser(_ text: Any, cwd: String, sid: String, meta: Bool = false, sidechain: Bool = false, origin: String? = nil) -> String {
    var o: [String: Any] = ["type": "user", "cwd": cwd, "sessionId": sid, "isSidechain": sidechain, "entrypoint": "claude-desktop",
                            "message": ["role": "user", "content": text]]
    if meta { o["isMeta"] = true }
    if let origin { o["origin"] = ["kind": origin] }
    return jsonValue(o)
}
private func cAssistant(_ text: String, cwd: String, sid: String) -> String {
    jsonValue(["type": "assistant", "cwd": cwd, "sessionId": sid, "isSidechain": false,
               "message": ["role": "assistant", "content": [["type": "text", "text": text], ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls zebracommand"]]]]] as [String: Any])
}
private func cToolResult(_ text: String, cwd: String, sid: String) -> String {
    jsonValue(["type": "user", "cwd": cwd, "sessionId": sid, "isSidechain": false,
               "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": text]]]] as [String: Any])
}
private func cTitle(_ t: String, sid: String) -> String { jsonValue(["type": "custom-title", "customTitle": t, "sessionId": sid]) }

// Codex lines
private func xMeta(id: String, cwd: String, source: Any = "vscode", extra: [String: Any] = [:]) -> String {
    var p: [String: Any] = ["id": id, "session_id": id, "cwd": cwd, "source": source, "originator": "Codex Desktop", "thread_source": "user"]
    for (k, v) in extra { p[k] = v }
    return jsonValue(["timestamp": "2026-12-01T10:00:00Z", "type": "session_meta", "payload": p] as [String: Any])
}
private func xResponse(role: String, _ text: String) -> String {
    jsonValue(["type": "response_item", "payload": ["type": "message", "role": role,
                                                   "content": [["type": role == "user" ? "input_text" : "output_text", "text": text]]]] as [String: Any])
}
private func xUserItem(_ text: String) -> String {
    jsonValue(["type": "event_msg", "payload": ["type": "item_completed", "item": ["type": "UserMessage", "id": "u1",
                                                                                 "content": [["type": "text", "text": text]]]]] as [String: Any])
}
private func xUserEvent(_ text: String) -> String {
    jsonValue(["type": "event_msg", "payload": ["type": "user_message", "message": text]] as [String: Any])
}
private func xToolOutput(_ text: String) -> String {
    jsonValue(["type": "response_item", "payload": ["type": "function_call_output", "call_id": "c1", "output": text]] as [String: Any])
}

private let sidA = "11111111-1111-4111-8111-111111111111"
private let sidB = "22222222-2222-4222-8222-222222222222"
private let sidC = "33333333-3333-4333-8333-333333333333"
private let sidD = "44444444-4444-4444-8444-444444444444"
private let sidE = "55555555-5555-4555-8555-555555555555"
private let sidF = "66666666-6666-4666-8666-666666666666"
private let xA = "019e0000-0000-7000-8000-00000000000a"
private let xB = "019e0000-0000-7000-8000-00000000000b"
private let xC = "019e0000-0000-7000-8000-00000000000c"
private let xD = "019e0000-0000-7000-8000-00000000000d"
private let xE = "019e0000-0000-7000-8000-00000000000e"

/// A home with every kind of file; returns it. Newest first by modification time:
/// claude A (t0+10), codex A (+9), claude B (+8), codex D (+7), claude F (+6), and rejects in between.
private func makeHome() -> FixtureHome {
    let h = FixtureHome()
    let pa = ".claude/projects/-Users-me-g-app"
    let cwdA = "/Users/me/g/app"
    // A: human message, a title renamed later (the last one wins), lots of tool output in between so that the
    // tail and the head do not overlap.
    let big = String(repeating: "lorem ipsum tool output ", count: 4000)  // ~96 KB per line
    h.write("\(pa)/\(sidA).jsonl", [
        jsonValue(["type": "tools-used", "sessionId": sidA, "tools": []] as [String: Any]),
        cUser("Please fix the Login flow", cwd: cwdA, sid: sidA),
        cTitle("Old title", sid: sidA),
        cAssistant("Looked at the café menu and the parser", cwd: cwdA, sid: sidA),
        cToolResult(big + " secretneedle", cwd: cwdA, sid: sidA),
        cToolResult(big, cwd: cwdA, sid: sidA),
        cTitle("Fix login redirect", sid: sidA),
        jsonValue(["type": "last-prompt", "lastPrompt": "Please fix the Login flow", "sessionId": sidA]),
    ], modified: t0 + 10)
    // Sub-agent transcript inside the session's folder: not listed.
    h.write("\(pa)/\(sidA)/subagents/agent-a1.jsonl", [cUser("sub task", cwd: cwdA, sid: sidA, sidechain: true)], modified: t0 + 20)
    // B: no title; the first message has an injected block before the text; a meta line comes first.
    h.write(".claude/projects/-Users-me-g-other/\(sidB).jsonl", [
        cUser("<local-command-caveat>Caveat</local-command-caveat>", cwd: "/Users/me/g/other", sid: sidB, meta: true),
        cUser([["type": "text", "text": "<system-reminder>be nice</system-reminder>\nRefactor the Settings window\nwith details"]],
              cwd: "/Users/me/g/other", sid: sidB),
        cAssistant("Done with the zürich task", cwd: "/Users/me/g/other", sid: sidB),
    ], modified: t0 + 8)
    // C: only background-task notifications and a message from another session: skipped.
    h.write("\(pa)/\(sidC).jsonl", [
        cUser("<task-notification><status>done</status></task-notification>", cwd: cwdA, sid: sidC, origin: "task-notification"),
        cUser("Work on this for me", cwd: cwdA, sid: sidC, meta: true, origin: "peer"),
        cTitle("Peer started", sid: sidC),
    ], modified: t0 + 9.5)
    // D: old-style sidechain transcript at the top level: skipped (both by name and by flag).
    h.write("\(pa)/agent-\(sidD).jsonl", [cUser("sidechain", cwd: cwdA, sid: sidD, sidechain: true)], modified: t0 + 30)
    h.write("\(pa)/\(sidD).jsonl", [cUser("sidechain", cwd: cwdA, sid: sidD, sidechain: true)], modified: t0 + 29)
    // E: only a slash command: skipped. Empty file: skipped.
    h.write("\(pa)/\(sidE).jsonl", [
        cUser("<command-name>/clear</command-name><command-message>clear</command-message><command-args></command-args>", cwd: cwdA, sid: sidE),
    ], modified: t0 + 28)
    h.write("\(pa)/empty.jsonl", [], modified: t0 + 27)
    // F: older format with a summary line.
    h.write("\(pa)/\(sidF).jsonl", [
        jsonValue(["type": "summary", "summary": "Summarised thread", "leafUuid": "x"]),
        cUser("hello there", cwd: cwdA, sid: sidF),
    ], modified: t0 + 6)

    // Codex
    let cx = ".codex/sessions/2026/12/01"
    h.write("\(cx)/rollout-2026-12-01T10-00-00-\(xA).jsonl", [
        xMeta(id: xA, cwd: "/Users/me/g/codexapp"),
        xResponse(role: "developer", "<permissions>...</permissions>"),
        xResponse(role: "user", "# AGENTS.md instructions for /Users/me\n<INSTRUCTIONS>x</INSTRUCTIONS>"),
        xResponse(role: "user", "<environment_context><cwd>/Users/me/g/codexapp</cwd></environment_context>"),
        xResponse(role: "user", "Port the Parser to Swift"),
        xUserItem("Port the Parser to Swift"),
        xToolOutput("tooloutputneedle"),
        xResponse(role: "assistant", "The parser now handles Ünicode"),
    ], modified: t0 + 9)
    h.write("\(cx)/rollout-2026-12-01T11-00-00-\(xB).jsonl", [xMeta(id: xB, cwd: "/tmp/b", source: "exec"), xUserItem("automation")], modified: t0 + 26)
    h.write("\(cx)/rollout-2026-12-01T12-00-00-\(xC).jsonl", [
        xMeta(id: xC, cwd: "/tmp/c", source: ["subagent": ["other": "guardian"]], extra: ["parent_thread_id": xA, "thread_source": "guardian_review"]),
        xUserItem("review this"),
    ], modified: t0 + 25)
    h.write("\(cx)/rollout-2026-12-01T13-00-00-\(xD).jsonl", [
        xMeta(id: xD, cwd: "/Users/me/g/named", source: "cli"),
        xUserEvent("first words typed"),
    ], modified: t0 + 7)
    // No user message at all: skipped.
    h.write("\(cx)/rollout-2026-12-01T14-00-00-\(xE).jsonl", [xMeta(id: xE, cwd: "/tmp/e"), xResponse(role: "developer", "x")], modified: t0 + 24)
    h.write(".codex/session_index.jsonl", [
        jsonValue(["id": xD, "thread_name": "Old name", "updated_at": "2026-12-01T10:00:00Z"]),
        jsonValue(["id": xD, "thread_name": "Named Codex thread", "updated_at": "2026-12-02T10:00:00Z"]),
    ], modified: t0)
    return h
}

@Test func listsBothProvidersNewestFirstSkippingNoise() {
    let h = makeHome(); defer { h.remove() }
    let list = listAgentThreads(providers: [.claude, .codex], home: h.url)
    #expect(list.map(\.id) == ["claude:\(sidA)", "codex:\(xA)", "claude:\(sidB)", "codex:\(xD)", "claude:\(sidF)"])
    let byID = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    #expect(byID["claude:\(sidA)"]?.title == "Fix login redirect")
    #expect(byID["claude:\(sidA)"]?.cwd == "/Users/me/g/app")
    #expect(byID["claude:\(sidA)"]?.updatedAt == t0 + 10)
    #expect(byID["claude:\(sidA)"]?.file.lastPathComponent == "\(sidA).jsonl")
    #expect(byID["claude:\(sidB)"]?.title == "Refactor the Settings window")
    #expect(byID["claude:\(sidF)"]?.title == "Summarised thread")
    #expect(byID["codex:\(xA)"]?.title == "Port the Parser to Swift")
    #expect(byID["codex:\(xA)"]?.cwd == "/Users/me/g/codexapp")
    #expect(byID["codex:\(xA)"]?.sessionID == xA)
    #expect(byID["codex:\(xD)"]?.title == "Named Codex thread")
}

@Test func listRespectsProvidersAndLimit() {
    let h = makeHome(); defer { h.remove() }
    #expect(listAgentThreads(providers: [.codex], home: h.url).map(\.sessionID) == [xA, xD])
    #expect(listAgentThreads(providers: [.claude], home: h.url).map(\.sessionID) == [sidA, sidB, sidF])
    // The limit counts threads found, not files looked at (the newest files are all rejects here).
    #expect(listAgentThreads(providers: [.claude, .codex], limit: 2, home: h.url).map(\.id) == ["claude:\(sidA)", "codex:\(xA)"])
    #expect(listAgentThreads(providers: [.claude, .codex], limit: 0, home: h.url).isEmpty)
    #expect(listAgentThreads(providers: [], home: h.url).isEmpty)
}

@Test func listOfMissingFoldersIsEmpty() {
    let h = FixtureHome(); defer { h.remove() }
    #expect(listAgentThreads(providers: [.claude, .codex], home: h.url).isEmpty)
    #expect(listAgentThreads(providers: [.claude], home: h.url.appendingPathComponent("nope")).isEmpty)
}

@Test func claudeTitleFromLastPromptWhenTheHumanMessageIsBeyondTheHead() {
    // A long run of tool output before the first message the person typed: the head scan stops at its limit,
    // and the last prompt in the tail still proves a person took part.
    let h = FixtureHome(); defer { h.remove() }
    let cwd = "/Users/me/g/x"
    let filler = String(repeating: "y", count: 1_000_000)
    var lines = [cAssistant("start", cwd: cwd, sid: sidA)]
    for _ in 0..<9 { lines.append(cToolResult(filler, cwd: cwd, sid: sidA)) }
    lines.append(cUser("Late question here", cwd: cwd, sid: sidA))
    lines.append(jsonValue(["type": "last-prompt", "lastPrompt": "Late question here", "sessionId": sidA]))
    h.write(".claude/projects/p/\(sidA).jsonl", lines, modified: t0)
    let list = listAgentThreads(providers: [.claude], home: h.url)
    #expect(list.map(\.title) == ["Late question here"])
}

// MARK: - Search

@Test func searchByTitleAndFolder() {
    let h = makeHome(); defer { h.remove() }
    let list = listAgentThreads(providers: [.claude, .codex], home: h.url)
    #expect(searchAgentThreads(list, query: "", fullText: false) == list)
    #expect(searchAgentThreads(list, query: "   ", fullText: false) == list)
    #expect(searchAgentThreads(list, query: "LOGIN", fullText: false).map(\.sessionID) == [sidA])
    // Every word must match, across title and folder.
    #expect(searchAgentThreads(list, query: "login app", fullText: false).map(\.sessionID) == [sidA])
    #expect(searchAgentThreads(list, query: "login other", fullText: false).isEmpty)
    #expect(searchAgentThreads(list, query: "codexapp", fullText: false).map(\.sessionID) == [xA])
    #expect(searchAgentThreads(list, query: "g/other", fullText: false).map(\.sessionID) == [sidB])
}

@Test func searchFullTextUsesMessagesOnly() {
    let h = makeHome(); defer { h.remove() }
    let list = listAgentThreads(providers: [.claude, .codex], home: h.url)
    // Only in the assistant's text, not in the title.
    #expect(searchAgentThreads(list, query: "menu", fullText: false).isEmpty)
    #expect(searchAgentThreads(list, query: "menu", fullText: true).map(\.sessionID) == [sidA])
    // Case- and diacritic-insensitive both ways: "café" in the text, "CAFE" typed; "zürich" vs "Zurich".
    #expect(searchAgentThreads(list, query: "CAFE", fullText: true).map(\.sessionID) == [sidA])
    #expect(searchAgentThreads(list, query: "Zurich", fullText: true).map(\.sessionID) == [sidB])
    #expect(searchAgentThreads(list, query: "unicode", fullText: true).map(\.sessionID) == [xA])
    // Words from different messages and the title together.
    #expect(searchAgentThreads(list, query: "menu redirect parser", fullText: true).map(\.sessionID) == [sidA])
    #expect(searchAgentThreads(list, query: "menu unicode", fullText: true).isEmpty)
    // Tool output, tool inputs and JSON keys do not count.
    #expect(searchAgentThreads(list, query: "secretneedle", fullText: true).isEmpty)
    #expect(searchAgentThreads(list, query: "tooloutputneedle", fullText: true).isEmpty)
    #expect(searchAgentThreads(list, query: "zebracommand", fullText: true).isEmpty)
    #expect(searchAgentThreads(list, query: "isSidechain", fullText: true).isEmpty)
    // Injected Codex context is not message text either.
    #expect(searchAgentThreads(list, query: "INSTRUCTIONS", fullText: true).isEmpty)
    // A file that is gone matches nothing and does not fail.
    var gone = list[0]; gone.title = "x"; gone.cwd = "/x"; gone.file = h.url.appendingPathComponent("gone.jsonl")
    #expect(searchAgentThreads([gone], query: "menu", fullText: true).isEmpty)
}

@Test func abbreviatesHome() {
    #expect(abbreviatedPath("/Users/me/g/app", home: "/Users/me") == "~/g/app")
    #expect(abbreviatedPath("/Users/me", home: "/Users/me/") == "~")
    #expect(abbreviatedPath("/Users/meg/app", home: "/Users/me") == "/Users/meg/app")
    #expect(abbreviatedPath("/tmp", home: "/Users/me") == "/tmp")
}

// MARK: - Where a thread was created

@Test func threadOriginFromSessionFiles() {
    let h = FixtureHome()
    defer { h.remove() }
    func claudeLine(_ text: String, sid: String, entrypoint: String?) -> String {
        var o: [String: Any] = ["type": "user", "cwd": "/w", "sessionId": sid, "isSidechain": false,
                                "message": ["role": "user", "content": text]]
        if let entrypoint { o["entrypoint"] = entrypoint }
        return jsonValue(o)
    }
    let pa = ".claude/projects/-w"
    h.write("\(pa)/\(sidA).jsonl", [claudeLine("from the app", sid: sidA, entrypoint: "claude-desktop")], modified: t0 + 1)
    // Created in the terminal, resumed later in the app: the first line decides.
    h.write("\(pa)/\(sidB).jsonl", [claudeLine("from the terminal", sid: sidB, entrypoint: "cli"),
                                      claudeLine("later", sid: sidB, entrypoint: "claude-desktop")], modified: t0 + 2)
    h.write("\(pa)/\(sidC).jsonl", [claudeLine("from an editor", sid: sidC, entrypoint: "claude-vscode")], modified: t0 + 3)
    h.write("\(pa)/\(sidF).jsonl", [claudeLine("old version", sid: sidF, entrypoint: nil)], modified: t0 + 4)
    let cx = ".codex/sessions/2026/12/01"
    h.write("\(cx)/rollout-2026-12-01T10-00-00-\(xA).jsonl", [xMeta(id: xA, cwd: "/w"), xUserEvent("from the app")], modified: t0 + 5)
    h.write("\(cx)/rollout-2026-12-01T11-00-00-\(xB).jsonl",
            [xMeta(id: xB, cwd: "/w", source: "cli", extra: ["originator": "codex_cli_rs"]), xUserEvent("from the terminal")], modified: t0 + 6)
    h.write("\(cx)/rollout-2026-12-01T12-00-00-\(xC).jsonl",
            [xMeta(id: xC, cwd: "/w", source: "vscode", extra: ["originator": "codex_vscode"]), xUserEvent("from an editor")], modified: t0 + 7)
    let list = listAgentThreads(providers: [.claude, .codex], home: h.url)
    let origin = Dictionary(uniqueKeysWithValues: list.map { ($0.sessionID, $0.origin) })
    #expect(origin[sidA] == .desktop)
    #expect(origin[sidB] == .cli)
    #expect(origin[sidC] == .unknown)
    #expect(origin[sidF] == .unknown)
    #expect(origin[xA] == .desktop)
    #expect(origin[xB] == .cli)
    #expect(origin[xC] == .unknown)
}

@Test func threadOriginRules() {
    #expect(claudeThreadOrigin(entrypoint: "cli") == .cli)
    #expect(claudeThreadOrigin(entrypoint: "claude-desktop") == .desktop)
    #expect(claudeThreadOrigin(entrypoint: "sdk-ts") == .unknown)
    #expect(claudeThreadOrigin(entrypoint: nil) == .unknown)
    #expect(codexThreadOrigin(source: "vscode", originator: "Codex Desktop") == .desktop)
    #expect(codexThreadOrigin(source: "cli", originator: nil) == .cli)
    #expect(codexThreadOrigin(source: "vscode", originator: nil) == .unknown)
    // Existing callers that do not name an origin get unknown.
    #expect(AgentThread(provider: .claude, sessionID: "s", title: "t", cwd: "/", updatedAt: t0, file: URL(fileURLWithPath: "/x")).origin == .unknown)
}

// MARK: - Real data (opt-in, read-only)

@Test(.enabled(if: ProcessInfo.processInfo.environment["NOTRIAGE_AGENT_BENCH"] == "1"))
func benchmarkRealSessions() {
    var start = Date()
    let list = listAgentThreads(providers: [.claude, .codex])
    let listTime = Date().timeIntervalSince(start)
    let claude = list.filter { $0.provider == .claude }.count
    start = Date()
    let second = listAgentThreads(providers: [.claude, .codex])
    let listTime2 = Date().timeIntervalSince(start)
    let query = ProcessInfo.processInfo.environment["NOTRIAGE_AGENT_BENCH_QUERY"] ?? "zzzqqqnotfound"
    start = Date()
    let hits = searchAgentThreads(list, query: query, fullText: true)
    let searchTime = Date().timeIntervalSince(start)
    let bytes = list.reduce(0) { $0 + ((try? $1.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    print("BENCH list: \(list.count) threads (claude \(claude), codex \(list.count - claude)) in \(String(format: "%.3f", listTime)) s, again \(String(format: "%.3f", listTime2)) s (\(second.count))")
    let origins = Dictionary(grouping: list, by: { "\($0.provider.rawValue) \($0.origin.rawValue)" }).mapValues(\.count)
    print("BENCH origins: \(origins.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))")
    print("BENCH full-text search over \(list.count) files, \(bytes / 1_000_000) MB: \(hits.count) hits in \(String(format: "%.3f", searchTime)) s")
}

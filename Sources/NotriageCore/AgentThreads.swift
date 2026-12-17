import Foundation

// Finds and searches the local conversations of Claude Code and Codex. Read-only: files under ~/.claude and
// ~/.codex are opened for reading and never written, moved or deleted.
//
// Claude Code: ~/.claude/projects/<cwd with "/" and "." turned into "-">/<session id>.jsonl, one JSON object
// per line. Lines carry a "type": "user" / "assistant" (message.content is a string or a list of blocks:
// text, tool_use, tool_result, …), plus bookkeeping lines. The title is the last "custom-title" line
// (customTitle; rewritten many times over a session, so the latest one sits near the end of the file),
// else "ai-title" (aiTitle) or the older "summary" (summary). "last-prompt" (lastPrompt) holds the last
// prompt typed. User and assistant lines carry "cwd", "isSidechain", "isMeta" and "entrypoint"; user
// lines may carry "origin": {"kind": "human" | "task-notification" | "peer" | …}. Sub-agent transcripts
// live in <session id>/subagents/ (not listed here) or, in older versions, in top-level "agent-*.jsonl".
//
// Codex: ~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl. The first line is
// {"type":"session_meta","payload":{"id","cwd","source","thread_source","parent_thread_id",…}}. What the
// person typed is an event_msg "user_message" (payload.message) or, in newer versions, an event_msg
// "item_completed" whose item is a "UserMessage" (item.content[].text); response_item "message" lines with
// role user/assistant hold the model-facing text (including injected context such as <environment_context>).
// Thread names set by the person are in ~/.codex/session_index.jsonl ({"id","thread_name","updated_at"}).

/// Lists threads of the given providers, newest first, at most `limit`. Cheap: reads only as much of each
/// file as the title needs. `home` is injectable for tests. Missing folders give an empty list, never an error.
public func listAgentThreads(providers: [AgentProvider], limit: Int = 300,
                             home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [AgentThread] {
    guard limit > 0 else { return [] }
    var candidates: [(provider: AgentProvider, file: URL, modified: Date)] = []
    for p in Set(providers) {
        switch p {
        case .claude: candidates += claudeSessionFiles(home: home).map { (.claude, $0.0, $0.1) }
        case .codex: candidates += codexSessionFiles(home: home).map { (.codex, $0.0, $0.1) }
        }
    }
    candidates.sort { $0.modified != $1.modified ? $0.modified > $1.modified : $0.file.path < $1.file.path }
    let codexNames = providers.contains(.codex) ? codexThreadNames(home: home) : [:]

    // Parse newest first, in batches run in parallel, until `limit` threads were found. Rejected files
    // (sub-agents, automation, no human message) do not count toward the limit.
    var result: [AgentThread] = []
    var start = 0
    while result.count < limit && start < candidates.count {
        let batch = Array(candidates[start..<min(candidates.count, start + max(limit - result.count, 16))])
        start += batch.count
        var parsed = [AgentThread?](repeating: nil, count: batch.count)
        parsed.withUnsafeMutableBufferPointer { out in
            let base = out.baseAddress!
            DispatchQueue.concurrentPerform(iterations: batch.count) { i in
                let c = batch[i]
                switch c.provider {
                case .claude: base[i] = parseClaudeSession(c.file, modified: c.modified)
                case .codex: base[i] = parseCodexSession(c.file, modified: c.modified, names: codexNames)
                }
            }
        }
        for t in parsed.compactMap({ $0 }) where result.count < limit { result.append(t) }
    }
    return result
}

/// Filters by title and folder (case- and diacritic-insensitive, every word must match).
/// With `fullText`, a thread also matches when every word occurs in the message text of its file (words
/// already found in the title or folder need not occur there again). Full text reads the files (in parallel); call it off the main thread.
public func searchAgentThreads(_ threads: [AgentThread], query: String, fullText: Bool) -> [AgentThread] {
    let words = query.split(whereSeparator: { $0.isWhitespace }).map { foldForSearch(String($0)) }.filter { !$0.isEmpty }
    guard !words.isEmpty else { return threads }
    // Words not in the title or folder; a thread matches on those alone when it has none left.
    let missing = threads.map { t in
        let hay = foldForSearch(t.title + "\n" + t.cwd)
        return words.filter { !hay.contains($0) }
    }
    var keep = missing.map(\.isEmpty)
    if fullText {
        // The rest must occur in the messages (so "login crash" finds a thread titled "Login" that talks about a crash).
        let todo = keep.indices.filter { !keep[$0] }
        var found = [Bool](repeating: false, count: todo.count)
        found.withUnsafeMutableBufferPointer { out in
            let base = out.baseAddress
            DispatchQueue.concurrentPerform(iterations: todo.count) { i in
                let t = threads[todo[i]]
                base?[i] = fileMessagesContain(t.file, provider: t.provider, words: missing[todo[i]])
            }
        }
        for (i, idx) in todo.enumerated() where found[i] { keep[idx] = true }
    }
    return threads.indices.filter { keep[$0] }.map { threads[$0] }
}

/// `path` with the home folder shortened to "~" ("/Users/me/g/app" → "~/g/app").
public func abbreviatedPath(_ path: String, home: String = NSHomeDirectory()) -> String {
    let h = home.hasSuffix("/") ? String(home.dropLast()) : home
    guard !h.isEmpty else { return path }
    if path == h { return "~" }
    if path.hasPrefix(h + "/") { return "~" + path.dropFirst(h.count) }
    return path
}

// MARK: - Finding the files

private func modificationDate(_ url: URL) -> Date? {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
}

private func directoryContents(_ url: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                                                   options: [.skipsHiddenFiles])) ?? []
}

/// Top-level session files of every project folder; old-style "agent-*.jsonl" sub-agent files are left out.
private func claudeSessionFiles(home: URL) -> [(URL, Date)] {
    let root = home.appendingPathComponent(".claude/projects", isDirectory: true)
    var out: [(URL, Date)] = []
    for project in directoryContents(root) {
        for f in directoryContents(project) where f.pathExtension == "jsonl" && !f.lastPathComponent.hasPrefix("agent-") {
            if let d = modificationDate(f) { out.append((f, d)) }
        }
    }
    return out
}

/// sessions/YYYY/MM/DD/rollout-*.jsonl (archived sessions are left out: they are hidden in Codex too).
private func codexSessionFiles(home: URL) -> [(URL, Date)] {
    let root = home.appendingPathComponent(".codex/sessions", isDirectory: true)
    var out: [(URL, Date)] = []
    for y in directoryContents(root) {
        for m in directoryContents(y) {
            for d in directoryContents(m) {
                for f in directoryContents(d) where f.pathExtension == "jsonl" && f.lastPathComponent.hasPrefix("rollout-") {
                    if let date = modificationDate(f) { out.append((f, date)) }
                }
            }
        }
    }
    return out
}

/// Thread names from ~/.codex/session_index.jsonl; a later line for the same id wins.
private func codexThreadNames(home: URL) -> [String: String] {
    let url = home.appendingPathComponent(".codex/session_index.jsonl")
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [:] }
    var names: [String: String] = [:]
    forEachLine(data) { line in
        if let o = jsonObject(line), let id = o["id"] as? String, let name = o["thread_name"] as? String {
            let n = oneLine(name, limit: 200)
            if !n.isEmpty { names[id] = n }
        }
        return true
    }
    return names
}

// MARK: - Reading files

/// Bytes read from the end of a Claude session for the title.
let agentTailBytes = 64 * 1024
/// Bytes read per step from the start of a file while looking for the first human message.
let agentHeadChunk = 256 * 1024
/// No more than this is read from the start of a file while looking for the first human message.
let agentHeadLimit = 8 * 1024 * 1024

/// Reads `length` bytes at `offset` (fewer at the end of the file).
private func readBytes(_ handle: FileHandle, offset: UInt64, length: Int) -> Data {
    do {
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: length) ?? Data()
    } catch { return Data() }
}

/// Calls `body` with each complete line (without the newline); stops when it returns false.
/// Returns the number of bytes consumed (up to and including the last newline).
@discardableResult
private func forEachLine(_ data: Data, includeUnterminated: Bool = true, _ body: (Data) -> Bool) -> Int {
    let count = data.count
    guard count > 0 else { return 0 }
    // Newline positions first (memchr), then the slices; Data's own generic search is slow.
    var ends: [Int] = []
    data.withUnsafeBytes { buf in
        let base = buf.baseAddress!
        var pos = 0
        while pos < count, let hit = memchr(base + pos, 0x0A, count - pos) {
            let i = base.distance(to: UnsafeRawPointer(hit))
            ends.append(i)
            pos = i + 1
        }
    }
    let s0 = data.startIndex
    var start = 0
    for end in ends {
        if end > start, !body(data[(s0 + start)..<(s0 + end)]) { return end + 1 }
        start = end + 1
    }
    if start < count && includeUnterminated { _ = body(data[(s0 + start)..<(s0 + count)]) }
    return start
}

private func jsonObject(_ line: Data) -> [String: Any]? {
    guard !line.isEmpty else { return nil }
    return (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
}

private func bytesContain(_ data: Data, _ needle: [UInt8]) -> Bool {
    guard !needle.isEmpty, data.count >= needle.count else { return false }
    return data.withUnsafeBytes { buf in
        needle.withUnsafeBufferPointer { n in memmem(buf.baseAddress!, buf.count, n.baseAddress!, n.count) != nil }
    }
}

/// Lines of the file from the start, in chunks, up to `agentHeadLimit` bytes; stops when `body` returns false.
private func scanHead(_ handle: FileHandle, size: UInt64, _ body: (Data) -> Bool) {
    var offset: UInt64 = 0
    var carry = Data()
    var stop = false
    while !stop && offset < size && offset < UInt64(agentHeadLimit) {
        let chunk = readBytes(handle, offset: offset, length: agentHeadChunk)
        if chunk.isEmpty { break }
        offset += UInt64(chunk.count)
        carry.append(chunk)
        let atEnd = offset >= size
        let used = forEachLine(carry, includeUnterminated: atEnd) { line in
            if !body(line) { stop = true; return false }
            return true
        }
        carry = atEnd ? Data() : Data(carry[(carry.startIndex + used)...])
    }
}

private let needleUserType = Array(#""type":"user""#.utf8)
private let needleToolResult = Array(#""tool_use_id""#.utf8)
private let needleCwd = Array(#""cwd":"#.utf8)
private let needleSummaryType = Array(#""type":"summary""#.utf8)
private let needleEscape = Array(#"\u"#.utf8)

// MARK: - Claude

/// Text blocks of a Claude message's content (a string, or a list of blocks of which the "text" ones count).
private func claudeTexts(_ message: Any?) -> [String] {
    guard let m = message as? [String: Any] else { return [] }
    if let s = m["content"] as? String { return [s] }
    guard let blocks = m["content"] as? [[String: Any]] else { return [] }
    return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
}

/// The text a person typed in this user line, with injected tag blocks (<system-reminder>…</system-reminder>,
/// slash-command wrappers, task notifications) removed; nil for meta lines, tool results, sub-agent lines and
/// messages from other sessions or background tasks.
func claudeHumanText(_ o: [String: Any]) -> String? {
    guard o["type"] as? String == "user", o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true else { return nil }
    if let origin = o["origin"] as? [String: Any], let kind = origin["kind"] as? String, kind != "human" { return nil }
    let text = stripTagBlocks(claudeTexts(o["message"]).joined(separator: "\n"))
    return text.isEmpty ? nil : text
}

/// Removes <tag …>…</tag> blocks and <tag/> elements, then trims.
func stripTagBlocks(_ s: String) -> String {
    guard s.contains("<") else { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
    var t = s.replacingOccurrences(of: #"<([A-Za-z][A-Za-z0-9_:-]*)(\s[^<>]*)?>[\s\S]*?</\1\s*>"#, with: "", options: .regularExpression)
    t = t.replacingOccurrences(of: #"<[A-Za-z][A-Za-z0-9_:-]*(\s[^<>]*)?/>"#, with: "", options: .regularExpression)
    return t.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Whitespace collapsed to single spaces, cut to `limit` characters.
func oneLine(_ s: String, limit: Int) -> String {
    let t = s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return t.count > limit ? String(t.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…" : t
}

/// The first line of a message that holds text, as a title.
private func titleFromMessage(_ s: String) -> String {
    let first = s.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    return oneLine(String(first ?? ""), limit: 120)
}

private func parseClaudeSession(_ file: URL, modified: Date) -> AgentThread? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    guard size > 0 else { return nil }

    // The tail: the latest title, the last prompt and a cwd.
    var customTitle: String?, aiTitle: String?, summary: String?, lastPrompt: String?, cwd: String?
    var nonInteractive = false
    var entrypoint: String?
    let tailStart = size > UInt64(agentTailBytes) ? size - UInt64(agentTailBytes) : 0
    var tail = readBytes(handle, offset: tailStart, length: agentTailBytes)
    if tailStart > 0, let nl = tail.firstIndex(of: 0x0A) { tail = tail[(nl + 1)...] }  // drop the cut first line
    forEachLine(tail) { line in
        guard let o = jsonObject(line) else { return true }
        switch o["type"] as? String {
        case "custom-title": if let s = o["customTitle"] as? String, !s.isEmpty { customTitle = s }
        case "ai-title": if let s = o["aiTitle"] as? String, !s.isEmpty { aiTitle = s }
        case "summary": if let s = o["summary"] as? String, !s.isEmpty { summary = s }
        case "last-prompt": if let s = o["lastPrompt"] as? String, !stripTagBlocks(s).isEmpty { lastPrompt = s }
        default: break
        }
        if let c = o["cwd"] as? String, !c.isEmpty { cwd = c }
        return true
    }

    // The head: the first human message (the title when there is none, and the proof that a person took part),
    // the cwd, and whether this is a sub-agent transcript or a print-mode run.
    var firstHuman: String?
    var sidechain = false
    var headCwd: String?
    let needHuman = lastPrompt == nil || (customTitle ?? aiTitle ?? summary) == nil
    scanHead(handle, size: size) { line in
        let isUser = bytesContain(line, needleUserType)
        if isUser, bytesContain(line, needleToolResult) { return true }
        guard isUser || (headCwd == nil && bytesContain(line, needleCwd)) || bytesContain(line, needleSummaryType) else { return true }
        guard let o = jsonObject(line) else { return true }
        if headCwd == nil, let c = o["cwd"] as? String, !c.isEmpty {
            headCwd = c
            entrypoint = o["entrypoint"] as? String
            if o["isSidechain"] as? Bool == true { sidechain = true; return false }
            if let e = o["entrypoint"] as? String, e == "sdk-cli" { nonInteractive = true; return false }
        }
        if summary == nil, o["type"] as? String == "summary", let s = o["summary"] as? String, !s.isEmpty { summary = s }
        if firstHuman == nil, let t = claudeHumanText(o) { firstHuman = t }
        return headCwd == nil || (needHuman && firstHuman == nil)
    }
    guard !sidechain, !nonInteractive, firstHuman != nil || lastPrompt != nil else { return nil }
    guard let dir = headCwd ?? cwd else { return nil }
    let rawTitle = customTitle ?? aiTitle ?? summary
    let title = rawTitle.map { oneLine($0, limit: 200) } ?? titleFromMessage(firstHuman ?? stripTagBlocks(lastPrompt ?? ""))
    guard !title.isEmpty else { return nil }
    return AgentThread(provider: .claude, sessionID: file.deletingPathExtension().lastPathComponent, title: title,
                       cwd: dir, updatedAt: modified, file: file, origin: claudeThreadOrigin(entrypoint: entrypoint))
}

/// Where a Claude Code thread was created, from the "entrypoint" of its first line: "cli" (the terminal) or
/// "claude-desktop" (the Code tab of the Claude desktop app). Anything else (an IDE extension, the SDK, none) is unknown.
func claudeThreadOrigin(entrypoint: String?) -> AgentThreadOrigin {
    switch entrypoint {
    case "cli": return .cli
    case "claude-desktop": return .desktop
    default: return .unknown
    }
}

/// Where a Codex thread was created, from its session_meta. The desktop app writes source "vscode" (the app-server
/// protocol shared with the editor extension) with originator "Codex Desktop"; the terminal writes source "cli".
func codexThreadOrigin(source: Any?, originator: String?) -> AgentThreadOrigin {
    if let o = originator?.lowercased(), o.contains("desktop") { return .desktop }
    if source as? String == "cli" || originator == "codex_cli_rs" { return .cli }
    return .unknown
}

// MARK: - Codex

/// What the person typed, from a Codex line: event_msg user_message, or item_completed with a UserMessage.
private func codexTypedText(_ o: [String: Any]) -> String? {
    guard o["type"] as? String == "event_msg", let p = o["payload"] as? [String: Any] else { return nil }
    switch p["type"] as? String {
    case "user_message":
        return p["message"] as? String
    case "item_completed":
        guard let item = p["item"] as? [String: Any], item["type"] as? String == "UserMessage",
              let content = item["content"] as? [[String: Any]] else { return nil }
        let texts = content.compactMap { $0["text"] as? String }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    default: return nil
    }
}

/// Model-facing message text from a response_item (or the oldest format's bare "message" line).
private func codexResponseText(_ o: [String: Any], role wanted: Set<String>) -> String? {
    let p: [String: Any]
    if o["type"] as? String == "response_item", let pl = o["payload"] as? [String: Any] { p = pl }
    else if o["type"] as? String == "message" { p = o }
    else { return nil }
    guard p["type"] as? String == "message", let role = p["role"] as? String, wanted.contains(role),
          let content = p["content"] as? [[String: Any]] else { return nil }
    let texts = content.compactMap { c -> String? in
        guard let t = c["text"] as? String, ["input_text", "output_text", "text"].contains(c["type"] as? String ?? "") else { return nil }
        return t
    }
    return texts.isEmpty ? nil : texts.joined(separator: "\n")
}

/// A user response_item that is what the person wrote, not injected context.
private func codexInjected(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.hasPrefix("# AGENTS.md") || t.hasPrefix("<environment_context") || t.hasPrefix("<user_instructions")
        || t.hasPrefix("# Files mentioned") || t.hasPrefix("<INSTRUCTIONS>")
}

private func parseCodexSession(_ file: URL, modified: Date, names: [String: String]) -> AgentThread? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    guard size > 0 else { return nil }

    var id: String?, cwd: String?
    var origin = AgentThreadOrigin.unknown
    var sawMeta = false, rejected = false
    var typed: String?, fallback: String?
    scanHead(handle, size: size) { line in
        guard let o = jsonObject(line) else { return true }
        if !sawMeta {
            sawMeta = true
            // session_meta, or the oldest format's bare first line {"id", "timestamp", "instructions"}.
            let meta = o["type"] as? String == "session_meta" ? o["payload"] as? [String: Any] : (o["type"] == nil ? o : nil)
            guard let meta else { rejected = true; return false }
            id = meta["id"] as? String
            cwd = meta["cwd"] as? String
            origin = codexThreadOrigin(source: meta["source"], originator: meta["originator"] as? String)
            if let source = meta["source"] {
                // Sub-agents ({"subagent": …}), `codex exec` runs and MCP calls are not conversations of a person.
                if !(source is String) || ["exec", "mcp"].contains(source as? String ?? "") { rejected = true; return false }
            }
            if let parent = meta["parent_thread_id"] as? String, !parent.isEmpty { rejected = true; return false }
            if let ts = meta["thread_source"] as? String, ts != "user" { rejected = true; return false }
            return true
        }
        if typed == nil, let t = codexTypedText(o), !stripTagBlocks(t).isEmpty { typed = stripTagBlocks(t) }
        if let r = codexResponseText(o, role: ["user"]) {
            if cwd == nil, let m = r.range(of: #"<cwd>([^<]+)</cwd>"#, options: .regularExpression) {
                cwd = String(r[m]).replacingOccurrences(of: "<cwd>", with: "").replacingOccurrences(of: "</cwd>", with: "")
            }
            if fallback == nil, !codexInjected(r), !stripTagBlocks(r).isEmpty { fallback = stripTagBlocks(r) }
        }
        return typed == nil || cwd == nil
    }
    guard !rejected, let human = typed ?? fallback, let dir = cwd, !dir.isEmpty else { return nil }
    let sessionID = id ?? codexIDFromFileName(file.lastPathComponent)
    guard let sessionID, !sessionID.isEmpty else { return nil }
    let title = names[sessionID] ?? titleFromMessage(human)
    guard !title.isEmpty else { return nil }
    return AgentThread(provider: .codex, sessionID: sessionID, title: title, cwd: dir, updatedAt: modified, file: file, origin: origin)
}

/// "rollout-2026-12-15T23-27-27-01a27bd1-5bb5-7222-96ea-89da28d29c77.jsonl" → the trailing UUID.
private func codexIDFromFileName(_ name: String) -> String? {
    guard let r = name.range(of: #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}(?=\.jsonl$)"#,
                             options: .regularExpression) else { return nil }
    return String(name[r])
}

// MARK: - Full-text search

func foldForSearch(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
}

/// Every word occurs in the user or assistant message text of the file (not in tool calls, tool output or
/// JSON keys). Streams the file in chunks; only message lines are decoded, and a raw-byte check skips most
/// of them cheaply. Stops as soon as every word was seen.
private func fileMessagesContain(_ file: URL, provider: AgentProvider, words: [String]) -> Bool {
    guard !words.isEmpty else { return true }
    guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
    defer { try? handle.close() }
    var missing = Set(words)
    // Words that survive the byte-level folding below unchanged can be looked for in the raw line first; a line
    // is only decoded when one of them appears in it. Other words (non-Latin scripts, quotes, backslashes)
    // make every message line decoded.
    let rawNeedles: [String: [UInt8]] = Dictionary(uniqueKeysWithValues: words.compactMap { w in
        w.utf8.allSatisfy({ $0 < 0x80 && $0 != 0x22 && $0 != 0x5C }) ? (w, Array(w.utf8)) : nil
    })
    let decodeAll = rawNeedles.count < words.count

    let check: (Data) -> Void = { line in
        guard lineMayHoldMessage(line, provider: provider) else { return }
        if !decodeAll && !bytesContain(line, needleEscape) {
            let folded = foldBytesForSearch(line)
            guard missing.contains(where: { rawNeedles[$0].map { bytesContain(folded, $0) } ?? true }) else { return }
        }
        guard let o = jsonObject(line) else { return }
        let texts = messageTexts(o, provider: provider)
        guard !texts.isEmpty else { return }
        let hay = foldForSearch(texts.joined(separator: "\n"))
        for w in missing where hay.contains(w) { missing.remove(w) }
    }

    var offset: UInt64 = 0
    var carry = Data()
    let chunkSize = 4 << 20
    while !missing.isEmpty {
        let chunk = readBytes(handle, offset: offset, length: chunkSize)
        let atEnd = chunk.count < chunkSize
        offset += UInt64(chunk.count)
        carry.append(chunk)
        let used = forEachLine(carry, includeUnterminated: atEnd) { line in
            check(line)
            return !missing.isEmpty
        }
        if atEnd || missing.isEmpty { break }
        carry = Data(carry[(carry.startIndex + used)...])
    }
    return missing.isEmpty
}

/// For each code point U+0000–U+017F: the ASCII byte it folds to (case and diacritics removed), or 0.
private let latinFoldTable: [UInt8] = (0..<0x180).map { cp in
    guard let u = Unicode.Scalar(cp) else { return 0 }
    let f = Array(foldForSearch(String(Character(u))).utf8)
    return f.count == 1 && f[0] < 0x80 ? f[0] : 0
}

/// The raw UTF-8 bytes with ASCII lowercased and Latin letters with diacritics (U+00C0–U+017F) replaced by their
/// base letter, so an ASCII search word can be looked for with memmem. Other bytes are copied.
private func foldBytesForSearch(_ d: Data) -> Data {
    let n = d.count
    var out = Data(count: n)
    let written: Int = out.withUnsafeMutableBytes { ob in
        let o = ob.bindMemory(to: UInt8.self).baseAddress!
        return d.withUnsafeBytes { ib in
            let p = ib.bindMemory(to: UInt8.self).baseAddress!
            return latinFoldTable.withUnsafeBufferPointer { table in
                var i = 0, j = 0
                while i < n {
                    let b = p[i]
                    if b < 0x80 {
                        o[j] = (b >= 0x41 && b <= 0x5A) ? b | 0x20 : b
                        i += 1; j += 1
                    } else if b >= 0xC2 && b <= 0xC5 && i + 1 < n && p[i + 1] & 0xC0 == 0x80 {
                        let cp = Int(b & 0x1F) << 6 | Int(p[i + 1] & 0x3F)
                        let m = table[cp]
                        if m != 0 { o[j] = m; j += 1 } else { o[j] = b; o[j + 1] = p[i + 1]; j += 2 }
                        i += 2
                    } else {
                        o[j] = b
                        i += 1; j += 1
                    }
                }
                return j
            }
        }
    }
    out.count = written
    return out
}

private let needleAssistantType = Array(#""type":"assistant""#.utf8)
private let needleResponseItem = Array(#""type":"response_item""#.utf8)
private let needleEventMsg = Array(#""type":"event_msg""#.utf8)
private let needleMessageType = Array(#""type":"message""#.utf8)

private func lineMayHoldMessage(_ line: Data, provider: AgentProvider) -> Bool {
    switch provider {
    case .claude:
        if bytesContain(line, needleUserType) { return !bytesContain(line, needleToolResult) }
        return bytesContain(line, needleAssistantType)
    case .codex:
        if bytesContain(line, needleResponseItem) { return bytesContain(line, needleMessageType) }
        return bytesContain(line, needleEventMsg) || bytesContain(line, needleMessageType)
    }
}

/// The conversational text of one line: what the person and the agent wrote.
private func messageTexts(_ o: [String: Any], provider: AgentProvider) -> [String] {
    switch provider {
    case .claude:
        guard let type = o["type"] as? String, type == "user" || type == "assistant", o["isMeta"] as? Bool != true else { return [] }
        return claudeTexts(o["message"])
    case .codex:
        if let t = codexTypedText(o) { return [t] }
        if o["type"] as? String == "event_msg", let p = o["payload"] as? [String: Any], p["type"] as? String == "agent_message",
           let m = p["message"] as? String { return [m] }
        if let t = codexResponseText(o, role: ["user", "assistant"]), !codexInjected(t) { return [t] }
        return []
    }
}

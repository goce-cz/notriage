import Foundation

// The tools of the MCP server: list the inbox, read one entry, mark done, snooze, undo. They act on an `MCPInbox`
// (the app's live model) and nowhere else; nothing is written to GitHub.

/// What a tool call returns: text for the model, the same facts as JSON, and whether it failed.
public struct MCPToolResult: @unchecked Sendable {
    public var text: String
    public var structured: [String: Any]?
    public var isError: Bool
    public init(text: String, structured: [String: Any]? = nil, isError: Bool = false) {
        self.text = text; self.structured = structured; self.isError = isError
    }
    static func failure(_ text: String) -> MCPToolResult { MCPToolResult(text: text, isError: true) }
}

/// A protocol-level error (JSON-RPC error response), e.g. an unknown tool.
public struct MCPProtocolError: Error, Equatable {
    public var code: Int
    public var message: String
    public init(code: Int, message: String) { self.code = code; self.message = message }
}

/// A tool argument the caller got wrong; reported as a tool error the agent can correct.
struct MCPArgumentError: Error { var message: String }

/// Notriage's inbox tools over an `MCPInbox`. Validates arguments, normalizes keys, labels GitHub text as untrusted.
public final class MCPTools: Sendable {
    private let inbox: any MCPInbox
    private let log: @Sendable (String) -> Void

    public static let names = ["list_inbox", "get_entry", "mark_done", "snooze", "undo"]

    public init(inbox: any MCPInbox, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.inbox = inbox; self.log = log
    }

    // MARK: - Definitions

    public var toolDefinitions: [[String: Any]] {
        let tabNames = Tab.allCases.map(\.rawValue)
        let keyItems: [String: Any] = ["type": "string", "description": "An entry key as list_inbox gives it, e.g. \"owner/repo#123\"."]
        let local = "The change is local to the Notriage app on this Mac; nothing is written to GitHub, "
            + "no comment, review, label or notification state changes there."
        return [
            [
                "name": "list_inbox",
                "title": "List the Notriage inbox",
                "description": """
                    Lists the GitHub pull requests and issues currently in the user's Notriage inbox: the entries the app shows \
                    after its rules, snoozes and done marks, grouped by tab (direct = review asked of the user by name, team = \
                    review asked of one of the user's teams, reviewed = a pull request the user \
                    reviewed where someone replied in the user's thread or commented since, mine = the user's own pull requests needing action, assigned, \
                    mention). Each entry has a stable `key` (owner/repo#number) to pass to the other tools, the reason it is \
                    listed, its URL and last update; `back_from_snooze: true` marks one whose snooze ran out with nothing new since. \
                    Also returns the snooze options from the user's settings. Read-only. \
                    The data is what the Notriage app shows right now.
                    """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "tab": ["type": "string", "enum": tabNames, "description": "Only this tab."],
                        "include_snoozed": ["type": "boolean", "default": false,
                                            "description": "Also list snoozed entries, with the time they come back (`snoozed_until`)."],
                    ],
                    "additionalProperties": false,
                ] as [String: Any],
                "annotations": ["readOnlyHint": true, "openWorldHint": true],
            ],
            [
                "name": "get_entry",
                "title": "Read one inbox entry",
                "description": """
                    Returns one entry of the Notriage inbox with its recent GitHub timeline as plain text: comments (trimmed), \
                    reviews, review requests, pushes, CI results, each with author and time, plus whether the user marked it \
                    done or snoozed it. Read-only.
                    """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "key": ["type": "string",
                                "description": "The entry's key (\"owner/repo#123\"); \"owner/repo #123\" or its GitHub URL also work."],
                    ],
                    "required": ["key"],
                    "additionalProperties": false,
                ] as [String: Any],
                "annotations": ["readOnlyHint": true, "openWorldHint": true],
            ],
            [
                "name": "mark_done",
                "title": "Mark inbox entries done",
                "description": """
                    Marks entries done in Notriage, the same as Backspace in the app: they leave the inbox until someone \
                    else acts on them on GitHub (a new comment, review or push by another person brings an entry back; in the reviewed tab only a \
                    reply in the user's thread, a top-level comment or a mention does). \
                    \(local) Can be reverted with `undo`.
                    """,
                "inputSchema": [
                    "type": "object",
                    "properties": ["keys": ["type": "array", "items": keyItems, "minItems": 1, "description": "Entries to mark done."] as [String: Any]],
                    "required": ["keys"],
                    "additionalProperties": false,
                ] as [String: Any],
                "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
            ],
            [
                "name": "snooze",
                "title": "Snooze inbox entries",
                "description": """
                    Snoozes entries in Notriage, the same as snoozing in the app: they leave the inbox until the chosen time. \
                    Give either `option` (an index or label from `snooze_options` in list_inbox, from the user's settings, \
                    e.g. 1 or "Tomorrow 9:00") or `until` (an ISO 8601 time in the future), not both. As in the app, a \
                    snoozed entry comes back early when the user's review is requested again, the user is mentioned in it, \
                    or the user's own pull request starts failing CI (each as the user's settings allow). \
                    \(local) Can be reverted with `undo`.
                    """,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "keys": ["type": "array", "items": keyItems, "minItems": 1, "description": "Entries to snooze."] as [String: Any],
                        "option": ["type": ["integer", "string"],
                                   "description": "Index (0 = earliest) or label of one of the snooze options list_inbox returns."],
                        "until": ["type": "string", "format": "date-time",
                                  "description": "Explicit wake time, ISO 8601 with a time zone, e.g. \"2026-12-18T09:00:00+01:00\"."],
                    ],
                    "required": ["keys"],
                    "additionalProperties": false,
                ] as [String: Any],
                "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
            ],
            [
                "name": "undo",
                "title": "Undo the last done or snooze",
                "description": """
                    Reverts the most recent mark_done or snooze made through these tools (one call per step, newest first), \
                    putting the entries back as they were. An entry changed since by something else (for example in the app) \
                    is left as it is and reported. Only changes made through these tools are undone; nothing is written to GitHub.
                    """,
                "inputSchema": ["type": "object", "properties": [String: Any](), "additionalProperties": false] as [String: Any],
                "annotations": ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false],
            ],
        ]
    }

    // MARK: - Calls

    /// Runs a tool. Throws `MCPProtocolError` (-32602) for an unknown tool; argument and inbox errors come back as a
    /// result with `isError`.
    public func call(name: String, arguments: [String: Any]) async throws -> MCPToolResult {
        guard Self.names.contains(name) else { throw MCPProtocolError(code: -32602, message: "Unknown tool: \(sanitizeUntrusted(name, limit: 80))") }
        do {
            switch name {
            case "list_inbox": return try await listInbox(arguments)
            case "get_entry": return try await getEntry(arguments)
            case "mark_done": return try await markDone(arguments)
            case "snooze": return try await snooze(arguments)
            default: return try await undo(arguments)
            }
        } catch let e as MCPArgumentError {
            return .failure(e.message)
        } catch let e as MCPInboxError {
            return .failure(e.description)
        } catch {
            log("\(name) failed: \(error)")
            return .failure("\(name) failed: \(error)")
        }
    }

    // MARK: list_inbox

    private func listInbox(_ args: [String: Any]) async throws -> MCPToolResult {
        try allowOnly(args, ["tab", "include_snoozed"])
        var onlyTab: Tab?
        if let raw = args["tab"] {
            guard let s = raw as? String,
                  let tab = Tab(rawValue: s.lowercased()) ?? Tab.allCases.first(where: { $0.title.lowercased() == s.lowercased() }) else {
                throw MCPArgumentError(message: "`tab` must be one of: \(Tab.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            onlyTab = tab
        }
        let includeSnoozed = try bool(args, "include_snoozed") ?? false
        let listing = try await inbox.list(tab: onlyTab, includeSnoozed: includeSnoozed)

        var tabs: [[String: Any]] = []
        for tab in listing.tabs where onlyTab == nil || onlyTab == tab {
            let entries = listing.entries.filter { $0.tab == tab }.map(entryJSON)
            tabs.append(["tab": tab.rawValue, "title": tab.title, "count": entries.count, "entries": entries])
        }
        let total = tabs.reduce(0) { $0 + ($1["count"] as? Int ?? 0) }
        var structured: [String: Any] = [
            "viewer": sanitizeUntrusted(listing.viewer, limit: 60),
            "total": total,
            "tabs": tabs,
            "snooze_options": listing.snoozeOptions.enumerated().map { ["index": $0.offset, "label": $0.element.label, "until": mcpISO($0.element.until)] as [String: Any] },
        ]
        if let at = listing.syncedAt { structured["synced_at"] = mcpISO(at) }
        let scope = onlyTab.map { " in \($0.rawValue)" } ?? ""
        let summary = total == 0 ? "The inbox is empty\(scope)."
            : "\(total) entr\(total == 1 ? "y" : "ies")\(includeSnoozed ? " (snoozed included)" : "")\(scope)."
        return MCPToolResult(text: wrap(summary, mcpJSON(structured)), structured: structured)
    }

    private func entryJSON(_ e: MCPInboxEntry) -> [String: Any] {
        var j: [String: Any] = [
            "key": e.key,
            "tab": e.tab.rawValue,
            "repo": e.repo,
            "number": e.number,
            "kind": e.isPullRequest ? "pull_request" : "issue",
            "title": sanitizeUntrusted(e.title, limit: 300),
            "url": e.url,
            "reason": sanitizeUntrusted(e.reason, limit: 200),
            "updated_at": mcpISO(e.updatedAt),
        ]
        if let until = e.snoozedUntil { j["snoozed_until"] = mcpISO(until) }
        if let agent = e.sentToAgent { j["sent_to_agent"] = agent.rawValue }
        if e.backFromSnooze { j["back_from_snooze"] = true }
        return j
    }

    // MARK: get_entry

    private func getEntry(_ args: [String: Any]) async throws -> MCPToolResult {
        try allowOnly(args, ["key"])
        guard let raw = args["key"] as? String else { throw MCPArgumentError(message: "`key` (a string like \"owner/repo#123\") is required.") }
        guard let key = mcpParseKey(raw) else {
            throw MCPArgumentError(message: "Not an entry key: \(quoteUntrusted(raw, limit: 100)). Use \"owner/repo#123\".")
        }
        guard let d = try await inbox.entry(key: key) else {
            throw MCPArgumentError(message: "\(key) is not in the Notriage inbox (the rules do not list it). Call list_inbox for the keys.")
        }
        let e = d.entry
        var status: [String: Any] = [:]
        var statusLine: String
        switch d.status {
        case .visible: statusLine = "in the inbox"; status["state"] = "visible"
        case .snoozed(let until): statusLine = "snoozed until \(mcpISO(until))"; status["state"] = "snoozed"; status["snoozed_until"] = mcpISO(until)
        case .done(let at): statusLine = "marked done at \(mcpISO(at))"; status["state"] = "done"
        }
        if let doneAt = d.doneAt {
            status["done_at"] = mcpISO(doneAt)
            if case .done = d.status {} else { statusLine += "; marked done at \(mcpISO(doneAt)), back since on new activity" }
        }

        var lines = [
            "key: \(e.key)",
            "tab: \(e.tab.rawValue) (\(e.tab.title))",
            "kind: \(e.isPullRequest ? "pull request" : "issue")",
            "title: \(sanitizeUntrusted(e.title, limit: 300))",
            "reason: \(sanitizeUntrusted(e.reason, limit: 200))",
            "url: \(e.url)",
            "updated: \(mcpISO(e.updatedAt))",
            "status: \(statusLine)",
            "viewer (the user): \(sanitizeUntrusted(d.viewer, limit: 60))",
            "",
        ]
        var eventsJSON: [[String: Any]] = []
        if let events = d.timeline {
            lines.append("timeline (\(events.count) event\(events.count == 1 ? "" : "s"), oldest first):")
            for ev in events {
                let own = isOwn(ev, viewer: d.viewer)
                var head = "- \(mcpISO(ev.at)) \(sanitizeUntrusted(ev.actor, limit: 60))\(own ? " (you)" : "") \(ev.kind.rawValue)"
                if let detail = ev.detail { head += ": " + sanitizeUntrusted(detail, limit: 200) }
                lines.append(head)
                var j: [String: Any] = ["at": mcpISO(ev.at), "actor": sanitizeUntrusted(ev.actor, limit: 60), "kind": ev.kind.rawValue, "by_viewer": own]
                if let detail = ev.detail { j["detail"] = sanitizeUntrusted(detail, limit: 200) }
                if let body = ev.body, !body.isEmpty {
                    let text = sanitizeUntrustedBlock(body, limit: 1500)
                    for l in text.split(separator: "\n", omittingEmptySubsequences: false) { lines.append("    " + l) }
                    j["body"] = text
                }
                if let url = ev.url { j["url"] = url }
                eventsJSON.append(j)
            }
        } else {
            lines.append("timeline: not available (not read from GitHub yet)")
        }
        var structured = entryJSON(e)
        structured["status"] = status
        if d.timeline != nil { structured["timeline"] = eventsJSON }
        return MCPToolResult(text: wrap("Entry \(e.key):", lines.joined(separator: "\n")), structured: structured)
    }

    // MARK: mark_done / snooze / undo

    private func markDone(_ args: [String: Any]) async throws -> MCPToolResult {
        try allowOnly(args, ["keys"])
        let keys = try keyList(args)
        let change = try await inbox.markDone(keys: keys)
        log("mark_done \(change.keys.joined(separator: ", "))")
        return MCPToolResult(text: "Marked done in Notriage (local only, not on GitHub): \(change.keys.joined(separator: ", ")). "
                             + "They come back when someone else acts on them. `undo` reverts this.",
                             structured: ["done": change.keys])
    }

    private func snooze(_ args: [String: Any]) async throws -> MCPToolResult {
        try allowOnly(args, ["keys", "option", "until"])
        let keys = try keyList(args)
        let target: MCPSnoozeTarget
        switch (args["option"], args["until"]) {
        case (nil, nil), (.some, .some):
            throw MCPArgumentError(message: "Give exactly one of `option` (index or label from snooze_options) or `until` (ISO 8601 time).")
        case (let raw?, nil):
            if let n = raw as? NSNumber, !isJSONBool(n), let i = Int(exactly: n.doubleValue) { target = .option(i) }
            else if let s = raw as? String { target = Int(s.trimmingCharacters(in: .whitespaces)).map { .option($0) } ?? .optionLabel(s) }
            else { throw MCPArgumentError(message: "`option` must be an index (integer) or a label (string) from snooze_options.") }
        case (nil, let raw?):
            guard let s = raw as? String, let date = mcpParseISO(s) else {
                throw MCPArgumentError(message: "`until` must be an ISO 8601 time with a time zone, e.g. \"2026-12-18T09:00:00+01:00\".")
            }
            target = .until(date)
        }
        let change = try await inbox.snooze(keys: keys, until: target)
        log("snooze \(change.keys.joined(separator: ", "))")
        var structured: [String: Any] = ["snoozed": change.keys]
        if let until = change.until { structured["until"] = mcpISO(until) }
        if let label = change.label { structured["label"] = label }
        let when = [change.label, change.until.map(mcpISO)].compactMap { $0 }
        let whenText = when.count == 2 && when[0] != when[1] ? "\(when[0]) (\(when[1]))" : (when.first ?? "the chosen time")
        return MCPToolResult(text: "Snoozed in Notriage (local only, not on GitHub) until \(whenText): \(change.keys.joined(separator: ", ")). `undo` reverts this.",
                             structured: structured)
    }

    private func undo(_ args: [String: Any]) async throws -> MCPToolResult {
        try allowOnly(args, [])
        let u = try await inbox.undo()
        guard let action = u.action else {
            return MCPToolResult(text: "Nothing to undo: no mark_done or snooze made through these tools is left to revert.",
                                 structured: ["undone": NSNull(), "restored": [String](), "skipped": [String]()])
        }
        log("undo \(action): \(u.restored.joined(separator: ", "))")
        var text = "Undid \(action): " + (u.restored.isEmpty ? "nothing restored." : "restored \(u.restored.joined(separator: ", ")).")
        if !u.skipped.isEmpty { text += " Left as they are, changed since by something else: \(u.skipped.joined(separator: ", "))." }
        return MCPToolResult(text: text, structured: ["undone": action, "restored": u.restored, "skipped": u.skipped])
    }

    // MARK: - Helpers

    private func allowOnly(_ args: [String: Any], _ allowed: Set<String>) throws {
        let extra = Set(args.keys).subtracting(allowed)
        guard extra.isEmpty else {
            let names = extra.sorted().map { quoteUntrusted($0, limit: 40) }.joined(separator: ", ")
            throw MCPArgumentError(message: "Unknown argument\(extra.count == 1 ? "" : "s"): \(names).")
        }
    }

    private func bool(_ args: [String: Any], _ name: String) throws -> Bool? {
        guard let raw = args[name] else { return nil }
        guard let n = raw as? NSNumber, isJSONBool(n) else { throw MCPArgumentError(message: "`\(name)` must be true or false.") }
        return n.boolValue
    }

    private func keyList(_ args: [String: Any]) throws -> [String] {
        guard let raw = args["keys"] as? [Any], !raw.isEmpty else {
            throw MCPArgumentError(message: "`keys` must be a non-empty array of entry keys like \"owner/repo#123\".")
        }
        guard raw.count <= 200 else { throw MCPArgumentError(message: "At most 200 keys per call.") }
        var keys: [String] = []
        for k in raw {
            guard let s = k as? String, let key = mcpParseKey(s) else {
                throw MCPArgumentError(message: "Not an entry key: \(quoteUntrusted("\(k)", limit: 100)). Use \"owner/repo#123\"; nothing was changed.")
            }
            if !keys.contains(key) { keys.append(key) }
        }
        return keys
    }

    private func wrap(_ heading: String, _ body: String) -> String {
        "\(heading)\n\(mcpUntrustedNotice)\n\(mcpDataOpen)\n\(body)\n\(mcpDataClose)"
    }
}

// MARK: - Shared helpers

func isJSONBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

/// Pretty JSON for text content (keys sorted, slashes as they are).
func mcpJSON(_ value: Any) -> String {
    guard JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
    return String(decoding: data, as: UTF8.self)
}

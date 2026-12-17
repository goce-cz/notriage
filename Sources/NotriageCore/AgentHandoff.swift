import Foundation

// Contract for "Address": handing an inbox entry to a coding-agent thread (Claude Code or Codex).
// Types and signatures are fixed; the functions are implemented in AgentThreads.swift and AgentLaunch.swift.
// Everything here only reads the tools' local session files. It never writes into ~/.claude or ~/.codex.

public enum AgentProvider: String, Codable, CaseIterable, Sendable {
    case claude, codex
    public var displayName: String { self == .claude ? "Claude" : "Codex" }
}

/// Where a thread was created, from its session file: the tool's command line, or its desktop app.
/// Claude Code lines carry "entrypoint" ("cli", "claude-desktop", …); a Codex session_meta has "source" and
/// "originator" ("cli" / "codex_cli_rs", or "vscode" with "Codex Desktop" from the desktop app).
public enum AgentThreadOrigin: String, Codable, Sendable {
    case cli, desktop, unknown
}

/// One existing conversation of a coding agent, as found on disk.
public struct AgentThread: Identifiable, Equatable, Sendable {
    public var provider: AgentProvider
    /// The id the tool resumes by.
    public var sessionID: String
    /// Short human title: the tool's own summary/title when it has one, else the first user message, one line.
    public var title: String
    /// The folder the thread runs in.
    public var cwd: String
    public var updatedAt: Date
    /// The session file, for full-text search.
    public var file: URL
    /// Where the thread was created (decides where it resumes, see `agentRoute`).
    public var origin: AgentThreadOrigin
    public var id: String { provider.rawValue + ":" + sessionID }
    public init(provider: AgentProvider, sessionID: String, title: String, cwd: String, updatedAt: Date, file: URL,
                origin: AgentThreadOrigin = .unknown) {
        self.provider = provider; self.sessionID = sessionID; self.title = title; self.cwd = cwd; self.updatedAt = updatedAt; self.file = file
        self.origin = origin
    }
}

/// Where the hand-off goes: an existing thread, or a new one in a folder.
public enum AgentTarget: Equatable, Sendable {
    case existing(AgentThread)
    case new(provider: AgentProvider, cwd: String)
}

/// Lists threads of the given providers, newest first, at most `limit`. Cheap: reads only as much of each
/// file as the title needs. `home` is injectable for tests. Missing folders give an empty list, never an error.
///
/// `public func listAgentThreads(providers: [AgentProvider], limit: Int = 300, home: URL = …) -> [AgentThread]`
/// is in AgentThreads.swift.

/// Filters by title and folder (case- and diacritic-insensitive, every word must match).
/// With `fullText`, a thread also matches when every word occurs in the message text of its file.
///
/// `public func searchAgentThreads(_ threads: [AgentThread], query: String, fullText: Bool) -> [AgentThread]`
/// is in AgentThreads.swift.

/// The message the agent receives: the configured prompt, then one block per entry (repository, number, title,
/// link, why it is in the inbox, and its recent timeline as plain text). Text from GitHub is quoted as data.
///
/// `public func agentHandoffMessage(prompt: String, entries: [(entry: Entry, timeline: [TimelineEvent])]) -> String`
/// is in AgentLaunch.swift.

/// The shell script that opens the target with the message already sent, to be run in a terminal window.
/// The message is passed safely (written to `messageFile` and read from it), never interpolated into the shell line.
///
/// `public func agentLaunchScript(target: AgentTarget, messageFile: URL) -> String` is in AgentLaunch.swift.

import Foundation

// Running the AI command-line tools: locating them without the shell PATH, the exact invocation,
// a timeout, and mapping failures to descriptive errors. The process runner is injectable so tests
// never start a real CLI.

public enum AIError: Error, CustomStringConvertible, Equatable, LocalizedError {
    /// The CLI was not found; `tried` lists the places looked at.
    case cliNotFound(provider: Settings.AIProvider, tried: [String])
    /// The CLI could not be started at all.
    case launchFailed(String)
    /// The CLI says it is not signed in (or its sign-in expired).
    case notSignedIn(provider: Settings.AIProvider, message: String)
    /// Non-zero exit or an error result; `message` is stderr or the CLI's own error text.
    case cliFailed(status: Int32, message: String)
    case timedOut(seconds: Int)
    /// The answer contained no JSON object; carries the start of the text.
    case unparsableOutput(String)

    public var description: String {
        switch self {
        case .cliNotFound(let p, let tried):
            let name = p == .codexCLI ? "codex" : "claude"
            let env = p == .codexCLI ? "NOTRIAGE_CODEX" : "NOTRIAGE_CLAUDE"
            return "The \(name) CLI was not found (looked at \(tried.joined(separator: ", "))). Install it or set \(env) to its full path."
        case .launchFailed(let detail):
            return "Could not start the AI CLI: \(detail)"
        case .notSignedIn(let p, let message):
            let name = p == .codexCLI ? "codex" : "claude"
            return "The \(name) CLI is not signed in. Run `\(name)` in Terminal once to sign in. (\(message))"
        case .cliFailed(let status, let message):
            return "The AI CLI failed (exit code \(status)): \(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))"
        case .timedOut(let seconds):
            return "The AI CLI did not answer within \(seconds) s and was stopped."
        case .unparsableOutput(let start):
            return "The AI answer could not be read as JSON: \(start)"
        }
    }
    public var errorDescription: String? { description }
}

// MARK: - Process runner

public struct AIProcessRequest: Sendable, Equatable {
    public var executable: String
    public var arguments: [String]
    public var stdin: Data
    public var workingDirectory: URL
    public var environment: [String: String]
    public var timeout: TimeInterval
    public init(executable: String, arguments: [String], stdin: Data, workingDirectory: URL, environment: [String: String], timeout: TimeInterval) {
        self.executable = executable; self.arguments = arguments; self.stdin = stdin
        self.workingDirectory = workingDirectory; self.environment = environment; self.timeout = timeout
    }
}

public struct AIProcessResult: Sendable, Equatable {
    public var status: Int32
    public var stdout: Data
    public var stderr: String
    public init(status: Int32, stdout: Data, stderr: String) { self.status = status; self.stdout = stdout; self.stderr = stderr }
}

/// Runs one child process to completion. Throws `AIError.timedOut` / `.launchFailed`.
public protocol AIProcessRunner: Sendable {
    func run(_ request: AIProcessRequest) throws -> AIProcessResult
}

/// The real runner: Foundation.Process with pipes, stdin written on a background thread,
/// SIGTERM at the timeout and SIGKILL two seconds later.
public struct SystemProcessRunner: AIProcessRunner {
    public init() {}
    public func run(_ request: AIProcessRequest) throws -> AIProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.executable)
        process.arguments = request.arguments
        process.environment = request.environment
        process.currentDirectoryURL = request.workingDirectory
        let input = Pipe(), out = Pipe(), err = Pipe()
        process.standardInput = input
        process.standardOutput = out
        process.standardError = err
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch {
            throw AIError.launchFailed("\(request.executable): \(error.localizedDescription)")
        }
        let outDrain = PipeDrain(out.fileHandleForReading)
        let errDrain = PipeDrain(err.fileHandleForReading)
        let stdinData = request.stdin
        let writer = input.fileHandleForWriting
        Thread.detachNewThread {
            // A child that exits early closes its end; ignore the resulting write error.
            try? writer.write(contentsOf: stdinData)
            try? writer.close()
        }
        if exited.wait(timeout: .now() + request.timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
            throw AIError.timedOut(seconds: Int(request.timeout))
        }
        let stdout = outDrain.wait()
        let stderr = String(decoding: errDrain.wait(), as: UTF8.self)
        return AIProcessResult(status: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}

// MARK: - Locating the CLI

public struct CLILocation: Sendable, Equatable {
    public var path: String?
    public var tried: [String]
    public init(path: String?, tried: [String]) { self.path = path; self.tried = tried }
}

/// Order: $NOTRIAGE_CLAUDE / $NOTRIAGE_CODEX, ~/.local/bin, /opt/homebrew/bin, /usr/local/bin
/// (claude also ~/.claude/local, the old npm "local" install), then the directories of PATH.
public func locateAICLI(_ provider: Settings.AIProvider,
                        environment: [String: String] = ProcessInfo.processInfo.environment,
                        home: String = NSHomeDirectory(),
                        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> CLILocation {
    let name: String, envKey: String
    switch provider {
    case .off: return CLILocation(path: nil, tried: [])
    case .claudeCLI: name = "claude"; envKey = "NOTRIAGE_CLAUDE"
    case .codexCLI: name = "codex"; envKey = "NOTRIAGE_CODEX"
    }
    var tried: [String] = []
    if let override = environment[envKey], !override.isEmpty {
        tried.append(override)
        if isExecutable(override) { return CLILocation(path: override, tried: tried) }
    } else {
        tried.append("$\(envKey) (unset)")
    }
    var candidates = ["\(home)/.local/bin/\(name)", "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
    if provider == .claudeCLI { candidates.append("\(home)/.claude/local/\(name)") }
    for dir in (environment["PATH"] ?? "").split(separator: ":").map(String.init) where !dir.isEmpty {
        candidates.append((dir as NSString).appendingPathComponent(name))
    }
    for c in candidates where !tried.contains(c) {
        tried.append(c)
        if isExecutable(c) { return CLILocation(path: c, tried: tried) }
    }
    return CLILocation(path: nil, tried: tried)
}

/// Variables that mark "running inside a Claude Code session"; removed so the child is a plain, top-level run.
private let nestedSessionVariables: Set<String> = [
    "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_HOST_SESSION_ID",
    "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_CODE_MESSAGING_TOKEN", "CLAUDE_CODE_SSE_PORT", "CLAUDE_CODE_EXECPATH", "CLAUDE_PID",
    "CLAUDE_EFFORT", "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_CODE_CHILD_NOTES_DIR", "CLAUDE_CODE_SIMPLE", "AI_AGENT",
]

func aiChildEnvironment(_ inherited: [String: String]) -> [String: String] {
    var env = inherited.filter { !nestedSessionVariables.contains($0.key) }
    env["PATH"] = childPath(inherited["PATH"])
    env["NO_COLOR"] = "1"
    env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"  // no update checks / telemetry from a background helper
    return env
}

// MARK: - Invocations

/// `claude` in print mode, settled from `claude --help` (2.1.330):
/// -p (print, non-interactive) reading the prompt from stdin; --output-format json (one result object
/// with `result`, `is_error`); --system-prompt replaces the default coding-agent prompt; --tools ""
/// removes every built-in tool; --strict-mcp-config without --mcp-config loads no MCP servers;
/// --permission-mode dontAsk denies anything not pre-approved; --safe-mode skips CLAUDE.md, hooks,
/// plugins, skills and custom agents (auth and model selection still work); --disable-slash-commands;
/// --no-session-persistence keeps the run out of the resume list. Runs in an empty temp directory.
func claudeArguments(system: String, model: String?, minimal: Bool = false) -> [String] {
    var args = ["-p", "--output-format", "json", "--tools", "", "--system-prompt", system]
    if !minimal {
        args += ["--no-session-persistence", "--strict-mcp-config", "--permission-mode", "dontAsk", "--safe-mode", "--disable-slash-commands"]
    }
    if let model, !model.isEmpty { args += ["--model", model] }
    return args
}

/// UNTESTED (codex is not installed on the development machine); written from the documented
/// `codex exec` interface: non-interactive, prompt "-" read from stdin, read-only sandbox (no writes,
/// no network), no git-repo check (the working directory is an empty temp dir), the last message
/// written to a file. Codex has no system-prompt flag, so the instructions lead the stdin prompt.
/// Note: Codex cannot be stripped of its shell tool from the command line; the read-only sandbox is
/// the limit.
func codexArguments(model: String?, lastMessageFile: String, workingDirectory: String) -> [String] {
    var args = ["exec", "--skip-git-repo-check", "--sandbox", "read-only", "--color", "never",
                "--cd", workingDirectory, "--output-last-message", lastMessageFile]
    if let model, !model.isEmpty { args += ["--model", model] }
    args.append("-")
    return args
}

/// Reads claude's `--output-format json` result. Falls back to the raw text when stdout is not that
/// shape (an older CLI). Maps error results to AIError.
func claudeResultText(_ result: AIProcessResult) throws -> String {
    let text = String(decoding: result.stdout, as: UTF8.self)
    if let obj = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any], obj["type"] as? String == "result" || obj["result"] != nil {
        let message = (obj["result"] as? String) ?? ""
        let isError = (obj["is_error"] as? Bool) ?? false
        if isError || result.status != 0 {
            throw mapFailure(provider: .claudeCLI, status: result.status, message: message.isEmpty ? result.stderr : message)
        }
        return message
    }
    if result.status != 0 {
        throw mapFailure(provider: .claudeCLI, status: result.status, message: result.stderr.isEmpty ? text : result.stderr)
    }
    return text
}

func mapFailure(provider: Settings.AIProvider, status: Int32, message: String) -> AIError {
    let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = m.lowercased()
    let authHints = ["failed to authenticate", "not logged in", "please run /login", "invalid api key", "oauth", "login required",
                     "not signed in", "authentication", "401"]
    if authHints.contains(where: { lower.contains($0) }) { return .notSignedIn(provider: provider, message: m) }
    return .cliFailed(status: status, message: m.isEmpty ? "(no output)" : m)
}

func isUnknownOptionError(_ e: Error) -> Bool {
    guard case .cliFailed(_, let message) = e as? AIError else { return false }
    let l = message.lowercased()
    return l.contains("unknown option") || l.contains("unexpected argument") || l.contains("unrecognized")
}

// MARK: - Models

/// A model the CLI offers: the value passed to `--model`, and the name to show for it.
public struct AIModelChoice: Equatable, Sendable {
    public var value: String
    public var name: String
    public init(value: String, name: String) { self.value = value; self.name = name }
}

/// The models `codex debug models` (codex-cli 0.177) lists: `{"models":[{"slug":…,"display_name":…,"visibility":"list"|"hide",…}]}`.
/// Only entries with visibility "list", in the order given; the name is the display name, else the slug. nil when the
/// output is not that shape (so the caller falls back to free text).
public func parseCodexModels(_ data: Data) -> [AIModelChoice]? {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let models = obj["models"] as? [[String: Any]] else { return nil }
    var out: [AIModelChoice] = []
    for m in models {
        guard let slug = (m["slug"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !slug.isEmpty,
              (m["visibility"] as? String) == "list", !out.contains(where: { $0.value == slug }) else { continue }
        let display = (m["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        out.append(AIModelChoice(value: slug, name: display.isEmpty ? slug : display))
    }
    return out
}

/// The models the CLI can list, or nil when it cannot. Blocking (up to `timeout`); call off the main thread.
/// Codex: `codex debug models` (makes no model call), located like the engine locates it. Claude: nil; its CLI has
/// no list command (`claude --help` 2.1.330 only documents `--model <alias or full name>`), see `suggestedModels`.
/// nil too when the command is missing, fails, times out or prints something unreadable.
public func listModels(for provider: Settings.AIProvider,
                       environment: [String: String] = ProcessInfo.processInfo.environment,
                       runner: AIProcessRunner = SystemProcessRunner(),
                       locate: ((Settings.AIProvider) -> CLILocation)? = nil,
                       timeout: TimeInterval = 5) -> [AIModelChoice]? {
    guard provider == .codexCLI else { return nil }
    let location = locate?(provider) ?? locateAICLI(provider, environment: environment)
    guard let exe = location.path else { return nil }
    let request = AIProcessRequest(executable: exe, arguments: ["debug", "models"], stdin: Data(),
                                   workingDirectory: FileManager.default.temporaryDirectory,
                                   environment: aiChildEnvironment(environment), timeout: timeout)
    guard let result = try? runner.run(request), result.status == 0 else { return nil }
    return parseCodexModels(result.stdout)
}

/// Built-in suggestions for the settings window's model box, after its "Default" entry (no `--model` flag); any
/// other name can still be typed. Claude: the aliases `claude --help` (2.1.330) names for `--model` ("an alias for
/// the latest model (e.g. 'fable', 'opus', or 'sonnet')"), each resolving to the latest model of its family.
/// Codex: none built in; its list comes from `listModels(for: .codexCLI)`.
public func suggestedModels(for provider: Settings.AIProvider) -> [String] {
    switch provider {
    case .off, .codexCLI: return []
    case .claudeCLI: return ["fable", "opus", "sonnet"]
    }
}

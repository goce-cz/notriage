import AppKit
import NotriageCore

// "Address": what the panel needs from the outside world to hand entries to a coding-agent thread. Everything here
// sits behind a protocol or closure, so renders, the demo and the self check use fakes that never list real threads,
// open Terminal, run a CLI or show a dialog.

/// One entry handed off, with its full fetched timeline.
struct HandoffEntry: Equatable, Sendable {
    var entry: Entry
    var timeline: [TimelineEvent]
}

/// Everything one hand-off needs: where it goes, the prompt, the entries, and which app runs the launch script.
struct AgentHandoffRequest: Equatable, Sendable {
    var target: AgentTarget
    var prompt: String
    var entries: [HandoffEntry]
    /// Bundle id of the terminal app; nil = whatever opens .command files.
    var terminalApp: String?
    /// A terminal window, or the tool's desktop app (see `agentRoute`).
    var route: AgentRoute = .terminal
}

/// Lists and searches existing agent threads. Called off the main thread.
protocol AgentThreadSource: Sendable {
    func list(providers: [AgentProvider]) -> [AgentThread]
    func search(_ threads: [AgentThread], query: String, fullText: Bool) -> [AgentThread]
}

/// The engine: reads the tools' own session files (read only).
struct LiveAgentThreadSource: AgentThreadSource {
    func list(providers: [AgentProvider]) -> [AgentThread] { listAgentThreads(providers: providers) }
    func search(_ threads: [AgentThread], query: String, fullText: Bool) -> [AgentThread] {
        searchAgentThreads(threads, query: query, fullText: fullText)
    }
}

/// A fixed list (demo, renders, self check). Search: every word of the query in the title or the folder,
/// case- and diacritic-insensitive (full text has nothing more to look into).
struct FixedAgentThreadSource: AgentThreadSource {
    var threads: [AgentThread]
    func list(providers: [AgentProvider]) -> [AgentThread] {
        threads.filter { providers.contains($0.provider) }.sorted { $0.updatedAt > $1.updatedAt }
    }
    func search(_ threads: [AgentThread], query: String, fullText: Bool) -> [AgentThread] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return threads.filter { t in
            words.allSatisfy { w in
                t.title.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || t.cwd.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }
}

/// Starts the agent with the hand-off, by `request.route`. Called on the main thread; throws when it could not be
/// started. `lateFailure` is called (on the main thread) when a start that went ahead failed afterwards, with a short
/// reason (the desktop route runs the CLI in the background).
@MainActor
protocol AgentLauncher: AnyObject {
    func launch(_ request: AgentHandoffRequest, lateFailure: @escaping @MainActor (String) -> Void) throws
}

/// Records hand-offs instead of starting anything (demo, renders, self check); `routes` says which way each went.
@MainActor
final class RecordingAgentLauncher: AgentLauncher {
    private(set) var launched: [AgentHandoffRequest] = []
    var routes: [AgentRoute] { launched.map(\.route) }
    var failure: Error?
    /// The late-failure report of the last launch, for the self check to call as the CLI would, afterwards.
    private(set) var lastLateFailure: (@MainActor (String) -> Void)?
    init(failure: Error? = nil) { self.failure = failure }
    func launch(_ request: AgentHandoffRequest, lateFailure: @escaping @MainActor (String) -> Void) throws {
        if let failure { throw failure }
        launched.append(request)
        lastLateFailure = lateFailure
    }
}

/// The general pasteboard, behind a protocol so renders and the self check never touch the real one.
@MainActor
protocol AgentPasteboard: AnyObject {
    func setString(_ text: String)
}

/// The real pasteboard (plain text).
@MainActor
final class SystemPasteboard: AgentPasteboard {
    func setString(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}

/// Keeps what was copied (demo, renders, self check).
@MainActor
final class RecordingPasteboard: AgentPasteboard {
    private(set) var strings: [String] = []
    var last: String? { strings.last }
    func setString(_ text: String) { strings.append(text) }
}

/// Sends each hand-off the way its route says: a terminal window, or the desktop app.
@MainActor
final class RoutingAgentLauncher: AgentLauncher {
    let terminal: AgentLauncher
    let desktop: AgentLauncher
    init(terminal: AgentLauncher, desktop: AgentLauncher) { self.terminal = terminal; self.desktop = desktop }
    func launch(_ request: AgentHandoffRequest, lateFailure: @escaping @MainActor (String) -> Void) throws {
        switch request.route {
        case .terminal: try terminal.launch(request, lateFailure: lateFailure)
        case .desktopApp: try desktop.launch(request, lateFailure: lateFailure)
        }
    }
}

/// Opens an existing Claude thread in the Claude desktop app: runs `claude --desktop --resume <id>` (the command from
/// the engine, `agentDesktopCommand`) as a process of this app, with no terminal window. The message is passed along
/// only when the CLI takes it (`claudeDesktopTakesMessage`); otherwise the caller puts it on the pasteboard.
@MainActor
final class DesktopAgentLauncher: AgentLauncher {
    /// Runs the command; `finished` gets the exit status and the output. Replaced in the self check.
    var run: (AgentDesktopCommand, _ finished: @escaping @MainActor (Int32, String) -> Void) throws -> Void = DesktopAgentLauncher.runProcess
    var shell: () -> String = { ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh" }
    var folderExists: (String) -> Bool = { path in
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }
    /// Seconds after which a run that has not finished is stopped.
    static let timeout: Double = 60

    func launch(_ request: AgentHandoffRequest, lateFailure: @escaping @MainActor (String) -> Void) throws {
        guard case .existing(let thread) = request.target else { throw AgentLaunchError(description: "only an existing thread opens in the app") }
        guard folderExists(thread.cwd) else { throw AgentLaunchError(description: "the folder \(thread.cwd) no longer exists") }
        let message = claudeDesktopTakesMessage
            ? agentHandoffMessage(prompt: request.prompt, entries: request.entries.map { ($0.entry, $0.timeline) }) : nil
        guard let command = agentDesktopCommand(thread: thread, shell: shell(), message: message) else {
            throw AgentLaunchError(description: "\(thread.provider.displayName) threads do not open in an app")
        }
        try run(command) { status, output in
            guard status != 0 else { return }
            let reason = Self.lastLine(output) ?? "exit status \(status)"
            NSLog("Notriage: claude --desktop failed (%d): %@", status, reason)
            lateFailure(reason)
        }
    }

    /// The last non-empty line of the output, without terminal escape sequences.
    static func lastLine(_ output: String) -> String? {
        let plain = output.replacingOccurrences(of: #"\x{1B}\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        return plain.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
    }

    /// Starts the process; its output is read in the background and handed over with the status when it exits.
    static func runProcess(_ command: AgentDesktopCommand, _ finished: @escaping @MainActor (Int32, String) -> Void) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: command.executable)
        p.arguments = command.arguments
        p.currentDirectoryURL = URL(fileURLWithPath: command.cwd, isDirectory: true)
        p.environment = ProcessInfo.processInfo.environment.merging(command.environment) { $1 }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).async {
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let status = p.terminationStatus
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { MainActor.assumeIsolated { finished(status, text) } }
        }
    }
}

struct AgentLaunchError: Error, CustomStringConvertible {
    var description: String
}

/// The real launcher: writes the message and the launch script (from the engine) to a private temp folder and opens
/// the script, a `.command` file, so a terminal runs it. Opening a file needs no Automation permission (scripting
/// Terminal would). The files are left for the system to clean up: the script reads the message when it runs.
@MainActor
final class TerminalAgentLauncher: AgentLauncher {
    /// Opens `script` with the app at `app` (nil: the default app for .command files). Replaced in the self check.
    var open: (_ script: URL, _ app: URL?) throws -> Void = TerminalAgentLauncher.openWithWorkspace
    var makeMessage: (String, [HandoffEntry]) -> String = { prompt, entries in
        agentHandoffMessage(prompt: prompt, entries: entries.map { ($0.entry, $0.timeline) })
    }
    var makeScript: (AgentTarget, URL) -> String = { agentLaunchScript(target: $0, messageFile: $1) }
    var appURL: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    var directory: () -> URL = { FileManager.default.temporaryDirectory }

    func launch(_ request: AgentHandoffRequest, lateFailure: @escaping @MainActor (String) -> Void) throws {
        let fm = FileManager.default
        let dir = directory().appendingPathComponent("notriage-handoff-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let messageFile = dir.appendingPathComponent("message.txt")
        try Data(makeMessage(request.prompt, request.entries).utf8).write(to: messageFile, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: messageFile.path)
        let script = dir.appendingPathComponent("Notriage Address.command")
        try Data(makeScript(request.target, messageFile).utf8).write(to: script, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        // A chosen app that is gone: the system default instead.
        try open(script, request.terminalApp.flatMap(appURL))
    }

    static func openWithWorkspace(_ script: URL, _ app: URL?) throws {
        if let app {
            NSWorkspace.shared.open([script], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { NSLog("Notriage: could not open the agent script: %@", String(describing: error)) }
            }
        } else if !NSWorkspace.shared.open(script) {
            throw AgentLaunchError(description: "No app opens .command files")
        }
    }
}

/// Terminal apps the launch script can be opened with. One is offered only when it is installed and its Info.plist
/// says it opens shell scripts (`.command`, a shell-script or Unix-executable type), so opening the file runs it.
enum TerminalApps {
    static let candidates: [(id: String, name: String)] = [
        ("com.apple.Terminal", "Terminal"), ("com.googlecode.iterm2", "iTerm"), ("com.mitchellh.ghostty", "Ghostty"),
        ("dev.warp.Warp-Stable", "Warp"), ("net.kovidgoyal.kitty", "kitty"), ("com.github.wez.wezterm", "WezTerm"),
        ("org.alacritty", "Alacritty"),
    ]
    static let scriptTypes: Set<String> = ["com.apple.terminal.shell-script", "public.shell-script", "public.unix-executable"]

    /// Whether an app's Info.plist declares that it opens `.command` files (by extension or by type).
    static func runsCommandFiles(infoPlist: [String: Any]) -> Bool {
        guard let types = infoPlist["CFBundleDocumentTypes"] as? [[String: Any]] else { return false }
        return types.contains { t in
            let exts = (t["CFBundleTypeExtensions"] as? [String] ?? []).map { $0.lowercased() }
            let utis = t["LSItemContentTypes"] as? [String] ?? []
            return exts.contains("command") || utis.contains { scriptTypes.contains($0) }
        }
    }

    /// The candidates installed that run a script opened this way, in list order. `infoPlist` reads an app's
    /// Info.plist by bundle id (nil: not installed).
    static func available(lookup: (String) -> [String: Any]? = TerminalApps.installedInfoPlist) -> [(id: String, name: String)] {
        candidates.filter { c in lookup(c.id).map(runsCommandFiles) ?? false }
    }

    static func installedInfoPlist(_ id: String) -> [String: Any]? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return Bundle(url: url)?.infoDictionary
    }

    /// The app to use: the stored one while it is still available, else nil (the system default).
    static func effective(_ stored: String?, available: [String]) -> String? {
        guard let stored, available.contains(stored) else { return nil }
        return stored
    }
}

/// The parts of "Address" that reach outside the app, injectable as a whole.
@MainActor
struct AgentServices {
    var threads: AgentThreadSource
    var launcher: AgentLauncher
    /// Where "Copy for agent" (and the desktop route's message) goes.
    var pasteboard: AgentPasteboard
    /// Asks for the folder new threads of `repo` start in (NSOpenPanel in the app); nil when cancelled.
    var chooseFolder: (_ repo: String) -> String?
    /// Whether the provider's CLI is on this Mac (a provider without it is not offered).
    var isInstalled: (AgentProvider) -> Bool
    /// The terminal apps that can run the script (bundle ids), for falling back when the chosen one is gone.
    var terminalApps: () -> [String]
    /// Listing and searching run off the main thread (false: right away, on this thread; renders and the self check).
    var background = true
    /// Pause after typing before searching.
    var searchDebounce: Double = 0.15

    static func live() -> AgentServices {
        AgentServices(threads: LiveAgentThreadSource(),
                      launcher: RoutingAgentLauncher(terminal: TerminalAgentLauncher(), desktop: DesktopAgentLauncher()),
                      pasteboard: SystemPasteboard(),
                      chooseFolder: AgentFolderPanel.choose,
                      isInstalled: { locateAICLI($0.aiProvider).path != nil },
                      terminalApps: { TerminalApps.available().map(\.id) })
    }

    /// Fixed threads, a recording launcher and pasteboard, no dialogs, every provider installed, synchronous.
    static func fake(threads: [AgentThread] = DemoData.agentThreads, launcher: AgentLauncher? = nil,
                     pasteboard: AgentPasteboard? = nil,
                     folder: String? = nil, installed: Set<AgentProvider> = Set(AgentProvider.allCases),
                     terminalApps: [String] = []) -> AgentServices {
        AgentServices(threads: FixedAgentThreadSource(threads: threads), launcher: launcher ?? RecordingAgentLauncher(),
                      pasteboard: pasteboard ?? RecordingPasteboard(),
                      chooseFolder: { _ in folder }, isInstalled: { installed.contains($0) },
                      terminalApps: { terminalApps }, background: false, searchDebounce: 0)
    }
}

extension AgentProvider {
    /// The AI provider that locates the same CLI.
    var aiProvider: Settings.AIProvider { self == .claude ? .claudeCLI : .codexCLI }
    /// "New Claude thread".
    var newThreadTitle: String { "New \(displayName) thread" }
}

/// The folder chooser shown when a new thread is picked for a repository with no folder yet.
@MainActor
enum AgentFolderPanel {
    static func choose(repo: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Use Folder"
        panel.message = "Choose the local folder of \(repo). New agent threads for it start there."
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

/// "~/g/notriage", "…/work/acme/web": a folder short enough for one picker row.
func shortFolder(_ path: String, home: String = NSHomeDirectory()) -> String {
    var p = path
    if !home.isEmpty, p == home || p.hasPrefix(home + "/") { p = "~" + p.dropFirst(home.count) }
    let parts = p.split(separator: "/", omittingEmptySubsequences: true)
    if parts.count > 3 { return "…/" + parts.suffix(2).joined(separator: "/") }
    return p
}

/// "now", "5m ago", "3h ago", "yesterday", "4d ago", "12 Nov".
func relativeAge(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let s = max(0, now.timeIntervalSince(date))
    if s < 60 { return "now" }
    if s < 3600 { return "\(Int(s / 60))m ago" }
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    if s < 86400 && days == 0 { return "\(Int(s / 3600))h ago" }
    if days <= 1 { return "yesterday" }
    if days < 7 { return "\(days)d ago" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = calendar
    f.timeZone = calendar.timeZone
    f.dateFormat = "d MMM"
    return f.string(from: date)
}

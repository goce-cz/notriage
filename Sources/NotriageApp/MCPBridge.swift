import Foundation
import Observation
import NotriageCore

/// The MCP server's inbox in the app: every call hops to the main actor and answers from the panel's live model (the
/// data of the last sync, the states in memory), acting through the same done and snooze paths as the panel. Nothing is
/// fetched from GitHub and no second store is opened.
struct PanelMCPInbox: MCPInbox {
    let model: PanelModel

    func list(tab: Tab?, includeSnoozed: Bool) async throws -> MCPInboxListing {
        try await MainActor.run { try model.agentList(tab: tab, includeSnoozed: includeSnoozed) }
    }

    func entry(key: String) async throws -> MCPInboxEntryDetail? {
        try await MainActor.run { try model.agentEntry(key) }
    }

    func markDone(keys: [String]) async throws -> MCPChange {
        try await MainActor.run { try model.agentMarkDone(keys) }
    }

    func snooze(keys: [String], until: MCPSnoozeTarget) async throws -> MCPChange {
        try await MainActor.run { try model.agentSnooze(keys, until: until) }
    }

    func undo() async throws -> MCPUndo {
        try await MainActor.run { try model.agentUndo() }
    }
}

/// Whether the MCP server is listening, as the Agents settings pane shows it.
enum MCPServerStatus: Equatable {
    case off
    /// `--demo`: the server is not started (agents would triage made-up data).
    case demo
    case starting(port: Int)
    case listening(port: Int)
    /// Another program holds the port.
    case portInUse(port: Int)
    /// Any other failure to listen (or a listener that died later).
    case failed(port: Int, detail: String)

    /// One muted line: "Listening on http://127.0.0.1:47613/mcp", "Port 47613 is in use by another program", "Off".
    var text: String {
        switch self {
        case .off: return "Off"
        case .demo: return "Not started in demo mode"
        case .starting(let p): return "Starting on port \(p)\u{2026}"
        case .listening(let p): return "Listening on http://127.0.0.1:\(p)\(MCPHTTPServer.endpointPath)"
        case .portInUse(let p): return "Port \(p) is in use by another program"
        case .failed(let p, let detail): return "Could not listen on port \(p): \(detail)"
        }
    }

    var isProblem: Bool {
        switch self {
        case .portInUse, .failed: return true
        default: return false
        }
    }

    /// The status after `start()` threw: "in use" for EADDRINUSE, else the error as text.
    static func failure(_ error: Error, port: Int) -> MCPServerStatus {
        let detail: String
        if case MCPHTTPServerError.bindFailed(_, let d) = error { detail = d } else { detail = String(describing: error) }
        let lower = detail.lowercased()
        if lower.contains("address already in use") || lower.contains("eaddrinuse") || lower.contains("rawvalue: 48)") {
            return .portInUse(port: port)
        }
        return .failed(port: port, detail: detail)
    }
}

/// Runs the MCP server for the app's lifetime: started at launch when switched on, restarted when the switch or the
/// port changes in settings, stopped at quit. A port that cannot be bound leaves the app running and sets `status`.
@MainActor
final class MCPServerController {
    private let inbox: any MCPInbox
    private let log: @Sendable (String) -> Void
    /// Where the status goes (the settings controller, which the Agents pane reads).
    private let report: (MCPServerStatus) -> Void
    private var server: MCPHTTPServer?
    /// The configuration asked for last (nil: off).
    private var wanted: Int?
    /// Bumped by every change, so a start that finishes after a newer change is undone.
    private var generation = 0
    /// Port edits are typed a digit at a time: a port change waits this long for more (switching on or off does not).
    var portDebounce: Duration = .milliseconds(700)
    private var pending: Task<Void, Never>?
    private(set) var status: MCPServerStatus = .off { didSet { if status != oldValue { report(status) } } }

    init(inbox: any MCPInbox, log: @escaping @Sendable (String) -> Void = { NSLog("Notriage: %@", $0) },
         report: @escaping (MCPServerStatus) -> Void) {
        self.inbox = inbox; self.log = log; self.report = report
    }

    /// The port the server listens on (after a start succeeded); port 0 in settings is never used by the app.
    var boundPort: UInt16? { server?.port }

    /// Applies `settings` now (launch) or after `portDebounce` when only the port changed.
    func apply(_ settings: Settings.MCP, debouncePort: Bool = false) {
        let next: Int? = settings.enabled ? settings.effectivePort : nil
        // Unchanged and running, starting or off: nothing to do. Unchanged after a failure: try again.
        if next == wanted, server != nil || next == nil || isStarting { return }
        let portOnly = debouncePort && wanted != nil && next != nil
        wanted = next
        generation += 1
        let gen = generation
        pending?.cancel()
        if portOnly {
            pending = Task { [weak self] in
                guard let self else { return }
                try? await Task.sleep(for: self.portDebounce)
                guard !Task.isCancelled, gen == self.generation else { return }
                await self.restart(gen)
            }
        } else {
            pending = Task { [weak self] in await self?.restart(gen) }
        }
    }

    private var isStarting: Bool { if case .starting = status { return true }; return false }

    /// Starts on `port` directly (the self check's loopback test uses 0, a free port) and waits for the outcome.
    func start(port: Int) async {
        wanted = port
        generation += 1
        await restart(generation)
    }

    /// Waits for a pending (re)start to finish.
    func settle() async { await pending?.value }

    private func restart(_ gen: Int) async {
        stopServer()
        guard let port = wanted else { status = .off; return }
        let s = MCPHTTPServer(port: UInt16(clamping: port), inbox: inbox, log: log)
        status = .starting(port: port)
        do {
            try await s.start()
        } catch {
            guard gen == generation else { return }
            log("MCP server: \(error)")
            status = MCPServerStatus.failure(error, port: port)
            return
        }
        guard gen == generation else { s.stop(); return }
        server = s
        let bound = Int(s.port ?? UInt16(clamping: port))
        s.onFailure = { [weak self] error in
            Task { @MainActor in
                guard let self, self.server === s else { return }
                self.stopServer()
                self.status = .failed(port: bound, detail: "\(error)")
            }
        }
        status = .listening(port: bound)
    }

    private func stopServer() {
        server?.stop()
        server = nil
    }

    /// At quit (and when switched off).
    func stop() {
        generation += 1
        pending?.cancel()
        pending = nil
        wanted = nil
        stopServer()
        status = .off
    }
}

/// The Agents pane's MCP lines, as pure text (the view and the self check use these).
enum MCPSettingsText {
    static func claudeCommand(port: Int) -> String {
        "claude mcp add --transport http --scope user notriage http://127.0.0.1:\(port)\(MCPHTTPServer.endpointPath)"
    }
    static func codexCommand(port: Int) -> String {
        "codex mcp add notriage --url http://127.0.0.1:\(port)\(MCPHTTPServer.endpointPath)"
    }
    /// The status line: "Off" while switched off, whatever the server last did.
    static func status(_ s: MCPServerStatus, settings: Settings.MCP) -> String {
        settings.enabled ? s.text : MCPServerStatus.off.text
    }
    /// The port field's text as a port, nil when it is not a whole number in `Settings.MCP.allowedPorts`.
    static func port(_ text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.allSatisfy(\.isNumber), let n = Int(t), Settings.MCP.isValid(n) else { return nil }
        return n
    }
    static let portHint = "Use a port from 1024 to 65535."
}

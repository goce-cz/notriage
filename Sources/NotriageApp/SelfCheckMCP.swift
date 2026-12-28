import Foundation
import NotriageCore

/// `--selfcheck`, MCP part: the bridge over the live model (list, entry, done, snooze, undo) against the panel's own
/// actions, the settings, the status lines, and one real loopback round trip over HTTP on a free port. Stores are in
/// memory or in a temp folder; port 47613 is never bound.
extension SelfCheck {
    static func mcpChecks() {
        mcpListing()
        mcpDoneLikePanel()
        mcpSnoozeLikePanel()
        mcpValidationAndUndo()
        mcpFocus()
        mcpSetAside()
        mcpPersistence()
        mcpBridgeAsync()
        mcpSettings()
        mcpStatusText()
        mcpLoopback()
    }

    /// Runs `body` on the main actor and spins the run loop until it finishes (at most `timeout` seconds).
    static func runAsync<T>(timeout: TimeInterval = 10, _ body: @escaping @MainActor () async throws -> T) -> Result<T, Error>? {
        var out: Result<T, Error>?
        Task { @MainActor in
            do { out = .success(try await body()) } catch { out = .failure(error) }
        }
        let end = Date().addingTimeInterval(timeout)
        while out == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return out
    }

    private static func loaded(_ settings: Settings = Settings()) -> PanelModel {
        let m = DemoData.makeModel(settings: settings)
        m.apply(DemoData.panelData)
        return m
    }

    private static func mcpListing() {
        let empty = DemoData.makeModel()
        if case .unavailable? = { () -> MCPInboxError? in
            do { _ = try empty.agentList(tab: nil, includeSnoozed: false); return nil } catch { return error as? MCPInboxError }
        }() {
            check(true, "mcp: no data yet is unavailable")
        } else {
            check(false, "mcp: no data yet is unavailable")
        }

        let m = loaded()
        guard let list = try? m.agentList(tab: nil, includeSnoozed: false) else { check(false, "mcp: list"); return }
        let panel = TriageTab.allCases.flatMap { m.entries($0).map(\.key) }
        check(list.entries.map(\.key) == panel, "mcp: list is the panel's entries in tab and display order")
        check(list.entries.allSatisfy { $0.snoozedUntil == nil } && list.viewer == DemoData.viewer && list.syncedAt == DemoData.now,
              "mcp: list has the viewer and the sync time")
        check(list.snoozeOptions.map(\.label) == snoozeOptions(m.settings.snooze, now: DemoData.now).map(\.label), "mcp: list has the snooze options of now")
        let team = try? m.agentList(tab: .team, includeSnoozed: false)
        check(team?.entries.map(\.key) == m.entries(.team).map(\.key), "mcp: list one tab")
        let toSnooze = panel[3]
        _ = try? m.agentSnooze([toSnooze], until: .option(0))
        let shown = TriageTab.allCases.flatMap { m.entries($0).map(\.key) }
        check(shown == panel.filter { $0 != toSnooze } && (try? m.agentList(tab: nil, includeSnoozed: false))?.entries.map(\.key) == shown,
              "mcp: a snoozed entry leaves the list")
        let withSnoozed = (try? m.agentList(tab: nil, includeSnoozed: true))?.entries ?? []
        let snoozed = withSnoozed.filter { $0.snoozedUntil != nil }
        check(snoozed.map(\.key) == [toSnooze] && snoozed.allSatisfy { m.states[$0.key]?.snoozedUntil == $0.snoozedUntil },
              "mcp: snoozed entries listed on request")
        check(withSnoozed.map(\.key) == panel, "mcp: in their place in the tab order")

        let key = panel[0]
        let detail = try? m.agentEntry(key)
        check(detail?.entry.key == key && detail?.status == .visible && detail?.timeline?.count == DemoData.panelData.timelines[key]?.count,
              "mcp: entry with status and timeline")
        if let s = snoozed.first {
            let d = try? m.agentEntry(s.key)
            if case .snoozed(let until)? = d?.status { check(until == s.snoozedUntil, "mcp: a snoozed entry's status") } else { check(false, "mcp: a snoozed entry's status") }
        }
        if case .some(.none) = try? m.agentEntry("nobody/nothing#1") { check(true, "mcp: an entry the rules do not list is nil") } else {
            check(false, "mcp: an entry the rules do not list is nil")
        }
    }

    private static func mcpDoneLikePanel() {
        let a = loaded(), b = loaded()
        a.panelDidOpen(); b.panelDidOpen()
        let key = a.entries(.team)[1].key
        a.selectTab(.team); a.select(key); a.handle(.delete)
        b.selectTab(.team); b.select(b.entries(.team)[0].key)
        let toastBefore = b.toast
        let change = try? b.agentMarkDone([key])
        check(change?.keys == [key], "mcp: done reports its keys")
        check(same(a.states, b.states), "mcp: done writes what the panel's done writes")
        check(TriageTab.allCases.allSatisfy { a.entries($0).map(\.key) == b.entries($0).map(\.key) }, "mcp: done hides as the panel's done does")
        check(b.toast == toastBefore && !b.canUndo, "mcp: no toast, nothing on the panel's undo stack")
        check(b.lastAgentChange?.action == .done && b.lastAgentChange?.count == 1, "mcp: the last agent change is remembered")
        check(b.lastAgentChange?.line(now: DemoData.now) == "Last change by an agent: 1 marked done, 13:10", "mcp: last change line")
    }

    private static func mcpSnoozeLikePanel() {
        let a = loaded(), b = loaded()
        a.panelDidOpen(); b.panelDidOpen()
        let key = a.entries(.mine).first { a.states[$0.key] == nil }?.key ?? a.entries(.mine)[0].key
        a.selectTab(.mine); a.select(key); a.handle(.right); a.handle(.right); a.handle(.enter)
        let option = b.options[1]
        let change = try? b.agentSnooze([key], until: .option(1))
        check(change?.until == option.until && change?.label == option.label, "mcp: snooze reports the option")
        check(same(a.states, b.states), "mcp: snooze writes what the panel's snooze writes (checks at the time included)")
        check(TriageTab.allCases.allSatisfy { a.entries($0).map(\.key) == b.entries($0).map(\.key) }, "mcp: snooze hides as the panel does")
        let c = loaded()
        _ = try? c.agentSnooze([key], until: .optionLabel(option.label.uppercased()))
        check(c.states[key]?.snoozedUntil == option.until, "mcp: snooze by label, any case")
        let later = DemoData.now.addingTimeInterval(3 * 3600)
        _ = try? c.agentSnooze([key], until: .until(later))
        check(c.states[key]?.snoozedUntil == later, "mcp: snooze until a time")
        check(c.lastAgentChange?.action == .snoozed && c.lastAgentChange?.line(now: DemoData.now).hasPrefix("Last change by an agent: 1 snoozed until") == true,
              "mcp: snooze line")
        let before = c.states
        do { _ = try c.agentSnooze([key], until: .until(DemoData.now.addingTimeInterval(-60))); check(false, "mcp: past time refused") } catch {
            check((error as? MCPInboxError) == .snoozeInPast(now: DemoData.now) && same(before, c.states), "mcp: past time refused, nothing changed")
        }
        do { _ = try c.agentSnooze([key], until: .option(99)); check(false, "mcp: unknown option refused") } catch {
            if case .unknownSnoozeOption? = error as? MCPInboxError { check(same(before, c.states), "mcp: unknown option refused") } else { check(false, "mcp: unknown option refused") }
        }
    }

    private static func mcpValidationAndUndo() {
        let m = loaded()
        let keys = m.entries(.team).prefix(3).map(\.key)
        let before = m.states
        do { _ = try m.agentMarkDone(keys + ["nobody/nothing#1"]); check(false, "mcp: unknown key refused") } catch {
            check((error as? MCPInboxError) == .notInInbox(["nobody/nothing#1"]), "mcp: unknown key refused by name")
            check(same(before, m.states) && m.lastAgentChange == nil, "mcp: an unknown key changes nothing (all or nothing)")
        }
        _ = try? m.agentMarkDone(keys)
        check(keys.allSatisfy { m.states[$0]?.doneAt == DemoData.now } && !m.entries(.team).contains { keys.contains($0.key) }, "mcp: bulk done")
        let doneAgain = try? m.agentMarkDone([keys[0]])
        check(doneAgain != nil, "mcp: a done entry is still a valid key")
        let undo1 = try? m.agentUndo()
        check(undo1?.action == "mark_done" && undo1?.restored == [keys[0]], "mcp: undo reverts the latest step")
        _ = try? m.agentSnooze([keys[1]], until: .option(0))
        let undo2 = try? m.agentUndo()
        let undo3 = try? m.agentUndo()
        check(undo2?.action == "snooze" && undo3?.action == "mark_done" && Set(undo3?.restored ?? []) == Set(keys), "mcp: undo in order")
        check(same(before, m.states), "mcp: undo restores the states from before")
        let fresh = loaded()
        check(TriageTab.allCases.allSatisfy { m.entries($0).map(\.key) == fresh.entries($0).map(\.key) }, "mcp: undone entries are back in the panel")
        check((try? m.agentUndo())?.action == nil, "mcp: nothing left to undo")
        check(m.lastAgentChange?.action == .undone && m.lastAgentChange?.count == 3, "mcp: an undo is the last change")

        // The panel's Cmd+Z does not touch the agent's steps.
        let p = loaded()
        p.panelDidOpen()
        let k = p.entries(.direct)[0].key
        _ = try? p.agentMarkDone([k])
        p.handle(.undo)
        check(p.states[k]?.doneAt == DemoData.now, "mcp: the panel's undo does not undo the agent's step")

        // Skipping: the agent snoozes two entries; they wake, the user marks one done in the panel; the agent's undo
        // restores the other and leaves that one as the user left it.
        var t = DemoData.now
        let store = InMemoryStore()
        for st in DemoData.states { try? store.put(st) }
        let q = PanelModel(source: DemoDataSource(), store: store, hide: demoHide, clock: { t })
        q.apply(DemoData.panelData)
        q.panelDidOpen()
        let a = q.entries(.team)[0].key, b = q.entries(.team)[1].key
        _ = try? q.agentSnooze([a, b], until: .until(t.addingTimeInterval(3600)))
        check(!q.entries(.team).contains { $0.key == a || $0.key == b }, "mcp: both snoozed")
        t = t.addingTimeInterval(2 * 3600)
        q.apply(DemoData.panelData)   // the next sync: both awake
        q.selectTab(.team); q.select(a); q.handle(.delete)
        let u = try? q.agentUndo()
        check(u?.action == "snooze" && u?.restored == [b] && u?.skipped == [a], "mcp: undo skips an entry changed since")
        check(q.states[a]?.doneAt == t && q.states[b]?.snoozedUntil == nil, "mcp: the skipped entry keeps the user's change")
    }

    private static func mcpFocus() {
        let m = loaded()
        m.panelDidOpen()
        m.selectTab(.team)
        let focused = m.entries(.team)[1].key
        m.select(focused)
        m.handle(.right)   // mid-snooze on the focused card
        _ = try? m.agentMarkDone([focused])
        check(m.ui.selected != focused && m.ui.selected.map { k in m.entries(.team).contains { $0.key == k } } == true && m.ui.slide == 0,
              "mcp: the focused entry gone, the selection moves to an entry still shown, card at rest")
        // A drag on a card the agent removes ends.
        let dragged = m.entries(.team)[0].key
        m.dragBegan(dragged)
        m.dragChanged(dragged, translation: 40)
        _ = try? m.agentMarkDone([dragged])
        check(m.drag == nil && m.ui.slide == 0, "mcp: a drag on a removed card ends")
        // Everything gone in the tab: nothing selected there.
        _ = try? m.agentMarkDone(m.entries(.team).map(\.key))
        check(m.entries(.team).isEmpty && m.ui.selected == nil, "mcp: an emptied tab has no selection")
    }

    private static func mcpSetAside() {
        let m = DemoData.makeModel(settings: DemoData.aiSettings)
        m.apply(DemoData.panelData)
        m.generateInsightsNow()
        guard let aside = m.allSetAside.first?.key else { check(false, "mcp: demo has set-aside entries"); return }
        let list = (try? m.agentList(tab: nil, includeSnoozed: false))?.entries.map(\.key) ?? []
        check(m.allSetAside.count == 5 && m.allSetAside.allSatisfy { list.contains($0.key) }, "mcp: set-aside entries of every tab are listed")
        let visible = Set(TriageTab.allCases.flatMap { m.entries($0).map(\.key) })
        check(list.filter { visible.contains($0) } == TriageTab.allCases.flatMap { m.entries($0).map(\.key) }, "mcp: the tab entries keep the panel's order")
        _ = try? m.agentMarkDone([aside])
        check(m.states[aside]?.doneAt == DemoData.now && !m.allSetAside.contains { $0.key == aside }, "mcp: a set-aside entry can be marked done")
    }

    /// Writes go to the model's store (one connection: the model's own), as the panel's do.
    private static func mcpPersistence() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("notriage-mcp-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        guard let store = try? SQLiteStore(path: dir.appendingPathComponent("state.sqlite").path) else { check(false, "mcp: temp store"); return }
        for s in DemoData.states { try? store.put(s) }
        let m = PanelModel(source: DemoDataSource(), store: store, hide: liveHide, clock: { DemoData.now })
        m.apply(DemoData.panelData)
        let key = m.entries(.team)[0].key, other = m.entries(.team)[1].key
        _ = try? m.agentMarkDone([key])
        _ = try? m.agentSnooze([other], until: .option(0))
        let back = (try? store.get(key)) ?? nil, back2 = (try? store.get(other)) ?? nil
        check(back?.doneAt.map { abs($0.timeIntervalSince(DemoData.now)) < 0.001 } == true, "mcp: done saved in the store")
        check(back2?.snoozedUntil != nil && back2?.snoozedAt.map { abs($0.timeIntervalSince(DemoData.now)) < 0.001 } == true, "mcp: snooze saved in the store")
        _ = try? m.agentUndo()
        check(((try? store.get(other)) ?? nil)?.snoozedUntil == nil, "mcp: undo saved in the store")
    }

    /// The `MCPInbox` adapter hops to the main actor and gives the same answers.
    private static func mcpBridgeAsync() {
        let m = loaded()
        let inbox = PanelMCPInbox(model: m)
        let list = runAsync { try await inbox.list(tab: nil, includeSnoozed: false) }
        check((try? list?.get())?.entries.map(\.key) == TriageTab.allCases.flatMap { m.entries($0).map(\.key) }, "mcp bridge: list")
        let key = m.entries(.direct)[0].key
        let done = runAsync { try await inbox.markDone(keys: [key]) }
        check((try? done?.get())?.keys == [key] && m.states[key]?.doneAt == DemoData.now, "mcp bridge: done changes the model")
        let bad = runAsync { try await inbox.markDone(keys: ["x/y#1"]) }
        if case .failure(let e)? = bad { check((e as? MCPInboxError) == .notInInbox(["x/y#1"]), "mcp bridge: errors come through") } else { check(false, "mcp bridge: errors come through") }
        let undo = runAsync { try await inbox.undo() }
        check((try? undo?.get())?.restored == [key], "mcp bridge: undo")
    }

    private static func mcpSettings() {
        check(Settings().mcp.enabled && Settings().mcp.port == 47613 && Settings.MCP.defaultPort == Int(MCPHTTPServer.defaultPort), "mcp settings: defaults")
        let old = Data(#"{"agents":{"addressEnabled":false}}"#.utf8)
        let decoded = try? SettingsStore.decode(old)
        check(decoded?.mcp == Settings.MCP() && decoded?.agents.addressEnabled == false, "mcp settings: an older file without them loads defaults")
        var s = Settings()
        s.mcp = Settings.MCP(enabled: false, port: 50123)
        let round = (try? SettingsStore.encode(s)).flatMap { try? SettingsStore.decode($0) }
        check(round == s, "mcp settings: round trip")
        let partial = try? SettingsStore.decode(Data(#"{"mcp":{"port":40000}}"#.utf8))
        check(partial?.mcp.enabled == true && partial?.mcp.port == 40000, "mcp settings: a missing key takes its default")
        check(Settings.MCP(enabled: true, port: 80).effectivePort == 47613 && Settings.MCP(enabled: true, port: 70000).effectivePort == 47613
              && Settings.MCP(enabled: true, port: 1024).effectivePort == 1024, "mcp settings: an out-of-range port listens on the default")
        check(MCPSettingsText.port("47613") == 47613 && MCPSettingsText.port(" 1024 ") == 1024 && MCPSettingsText.port("65535") == 65535,
              "mcp settings: port field accepts 1024-65535")
        check(MCPSettingsText.port("1023") == nil && MCPSettingsText.port("65536") == nil && MCPSettingsText.port("") == nil
              && MCPSettingsText.port("4761a") == nil && MCPSettingsText.port("-5000") == nil, "mcp settings: port field refuses the rest")
        check(MCPSettingsText.claudeCommand(port: 50000) == "claude mcp add --transport http --scope user notriage http://127.0.0.1:50000/mcp"
              && MCPSettingsText.codexCommand(port: 50000) == "codex mcp add notriage --url http://127.0.0.1:50000/mcp", "mcp settings: commands from the port")

        // Settings changes reach an app without starting anything in demo mode.
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("notriage-mcp-app-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let app = AppDelegate(demo: true, settingsURL: dir.appendingPathComponent("s.json"))
        check(app.settings.mcpStatus == .demo, "mcp: demo mode does not start the server")
        app.settings.update { $0.mcp.port = 50001 }
        check(app.settings.mcpStatus == .demo, "mcp: demo mode stays off when settings change")
        app.model.apply(DemoData.panelData)
        _ = try? app.model.agentMarkDone([app.model.entries(.direct)[0].key])
        check(app.settings.mcpLastChange()?.count == 1, "mcp: the settings pane reads the model's last agent change")

        // Copy goes to the pasteboard the controller is given (a recording one here).
        let c = SettingsController(inMemory: Settings())
        let pb = RecordingPasteboard()
        c.pasteboard = pb
        c.pasteboard.setString(MCPSettingsText.codexCommand(port: 47613))
        check(pb.last == "codex mcp add notriage --url http://127.0.0.1:47613/mcp", "mcp settings: copy")
    }

    private static func mcpStatusText() {
        let on = Settings.MCP(), off = Settings.MCP(enabled: false, port: 47613)
        check(MCPSettingsText.status(.listening(port: 47613), settings: on) == "Listening on http://127.0.0.1:47613/mcp", "mcp status: listening")
        check(MCPSettingsText.status(.portInUse(port: 47613), settings: on) == "Port 47613 is in use by another program", "mcp status: port in use")
        check(MCPSettingsText.status(.off, settings: on) == "Off" && MCPSettingsText.status(.listening(port: 47613), settings: off) == "Off", "mcp status: off")
        let inUse = MCPServerStatus.failure(MCPHTTPServerError.bindFailed(port: 5, detail: "POSIXErrorCode(rawValue: 48): Address already in use"), port: 5)
        check(inUse == .portInUse(port: 5), "mcp status: EADDRINUSE is in use")
        let other = MCPServerStatus.failure(MCPHTTPServerError.bindFailed(port: 5, detail: "denied"), port: 5)
        check(other == .failed(port: 5, detail: "denied") && other.isProblem && other.text == "Could not listen on port 5: denied", "mcp status: other failure")
    }

    /// One real round trip: the server on a free loopback port over the bridge and a fixture model, spoken to with
    /// URLSession (initialize, tools/list, list_inbox, mark_done), then stopped. A second server on the same port fails
    /// as "in use" and the app keeps going.
    private static func mcpLoopback() {
        let m = loaded()
        var statuses: [MCPServerStatus] = []
        let controller = MCPServerController(inbox: PanelMCPInbox(model: m), log: { _ in }) { statuses.append($0) }
        _ = runAsync { await controller.start(port: 0) }
        guard let port = controller.boundPort, port != 0, port != MCPHTTPServer.defaultPort else {
            check(false, "mcp loopback: server started on a free port (\(controller.status.text))"); return
        }
        check(controller.status == .listening(port: Int(port)) && statuses.last == controller.status, "mcp loopback: listening reported")
        let url = URL(string: "http://127.0.0.1:\(port)/mcp")!
        let session = URLSession(configuration: .ephemeral)
        var nextID = 0
        func call(_ method: String, _ params: [String: Any], version: String? = nil) -> [String: Any]? {
            nextID += 1
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            if let version { req.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": nextID, "method": method, "params": params])
            let r = runAsync { () async throws -> Data in try await session.data(for: req).0 }
            guard case .success(let data)? = r else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        let initialize = call("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:] as [String: Any],
                                             "clientInfo": ["name": "selfcheck", "version": "1"]])
        let initResult = initialize?["result"] as? [String: Any]
        check(initResult?["protocolVersion"] as? String == "2025-11-25", "mcp loopback: initialize")
        let tools = ((call("tools/list", [:], version: "2025-11-25")?["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        check(tools == MCPTools.names, "mcp loopback: tools/list \(tools ?? [])")
        let listed = (call("tools/call", ["name": "list_inbox", "arguments": [:] as [String: Any]], version: "2025-11-25")?["result"] as? [String: Any])?["structuredContent"] as? [String: Any]
        let keys = (listed?["tabs"] as? [[String: Any]])?.flatMap { ($0["entries"] as? [[String: Any]] ?? []).compactMap { $0["key"] as? String } }
        check(keys == TriageTab.allCases.flatMap { m.entries($0).map(\.key) }, "mcp loopback: list_inbox is the panel's list")
        let key = m.entries(.direct)[0].key
        let done = call("tools/call", ["name": "mark_done", "arguments": ["keys": [key]]], version: "2025-11-25")?["result"] as? [String: Any]
        check(done?["isError"] as? Bool == false && m.states[key]?.doneAt == DemoData.now && !m.entries(.direct).contains { $0.key == key },
              "mcp loopback: mark_done changed the model")
        check(m.lastAgentChange?.action == .done, "mcp loopback: the change is remembered for the settings line")

        // The same port again: "in use", no crash, the first server keeps answering.
        let second = MCPServerController(inbox: PanelMCPInbox(model: m), log: { _ in }) { _ in }
        _ = runAsync { await second.start(port: Int(port)) }
        check(second.status == .portInUse(port: Int(port)) && second.boundPort == nil, "mcp loopback: a taken port is reported as in use (\(second.status.text))")
        let again = call("tools/list", [:], version: "2025-11-25")
        check(again?["result"] != nil, "mcp loopback: the first server still answers")

        controller.stop()
        check(controller.status == .off && controller.boundPort == nil, "mcp loopback: stopped")
        let after = runAsync(timeout: 3) { () async throws -> Data in
            var req = URLRequest(url: url, timeoutInterval: 2)
            req.httpMethod = "POST"
            req.httpBody = Data("{}".utf8)
            return try await session.data(for: req).0
        }
        if case .success? = after { check(false, "mcp loopback: nothing answers after stop") } else { check(true, "mcp loopback: nothing answers after stop") }
        session.invalidateAndCancel()
    }
}

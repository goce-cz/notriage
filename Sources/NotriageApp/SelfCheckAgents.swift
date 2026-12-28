import Foundation
import NotriageCore

/// "Address": the slide step, the thread picker, the hand-off and the "Sent to agent" mark, with fake threads and a
/// recording launcher. Nothing lists real threads, opens a terminal, runs a CLI or shows a dialog.
extension SelfCheck {
    static func agentChecks() {
        addressReducer()
        addressAxis()
        addressModel()
        addressNewThread()
        addressSetAside()
        addressAvailability()
        addressPickerKeys()
        addressLauncher()
        addressSettings()
        addressFormatting()
        copyReducer()
        copyModel()
        copySetAside()
        desktopRouting()
        desktopLauncher()
        resumeSettings()
    }

    private static func addressReducer() {
        let ctx = NavContext(entries: [.direct: ["a", "b"], .team: [], .mine: [], .assigned: [], .mention: []], optionCount: 3,
                             collapsible: [], startHere: [], setAside: [.direct: ["x", "y"]], addressAvailable: true)
        var s = KeyReducer.normalized(UIState(), ctx)
        var e: Effect?
        check(ctx.leftActions == [.address, .done], "address: the axis is address, then done")
        (s, e) = KeyReducer.reduce(s, .left, ctx); check(s.leftStep(ctx) == .address && s.slide == -1 && e == nil, "address: left once is address pending")
        (s, e) = KeyReducer.reduce(s, .left, ctx); check(s.isDonePending(ctx) && s.slide == -2 && e == nil, "address: left twice is done pending")
        (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.slide == -2 && s.isDonePending(ctx), "address: left stops at done")
        (s, _) = KeyReducer.reduce(s, .right, ctx); check(s.leftStep(ctx) == .address, "address: right from done is address pending")
        (s, _) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 0, "address: right from address is rest")
        (s, _) = KeyReducer.reduce(s, .left, ctx)
        (s, e) = KeyReducer.reduce(s, .escape, ctx); check(s.slide == 0 && e == nil, "address: esc cancels")
        (s, _) = KeyReducer.reduce(s, .left, ctx)
        (s, e) = KeyReducer.reduce(s, .enter, ctx)
        check(e == .address(["a"]) && s.selected == "a" && s.slide == 0, "address: enter hands the entry off, it stays selected")
        (s, _) = KeyReducer.reduce(s, .left, ctx)
        (s, e) = KeyReducer.reduce(s, .delete, ctx); check(e == .done("a"), "address: backspace still marks done")
        (s, _) = KeyReducer.reduce(s, .left, ctx); (s, _) = KeyReducer.reduce(s, .left, ctx)
        (s, e) = KeyReducer.reduce(s, .enter, ctx); check(e == .done("b"), "address: enter at the far end marks done")
        // release (drag) at the address step, past it, and clamping when address is not there
        var r = KeyReducer.normalized(UIState(), ctx)
        (r, e) = KeyReducer.release(r, at: -1, ctx); check(e == .address(["a"]) && r.slide == 0, "address: drag released at address")
        (r, e) = KeyReducer.release(KeyReducer.normalized(UIState(), ctx), at: -9, ctx); check(e == .done("a"), "address: a release far past address is done")
        let off = NavContext(entries: ctx.entries, optionCount: 3, collapsible: [], startHere: [], setAside: [.direct: ["x", "y"]])
        check(off.leftActions == [.done], "address off: the axis is done alone")
        var d = KeyReducer.normalized(UIState(), off)
        (d, _) = KeyReducer.reduce(d, .left, off); (d, _) = KeyReducer.reduce(d, .left, off)
        check(d.slide == -1 && d.isDonePending(off), "address off: left twice stays at done, as before")
        (d, e) = KeyReducer.release(KeyReducer.normalized(UIState(), off), at: -2, off)
        check(e == .done("a"), "address off: a release past done is done")
        // set-aside row and cards
        var h = KeyReducer.normalized(UIState(), ctx); h.focus = .setAsideHeader
        (h, _) = KeyReducer.reduce(h, .left, ctx)
        check(h.leftStep(ctx) == .address && h.focus == .setAsideHeader, "address: the set-aside row slides to address")
        (h, e) = KeyReducer.reduce(h, .enter, ctx)
        check(e == .address(["x", "y"]) && h.focus == .setAsideHeader && h.slide == 0, "address: the set-aside row hands off every set-aside entry at once")
        var hd = h
        (hd, _) = KeyReducer.reduce(hd, .left, ctx); (hd, _) = KeyReducer.reduce(hd, .left, ctx)
        (hd, e) = KeyReducer.reduce(hd, .enter, ctx); check(e == .doneSetAside(["x", "y"]), "address: the set-aside row at the far end: all done")
        var c = KeyReducer.normalized(UIState(), ctx); c.setAsideOpen = true; c.focus = .setAside("y")
        (c, _) = KeyReducer.reduce(c, .left, ctx)
        (c, e) = KeyReducer.reduce(c, .enter, ctx)
        check(e == .address(["y"]) && c.focus == .setAside("y"), "address: a set-aside card hands off itself and keeps the focus")
    }

    private static func addressAxis() {
        let a = SlideAxis.offset(forSlide: -1), d = SlideAxis.offset(forSlide: -2)
        check(d < a && d == -2 * SlideAxis.step - SlideAxis.lead, "address axis: done one step beyond address")
        check(SlideAxis.slide(forOffset: d, optionCount: 3, leftSteps: 2) == -2, "address axis: at done's offset, done")
        check(SlideAxis.slide(forOffset: d + 1, optionCount: 3, leftSteps: 2) == -1, "address axis: just short of it, address")
        check(SlideAxis.slide(forOffset: d - 200, optionCount: 3, leftSteps: 2) == -2, "address axis: far past done, still done")
        check(SlideAxis.slide(forOffset: d - 200, optionCount: 3, leftSteps: 1) == -1, "address axis: without address, done at most")
        check(SlideAxis.visualOffset(forOffset: d, optionCount: 3, leftSteps: 2) == d, "address axis: 1:1 down to done")
        check(SlideAxis.visualOffset(forOffset: d, optionCount: 3, leftSteps: 1) > d, "address axis: resistance past done without address")
    }

    /// A demo model with AI off (no set-aside), fake threads, a recording launcher and pasteboard. Threads resume in the
    /// terminal unless `resume` says otherwise (the demo's newest Claude thread was created in the Claude app).
    private static func agentModel(_ settings: Settings = DemoData.aiSettings, folder: String? = nil,
                                   installed: Set<AgentProvider> = Set(AgentProvider.allCases),
                                   failure: Error? = nil, resume: Settings.Agents.ResumePlace = .terminal,
                                   pasteboard: RecordingPasteboard? = nil) -> (PanelModel, RecordingAgentLauncher, () -> Int) {
        var s = settings
        s.ai.provider = .off
        s.agents.resumeIn = resume
        let m = DemoData.makeModel(settings: s)
        let launcher = RecordingAgentLauncher(failure: failure)
        m.agents = .fake(launcher: launcher, pasteboard: pasteboard, folder: folder, installed: installed, terminalApps: ["com.googlecode.iterm2"])
        var closed = 0
        m.onClose = { closed += 1 }
        m.apply(DemoData.panelData)
        m.panelDidOpen()
        return (m, launcher, { closed })
    }

    private static func addressModel() {
        let (m, launcher, closed) = agentModel()
        let first = "acme/web#1482"
        check(m.addressAvailable && m.leftActions == [.address, .copy, .done] && m.navContext.addressAvailable, "model: address available with providers")
        m.handle(.left)
        check(m.pendingLeftStep == .address && m.cardOffset(first) == SlideAxis.offset(forSlide: -1), "model: card one step left")
        m.handle(.enter)
        guard let p = m.picker else { check(false, "model: enter opens the picker"); return }
        check(m.ui.slide == 0 && m.ui.selected == first && p.keys == [first], "model: picker for the entry, card at rest")
        check(p.subject == "Migrate checkout form to server actions", "picker: subject is the entry title")
        let rows = p.rows
        check(rows.first == .new(.claude) && rows.dropFirst().first == .new(.codex), "picker: new-thread rows first, one per provider")
        check(rows.count > 2 && rows[2] == .header("acme/web"), "picker: the repository's threads under a header")
        let threads = rows.compactMap { r -> AgentThread? in if case .thread(let t) = r { return t }; return nil }
        let inRepo = threads.prefix { p.isInMatchFolder($0) }
        check(inRepo.count == 3 && threads.dropFirst(inRepo.count).allSatisfy { !p.isInMatchFolder($0) },
              "picker: threads in the mapped folder (and below it) first")
        check(inRepo.map(\.updatedAt) == inRepo.map(\.updatedAt).sorted(by: >), "picker: newest first within the group")
        check(rows.contains(.header("Other threads")), "picker: the rest under its own header")
        check(p.selectedRow == .new(.claude), "picker: the first row is selected")
        m.handle(.down); m.handle(.down)
        check(p.selectedRow == .thread(inRepo[0]), "picker: down skips headers")
        m.handle(.up); m.handle(.up); m.handle(.up)
        check(p.selection == 0, "picker: up stops at the top")
        // typing filters; the New rows move below the matches, so Enter takes the best match
        p.setQuery("postgres")
        check(p.rows == [.thread(DemoData.agentThreads[3]), .new(.claude), .new(.codex)] && p.selection == 0, "picker: search filters threads")
        check(p.selectedRow == .thread(DemoData.agentThreads[3]), "picker: the best match is selected while searching")
        p.setQuery("checkout server")
        check(p.rows.filter { if case .thread = $0 { return true }; return false }.count == 1, "picker: every word must match")
        p.setQuery("zzzz")
        check(p.showsNoMatches && p.rows.count == 2, "picker: no matches keeps the New rows")
        p.setQuery("")
        check(p.rows == rows, "picker: clearing the search shows everything again")
        // Esc closes the picker only
        m.handle(.escape)
        check(m.picker == nil && m.ui.slide == 0 && closed() == 0 && launcher.launched.isEmpty, "picker: esc closes it, the panel stays")
        m.handle(.escape)
        check(closed() == 1, "picker: a second esc closes the panel as usual")
        // pick an existing thread with Enter
        m.panelDidOpen()
        m.select(first)
        m.handle(.left); m.handle(.enter)
        m.handle(.down); m.handle(.down)
        m.handle(.enter)
        let req = launcher.launched.first
        check(launcher.launched.count == 1 && req?.target == .existing(inRepo[0]), "hand-off: the picked thread is the target")
        check(req?.prompt == Settings.Agents.defaultPrompt, "hand-off: the prompt from settings")
        check(req?.entries.map(\.entry.key) == [first] && req?.entries.first?.timeline == DemoData.panelData.timelines[first],
              "hand-off: the entry with its full timeline")
        check(req?.terminalApp == nil, "hand-off: no terminal chosen, system default")
        check(m.picker == nil && closed() == 2, "hand-off: picker and panel close")
        check(m.agentMark(first) == .claude && m.states[first]?.sentToAgentAt == DemoData.now, "hand-off: the entry is marked sent")
        check(m.entries(.direct).contains { $0.key == first }, "hand-off: the entry stays in the inbox")
        // the mark clears on done, comes back with undo
        m.panelDidOpen()
        m.select(first)
        m.handle(.delete)
        check(m.agentMark(first) == nil && m.states[first]?.doneAt == DemoData.now, "mark: done clears it")
        m.handle(.undo)
        check(m.agentMark(first) == .claude, "mark: undo of the done brings it back")
        // a click on a row picks it; a stored terminal app that is still there is passed on
        m.editSettings { $0.agents.terminalApp = "com.googlecode.iterm2" }
        m.openPicker([first])
        if let p2 = m.picker, let row = p2.rows.first(where: { if case .thread(let t) = $0 { return t.provider == .codex }; return false }) {
            p2.pick(row)
            check(launcher.launched.last?.target == .existing(DemoData.agentThreads[4]), "hand-off: a click picks the row")
            check(m.agentMark(first) == .codex, "mark: follows the last hand-off")
            check(launcher.launched.last?.terminalApp == "com.googlecode.iterm2", "hand-off: the chosen terminal app")
        } else {
            check(false, "picker: a Codex thread to click")
        }
        m.editSettings { $0.agents.terminalApp = "org.example.gone" }
        m.openPicker([first]); m.handle(.enter)
        check(launcher.launched.last?.terminalApp == nil, "hand-off: a terminal app no longer there falls back to the system default")
        // a launch that fails: a toast, no mark change, the panel stays
        let (f, _, fclosed) = agentModel(failure: AgentLaunchError(description: "no terminal"))
        f.openPicker([first]); f.handle(.down); f.handle(.down); f.handle(.enter)
        check(f.picker == nil && fclosed() == 0 && f.agentMark(first) == nil && f.toast?.text.hasPrefix("Could not start") == true,
              "hand-off failed: a toast, nothing marked")
        // a short drag left reaches address and opens the picker
        let (g, _, _) = agentModel()
        g.dragBegan(first); g.dragChanged(first, translation: -40)
        check(g.ui.slide == -1 && g.pendingLeftStep == .address, "drag: one step left is address pending")
        g.dragEnded(first, translation: -40)
        check(g.picker?.keys == [first], "drag: release at address opens the picker")
        g.closePicker()
        g.dragBegan(first); g.dragChanged(first, translation: -60)
        check(g.ui.slide == -2 && g.pendingLeftStep == .copy, "drag: between copy and done is copy pending")
        g.dragChanged(first, translation: -300)
        check(g.pendingLeftStep == .done, "drag: on past copy is done pending")
        g.dragEnded(first, translation: -300)
        check(g.picker == nil && g.states[first]?.doneAt == DemoData.now, "drag: a long drag left marks done")
    }

    private static func addressNewThread() {
        // mapped repository: the new thread starts in its folder
        let (m, launcher, closed) = agentModel()
        m.openPicker(["acme/web#1482"]); m.handle(.enter)
        check(launcher.launched.last?.target == .new(provider: .claude, cwd: DemoData.agentHome + "/code/acme/web") && closed() == 1,
              "new thread: in the mapped folder")
        // unmapped, the question cancelled: nothing happens, the picker stays
        m.panelDidOpen()
        m.openPicker(["acme/api#902"]); m.handle(.down); m.handle(.enter)
        check(launcher.launched.count == 1 && m.picker != nil && closed() == 1, "new thread: a cancelled folder question keeps the picker")
        check(m.picker?.rows.contains(.header("acme/api")) == false, "picker: no repository header without a mapping")
        // unmapped, a folder chosen: used and saved as the mapping
        let (n, nl, _) = agentModel(folder: "/tmp/acme-api")
        n.openPicker(["acme/api#902"]); n.handle(.down); n.handle(.enter)
        check(nl.launched.last?.target == .new(provider: .codex, cwd: "/tmp/acme-api"), "new thread: the chosen folder")
        check(n.settings.agents.folder(for: "acme/api") == "/tmp/acme-api", "new thread: the chosen folder is saved for the repository")
        check(n.agentMark("acme/api#902") == .codex, "new thread: marked with its provider")
    }

    private static func addressSetAside() {
        // AI on with set-aside entries
        let m = DemoData.makeModel(settings: DemoData.aiSettings)
        let launcher = RecordingAgentLauncher()
        m.agents = .fake(launcher: launcher)
        m.startGeneration = { _, _ in }
        m.insightsDebounce = 0
        m.apply(DemoData.panelData)
        m.generateInsightsNow()
        m.panelDidOpen()
        m.selectTab(.mention)   // the demo tab with several set-aside entries
        let keys = m.setAside.map(\.key)
        guard keys.count > 1 else { check(false, "set-aside: demo has set-aside entries"); return }
        m.ui.focus = .setAsideHeader
        m.handle(.left)
        check(m.pendingLeftStep == .address && m.cardOffset(UIState.setAsideHeaderKey) == SlideAxis.offset(forSlide: -1), "set-aside row: address pending")
        m.handle(.enter)
        check(m.picker?.keys == keys && m.picker?.subject == PanelModel.updates(keys.count), "set-aside row: one picker for every set-aside entry of the tab")
        m.handle(.down); m.handle(.down); m.handle(.down)
        m.handle(.enter)
        check(launcher.launched.count == 1 && launcher.launched[0].entries.map(\.entry.key) == keys, "set-aside row: one hand-off with all entries")
        check(keys.allSatisfy { m.agentMark($0) != nil } && m.setAside.count == keys.count, "set-aside row: every entry marked, still set aside")
    }

    private static func addressAvailability() {
        var off = DemoData.aiSettings
        off.agents.addressEnabled = false
        let (a, _, _) = agentModel(off)
        a.handle(.left); a.handle(.left)
        check(!a.addressAvailable && a.ui.slide == -1, "disabled: no address step, done as before")
        a.handle(.enter)
        check(a.picker == nil && a.states["acme/web#1482"]?.doneAt == DemoData.now, "disabled: enter marks done")
        a.openPicker(["acme/api#902"])
        check(a.picker == nil, "disabled: the picker does not open")
        let (b, _, _) = agentModel(installed: [])
        check(!b.addressAvailable, "no provider installed: no address step")
        var codexOnly = DemoData.aiSettings
        codexOnly.agents.claudeEnabled = false
        let (c, _, _) = agentModel(codexOnly)
        c.openPicker(["acme/web#1482"])
        check(c.agentProviders == [.codex] && c.picker?.rows.first == .new(.codex) && c.picker?.rows.contains(.new(.claude)) == false,
              "providers: only the enabled one")
        let (d, _, _) = agentModel(installed: [.claude])
        check(d.agentProviders == [.claude], "providers: one not installed is not offered")
        // switching Address off while it is pending puts the card back
        let (e, _, _) = agentModel()
        e.handle(.left)
        e.editSettings { $0.agents.addressEnabled = false }
        check(e.ui.slide == 0 && !e.addressAvailable, "settings: Address off while pending, back to rest")
        e.editSettings { $0.agents.addressEnabled = true }
        check(e.addressAvailable, "settings: Address on again applies at once")
    }

    private static func addressPickerKeys() {
        func k(_ code: UInt16, ctrl: Bool = false, cmd: Bool = false) -> KeyAction? {
            PickerKeys.from(keyCode: code, command: cmd, control: ctrl, option: false)
        }
        check(k(125) == .down && k(126) == .up && k(36) == .enter && k(76) == .enter && k(53) == .escape, "picker keys: arrows, enter, esc")
        check(k(38) == nil && k(40) == nil && k(4) == nil && k(49) == nil && k(51) == nil, "picker keys: letters, space, backspace are typed")
        check(k(45, ctrl: true) == .down && k(35, ctrl: true) == .up && k(125, cmd: true) == nil, "picker keys: control-n/p, not cmd")
    }

    private static func addressLauncher() {
        // Info.plist document types: Terminal opens shell scripts by type, iTerm by extension, others not.
        let terminal: [String: Any] = ["CFBundleDocumentTypes": [["LSItemContentTypes": ["com.apple.terminal.shell-script"]]]]
        let iterm: [String: Any] = ["CFBundleDocumentTypes": [["CFBundleTypeExtensions": ["command", "sh"]]]]
        let other: [String: Any] = ["CFBundleDocumentTypes": [["LSItemContentTypes": ["public.folder"]]]]
        check(TerminalApps.runsCommandFiles(infoPlist: terminal) && TerminalApps.runsCommandFiles(infoPlist: iterm), "terminal apps: script handlers")
        check(!TerminalApps.runsCommandFiles(infoPlist: other) && !TerminalApps.runsCommandFiles(infoPlist: [:]), "terminal apps: others are left out")
        let found = TerminalApps.available { id in
            ["com.apple.Terminal": terminal, "com.googlecode.iterm2": iterm, "org.alacritty": other][id]
        }
        check(found.map(\.id) == ["com.apple.Terminal", "com.googlecode.iterm2"], "terminal apps: installed and able, in list order")
        check(TerminalApps.effective("com.googlecode.iterm2", available: ["com.googlecode.iterm2"]) == "com.googlecode.iterm2"
              && TerminalApps.effective("org.gone", available: ["com.googlecode.iterm2"]) == nil
              && TerminalApps.effective(nil, available: []) == nil, "terminal apps: a stored app that is gone falls back")

        // The real launcher with its outside parts replaced: files written privately, the script opened with the app.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notriage-selfcheck-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let l = TerminalAgentLauncher()
        var opened: [(URL, URL?)] = []
        l.directory = { dir }
        l.makeMessage = { prompt, entries in "\(prompt)|\(entries.map(\.entry.key).joined(separator: ","))" }
        l.makeScript = { target, file in "#!/bin/sh\n# \(target == .new(provider: .claude, cwd: "/w") ? "new" : "other") \(file.lastPathComponent)\n" }
        l.appURL = { $0 == "com.googlecode.iterm2" ? URL(fileURLWithPath: "/Applications/iTerm.app") : nil }
        l.open = { script, app in opened.append((script, app)) }
        let entry = DemoData.panelData.snapshot.items[0]
        let e = Entry(tab: .direct, repo: entry.repo, number: entry.number, title: entry.title, url: entry.url, reason: "r", tone: .review,
                      updatedAt: DemoData.now)
        let req = AgentHandoffRequest(target: .new(provider: .claude, cwd: "/w"), prompt: "P", entries: [HandoffEntry(entry: e, timeline: [])],
                                      terminalApp: "com.googlecode.iterm2")
        do {
            try l.launch(req) { _ in }
            guard let (script, app) = opened.first else { check(false, "launcher: opens the script"); return }
            let fm = FileManager.default
            let message = script.deletingLastPathComponent().appendingPathComponent("message.txt")
            check(script.pathExtension == "command" && script.path.hasPrefix(dir.path), "launcher: a .command file in the temp folder")
            check((try? String(contentsOf: message, encoding: .utf8)) == "P|\(e.key)", "launcher: the message written to its file")
            check((try? String(contentsOf: script, encoding: .utf8))?.contains("new message.txt") == true, "launcher: the script refers to the message file")
            let perms = (try? fm.attributesOfItem(atPath: script.path)[.posixPermissions] as? NSNumber)?.intValue
            check(perms == 0o700, "launcher: the script is chmod 700")
            check(app?.path == "/Applications/iTerm.app", "launcher: opened with the chosen app")
            var noApp = req; noApp.terminalApp = "org.gone"
            try l.launch(noApp) { _ in }
            check(opened.count == 2 && opened[1].1 == nil, "launcher: an app not found opens with the system default")
        } catch {
            check(false, "launcher: \(error)")
        }
    }

    private static func addressSettings() {
        let c = SettingsController(inMemory: Settings())
        var seen: [Settings] = []
        c.onChange = { _, new in seen.append(new) }
        c.update { $0.agents.codexEnabled = false }
        c.update { $0.agents.setFolder("/w", for: "acme/web") }
        check(seen.count == 2 && c.settings.agents.enabledProviders == [.claude] && c.settings.agents.folder(for: "ACME/web") == "/w",
              "settings: agents changes apply at once")
        let data = try? SettingsStore.encode(c.settings)
        check(data.flatMap { try? SettingsStore.decode($0) } == c.settings, "settings: agents round-trip through the file format")
        check((try? SettingsStore.decode(Data(#"{"rules": {}}"#.utf8)))?.agents == Settings.Agents(), "settings: old files load with defaults")
        check(SettingsUI.agentOptionsEnabled(Settings.Agents()) && !SettingsUI.agentOptionsEnabled({ var a = Settings.Agents(); a.addressEnabled = false; return a }()),
              "settings: options follow the Address switch")
        check(SettingsUI.agentProviderDetail(.codex, installed: false).hasPrefix("Not installed"), "settings: not installed note")
        let choices = SettingsUI.terminalChoices(stored: nil, available: [("com.apple.Terminal", "Terminal")])
        check(choices.map(\.name) == ["System default", "Terminal"] && choices[0].id == nil, "settings: terminal choices")
        let gone = SettingsUI.terminalChoices(stored: "net.kovidgoyal.kitty", available: [])
        check(gone.last?.name == "kitty (not available)", "settings: a stored terminal that is gone stays visible")
        // the model follows a settings change (as the app routes it)
        let (m, _, _) = agentModel()
        var next = m.settings
        next.agents.addressEnabled = false
        m.updateSettings(next)
        check(!m.addressAvailable, "settings: the model takes Address off at once")
    }

    private static func addressFormatting() {
        check(PanelModel.matchLabel(["acme/web"]) == "acme/web" && PanelModel.matchLabel(["a/b", "c/d"]) == "a/b, c/d"
              && PanelModel.matchLabel(["a/b", "c/d", "e/f"]) == "3 repositories", "picker header label")
        check(AgentMarkLine.text(.claude) == "Sent to agent · Claude" && AgentMarkLine.text(.codex) == "Sent to agent · Codex", "mark text")
        check(shortFolder("/Users/me/g/notriage", home: "/Users/me") == "~/g/notriage", "folder: home as ~")
        check(shortFolder("/Users/me/work/acme/web/app", home: "/Users/me") == "…/web/app", "folder: deep paths keep the last two")
        check(shortFolder("/srv/x", home: "/Users/me") == "/srv/x", "folder: short paths as they are")
        let now = DemoData.now
        check(relativeAge(now.addingTimeInterval(-30), now: now) == "now" && relativeAge(now.addingTimeInterval(-300), now: now) == "5m ago",
              "age: minutes")
        check(relativeAge(now.addingTimeInterval(-3 * 3600), now: now) == "3h ago", "age: hours today")
        check(relativeAge(now.addingTimeInterval(-3 * 86400), now: now) == "3d ago", "age: days")
        check(AgentProvider.claude.newThreadTitle == "New Claude thread" && AgentProvider.codex.newThreadTitle == "New Codex thread", "new thread titles")
    }

    // MARK: - Copy for agent

    private static func copyReducer() {
        let entries: [TriageTab: [String]] = [.direct: ["a", "b"], .team: [], .mine: [], .assigned: [], .mention: []]
        let ctx = NavContext(entries: entries, optionCount: 3, collapsible: [], startHere: [], setAside: [.direct: ["x", "y"]],
                             addressAvailable: true, copyAvailable: true)
        check(ctx.leftActions == [.address, .copy, .done], "copy: the axis is address, copy, done")
        var s = KeyReducer.normalized(UIState(), ctx)
        var e: Effect?
        (s, _) = KeyReducer.reduce(s, .left, ctx)
        (s, e) = KeyReducer.reduce(s, .left, ctx)
        check(s.slide == -2 && s.leftStep(ctx) == .copy && e == nil, "copy: a second left is copy pending")
        (s, e) = KeyReducer.reduce(s, .left, ctx)
        check(s.slide == -3 && s.leftStep(ctx) == .done && e == nil, "copy: a third left is done pending")
        (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.slide == -3 && s.leftStep(ctx) == .done, "copy: left stops at done")
        (s, _) = KeyReducer.reduce(s, .right, ctx); check(s.leftStep(ctx) == .copy, "copy: right goes back to copy")
        (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.leftStep(ctx) == .done, "copy: and left again to done")
        (s, _) = KeyReducer.reduce(s, .right, ctx); (s, _) = KeyReducer.reduce(s, .right, ctx)
        check(s.leftStep(ctx) == .address, "copy: right twice is address pending")
        (s, _) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 0, "copy: right three times is rest")
        for _ in 0..<2 { (s, _) = KeyReducer.reduce(s, .left, ctx) }
        (s, e) = KeyReducer.reduce(s, .enter, ctx)
        check(e == .copy(["a"]) && s.selected == "a" && s.slide == 0, "copy: enter copies, the entry stays selected, card at rest")
        (s, e) = KeyReducer.reduce(s, .left, ctx)
        (s, e) = KeyReducer.reduce(s, .enter, ctx)
        check(e == .address(["a"]), "copy: address is the first step left")
        for _ in 0..<3 { (s, _) = KeyReducer.reduce(s, .left, ctx) }
        (s, e) = KeyReducer.reduce(s, .enter, ctx)
        check(e == .done("a") && s.selected == "b", "copy: left three times, enter: done, the selection moves on")
        var r = KeyReducer.normalized(UIState(), ctx)
        (r, e) = KeyReducer.release(r, at: -2, ctx); check(e == .copy(["a"]) && r.slide == 0, "copy: drag released at copy")
        (r, e) = KeyReducer.release(KeyReducer.normalized(UIState(), ctx), at: -3, ctx); check(e == .done("a"), "copy: a release one step past copy is done")
        (r, e) = KeyReducer.release(KeyReducer.normalized(UIState(), ctx), at: -9, ctx); check(e == .done("a"), "copy: a release far past copy is done")
        // no provider: copy first, then done
        let bare = NavContext(entries: entries, optionCount: 3, collapsible: [], startHere: [], setAside: [.direct: ["x", "y"]],
                              addressAvailable: false, copyAvailable: true)
        check(bare.leftActions == [.copy, .done], "copy without providers: copy, done")
        var b = KeyReducer.normalized(UIState(), bare)
        (b, _) = KeyReducer.reduce(b, .left, bare)
        check(b.slide == -1 && b.leftStep(bare) == .copy, "copy without providers: first left is copy")
        (b, e) = KeyReducer.reduce(b, .enter, bare); check(e == .copy(["a"]), "copy without providers: enter copies")
        for _ in 0..<3 { (b, _) = KeyReducer.reduce(b, .left, bare) }
        check(b.slide == -2 && b.isDonePending(bare), "copy without providers: second left is done, and it stops there")
        (b, e) = KeyReducer.reduce(b, .enter, bare); check(e == .done("a"), "copy without providers: enter at the far end marks done")
        (b, e) = KeyReducer.release(KeyReducer.normalized(UIState(), bare), at: -7, bare); check(e == .done("a"), "copy without providers: a release far left is done")
        // set-aside row and a set-aside card
        var h = KeyReducer.normalized(UIState(), ctx); h.focus = .setAsideHeader
        for _ in 0..<2 { (h, _) = KeyReducer.reduce(h, .left, ctx) }
        (h, e) = KeyReducer.reduce(h, .enter, ctx)
        check(e == .copy(["x", "y"]) && h.focus == .setAsideHeader && h.slide == 0, "copy: the set-aside row copies every set-aside entry")
        (h, e) = KeyReducer.release(h, at: -9, ctx); check(e == .doneSetAside(["x", "y"]), "copy: the set-aside row released far left: all done")
        var c = KeyReducer.normalized(UIState(), ctx); c.setAsideOpen = true; c.focus = .setAside("y")
        for _ in 0..<2 { (c, _) = KeyReducer.reduce(c, .left, ctx) }
        (c, e) = KeyReducer.reduce(c, .enter, ctx)
        check(e == .copy(["y"]) && c.focus == .setAside("y"), "copy: a set-aside card copies itself and keeps the focus")
        // axis
        let o2 = SlideAxis.offset(forSlide: -2), o3 = SlideAxis.offset(forSlide: -3)
        check(SlideAxis.slide(forOffset: o2, optionCount: 3, leftSteps: 3) == -2, "copy axis: at its offset, copy")
        check(SlideAxis.slide(forOffset: o2 + 1, optionCount: 3, leftSteps: 3) == -1, "copy axis: just short of it, address")
        check(SlideAxis.slide(forOffset: o3, optionCount: 3, leftSteps: 3) == -3, "copy axis: one step past copy, done")
        check(SlideAxis.slide(forOffset: o3 - 500, optionCount: 3, leftSteps: 3) == -3, "copy axis: never past the last step, done")
        check(SlideAxis.visualOffset(forOffset: o3, optionCount: 3, leftSteps: 3) == o3, "copy axis: 1:1 down to done")
        check(SlideAxis.leftStep(at: -1, [.copy, .done]) == .copy && SlideAxis.leftStep(at: -2, [.copy, .done]) == .done
              && SlideAxis.leftStep(at: -3, [.copy, .done]) == nil
              && SlideAxis.slide(of: .address, [.copy, .done]) == nil, "copy axis: steps by position")
        check(LeftStep.available(address: true, copy: true) == [.address, .copy, .done]
              && LeftStep.available(address: false, copy: true) == [.copy, .done]
              && LeftStep.available(address: false, copy: false) == [.done], "left steps: done is always the far end")
    }

    /// The message a hand-off of `keys` would send, built here from the data (not through the model).
    private static func expectedMessage(_ m: PanelModel, _ keys: [String]) -> String {
        let all = TriageTab.allCases.flatMap { m.entries($0) } + m.allSetAside.map(\.entry)
        let pairs = keys.compactMap { k in all.first { $0.key == k } }.map { ($0, DemoData.panelData.timelines[$0.key] ?? []) }
        return agentHandoffMessage(prompt: m.settings.agents.prompt, entries: pairs)
    }

    private static func copyModel() {
        let first = "acme/web#1482"
        let pb = RecordingPasteboard()
        let (m, launcher, closed) = agentModel(pasteboard: pb)
        let before = m.states[first]
        m.handle(.left); m.handle(.left)
        check(m.pendingLeftStep == .copy && m.cardOffset(first) == SlideAxis.offset(forSlide: -2), "copy model: card two steps left")
        m.handle(.enter)
        check(pb.strings.count == 1 && pb.last == expectedMessage(m, [first]), "copy model: the pasteboard holds the hand-off message")
        check(pb.last?.contains("Migrate checkout form") == true && pb.last?.hasPrefix(Settings.Agents.defaultPrompt) == true,
              "copy model: prompt first, then the entry")
        check(m.toast?.text == "Copied for agent" && m.toast?.canUndo == false, "copy model: toast")
        check(m.ui.slide == 0 && m.ui.selected == first && m.picker == nil && closed() == 0, "copy model: card at rest, panel open")
        check(m.states[first] == before && m.agentMark(first) == nil && m.entries(.direct).contains { $0.key == first },
              "copy model: nothing marked, the entry stays")
        check(launcher.launched.isEmpty, "copy model: nothing launched")
        // a click on the label, and a drag released there
        m.pickSlide(-2)
        check(pb.strings.count == 2 && m.ui.slide == 0, "copy model: a click on the label copies")
        m.dragBegan(first); m.dragChanged(first, translation: SlideAxis.offset(forSlide: -2) - 2)
        check(m.ui.slide == -2, "copy model: a drag reaches copy")
        m.dragEnded(first, translation: SlideAxis.offset(forSlide: -2) - 2)
        check(pb.strings.count == 3 && m.ui.slide == 0 && m.states[first] == before, "copy model: release at copy copies")
        check(PanelModel.copyToast(count: 1) == "Copied for agent" && PanelModel.copyToast(count: 5) == "Copied 5 updates for agent",
              "copy toast texts")
        // no agent CLI installed: copy first, then done, no address
        let pb2 = RecordingPasteboard()
        let (n, _, _) = agentModel(installed: [], pasteboard: pb2)
        check(!n.addressAvailable && n.copyAvailable && n.leftActions == [.copy, .done], "copy without providers: copy then done")
        n.handle(.left)
        check(n.pendingLeftStep == .copy && n.cardOffset(first) == SlideAxis.offset(forSlide: -1), "copy without providers: at -1")
        n.handle(.enter)
        check(pb2.last == expectedMessage(n, [first]) && n.picker == nil && n.toast?.text == "Copied for agent",
              "copy without providers: copies")
        n.handle(.left); n.handle(.left); n.handle(.left)
        check(n.pendingLeftStep == .done && n.ui.slide == -2, "copy without providers: done at -2, where it stops")
        n.handle(.escape)
        n.dragBegan(first); n.dragChanged(first, translation: -500); n.dragEnded(first, translation: -500)
        check(n.states[first]?.doneAt == DemoData.now && pb2.strings.count == 1, "copy without providers: a long drag left marks done, copies nothing")
        // Address off: as before the feature
        var off = DemoData.aiSettings
        off.agents.addressEnabled = false
        let pb3 = RecordingPasteboard()
        let (o, _, _) = agentModel(off, pasteboard: pb3)
        check(o.leftActions == [.done] && !o.copyAvailable, "Address off: no copy step")
        o.handle(.left); o.handle(.left); o.handle(.left)
        check(o.ui.slide == -1 && o.pendingLeftStep == .done, "Address off: left stays at done")
        o.handle(.escape)
        o.dragBegan(first); o.dragChanged(first, translation: -500); o.dragEnded(first, translation: -500)
        check(o.states[first]?.doneAt == DemoData.now, "Address off: a long drag left marks done")
        o.handle(.undo)
        o.copyForAgent([first])
        check(pb3.strings.isEmpty, "Address off: nothing copied")
        // switching Address off while at copy puts the card back
        let (q, _, _) = agentModel()
        q.handle(.left); q.handle(.left)
        q.editSettings { $0.agents.addressEnabled = false }
        check(q.ui.slide == 0, "settings: Address off while copy pending, back to rest")
    }

    private static func copySetAside() {
        let m = DemoData.makeModel(settings: DemoData.aiSettings)
        let pb = RecordingPasteboard()
        let launcher = RecordingAgentLauncher()
        m.agents = .fake(launcher: launcher, pasteboard: pb)
        m.startGeneration = { _, _ in }
        m.insightsDebounce = 0
        m.apply(DemoData.panelData)
        m.generateInsightsNow()
        m.panelDidOpen()
        m.selectTab(.mention)   // the demo tab with several set-aside entries
        let keys = m.setAside.map(\.key)
        guard keys.count > 1 else { check(false, "copy set-aside: demo has set-aside entries"); return }
        let statesBefore = m.states
        m.ui.focus = .setAsideHeader
        m.handle(.left); m.handle(.left)
        check(m.pendingLeftStep == .copy && m.cardOffset(UIState.setAsideHeaderKey) == SlideAxis.offset(forSlide: -2), "copy set-aside: row at copy")
        m.handle(.enter)
        check(pb.last == expectedMessage(m, keys) && pb.last?.contains("ENTRY 1 of \(keys.count)") == true, "copy set-aside: one text with every entry")
        check(m.toast?.text == "Copied \(keys.count) updates for agent", "copy set-aside: toast with the count")
        check(m.setAside.map(\.key) == keys && keys.allSatisfy { m.agentMark($0) == nil && m.states[$0] == statesBefore[$0] }
              && m.ui.focus == .setAsideHeader && m.ui.slide == 0 && launcher.launched.isEmpty, "copy set-aside: nothing marked, still set aside")
    }

    // MARK: - Resuming where a thread was created

    private static func desktopRouting() {
        let first = "acme/web#1482"
        let desktopThread = DemoData.agentThreads[0], cliThread = DemoData.agentThreads[2]
        check(desktopThread.origin == .desktop && desktopThread.provider == .claude && cliThread.origin == .cli, "demo: thread origins")
        // where created: a Claude-app thread opens in the app, the message is copied, the panel stays
        let pb = RecordingPasteboard()
        let (m, launcher, closed) = agentModel(resume: .whereCreated, pasteboard: pb)
        m.openPicker([first])
        guard let p = m.picker else { check(false, "routing: picker"); return }
        check(p.route(for: .thread(desktopThread)) == .desktopApp && p.route(for: .thread(cliThread)) == .terminal
              && p.route(for: .new(.claude)) == .terminal, "routing: the picker knows where each row goes")
        m.handle(.down); m.handle(.down)
        check(p.selectedRow == .thread(desktopThread), "routing: the desktop thread highlighted")
        m.handle(.enter)
        check(launcher.routes == [.desktopApp] && launcher.launched.last?.target == .existing(desktopThread), "routing: desktop route taken")
        check(pb.last == expectedMessage(m, [first]), "routing: the message is on the pasteboard")
        check(m.toast?.text == PanelModel.desktopCopiedToast && closed() == 0 && m.picker == nil, "routing: toast, panel stays")
        check(m.agentMark(first) == .claude, "routing: marked as sent")
        // a terminal thread and a new thread still go to the terminal
        m.openPicker([first]); m.picker?.pick(.thread(cliThread))
        check(launcher.routes.last == .terminal && closed() == 1 && pb.strings.count == 1, "routing: a terminal thread opens in the terminal")
        m.panelDidOpen()
        m.openPicker([first]); m.handle(.enter)
        check(launcher.routes.last == .terminal && launcher.launched.last?.target == .new(provider: .claude, cwd: DemoData.agentHome + "/code/acme/web"),
              "routing: new threads start in the terminal")
        // a late failure (the CLI refused) shows why
        m.panelDidOpen()
        m.openPicker([first]); m.picker?.pick(.thread(desktopThread))
        launcher.lastLateFailure?("Couldn't open Claude Desktop")
        check(m.toast?.text == "Could not open in Claude: Couldn't open Claude Desktop", "routing: a late failure becomes the toast")
        // always the terminal
        let pb2 = RecordingPasteboard()
        let (t, tl, tclosed) = agentModel(resume: .terminal, pasteboard: pb2)
        t.openPicker([first])
        check(t.picker?.route(for: .thread(desktopThread)) == .terminal, "routing (terminal): the picker says terminal")
        t.picker?.pick(.thread(desktopThread))
        check(tl.routes == [.terminal] && pb2.strings.isEmpty && tclosed() == 1, "routing (terminal): the desktop thread opens in the terminal")
        // the engine's rule
        let codexDesktop = AgentThread(provider: .codex, sessionID: "x", title: "t", cwd: "/w", updatedAt: DemoData.now,
                                       file: URL(fileURLWithPath: "/dev/null"), origin: .desktop)
        check(agentRoute(target: .existing(codexDesktop), resumeWhereCreated: true) == .terminal, "routing: Codex threads stay in the terminal")
        check(agentRoute(target: .new(provider: .claude, cwd: "/w"), resumeWhereCreated: true) == .terminal, "routing: new is terminal")
    }

    private static func desktopLauncher() {
        let thread = DemoData.agentThreads[0]
        let l = DesktopAgentLauncher()
        var commands: [AgentDesktopCommand] = []
        var finish: ((Int32, String) -> Void)?
        l.shell = { "/bin/bash" }
        l.folderExists = { $0 == thread.cwd }
        l.run = { cmd, done in commands.append(cmd); finish = done }
        var late: [String] = []
        let entry = Entry(tab: .direct, repo: "acme/web", number: 1, title: "T", url: "u", reason: "r", tone: .review, updatedAt: DemoData.now)
        let req = AgentHandoffRequest(target: .existing(thread), prompt: "P", entries: [HandoffEntry(entry: entry, timeline: [])],
                                      terminalApp: nil, route: .desktopApp)
        do {
            try l.launch(req) { late.append($0) }
            let c = commands.first
            check(c?.executable == "/usr/bin/script" && c?.arguments.prefix(3) == ["-q", "/dev/null", "/bin/bash"] && c?.cwd == thread.cwd,
                  "desktop launcher: runs under script in the login shell, in the thread's folder")
            check(c?.arguments.last?.contains(#"exec claude --desktop --resume "$s""#) == true && c?.environment["NOTRIAGE_SESSION"] == thread.sessionID,
                  "desktop launcher: claude --desktop --resume with the session from the environment")
            check(c?.environment["NOTRIAGE_MESSAGE"] == nil && c?.arguments.last?.contains("-- ") == false,
                  "desktop launcher: no message passed (the CLI does not take one yet)")
            finish?(0, "Opening session in Claude Desktop\n")
            check(late.isEmpty, "desktop launcher: success reports nothing")
            finish?(1, "\u{1B}[31m--desktop doesn't take a prompt yet.\u{1B}[0m\n\n")
            check(late == ["--desktop doesn't take a prompt yet."], "desktop launcher: a refusal reports the CLI's last line")
        } catch {
            check(false, "desktop launcher: \(error)")
        }
        var gone = thread; gone.cwd = "/nowhere"
        check((try? l.launch(AgentHandoffRequest(target: .existing(gone), prompt: "", entries: [], terminalApp: nil, route: .desktopApp)) { _ in }) == nil
              && commands.count == 1, "desktop launcher: a folder that is gone throws, nothing runs")
        check((try? l.launch(AgentHandoffRequest(target: .new(provider: .claude, cwd: thread.cwd), prompt: "", entries: [], terminalApp: nil,
                                                 route: .desktopApp)) { _ in }) == nil, "desktop launcher: a new thread is refused")
        // routing launcher
        let term = RecordingAgentLauncher(), desk = RecordingAgentLauncher()
        let r = RoutingAgentLauncher(terminal: term, desktop: desk)
        var t = req; t.route = .terminal
        try? r.launch(req) { _ in }
        try? r.launch(t) { _ in }
        check(desk.launched.count == 1 && term.launched.count == 1 && term.launched[0].route == .terminal, "routing launcher: each route its launcher")
    }

    private static func resumeSettings() {
        check(Settings.Agents().resumeIn == .whereCreated, "resume: default is where created")
        var s = Settings()
        s.agents.resumeIn = .terminal
        let data = try? SettingsStore.encode(s)
        check(data.flatMap { try? SettingsStore.decode($0) }?.agents.resumeIn == .terminal, "resume: round-trip")
        check(data.map { String(decoding: $0, as: UTF8.self).contains("\"resumeIn\" : \"terminal\"") } == true, "resume: stored as a word")
        check((try? SettingsStore.decode(Data(#"{"agents": {"addressEnabled": true}}"#.utf8)))?.agents.resumeIn == .whereCreated,
              "resume: old files load with the default")
        check((try? SettingsStore.decode(Data(#"{"agents": {"resumeIn": "somewhere-new"}}"#.utf8)))?.agents.resumeIn == .whereCreated,
              "resume: an unknown value falls back to the default")
        check(SettingsUI.resumePlaceName(.whereCreated) == "Where they were created" && SettingsUI.resumePlaceName(.terminal) == "Always the terminal",
              "resume: choice names")
        let c = SettingsController(inMemory: Settings())
        c.update { $0.agents.resumeIn = .terminal }
        check(c.settings.agents.resumeIn == .terminal, "resume: the setting applies")
    }
}

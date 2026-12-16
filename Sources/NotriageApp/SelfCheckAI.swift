import Foundation
import NotriageCore

/// The AI parts of the panel: "Start here" lines, entry summaries, set-aside entries, and how insights flow.
/// No model runs: generations are captured and answered by hand, overrules go to an in-memory store.
@MainActor
extension SelfCheck {
    static func aiChecks() {
        aiKeys()
        aiReducer()
        aiFlow()
        aiStartHere()
        aiSetAside()
        aiToggles()
        aiStrip()
    }

    /// A demo model with AI on whose generations are captured, not run.
    private static func aiModel(_ settings: Settings = DemoData.aiSettings, overrules: OverruleStore = InMemoryOverruleStore(),
                                answer: Bool = true) -> (PanelModel, () -> [InsightsRequest]) {
        let m = DemoData.makeModel(settings: settings, insights: UncachedInsightsSource(base: DemoInsightsSource()), overrules: overrules)
        var requests: [InsightsRequest] = []
        m.startGeneration = { _, r in requests.append(r) }
        m.insightsDebounce = 0
        m.apply(DemoData.panelData)
        if answer, let r = requests.last { m.receiveInsights(.success(DemoData.insights), for: r) }
        m.panelDidOpen()
        return (m, { requests })
    }

    private static func aiKeys() {
        func k(_ code: UInt16, _ ch: String?, cmd: Bool = false) -> KeyAction? {
            KeyAction.from(keyCode: code, characters: ch, command: cmd, control: false, option: false, shift: false)
        }
        check(k(18, "1") == .startHere(0) && k(19, "2") == .startHere(1) && k(20, "3") == .startHere(2) && k(21, "4") == nil, "1/2/3")
        check(k(15, "r") == .returnToTab && k(18, "1", cmd: true) == nil, "r; cmd-1 is not ours")
    }

    private static func aiReducer() {
        let ctx = NavContext(entries: [.direct: ["a", "b"], .team: ["c"], .mine: [], .assigned: [], .mention: []], optionCount: 3,
                             collapsible: [], startHere: ["a", "c"], setAside: ["x", "y"])
        var s = KeyReducer.normalized(UIState(), ctx)
        var e: Effect?
        check(s.selected == "a", "AI: the first entry is selected, not a line")
        (s, _) = KeyReducer.reduce(s, .up, ctx); check(s.focus == .summary(1), "up from the first entry: the last line")
        (s, _) = KeyReducer.reduce(s, .up, ctx); check(s.focus == .summary(0), "up within the lines")
        (s, _) = KeyReducer.reduce(s, .up, ctx); check(s.focus == .summary(0), "up stops at the first line")
        (s, e) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 0 && e == nil, "no snooze on a line")
        for key in [KeyAction.left, .delete, .space, .returnToTab] {
            let (t, f) = KeyReducer.reduce(s, key, ctx); check(t == s && f == nil, "\(key) does nothing on a line")
        }
        (s, _) = KeyReducer.reduce(s, .down, ctx); (s, _) = KeyReducer.reduce(s, .down, ctx)
        check(s.selected == "a", "down from the last line: the first entry")
        (s, _) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .up, ctx)
        (s, e) = KeyReducer.reduce(s, .enter, ctx); check(s.tab == .team && s.selected == "c" && e == nil, "enter on a line jumps, switching tab")
        (s, _) = KeyReducer.reduce(s, .startHere(0), ctx); check(s.tab == .direct && s.selected == "a", "1 jumps back")
        (s, _) = KeyReducer.reduce(s, .startHere(2), ctx); check(s.selected == "a", "a line that is not there: nothing")
        var sliding = UIState(tab: .direct, selected: "b", slide: 2)
        (sliding, _) = KeyReducer.reduce(sliding, .startHere(1), ctx); check(sliding.selected == "b" && sliding.slide == 2, "no jump while sliding")
        // set-aside row and rows
        (s, _) = KeyReducer.reduce(UIState(tab: .direct, selected: "b"), .down, ctx); check(s.focus == .setAsideHeader, "down past the last entry: the set-aside row")
        (s, _) = KeyReducer.reduce(s, .down, ctx); check(s.focus == .setAsideHeader, "collapsed: nothing below it")
        (s, _) = KeyReducer.reduce(s, .space, ctx); check(s.setAsideOpen, "space expands")
        (s, _) = KeyReducer.reduce(s, .enter, ctx); check(!s.setAsideOpen, "enter collapses")
        (s, _) = KeyReducer.reduce(s, .enter, ctx); (s, _) = KeyReducer.reduce(s, .down, ctx)
        check(s.focus == .setAside("x"), "down into the rows")
        (s, e) = KeyReducer.reduce(s, .enter, ctx); check(e == .open("x"), "enter opens a row")
        (s, e) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 0 && e == nil, "no snooze on a row")
        (s, _) = KeyReducer.reduce(s, .down, ctx); (s, _) = KeyReducer.reduce(s, .down, ctx); check(s.focus == .setAside("y"), "down stops at the last row")
        (s, e) = KeyReducer.reduce(s, .delete, ctx); check(e == .done("y") && s.focus == .setAside("x"), "backspace: done, the previous row")
        (s, e) = KeyReducer.reduce(s, .returnToTab, ctx); check(e == .returnToTab("x") && s.focus == .setAside("y"), "R: back to its tab, the next row")
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .returnToTab, ctx); check(e == nil, "R on an entry does nothing")
        // a collapsed list or a gone row: the focus falls back to the row, then to the first entry
        var open = s
        open.setAsideOpen = false
        check(KeyReducer.normalized(open, ctx).focus == .setAsideHeader, "a row of a collapsed list: the set-aside row")
        let noAside = NavContext(entries: ctx.entries, optionCount: 3, collapsible: [], startHere: [], setAside: [])
        check(KeyReducer.normalized(s, noAside).selected == "a", "no set-aside entries: the first entry")
        var line = UIState(); line.focus = .summary(1)
        check(KeyReducer.normalized(line, noAside).selected == "a", "no lines: the first entry")
        // bulk done
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .doneTab, ctx); check(e == .doneBatch(["a", "b"], allTabs: false), "tab done leaves set-aside entries")
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .doneAll, ctx)
        check(e == .doneBatch(["a", "b", "c", "x", "y"], allTabs: true), "everything done takes set-aside entries")
    }

    private static func aiFlow() {
        let (m, requests) = aiModel(answer: false)
        check(requests().count == 1 && m.aiBusy && m.insights == nil && m.entries(.team).count == 7, "a load asks; nothing shown before the answer")
        let r1 = requests()[0]
        // a done while it runs: the answer still applies, filtered; no second call
        m.select("acme/web#1482"); m.handle(.delete)
        check(requests().count == 1, "one generation at a time")
        m.receiveInsights(.success(DemoData.insights), for: r1)
        check(m.insights != nil && !m.aiBusy && m.startHere.count == 2 && m.setAside.count == 5, "the answer applies after a done (done entry's line filtered)")
        check(requests().count == 1, "a done does not ask the model again")
        m.handle(.undo)
        check(requests().count == 1 && m.startHere.count == 3, "undo: lines back at once from the held insights, no new call")
        // a new sync while one runs: the old answer is stale
        m.apply(DemoData.panelData)
        check(requests().count == 2 && m.aiBusy, "a new load asks again")
        m.apply(DemoData.panelData)
        m.receiveInsights(.success(DemoData.insights), for: requests()[1])
        check(requests().count == 3, "an answer for an older load is ignored and the current data is asked for")
        // failure: one quiet line, the old insights stay, no retry before the next load
        m.receiveInsights(.failure(FailingInsightsSource.Failure(description: "claude exited with status 1\nstderr: details")), for: requests()[2])
        check(m.aiError?.detail == "claude exited with status 1\nstderr: details" && m.aiError?.message == "Couldn\u{2019}t summarise: claude exited with status 1" && m.startHere.count == 3 && !m.aiBusy, "error: short reason, held insights kept")
        m.select("acme/api#902"); m.handle(.delete)
        check(requests().count == 3, "no retry after an error until the next sync")
        m.handle(.undo)
        m.apply(DemoData.panelData)
        check(requests().count == 4 && requests()[3].loadID == requests()[2].loadID + 1, "the next load asks again")
        m.receiveInsights(.success(DemoData.insights), for: requests()[3])
        check(m.aiError == nil, "success clears the error")
        check(shortReason(FailingInsightsSource.Failure(description: String(repeating: "x", count: 400))).count == 160, "reasons are cut short")
        // the cached path shows at once, without a generation
        let cached = DemoData.makeModel(settings: DemoData.aiSettings)
        var started = 0
        cached.startGeneration = { _, _ in started += 1 }
        cached.apply(DemoData.panelData)
        check(started == 0 && cached.startHere.count == 3, "cached insights show at once")
    }

    private static func aiStartHere() {
        let (m, _) = aiModel()
        check(m.startHere.map(\.target) == ["acme/web#1482", "acme/api#897", "acme/web#1506"], "three lines, targets")
        check(m.startHere[0].parts.lead == "Re-review #1482." && m.startHere[0].parts.rest == "mkral addressed both of your points.", "lead sentence split")
        check(m.ui.selected == "acme/web#1482", "opens on the first entry")
        m.handle(.up); check(m.ui.focus == .summary(2), "up: the last line")
        m.handle(.enter); check(m.ui.tab == .team && m.ui.selected == "acme/web#1506", "enter on the stack line: its bottom PR, Team tab")
        m.handle(.startHere(1)); check(m.ui.tab == .mine && m.ui.selected == "acme/api#897", "2 jumps to Your PRs")
        m.activateStartHere(0); check(m.ui.tab == .direct && m.ui.selected == "acme/web#1482", "a click is Enter on the line")
        // a line goes when its entries are done; the stack line follows its PRs
        m.handle(.delete)
        check(m.startHere.count == 2 && m.startHere[0].target == "acme/api#897", "done: its line disappears")
        m.handle(.startHere(1)); m.handle(.delete)
        check(m.startHere[1].target == "acme/web#1507" && m.startHere[1].keys.count == 2, "stack: the next PR is the target")
        m.ui.focus = .summary(1)
        m.select("acme/web#1507"); m.handle(.delete); m.select("acme/web#1508"); m.handle(.delete)
        check(m.startHere.count == 1, "the stack line goes with its last PR")
        // a drag in progress: 1 only puts the card back
        let (d, _) = aiModel()
        d.dragBegan("acme/web#1482"); d.dragChanged("acme/web#1482", translation: 40)
        d.handle(.startHere(1))
        check(d.ui.tab == .direct && d.ui.selected == "acme/web#1482" && d.ui.slide == 0, "no jump during a drag")
    }

    private static func aiSetAside() {
        let store = InMemoryOverruleStore()
        let (m, _) = aiModel(overrules: store)
        var opened: [String] = []
        var counts: [Int] = []
        m.onOpenURL = { opened.append($0) }
        m.onCountChange = { counts.append($0) }
        let all = TriageTab.allCases.map { m.entries($0).count }
        check(all == [2, 6, 3, 2, 2] && m.totalCount == 15, "set-aside entries leave the tabs and the counts \(all)")
        check(m.setAside.map(\.key) == ["acme/web#1444", "acme/api#870", "acme/web#1431", "acme/infra#298", "acme/docs#205"], "set-aside order: tab, then display")
        check(m.setAside[0].reason == "Bot rebased it, nothing asked of you", "reason kept")
        m.handle(.down); m.handle(.down); check(m.ui.focus == .setAsideHeader, "down past the last entry")
        m.handle(.space); m.handle(.down); check(m.ui.focus == .setAside("acme/web#1444"), "expanded, first row")
        m.handle(.down); m.handle(.enter); check(opened == ["https://github.com/acme/api/pull/870"], "enter opens on GitHub")
        m.handle(.delete)
        check(m.states["acme/api#870"]?.doneAt != nil && m.setAside.count == 4 && m.toast?.text == "Marked done", "backspace marks done, toast")
        check(m.ui.focus == .setAside("acme/web#1431"), "the next row is selected")
        m.handle(.undo)
        check(m.setAside.count == 5 && m.ui.focus == .setAside("acme/api#870") && m.ui.setAsideOpen, "undo: the row is back and selected")
        // overrule
        m.handle(.returnToTab)
        check(m.entries(.assigned).contains { $0.key == "acme/api#870" } && m.setAside.count == 4 && store.keys == ["acme/api#870"], "R: back in its tab, saved")
        check(m.totalCount == 16 && counts.last == 16 && m.toast?.text == "Back in Assigned", "R: counts and toast")
        let again = aiModel(overrules: store).0
        check(again.entries(.assigned).contains { $0.key == "acme/api#870" }, "the overrule survives a restart")
        again.selectTab(.assigned); again.select("acme/api#870"); again.handle(.delete)
        check(store.keys.isEmpty, "done drops the overrule")
        again.handle(.undo)
        check(store.keys == ["acme/api#870"] && again.entries(.assigned).contains { $0.key == "acme/api#870" }, "undo brings it back")
        // dismissed down to zero: the row goes
        let (z, _) = aiModel()
        z.ui.setAsideOpen = true
        z.ui.focus = .setAside(z.setAside[0].key)
        for _ in 0..<5 { z.handle(.delete) }
        check(z.setAside.isEmpty && !z.ui.setAsideOpen && z.ui.focus != nil, "the row disappears at zero")
        // bulk
        let (b, _) = aiModel()
        for tab in TriageTab.allCases { b.selectTab(tab); b.handle(.doneTab) }
        check(b.totalCount == 0 && b.setAside.count == 5 && !b.isAllClear, "tab done leaves set-aside entries; no global all-done while they exist")
        b.handle(.doneAll)
        check(b.setAside.isEmpty && b.isAllClear && b.toast?.text == "5 marked done in all tabs", "everything done takes them")
        // entry summary
        let (t, _) = aiModel()
        let long = t.timeline(for: t.entries(.direct)[1])
        check(long.aiSummary?.hasPrefix("Agreed on per-token") == true && long.rows.count == 2, "entry summary on top, the latest event under the earlier row")
        t.select("acme/api#902"); t.handle(.space)
        check(t.timeline(for: t.entries(.direct)[1]).aiSummary != nil && t.timeline(for: t.entries(.direct)[1]).rows.count == 13, "expanded: the summary stays on top")
        check(t.timeline(for: t.entries(.direct)[0]).aiSummary == nil, "short threads have none")
        // Newest first (the default): the summary on top, then the latest event, the earlier row last; oldest first the
        // earlier row comes first and the summary stays on top.
        t.handle(.space)
        let newest = t.timeline(for: t.entries(.direct)[1])
        let earlierLast: Bool = { if case .earlier? = newest.rows.last { return true } else { return false } }()
        check(newest.order == .newestFirst && newest.aiSummary != nil && earlierLast, "newest first: summary, latest event, earlier row last")
        var s = t.settings; s.timeline.eventOrder = .oldestFirst; t.updateSettings(s)
        let oldest = t.timeline(for: t.entries(.direct)[1])
        let earlierFirst: Bool = { if case .earlier? = oldest.rows.first { return true } else { return false } }()
        check(oldest.aiSummary == newest.aiSummary && earlierFirst && oldest.rows.map(\.id) == newest.rows.reversed().map(\.id),
              "oldest first: the summary stays on top, the earlier row first")
    }

    private static func aiToggles() {
        let (m, requests) = aiModel()
        var s = DemoData.aiSettings
        s.ai.startHereSummary = false
        m.updateSettings(s)
        check(m.startHere.isEmpty && m.setAside.count == 5, "Start here off: no lines, the rest stays")
        let before = m.ui
        m.handle(.startHere(0)); check(m.ui == before, "Start here off: 1 does nothing")
        s.ai.entrySummaries = false
        m.updateSettings(s)
        check(m.timeline(for: m.entries(.direct)[1]).aiSummary == nil, "Entry summaries off")
        s.ai.setAsideUnimportant = false
        m.updateSettings(s)
        check(m.setAside.isEmpty && m.entries(.team).count == 7, "Set aside off: entries back in the tabs")
        s = DemoData.aiSettings
        m.updateSettings(s)
        check(m.startHere.count == 3 && m.setAside.count == 5, "toggles back on: everything back")
        let asked = requests().count
        s.ai.provider = .off
        m.updateSettings(s)
        check(m.insights == nil && m.startHere.isEmpty && m.setAside.isEmpty && m.aiError == nil && !m.aiBusy, "provider off: nothing of AI")
        check(m.timeline(for: m.entries(.direct)[1]).aiSummary == nil && m.entries(.team).count == 7 && requests().count == asked, "provider off: no summary, no request")
        let off = DemoData.makeModel()
        var started = 0
        off.startGeneration = { _, _ in started += 1 }
        off.apply(DemoData.panelData)
        check(started == 0 && off.currentRequest == nil, "provider off: a load asks nothing")
    }

    /// The strip above the tabs: setup line, "Summarising…", spinner by the mark, error with Retry/Configure, collapsed.
    private static func aiStrip() {
        // Provider off: the setup line, until dismissed (saved through editSettings).
        let off = DemoData.makeModel()
        off.apply(DemoData.panelData)
        check(off.showsAISetupPrompt && !off.aiStripIsEmpty && !off.showsAIGenerating && off.aiError == nil, "provider off: the setup line")
        var configured = 0
        off.onConfigureAI = { configured += 1 }
        off.configureAI()
        check(configured == 1, "Configure opens the AI settings")
        var edited: Settings?
        off.editSettings = { mutate in var s = off.settings; mutate(&s); edited = s; off.updateSettings(s) }
        off.dismissAISetupPrompt()
        check(edited?.ai.setupPromptDismissed == true && !off.showsAISetupPrompt && off.aiStripIsEmpty, "Dismiss: saved, the strip collapses")
        let inMemory = DemoData.makeModel()
        inMemory.dismissAISetupPrompt()
        check(inMemory.settings.ai.setupPromptDismissed && inMemory.aiStripIsEmpty, "Dismiss without an app: applied in memory")
        var dismissed = Settings()
        dismissed.ai.setupPromptDismissed = true
        let d2 = DemoData.makeModel(settings: dismissed)
        check(d2.aiStripIsEmpty && StartHereBlock.heightEstimate(d2) == 0, "dismissed: nothing, no height")
        // On, first generation running: "Summarising…".
        let (g, requests) = aiModel(answer: false)
        check(g.showsAIGenerating && !g.showsAISpinnerByMark && !g.showsAISetupPrompt && !g.aiStripIsEmpty, "first generation: Summarising")
        g.receiveInsights(.success(DemoData.insights), for: requests()[0])
        check(!g.showsAIGenerating && !g.showsAISpinnerByMark && g.startHere.count == 3, "answered: the lines, no spinner")
        // A newer generation with lines on screen: they stay, the spinner sits by the mark.
        g.apply(DemoData.panelData)
        check(g.aiBusy && g.showsAISpinnerByMark && !g.showsAIGenerating && g.startHere.count == 3, "newer generation: lines kept, spinner by the mark")
        // It fails: error line under the lines, Retry forces.
        g.receiveInsights(.failure(AIError.cliFailed(status: 1, message: "API Error: 529 overloaded")), for: requests()[1])
        check(g.aiError?.message == "Couldn\u{2019}t summarise: the Claude CLI reported an error." && g.aiError?.fixInSettings == false
              && (g.aiError?.detail ?? "").contains("529") && g.startHere.count == 3, "error: short message, full text kept, lines stay")
        check(StartHereBlock.heightEstimate(g) == 4 * 28 + 22, "height: three lines and the error line")
        g.retryInsights()
        check(requests().count == 3 && g.lastStartForced && g.aiError == nil && g.aiBusy && g.showsAISpinnerByMark, "Retry: asks again, forced; spinner by the mark")
        g.receiveInsights(.success(DemoData.insights), for: requests()[2])
        check(!g.aiBusy && g.aiError == nil && !g.aiRetrying, "retry answered")
        // No lines (Start here off) and a failure: the error line alone; Retry shows Summarising.
        var noLines = DemoData.aiSettings
        noLines.ai.startHereSummary = false
        let (e, er) = aiModel(noLines, answer: false)
        e.receiveInsights(.failure(AIError.notSignedIn(provider: .claudeCLI, message: "Invalid API key · Please run /login")), for: er()[0])
        check(e.aiError?.message == "Couldn\u{2019}t summarise: the Claude CLI isn\u{2019}t signed in." && e.aiError?.fixInSettings == true
              && !e.aiStripIsEmpty && !e.showsAIGenerating, "not signed in: Configure and Retry")
        let notFound = AIFailure(AIError.cliNotFound(provider: .codexCLI, tried: ["/opt/homebrew/bin/codex"]), provider: .codexCLI)
        check(notFound.fixInSettings && notFound.message.contains("Codex CLI wasn\u{2019}t found") && notFound.detail.contains("/opt/homebrew/bin/codex"),
              "not found: Configure, the paths in the tooltip")
        check(!AIFailure(AIError.timedOut(seconds: 120), provider: .claudeCLI).fixInSettings, "a timeout: Retry only")
        e.retryInsights()
        check(er().count == 2 && e.lastStartForced && e.showsAIGenerating, "Retry with no lines: Summarising")
        e.receiveInsights(.success(DemoData.insights), for: er()[1])
        check(e.aiStripIsEmpty && StartHereBlock.heightEstimate(e) == 0, "nothing to say: the strip collapses")
        // A later sync with held insights but no lines runs quietly.
        e.apply(DemoData.panelData)
        check(e.aiBusy && e.aiStripIsEmpty, "a background update with no lines: no strip")
        // A normal (unforced) start after a sync.
        check(!e.lastStartForced, "a sync's generation is not forced")
    }
}

import AppKit
import SwiftUI
import NotriageCore

/// `--render <file.png> [--live] [--tab <name>] [--dark|--light] [--snoozing N] [--done-pending] [--drag DX] [--select N] [--expand] [--toast <text>] [--delete N] [--done-tab] [--all-done] [--syncing] [--sync-failed]`
/// Own activity in timelines: `[--own collapsed|full|hidden]`. Event order: `[--order newest|oldest]` (default newest).
/// AI (demo insights are on by default): `[--ai-off] [--ai-setup-dismissed] [--ai-error] [--ai-error-generic] [--ai-busy] [--ai-generating]
/// [--no-start-here] [--no-entry-summaries] [--no-set-aside] [--summary N] [--set-aside] [--set-aside-open N]`
/// The strip above the tabs: `--ai-off` the setup line (`--ai-setup-dismissed`: gone), `--ai-generating` the first generation
/// running ("Summarising…"), `--ai-busy` a newer generation running with the earlier lines shown, `--ai-error` a failure whose
/// fix is in settings (not signed in: Configure and Retry), `--ai-error-generic` another failure (Retry only); with
/// `--no-start-here` the error line stands alone.
/// Address (hand an entry to an agent thread; demo threads, nothing is launched): `[--address-pending] [--picker]
/// [--picker-query <text>] [--picker-down N] [--sent N] [--no-agents]`. `--address-pending`: the selected card (or the
/// set-aside row with `--set-aside`) at "Address with agent", the first step left. `--picker`: Enter there, the thread picker open; `--picker-query` types
/// into its search, `--picker-down` moves the selection. `--sent N`: the N-th entry of the tab handed to the newest demo
/// thread, so its "Sent to agent" mark shows. `--no-agents`: Address off in settings (the slide axis as before it).
/// `--copy-pending`: the selected card (or the set-aside row) at "Copy for agent". `--done-pending`: at "Done", the last
/// step left. `--no-providers`: no agent CLI installed (Copy is the first step, then Done). The demo's newest Claude thread was created in the Claude app.
/// Multi-select: `[--mark 1,3,4]` marks those entries of the tab (1-based); the slide flags then act on all of them.
/// Back from snooze: `[--back-from-snooze <key>[,<key>…]] [--snoozed-at D,HH:MM] [--width W]`: those entries snoozed
/// D days ago at HH:MM (default 1,14:10) until today 9:00 through the model, the clock then moved on to the demo's now,
/// so their cards show the clock mark. `--width`: the panel narrower (or wider) than usual.
/// Renders the panel with demo data (or live data with --live) offscreen to a PNG (2x), so the look can be checked without a screen.
/// The renders' clock: the demo's now, moved back while `--back-from-snooze` snoozes.
@MainActor private final class DemoClock { var now = DemoData.now }
@MainActor private let demoClock = DemoClock()

@MainActor
enum Renderer {
    static func run(_ args: [String]) -> Int32 {
        func value(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let out = value("--render") else {
            FileHandle.standardError.write(Data("usage: --render <file.png> [--tab name] [--dark|--light] [--snoozing N] [--done-pending] [--drag DX] [--select N] [--expand] [--toast text] [--delete N] [--done-tab] [--all-done] [--syncing] [--sync-failed]\n".utf8))
            return 2
        }
        let model: PanelModel
        if args.contains("--live") {
            // Real data and the saved state (read only: rendering writes nothing).
            do {
                let store = try SQLiteStore(path: SQLiteStore.defaultPath())
                model = PanelModel(source: LiveDataSource(), store: store, hide: liveHide)
                model.apply(try LiveDataSource().load())
            } catch {
                FileHandle.standardError.write(Data("live load failed: \(error)\n".utf8))
                return 1
            }
        } else {
            // AI on by default, with the canned demo insights. --ai-off: provider off. --ai-error: the generation fails.
            // --ai-busy: a newer generation is running (after one done). No cache for these two, so the async path is taken.
            var settings = DemoData.aiSettings
            if args.contains("--ai-off") { settings.ai.provider = .off }
            if args.contains("--ai-setup-dismissed") { settings.ai.setupPromptDismissed = true }
            if args.contains("--no-agents") { settings.agents.addressEnabled = false }
            if args.contains("--resume-terminal") { settings.agents.resumeIn = .terminal }
            // --own collapsed|full|hidden: how your own events show in timelines (default: collapsed).
            if let name = value("--own") {
                guard let mode = Settings.OwnActivity(rawValue: name.lowercased()) else {
                    FileHandle.standardError.write(Data("unknown --own \(name); use collapsed, full or hidden\n".utf8))
                    return 2
                }
                settings.timeline.ownActivity = mode
            }
            // --order newest|oldest: which way the timelines run (default: newest first).
            if let name = value("--order") {
                guard let order = ["newest": Settings.EventOrder.newestFirst, "oldest": .oldestFirst][name] else {
                    FileHandle.standardError.write(Data("unknown --order \(name); use newest or oldest\n".utf8))
                    return 2
                }
                settings.timeline.eventOrder = order
            }
            for (flag, path) in [("--no-start-here", \Settings.AI.startHereSummary), ("--no-entry-summaries", \Settings.AI.entrySummaries),
                                 ("--no-set-aside", \Settings.AI.setAsideUnimportant)] where args.contains(flag) {
                settings.ai[keyPath: path] = false
            }
            var source: InsightsSource = DemoInsightsSource()
            if args.contains("--ai-error") {
                source = FailingInsightsSource(error: AIError.notSignedIn(provider: .claudeCLI, message: "Invalid API key · Please run /login"))
            }
            if args.contains("--ai-error-generic") {
                source = FailingInsightsSource(error: AIError.cliFailed(status: 1, message: "API Error: 529 {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"Overloaded\"}}"))
            }
            if args.contains("--ai-busy") || args.contains("--ai-generating") { source = UncachedInsightsSource(base: DemoInsightsSource()) }
            model = DemoData.makeModel(settings: settings, insights: source, clock: { demoClock.now })
            if args.contains("--no-providers") { model.agents = .fake(installed: []) }
            model.startGeneration = { _, _ in }   // renders never run anything in the background
            model.insightsDebounce = 0
            // --syncing: before the first load; --sync-failed: the first load failed.
            if args.contains("--sync-failed") {
                model.finishLoad(.failure(LoadFailure(message: "gh: could not reach api.github.com")))
            } else if !args.contains("--syncing") {
                model.apply(DemoData.panelData)
                // --ai-generating: the first generation never answers. --ai-busy: a second sync starts a newer one.
                if !args.contains("--ai-generating") { model.generateInsightsNow() }
                if args.contains("--ai-busy") { model.apply(DemoData.panelData) }
            }
            // --back-from-snooze: snoozed earlier through the model, then the snooze runs out (the panel was closed meanwhile).
            if let list = value("--back-from-snooze") {
                let parts = (value("--snoozed-at") ?? "1,14:10").split(separator: ",")
                let days = parts.first.flatMap { Int($0) } ?? 1
                demoClock.now = DemoData.at(days, parts.count > 1 ? String(parts[1]) : "14:10")
                let keys = list.split(separator: ",").map(String.init)
                do { _ = try model.agentSnooze(keys, until: .until(DemoData.at(0, "09:00"))) } catch {
                    FileHandle.standardError.write(Data("--back-from-snooze: \(error)\n".utf8))
                    return 2
                }
                demoClock.now = DemoData.now
                model.panelDidOpen(); model.panelDidClose()
                for k in keys where model.snoozeReturn(k) == nil {
                    FileHandle.standardError.write(Data("--back-from-snooze: \(k) shows no mark (new activity after 9:00?)\n".utf8))
                }
            }
        }
        model.panelDidOpen()
        if let name = value("--tab") {
            let wanted = name.lowercased()
            guard let tab = TriageTab.allCases.first(where: { $0.rawValue == wanted || $0.title.lowercased() == wanted }) else {
                FileHandle.standardError.write(Data("unknown tab \(name); use one of \(TriageTab.allCases.map(\.rawValue).joined(separator: ", "))\n".utf8))
                return 2
            }
            model.selectTab(tab)
        }
        if let n = value("--select").flatMap(Int.init) {
            for _ in 0..<max(0, n - 1) { model.handle(.down) }
        }
        // --mark 1,3,4: those entries of the tab marked (1-based), the focus left where --select put it. --snoozing,
        // --done-pending, --address-pending, --copy-pending and --drag then act on the marks.
        if let list = value("--mark") {
            let keys = model.entries(model.ui.tab).map(\.key)
            for n in list.split(separator: ",").compactMap({ Int($0) }) where keys.indices.contains(n - 1) { model.ui.marked.insert(keys[n - 1]) }
        }
        // --summary N: the N-th "Start here" line selected. --set-aside: the set-aside row selected.
        // --set-aside-open N: expanded, its N-th card selected (0: the row itself).
        if let n = value("--summary").flatMap(Int.init), model.startHere.indices.contains(n - 1) { model.ui.focus = .summary(n - 1) }
        if args.contains("--set-aside"), !model.setAside.isEmpty { model.ui.focus = .setAsideHeader }
        if let n = value("--set-aside-open").flatMap(Int.init), !model.setAside.isEmpty {
            model.ui.setAsideOpen = true
            model.ui.focus = model.setAside.indices.contains(n - 1) ? .setAside(model.setAside[n - 1].key) : .setAsideHeader
        }
        // --expand: Space on the focus as it stands after --select / --set-aside-open (expands that card's earlier events).
        if args.contains("--expand") { model.handle(.space) }
        // --snoozing N: N times Right; a negative N is Left instead (--snoozing -1: the first step left, Address when it
        // exists). --done-pending: Left until Done, the last step.
        if let n = value("--snoozing").flatMap(Int.init) {
            for _ in 0..<abs(n) { model.handle(n < 0 ? .left : .right) }
        }
        /// Left until `step` is pending (or the last step is reached).
        func left(to step: LeftStep) {
            for _ in 0..<model.leftSteps where model.pendingLeftStep != step { model.handle(.left) }
        }
        if args.contains("--done-pending") { left(to: .done) }
        // Address: never lists real threads or launches anything (the demo model has fake agent services).
        if let n = value("--sent").flatMap(Int.init) {
            let keys = model.entries(model.ui.tab).map(\.key)
            if keys.indices.contains(n - 1) {
                model.openPicker([keys[n - 1]])
                if let row = model.picker?.rows.first(where: { if case .thread = $0 { return true }; return false }) {
                    model.pickAgentRow(row)
                }
            }
        }
        if args.contains("--address-pending") || args.contains("--picker") { left(to: .address) }
        // --copy-pending: the card at "Copy for agent".
        if args.contains("--copy-pending") { left(to: .copy) }
        if args.contains("--picker") { model.handle(.enter) }
        if let q = value("--picker-query") { model.picker?.setQuery(q) }
        if let n = value("--picker-down").flatMap(Int.init) { for _ in 0..<max(0, n) { model.handle(.down) } }
        // --drag DX: the selected entry (or the set-aside row, with --set-aside) mid-drag, the pointer DX points from
        // where it started (negative: left). --set-aside --snoozing N: the row mid-snooze for every set-aside entry.
        if let dx = value("--drag").flatMap(Double.init), let key = model.ui.slideTarget {
            model.dragBegan(key)
            model.dragChanged(key, translation: CGFloat(dx))
        }
        // --done-tab: Shift+Backspace on the active tab. --all-done: snooze the selected entry to the second option, then
        // Cmd+Shift+Backspace, so the global state with its "Next:" line shows. Both leave their toast up.
        if let n = value("--delete").flatMap(Int.init) {
            for _ in 0..<max(0, n) { model.handle(.delete) }
        }
        if args.contains("--done-tab") { model.handle(.doneTab) }
        if args.contains("--all-done") {
            model.handle(.right); model.handle(.right); model.handle(.enter)
            model.handle(.doneAll)
        }
        if let text = value("--toast") { model.show(text, canUndo: true) }

        let scheme: ColorScheme = args.contains("--light") ? .light : .dark
        let width = value("--width").flatMap(Double.init).map { CGFloat($0) } ?? Metrics.panelWidth
        let view = PanelView(model: model, scrolls: false, width: width)
            .padding(24)
            .background(scheme == .dark ? Color(hex: 0x14171c) : Color(hex: 0xf2f4f7))
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else {
            FileHandle.standardError.write(Data("rendering failed\n".utf8))
            return 1
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: URL(fileURLWithPath: out)) } catch {
            FileHandle.standardError.write(Data("could not write \(out): \(error)\n".utf8))
            return 1
        }
        print(out)
        return 0
    }
}

extension DemoData {
    /// Demo mode: in-memory state seeded with the demo's earlier dones, the local hide rule and option list, a fixed clock.
    /// Insights come from the canned demo source; whether they show follows `settings.ai` (see `aiSettings`).
    /// `clock`: the demo's fixed now unless a check or render moves time on.
    @MainActor static func makeModel(settings: Settings = Settings(), insights: InsightsSource = DemoInsightsSource(),
                                     overrules: OverruleStore = InMemoryOverruleStore(), store: StateStore = InMemoryStore(),
                                     clock: @escaping () -> Date = { now }) -> PanelModel {
        for s in states where (try? store.get(s.key)) == nil { try? store.put(s) }
        let model = PanelModel(source: DemoDataSource(), store: store, hide: demoHide, settings: settings, clock: clock,
                               insights: insights, overrules: overrules)
        // Demo threads and a launcher that only records: the demo never lists real threads or opens a terminal.
        model.agents = .fake()
        return model
    }

    /// The demo behaves as if a provider were chosen (its settings live in memory).
    static var aiSettings: Settings {
        var s = Settings()
        s.ai.provider = .claudeCLI
        s.agents.folders = [Settings.RepoFolder(repo: "acme/web", path: agentHome + "/code/acme/web")]
        return s
    }

    /// The demo's home folder for agent threads.
    static let agentHome = "/Users/you"

    /// Agent threads for the demo's picker, newest first by design.
    static var agentThreads: [AgentThread] {
        func t(_ p: AgentProvider, _ id: String, _ title: String, _ cwd: String, _ minutesAgo: Double,
               _ origin: AgentThreadOrigin = .cli) -> AgentThread {
            AgentThread(provider: p, sessionID: id, title: title, cwd: agentHome + cwd, updatedAt: now.addingTimeInterval(-minutesAgo * 60),
                        file: URL(fileURLWithPath: "/dev/null"), origin: origin)
        }
        // The newest Claude thread was created in the Claude app (it reopens there), the rest in a terminal.
        return [
            t(.claude, "c1", "Checkout form: move validation into server actions", "/code/acme/web", 25, .desktop),
            t(.codex, "x1", "Rate limiter for token refresh", "/code/acme/api", 70),
            t(.claude, "c2", "Fix flaky date-picker test on CI", "/code/acme/web", 190),
            t(.claude, "c3", "Postgres 17 upgrade plan for staging", "/code/acme/infra", 60 * 22),
            t(.codex, "x2", "Storybook upgrade, broken stories", "/code/acme/web/packages/ui", 60 * 30),
            t(.claude, "c4", "Invoice worker queues", "/code/acme/api", 60 * 24 * 3),
            t(.codex, "x3", "Docs: data retention defaults", "/code/acme/docs", 60 * 24 * 9),
        ]
    }
}

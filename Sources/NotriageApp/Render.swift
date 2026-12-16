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
/// Renders the panel with demo data (or live data with --live) offscreen to a PNG (2x), so the look can be checked without a screen.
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
            model = DemoData.makeModel(settings: settings, insights: source)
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
        // --snoozing N: N times Right; a negative N is Left instead (--snoozing -1: done pending). --done-pending: the same as -1.
        if let n = value("--snoozing").flatMap(Int.init) {
            for _ in 0..<abs(n) { model.handle(n < 0 ? .left : .right) }
        }
        if args.contains("--done-pending") { model.handle(.left) }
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
        let view = PanelView(model: model, scrolls: false)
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
    @MainActor static func makeModel(settings: Settings = Settings(), insights: InsightsSource = DemoInsightsSource(),
                                     overrules: OverruleStore = InMemoryOverruleStore()) -> PanelModel {
        let store = InMemoryStore()
        for s in states { try? store.put(s) }
        return PanelModel(source: DemoDataSource(), store: store, hide: demoHide, settings: settings, clock: { now },
                          insights: insights, overrules: overrules)
    }

    /// The demo behaves as if a provider were chosen (its settings live in memory).
    static var aiSettings: Settings {
        var s = Settings()
        s.ai.provider = .claudeCLI
        return s
    }
}

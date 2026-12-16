import Foundation
import NotriageCore

/// `--selfcheck`, event order: newest first (the default) is oldest first turned over within each part, with the
/// "New since" divider below the new events and "N earlier events" last; the same groups and counts either way, and
/// the keys do the same.
extension SelfCheck {
    static func eventOrder() {
        let cal = Calendar.current
        let me = DemoData.viewer
        func t(_ minutes: Int) -> Date { cal.date(byAdding: .minute, value: -minutes, to: DemoData.now)! }
        func ev(_ id: String, _ actor: String, _ ago: Int) -> TimelineEvent {
            TimelineEvent(id: id, kind: .comment, actor: actor, at: t(ago), body: "text \(id)")
        }
        let item = { (n: Int) in Item(repo: "q/r", number: n, title: "Q\(n)", url: "https://github.com/q/r/pull/\(n)", author: "x",
                                      updatedAt: t(1), requestedUsers: [me], reviewRequests: [ReviewRequest(user: me, at: t(500))]) }
        let snap = Snapshot(viewer: me, items: (1...3).map(item), mentions: [], teamMembers: [:], fetchedAt: DemoData.now)
        let tl: [String: [TimelineEvent]] = [
            // done 50 min ago: 5 events before it (two own in a row), 8 after (two own in a row): 7 rows, the latest 3 kept
            "q/r#1": [ev("f100", "f", 100), ev("m95", me, 95), ev("m90", me, 90), ev("f80", "f", 80), ev("f70", "f", 70),
                      ev("g45", "g", 45), ev("g40", "g", 40), ev("g35", "g", 35), ev("g30", "g", 30), ev("g25", "g", 25),
                      ev("m20", me, 20), ev("m15", me, 15), ev("g10", "g", 10)],
            // never done, 10 events: the latest 3 and "7 earlier events"
            "q/r#2": stride(from: 100, through: 10, by: -10).map { ev("h\($0)", "h", $0) },
            // done 50 min ago, nothing after: the earlier row alone
            "q/r#3": [ev("k100", "k", 100), ev("k90", "k", 90), ev("k80", "k", 80)],
        ]
        let store = InMemoryStore()
        for n in [1, 3] { try? store.put(ItemState(key: "q/r#\(n)", doneAt: t(50))) }
        // Done entries come back by updatedAt (no timelines in the hide rule), so #3 is shown too.
        let m = PanelModel(source: DemoDataSource(), store: store, hide: { tabs, snap, states, now, settings, _ in demoHide(tabs, snap, states, now, settings, [:]) },
                           clock: { DemoData.now })
        m.apply(PanelData(snapshot: snap, timelines: tl))
        m.panelDidOpen()
        check(m.settings.timeline.eventOrder == .newestFirst, "default: newest first")
        func entry(_ n: Int) -> Entry? { TriageTab.allCases.flatMap { m.entries($0) }.first { $0.key == "q/r#\(n)" } }
        guard let e1 = entry(1), let e2 = entry(2), let e3 = entry(3) else { check(false, "event order entries visible"); return }
        func order(_ o: Settings.EventOrder) { var s = m.settings; s.timeline.eventOrder = o; m.updateSettings(s) }
        func expand(_ e: Entry, _ open: Bool) {
            m.selectTab(TriageTab.allCases.first { tab in m.entries(tab).contains { $0.key == e.key } }!)
            m.select(e.key)
            if m.ui.expanded.contains(e.key) != open { m.handle(.space) }
        }
        // The timeline as drawn: rows by id ("~" dimmed), "earlier N", own lines with their events, "|" the divider.
        func layout(_ x: EntryTimeline) -> [String] {
            x.sections.flatMap { section -> [String] in
                switch section {
                case .divider: return ["|"]
                case .rows(let rows, let dimmed):
                    return rows.map { r in
                        switch r {
                        case .event(let e): return (dimmed ? "~" : "") + e.id
                        case .own(let l): return (dimmed ? "~" : "") + "own(" + l.events.map(\.id).joined(separator: ",") + ")"
                        case .earlier(let n, _): return "earlier \(n)"
                        }
                    }
                }
            }
        }
        func ownTexts(_ x: EntryTimeline) -> [String] {
            (x.above + x.rows).compactMap { if case .own(let l) = $0 { return l.text } else { return nil } }
        }
        func labels(_ x: EntryTimeline) -> [String] {
            (x.above + x.rows).compactMap { if case .earlier(_, let label) = $0 { return label } else { return nil } }
        }

        // Newest first, collapsed: new events newest to oldest, their "earlier" row, the divider, the done part's row last.
        var x = m.timeline(for: e1)
        check(x.order == .newestFirst && layout(x) == ["g10", "own(m20,m15)", "g25", "earlier 4", "|", "earlier 5"],
              "newest first, done before: new events, earlier row, divider below, earlier row last \(layout(x))")
        check(ownTexts(x) == ["You commented · 2"], "newest first: own line merged as oldest first")
        x = m.timeline(for: e2)
        check(layout(x) == ["h10", "h20", "h30", "earlier 7"] && x.since == nil, "newest first, never done: latest on top, earlier row last \(layout(x))")
        x = m.timeline(for: e3)
        check(layout(x) == ["earlier 3"] && x.since == nil, "newest first, nothing new: the earlier row alone")

        // Newest first, expanded: the hidden events take the rows' place, still newest to oldest; the dimmed part below the divider.
        expand(e1, true)
        x = m.timeline(for: e1)
        check(layout(x) == ["g10", "own(m20,m15)", "g25", "g30", "g35", "g40", "g45", "|", "~f70", "~f80", "~own(m95,m90)", "~f100"],
              "newest first, expanded: everything newest to oldest, the done part dimmed below the divider \(layout(x))")
        check(ownTexts(x) == ["You commented · 2", "You commented · 2"], "newest first, expanded: both own lines merged")
        expand(e2, true)
        check(layout(m.timeline(for: e2)) == stride(from: 10, through: 100, by: 10).map { "h\($0)" }, "newest first, never done, expanded")
        expand(e3, true)
        check(layout(m.timeline(for: e3)) == ["~k80", "~k90", "~k100"], "newest first, nothing new, expanded")

        // Oldest first: as before the setting, and newest first is exactly it turned over within each part.
        var newest: [String: (EntryTimeline, EntryTimeline)] = [:]
        for e in [e1, e2, e3] { expand(e, false); let shut = m.timeline(for: e); expand(e, true); newest[e.key] = (shut, m.timeline(for: e)) }
        order(.oldestFirst)
        for e in [e1, e2, e3] { expand(e, false) }
        x = m.timeline(for: e1)
        check(x.order == .oldestFirst && layout(x) == ["earlier 5", "|", "earlier 4", "g25", "own(m20,m15)", "g10"],
              "oldest first, done before: as before \(layout(x))")
        check(layout(m.timeline(for: e2)) == ["earlier 7", "h30", "h20", "h10"], "oldest first, never done: as before")
        expand(e1, true)
        x = m.timeline(for: e1)
        check(layout(x) == ["~f100", "~own(m95,m90)", "~f80", "~f70", "|", "g45", "g40", "g35", "g30", "g25", "own(m20,m15)", "g10"],
              "oldest first, expanded: as before \(layout(x))")
        for e in [e1, e2, e3] {
            guard let (nShut, nOpen) = newest[e.key] else { continue }
            expand(e, false)
            let oShut = m.timeline(for: e)
            expand(e, true)
            let oOpen = m.timeline(for: e)
            for (n, o, what) in [(nShut, oShut, "collapsed"), (nOpen, oOpen, "expanded")] {
                check(n.rows.map(\.id) == o.rows.reversed().map(\.id) && n.above.map(\.id) == o.above.reversed().map(\.id)
                      && n.since == o.since && n.collapsible == o.collapsible && n.aiSummary == o.aiSummary,
                      "\(e.key) \(what): newest first is oldest first turned over within each part")
                check(ownTexts(n).sorted() == ownTexts(o).sorted() && labels(n).sorted() == labels(o).sorted(),
                      "\(e.key) \(what): same own lines and earlier-row counts and labels either way")
            }
        }

        // The setting applies at once, and the keys are per entry: the same moves and toggles in both orders.
        func keys(_ o: Settings.EventOrder) -> [String] {
            order(o)
            m.ui.expanded = []
            m.selectTab(.direct)
            var out: [String] = []
            for tab in TriageTab.allCases where !m.entries(tab).isEmpty {
                m.selectTab(tab)
                for k: KeyAction in [.down, .down, .space, .up, .space, .space, .down] {
                    m.handle(k)
                    out.append("\(tab) \(m.ui.selected ?? "-") \(m.ui.expanded.sorted()) \(m.selectedIsCollapsible)")
                }
            }
            return out
        }
        let oldKeys = keys(.oldestFirst), newKeys = keys(.newestFirst)
        check(!oldKeys.isEmpty && oldKeys == newKeys, "keyboard: the same selection and expand state in both orders")
        check(SettingsUI.eventOrderChoices.map(\.value) == Settings.EventOrder.allCases
              && SettingsUI.eventOrderChoices.map(\.label) == ["Newest first", "Oldest first"], "settings: event order choices")
    }
}

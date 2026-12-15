import Foundation
import NotriageCore

/// `--selfcheck`: exercises the key mapping, the pure key reducer and the model's state writes with demo data.
@MainActor
enum SelfCheck {
    private static var failures = 0
    private static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok { failures += 1; print("FAIL (line \(line)): \(what)") }
    }

    static func run() -> Bool {
        failures = 0
        keyMapping()
        reducer()
        model()
        bulkDone()
        print(failures == 0 ? "selfcheck: all passed" : "selfcheck: \(failures) failed")
        return failures == 0
    }

    private static func keyMapping() {
        func k(_ code: UInt16, _ ch: String? = nil, cmd: Bool = false, ctrl: Bool = false, opt: Bool = false, shift: Bool = false) -> KeyAction? {
            KeyAction.from(keyCode: code, characters: ch, command: cmd, control: ctrl, option: opt, shift: shift)
        }
        check(k(125) == .down && k(126) == .up && k(124) == .right && k(123) == .left, "arrows")
        check(k(38, "j") == .down && k(40, "k") == .up, "j/k")
        check(k(48, "\t") == .nextTab && k(48, "\t", shift: true) == .prevTab, "tab / shift-tab")
        check(k(36, "\r") == .enter && k(53) == .escape && k(51) == .delete && k(117) == .delete && k(49, " ") == .space, "enter esc delete space")
        check(k(6, "z", cmd: true) == .undo, "cmd-z")
        check(k(6, "z", cmd: true, shift: true) == .undo && k(125, nil, ctrl: true) == nil && k(38, "j", opt: true) == nil, "modifiers")
        check(k(51, shift: true) == .doneTab && k(117, shift: true) == .doneTab, "shift-backspace / shift-delete: tab done")
        check(k(51, cmd: true, shift: true) == .doneAll && k(117, cmd: true, shift: true) == .doneAll, "cmd-shift-backspace: everything done")
        check(k(51, cmd: true) == nil && k(51, opt: true, shift: true) == nil && k(51, ctrl: true, shift: true) == nil, "other backspace combinations are not ours")
    }

    private static func reducer() {
        let ctx = NavContext(entries: [.direct: ["a", "b"], .team: ["c"], .mine: [], .assigned: [], .mention: ["m"]], optionCount: 3, collapsible: ["b"])
        var s = KeyReducer.normalized(UIState(), ctx)
        check(s.selected == "a", "first entry selected")
        var e: Effect?
        (s, e) = KeyReducer.reduce(s, .down, ctx); check(s.selected == "b" && e == nil, "down")
        (s, _) = KeyReducer.reduce(s, .down, ctx); check(s.selected == "b", "down stops at the end")
        (s, _) = KeyReducer.reduce(s, .up, ctx); check(s.selected == "a", "up")
        // snooze steps
        (s, _) = KeyReducer.reduce(s, .right, ctx); check(s.snoozeStep == 1, "right starts snooze")
        for _ in 0..<5 { (s, _) = KeyReducer.reduce(s, .right, ctx) }
        check(s.snoozeStep == 3, "right stops at the last option")
        (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.snoozeStep == 2, "left steps back")
        (s, e) = KeyReducer.reduce(s, .escape, ctx); check(s.snoozeStep == 0 && e == nil, "esc cancels snooze")
        (s, e) = KeyReducer.reduce(s, .escape, ctx); check(e == .close, "esc closes when no snooze")
        (s, _) = KeyReducer.reduce(s, .right, ctx)
        (s, _) = KeyReducer.reduce(s, .down, ctx); check(s.snoozeStep == 0 && s.selected == "b", "moving cancels snooze")
        (s, _) = KeyReducer.reduce(s, .up, ctx)
        (s, _) = KeyReducer.reduce(s, .right, ctx); (s, _) = KeyReducer.reduce(s, .right, ctx)
        (s, e) = KeyReducer.reduce(s, .enter, ctx)
        check(e == .snooze("a", 1) && s.selected == "b" && s.snoozeStep == 0, "enter confirms the second option, selection moves on")
        (s, e) = KeyReducer.reduce(s, .enter, ctx); check(e == .open("b"), "enter opens without snooze")
        (s, e) = KeyReducer.reduce(s, .space, ctx); check(s.expanded == ["b"] && e == nil, "space expands")
        (s, _) = KeyReducer.reduce(s, .space, ctx); check(s.expanded.isEmpty, "space collapses")
        (s, e) = KeyReducer.reduce(s, .delete, ctx); check(e == .done("b") && s.selected == "a", "done on the last entry selects the previous one")
        (s, _) = KeyReducer.reduce(s, .nextTab, ctx); check(s.tab == .team && s.selected == "c", "tab")
        (s, _) = KeyReducer.reduce(s, .nextTab, ctx); check(s.tab == .mine && s.selected == nil, "tab to an empty tab")
        (s, e) = KeyReducer.reduce(s, .delete, ctx); check(e == nil, "done with nothing selected does nothing")
        (s, _) = KeyReducer.reduce(s, .right, ctx); check(s.snoozeStep == 0, "no snooze without selection")
        (s, _) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .prevTab, ctx); check(s.tab == .mention && s.selected == "m", "shift-tab wraps")
        let noOptions = NavContext(entries: ctx.entries, optionCount: 0, collapsible: [])
        (s, _) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .right, noOptions); check(s.snoozeStep == 0, "no options, no snooze")
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", snoozeStep: 2), .undo, ctx); check(e == .undo && s.snoozeStep == 0, "undo")
        // bulk done
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "b"), .doneTab, ctx)
        check(e == .doneBatch(["a", "b"], allTabs: false) && s.tab == .direct && s.selected == nil, "shift-backspace: the active tab's entries")
        (s, e) = KeyReducer.reduce(UIState(tab: .team, selected: "c"), .doneAll, ctx)
        check(e == .doneBatch(["a", "b", "c", "m"], allTabs: true) && s.selected == nil, "cmd-shift-backspace: every tab's entries, in tab order")
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", snoozeStep: 1), .doneTab, ctx)
        check(e == nil && s.snoozeStep == 1 && s.selected == "a", "tab done ignored while snoozing")
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", snoozeStep: 2), .doneAll, ctx)
        check(e == nil && s.snoozeStep == 2, "everything done ignored while snoozing")
        (_, e) = KeyReducer.reduce(UIState(tab: .mine), .doneTab, ctx); check(e == nil, "tab done on an empty tab does nothing")
        let empty = NavContext(entries: [:], optionCount: 3, collapsible: [])
        (_, e) = KeyReducer.reduce(UIState(), .doneAll, empty); check(e == nil, "everything done with nothing visible does nothing")
        let dup = NavContext(entries: [.direct: ["a"], .mention: ["a", "m"]], optionCount: 0, collapsible: [])
        check(KeyReducer.allKeys(dup) == ["a", "m"], "a key in two tabs counts once")
    }

    /// Equal states, where a row with all fields nil counts as no row (as State.swift defines).
    private static func same(_ a: [String: ItemState], _ b: [String: ItemState]) -> Bool {
        Set(a.keys).union(b.keys).allSatisfy { (a[$0] ?? ItemState(key: $0)) == (b[$0] ?? ItemState(key: $0)) }
    }

    private static func bulkDone() {
        // pure helpers
        check(PanelModel.batchToast(count: 5, allTabs: false) == "5 marked done", "toast text")
        check(PanelModel.batchToast(count: 1, allTabs: false) == "1 marked done", "toast text, singular")
        check(PanelModel.batchToast(count: 12, allTabs: true) == "12 marked done in all tabs", "toast text, all tabs")
        check(!PanelModel.showsTabDoneHint(count: 0, snoozeStep: 0) && !PanelModel.showsTabDoneHint(count: 1, snoozeStep: 0), "no hint under 2 entries")
        check(PanelModel.showsTabDoneHint(count: 2, snoozeStep: 0) && !PanelModel.showsTabDoneHint(count: 5, snoozeStep: 1), "hint from 2 entries, not while snoozing")
        let cal = Calendar.current
        let n = DemoData.now
        check(PanelModel.wakeLabel(cal.date(bySettingHour: 16, minute: 0, second: 0, of: n)!, now: n) == "Today 16:00", "wake label today")
        check(PanelModel.wakeLabel(cal.date(byAdding: .day, value: 1, to: cal.date(bySettingHour: 9, minute: 0, second: 0, of: n)!)!, now: n) == "Tomorrow 9:00", "wake label tomorrow")

        let unloaded = DemoData.makeModel()
        check(!unloaded.isAllClear, "no all-done state before data arrives")

        let m = DemoData.makeModel()
        var counts: [Int] = []
        m.onCountChange = { counts.append($0) }
        m.apply(DemoData.panelData)
        m.panelDidOpen()
        check(!m.isAllClear && m.showsTabDoneHint, "demo: not all clear, hint shown (2 entries)")

        // guard while snoozing
        let start = m.states
        m.handle(.right)
        m.handle(.doneTab); m.handle(.doneAll)
        check(m.states == start && m.ui.snoozeStep == 1 && !m.showsTabDoneHint, "bulk done does nothing while snoozing")
        m.handle(.escape)

        // tab done: exactly the active tab's visible entries, selection and tab come back with one undo
        m.handle(.down)
        let selBefore = m.ui.selected
        let directKeys = m.entries(.direct).map(\.key)
        m.handle(.doneTab)
        check(directKeys.count == 2 && directKeys.allSatisfy { m.states[$0]?.doneAt == DemoData.now }, "tab done writes doneAt for the tab's entries")
        check(m.states.filter { !directKeys.contains($0.key) } == start.filter { !directKeys.contains($0.key) }, "tab done leaves other entries alone")
        check(m.entries(.direct).isEmpty && m.totalCount == 10 && !m.isAllClear, "tab empty, others not: per-tab empty state")
        check(m.toast?.text == "2 marked done" && m.toast?.canUndo == true, "tab done toast")
        m.handle(.doneTab)
        check(m.toast?.text == "2 marked done", "tab done on the now empty tab does nothing")
        m.handle(.undo)
        check(m.states == start, "one undo restores every state of the batch")
        check(m.ui.tab == .direct && m.ui.selected == selBefore && selBefore == "acme/api#902", "undo restores tab and selection")
        check(m.toast?.text == "2 restored" && !m.canUndo, "undo toast, one step only")

        // a snoozed entry is not visible, so it stays out of the batch and gives the "Next:" line
        let snoozedKey = m.ui.selected ?? ""
        m.handle(.right); m.handle(.right); m.handle(.enter)
        check(m.states[snoozedKey]?.snoozedUntil != nil, "snoozed \(snoozedKey)")
        let wake = m.states[snoozedKey]?.snoozedUntil
        m.selectTab(.team); m.handle(.down)
        let teamSel = m.ui.selected
        let beforeAll = m.states
        let visible = TriageTab.allCases.flatMap { m.entries($0).map(\.key) }
        m.handle(.doneAll)
        check(visible.count == 11 && visible.allSatisfy { m.states[$0]?.doneAt == DemoData.now }, "everything done writes doneAt for every visible entry")
        check(m.states[snoozedKey] == beforeAll[snoozedKey], "a snoozed entry is not marked done")
        check(m.totalCount == 0 && m.isAllClear && counts.last == 0, "all clear: global state, menu bar count 0")
        check(m.toast?.text == "11 marked done in all tabs", "everything done toast")
        check(wake != nil && m.nextWake == wake && m.nextWakeLine == "Next: \(PanelModel.wakeLabel(wake!, now: DemoData.now))", "next wake line")
        m.handle(.undo)
        check(same(m.states, beforeAll) && m.totalCount == 11, "one undo restores everything")
        check(m.ui.tab == .team && m.ui.selected == teamSel && teamSel != nil, "undo restores the tab and selection of before")
        check(!m.isAllClear, "not all clear after undo")
        m.handle(.undo)
        check(same(m.states, start), "the snooze is the next undo step")

        // the menu items: same path, with the panel closed the tab is the one the panel would open on
        m.panelDidClose()
        let seen = m.states
        m.selectTab(.mine)
        let mine = m.entries(.mine).map(\.key)
        m.markDone(allTabs: false)
        check(mine.allSatisfy { m.states[$0]?.doneAt != nil } && m.entries(.direct).count == 2, "menu: mark tab done")
        m.markDone(allTabs: true)
        check(m.isAllClear && m.nextWake == nil, "menu: mark everything done; nothing snoozed, no next line")
        m.handle(.undo); m.handle(.undo)
        check(same(m.states, seen), "menu batches undo too")
    }

    private static func model() {
        let m = DemoData.makeModel()
        var opened: [String] = []
        var closed = 0
        m.onOpenURL = { opened.append($0) }
        m.onClose = { closed += 1 }
        m.apply(DemoData.panelData)
        m.panelDidOpen()
        let counts = TriageTab.allCases.map { m.entries($0).count }
        check(counts == [2, 3, 3, 2, 2], "demo tab counts \(counts)")
        check(m.ui.tab == .direct && m.ui.selected == "acme/web#1482", "initial selection")
        check(m.timeline(for: m.entries(.direct)[0]).since?.hasPrefix("New since") == true, "since divider")
        let long = m.timeline(for: m.entries(.direct)[1])
        check(long.collapsible && long.rows.count == 4, "long thread collapses to an earlier row + 3")

        // done + undo restores the previous state
        let before = m.states["acme/web#1482"]
        m.handle(.delete)
        check(m.entries(.direct).count == 1 && m.states["acme/web#1482"]?.doneAt != nil, "done hides and writes doneAt")
        check(m.toast?.text == "Marked done" && m.toast?.canUndo == true, "done toast")
        check(m.ui.selected == "acme/api#902", "selection moves on after done")
        m.handle(.undo)
        check(m.entries(.direct).count == 2 && m.states["acme/web#1482"] == before && m.ui.selected == "acme/web#1482", "undo restores")

        // snooze
        m.handle(.right); m.handle(.right)
        check(m.ui.snoozeStep == 2 && m.toast == nil, "two steps of snooze")
        let pick = m.options[1]
        m.handle(.enter)
        let s = m.states["acme/web#1482"]
        check(s?.snoozedUntil == pick.until && s?.snoozedAt == DemoData.now && s?.lastSeenAt == before?.lastSeenAt, "snooze writes until/at")
        check(m.toast?.text == "Snoozed until \(inSentence(pick.label))", "snooze toast")
        m.handle(.undo)
        check(m.states["acme/web#1482"] == before, "undo snooze")

        // checksWhenSnoozed for a failing PR of yours
        m.selectTab(.mine)
        m.select("acme/web#1475")
        m.handle(.right); m.handle(.enter)
        check(m.states["acme/web#1475"]?.checksWhenSnoozed == .failure, "checksWhenSnoozed")

        // open, close, lastSeenAt
        m.selectTab(.direct)
        m.handle(.enter)
        check(opened == ["https://github.com/acme/web/pull/1482"], "open url")
        m.handle(.escape)
        check(closed == 1, "esc closes")
        m.panelDidClose()
        check(m.states["acme/api#902"]?.lastSeenAt == DemoData.now && m.states["acme/api#897"]?.lastSeenAt == DemoData.now, "close marks shown tabs seen")
        check(m.states["acme/web#1490"]?.lastSeenAt == nil, "tabs not shown stay unseen")
        check(m.timeline(for: m.entries(.direct)[0]).rows.isEmpty, "nothing new after close")
    }
}

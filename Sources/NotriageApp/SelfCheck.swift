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

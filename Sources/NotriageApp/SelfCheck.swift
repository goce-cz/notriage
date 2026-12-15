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
        slideReducer()
        slideAxis()
        swipe()
        gestureModel()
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
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: 2), .undo, ctx); check(e == .undo && s.snoozeStep == 0, "undo")
        // bulk done
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "b"), .doneTab, ctx)
        check(e == .doneBatch(["a", "b"], allTabs: false) && s.tab == .direct && s.selected == nil, "shift-backspace: the active tab's entries")
        (s, e) = KeyReducer.reduce(UIState(tab: .team, selected: "c"), .doneAll, ctx)
        check(e == .doneBatch(["a", "b", "c", "m"], allTabs: true) && s.selected == nil, "cmd-shift-backspace: every tab's entries, in tab order")
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: 1), .doneTab, ctx)
        check(e == nil && s.snoozeStep == 1 && s.selected == "a", "tab done ignored while snoozing")
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: 2), .doneAll, ctx)
        check(e == nil && s.snoozeStep == 2, "everything done ignored while snoozing")
        (_, e) = KeyReducer.reduce(UIState(tab: .mine), .doneTab, ctx); check(e == nil, "tab done on an empty tab does nothing")
        let empty = NavContext(entries: [:], optionCount: 3, collapsible: [])
        (_, e) = KeyReducer.reduce(UIState(), .doneAll, empty); check(e == nil, "everything done with nothing visible does nothing")
        let dup = NavContext(entries: [.direct: ["a"], .mention: ["a", "m"]], optionCount: 0, collapsible: [])
        check(KeyReducer.allKeys(dup) == ["a", "m"], "a key in two tabs counts once")
    }

    /// The signed slide axis in the reducer: ... done <- rest -> option 1 -> option 2 ...
    private static func slideReducer() {
        let ctx = NavContext(entries: [.direct: ["a", "b"], .team: ["c"], .mine: [], .assigned: [], .mention: ["m"]], optionCount: 3, collapsible: [])
        var s = UIState(tab: .direct, selected: "a")
        var e: Effect?
        (s, e) = KeyReducer.reduce(s, .left, ctx); check(s.slide == -1 && s.isDonePending && s.snoozeStep == 0 && e == nil, "left at rest: done pending")
        (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.slide == -1, "left stays at done")
        (s, _) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 0, "right from done: back to rest")
        (s, _) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 1, "right again: first option")
        (s, _) = KeyReducer.reduce(s, .right, ctx); (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.slide == 1, "left from option 2: option 1")
        (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.slide == 0, "left from the first option: rest")
        (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.slide == -1, "a further left: done pending")
        (s, e) = KeyReducer.reduce(s, .escape, ctx); check(s.slide == 0 && e == nil, "esc at done: rest, panel stays")
        (s, _) = KeyReducer.reduce(s, .left, ctx)
        (s, e) = KeyReducer.reduce(s, .enter, ctx)
        check(e == .done("a") && s.selected == "b" && s.slide == 0, "enter at done: done, selection moves on")
        (s, _) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: -1), .down, ctx); check(s.slide == 0 && s.selected == "b", "moving cancels done pending")
        (s, _) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: -1), .nextTab, ctx); check(s.slide == 0 && s.tab == .team, "tab cancels done pending")
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: -1), .doneTab, ctx); check(e == nil && s.slide == -1, "tab done ignored while done pending")
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: -1), .delete, ctx); check(e == .done("a") && s.slide == 0, "backspace while done pending: done")
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .delete, ctx); check(e == .done("a"), "backspace at rest: done right away")
        (s, _) = KeyReducer.reduce(UIState(tab: .mine), .left, ctx); check(s.slide == 0, "no done pending without selection")
        let noOptions = NavContext(entries: ctx.entries, optionCount: 0, collapsible: [])
        (s, _) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .left, noOptions); check(s.slide == -1, "done pending without snooze options")
        (s, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: -1), .undo, ctx); check(e == .undo && s.slide == 0, "undo resets the slide")
        // release (drag or swipe let go) and double click
        (s, e) = KeyReducer.release(UIState(tab: .direct, selected: "a"), at: 2, ctx); check(e == .snooze("a", 1) && s.selected == "b" && s.slide == 0, "release at option 2: that snooze")
        (s, e) = KeyReducer.release(UIState(tab: .direct, selected: "b"), at: -1, ctx); check(e == .done("b") && s.selected == "a", "release at done: done")
        (s, e) = KeyReducer.release(UIState(tab: .direct, selected: "a", slide: 2), at: 0, ctx); check(e == nil && s.slide == 0 && s.selected == "a", "release under the first step: rest, nothing")
        (_, e) = KeyReducer.release(UIState(tab: .direct, selected: "a"), at: 9, ctx); check(e == .snooze("a", 2), "release past the last option: the last option")
        (_, e) = KeyReducer.release(UIState(tab: .direct, selected: "a"), at: -4, ctx); check(e == .done("a"), "release past done: done")
        (s, e) = KeyReducer.doubleClick(UIState(tab: .direct, selected: "a", slide: 2), on: "b", ctx)
        check(e == .open("b") && s.selected == "b" && s.slide == 0, "double click: select and open")
        (_, e) = KeyReducer.doubleClick(UIState(tab: .direct, selected: "a"), on: "c", ctx); check(e == nil, "double click on an entry of another tab does nothing")
    }

    /// Drag distance to slide position, card position, axis lock and the double-click rule.
    private static func slideAxis() {
        let w = SlideAxis.step, lead = SlideAxis.lead
        check(SlideAxis.offset(forSlide: 0) == 0 && SlideAxis.offset(forSlide: 1) == w + lead && SlideAxis.offset(forSlide: 2) == 2 * w + lead
              && SlideAxis.offset(forSlide: -1) == -(w + lead), "rest offsets")
        check(SlideAxis.offset(forSlide: 2) == 2 * Metrics.snoozeLabelWidth + 6, "the keyboard nudge (step * label width + 6)")
        for n in -1...3 { check(SlideAxis.slide(forOffset: SlideAxis.offset(forSlide: n), optionCount: 3) == n, "a drag to the rest offset of \(n) is at \(n)") }
        check(SlideAxis.slide(forOffset: w + lead - 0.5, optionCount: 3) == 0 && SlideAxis.slide(forOffset: -(w + lead) + 0.5, optionCount: 3) == 0, "under the first step: rest")
        check(SlideAxis.slide(forOffset: 2 * w + lead - 0.5, optionCount: 3) == 1, "between steps: the step reached")
        check(SlideAxis.slide(forOffset: 900, optionCount: 3) == 3 && SlideAxis.slide(forOffset: -900, optionCount: 3) == -1, "clamped at both ends")
        check(SlideAxis.slide(forOffset: 900, optionCount: 0) == 0, "no options: no snooze by drag")
        let high = SlideAxis.offset(forSlide: 3), low = SlideAxis.offset(forSlide: -1)
        check(SlideAxis.visualOffset(forOffset: 40, optionCount: 3) == 40 && SlideAxis.visualOffset(forOffset: -12, optionCount: 3) == -12, "1:1 inside the range")
        let past = [10, 40, 200, 2000].map { SlideAxis.visualOffset(forOffset: high + $0, optionCount: 3) }
        check(zip(past, past.dropFirst()).allSatisfy { $0 < $1 } && past.allSatisfy { $0 > high && $0 < high + w }, "resistance past the last option, less than one step")
        check(past[0] - high < 10, "resisted travel is less than the pointer's")
        let before = SlideAxis.visualOffset(forOffset: low - 300, optionCount: 3)
        check(before < low && before > low - w, "resistance past done")
        check(SlideAxis.axis(3, 0) == .undecided && SlideAxis.axis(10, 2) == .horizontal && SlideAxis.axis(-10, 3) == .horizontal, "axis: horizontal")
        check(SlideAxis.axis(2, 10) == .vertical && SlideAxis.axis(6, 5) == .vertical, "axis: vertical or diagonal is not ours")
        check(DoubleClick.opensEntry(clickCount: 2, secondsSinceLinkOpened: nil) && !DoubleClick.opensEntry(clickCount: 1, secondsSinceLinkOpened: nil), "double click opens, single does not")
        check(!DoubleClick.opensEntry(clickCount: 2, secondsSinceLinkOpened: 0.2) && DoubleClick.opensEntry(clickCount: 2, secondsSinceLinkOpened: 5), "not right after a link was opened")
        check(!DoubleClick.opensEntry(clickCount: 3, secondsSinceLinkOpened: nil), "a triple click does not open twice")
    }

    private static func swipe() {
        var t = SwipeTracker()
        check(t.feed(phase: .began, momentum: false, dx: 2, dy: 0, canStart: true) == .pass, "swipe: too short to tell")
        check(t.feed(phase: .changed, momentum: false, dx: 6, dy: 1, canStart: false) == .begin(8), "swipe: horizontal begins")
        check(t.feed(phase: .changed, momentum: false, dx: 20, dy: 9, canStart: false) == .move(28) && t.isDragging, "swipe: moves, dy ignored once horizontal")
        check(t.feed(phase: .ended, momentum: false, dx: 0, dy: 0, canStart: false) == .end(28), "swipe: ends at the total")
        check(t.feed(phase: .other, momentum: true, dx: 30, dy: 0, canStart: false) == .consume, "swipe: its momentum is swallowed")
        check(t.feed(phase: .began, momentum: false, dx: 0, dy: 10, canStart: true) == .pass, "vertical scroll passes")
        check(t.feed(phase: .changed, momentum: false, dx: 30, dy: 0, canStart: true) == .pass, "a scroll that started vertical stays the list's")
        check(t.feed(phase: .ended, momentum: false, dx: 0, dy: 0, canStart: true) == .pass, "and ends the list's")
        check(t.feed(phase: .other, momentum: true, dx: 0, dy: 20, canStart: false) == .pass, "its momentum is the list's")
        check(t.feed(phase: .began, momentum: false, dx: 20, dy: 0, canStart: false) == .pass, "not over an entry (or over a code block): passes")
        check(t.feed(phase: .changed, momentum: false, dx: 20, dy: 0, canStart: true) == .pass, "and stays passing")
        _ = t.feed(phase: .ended, momentum: false, dx: 0, dy: 0, canStart: false)
        check(t.feed(phase: .began, momentum: false, dx: -10, dy: 0, canStart: true) == .begin(-10), "a left swipe begins at once")
        t.abandon()
        check(t.feed(phase: .changed, momentum: false, dx: -10, dy: 0, canStart: false) == .consume, "after esc the rest of the swipe is swallowed")
        check(t.feed(phase: .ended, momentum: false, dx: 0, dy: 0, canStart: false) == .consume, "and its end does nothing")
        check(t.feed(phase: .cancelled, momentum: false, dx: 0, dy: 0, canStart: false) == .pass, "idle again")
        var c = SwipeTracker()
        _ = c.feed(phase: .began, momentum: false, dx: 12, dy: 0, canStart: true)
        check(c.feed(phase: .cancelled, momentum: false, dx: 0, dy: 0, canStart: false) == .cancel, "a cancelled swipe cancels")
    }

    /// The model's side: done pending by key, drags, double click.
    private static func gestureModel() {
        let m = DemoData.makeModel()
        var opened: [String] = []
        var closed = 0
        m.onOpenURL = { opened.append($0) }
        m.onClose = { closed += 1 }
        m.apply(DemoData.panelData)
        m.panelDidOpen()
        let first = "acme/web#1482", second = "acme/api#902"
        let start = m.states

        // Left, Enter: marked done with toast and undo
        m.handle(.left)
        check(m.ui.isDonePending && !m.showsTabDoneHint && m.cardOffset(first) == SlideAxis.offset(forSlide: -1), "left: done pending, card nudged left")
        m.handle(.enter)
        check(m.states[first]?.doneAt == DemoData.now && m.entries(.direct).count == 1, "enter at done writes doneAt and hides")
        check(m.toast?.text == "Marked done" && m.toast?.canUndo == true && m.ui.selected == second, "done toast offers undo")
        m.handle(.undo)
        check(m.states == start && m.ui.selected == first, "undo restores")
        m.handle(.left); m.handle(.escape)
        check(m.ui.slide == 0 && closed == 0, "esc at done pending does not close")
        m.handle(.left); m.select(second)
        check(m.ui.slide == 0 && m.ui.selected == second, "clicking another entry cancels done pending")
        m.select(first)

        // drag right to the second option and let go: that snooze
        m.dragBegan(second)
        check(m.ui.selected == second && m.isDragging(second), "dragging selects")
        m.dragChanged(second, translation: 60)
        check(m.ui.slide == 2 && m.cardOffset(second) == 60, "mid drag: at option 2, card 1:1")
        m.dragChanged(second, translation: 500)
        check(m.ui.slide == m.options.count && m.cardOffset(second) < SlideAxis.offset(forSlide: m.options.count) + SlideAxis.step, "past the last option: resisted")
        m.dragChanged(second, translation: 60)
        let pick = m.options[1]
        m.dragEnded(second, translation: 60)
        check(m.drag == nil && m.states[second]?.snoozedUntil == pick.until && m.toast?.text == "Snoozed until \(inSentence(pick.label))", "release at option 2 snoozes")
        m.handle(.undo)
        check(m.states == start, "undo drag snooze")

        // drag left past the done step: done
        m.dragBegan(first); m.dragChanged(first, translation: -45)
        check(m.ui.slide == -1, "drag left: done pending")
        m.dragEnded(first, translation: -45)
        check(m.states[first]?.doneAt == DemoData.now && m.toast?.canUndo == true, "release at done marks done")
        m.handle(.undo)

        // a short drag: nothing
        m.dragBegan(first); m.dragChanged(first, translation: 20)
        check(m.ui.slide == 0, "under the first step: rest")
        m.dragEnded(first, translation: 20)
        check(m.states == start && m.ui.slide == 0 && m.drag == nil, "short drag springs back, nothing written")

        // esc during a drag: back to rest, panel stays, the release does nothing
        m.dragBegan(first); m.dragChanged(first, translation: 60)
        m.handle(.escape)
        check(m.ui.slide == 0 && closed == 0 && !m.isDragging(first) && m.cardOffset(first) == 0, "esc cancels the drag only")
        m.dragChanged(first, translation: 90)
        check(m.ui.slide == 0, "the cancelled drag no longer moves the card")
        m.dragEnded(first, translation: 90)
        check(m.states == start && m.drag == nil, "release after esc does nothing")

        // a drag that vanishes without an end
        m.dragBegan(first); m.dragChanged(first, translation: 40); m.dragAbandoned(first)
        check(m.ui.slide == 0 && m.drag == nil && m.states == start, "abandoned drag: rest")

        // a drag can pick up a keyboard nudge
        m.handle(.right)
        m.dragBegan(first); m.dragChanged(first, translation: 24)
        check(m.ui.slide == 2, "drag from option 1 by one step: option 2")
        m.dragEnded(first, translation: -100)
        check(m.states[first]?.doneAt == DemoData.now, "dragged from option 1 back past rest to done: done")
        m.handle(.undo)
        check(m.states == start, "undo")

        // label clicks
        m.select(first); m.handle(.left); m.pickSlide(-1)
        check(m.states[first]?.doneAt == DemoData.now, "clicking Done confirms")
        m.handle(.undo)
        m.handle(.right); m.handle(.right); m.pickSlide(1)
        check(m.states[first]?.snoozedUntil == m.options[0].until, "clicking a snooze label confirms that option")
        m.handle(.undo)

        // double click
        m.doubleClick(second)
        check(m.ui.selected == second && opened == ["https://github.com/acme/api/pull/902"], "double click selects and opens")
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
        check(!PanelModel.showsTabDoneHint(count: 0, slide: 0) && !PanelModel.showsTabDoneHint(count: 1, slide: 0), "no hint under 2 entries")
        check(PanelModel.showsTabDoneHint(count: 2, slide: 0) && !PanelModel.showsTabDoneHint(count: 5, slide: 1), "hint from 2 entries, not while snoozing")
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

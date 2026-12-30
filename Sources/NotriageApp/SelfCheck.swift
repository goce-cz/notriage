import Foundation
import NotriageCore

/// `--selfcheck`: exercises the key mapping, the pure key reducer and the model's state writes with demo data.
@MainActor
enum SelfCheck {
    private static var failures = 0
    private static var checks = 0
    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        checks += 1
        if !ok { failures += 1; print("FAIL (line \(line)): \(what)") }
    }

    static func run() -> Bool {
        failures = 0
        checks = 0
        keyMapping()
        reducer()
        model()
        bulkDone()
        slideReducer()
        slideAxis()
        swipe()
        gestureModel()
        timelines()
        ownActivity()
        reviewedChecks()
        eventOrder()
        syncing()
        settingsChecks()
        hotKeyChecks()
        aiChecks()
        notifierChecks()
        agentChecks()
        mcpChecks()
        marksChecks()
        snoozeReturnChecks()
        print(failures == 0 ? "selfcheck: all \(checks) passed" : "selfcheck: \(failures) failed")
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
        (s, _) = KeyReducer.reduce(s, .nextTab, ctx); check(s.tab == .reviewed && s.selected == nil, "tab to an empty tab")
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
        (s, e) = KeyReducer.reduce(s, .left, ctx); check(s.slide == -1 && s.isDonePending(ctx) && s.snoozeStep == 0 && e == nil, "left at rest: done pending")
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

    /// Left until done, the last step (whatever steps the model has).
    static func leftToDone(_ m: PanelModel) {
        for _ in 0..<m.leftSteps { m.handle(.left) }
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

        // Left to the far end (Address, Copy, Done), Enter: marked done with toast and undo
        check(m.leftActions == [.address, .copy, .done], "demo axis: address, copy, done")
        m.handle(.left)
        check(m.pendingLeftStep == .address && m.cardOffset(first) == SlideAxis.offset(forSlide: -1), "left once: address pending")
        m.handle(.left)
        check(m.pendingLeftStep == .copy && m.cardOffset(first) == SlideAxis.offset(forSlide: -2), "left twice: copy pending")
        m.handle(.left)
        check((m.pendingLeftStep == .done) && !m.showsTabDoneHint && m.cardOffset(first) == SlideAxis.offset(forSlide: -3), "left three times: done pending, card at the far end")
        m.handle(.left)
        check(m.pendingLeftStep == .done && m.ui.slide == -3, "a fourth left stays at done")
        m.handle(.enter)
        check(m.states[first]?.doneAt == DemoData.now && m.entries(.direct).count == 1, "enter at done writes doneAt and hides")
        check(m.toast?.text == "Marked done" && m.toast?.canUndo == true && m.ui.selected == second, "done toast offers undo")
        m.handle(.undo)
        check(same(m.states, start) && m.ui.selected == first, "undo restores")
        leftToDone(m); m.handle(.escape)
        check(m.ui.slide == 0 && closed == 0, "esc at done pending does not close")
        leftToDone(m); m.select(second)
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
        check(same(m.states, start), "undo drag snooze")

        // drag left to the done step (the far end): done
        let doneAt = SlideAxis.offset(forSlide: -3)
        m.dragBegan(first); m.dragChanged(first, translation: doneAt)
        check(m.ui.slide == -3 && m.pendingLeftStep == .done, "drag left to the far end: done pending")
        m.dragEnded(first, translation: doneAt)
        check(m.states[first]?.doneAt == DemoData.now && m.toast?.canUndo == true, "release at done marks done")
        m.handle(.undo)
        // a careless far-left drag: done, however far it goes
        m.dragBegan(first); m.dragChanged(first, translation: -900)
        check(m.pendingLeftStep == .done && m.cardOffset(first) > doneAt - SlideAxis.step, "far-left drag: done pending, card resisted")
        m.dragEnded(first, translation: -900)
        check(m.states[first]?.doneAt == DemoData.now, "far-left drag released: done")
        m.handle(.undo)
        // overshooting Copy by a little: done, not copy
        m.dragBegan(first); m.dragChanged(first, translation: SlideAxis.offset(forSlide: -2) - SlideAxis.step - 3)
        check(m.pendingLeftStep == .done, "overshoot past copy: done pending")
        m.dragEnded(first, translation: SlideAxis.offset(forSlide: -2) - SlideAxis.step - 3)
        check(m.states[first]?.doneAt == DemoData.now, "overshoot past copy released: done")
        m.handle(.undo)
        check(same(m.states, start), "undo the drags")

        // a short drag: nothing
        m.dragBegan(first); m.dragChanged(first, translation: 20)
        check(m.ui.slide == 0, "under the first step: rest")
        m.dragEnded(first, translation: 20)
        check(same(m.states, start) && m.ui.slide == 0 && m.drag == nil, "short drag springs back, nothing written")

        // esc during a drag: back to rest, panel stays, the release does nothing
        m.dragBegan(first); m.dragChanged(first, translation: 60)
        m.handle(.escape)
        check(m.ui.slide == 0 && closed == 0 && !m.isDragging(first) && m.cardOffset(first) == 0, "esc cancels the drag only")
        m.dragChanged(first, translation: 90)
        check(m.ui.slide == 0, "the cancelled drag no longer moves the card")
        m.dragEnded(first, translation: 90)
        check(same(m.states, start) && m.drag == nil, "release after esc does nothing")

        // a drag that vanishes without an end
        m.dragBegan(first); m.dragChanged(first, translation: 40); m.dragAbandoned(first)
        check(m.ui.slide == 0 && m.drag == nil && same(m.states, start), "abandoned drag: rest")

        // a drag can pick up a keyboard nudge
        m.handle(.right)
        m.dragBegan(first); m.dragChanged(first, translation: 24)
        check(m.ui.slide == 2, "drag from option 1 by one step: option 2")
        // (back past rest and on to the far end)
        m.dragEnded(first, translation: -200)
        check(m.states[first]?.doneAt == DemoData.now, "dragged from option 1 back past rest to the far end: done")
        m.handle(.undo)
        check(same(m.states, start), "undo")

        // label clicks
        m.select(first); leftToDone(m); m.pickSlide(-3)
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
    static func same(_ a: [String: ItemState], _ b: [String: ItemState]) -> Bool {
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
        check(same(m.states, start) && m.ui.snoozeStep == 1 && !m.showsTabDoneHint, "bulk done does nothing while snoozing")
        m.handle(.escape)

        // tab done: exactly the active tab's visible entries, selection and tab come back with one undo
        m.handle(.down)
        let selBefore = m.ui.selected
        let directKeys = m.entries(.direct).map(\.key)
        m.handle(.doneTab)
        check(directKeys.count == 2 && directKeys.allSatisfy { m.states[$0]?.doneAt == DemoData.now }, "tab done writes doneAt for the tab's entries")
        check(m.states.filter { !directKeys.contains($0.key) } == start.filter { !directKeys.contains($0.key) }, "tab done leaves other entries alone")
        check(m.entries(.direct).isEmpty && m.totalCount == 20 && !m.isAllClear, "tab empty, others not: per-tab empty state")
        check(m.toast?.text == "2 marked done" && m.toast?.canUndo == true, "tab done toast")
        m.handle(.doneTab)
        check(m.toast?.text == "2 marked done", "tab done on the now empty tab does nothing")
        m.handle(.undo)
        check(same(m.states, start), "one undo restores every state of the batch")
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
        check(visible.count == 21 && visible.allSatisfy { m.states[$0]?.doneAt == DemoData.now }, "everything done writes doneAt for every visible entry")
        check(m.states[snoozedKey] == beforeAll[snoozedKey], "a snoozed entry is not marked done")
        check(m.totalCount == 0 && m.isAllClear && counts.last == 0, "all clear: global state, menu bar count 0")
        check(m.toast?.text == "21 marked done in all tabs", "everything done toast")
        check(wake != nil && m.nextWake == wake && m.nextWakeLine == "Next: \(PanelModel.wakeLabel(wake!, now: DemoData.now))", "next wake line")
        m.handle(.undo)
        check(same(m.states, beforeAll) && m.totalCount == 21, "one undo restores everything")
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
        check(counts == [2, 7, 2, 3, 3, 5], "demo tab counts \(counts)")
        check(m.ui.tab == .direct && m.ui.selected == "acme/web#1482", "initial selection")
        let reappeared = m.timeline(for: m.entries(.direct)[0])
        check(reappeared.since?.hasPrefix("New since") == true && reappeared.above.count == 1 && reappeared.rows.count == 4, "done before: since divider at doneAt")
        let long = m.timeline(for: m.entries(.direct)[1])
        check(long.since == nil && long.above.isEmpty && long.collapsible && long.rows.count == 4, "never done: no divider, long thread collapses to an earlier row + 3")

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
        check(s?.snoozedUntil == pick.until && s?.snoozedAt == DemoData.now && s?.doneAt == before?.doneAt, "snooze writes until/at")
        check(m.toast?.text == "Snoozed until \(inSentence(pick.label))", "snooze toast")
        m.handle(.undo)
        check(m.states["acme/web#1482"] == before, "undo snooze")

        // checksWhenSnoozed for a failing PR of yours
        m.selectTab(.mine)
        m.select("acme/web#1475")
        m.handle(.right); m.handle(.enter)
        check(m.states["acme/web#1475"]?.checksWhenSnoozed == .failure, "checksWhenSnoozed")

        // open, close: closing writes nothing
        m.selectTab(.direct)
        m.handle(.enter)
        check(opened == ["https://github.com/acme/web/pull/1482"], "open url")
        m.handle(.escape)
        check(closed == 1, "esc closes")
        let atClose = m.states
        let timelineBefore = m.timeline(for: m.entries(.direct)[0])
        m.panelDidClose()
        check(m.states == atClose, "closing writes no state")
        m.panelDidOpen()
        let reopened = m.timeline(for: m.entries(.direct)[0])
        check(reopened.rows.map(\.id) == timelineBefore.rows.map(\.id) && reopened.since == timelineBefore.since, "timeline the same after close and reopen")
    }

    /// Settings with the timeline oldest first, as it was built before the "Event order" setting.
    static var oldestFirst: Settings { var s = Settings(); s.timeline.eventOrder = .oldestFirst; return s }

    /// The timeline's display rule: split at the last done, earlier events behind one row, one flag expands everything.
    private static func timelines() {
        let cal = Calendar.current
        func t(_ minutes: Int) -> Date { cal.date(byAdding: .minute, value: -minutes, to: DemoData.now)! }
        func evs(_ prefix: String, _ ages: [Int]) -> [TimelineEvent] {
            ages.map { TimelineEvent(id: "\(prefix)\($0)", kind: .pushed, actor: "x", at: t($0), detail: "1 commit") }
        }
        let item = { (n: Int) in Item(repo: "t/r", number: n, title: "T\(n)", url: "https://github.com/t/r/pull/\(n)", author: "x",
                                      updatedAt: t(1), requestedUsers: [DemoData.viewer], reviewRequests: [ReviewRequest(user: DemoData.viewer, at: t(500))]) }
        let snap = Snapshot(viewer: DemoData.viewer, items: (1...4).map(item), mentions: [], teamMembers: [:], fetchedAt: DemoData.now)
        let tl: [String: [TimelineEvent]] = [
            "t/r#1": evs("a", Array(stride(from: 100, through: 10, by: -10))),   // 10 events, never done
            "t/r#2": evs("b", [100, 90, 80, 70, 60, 50, 40, 30, 20]),            // done 45 min ago: 6 at or before, 3 after
            "t/r#3": evs("c", [100, 90, 80]),                                     // done 50 min ago: nothing after
            "t/r#4": evs("d", [100, 90, 80, 70, 60, 50, 40, 30, 20, 15, 12, 10, 8, 5, 3, 2]),  // done 85 min ago: 2 before, 14 after
        ]
        let store = InMemoryStore()
        try? store.put(ItemState(key: "t/r#2", doneAt: t(45)))
        try? store.put(ItemState(key: "t/r#3", doneAt: t(50)))
        try? store.put(ItemState(key: "t/r#4", doneAt: t(85), lastSeenAt: DemoData.now))
        // The display rule on its own: done entries come back by updatedAt here (as with no timelines), so #3, done with
        // nothing after it, is shown. Which done entries come back is checked in ownActivity().
        // Checked oldest first (the order these rows are built in); eventOrder() checks newest first against it.
        let m = PanelModel(source: DemoDataSource(), store: store, hide: { tabs, snap, states, now, settings, _ in demoHide(tabs, snap, states, now, settings, [:]) },
                           settings: oldestFirst, clock: { DemoData.now })
        m.apply(PanelData(snapshot: snap, timelines: tl))
        m.panelDidOpen()
        func entry(_ n: Int) -> Entry? { TriageTab.allCases.flatMap { m.entries($0) }.first { $0.key == "t/r#\(n)" } }
        guard let e1 = entry(1), let e2 = entry(2), let e3 = entry(3), let e4 = entry(4) else {
            check(false, "timeline test entries visible (done ones reappear: updated after doneAt)"); return
        }
        func events(_ rows: [TimelineRow]) -> [String] { rows.compactMap { if case .event(let e) = $0 { return e.id } else { return nil } } }
        func earlier(_ rows: [TimelineRow]) -> [Int] { rows.compactMap { if case .earlier(let n, _) = $0 { return n } else { return nil } } }

        // never done: no divider, long history collapses to the latest 3 under "7 earlier events"
        var x = m.timeline(for: e1)
        check(x.since == nil && x.above.isEmpty && earlier(x.rows) == [7] && events(x.rows) == ["a30", "a20", "a10"] && x.collapsible, "never done: no divider, collapsed")
        check(m.hasHidden(e1.key), "never done, long: has hidden")

        // done then reappeared: the 6 events at or before doneAt behind one row above the divider, 3 new in full
        x = m.timeline(for: e2)
        check(x.since?.hasPrefix("New since") == true && earlier(x.above) == [6] && events(x.above).isEmpty, "done before: earlier row above divider")
        check(events(x.rows) == ["b40", "b30", "b20"] && earlier(x.rows).isEmpty && x.collapsible, "done before: new events in full")

        // nothing newer than doneAt: no divider, the row alone
        x = m.timeline(for: e3)
        check(x.since == nil && earlier(x.above) == [3] && x.rows.isEmpty && x.collapsible && !x.isEmpty, "no new events: the earlier row alone")

        // done before with many new events: both kinds hidden (lastSeenAt is ignored)
        x = m.timeline(for: e4)
        check(earlier(x.above) == [2] && earlier(x.rows) == [11] && events(x.rows) == ["d5", "d3", "d2"] && x.since != nil, "done before, many new: both rows (lastSeenAt ignored)")

        // one Space expands everything for the selected entry, again collapses
        for (e, total) in [(e1, 10), (e2, 9), (e3, 3), (e4, 16)] {
            m.selectTab(TriageTab.allCases.first { tab in m.entries(tab).contains { $0.key == e.key } }!)
            m.select(e.key)
            check(m.selectedIsCollapsible, "\(e.key): Expand hint shows")
            m.handle(.space)
            let open = m.timeline(for: e)
            check(earlier(open.above + open.rows).isEmpty && events(open.above).count + events(open.rows).count == total, "\(e.key): expand reveals everything")
            check(m.selectedIsCollapsible && m.ui.expanded.contains(e.key), "\(e.key): Collapse hint shows")
            m.handle(.space)
            let shut = m.timeline(for: e)
            check(!earlier(shut.above + shut.rows).isEmpty && !m.ui.expanded.contains(e.key), "\(e.key): collapses again")
        }
        let open3 = { () -> EntryTimeline in m.select(e3.key); m.handle(.space); defer { m.handle(.space) }; return m.timeline(for: e3) }()
        check(events(open3.above) == ["c100", "c90", "c80"] && open3.since == nil, "no new events, expanded: earlier events dimmed above")

        // snooze and un-snooze leave the split alone; undo of a done puts the divider back
        let before2 = m.timeline(for: e2).since
        m.select(e2.key)
        m.handle(.delete)
        check(m.states[e2.key]?.doneAt == DemoData.now && entry(2) == nil, "done again hides it")
        m.handle(.undo)
        check(m.states[e2.key]?.doneAt == t(45) && m.timeline(for: entry(2)!).since == before2, "undo of done restores the divider")
        m.select(e2.key)
        m.handle(.right); m.handle(.enter)
        check(m.states[e2.key]?.doneAt == t(45), "snooze keeps doneAt")
        m.handle(.undo)
        check(m.timeline(for: entry(2)!).since == before2, "un-snooze: same divider")

        // short history, never done: everything, nothing hidden
        let short = Item(repo: "t/r", number: 9, title: "S", url: "https://github.com/t/r/pull/9", author: "x", updatedAt: t(1),
                         requestedUsers: [DemoData.viewer], reviewRequests: [ReviewRequest(user: DemoData.viewer, at: t(5))])
        let m2 = PanelModel(source: DemoDataSource(), store: InMemoryStore(), hide: demoHide, clock: { DemoData.now })
        m2.apply(PanelData(snapshot: Snapshot(viewer: DemoData.viewer, items: [short], mentions: [], teamMembers: [:], fetchedAt: DemoData.now),
                           timelines: ["t/r#9": evs("s", [60, 50, 40, 30, 20, 10])]))
        m2.panelDidOpen()
        if let e = m2.entries(m2.ui.tab).first {
            let y = m2.timeline(for: e)
            check(y.since == nil && y.above.isEmpty && events(y.rows).count == 6 && !y.collapsible && !m2.selectedIsCollapsible, "6 events never done: all shown, no hint")
        } else { check(false, "short entry visible") }
    }

    /// The viewer's own events: one quiet line, in full, or hidden; collapsing counts rows; own events alone are not
    /// news (no "New since" for them, and they do not bring a done entry back).
    private static func ownActivity() {
        let cal = Calendar.current
        let me = DemoData.viewer
        func t(_ minutes: Int) -> Date { cal.date(byAdding: .minute, value: -minutes, to: DemoData.now)! }
        func ev(_ id: String, _ kind: TimelineKind, _ actor: String, _ ago: Int, _ detail: String? = nil) -> TimelineEvent {
            TimelineEvent(id: id, kind: kind, actor: actor, at: t(ago), body: kind == .comment ? "text \(id)" : nil, detail: detail)
        }
        let item = { (n: Int) in Item(repo: "o/r", number: n, title: "O\(n)", url: "https://github.com/o/r/pull/\(n)", author: "x",
                                      updatedAt: t(1), requestedUsers: [me], reviewRequests: [ReviewRequest(user: me, at: t(500))]) }
        let snap = Snapshot(viewer: me, items: (1...6).map(item), mentions: [], teamMembers: [:], fetchedAt: DemoData.now)
        let tl: [String: [TimelineEvent]] = [
            // never done; own runs of one kind merge
            "o/r#1": [ev("x100", .comment, "x", 100), ev("m90", .comment, me, 90), ev("m80", .comment, "YOU", 80), ev("m70", .comment, me, 70),
                      ev("y60", .pushed, "y", 60, "1 commit"), ev("m50", .pushed, me, 50, "2 commits"), ev("m45", .pushed, me, 45, "1 commit"),
                      ev("m40", .approved, me, 40), ev("z30", .comment, "z", 30)],
            // never done; the latest rows are all own: the kept part reaches back to someone else's
            "o/r#2": [ev("a100", .comment, "a", 100), ev("a90", .comment, "a", 90), ev("a80", .comment, "a", 80), ev("a70", .comment, "a", 70),
                      ev("a60", .comment, "a", 60), ev("m50", .comment, me, 50), ev("m40", .pushed, me, 40, "1 commit"),
                      ev("m30", .approved, me, 30), ev("m20", .reviewRequested, me, 20, "mkral")],
            // never done; a merged own line among the hidden rows
            "o/r#3": [ev("m100", .comment, me, 100), ev("m95", .comment, me, 95), ev("m90", .comment, me, 90)]
                + [80, 70, 60, 50, 40, 30, 20].map { ev("f\($0)", .comment, "f", $0) },
            // done 50 min ago, only own events after: hidden (updatedAt moved, but by you)
            "o/r#4": [ev("f100", .comment, "f", 100), ev("m40", .comment, me, 40), ev("m30", .pushed, me, 30, "1 commit")],
            // done 50 min ago, someone else after: back, with "New since"
            "o/r#5": [ev("f100", .comment, "f", 100), ev("m40", .comment, me, 40), ev("f30", .comment, "f", 30)],
            // o/r#6: done 50 min ago, no timeline at all: back by updatedAt
        ]
        let store = InMemoryStore()
        for n in [4, 5, 6] { try? store.put(ItemState(key: "o/r#\(n)", doneAt: t(50))) }
        let m = PanelModel(source: DemoDataSource(), store: store, hide: demoHide, settings: oldestFirst, clock: { DemoData.now })
        m.apply(PanelData(snapshot: snap, timelines: tl))
        m.panelDidOpen()
        func entry(_ n: Int) -> Entry? { TriageTab.allCases.flatMap { m.entries($0) }.first { $0.key == "o/r#\(n)" } }
        func ids(_ rows: [TimelineRow]) -> [String] {
            rows.map { r in
                switch r {
                case .event(let e): return e.id
                case .own(let l): return "own(" + l.events.map(\.id).joined(separator: ",") + ")"
                case .earlier(let n, _): return "earlier \(n)"
                }
            }
        }
        func texts(_ rows: [TimelineRow]) -> [String] { rows.compactMap { if case .own(let l) = $0 { return l.text } else { return nil } } }
        func mode(_ o: Settings.OwnActivity) { var s = m.settings; s.timeline.ownActivity = o; m.updateSettings(s) }

        // Reappear: own activity alone keeps a done entry hidden; someone else's brings it back; no timeline: updatedAt.
        check(entry(4) == nil, "done, only own events after: stays hidden although updatedAt moved")
        check(entry(5) != nil && entry(6) != nil, "done, someone else after: back; no timeline: back by updatedAt")
        guard let e1 = entry(1), let e2 = entry(2), let e3 = entry(3), let e5 = entry(5) else { check(false, "own-activity entries visible"); return }

        // Collapsed (the default)
        check(m.settings.timeline.ownActivity == .collapsed, "default: own activity as one line")
        var x = m.timeline(for: e1)
        check(ids(x.rows) == ["x100", "own(m90,m80,m70)", "y60", "own(m50,m45)", "own(m40)", "z30"] && !x.collapsible,
              "collapsed: consecutive own events of one kind merge (login compared case-insensitively); 6 rows, nothing hidden")
        check(texts(x.rows) == ["You commented · 3", "You pushed 3 commits", "You approved"], "collapsed: wording \(texts(x.rows))")
        x = m.timeline(for: e2)
        check(ids(x.rows) == ["earlier 4", "a60", "own(m50)", "own(m40)", "own(m30)", "own(m20)"] && x.collapsible,
              "collapsed: latest rows all own, the kept part reaches back to someone else's row \(ids(x.rows))")
        check(texts(x.rows).last == "You asked mkral for review", "collapsed: review request wording")
        x = m.timeline(for: e3)
        check(ids(x.rows) == ["earlier 7", "f40", "f30", "f20"], "collapsed: a merged line is one row; the earlier row counts its events \(ids(x.rows))")
        x = m.timeline(for: e5)
        check(x.since?.hasPrefix("New since") == true && ids(x.above) == ["earlier 1"] && ids(x.rows) == ["own(m40)", "f30"],
              "collapsed: own line inside New since, with someone else's event")

        // Full: own events as anyone's, worded You (the view gets the viewer)
        mode(.full)
        x = m.timeline(for: e1)
        check(ids(x.rows) == ["earlier 6", "m45", "m40", "z30"] && x.viewer == me, "full: 9 rows collapse to 6 earlier + 3 \(ids(x.rows))")
        x = m.timeline(for: e2)
        check(ids(x.rows) == ["earlier 4", "a60", "m50", "m40", "m30", "m20"], "full: kept part reaches back to someone else's row")
        x = m.timeline(for: e3)
        check(ids(x.rows) == ["earlier 7", "f40", "f30", "f20"], "full: earlier row counts own events")

        // Hidden: own events neither shown nor counted
        mode(.hidden)
        x = m.timeline(for: e1)
        check(ids(x.rows) == ["x100", "y60", "z30"] && !x.collapsible, "hidden: own events dropped")
        x = m.timeline(for: e2)
        check(ids(x.rows) == ["a100", "a90", "a80", "a70", "a60"] && !m.hasHidden(e2.key), "hidden: 5 rows, nothing to expand")
        x = m.timeline(for: e3)
        check(ids(x.rows) == ["earlier 4", "f40", "f30", "f20"], "hidden: own events not counted in the earlier row \(ids(x.rows))")
        x = m.timeline(for: e5)
        check(ids(x.above) == ["earlier 1"] && ids(x.rows) == ["f30"] && x.since != nil, "hidden: New since without own events")
        mode(.collapsed)

        // New since never holds only own events: shown by updatedAt (no timelines in the hide rule), #4 has no divider and
        // its own events after the done sit behind the earlier row.
        let m2 = PanelModel(source: DemoDataSource(), store: store, hide: { tabs, snap, states, now, settings, _ in demoHide(tabs, snap, states, now, settings, [:]) },
                            settings: oldestFirst, clock: { DemoData.now })
        m2.apply(PanelData(snapshot: snap, timelines: tl))
        m2.panelDidOpen()
        if let e4 = TriageTab.allCases.flatMap({ m2.entries($0) }).first(where: { $0.key == "o/r#4" }) {
            let y = m2.timeline(for: e4)
            check(y.since == nil && ids(y.above) == ["earlier 3"] && y.rows.isEmpty, "only own events after done: no New since, all behind the earlier row")
            m2.select(e4.key); m2.handle(.space)
            let open = m2.timeline(for: e4)
            check(open.since == nil && ids(open.above) == ["f100", "own(m40)", "own(m30)"] && open.rows.isEmpty, "expanded: all dimmed above, no divider")
        } else { check(false, "o/r#4 visible with the updatedAt rule") }

        check(SettingsUI.ownActivityChoices.map(\.value) == Settings.OwnActivity.allCases
              && SettingsUI.ownActivityChoices.map(\.label) == ["As one line", "In full", "Hidden"], "settings: own activity choices")

        // Demo data shows own lines: two own comments in a row on the assigned issue.
        let demo = DemoData.makeModel()
        demo.apply(DemoData.panelData)
        if let issue = demo.entries(.assigned).first(where: { $0.key == "acme/api#861" }) {
            check(texts(demo.timeline(for: issue).rows) == ["You commented · 2"], "demo: two own comments as one line")
        } else { check(false, "demo: assigned issue visible") }
    }

    /// Before the first load: "Syncing…", no all-done, no count; a failed first load says so and that it retries.
    private static func syncing() {
        let m = DemoData.makeModel()
        var counts: [Int] = []
        m.onCountChange = { counts.append($0) }
        m.panelDidOpen()
        check(m.isSyncing && !m.isAllClear && m.totalCount == 0 && counts.isEmpty && !m.lastLoadFailed, "first sync: syncing, not all done, no count")
        m.finishLoad(.failure(LoadFailure(message: "gh: offline")))
        check(m.isSyncing && !m.isAllClear && m.lastLoadFailed && (m.errorText ?? "").contains("retrying"), "failed first load: error line that retries, not all done")
        m.apply(DemoData.panelData)
        check(!m.isSyncing && !m.lastLoadFailed && m.errorText == nil && counts.last == m.totalCount && m.totalCount > 0, "after the first load: entries and count")
        m.finishLoad(.failure(LoadFailure(message: "gh: offline")))
        check(!m.isSyncing && (m.errorText ?? "").contains("showing data from"), "a later failure keeps the data")
    }
}

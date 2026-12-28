import Foundation
import NotriageCore

/// Multi-select: marking entries (X, Shift+arrows, Cmd+A, long press, Cmd+click) and the slide and keys acting on all
/// marked entries at once.
extension SelfCheck {
    static func marksChecks() {
        marksKeyMapping()
        marksReducer()
        marksReducerActions()
        marksModel()
        marksModelPointer()
        marksModelAgents()
    }

    private static func marksKeyMapping() {
        func k(_ code: UInt16, _ ch: String? = nil, cmd: Bool = false, ctrl: Bool = false, opt: Bool = false, shift: Bool = false) -> KeyAction? {
            KeyAction.from(keyCode: code, characters: ch, command: cmd, control: ctrl, option: opt, shift: shift)
        }
        check(k(7, "x") == .toggleMark && k(7, "X", shift: true) == .toggleMark, "marks keys: X toggles the mark")
        check(k(7, "x", cmd: true) == nil && k(7, "x", ctrl: true) == nil && k(7, "x", opt: true) == nil, "marks keys: X with Cmd, Ctrl or Option is not ours")
        check(k(125, shift: true) == .extendDown && k(126, shift: true) == .extendUp, "marks keys: Shift+Down / Shift+Up extend")
        check(k(38, "J", shift: true) == .extendDown && k(40, "K", shift: true) == .extendUp, "marks keys: Shift+J / Shift+K extend")
        check(k(125) == .down && k(126) == .up && k(38, "j") == .down && k(40, "k") == .up, "marks keys: plain arrows and j/k still move")
        check(k(0, "a", cmd: true) == .markAll, "marks keys: Cmd+A marks all")
        check(k(0, "a", cmd: true, shift: true) == nil && k(0, "a", cmd: true, opt: true) == nil && k(0, "a") == nil, "marks keys: other A combinations are not ours")
        check(k(124, shift: true) == .right && k(123, shift: true) == .left, "marks keys: Shift+Left / Shift+Right slide as before")
        // The picker's search field takes letters: X and Cmd+A go to it (PickerKeys maps no letters; Cmd+A is the
        // field's Select All in AppDelegate.handlePickerKey).
        check(PickerKeys.from(keyCode: 7, command: false, control: false, option: false) == nil, "marks keys: X is typed into the picker's search")
        check(KeyShortcut.problem(KeyShortcut(key: 0, modifiers: [.command])) == .usedByPanel("Select All"), "marks keys: Cmd+A refused as the global shortcut")
    }

    private static let marksCtx = NavContext(entries: [.direct: ["a", "b", "c", "d"], .team: ["t"], .mine: [], .assigned: [], .mention: []],
                                             optionCount: 3, collapsible: ["b"], startHere: ["c"], setAside: [.direct: ["x", "y"]],
                                             addressAvailable: true, copyAvailable: true)

    private static func marksReducer() {
        let ctx = marksCtx
        var s = UIState(tab: .direct, selected: "a")
        var e: Effect?
        (s, e) = KeyReducer.reduce(s, .toggleMark, ctx); check(s.marked == ["a"] && s.selected == "a" && e == nil, "marks: X marks the focused entry")
        (s, _) = KeyReducer.reduce(s, .toggleMark, ctx); check(s.marked.isEmpty, "marks: X again unmarks it")
        // Shift+arrows: a range from the anchor, shrinking when going back, as in a list
        (s, _) = KeyReducer.reduce(s, .extendDown, ctx); check(s.marked == ["a", "b"] && s.selected == "b", "marks: Shift+Down marks the entry and the next")
        (s, _) = KeyReducer.reduce(s, .extendDown, ctx); check(s.marked == ["a", "b", "c"] && s.selected == "c", "marks: and extends")
        (s, _) = KeyReducer.reduce(s, .extendUp, ctx); check(s.marked == ["a", "b"] && s.selected == "b", "marks: Shift+Up back over an entry unmarks it")
        (s, _) = KeyReducer.reduce(s, .extendUp, ctx); (s, _) = KeyReducer.reduce(s, .extendUp, ctx)
        check(s.marked == ["a"] && s.selected == "a", "marks: back at the anchor, only it")
        (s, _) = KeyReducer.reduce(UIState(tab: .direct, selected: "d"), .extendDown, ctx); check(s.marked == ["d"] && s.selected == "d", "marks: Shift+Down on the last entry marks it")
        // a plain move ends the range; the next Shift+arrow adds to what is marked
        s = UIState(tab: .direct, selected: "a")
        (s, _) = KeyReducer.reduce(s, .extendDown, ctx)
        (s, _) = KeyReducer.reduce(s, .down, ctx); check(s.marked == ["a", "b"] && s.markAnchor == nil && s.selected == "c", "marks: a plain move keeps the marks")
        (s, _) = KeyReducer.reduce(s, .extendDown, ctx); check(s.marked == ["a", "b", "c", "d"], "marks: a new range adds to them")
        (s, _) = KeyReducer.reduce(s, .extendUp, ctx); check(s.marked == ["a", "b", "c"], "marks: and shrinks only itself")
        // off a tab entry Shift+arrow moves as usual
        var off = UIState(tab: .direct); off.focus = .summary(0)
        (s, _) = KeyReducer.reduce(off, .extendDown, ctx); check(s.selected == "a" && s.marked.isEmpty, "marks: Shift+Down on a Start here line just moves")
        // X where nothing can be marked
        (s, e) = KeyReducer.reduce(off, .toggleMark, ctx); check(s.marked.isEmpty && e == nil, "marks: X on a Start here line does nothing")
        var aside = UIState(tab: .direct); aside.setAsideOpen = true; aside.focus = .setAside("x")
        (s, _) = KeyReducer.reduce(aside, .toggleMark, ctx); check(s.marked.isEmpty, "marks: X on a set-aside card does nothing")
        var header = UIState(tab: .direct); header.focus = .setAsideHeader
        (s, _) = KeyReducer.reduce(header, .toggleMark, ctx); check(s.marked.isEmpty, "marks: X on the set-aside row does nothing")
        // Cmd+A
        (s, _) = KeyReducer.reduce(UIState(tab: .direct, selected: "b"), .markAll, ctx); check(s.marked == ["a", "b", "c", "d"] && s.selected == "b", "marks: Cmd+A marks the tab")
        (s, e) = KeyReducer.reduce(UIState(tab: .mine), .markAll, ctx); check(s.marked.isEmpty && e == nil, "marks: Cmd+A on an empty tab does nothing")
        // Esc: the slide, then the marks, then the panel
        var m = UIState(tab: .direct, selected: "a"); m.marked = ["a", "c"]
        (s, _) = KeyReducer.reduce(m, .right, ctx); check(s.slide == 1, "marks: right slides the marks")
        (s, e) = KeyReducer.reduce(s, .escape, ctx); check(s.slide == 0 && s.marked == ["a", "c"] && e == nil, "marks: esc cancels the slide first")
        (s, e) = KeyReducer.reduce(s, .escape, ctx); check(s.marked.isEmpty && e == nil, "marks: esc at rest clears the marks, the panel stays")
        (_, e) = KeyReducer.reduce(s, .escape, ctx); check(e == .close, "marks: a second esc closes")
        // marks belong to the tab
        (s, _) = KeyReducer.reduce(m, .nextTab, ctx); check(s.marked.isEmpty && s.tab == .team, "marks: switching tabs clears them")
        (s, _) = KeyReducer.reduce(m, .prevTab, ctx); check(s.marked.isEmpty, "marks: Shift+Tab too")
        var gone = m; gone.marked = ["a", "zz"]
        check(KeyReducer.normalized(gone, ctx).marked == ["a"], "marks: an entry that left the tab is unmarked")
        // a mark-key during a slide puts the card back to rest
        var sliding = m; sliding.slide = 2
        (s, _) = KeyReducer.reduce(sliding, .toggleMark, ctx); check(s.slide == 0, "marks: X during a slide: rest")
    }

    private static func marksReducerActions() {
        let ctx = marksCtx
        var m = UIState(tab: .direct, selected: "a"); m.marked = ["a", "c"]
        var s: UIState, e: Effect?
        // snooze
        s = m; s.slide = 2
        (s, e) = KeyReducer.reduce(s, .enter, ctx)
        check(e == .snoozeMarked(["a", "c"], 1) && s.marked.isEmpty && s.slide == 0 && s.selected == "b", "marks: enter mid-snooze snoozes every marked entry, focus on the next remaining")
        // done, by Backspace and at the done step; the focus on an unmarked entry stays
        s = m; s.selected = "b"
        (s, e) = KeyReducer.reduce(s, .delete, ctx); check(e == .doneMarked(["a", "c"]) && s.selected == "b" && s.marked.isEmpty, "marks: backspace marks every marked entry done, whichever has focus")
        s = m; s.selected = "c"; s.slide = -3
        (s, e) = KeyReducer.reduce(s, .enter, ctx); check(e == .doneMarked(["a", "c"]) && s.selected == "d", "marks: enter at done, focus to the next remaining")
        var last = UIState(tab: .direct, selected: "d"); last.marked = ["c", "d"]; last.slide = -3
        (s, e) = KeyReducer.reduce(last, .enter, ctx); check(e == .doneMarked(["c", "d"]) && s.selected == "b", "marks: at the end of the list, the previous remaining")
        // address and copy: the entries stay, the marks go
        s = m; s.slide = -1
        (s, e) = KeyReducer.reduce(s, .enter, ctx); check(e == .address(["a", "c"]) && s.marked.isEmpty && s.selected == "a" && s.slide == 0, "marks: address hands off every marked entry")
        s = m; s.slide = -2
        (s, e) = KeyReducer.reduce(s, .enter, ctx); check(e == .copy(["a", "c"]) && s.marked.isEmpty && s.selected == "a", "marks: copy takes every marked entry")
        s = m
        for _ in 0..<3 { (s, _) = KeyReducer.reduce(s, .left, ctx) }
        check(s.isDonePending(ctx) && s.marked == ["a", "c"], "marks: left three times, done pending for the marks")
        // a drag released (the same path)
        (_, e) = KeyReducer.release(m, at: 1, ctx); check(e == .snoozeMarked(["a", "c"], 0), "marks: release at option 1")
        (_, e) = KeyReducer.release(m, at: -3, ctx); check(e == .doneMarked(["a", "c"]), "marks: release at done")
        (_, e) = KeyReducer.release(m, at: -8, ctx); check(e == .doneMarked(["a", "c"]), "marks: release far past copy, done")
        (_, e) = KeyReducer.release(m, at: -1, ctx); check(e == .address(["a", "c"]), "marks: release at address")
        // Enter at rest and Space act on the focused entry only
        s = m; s.selected = "b"
        (s, e) = KeyReducer.reduce(s, .enter, ctx); check(e == .open("b") && s.marked == ["a", "c"], "marks: enter at rest opens the focused entry only")
        (s, _) = KeyReducer.reduce(s, .space, ctx); check(s.expanded == ["b"] && s.marked == ["a", "c"], "marks: space expands the focused entry only")
        // with the focus on a Start here line the slide still acts on the marks
        var line = m; line.focus = .summary(0)
        (s, _) = KeyReducer.reduce(line, .left, ctx); (s, _) = KeyReducer.reduce(s, .left, ctx); (s, _) = KeyReducer.reduce(s, .left, ctx)
        check(s.slide == -3, "marks: a slide with the focus on a Start here line")
        (_, e) = KeyReducer.reduce(s, .enter, ctx); check(e == .doneMarked(["a", "c"]), "marks: and its done")
        // the set-aside row keeps acting on every set-aside entry
        var header = m; header.focus = .setAsideHeader
        (s, e) = KeyReducer.reduce(header, .delete, ctx); check(e == .doneSetAside(["x", "y"]) && s.marked == ["a", "c"], "marks: the set-aside row still acts on the set-aside entries")
        // tab-wide done takes the tab, marks and all
        (s, e) = KeyReducer.reduce(m, .doneTab, ctx); check(e == .doneBatch(["a", "b", "c", "d"], allTabs: false) && s.marked.isEmpty, "marks: Shift+Backspace still does the whole tab")
        // without marks, as before
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .delete, ctx); check(e == .done("a"), "no marks: backspace on one entry")
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: 2), .enter, ctx); check(e == .snooze("a", 1), "no marks: one snooze")
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a", slide: -1), .enter, ctx); check(e == .address(["a"]), "no marks: one address")
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .escape, ctx); check(e == .close, "no marks: esc closes")
    }

    /// The demo's Team tab (seven entries), AI off.
    private static func marksDemo(pasteboard: RecordingPasteboard? = nil, launcher: RecordingAgentLauncher? = nil) -> (PanelModel, [String], () -> Int) {
        var settings = DemoData.aiSettings
        settings.ai.provider = .off
        let m = DemoData.makeModel(settings: settings)
        m.agents = .fake(launcher: launcher, pasteboard: pasteboard, installed: Set(AgentProvider.allCases))
        var closed = 0
        m.onClose = { closed += 1 }
        m.apply(DemoData.panelData)
        m.panelDidOpen()
        m.selectTab(.team)
        return (m, m.entries(.team).map(\.key), { closed })
    }

    private static func marksModel() {
        let (m, keys, closed) = marksDemo()
        check(keys.count >= 5, "marks model: the demo's Team tab has entries to mark")
        guard keys.count >= 5 else { return }
        let start = m.states
        // X on the 1st, 3rd and 4th
        m.handle(.toggleMark); m.handle(.down); m.handle(.down); m.handle(.toggleMark); m.handle(.extendDown)
        let marked = [keys[0], keys[2], keys[3]]
        check(m.ui.marked == Set(marked) && m.ui.selected == keys[3], "marks model: X and Shift+Down")
        check(m.markedInPlay == 3 && marked.allSatisfy(m.isMarked) && !m.isMarked(keys[1]), "marks model: three in play")
        // snooze all three: they slide together
        m.handle(.right); m.handle(.right)
        check(marked.allSatisfy { m.slide(of: $0) == 2 && m.cardOffset($0) == SlideAxis.offset(forSlide: 2) } && m.cardOffset(keys[1]) == 0,
              "marks model: every marked card slides, the others stay")
        let pick = m.options[1]
        m.handle(.enter)
        check(marked.allSatisfy { m.states[$0]?.snoozedUntil == pick.until } && same(m.states.filter { $0.key == keys[1] }, start.filter { $0.key == keys[1] }), "marks model: snoozed every marked entry")
        check(m.toast?.text == PanelModel.markedSnoozeToast(count: 3, label: pick.label) && m.toast?.text == "3 snoozed until \(inSentence(pick.label))",
              "marks model: snooze toast")
        check(m.ui.marked.isEmpty && m.ui.selected == keys[4] && !m.entries(.team).contains { marked.contains($0.key) }, "marks model: marks cleared, focus on the next remaining")
        // one undo for the batch: states, focus and marks back
        m.handle(.undo)
        check(same(m.states, start) && m.ui.marked == Set(marked) && m.ui.selected == keys[3] && m.ui.tab == .team, "marks model: one undo restores the batch and its marks")
        check(m.toast?.text == "3 restored" && !m.canUndo, "marks model: undo toast, one step")
        // done by Backspace, with the focus on an unmarked entry
        m.select(keys[1])
        m.handle(.delete)
        check(marked.allSatisfy { m.states[$0]?.doneAt == DemoData.now } && m.toast?.text == "3 done" && m.ui.selected == keys[1], "marks model: backspace, 3 done, focus stays")
        m.handle(.undo)
        check(same(m.states, start) && m.ui.marked == Set(marked), "marks model: undo of done")
        // done at the done step, the far end
        SelfCheck.leftToDone(m)
        check(m.pendingLeftStep == .done && marked.allSatisfy { m.slide(of: $0) == -m.leftSteps }, "marks model: all at done")
        m.handle(.enter)
        check(marked.allSatisfy { m.states[$0]?.doneAt == DemoData.now } && m.toast?.text == "3 done", "marks model: enter at done")
        m.handle(.undo)
        // Esc: slide, then marks, then the panel
        m.handle(.right); m.handle(.escape)
        check(m.ui.slide == 0 && m.ui.marked == Set(marked) && closed() == 0, "marks model: esc cancels the slide, marks stay")
        m.handle(.escape)
        check(m.ui.marked.isEmpty && closed() == 0, "marks model: esc clears the marks, the panel stays")
        m.handle(.escape)
        check(closed() == 1, "marks model: a second esc closes")
        // Cmd+A and tab switches
        m.handle(.markAll)
        check(m.ui.marked == Set(m.entries(.team).map(\.key)), "marks model: Cmd+A")
        m.selectTab(.direct)
        check(m.ui.marked.isEmpty, "marks model: a click on another tab clears the marks")
        m.selectTab(.team); m.handle(.markAll); m.handle(.nextTab)
        check(m.ui.marked.isEmpty, "marks model: Tab clears them too")
        // an entry that leaves the list (done by an agent) is unmarked
        m.selectTab(.team); m.handle(.toggleMark)
        let gone = m.ui.selected ?? ""
        m.select(keys[1]); m.handle(.toggleMark)
        _ = try? m.agentMarkDone([gone])
        check(m.ui.marked == [keys[1]], "marks model: an entry done through MCP drops its mark")
        // closing the panel clears them
        m.panelDidClose(); m.panelDidOpen()
        check(m.ui.marked.isEmpty, "marks model: closing the panel clears the marks")
        // no marks: one entry as before
        m.selectTab(.team)
        let one = m.ui.selected ?? ""
        m.handle(.delete)
        check(m.toast?.text == "Marked done" && m.states[one]?.doneAt == DemoData.now, "no marks: backspace marks the one entry done")
        m.handle(.undo)
    }

    private static func marksModelPointer() {
        let (m, keys, _) = marksDemo()
        guard keys.count >= 5 else { return }
        let start = m.states
        // Cmd+click (and a long press) toggles and focuses
        m.toggleMark(keys[2])
        check(m.ui.marked == [keys[2]] && m.ui.selected == keys[2], "marks pointer: Cmd+click marks and focuses")
        m.toggleMark(keys[2])
        check(m.ui.marked.isEmpty, "marks pointer: Cmd+click again unmarks")
        m.longPress(keys[0], press: 10)
        check(m.ui.marked == [keys[0]], "marks pointer: a long press marks")
        // a long press that becomes a drag in the same press is a drag: the mark goes back
        m.dragBegan(keys[0], press: 10)
        check(m.ui.marked.isEmpty && m.isDragging(keys[0]) && m.markedInPlay == 0, "marks pointer: long press turned drag, the mark undone")
        m.dragEnded(keys[0], translation: 10)
        // a drag in a later press keeps the mark
        m.longPress(keys[0], press: 11)
        m.dragBegan(keys[0], press: 12); m.cancelDrag(); m.dragEnded(keys[0], translation: 0)
        check(m.ui.marked == [keys[0]], "marks pointer: a drag in another press leaves the mark")
        // a trackpad swipe (no press) leaves it too
        m.longPress(keys[0], press: 13); m.longPress(keys[0], press: 13)
        check(m.ui.marked == [keys[0]], "marks pointer: two long presses: on and off and on")
        m.dragBegan(keys[0]); m.cancelDrag(); m.dragEnded(keys[0], translation: 0)
        check(m.ui.marked == [keys[0]], "marks pointer: a swipe leaves the mark")
        // set-aside cards and entries of other tabs are not marked
        m.toggleMark("no-such-entry")
        check(m.ui.marked == [keys[0]], "marks pointer: only entries of the tab")
        // drag a marked card: all marked cards move, the release acts on all
        m.toggleMark(keys[3])
        m.dragBegan(keys[3], press: 20)
        m.dragChanged(keys[3], translation: -45)
        check(m.isDragging(keys[0]) && m.isDragging(keys[3]) && !m.isDragging(keys[1]) && m.cardOffset(keys[0]) == m.cardOffset(keys[3])
              && m.cardOffset(keys[0]) == -45 && m.markedInPlay == 2, "marks pointer: dragging a marked card moves every marked card")
        m.dragChanged(keys[3], translation: -400)
        check(m.pendingLeftStep == .done && m.cardOffset(keys[0]) == m.cardOffset(keys[3]), "marks pointer: on to the far end, every marked card at done")
        m.dragEnded(keys[3], translation: -400)
        check([keys[0], keys[3]].allSatisfy { m.states[$0]?.doneAt == DemoData.now } && m.toast?.text == "2 done" && m.ui.marked.isEmpty,
              "marks pointer: released at done, both done")
        m.handle(.undo)
        check(same(m.states, start) && m.ui.marked == [keys[0], keys[3]], "marks pointer: one undo")
        // drag an unmarked card: it alone moves and goes; the marks stay
        m.dragBegan(keys[1], press: 21)
        m.dragChanged(keys[1], translation: 60)
        check(m.isDragging(keys[1]) && !m.isDragging(keys[0]) && m.cardOffset(keys[0]) == 0 && m.slide(of: keys[0]) == 0 && m.markedInPlay == 0,
              "marks pointer: an unmarked card dragged moves alone")
        m.dragEnded(keys[1], translation: 60)
        check(m.states[keys[1]]?.snoozedUntil == m.options[1].until && same([keys[0]: m.states[keys[0]] ?? ItemState(key: keys[0])], start.filter { $0.key == keys[0] }) && m.ui.marked == [keys[0], keys[3]],
              "marks pointer: it alone is snoozed, the marks stay")
        check(m.toast?.text.hasPrefix("Snoozed until") == true, "marks pointer: the single snooze toast")
        m.handle(.undo)
        check(same(m.states, start), "marks pointer: undo of the single snooze")
    }

    private static func marksModelAgents() {
        let pb = RecordingPasteboard()
        let launcher = RecordingAgentLauncher()
        let (m, keys, closed) = marksDemo(pasteboard: pb, launcher: launcher)
        guard keys.count >= 5 else { return }
        let start = m.states
        let marked = [keys[0], keys[2], keys[4]]
        for k in marked { m.toggleMark(k) }
        m.select(keys[1])
        // copy: one message for all, nothing marked done, marks cleared
        m.handle(.left); m.handle(.left)
        check(m.pendingLeftStep == .copy && marked.allSatisfy { m.slide(of: $0) == -2 }, "marks agents: every marked card at copy")
        m.handle(.enter)
        let expected = agentHandoffMessage(prompt: m.settings.agents.prompt,
                                           entries: marked.compactMap { k in m.entries(.team).first { $0.key == k } }.map { ($0, DemoData.panelData.timelines[$0.key] ?? []) })
        check(pb.strings.count == 1 && pb.last == expected, "marks agents: copy puts one message for every marked entry on the pasteboard")
        check(m.toast?.text == "Copied 3 updates for agent" && m.ui.marked.isEmpty && same(m.states, start) && m.entries(.team).count == keys.count,
              "marks agents: copy toast, entries stay, marks cleared")
        // address: the picker for every marked entry, in display order
        for k in marked { m.toggleMark(k) }
        m.handle(.left)
        check(m.pendingLeftStep == .address && marked.allSatisfy { m.slide(of: $0) == -1 }, "marks agents: at address")
        m.handle(.enter)
        check(m.picker?.keys == marked && m.picker?.subject == "3 updates" && m.ui.marked.isEmpty && m.ui.slide == 0, "marks agents: address opens the picker for all of them")
        check(same(m.states, start) && launcher.launched.isEmpty && closed() == 0, "marks agents: nothing written or launched yet")
        // X and Cmd+A while the picker is open go to its field, not to the marks
        m.handle(.toggleMark); m.handle(.markAll)
        check(m.ui.marked.isEmpty && m.picker != nil, "marks agents: mark keys do nothing while the picker is open")
        m.handle(.escape)
        check(m.picker == nil && closed() == 0, "marks agents: esc closes the picker only")
    }
}

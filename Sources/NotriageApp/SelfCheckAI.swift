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
        aiSetAsideCards()
        aiSetAsideRow()
        aiSetAsideTabsReducer()
        aiSetAsideTabs()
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
                             collapsible: [], startHere: ["a", "c"], setAside: [.direct: ["x", "y"]])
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
        // a set-aside card slides like an entry: right snoozes, left is done pending, Esc goes back to rest
        (s, e) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 1 && s.focus == .setAside("x") && e == nil, "right on a set-aside card: snooze, first option")
        (s, _) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 2, "right again: the next option")
        (s, _) = KeyReducer.reduce(s, .left, ctx); (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.slide == 0, "left back to rest")
        (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.isDonePending(ctx) && s.focus == .setAside("x"), "left from rest: done pending")
        (s, e) = KeyReducer.reduce(s, .escape, ctx); check(s.slide == 0 && e == nil && s.focus == .setAside("x"), "esc cancels the slide, keeps the card")
        (s, e) = KeyReducer.reduce(s, .escape, ctx); check(e == .close, "esc at rest closes")
        var slid = s
        (slid, _) = KeyReducer.reduce(slid, .right, ctx); (slid, _) = KeyReducer.reduce(slid, .right, ctx)
        (slid, e) = KeyReducer.reduce(slid, .enter, ctx); check(e == .snooze("x", 1) && slid.focus == .setAside("y") && slid.slide == 0, "enter confirms the snooze, focus on the next card")
        (slid, e) = KeyReducer.reduce(s, .left, ctx); (slid, e) = KeyReducer.reduce(slid, .enter, ctx)
        check(e == .done("x") && slid.focus == .setAside("y"), "enter on done pending: done, the next card")
        (slid, e) = KeyReducer.release(s, at: 3, ctx); check(e == .snooze("x", 2) && slid.focus == .setAside("y"), "drag released at the third option: snooze")
        (slid, e) = KeyReducer.release(s, at: -1, ctx); check(e == .done("x"), "drag released at done: done")
        (slid, e) = KeyReducer.release(s, at: 0, ctx); check(e == nil && slid.focus == .setAside("x"), "drag released at rest: nothing")
        var lastCard = s; lastCard.focus = .setAside("y"); lastCard.slide = 1
        (slid, e) = KeyReducer.reduce(lastCard, .enter, ctx); check(e == .snooze("y", 0) && slid.focus == .setAside("x"), "snooze the last card: the previous one")
        var only = UIState(); only.setAsideOpen = true; only.focus = .setAside("x"); only.slide = -1
        let one = NavContext(entries: ctx.entries, optionCount: 3, collapsible: [], startHere: [], setAside: [.direct: ["x"]])
        (slid, e) = KeyReducer.reduce(only, .enter, one); check(e == .done("x") && !slid.setAsideOpen && slid.focus == nil, "the only card goes: the section closes")
        var moving = s; moving.slide = 2
        (moving, _) = KeyReducer.reduce(moving, .down, ctx); check(moving.focus == .setAside("y") && moving.slide == 0, "down cancels the slide")
        (moving, _) = KeyReducer.reduce(moving, .up, ctx); (moving, _) = KeyReducer.reduce(moving, .up, ctx); check(moving.focus == .setAsideHeader, "up from the first card: the header")
        (moving, _) = KeyReducer.reduce(moving, .right, ctx); check(moving.slide == 1 && moving.focus == .setAsideHeader, "right on the header: it slides too")
        (moving, _) = KeyReducer.reduce(moving, .escape, ctx); check(moving.slide == 0 && moving.setAsideOpen, "esc puts the header back")
        aiSetAsideRowReducer(ctx)
        let expandable = NavContext(entries: ctx.entries, optionCount: 3, collapsible: ["x"], startHere: [], setAside: [.direct: ["x", "y"]])
        var sp = s
        (sp, e) = KeyReducer.reduce(sp, .space, expandable); check(sp.expanded == ["x"] && sp.setAsideOpen && e == nil, "space expands a set-aside card's earlier events")
        (sp, _) = KeyReducer.reduce(sp, .space, expandable); check(sp.expanded.isEmpty && sp.setAsideOpen, "space again collapses it, the section stays open")
        sp.focus = .setAside("y")
        (sp, _) = KeyReducer.reduce(sp, .space, expandable); check(sp.expanded.isEmpty, "space on a card with nothing hidden: nothing")
        (sp, e) = KeyReducer.reduce(s, .undo, ctx); check(e == .undo && sp.focus == .setAside("x"), "cmd-z on a card: undo")
        var rSliding = s; rSliding.slide = 2
        (rSliding, e) = KeyReducer.reduce(rSliding, .returnToTab, ctx); check(e == .returnToTab("x") && rSliding.slide == 0 && rSliding.focus == .setAside("y"), "R while sliding: back to its tab, slide reset")
        (s, _) = KeyReducer.reduce(s, .down, ctx); (s, _) = KeyReducer.reduce(s, .down, ctx); check(s.focus == .setAside("y"), "down stops at the last row")
        (s, e) = KeyReducer.reduce(s, .delete, ctx); check(e == .done("y") && s.focus == .setAside("x"), "backspace: done, the previous row")
        (s, e) = KeyReducer.reduce(s, .returnToTab, ctx); check(e == .returnToTab("x") && s.focus == .setAside("y"), "R: back to its tab, the next row")
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .returnToTab, ctx); check(e == nil, "R on an entry does nothing")
        // a collapsed list or a gone row: the focus falls back to the row, then to the first entry
        var open = s
        open.setAsideOpen = false
        check(KeyReducer.normalized(open, ctx).focus == .setAsideHeader, "a row of a collapsed list: the set-aside row")
        let noAside = NavContext(entries: ctx.entries, optionCount: 3, collapsible: [], startHere: [], setAside: [:])
        check(KeyReducer.normalized(s, noAside).selected == "a", "no set-aside entries: the first entry")
        var line = UIState(); line.focus = .summary(1)
        check(KeyReducer.normalized(line, noAside).selected == "a", "no lines: the first entry")
        // bulk done
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .doneTab, ctx); check(e == .doneBatch(["a", "b"], allTabs: false), "tab done leaves set-aside entries")
        (_, e) = KeyReducer.reduce(UIState(tab: .direct, selected: "a"), .doneAll, ctx)
        check(e == .doneBatch(["a", "b", "c", "x", "y"], allTabs: true), "everything done takes set-aside entries")
    }

    /// The set-aside row acts on every set-aside entry: it slides like a card (snooze, done), Backspace marks them all
    /// done; expanded or collapsed alike. At rest Enter still expands and collapses.
    private static func aiSetAsideRowReducer(_ ctx: NavContext) {
        for open in [false, true] {
            let tag = open ? "expanded" : "collapsed"
            var h = UIState(tab: .direct); h.focus = .setAsideHeader; h.setAsideOpen = open
            var s = h
            var e: Effect?
            check(s.slideTarget == UIState.setAsideHeaderKey && s.card == nil, "\(tag): the header is the slide target, not a card")
            (s, e) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 1 && e == nil && s.focus == .setAsideHeader && s.setAsideOpen == open, "\(tag): right on the header, first option")
            (s, _) = KeyReducer.reduce(s, .right, ctx); (s, _) = KeyReducer.reduce(s, .right, ctx); (s, _) = KeyReducer.reduce(s, .right, ctx)
            check(s.slide == 3, "\(tag): right steps through the options and stops at the last")
            (s, _) = KeyReducer.reduce(s, .left, ctx); check(s.slide == 2, "\(tag): left steps back")
            (s, e) = KeyReducer.reduce(s, .enter, ctx)
            check(e == .snoozeSetAside(["x", "y"], 1) && s.slide == 0 && !s.setAsideOpen && s.focus == nil, "\(tag): enter mid-slide snoozes every set-aside entry")
            check(KeyReducer.normalized(s, NavContext(entries: ctx.entries, optionCount: 3, collapsible: [], startHere: [], setAside: [:])).selected == "a",
                  "\(tag): the list gone, the focus goes to the first entry")
            (s, _) = KeyReducer.reduce(h, .left, ctx); check(s.isDonePending(ctx) && s.focus == .setAsideHeader, "\(tag): left from rest: done pending on the header")
            (s, e) = KeyReducer.reduce(s, .right, ctx); check(s.slide == 0 && e == nil, "\(tag): right from done pending: back to rest")
            (s, _) = KeyReducer.reduce(s, .left, ctx)
            (s, e) = KeyReducer.reduce(s, .enter, ctx); check(e == .doneSetAside(["x", "y"]) && s.focus == nil && !s.setAsideOpen, "\(tag): enter on done pending: all done")
            (s, e) = KeyReducer.reduce(h, .delete, ctx); check(e == .doneSetAside(["x", "y"]) && s.slide == 0, "\(tag): backspace on the header: all done")
            (s, _) = KeyReducer.reduce(h, .right, ctx)
            (s, e) = KeyReducer.reduce(s, .escape, ctx); check(s.slide == 0 && e == nil && s.focus == .setAsideHeader && s.setAsideOpen == open, "\(tag): esc cancels the header's slide")
            (s, e) = KeyReducer.reduce(h, .enter, ctx); check(e == nil && s.setAsideOpen == !open && s.focus == .setAsideHeader, "\(tag): enter at rest toggles the section")
            (s, e) = KeyReducer.release(h, at: 2, ctx); check(e == .snoozeSetAside(["x", "y"], 1), "\(tag): a drag released at the second option snoozes all")
            (s, e) = KeyReducer.release(h, at: -1, ctx); check(e == .doneSetAside(["x", "y"]), "\(tag): a drag released at done: all done")
            (s, e) = KeyReducer.release(h, at: 0, ctx); check(e == nil && s.setAsideOpen == open, "\(tag): a drag released at rest: nothing, no toggle")
            var mid = h; mid.slide = 2
            (s, _) = KeyReducer.reduce(mid, .down, ctx); check(s.slide == 0, "\(tag): moving off the header cancels its slide")
            (s, e) = KeyReducer.reduce(mid, .doneTab, ctx); check(e == nil, "\(tag): tab done waits while the header slides")
        }
    }

    /// The set-aside row on the model: one toast and one undo step for the whole list; drags and the row's offset.
    private static func aiSetAsideRow() {
        for open in [false, true] {
            let tag = open ? "expanded" : "collapsed"
            let (m, _) = aiModel()
            var opened: [String] = []
            m.onOpenURL = { opened.append($0) }
            m.selectTab(.mention)
            let start = m.states
            let keys = m.setAside.map(\.key)
            let counts = TriageTab.allCases.map { m.entries($0).count }
            let hk = UIState.setAsideHeaderKey
            func onRow() { m.ui.setAsideOpen = open; m.ui.focus = .setAsideHeader; m.ui.slide = 0 }
            onRow()
            check(m.setAsideRowFocused && keys.count == 3, "\(tag): the row has the focus")
            // snooze all
            m.handle(.right)
            check(m.slide(of: hk) == 1 && m.cardOffset(hk) == SlideAxis.offset(forSlide: 1) && m.ui.setAsideOpen == open, "\(tag): right slides the row")
            if open { check(keys.allSatisfy { m.slide(of: $0) == 0 && m.cardOffset($0) == 0 }, "expanded: the cards below stay put") }
            m.handle(.right)
            let pick = m.options[1]
            m.handle(.enter)
            check(keys.allSatisfy { m.states[$0]?.snoozedUntil == pick.until && m.states[$0]?.snoozedAt == DemoData.now }, "\(tag): enter snoozes every set-aside entry")
            check(m.setAside.isEmpty && m.ui.selected == m.entries(m.ui.tab).first?.key && !m.ui.setAsideOpen, "\(tag): the row goes, the first entry is selected")
            check(m.toast?.text == "Snoozed 3 updates until \(inSentence(pick.label))" && m.toast?.canUndo == true, "\(tag): one toast for the snooze \(m.toast?.text ?? "")")
            check(TriageTab.allCases.map { m.entries($0).count } == counts, "\(tag): tab counts unchanged")
            m.handle(.undo)
            check(same(m.states, start) && m.setAside.map(\.key) == keys, "\(tag): one undo brings every entry back")
            check(m.ui.focus == .setAsideHeader && m.ui.setAsideOpen == open && m.ui.slide == 0 && !m.canUndo, "\(tag): undo: the row focused as it was, one step")
            check(m.toast?.text == "3 restored", "\(tag): undo toast")
            // done all by sliding left to the far end (address, copy, done)
            m.handle(.left)
            check(m.pendingLeftStep == .address && m.cardOffset(hk) == SlideAxis.offset(forSlide: -1), "\(tag): left once: address pending on the row")
            SelfCheck.leftToDone(m)
            check((m.pendingLeftStep == .done) && m.cardOffset(hk) == SlideAxis.offset(forSlide: -m.leftSteps), "\(tag): left to the far end: done pending on the row")
            m.handle(.escape)
            check(m.ui.slide == 0 && same(m.states, start) && m.ui.focus == .setAsideHeader, "\(tag): esc cancels, nothing written")
            SelfCheck.leftToDone(m); m.handle(.enter)
            check(keys.allSatisfy { m.states[$0]?.doneAt == DemoData.now } && m.setAside.isEmpty, "\(tag): left, enter: all done")
            check(m.toast?.text == "3 updates done", "\(tag): done toast \(m.toast?.text ?? "")")
            m.handle(.undo)
            check(same(m.states, start) && m.ui.focus == .setAsideHeader && m.ui.setAsideOpen == open, "\(tag): undo after the done slide")
            // backspace
            m.handle(.delete)
            check(keys.allSatisfy { m.states[$0]?.doneAt != nil } && m.toast?.text == "3 updates done" && opened.isEmpty, "\(tag): backspace: all done")
            m.handle(.undo)
            check(same(m.states, start) && m.setAside.count == 3 && !m.canUndo, "\(tag): undo after backspace")
            // drag right to the first option and let go: snooze all; drag left: all done; Esc mid-drag: nothing
            m.ui.focus = .entry(m.entries(m.ui.tab)[0].key)
            m.dragBegan(hk)
            check(m.ui.focus == .setAsideHeader && m.isDragging(hk), "\(tag): a drag on the row focuses it")
            m.dragChanged(hk, translation: 30)
            check(m.ui.slide == 1 && m.cardOffset(hk) == 30, "\(tag): mid drag the row follows 1:1")
            m.dragEnded(hk, translation: 30)
            check(keys.allSatisfy { m.states[$0]?.snoozedUntil == m.options[0].until } && m.drag == nil, "\(tag): drag release snoozes all")
            m.handle(.undo)
            m.dragBegan(hk); m.dragChanged(hk, translation: -400); m.dragEnded(hk, translation: -400)
            check(keys.allSatisfy { m.states[$0]?.doneAt != nil }, "\(tag): a long drag left: all done")
            m.handle(.undo)
            m.dragBegan(hk); m.dragChanged(hk, translation: 60); m.handle(.escape)
            check(m.ui.slide == 0 && m.drag?.cancelled == true && m.ui.focus == .setAsideHeader, "\(tag): esc during a drag: back to rest")
            m.dragEnded(hk, translation: 60)
            check(same(m.states, start) && m.ui.setAsideOpen == open, "\(tag): the cancelled drag does nothing")
            // a click on a label in the gap confirms it
            onRow(); m.handle(.right); m.pickSlide(3)
            check(keys.allSatisfy { m.states[$0]?.snoozedUntil == m.options[2].until }, "\(tag): a click on the third label snoozes all")
            m.handle(.undo)
            // the undo of a set-aside row action comes off the stack in order with single ones
            m.select(m.entries(m.ui.tab)[0].key); let single = m.ui.selected!
            m.handle(.delete)
            onRow(); m.handle(.delete)
            m.handle(.undo)
            check(m.setAside.count == 3 && m.states[single]?.doneAt != nil, "\(tag): undo takes back the row's action first")
            m.handle(.undo)
            check(same(m.states, start), "\(tag): then the single done")
        }
        // nothing set aside: the row key does not drag
        var off = DemoData.aiSettings
        off.ai.setAsideUnimportant = false
        let (z, _) = aiModel(off)
        z.dragBegan(UIState.setAsideHeaderKey)
        check(z.drag == nil && z.ui.slideTarget != UIState.setAsideHeaderKey, "no set-aside row: no drag on it")
    }

    /// Each tab has its own set-aside row (pure): navigation, the row's actions, tab switches and jumps, everything done.
    private static func aiSetAsideTabsReducer() {
        let ctx = NavContext(entries: [.direct: ["a"], .team: ["c"], .mine: ["m"], .assigned: [], .mention: []], optionCount: 3,
                             collapsible: [], startHere: ["c"], setAside: [.direct: ["x", "y"], .team: ["z"], .assigned: ["w"]])
        check(ctx.navList(.direct, setAsideOpen: true) == [.summary(0), .entry("a"), .setAsideHeader, .setAside("x"), .setAside("y")]
              && ctx.navList(.team, setAsideOpen: true) == [.summary(0), .entry("c"), .setAsideHeader, .setAside("z")]
              && ctx.navList(.mine, setAsideOpen: true) == [.summary(0), .entry("m")], "set-aside tabs: the arrows meet the tab's own entries only")
        for focus in [Focus.setAsideHeader, .setAside("y")] {
            var s = UIState(tab: .direct); s.setAsideOpen = true; s.focus = focus; s.slide = 1
            let (next, e) = KeyReducer.reduce(s, .nextTab, ctx)
            check(next.tab == .team && next.selected == "c" && next.slide == 0 && !next.setAsideOpen && e == nil && KeyReducer.normalized(next, ctx) == next,
                  "set-aside tabs: Tab from \(focus): the next tab's first entry, its row collapsed")
            let (prev, _) = KeyReducer.reduce(s, .prevTab, ctx)
            check(prev.tab == .mention && prev.focus == nil && KeyReducer.normalized(prev, ctx) == prev, "set-aside tabs: Shift+Tab from \(focus) to an empty tab: no focus")
            s.slide = 0
            let (jumped, _) = KeyReducer.reduce(s, .startHere(0), ctx)
            check(jumped.tab == .team && jumped.selected == "c" && !jumped.setAsideOpen, "set-aside tabs: a Start here jump from \(focus)")
            // The tab changed under the focus: never a card or row of another tab.
            var moved = s; moved.tab = .mine
            check(KeyReducer.normalized(moved, ctx).focus == .entry("m"), "set-aside tabs: \(focus) in a tab with none: its first entry")
        }
        var stale = UIState(tab: .team); stale.setAsideOpen = true; stale.focus = .setAside("x")
        check(KeyReducer.normalized(stale, ctx).focus == .setAsideHeader, "set-aside tabs: another tab's card: this tab's row")
        var row = UIState(tab: .assigned)
        (row, _) = KeyReducer.reduce(row, .down, ctx)
        check(row.focus == .setAsideHeader, "set-aside tabs: down in a tab with only set-aside entries: its row")
        var e: Effect?
        (_, e) = KeyReducer.reduce(row, .delete, ctx); check(e == .doneSetAside(["w"]), "set-aside tabs: backspace on the row takes the tab's own")
        (_, e) = KeyReducer.release(row, at: 1, ctx); check(e == .snoozeSetAside(["w"], 0), "set-aside tabs: a snooze on the row takes the tab's own")
        (row, e) = KeyReducer.reduce(row, .doneAll, ctx)
        check(e == .doneBatch(["a", "c", "m", "x", "y", "z", "w"], allTabs: true) && row.focus == nil, "set-aside tabs: everything done takes every tab's")
    }

    /// Each tab has its own set-aside row (on the model). The demo sets aside one entry in Team, one in Assigned, three in
    /// Mentions, none in Direct and Your PRs.
    private static func aiSetAsideTabs() {
        let (m, _) = aiModel()
        let own: [TriageTab: [String]] = [.team: ["acme/web#1444"], .assigned: ["acme/api#870"],
                                          .mention: ["acme/web#1431", "acme/infra#298", "acme/docs#205"]]
        var badge: Int?
        m.onCountChange = { badge = $0 }
        let start = m.states
        let counts = TriageTab.allCases.map { m.entries($0).count }
        for tab in TriageTab.allCases {
            m.selectTab(tab)
            let keys = own[tab] ?? []
            check(m.setAside.map(\.key) == keys && m.setAside.allSatisfy { $0.entry.tab == tab }, "set-aside tabs: \(tab) lists its own only")
            check(m.navContext.navList(tab, setAsideOpen: false).contains(.setAsideHeader) == !keys.isEmpty, "set-aside tabs: \(tab): a row only with entries")
            if keys.isEmpty {
                for _ in 0..<10 { m.handle(.down) }
                check(m.ui.selected == m.entries(tab).last?.key, "set-aside tabs: \(tab): down stops at the last entry")
                m.toggleSetAside(); m.dragBegan(UIState.setAsideHeaderKey)
                check(m.ui.focus != .setAsideHeader && !m.ui.setAsideOpen && m.drag == nil, "set-aside tabs: \(tab): no row to click or drag")
            }
        }
        check(PanelModel.updates(m.setAside.count) == "3 updates", "set-aside tabs: Mentions counts three")
        m.selectTab(.team)
        check(PanelModel.updates(m.setAside.count) == "1 update", "set-aside tabs: Team counts one")
        // bulk done and snooze: the tab's own; undone from another tab, back to the tab, expanded or collapsed as it was
        for (open, key) in [(true, KeyAction.delete), (false, .right)] {
            m.selectTab(.mention)
            m.ui.setAsideOpen = open; m.ui.focus = .setAsideHeader
            m.handle(key)
            if key == .right { m.handle(.enter) }
            check(m.setAside.isEmpty && m.ui.tab == .mention && m.ui.selected == m.entries(.mention).first?.key
                  && m.allSetAside.map(\.key) == ["acme/web#1444", "acme/api#870"], "set-aside tabs: \(key) on the row leaves the other tabs' set aside")
            check(m.states["acme/web#1444"] == start["acme/web#1444"] && m.states["acme/api#870"] == start["acme/api#870"], "set-aside tabs: \(key): nothing written for them")
            check(TriageTab.allCases.map { m.entries($0).count } == counts && badge == m.totalCount && m.totalCount == counts.reduce(0, +), "set-aside tabs: \(key): counts unchanged")
            m.selectTab(.mine)
            m.handle(.undo)
            check(same(m.states, start) && m.ui.tab == .mention && m.ui.focus == .setAsideHeader && m.ui.setAsideOpen == open && m.setAside.count == 3,
                  "set-aside tabs: undo of \(key) from another tab goes back to the row it happened on")
        }
        // a single card undone from another tab
        m.ui.setAsideOpen = true; m.ui.focus = .setAside("acme/infra#298")
        m.handle(.delete)
        m.selectTab(.team); m.handle(.undo)
        check(m.ui.tab == .mention && m.ui.focus == .setAside("acme/infra#298") && m.ui.setAsideOpen, "set-aside tabs: undo of a card goes back to its tab")
        // switching tabs while on the row or a card
        for focus in [Focus.setAsideHeader, .setAside("acme/infra#298")] {
            func on() { m.selectTab(.mention); m.ui.setAsideOpen = true; m.ui.focus = focus }
            on(); m.handle(.nextTab)
            check(m.ui.tab == .direct && m.ui.selected == m.entries(.direct).first?.key && !m.ui.setAsideOpen, "set-aside tabs: Tab from \(focus)")
            on(); m.selectTab(.team)
            check(m.ui.selected == m.entries(.team).first?.key && !m.ui.setAsideOpen, "set-aside tabs: a click on a tab from \(focus)")
            on(); m.activateStartHere(1)
            check(m.ui.tab == .mine && m.ui.selected == "acme/api#897" && !m.ui.setAsideOpen, "set-aside tabs: a Start here click from \(focus)")
            on(); m.focusEntry("acme/api#902", tab: .direct)
            check(m.ui.tab == .direct && m.ui.selected == "acme/api#902" && !m.ui.setAsideOpen, "set-aside tabs: a banner click from \(focus)")
        }
        // a jump (banner) to a set-aside entry of another tab, whatever tab the banner names
        m.selectTab(.mine)
        check(m.focusEntry("acme/api#870", tab: .direct) && m.ui.tab == .assigned && m.ui.focus == .setAside("acme/api#870") && m.ui.setAsideOpen,
              "set-aside tabs: a jump to a set-aside entry opens its tab and row")
        m.selectTab(.assigned); m.handle(.markAll)
        check(!m.ui.marked.isEmpty && m.focusEntry("acme/api#870", tab: .assigned) && m.ui.marked.isEmpty, "set-aside tabs: a jump within the tab drops the marks")
        // a sync moves the focused entry to another tab: the row while the tab has others, else the tab's first entry
        var data = DemoData.panelData
        data.snapshot.items.removeAll { $0.key == "acme/web#1444" }
        data.snapshot.mentions.removeAll { $0.number == 298 }
        if let i = data.snapshot.items.firstIndex(where: { $0.key == "acme/api#870" }) { data.snapshot.items[i].requestedUsers = [DemoData.viewer] }
        let (s, _) = aiModel()
        s.selectTab(.mention); s.ui.setAsideOpen = true; s.ui.focus = .setAside("acme/infra#298")
        s.apply(data)
        check(s.setAside.count == 2 && s.ui.focus == .setAsideHeader, "set-aside tabs: a sync removes the focused card: the row")
        let (t, _) = aiModel()
        t.selectTab(.assigned); t.ui.setAsideOpen = true; t.ui.focus = .setAside("acme/api#870")
        t.apply(data)
        check(t.setAside.isEmpty && t.ui.tab == .assigned && t.ui.selected == t.entries(.assigned).first?.key && !t.ui.setAsideOpen,
              "set-aside tabs: a sync moves the tab's last one away: the first entry, no row")
        t.selectTab(.direct)
        check(t.setAside.map(\.key) == ["acme/api#870"], "set-aside tabs: it is in the row of its new tab")
        // only set-aside entries left: the panel opens on a tab that shows some
        let (o, _) = aiModel()
        for tab in TriageTab.allCases { o.selectTab(tab); o.handle(.doneTab) }
        o.selectTab(.mine)
        o.panelDidClose(); o.panelDidOpen()
        check(o.totalCount == 0 && !o.isAllClear && o.ui.tab == .team && !o.setAside.isEmpty, "set-aside tabs: only set-aside entries left: opens on their tab")
        o.selectTab(.mine)
        o.markDone(allTabs: true)
        check(o.allSetAside.isEmpty && o.isAllClear, "set-aside tabs: everything done from a tab with none takes every tab's")
    }

    private static func aiFlow() {
        let (m, requests) = aiModel(answer: false)
        check(requests().count == 1 && m.aiBusy && m.insights == nil && m.entries(.team).count == 7, "a load asks; nothing shown before the answer")
        let r1 = requests()[0]
        // a done while it runs: the answer still applies, filtered; no second call
        m.select("acme/web#1482"); m.handle(.delete)
        check(requests().count == 1, "one generation at a time")
        m.receiveInsights(.success(DemoData.insights), for: r1)
        check(m.insights != nil && !m.aiBusy && m.startHere.count == 2 && m.allSetAside.count == 5, "the answer applies after a done (done entry's line filtered)")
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

    /// Expanded set-aside entries are ordinary cards: they slide (snooze, done), expand, open, and the focus moves on.
    private static func aiSetAsideCards() {
        let (m, _) = aiModel()
        var opened: [String] = []
        var closed = 0
        m.onOpenURL = { opened.append($0) }
        m.onClose = { closed += 1 }
        let start = m.states
        let a = "acme/web#1431", b = "acme/infra#298", c = "acme/docs#205"   // the Mentions tab's, in display order
        m.selectTab(.mention)
        m.ui.setAsideOpen = true
        m.ui.focus = .setAside(a)
        check(m.ui.card == a && m.ui.selected == nil, "a set-aside card is the card, not a tab selection")
        check(!m.timeline(for: m.setAside[0].entry).isEmpty, "set-aside entries have their timeline")
        // right: snooze in progress; the card moves
        m.handle(.right)
        check(m.ui.snoozeStep == 1 && m.slide(of: a) == 1 && m.cardOffset(a) == SlideAxis.offset(forSlide: 1) && m.ui.focus == .setAside(a), "right: snooze on a set-aside card")
        m.handle(.right)
        let pick = m.options[1]
        m.handle(.enter)
        check(m.states[a]?.snoozedUntil == pick.until && m.toast?.text == "Snoozed until \(inSentence(pick.label))", "enter confirms the snooze")
        check(m.setAside.count == 2 && !m.setAside.contains { $0.key == a } && m.ui.focus == .setAside(b) && m.ui.slide == 0, "snoozed: leaves the list and the count, next card focused")
        let counts = TriageTab.allCases.map { m.entries($0).count }
        check(counts == [2, 6, 2, 3, 2, 2], "tab counts unchanged by a set-aside snooze \(counts)")
        m.handle(.undo)
        check(same(m.states, start) && m.setAside.count == 3 && m.ui.focus == .setAside(a) && m.ui.setAsideOpen, "undo: back in the list and focused")
        // left to the far end: done pending; Esc cancels, a second Esc closes
        SelfCheck.leftToDone(m)
        check((m.pendingLeftStep == .done) && m.cardOffset(a) == SlideAxis.offset(forSlide: -m.leftSteps), "left to the far end: done pending on a set-aside card")
        m.handle(.escape)
        check(m.ui.slide == 0 && closed == 0 && m.ui.focus == .setAside(a), "esc cancels the slide, the panel stays")
        SelfCheck.leftToDone(m); m.handle(.enter)
        check(m.states[a]?.doneAt == DemoData.now && m.setAside.count == 2 && m.ui.focus == .setAside(b), "left, enter: done, next card")
        m.handle(.undo)
        // Backspace: done, next card
        m.handle(.delete)
        check(m.states[a]?.doneAt != nil && m.ui.focus == .setAside(b), "backspace: done, next card")
        m.handle(.undo)
        check(same(m.states, start) && m.ui.focus == .setAside(a), "undo after backspace")
        // Enter at rest opens; a double click opens; a single click selects and keeps the slide of the same card
        m.handle(.enter)
        check(opened == ["https://github.com/acme/web/pull/1431"] && m.setAside.count == 3, "enter opens on GitHub")
        m.clickSetAside(b, clickCount: 1)
        check(m.ui.focus == .setAside(b) && opened.count == 1, "click selects")
        m.handle(.right); m.clickSetAside(b, clickCount: 1)
        check(m.ui.slide == 1, "click on the sliding card keeps its slide")
        m.clickSetAside(c, clickCount: 1)
        check(m.ui.slide == 0 && m.ui.focus == .setAside(c), "click on another card cancels the slide")
        m.clickSetAside(c, clickCount: 2)
        check(opened.last == "https://github.com/acme/docs/pull/205" && m.ui.focus == .setAside(c), "double click opens")
        // drag: right to the first option and let go snoozes; focus moves on
        m.dragBegan(b)
        check(m.ui.focus == .setAside(b) && m.isDragging(b), "a drag focuses the set-aside card")
        m.dragChanged(b, translation: 30)
        check(m.ui.slide == 1 && m.cardOffset(b) == 30, "mid drag: the card follows 1:1")
        m.dragEnded(b, translation: 30)
        check(m.states[b]?.snoozedUntil == m.options[0].until && m.ui.focus == .setAside(c) && m.drag == nil, "drag release snoozes, next card")
        m.handle(.undo)
        m.dragBegan(b); m.dragChanged(b, translation: -400); m.dragEnded(b, translation: -400)
        check(m.states[b]?.doneAt != nil && m.ui.focus == .setAside(c), "a long drag left: done")
        m.handle(.undo)
        m.dragBegan(b); m.dragChanged(b, translation: 60); m.handle(.escape)
        check(m.ui.slide == 0 && m.drag?.cancelled == true && closed == 0, "esc during a drag: back to rest")
        m.dragEnded(b, translation: 60)
        check(same(m.states, start), "the cancelled drag does nothing")
        // collapsed section: no drag on its entries
        m.ui.setAsideOpen = false
        m.dragBegan(a)
        check(m.drag == nil, "a collapsed set-aside entry cannot be dragged")
        m.ui.setAsideOpen = true
        // R: back to its tab, next card
        m.ui.focus = .setAside(b)
        m.handle(.returnToTab)
        check(m.entries(.mention).contains { $0.key == b } && m.ui.focus == .setAside(c), "R: back to its tab, next card")
        // the last card snoozed: the previous; the only one gone: the section closes
        let (z, _) = aiModel()
        z.selectTab(.mention)
        z.ui.setAsideOpen = true
        z.ui.focus = .setAside(z.setAside[2].key)
        let prev = z.setAside[1].key
        z.handle(.right); z.handle(.enter)
        check(z.ui.focus == .setAside(prev) && z.setAside.count == 2, "the last card snoozed: the previous one")
        while z.setAside.count > 1 { z.handle(.delete) }
        z.handle(.right); z.handle(.enter)
        check(z.setAside.isEmpty && !z.ui.setAsideOpen && z.ui.selected == z.entries(z.ui.tab).first?.key, "the only card snoozed: the section closes")
        // Space on a set-aside card with hidden events: its earlier events open and close
        var data = DemoData.panelData
        let base = DemoData.at(0, "07:00")
        data.timelines[a] = (0..<9).map { i in
            TimelineEvent(id: "x\(i)", kind: .pushed, actor: "pvesela", at: base.addingTimeInterval(Double(i) * 60), detail: "force-pushed")
        }
        let (x, _) = aiModel()
        x.apply(data)   // the insights held stay while the newer generation (never answered here) runs
        x.selectTab(.mention)
        guard x.setAside.first?.key == a else { check(false, "set-aside list kept after a reload"); return }
        x.ui.setAsideOpen = true
        x.ui.focus = .setAside(a)
        let entry = x.setAside[0].entry
        let collapsed = x.timeline(for: entry)
        check(x.selectedIsCollapsible && collapsed.collapsible && collapsed.rows.contains { if case .earlier = $0 { return true }; return false },
              "a long set-aside timeline has the earlier-events row")
        x.handle(.space)
        check(x.ui.expanded.contains(a) && x.timeline(for: entry).rows.count == 9, "space expands the set-aside card")
        x.handle(.space)
        check(!x.ui.expanded.contains(a) && x.ui.focus == .setAside(a), "space collapses it again")
        x.ui.focus = .setAside(b)
        x.handle(.space)
        check(x.ui.expanded.isEmpty && !x.selectedIsCollapsible, "space on a short card: nothing")
    }

    private static func aiSetAside() {
        let store = InMemoryOverruleStore()
        let (m, _) = aiModel(overrules: store)
        var opened: [String] = []
        var counts: [Int] = []
        m.onOpenURL = { opened.append($0) }
        m.onCountChange = { counts.append($0) }
        let all = TriageTab.allCases.map { m.entries($0).count }
        check(all == [2, 6, 2, 3, 2, 2] && m.totalCount == 17, "set-aside entries leave the tabs and the counts \(all)")
        check(m.allSetAside.map(\.key) == ["acme/web#1444", "acme/api#870", "acme/web#1431", "acme/infra#298", "acme/docs#205"], "set-aside order: tab, then display")
        check(m.allSetAside[0].reason == "Bot rebased it, nothing asked of you", "reason kept")
        m.selectTab(.mention)
        m.handle(.down); m.handle(.down); check(m.ui.focus == .setAsideHeader, "down past the last entry")
        m.handle(.space); m.handle(.down); check(m.ui.focus == .setAside("acme/web#1431"), "expanded, first row")
        m.handle(.down); m.handle(.enter); check(opened == ["https://github.com/acme/infra/issues/298"], "enter opens on GitHub")
        m.handle(.delete)
        check(m.states["acme/infra#298"]?.doneAt != nil && m.setAside.count == 2 && m.toast?.text == "Marked done", "backspace marks done, toast")
        check(m.ui.focus == .setAside("acme/docs#205"), "the next row is selected")
        m.handle(.undo)
        check(m.setAside.count == 3 && m.ui.focus == .setAside("acme/infra#298") && m.ui.setAsideOpen, "undo: the row is back and selected")
        // overrule
        m.handle(.returnToTab)
        check(m.entries(.mention).contains { $0.key == "acme/infra#298" } && m.setAside.count == 2 && store.keys == ["acme/infra#298"], "R: back in its tab, saved")
        check(m.totalCount == 18 && counts.last == 18 && m.toast?.text == "Back in \(TriageTab.mention.title)", "R: counts and toast")
        let again = aiModel(overrules: store).0
        check(again.entries(.mention).contains { $0.key == "acme/infra#298" }, "the overrule survives a restart")
        again.selectTab(.mention); again.select("acme/infra#298"); again.handle(.delete)
        check(store.keys.isEmpty, "done drops the overrule")
        again.handle(.undo)
        check(store.keys == ["acme/infra#298"] && again.entries(.mention).contains { $0.key == "acme/infra#298" }, "undo brings it back")
        // dismissed down to zero: the row goes
        let (z, _) = aiModel()
        z.selectTab(.mention)
        z.ui.setAsideOpen = true
        z.ui.focus = .setAside(z.setAside[0].key)
        for _ in 0..<3 { z.handle(.delete) }
        check(z.setAside.isEmpty && !z.ui.setAsideOpen && z.ui.focus != nil, "the row disappears at zero")
        // bulk
        let (b, _) = aiModel()
        for tab in TriageTab.allCases { b.selectTab(tab); b.handle(.doneTab) }
        check(b.totalCount == 0 && b.allSetAside.count == 5 && !b.isAllClear, "tab done leaves set-aside entries; no global all-done while they exist")
        b.handle(.doneAll)
        check(b.allSetAside.isEmpty && b.isAllClear && b.toast?.text == "5 marked done in all tabs", "everything done takes them")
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
        check(m.startHere.isEmpty && m.allSetAside.count == 5, "Start here off: no lines, the rest stays")
        let before = m.ui
        m.handle(.startHere(0)); check(m.ui == before, "Start here off: 1 does nothing")
        s.ai.entrySummaries = false
        m.updateSettings(s)
        check(m.timeline(for: m.entries(.direct)[1]).aiSummary == nil, "Entry summaries off")
        s.ai.setAsideUnimportant = false
        m.updateSettings(s)
        check(m.allSetAside.isEmpty && m.entries(.team).count == 7, "Set aside off: entries back in the tabs")
        s = DemoData.aiSettings
        m.updateSettings(s)
        check(m.startHere.count == 3 && m.allSetAside.count == 5, "toggles back on: everything back")
        let asked = requests().count
        s.ai.provider = .off
        m.updateSettings(s)
        check(m.insights == nil && m.startHere.isEmpty && m.allSetAside.isEmpty && m.aiError == nil && !m.aiBusy, "provider off: nothing of AI")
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

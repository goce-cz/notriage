import Foundation
import NotriageCore

/// A key press, already translated from the raw event.
enum KeyAction: Equatable {
    case up, down, nextTab, prevTab, right, left, enter, escape, delete, space, undo
    /// Shift+Backspace: every visible entry of the active tab done. Cmd+Shift+Backspace: of every tab (every tab's set-aside entries included).
    case doneTab, doneAll
    /// 1, 2, 3: go to the entry of that "Start here" line (0-based here).
    case startHere(Int)
    /// R: a set-aside entry goes back to its tab (the model is overruled for it).
    case returnToTab
    /// X: the focused entry's mark on or off (multi-select; see `UIState.marked`).
    case toggleMark
    /// Shift+Up / Shift+Down (Shift+K / Shift+J): move and extend the marks over the entries passed.
    case extendUp, extendDown
    /// Cmd+A: every entry of the active tab marked.
    case markAll

    /// Raw key to action, as in the mock: arrows and j/k/h/l, Tab / Shift+Tab, Enter, Esc, Backspace / Delete, Space, Cmd+Z,
    /// plus Shift+Backspace / Shift+Delete (tab done) and Cmd+Shift+Backspace / Cmd+Shift+Delete (everything done),
    /// and for marking several entries X, Shift+Up / Shift+Down (Shift+K / Shift+J) and Cmd+A.
    /// Other modifier combinations are not ours. Pure, so the self check can exercise it.
    static func from(keyCode: UInt16, characters: String?, command: Bool, control: Bool, option: Bool, shift: Bool) -> KeyAction? {
        if (keyCode == 51 || keyCode == 117) && shift && !option && !control { return command ? .doneAll : .doneTab }
        if command && !option && !control {
            switch characters?.lowercased() {
            case "z": return .undo
            case "a": return shift ? nil : .markAll
            default: return nil
            }
        }
        if command || control || option { return nil }
        switch keyCode {
        case 126: return shift ? .extendUp : .up
        case 125: return shift ? .extendDown : .down
        case 124: return .right
        case 123: return .left
        case 48: return shift ? .prevTab : .nextTab
        case 36, 76: return .enter
        case 53: return .escape
        case 51, 117: return .delete
        case 49: return .space
        default: break
        }
        switch characters?.lowercased() {
        case "1": return .startHere(0)
        case "2": return .startHere(1)
        case "3": return .startHere(2)
        case "r": return .returnToTab
        case "x": return .toggleMark
        case "j": return shift ? .extendDown : .down
        case "k": return shift ? .extendUp : .up
        case "l": return .right
        case "h": return .left
        default: return nil
        }
    }
}

/// What the view model must do after a key: the parts that touch the store, the browser or the window.
enum Effect: Equatable {
    case open(String)          // entry key
    case snooze(String, Int)   // entry key, option index
    case done(String)
    /// Entry keys, in display order; `allTabs` tells the tab-wide action from the global one (for the toast).
    case doneBatch([String], allTabs: Bool)
    /// The set-aside row acted on as a whole: every set-aside entry of the active tab (display order) snoozed to one option, or done.
    case snoozeSetAside([String], Int)
    case doneSetAside([String])
    /// "Address with agent": the entries (one card, or every set-aside entry from its row) go to the thread picker.
    /// An array so that a multi-selection can use the same path.
    case address([String])
    /// "Copy for agent": the hand-off message for the entries goes to the pasteboard; nothing is marked. An array like
    /// `address`.
    case copy([String])
    /// A set-aside entry back to its tab.
    case returnToTab(String)
    /// The marked entries (display order) snoozed to one option, or done: one undo step, one toast.
    case snoozeMarked([String], Int)
    case doneMarked([String])
    case undo
    case close
}

/// What the keyboard is on. The arrows move through one list: the "Start here" lines, the active tab's entries,
/// then the set-aside row and (when expanded) its rows.
enum Focus: Hashable {
    /// The n-th "Start here" line as shown (0-based).
    case summary(Int)
    case entry(String)
    /// "5 updates set aside as unimportant".
    case setAsideHeader
    case setAside(String)
}

/// The UI state the keys act on.
struct UIState: Equatable {
    var tab: TriageTab = .direct
    var focus: Focus?
    /// The selected entry of the active tab, nil when the focus is elsewhere (a summary line, the set-aside row).
    /// Setting it puts the focus on that entry.
    var selected: String? {
        get { if case .entry(let k)? = focus { return k }; return nil }
        set { focus = newValue.map(Focus.entry) }
    }
    /// The entry card the keyboard is on: a tab entry or an expanded set-aside entry (both slide, open, expand the
    /// same way). nil on a "Start here" line, the set-aside row, or nothing.
    var card: String? {
        switch focus {
        case .entry(let k)?, .setAside(let k)?: return k
        default: return nil
        }
    }
    /// What slides on the slide axis: the entry card the keyboard is on, or the set-aside row (`setAsideHeaderKey`),
    /// which slides like a card and acts on every set-aside entry of the tab at once. nil on a "Start here" line or nothing.
    var slideTarget: String? { focus == .setAsideHeader ? Self.setAsideHeaderKey : card }
    /// The set-aside row's key on the slide axis (drag, offsets, frames). Never an entry key.
    static let setAsideHeaderKey = "§set-aside"
    /// Where the selected entry's card stands on its one horizontal axis:
    /// n < 0 = the n-th step left of rest pending (`LeftStep`, see `NavContext.leftActions`): address and copy when they
    /// exist, nearest first, then done, the last step (card nudged left, the step's label in the gap on its right), 0 = at rest,
    /// n > 0 = snooze in progress with the n-th option as the pick (card nudged right, option labels on its left).
    var slide = 0
    /// The snooze pick, 0 when no snooze is in progress (also while a left step is pending).
    var snoozeStep: Int { max(0, slide) }
    /// Done pending: the card at the last step left.
    func isDonePending(_ ctx: NavContext) -> Bool { leftStep(ctx) == .done }
    /// The left step pending (address, copy, done), nil at rest or snoozing.
    func leftStep(_ ctx: NavContext) -> LeftStep? { SlideAxis.leftStep(at: slide, ctx.leftActions) }
    /// Entries whose earlier events are shown.
    var expanded: Set<String> = []
    /// The active tab's set-aside row is expanded into its cards. Each tab has its own row: another tab starts collapsed.
    var setAsideOpen = false
    /// Entries of the active tab marked for a multi-entry action (X, Shift+arrows, Cmd+A, long press, Cmd+click).
    /// Not `selected`, which is the one entry the keyboard is on. While any are marked, the slide and the keys that act
    /// on entries act on all of them, whichever entry has the focus (see `actsOnMarked`). Set-aside entries are never marked.
    var marked: Set<String> = []
    /// Where Shift+arrow marking started, and the marks there were before it: the range from the anchor to the focus
    /// is added to them, so going back over entries unmarks them again, as in a list. nil after any other key.
    var markAnchor: String?
    var markBase: Set<String> = []
    /// The marks are what the slide and the entry keys act on: some are marked and the focus is not on the set-aside
    /// row (which acts on every set-aside entry, as before).
    var actsOnMarked: Bool { !marked.isEmpty && focus != .setAsideHeader }

    init(tab: TriageTab = .direct, selected: String? = nil, slide: Int = 0, expanded: Set<String> = []) {
        self.tab = tab
        self.focus = selected.map(Focus.entry)
        self.slide = slide
        self.expanded = expanded
    }
}

/// What the reducer needs to know about the data.
struct NavContext: Equatable {
    var entries: [TriageTab: [String]]   // visible entry keys per tab, in display order (set-aside entries not included)
    var optionCount: Int
    var collapsible: Set<String>         // entries (tab or set-aside) with an "earlier events" row
    /// The jump target of each "Start here" line shown, top to bottom (its first visible entry).
    var startHere: [String] = []
    /// Set-aside entry keys per tab, in display order: the row at the bottom of a tab lists that tab's.
    var setAside: [TriageTab: [String]] = [:]
    /// "Address with agent" is the first step left (on in settings, with a provider available).
    var addressAvailable = false
    /// "Copy for agent" is the step after address (the first one without a provider): Address on in settings.
    var copyAvailable = false
    /// The tabs there are, in display order.
    var tabs = TriageTab.allCases
    /// The steps left of rest, nearest first.
    var leftActions: [LeftStep] { LeftStep.available(address: addressAvailable, copy: copyAvailable) }
    /// How many steps left of rest exist.
    var leftSteps: Int { leftActions.count }
    func keys(_ tab: TriageTab) -> [String] { entries[tab] ?? [] }
    /// The set-aside entries of `tab` (its set-aside row; none: no row).
    func aside(_ tab: TriageTab) -> [String] { setAside[tab] ?? [] }

    /// Everything the arrows move through on `tab`, top to bottom.
    func navList(_ tab: TriageTab, setAsideOpen: Bool) -> [Focus] {
        var list = startHere.indices.map(Focus.summary) + keys(tab).map(Focus.entry)
        if !aside(tab).isEmpty {
            list.append(.setAsideHeader)
            if setAsideOpen { list += aside(tab).map(Focus.setAside) }
        }
        return list
    }

    /// The tab to show `key` in: the active one when it has it, else the first that does.
    func tab(of key: String, preferring tab: TriageTab) -> TriageTab? {
        if keys(tab).contains(key) { return tab }
        return TriageTab.allCases.first { keys($0).contains(key) }
    }
}

/// The keyboard behaviour of the panel as a pure function: (state, key) -> (state, effect).
enum KeyReducer {
    static func reduce(_ state: UIState, _ key: KeyAction, _ ctx: NavContext) -> (UIState, Effect?) {
        var s = normalized(state, ctx)
        let keys = ctx.keys(s.tab)
        let index = s.selected.flatMap { keys.firstIndex(of: $0) }

        switch key {
        case .up, .down:
            s.slide = 0   // moving to another entry cancels a snooze or a pending done
            s.markAnchor = nil
            let list = ctx.navList(s.tab, setAsideOpen: s.setAsideOpen)
            guard let f = s.focus, let i = list.firstIndex(of: f) else {
                // Nothing selected: the first entry (or the set-aside row), else the last "Start here" line.
                s.focus = list.first { if case .summary = $0 { return false }; return true } ?? list.last
                return (s, nil)
            }
            s.focus = list[max(0, min(list.count - 1, i + (key == .down ? 1 : -1)))]
        case .nextTab, .prevTab:
            let all = ctx.tabs
            let i = all.firstIndex(of: s.tab) ?? 0
            let d = key == .nextTab ? 1 : -1
            switchTab(&s, to: all[(i + d + all.count) % all.count])
            s.slide = 0
            s.selected = ctx.keys(s.tab).first
        case .right:
            // done <- copy <- address <- rest -> option 1 -> option 2 ...: Right goes one step back towards rest, then on.
            if s.slideTarget != nil || s.actsOnMarked { s.slide = s.slide < 0 ? s.slide + 1 : min(ctx.optionCount, s.slide + 1) }
        case .left:
            // From a snooze, one option back (the first option goes back to rest); from rest, address pending, then copy
            // (those that exist), then done, where it stops.
            if s.slide > 0 { s.slide -= 1 } else if s.slideTarget != nil || s.actsOnMarked { s.slide = max(-ctx.leftSteps, s.slide - 1) }
        case .escape:
            // A slide first, then the marks, then the panel.
            if s.slide != 0 { s.slide = 0 } else if !s.marked.isEmpty { clearMarks(&s) } else { return (s, .close) }
        case .enter:
            // Mid-slide with marks: the slide's action for every marked entry (at rest Enter opens the focused one).
            if s.actsOnMarked && s.slide != 0 {
                let batch = markedKeys(s, ctx)
                if s.slide > 0 { return (removingMarked(s, ctx), .snoozeMarked(batch, s.slide - 1)) }
                switch s.leftStep(ctx) {
                case .address?: s.slide = 0; clearMarks(&s); return (s, .address(batch))
                case .copy?: s.slide = 0; clearMarks(&s); return (s, .copy(batch))
                case .done?: return (removingMarked(s, ctx), .doneMarked(batch))
                case nil: s.slide = 0; return (s, nil)
                }
            }
            switch s.focus {
            case .summary(let n)?: return (jump(s, to: n, ctx), nil)
            case .setAsideHeader?:
                // Mid-slide, Enter confirms it for every set-aside entry; at rest it expands or collapses the section.
                if s.slide > 0 { return (removingAllSetAside(s), .snoozeSetAside(ctx.aside(s.tab), s.slide - 1)) }
                switch s.leftStep(ctx) {
                case .address?: s.slide = 0; return (s, .address(ctx.aside(s.tab)))
                case .copy?: s.slide = 0; return (s, .copy(ctx.aside(s.tab)))
                case .done?: return (removingAllSetAside(s), .doneSetAside(ctx.aside(s.tab)))
                case nil: break
                }
                s.setAsideOpen.toggle(); return (s, nil)
            case .setAside(let k)?:
                // A set-aside card confirms its slide like an entry; the focus then moves along the set-aside list.
                if s.slide > 0 { return (removingSetAside(s, k, ctx), .snooze(k, s.slide - 1)) }
                switch s.leftStep(ctx) {
                case .address?: s.slide = 0; return (s, .address([k]))
                case .copy?: s.slide = 0; return (s, .copy([k]))
                case .done?: return (removingSetAside(s, k, ctx), .done(k))
                case nil: break
                }
                return (s, .open(k))
            default: break
            }
            guard let sel = s.selected, let index else { return (s, nil) }
            if s.slide > 0 {
                let option = s.slide - 1
                return (removing(s, at: index, keys), .snooze(sel, option))
            }
            // Address and copy: the entry stays in the inbox (and selected); the card goes back to rest.
            switch s.leftStep(ctx) {
            case .address?: s.slide = 0; return (s, .address([sel]))
            case .copy?: s.slide = 0; return (s, .copy([sel]))
            case .done?: return (removing(s, at: index, keys), .done(sel))
            case nil: break
            }
            return (s, .open(sel))
        case .delete:
            if s.actsOnMarked { return (removingMarked(s, ctx), .doneMarked(markedKeys(s, ctx))) }
            if case .setAside(let k)? = s.focus { return (removingSetAside(s, k, ctx), .done(k)) }
            if s.focus == .setAsideHeader { return (removingAllSetAside(s), .doneSetAside(ctx.aside(s.tab))) }
            guard let sel = s.selected, let index else { return (s, nil) }
            return (removing(s, at: index, keys), .done(sel))
        case .space:
            if s.focus == .setAsideHeader { s.setAsideOpen.toggle(); return (s, nil) }
            guard let sel = s.card, ctx.collapsible.contains(sel) else { return (s, nil) }
            if s.expanded.contains(sel) { s.expanded.remove(sel) } else { s.expanded.insert(sel) }
        case .doneTab, .doneAll:
            // Like the other keys that act on entries, not while a snooze or a done is pending; nothing to mark, nothing happens.
            guard s.slide == 0 else { return (s, nil) }
            let all = key == .doneAll
            // The tab-wide action leaves set-aside entries alone; the global one takes every tab's too.
            var batch = all ? allKeys(ctx) : keys
            if all { batch += TriageTab.allCases.flatMap { ctx.aside($0) }.filter { !batch.contains($0) } }
            guard !batch.isEmpty else { return (s, nil) }
            // Every visible entry of the scope goes; what stays selectable is the active tab's entries outside the batch (none).
            switch s.focus {
            case .entry?, nil: s.selected = keys.filter { !batch.contains($0) }.first
            case .setAside?, .setAsideHeader?: if all { s.focus = nil }
            case .summary?: break   // the lines follow their entries; normalizing moves the focus off a line that went
            }
            clearMarks(&s)   // every marked entry went with the tab
            return (s, .doneBatch(batch, allTabs: all))
        case .startHere(let n):
            guard s.slide == 0, ctx.startHere.indices.contains(n) else { return (s, nil) }
            return (jump(s, to: n, ctx), nil)
        case .returnToTab:
            guard case .setAside(let k)? = s.focus else { return (s, nil) }
            return (removingSetAside(s, k, ctx), .returnToTab(k))
        case .undo:
            s.slide = 0
            return (s, .undo)
        case .toggleMark:
            // Only a tab entry is marked; on a "Start here" line or the set-aside row (or its cards) X does nothing.
            guard let sel = s.selected, keys.contains(sel) else { return (s, nil) }
            s.slide = 0
            if s.marked.contains(sel) { s.marked.remove(sel) } else { s.marked.insert(sel) }
            s.markAnchor = nil
        case .extendUp, .extendDown:
            // Off a tab entry, a plain move (onto the first entry, out of the set-aside list, ...).
            guard let sel = s.selected, let i = keys.firstIndex(of: sel) else {
                return reduce(s, key == .extendDown ? .down : .up, ctx)
            }
            s.slide = 0
            if s.markAnchor.map({ !keys.contains($0) }) ?? true {
                s.markAnchor = sel
                s.markBase = s.marked
            }
            let j = max(0, min(keys.count - 1, i + (key == .extendDown ? 1 : -1)))
            let a = s.markAnchor.flatMap { keys.firstIndex(of: $0) } ?? i
            s.selected = keys[j]
            s.marked = s.markBase.union(keys[min(a, j)...max(a, j)])
        case .markAll:
            guard !keys.isEmpty else { return (s, nil) }
            s.slide = 0
            s.marked = Set(keys)
            s.markAnchor = nil
        }
        return (s, nil)
    }

    /// The marked entries in display order.
    static func markedKeys(_ s: UIState, _ ctx: NavContext) -> [String] { ctx.keys(s.tab).filter(s.marked.contains) }

    /// Goes to `tab`. What belongs to the tab left behind goes: the marks, and the set-aside row's expansion (each tab
    /// has its own row). The caller sets the focus.
    static func switchTab(_ s: inout UIState, to tab: TriageTab) {
        guard tab != s.tab else { return }
        s.tab = tab
        s.setAsideOpen = false
        clearMarks(&s)
    }

    static func clearMarks(_ s: inout UIState) {
        s.marked = []
        s.markAnchor = nil
        s.markBase = []
    }

    /// The marked entries went (snoozed or done): the marks are cleared and a focused entry among them hands the focus
    /// to the next entry that stays, else the one before it, else none. A focus elsewhere stays.
    private static func removingMarked(_ state: UIState, _ ctx: NavContext) -> UIState {
        var s = state
        s.slide = 0
        let keys = ctx.keys(s.tab)
        if let sel = s.selected, s.marked.contains(sel), let i = keys.firstIndex(of: sel) {
            let stays = { (k: String) in !s.marked.contains(k) }
            s.selected = keys[(i + 1)...].first(where: stays) ?? keys[..<i].last(where: stays)
        }
        clearMarks(&s)
        return s
    }

    /// To the entry of "Start here" line `n`, on its tab.
    private static func jump(_ state: UIState, to n: Int, _ ctx: NavContext) -> UIState {
        var s = state
        let key = ctx.startHere[n]
        guard let tab = ctx.tab(of: key, preferring: s.tab) else { return s }
        switchTab(&s, to: tab)
        s.slide = 0
        s.selected = key
        return s
    }

    /// A set-aside card went (done, snoozed, or back to its tab): the next card, else the previous one, else the
    /// list closes (and normalizing puts the focus on the first entry).
    private static func removingSetAside(_ state: UIState, _ key: String, _ ctx: NavContext) -> UIState {
        var s = state
        s.slide = 0
        let rows = ctx.aside(s.tab)
        guard let i = rows.firstIndex(of: key) else { return s }
        if i + 1 < rows.count { s.focus = .setAside(rows[i + 1]) }
        else if i > 0 { s.focus = .setAside(rows[i - 1]) }
        else { s.focus = nil; s.setAsideOpen = false }
        return s
    }

    /// The tab's whole set-aside list went (from its row): the section closes and the focus goes to the first entry of the
    /// tab (by normalizing, once the list is empty).
    private static func removingAllSetAside(_ state: UIState) -> UIState {
        var s = state
        s.slide = 0
        s.focus = nil
        s.setAsideOpen = false
        return s
    }

    /// Selection moves to the next entry, or the previous one at the end of the list.
    private static func removing(_ state: UIState, at index: Int, _ keys: [String]) -> UIState {
        var s = state
        s.slide = 0
        if index + 1 < keys.count { s.selected = keys[index + 1] } else if index > 0 { s.selected = keys[index - 1] } else { s.selected = nil }
        return s
    }

    /// Visible keys of every tab, in tab order then display order, each once.
    static func allKeys(_ ctx: NavContext) -> [String] {
        var seen = Set<String>()
        return TriageTab.allCases.flatMap { ctx.keys($0) }.filter { seen.insert($0).inserted }
    }

    /// The focus always names something shown: an entry of the active tab, a "Start here" line, the set-aside row or
    /// one of its rows (while expanded). When it does not, the first entry of the tab (nil when the tab is empty).
    static func normalized(_ state: UIState, _ ctx: NavContext) -> UIState {
        var s = state
        // The active tab went (switched off in settings): the first tab with something in it.
        if !ctx.tabs.contains(s.tab), let tab = ctx.tabs.first(where: { !ctx.keys($0).isEmpty }) ?? ctx.tabs.first {
            switchTab(&s, to: tab)
            s.focus = nil
            s.slide = 0
        }
        let aside = ctx.aside(s.tab)
        if aside.isEmpty { s.setAsideOpen = false }
        let keys = ctx.keys(s.tab)
        // Marks on entries that left the tab (snoozed, done, synced away, done by an agent) are dropped.
        if !s.marked.isEmpty || s.markAnchor != nil {
            s.marked.formIntersection(keys)
            if s.marked.isEmpty || s.markAnchor.map({ !keys.contains($0) }) == true { s.markAnchor = nil; s.markBase = [] }
            s.markBase.formIntersection(keys)
        }
        switch s.focus {
        case .entry(let k)?:
            if keys.contains(k) { return s }
        case .summary(let n)?:
            if ctx.startHere.indices.contains(n) { return s }
            if !ctx.startHere.isEmpty { s.focus = .summary(ctx.startHere.count - 1); s.slide = 0; return s }
        case .setAsideHeader?:
            if !aside.isEmpty { return s }
        case .setAside(let k)?:
            if s.setAsideOpen && aside.contains(k) { return s }
            if !aside.isEmpty { s.focus = .setAsideHeader; s.slide = 0; return s }
        case nil:
            break
        }
        s.selected = keys.first
        s.slide = 0
        return s
    }

    /// A pointer drag or trackpad swipe let go with the card at slide position `slide` (see `SlideAxis`):
    /// a snooze step confirms that snooze, address pending opens the picker, copy pending copies, done pending (or
    /// anywhere past the last step) marks done, rest does nothing.
    /// The same path as Enter.
    static func release(_ state: UIState, at slide: Int, _ ctx: NavContext) -> (UIState, Effect?) {
        var s = normalized(state, ctx)
        s.slide = max(-ctx.leftSteps, min(ctx.optionCount, slide))
        guard s.slide != 0 else { return (s, nil) }
        return reduce(s, .enter, ctx)
    }

    /// A double click on an entry: select it and act as Enter at rest (open it).
    static func doubleClick(_ state: UIState, on key: String, _ ctx: NavContext) -> (UIState, Effect?) {
        var s = normalized(state, ctx)
        guard ctx.keys(s.tab).contains(key) else { return (s, nil) }
        s.selected = key
        s.slide = 0
        return reduce(s, .enter, ctx)
    }
}

import Foundation
import NotriageCore

/// A key press, already translated from the raw event.
enum KeyAction: Equatable {
    case up, down, nextTab, prevTab, right, left, enter, escape, delete, space, undo
    /// Shift+Backspace: every visible entry of the active tab done. Cmd+Shift+Backspace: of every tab.
    case doneTab, doneAll

    /// Raw key to action, as in the mock: arrows and j/k/h/l, Tab / Shift+Tab, Enter, Esc, Backspace / Delete, Space, Cmd+Z,
    /// plus Shift+Backspace / Shift+Delete (tab done) and Cmd+Shift+Backspace / Cmd+Shift+Delete (everything done).
    /// Other modifier combinations are not ours. Pure, so the self check can exercise it.
    static func from(keyCode: UInt16, characters: String?, command: Bool, control: Bool, option: Bool, shift: Bool) -> KeyAction? {
        if (keyCode == 51 || keyCode == 117) && shift && !option && !control { return command ? .doneAll : .doneTab }
        if command && !option && !control { return characters?.lowercased() == "z" ? .undo : nil }
        if command || control || option { return nil }
        switch keyCode {
        case 126: return .up
        case 125: return .down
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
        case "j": return .down
        case "k": return .up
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
    case undo
    case close
}

/// The UI state the keys act on.
struct UIState: Equatable {
    var tab: TriageTab = .direct
    var selected: String?
    /// 0 = no snooze in progress; n = the n-th option is the pick.
    var snoozeStep = 0
    /// Entries whose earlier events are shown.
    var expanded: Set<String> = []
}

/// What the reducer needs to know about the data.
struct NavContext: Equatable {
    var entries: [TriageTab: [String]]   // visible entry keys per tab, in display order
    var optionCount: Int
    var collapsible: Set<String>         // entries with an "earlier events" row
    func keys(_ tab: TriageTab) -> [String] { entries[tab] ?? [] }
}

/// The keyboard behaviour of the panel as a pure function: (state, key) -> (state, effect).
enum KeyReducer {
    static func reduce(_ state: UIState, _ key: KeyAction, _ ctx: NavContext) -> (UIState, Effect?) {
        var s = normalized(state, ctx)
        let keys = ctx.keys(s.tab)
        let index = s.selected.flatMap { keys.firstIndex(of: $0) }

        switch key {
        case .up, .down:
            s.snoozeStep = 0   // moving to another entry cancels a snooze
            guard let index else { s.selected = keys.first; return (s, nil) }
            let next = index + (key == .down ? 1 : -1)
            s.selected = keys[max(0, min(keys.count - 1, next))]
        case .nextTab, .prevTab:
            let all = TriageTab.allCases
            let i = all.firstIndex(of: s.tab) ?? 0
            let d = key == .nextTab ? 1 : -1
            s.tab = all[(i + d + all.count) % all.count]
            s.snoozeStep = 0
            s.selected = ctx.keys(s.tab).first
        case .right:
            if s.selected != nil { s.snoozeStep = min(ctx.optionCount, s.snoozeStep + 1) }
        case .left:
            s.snoozeStep = max(0, s.snoozeStep - 1)
        case .escape:
            if s.snoozeStep > 0 { s.snoozeStep = 0 } else { return (s, .close) }
        case .enter:
            guard let sel = s.selected, let index else { return (s, nil) }
            if s.snoozeStep > 0 {
                let option = s.snoozeStep - 1
                return (removing(s, at: index, keys), .snooze(sel, option))
            }
            return (s, .open(sel))
        case .delete:
            guard let sel = s.selected, let index else { return (s, nil) }
            return (removing(s, at: index, keys), .done(sel))
        case .space:
            guard let sel = s.selected, ctx.collapsible.contains(sel) else { return (s, nil) }
            if s.expanded.contains(sel) { s.expanded.remove(sel) } else { s.expanded.insert(sel) }
        case .doneTab, .doneAll:
            // Like the other keys that act on entries, not while a snooze is being picked; nothing to mark, nothing happens.
            guard s.snoozeStep == 0 else { return (s, nil) }
            let all = key == .doneAll
            let batch = all ? allKeys(ctx) : keys
            guard !batch.isEmpty else { return (s, nil) }
            // Every visible entry of the scope goes; what stays selectable is the active tab's entries outside the batch (none).
            let left = keys.filter { !batch.contains($0) }
            s.selected = left.first
            return (s, .doneBatch(batch, allTabs: all))
        case .undo:
            s.snoozeStep = 0
            return (s, .undo)
        }
        return (s, nil)
    }

    /// Selection moves to the next entry, or the previous one at the end of the list.
    private static func removing(_ state: UIState, at index: Int, _ keys: [String]) -> UIState {
        var s = state
        s.snoozeStep = 0
        if index + 1 < keys.count { s.selected = keys[index + 1] } else if index > 0 { s.selected = keys[index - 1] } else { s.selected = nil }
        return s
    }

    /// Visible keys of every tab, in tab order then display order, each once.
    static func allKeys(_ ctx: NavContext) -> [String] {
        var seen = Set<String>()
        return TriageTab.allCases.flatMap { ctx.keys($0) }.filter { seen.insert($0).inserted }
    }

    /// Selection always names an entry of the active tab (the first one when it does not).
    static func normalized(_ state: UIState, _ ctx: NavContext) -> UIState {
        var s = state
        let keys = ctx.keys(s.tab)
        if let sel = s.selected, keys.contains(sel) { return s }
        s.selected = keys.first
        s.snoozeStep = 0
        return s
    }
}

import Foundation
import Observation
import NotriageCore

/// One row of an entry's timeline as shown.
enum TimelineRow: Identifiable {
    case event(TimelineEvent)
    case earlier(count: Int, label: String)
    var id: String {
        switch self {
        case .event(let e): return e.id
        case .earlier: return "earlier"
        }
    }
}

/// The timeline part of an entry: the "New since" label and the rows to draw.
struct EntryTimeline {
    var since: String?
    var rows: [TimelineRow]
    var collapsible: Bool
}

/// The panel's state: data, what is hidden, selection, snooze step, toast and undo.
/// Keys go through KeyReducer (pure); the effects that touch the store or AppKit are applied here.
@MainActor @Observable
final class PanelModel {
    struct Toast: Equatable {
        var id = UUID()
        var text: String
        var canUndo: Bool
    }

    /// More new events than this collapse into an "N earlier events" row plus the latest few.
    static let collapseAbove = 6
    static let keepLatest = 3

    private(set) var data: PanelData?
    private(set) var visible: [TriageTab: [Entry]] = [:]
    private(set) var states: [String: ItemState] = [:]
    private(set) var options: [SnoozeOption] = []
    private(set) var errorText: String?
    private(set) var isLoading = false
    private(set) var loadedAt: Date?
    private(set) var toast: Toast?
    private(set) var isOpen = false
    var ui = UIState()
    /// One undo step: the states as they were before one action. A single done or snooze holds one state;
    /// a bulk done holds every state of the batch plus the tab and selection to go back to.
    struct UndoStep {
        var states: [ItemState]
        var tab: TriageTab?
        var selected: String?
    }
    private var undoStack: [UndoStep] = []
    private var shownTabs: Set<TriageTab> = []

    @ObservationIgnored private let store: StateStore
    @ObservationIgnored private let source: PanelDataSource
    @ObservationIgnored private let hide: HideFunction
    @ObservationIgnored private let makeOptions: (Date) -> [SnoozeOption]
    @ObservationIgnored let clock: () -> Date
    /// Set by the app: open a URL, close the panel, update the menu bar count.
    @ObservationIgnored var onOpenURL: (String) -> Void = { _ in }
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onCountChange: (Int) -> Void = { _ in }

    init(source: PanelDataSource, store: StateStore, hide: @escaping HideFunction, options: @escaping (Date) -> [SnoozeOption],
         clock: @escaping () -> Date = Date.init, storeError: String? = nil) {
        self.source = source
        self.store = store
        self.hide = hide
        self.makeOptions = options
        self.clock = clock
        self.errorText = storeError
        do { states = try store.all() } catch { errorText = "Could not read saved state: \(error)" }
    }

    // MARK: - Derived values for the views

    var now: Date { clock() }
    var timeFormat: TimeFormat { TimeFormat(now: clock()) }
    var canUndo: Bool { !undoStack.isEmpty }
    var totalCount: Int { visible.values.reduce(0) { $0 + $1.count } }
    func entries(_ tab: TriageTab) -> [Entry] { visible[tab] ?? [] }
    var optionLabels: [String] { options.map(\.label) }

    /// Every tab is empty (after a load): the panel shows the global "All done" state instead of the per-tab one.
    var isAllClear: Bool { data != nil && totalCount == 0 }

    /// The bottom bar offers "⇧⌫ All done" only when it saves keystrokes: 2 or more entries, no snooze in progress.
    static func showsTabDoneHint(count: Int, snoozeStep: Int) -> Bool { count >= 2 && snoozeStep == 0 }
    var showsTabDoneHint: Bool { Self.showsTabDoneHint(count: entries(ui.tab).count, snoozeStep: ui.snoozeStep) }

    /// When the next snoozed entry of the current data wakes, if any.
    var nextWake: Date? {
        guard let data else { return nil }
        let now = clock()
        let keys = Set(data.snapshot.items.map(\.key) + data.snapshot.mentions.map { itemKey(repo: $0.repo, number: $0.number) })
        return states.values.filter { $0.doneAt == nil && keys.contains($0.key) }.compactMap(\.snoozedUntil).filter { $0 > now }.min()
    }

    /// "Next: Tomorrow 9:00" under the global all-done line, nil when nothing is snoozed.
    var nextWakeLine: String? { nextWake.map { "Next: \(Self.wakeLabel($0, now: clock()))" } }

    /// Like the snooze options: "Today 16:00", "Tomorrow 9:00", "Thu 9:00", "3 Jan 9:00".
    static func wakeLabel(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "H:mm"
        let time = f.string(from: date)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 99
        switch days {
        case ...0: return "Today \(time)"
        case 1: return "Tomorrow \(time)"
        case 2..<7: f.dateFormat = "EEE"
        default: f.dateFormat = "d MMM"
        }
        return "\(f.string(from: date)) \(time)"
    }

    /// Toast after a bulk done: "5 marked done", "1 marked done", "12 marked done in all tabs".
    static func batchToast(count: Int, allTabs: Bool) -> String { "\(count) marked done" + (allTabs ? " in all tabs" : "") }

    func timeline(for entry: Entry) -> EntryTimeline {
        let all = data?.timelines[entry.key] ?? []
        let seen = states[entry.key]?.lastSeenAt
        let new = events(all, since: seen)
        let fmt = timeFormat
        let since = (seen != nil && !new.isEmpty) ? seen.map { "New since \(fmt.clock($0))" } : nil
        guard new.count > Self.collapseAbove else { return EntryTimeline(since: since, rows: new.map { .event($0) }, collapsible: false) }
        if ui.expanded.contains(entry.key) { return EntryTimeline(since: since, rows: new.map { .event($0) }, collapsible: true) }
        let hidden = new.dropLast(Self.keepLatest)
        let label: String
        if let first = hidden.first, let last = hidden.last {
            label = "\(hidden.count) earlier events · \(fmt.clock(first.at, todayWord: true)) to \(fmt.clock(last.at, todayWord: true))"
        } else {
            label = "\(hidden.count) earlier events"
        }
        return EntryTimeline(since: since, rows: [.earlier(count: hidden.count, label: label)] + new.suffix(Self.keepLatest).map { .event($0) }, collapsible: true)
    }

    var navContext: NavContext {
        var collapsible = Set<String>()
        for e in entries(ui.tab) where events(data?.timelines[e.key] ?? [], since: states[e.key]?.lastSeenAt).count > Self.collapseAbove {
            collapsible.insert(e.key)
        }
        return NavContext(entries: visible.mapValues { $0.map(\.key) }, optionCount: options.count, collapsible: collapsible)
    }

    var selectedIsCollapsible: Bool { ui.selected.map { navContext.collapsible.contains($0) } ?? false }

    // MARK: - Loading

    /// Loads in the background; on failure keeps the last good data and shows a quiet line.
    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        let source = self.source
        Task.detached(priority: .userInitiated) {
            let outcome: Result<PanelData, LoadFailure>
            do { outcome = .success(try source.load()) } catch { outcome = .failure(LoadFailure(message: String(describing: error))) }
            await self.finishLoad(outcome)
        }
    }

    private func finishLoad(_ outcome: Result<PanelData, LoadFailure>) {
        isLoading = false
        switch outcome {
        case .success(let d):
            apply(d)
            NSLog("Notriage: loaded %d items, %d entries shown", d.snapshot.items.count, totalCount)
        case .failure(let f):
            NSLog("Notriage: refresh failed: %@", f.message)
            let when = loadedAt.map { " · showing data from \(timeFormat.clock($0))" } ?? ""
            errorText = "Could not refresh: \(f.message)\(when)"
        }
    }

    /// Takes new data (synchronously; used by refresh, the demo renderer and the self check).
    func apply(_ newData: PanelData) {
        data = newData
        loadedAt = clock()
        errorText = nil
        recompute()
    }

    private func recompute() {
        guard let data else { visible = [:]; return }
        visible = hide(triage(data.snapshot), data.snapshot, states, clock())
        ui = KeyReducer.normalized(ui, navContext)
        onCountChange(totalCount)
    }

    // MARK: - Panel lifecycle

    func panelDidOpen() {
        isOpen = true
        options = makeOptions(clock())
        if entries(ui.tab).isEmpty, let first = TriageTab.allCases.first(where: { !entries($0).isEmpty }) { ui.tab = first }
        ui = KeyReducer.normalized(ui, navContext)
        ui.snoozeStep = 0
        shownTabs = [ui.tab]
    }

    /// Everything that was in front of the user counts as seen.
    func panelDidClose() {
        guard isOpen else { return }
        isOpen = false
        ui.snoozeStep = 0
        let now = clock()
        for tab in shownTabs {
            for e in entries(tab) {
                var s = states[e.key] ?? ItemState(key: e.key)
                s.lastSeenAt = now
                write(s)
            }
        }
        shownTabs = []
        ui.expanded = []
        recompute()
    }

    // MARK: - Input

    func handle(_ key: KeyAction) {
        if key == .right && ui.snoozeStep == 0 { options = makeOptions(clock()) }
        let before = KeyReducer.normalized(ui, navContext)
        let (next, effect) = KeyReducer.reduce(ui, key, navContext)
        ui = next
        shownTabs.insert(ui.tab)
        if ui.snoozeStep > 0 { toast = nil }
        if let effect { perform(effect, before: before) }
    }

    func select(_ key: String) {
        guard ui.selected != key else { return }
        ui.selected = key
        ui.snoozeStep = 0
    }

    func selectTab(_ tab: TriageTab) {
        ui.tab = tab
        ui.selected = nil
        ui = KeyReducer.normalized(ui, navContext)
        shownTabs.insert(tab)
    }

    /// The menu bar item's "Mark Tab Done" / "Mark Everything Done": the same path as the keys.
    /// With the panel closed, the tab acted on is the one the panel would open on.
    func markDone(allTabs: Bool) {
        if !isOpen, entries(ui.tab).isEmpty, let first = TriageTab.allCases.first(where: { !entries($0).isEmpty }) {
            ui.tab = first
            ui = KeyReducer.normalized(ui, navContext)
        }
        handle(allTabs ? .doneAll : .doneTab)
    }

    /// A click on a snooze label: confirm that option.
    func pickSnooze(_ step: Int) {
        ui.snoozeStep = step
        handle(.enter)
    }

    /// `before` is the UI state as it was when the key came, for the undo of a bulk done.
    private func perform(_ effect: Effect, before: UIState) {
        let now = clock()
        switch effect {
        case .open(let key):
            if let e = entry(key) { onOpenURL(e.url) }
        case .done(let key):
            var s = remember(key)
            s.doneAt = now
            write(s)
            recompute()
            show("Marked done", canUndo: true)
        case .doneBatch(let keys, let allTabs):
            // `ui` was already moved on by the reducer; undo goes back to the tab and selection from before the key.
            let previous = keys.map { states[$0] ?? ItemState(key: $0) }
            undoStack.append(UndoStep(states: previous, tab: before.tab, selected: before.selected))
            for var s in previous {
                s.doneAt = now
                write(s)
            }
            recompute()
            show(Self.batchToast(count: keys.count, allTabs: allTabs), canUndo: true)
        case .snooze(let key, let index):
            guard options.indices.contains(index) else { return }
            let option = options[index]
            var s = remember(key)
            s.snoozedUntil = option.until
            s.snoozedAt = now
            s.checksWhenSnoozed = data?.snapshot.items.first(where: { $0.key == key })?.checks
            write(s)
            recompute()
            show("Snoozed until \(inSentence(option.label))", canUndo: true)
        case .undo:
            guard let step = undoStack.popLast() else { return }
            for s in step.states { write(s) }
            recompute()
            if let tab = step.tab {
                ui.tab = tab
                ui.selected = step.selected
                ui = KeyReducer.normalized(ui, navContext)
                shownTabs.insert(tab)
            } else if let key = step.states.first?.key, let tab = TriageTab.allCases.first(where: { entries($0).contains { $0.key == key } }) {
                ui.tab = tab
                ui.selected = key
                shownTabs.insert(tab)
            }
            show(step.states.count > 1 ? "\(step.states.count) restored" : "Restored", canUndo: false)
        case .close:
            onClose()
        }
    }

    // MARK: - Helpers

    private func entry(_ key: String) -> Entry? {
        for list in visible.values { if let e = list.first(where: { $0.key == key }) { return e } }
        return nil
    }

    /// Pushes the current state on the undo stack and returns it for editing.
    private func remember(_ key: String) -> ItemState {
        let current = states[key] ?? ItemState(key: key)
        undoStack.append(UndoStep(states: [current]))
        return current
    }

    private func write(_ s: ItemState) {
        states[s.key] = s
        do { try store.put(s) } catch { errorText = "Could not save state: \(error)" }
    }

    func show(_ text: String, canUndo: Bool) {
        let t = Toast(text: text, canUndo: canUndo)
        toast = t
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.toast?.id == t.id { self?.toast = nil }
        }
    }
}

struct LoadFailure: Error { var message: String }

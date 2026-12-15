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
    private var undoStack: [ItemState] = []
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
        let (next, effect) = KeyReducer.reduce(ui, key, navContext)
        ui = next
        shownTabs.insert(ui.tab)
        if ui.snoozeStep > 0 { toast = nil }
        if let effect { perform(effect) }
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

    /// A click on a snooze label: confirm that option.
    func pickSnooze(_ step: Int) {
        ui.snoozeStep = step
        handle(.enter)
    }

    private func perform(_ effect: Effect) {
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
            guard let previous = undoStack.popLast() else { return }
            write(previous)
            recompute()
            if let tab = TriageTab.allCases.first(where: { entries($0).contains { $0.key == previous.key } }) {
                ui.tab = tab
                ui.selected = previous.key
                shownTabs.insert(tab)
            }
            show("Restored", canUndo: false)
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
        undoStack.append(current)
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

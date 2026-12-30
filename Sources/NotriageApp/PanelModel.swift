import Foundation
import CoreGraphics
import Observation
import NotriageCore

/// One row of an entry's timeline as shown.
enum TimelineRow: Identifiable {
    case event(TimelineEvent)
    /// The viewer's own consecutive events of one kind as one quiet line ("You commented · 3"); own activity "As one line".
    case own(OwnLine)
    case earlier(count: Int, label: String)
    var id: String {
        switch self {
        case .event(let e): return e.id
        case .own(let line): return line.id
        case .earlier(let n, let label): return "earlier \(n) \(label)"
        }
    }
    /// The events the row stands for (none for the "earlier" row itself).
    var events: [TimelineEvent] {
        switch self {
        case .event(let e): return [e]
        case .own(let line): return line.events
        case .earlier: return []
        }
    }
    func isOwn(viewer: String) -> Bool {
        switch self {
        case .event(let e): return NotriageCore.isOwn(e, viewer: viewer)
        case .own: return true
        case .earlier: return false
        }
    }
}

/// A run of the viewer's own events of one kind, oldest first (never empty).
struct OwnLine {
    var events: [TimelineEvent]
    var kind: TimelineKind { events[0].kind }
    var last: TimelineEvent { events[events.count - 1] }
    var id: String { "own:" + events[0].id }

    /// "You commented · 3", "You pushed 5 commits", "You approved", "You asked mkral, lhorak for review".
    var text: String {
        let n = events.count
        let count = n > 1 ? " · \(n)" : ""
        switch kind {
        case .comment: return "You commented" + count
        case .approved: return "You approved" + count
        case .changesRequested: return "You requested changes" + count
        case .pushed:
            // "2 commits" + "1 commit" -> "3 commits"; force pushes and other wordings get a count instead.
            let commits = events.map { e -> Int? in
                let words = (e.detail ?? "").split(separator: " ")
                guard words.count == 2, words[1].hasPrefix("commit"), let k = Int(words[0]) else { return nil }
                return k
            }
            if commits.allSatisfy({ $0 != nil }) {
                let total = commits.reduce(0) { $0 + ($1 ?? 0) }
                return "You pushed \(total) commit\(total == 1 ? "" : "s")"
            }
            if n == 1, (last.detail ?? "").lowercased().hasPrefix("force") { return "You force-pushed" }
            return "You pushed" + count
        case .reviewRequested:
            var names: [String] = []
            for e in events { if let d = e.detail, !d.isEmpty, !names.contains(d) { names.append(d) } }
            return names.isEmpty ? "You requested a review" + count : "You asked \(names.joined(separator: ", ")) for review"
        case .ciFailed: return "CI failed" + count
        case .ciPassed: return "CI passed" + count
        case .merged: return "You merged"
        case .closed: return "You closed" + count
        case .reopened: return "You reopened" + count
        case .readyForReview: return "You marked it ready for review"
        }
    }
}

/// The timeline part of an entry. `above` is what happened up to the last done (an "N earlier events" row, or those
/// events dimmed once expanded), `since` the "New since" divider, `rows` what came after it. Built oldest first; `arranged`
/// turns it newest first, the one place the order changes. `sections` is the order drawn, top to bottom (under `aiSummary`):
/// - oldest first: `above`, the divider, `rows` (each oldest to newest, an "N earlier events" row first);
/// - newest first: `rows`, the divider, `above` (each newest to oldest, an "N earlier events" row last).
struct EntryTimeline {
    /// The model's one sentence about a long thread, drawn first ("AI summary"); stays on top when expanded.
    var aiSummary: String?
    var above: [TimelineRow] = []
    var since: String?
    var rows: [TimelineRow]
    /// Something is hidden, or was hidden and is now shown: Space or a click toggles it.
    var collapsible: Bool
    /// The viewer's login: their events are worded "You" (own activity "In full").
    var viewer: String = ""
    /// The order `above` and `rows` are in (and drawn in).
    var order: Settings.EventOrder = .oldestFirst
    /// Shown in place of an empty timeline, so a card never looks blank without saying why.
    var emptyNote: String?
    var isEmpty: Bool { aiSummary == nil && above.isEmpty && rows.isEmpty }

    enum Section {
        /// `dimmed`: events from before the last done, shown on request.
        case rows([TimelineRow], dimmed: Bool)
        case divider(String)
    }

    /// The non-empty parts below the AI summary, top to bottom.
    var sections: [Section] {
        let old: Section? = above.isEmpty ? nil : .rows(above, dimmed: true)
        let new: Section? = rows.isEmpty ? nil : .rows(rows, dimmed: false)
        let divider = since.map(Section.divider)
        return (order == .oldestFirst ? [old, divider, new] : [new, divider, old]).compactMap { $0 }
    }

    /// The same timeline in `order`, from one built oldest first: the groups, counts and labels stay, only the direction
    /// of `above` and of `rows` flips (merged own lines keep their events oldest first inside).
    func arranged(_ order: Settings.EventOrder) -> EntryTimeline {
        guard order != self.order else { return self }
        var t = self
        t.above.reverse()
        t.rows.reverse()
        t.order = order
        return t
    }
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
    /// The tabs as shown: after snooze and done, without the entries the model set aside.
    private(set) var visible: [TriageTab: [Entry]] = [:]
    /// After snooze and done, before setting aside: what the model is shown.
    private(set) var unfiltered: [TriageTab: [Entry]] = [:]

    // AI: the last insights received (kept while a newer generation runs), and what is shown of them.
    private(set) var insights: AIInsights?
    /// A generation is running (a very quiet sign next to the AI mark).
    private(set) var aiBusy = false
    /// The last generation failed (one quiet line with Retry). Cleared by the next success or a retry.
    private(set) var aiError: AIFailure?
    /// "Retry" was clicked and its generation is running: the strip says "Summarising…" even with insights held.
    private(set) var aiRetrying = false
    /// "Start here" lines with at least one visible entry, at most three.
    private(set) var startHere: [ShownStartHere] = []
    /// Entries set aside as unimportant in every tab, in tab then display order, each once.
    private(set) var allSetAside: [SetAsideEntry] = []
    /// The set-aside entries of the active tab: the set-aside row lists only what belongs to the tab it sits in.
    var setAside: [SetAsideEntry] { allSetAside.filter { $0.entry.tab == ui.tab } }
    /// Set-aside entries the user sent back to their tab ("R"), until they are next marked done.
    private(set) var overruled: Set<String> = []
    private(set) var states: [String: ItemState] = [:]
    private(set) var options: [SnoozeOption] = []
    private(set) var errorText: String?
    private(set) var isLoading = false
    private(set) var loadedAt: Date?
    private(set) var toast: Toast?
    private(set) var isOpen = false
    var ui = UIState()
    /// A pointer drag or trackpad swipe moving a card along the slide axis. `base` is where the card stood when it
    /// started (a drag can pick up a keyboard nudge), `translation` how far the pointer has moved since.
    struct Drag: Equatable {
        var key: String
        var base: CGFloat
        var translation: CGFloat = 0
        /// Esc (or another key) during the drag: the card went back to rest; the rest of the gesture does nothing.
        var cancelled = false
        /// The card dragged is marked: every marked card moves with it and the release acts on all of them. A drag on
        /// an unmarked card moves and acts on that card alone, the marks staying as they are.
        var batch = false
        var position: CGFloat { base + translation }
    }
    private(set) var drag: Drag?
    /// "Address": the thread picker over the list, while open.
    private(set) var picker: AgentPicker?
    /// Listing threads, launching the agent, choosing a folder. The app sets the live ones (`AppDelegate.setUpAgents`);
    /// until then fakes, so demo, renders and the self check never list real threads or open a terminal.
    @ObservationIgnored var agents: AgentServices = .fake() { didSet { refreshAgentAvailability() } }
    /// Providers switched on in settings whose CLI is installed (checked when the panel opens).
    private(set) var agentProviders: [AgentProvider] = []
    /// Entry frames in the window (SwiftUI global space), for finding the entry under a trackpad swipe.
    @ObservationIgnored var entryFrames: [String: CGRect] = [:]
    /// When a link in a comment was last opened (system uptime), so a double click on a link does not also open the entry.
    @ObservationIgnored var linkOpenedAt: Double?
    /// The mark a long press toggled, and the pointer press it happened in (`PointerPress`): a drag that starts in that
    /// same press undoes it (a long press that turns into a drag is a drag).
    @ObservationIgnored private var longPressToggle: (key: String, press: Double)?
    /// One undo step: the states as they were before one action. A single done or snooze holds one state;
    /// a bulk done holds every state of the batch plus the tab and selection to go back to.
    struct UndoStep {
        var states: [ItemState]
        var tab: TriageTab?
        var selected: String?
        /// Overrules ("Return to tab") the done dropped; undo brings them back.
        var overrules: Set<String> = []
        /// A bulk action on the set-aside row: undo puts the focus back on that row, expanded or collapsed as it was.
        var setAsideRow: (open: Bool, tab: TriageTab)? = nil
        /// An action on marked entries: undo marks them again.
        var marked: Set<String> = []
    }
    private var undoStack: [UndoStep] = []

    @ObservationIgnored private let store: StateStore
    @ObservationIgnored private let source: PanelDataSource
    @ObservationIgnored private let hide: HideFunction
    @ObservationIgnored private let makeOptions: (Date, Settings.Snooze) -> [SnoozeOption]
    @ObservationIgnored private let insightsSource: InsightsSource
    @ObservationIgnored private let overruleStore: OverruleStore
    /// Counts successful loads (part of what a generation was asked for).
    @ObservationIgnored private var loadID = 0
    /// The request of the insights shown, of the generation running, and of the last failure.
    @ObservationIgnored private(set) var appliedRequest: InsightsRequest?
    @ObservationIgnored private(set) var runningRequest: InsightsRequest?
    @ObservationIgnored private(set) var failedRequest: InsightsRequest?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    /// After a done or snooze, wait this long for more before asking again (a load asks at once).
    @ObservationIgnored var insightsDebounce: Double = 1.5
    /// Starts a generation off the main thread and reports back through `receiveInsights`. Replaced by the self check.
    @ObservationIgnored var startGeneration: ((AIInput, InsightsRequest) -> Void)?
    /// Whether the last generation started was forced past the engine's failure memory (Retry). For the self check.
    @ObservationIgnored private(set) var lastStartForced = false
    /// The current settings: rules for triage, wake and done for hiding, the snooze presets.
    private(set) var settings: Settings
    @ObservationIgnored let clock: () -> Date
    /// Set by the app: open a URL, close the panel, update the menu bar count.
    @ObservationIgnored var onOpenURL: (String) -> Void = { _ in }
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onCountChange: (Int) -> Void = { _ in }
    /// After new data was applied: the data and the tabs after snooze and done (set-aside entries included). For banners.
    /// Returns the new events the model should write the banner text for ([] for none). Called before the model is asked.
    @ObservationIgnored var onLoaded: (PanelData, [TriageTab: [Entry]]) -> [NotableEvent] = { _, _ in [] }
    /// Every generation that ended (also one for older data), for the banner: the insights (nil: it failed) and the
    /// signature of the new events it was asked about.
    @ObservationIgnored var onInsightsAnswer: (AIInsights?, [String]) -> Void = { _, _ in }
    /// The new events of the last load, as returned by `onLoaded`.
    @ObservationIgnored private var loadEvents: [NotableEvent] = []
    /// "Configure" in the AI strip: open the settings window on the AI pane.
    @ObservationIgnored var onConfigureAI: () -> Void = {}
    /// Changes a setting from the panel (e.g. "Dismiss" on the setup line). The app routes it through the settings
    /// controller, which saves and calls `updateSettings`; without one (renders, self check) it applies in memory.
    @ObservationIgnored var editSettings: ((inout Settings) -> Void) -> Void = { _ in }

    init(source: PanelDataSource, store: StateStore, hide: @escaping HideFunction,
         options: @escaping (Date, Settings.Snooze) -> [SnoozeOption] = { snoozeOptions($1, now: $0) },
         settings: Settings = Settings(), clock: @escaping () -> Date = Date.init, storeError: String? = nil,
         insights: InsightsSource = LiveInsightsSource(), overrules: OverruleStore = InMemoryOverruleStore()) {
        self.source = source
        self.insightsSource = insights
        self.overruleStore = overrules
        self.overruled = overrules.load()
        self.settings = settings
        self.store = store
        self.hide = hide
        self.makeOptions = options
        self.clock = clock
        self.errorText = storeError
        self.editSettings = { [unowned self] mutate in
            var next = self.settings
            mutate(&next)
            self.updateSettings(next)
        }
        do { states = try store.all() } catch { errorText = "Could not read saved state: \(error)" }
    }

    // MARK: - Derived values for the views

    var now: Date { clock() }
    var timeFormat: TimeFormat { TimeFormat(now: clock()) }
    var canUndo: Bool { !undoStack.isEmpty }
    var totalCount: Int { visible.values.reduce(0) { $0 + $1.count } }
    /// The tabs of the strip: Reviewed only while it is on in settings.
    var tabs: [TriageTab] { settings.rules.tabs }
    func entries(_ tab: TriageTab) -> [Entry] { visible[tab] ?? [] }
    var optionLabels: [String] { options.map(\.label) }

    /// Every tab is empty and nothing is set aside in any tab (after a load): the panel shows the global "All done" state
    /// instead of the per-tab one. With set-aside entries left, a tab shows "Nothing here" and, when some are its own, its set-aside row.
    var isAllClear: Bool { data != nil && totalCount == 0 && allSetAside.isEmpty }

    /// No data yet (the first load is running, or failed and will be retried): the panel shows a quiet
    /// "Syncing…" state instead of "All done" or "Nothing here", and the menu bar shows no count.
    var isSyncing: Bool { data == nil }
    /// The last load failed (with no data yet, the panel says so instead of "Syncing…").
    private(set) var lastLoadFailed = false

    /// The bottom bar offers "⇧⌫ All done" only when it saves keystrokes: 2 or more entries, the card at rest.
    static func showsTabDoneHint(count: Int, slide: Int) -> Bool { count >= 2 && slide == 0 }
    var showsTabDoneHint: Bool { Self.showsTabDoneHint(count: entries(ui.tab).count, slide: ui.slide) }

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

    /// "1 update", "5 updates": how the set-aside row counts its entries.
    static func updates(_ count: Int) -> String { count == 1 ? "1 update" : "\(count) updates" }
    /// Toasts after a bulk action on the set-aside row: "2 updates done", "Snoozed 2 updates until tomorrow 9:00".
    static func setAsideDoneToast(count: Int) -> String { "\(updates(count)) done" }
    /// "4 done", "4 snoozed until tomorrow 9:00": an action on marked entries.
    static func markedDoneToast(count: Int) -> String { "\(count) done" }
    static func markedSnoozeToast(count: Int, label: String) -> String { "\(count) snoozed until \(inSentence(label))" }
    static func setAsideSnoozeToast(count: Int, label: String) -> String { "Snoozed \(updates(count)) until \(inSentence(label))" }

    /// An entry's events as rows, split at its last done. Snoozing plays no part.
    /// - Own activity "Hidden": the viewer's own events are dropped first (never shown, never counted).
    /// - `old` is at or before `doneAt`, `new` after it. When nothing in `new` is by someone else, it all goes to `old`:
    ///   the viewer's own events alone are not news. Never marked done: everything is `new` and `doneAt` is nil.
    /// - Own activity "As one line": consecutive own events of one kind become one `.own` row (within `old` and within
    ///   `new`, never across the done). "In full" and other people's events: one `.event` row each.
    private func parts(_ key: String) -> (old: [TimelineRow], new: [TimelineRow], doneAt: Date?) {
        let viewer = data?.snapshot.viewer ?? ""
        let mode = settings.timeline.ownActivity
        var all = data?.timelines[key] ?? []
        if mode == .hidden { all.removeAll { isOwn($0, viewer: viewer) } }
        guard let doneAt = states[key]?.doneAt else { return ([], Self.rows(all, viewer: viewer, mode: mode), nil) }
        var old = all.filter { $0.at <= doneAt }, new = events(all, since: doneAt)
        if !new.contains(where: { !isOwn($0, viewer: viewer) }) { old = all; new = [] }
        return (Self.rows(old, viewer: viewer, mode: mode), Self.rows(new, viewer: viewer, mode: mode), doneAt)
    }

    /// Events (oldest first) to rows; with "As one line", runs of own events of one kind merge.
    static func rows(_ list: [TimelineEvent], viewer: String, mode: Settings.OwnActivity) -> [TimelineRow] {
        var out: [TimelineRow] = []
        for e in list {
            guard mode == .collapsed, isOwn(e, viewer: viewer) else { out.append(.event(e)); continue }
            if case .own(var line)? = out.last, line.kind == e.kind {
                line.events.append(e)
                out[out.count - 1] = .own(line)
            } else {
                out.append(.own(OwnLine(events: [e])))
            }
        }
        return out
    }

    /// Where the rows kept below an "N earlier events" row start, or nil when nothing is hidden. Rows, not events, are
    /// counted (a merged own line is one row): more than `collapseAbove` rows keep the latest `keep`; when those are all
    /// the viewer's own, the kept part reaches back to the latest row by someone else (if there is one).
    static func collapseStart(_ rows: [TimelineRow], keep: Int, viewer: String) -> Int? {
        guard rows.count > collapseAbove else { return nil }
        var start = max(rows.count - keep, 0)
        if let other = rows.lastIndex(where: { !$0.isOwn(viewer: viewer) }), other < start { start = other }
        return start > 0 ? start : nil
    }

    /// With the model's sentence on top, it stands for the pile: only the latest row stays (as in the mock).
    private func keepCount(_ key: String) -> Int { entrySummary(key) == nil ? Self.keepLatest : 1 }

    /// Whether the entry has anything not shown while collapsed: events up to its last done, or a long run of rows.
    func hasHidden(_ key: String) -> Bool {
        let (old, new, _) = parts(key)
        return !old.isEmpty || Self.collapseStart(new, keep: keepCount(key), viewer: data?.snapshot.viewer ?? "") != nil
    }

    /// The display rule (rows as built by `parts`, described oldest first; newest first is the same turned over,
    /// see `EntryTimeline.arranged`):
    /// - never marked done: the whole history, no divider; more than `collapseAbove` rows show the latest
    ///   `keepLatest` (reaching back to someone else's row, see `collapseStart`) under an "N earlier events" row;
    /// - marked done before: rows after `doneAt` under a "New since <doneAt>" divider (collapsing by the same rule),
    ///   and above it an "N earlier events" row for the events up to `doneAt`. With nothing after `doneAt` by someone
    ///   else, that row alone (no divider).
    /// - expanded (one flag per entry, Space or a click): every row; those up to `doneAt` dimmed above the divider.
    /// "N earlier events" counts the events behind the row (a merged own line counts each of its events).
    func timeline(for entry: Entry) -> EntryTimeline {
        chronologicalTimeline(for: entry).arranged(settings.timeline.eventOrder)
    }

    /// `timeline(for:)` oldest first, whatever the setting.
    private func chronologicalTimeline(for entry: Entry) -> EntryTimeline {
        var timeline = filledTimeline(for: entry)
        if timeline.isEmpty { timeline.emptyNote = emptyNote(entry.key) }
        return timeline
    }

    /// Why a card has no timeline: not loaded (read again at the next sync), only own events with own activity
    /// hidden, or nothing has happened yet.
    private func emptyNote(_ key: String) -> String? {
        guard let data else { return nil }
        guard let all = data.timelines[key] else { return "Activity could not be loaded. Trying again at the next sync." }
        return all.isEmpty ? "No activity yet." : "Only your own activity, which is hidden."
    }

    private func filledTimeline(for entry: Entry) -> EntryTimeline {
        let (old, new, doneAt) = parts(entry.key)
        let viewer = data?.snapshot.viewer ?? ""
        let fmt = timeFormat
        let since = (doneAt != nil && !new.isEmpty) ? doneAt.map { "New since \(fmt.clock($0))" } : nil
        let summary = entrySummary(entry.key)
        let cut = Self.collapseStart(new, keep: keepCount(entry.key), viewer: viewer)
        let collapsible = !old.isEmpty || cut != nil
        if ui.expanded.contains(entry.key) && collapsible {
            return EntryTimeline(aiSummary: summary, above: old, since: since, rows: new, collapsible: true, viewer: viewer)
        }
        let above: [TimelineRow] = old.isEmpty ? [] : [Self.earlierRow(old.flatMap(\.events), fmt)]
        guard let cut else {
            return EntryTimeline(aiSummary: summary, above: above, since: since, rows: new, collapsible: collapsible, viewer: viewer)
        }
        return EntryTimeline(aiSummary: summary, above: above, since: since,
                             rows: [Self.earlierRow(new[..<cut].flatMap(\.events), fmt)] + new[cut...], collapsible: true, viewer: viewer)
    }

    /// "4 earlier events · Mon 11:02 to today 11:50", "1 earlier event · 3 Dec".
    private static func earlierRow(_ hidden: [TimelineEvent], _ fmt: TimeFormat) -> TimelineRow {
        var label = hidden.count == 1 ? "1 earlier event" : "\(hidden.count) earlier events"
        if let first = hidden.first, let last = hidden.last {
            let a = fmt.clock(first.at, todayWord: true), b = fmt.clock(last.at, todayWord: true)
            label += a == b ? " · \(a)" : " · \(a) to \(b)"
        }
        return .earlier(count: hidden.count, label: label)
    }

    var navContext: NavContext {
        var collapsible = Set<String>()
        for e in entries(ui.tab) where hasHidden(e.key) { collapsible.insert(e.key) }
        if ui.setAsideOpen { for a in setAside where hasHidden(a.key) { collapsible.insert(a.key) } }
        return NavContext(entries: visible.mapValues { $0.map(\.key) }, optionCount: options.count, collapsible: collapsible,
                          startHere: startHere.map(\.target), setAside: Dictionary(grouping: allSetAside, by: \.entry.tab).mapValues { $0.map(\.key) }, addressAvailable: addressAvailable,
                          copyAvailable: copyAvailable, tabs: tabs)
    }

    /// "Address with agent" is a step on the slide axis: on in settings, with a provider available.
    var addressAvailable: Bool { settings.agents.addressEnabled && !agentProviders.isEmpty }
    /// "Copy for agent" is a step on the slide axis whenever Address is on in settings (it needs no agent CLI).
    var copyAvailable: Bool { settings.agents.addressEnabled }
    /// The steps left of rest on the slide axis, nearest first: done, address and copy (those available).
    var leftActions: [LeftStep] { LeftStep.available(address: addressAvailable, copy: copyAvailable) }
    var leftSteps: Int { leftActions.count }
    /// The left step the focused card (or the set-aside row) is at, nil at rest or snoozing.
    var pendingLeftStep: LeftStep? { SlideAxis.leftStep(at: ui.slide, leftActions) }

    /// The provider an entry was last handed to, until it is marked done.
    func agentMark(_ key: String) -> AgentProvider? { states[key]?.sentToAgent }
    /// The entry came back because its snooze ran out on its own, nothing new by others since: when it was snoozed and
    /// until when (the clock mark on its card). nil for anything else, a card woken early included.
    func snoozeReturn(_ key: String) -> SnoozeReturn? {
        guard let data, let e = entry(key) else { return nil }
        return backFromSnooze(e, state: states[key], snapshot: data.snapshot, now: clock(), settings: settings, timeline: data.timelines[key])
    }

    /// The set-aside row has the focus (it slides and takes ⌫ for every set-aside entry of the tab).
    var setAsideRowFocused: Bool { ui.focus == .setAsideHeader && !setAside.isEmpty }

    /// The focused card (tab entry or set-aside entry) has an "earlier events" row to expand or collapse.
    var selectedIsCollapsible: Bool { ui.card.map { navContext.collapsible.contains($0) } ?? false }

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

    /// Internal (not private) so the self check can feed it an outcome.
    func finishLoad(_ outcome: Result<PanelData, LoadFailure>) {
        isLoading = false
        switch outcome {
        case .success(let d):
            lastLoadFailed = false
            apply(d)
            NSLog("Notriage: loaded %d items, %d entries shown", d.snapshot.items.count, totalCount)
        case .failure(let f):
            NSLog("Notriage: refresh failed: %@", f.message)
            lastLoadFailed = true
            if let loadedAt {
                errorText = "Could not refresh: \(f.message) · showing data from \(timeFormat.clock(loadedAt))"
            } else {
                errorText = "Could not load from GitHub: \(f.message) · retrying automatically"
            }
        }
    }

    /// Takes new data (synchronously; used by refresh, the demo renderer and the self check).
    func apply(_ newData: PanelData) {
        lastLoadFailed = false
        data = newData
        loadID += 1
        pruneOverrules(newData.snapshot)
        loadedAt = clock()
        errorText = nil
        recompute(schedule: false)
        // The new events go into the request, so they are known before the model is asked.
        loadEvents = onLoaded(newData, unfiltered)
        scheduleInsights()
    }

    private func recompute(schedule: Bool = true) {
        guard let data else { visible = [:]; unfiltered = [:]; return }
        unfiltered = hide(triage(data.snapshot, settings: settings.rules, timelines: data.timelines), data.snapshot, states, clock(), settings, data.timelines)
        applyInsights()
        if schedule { scheduleInsights() }
    }

    /// The tabs as shown from `unfiltered` and the insights held (filtered to what is still visible), then the
    /// selection and the menu bar count. No model call: done, snooze and the AI toggles act here at once.
    private func applyInsights() {
        let ai = settings.ai
        let held = ai.isEnabled ? insights : nil
        let reasons = ai.setAsideUnimportant ? (held?.setAside ?? [:]) : [:]
        let aside = Set(reasons.keys).subtracting(overruled)
        visible = aside.isEmpty ? unfiltered : unfiltered.mapValues { $0.filter { !aside.contains($0.key) } }
        var seen = Set<String>()
        var list: [SetAsideEntry] = []
        for tab in TriageTab.allCases {
            for e in unfiltered[tab] ?? [] where aside.contains(e.key) && seen.insert(e.key).inserted {
                list.append(SetAsideEntry(entry: e, reason: reasons[e.key] ?? ""))
            }
        }
        allSetAside = list
        let shown = Set(visible.values.flatMap { $0.map(\.key) })
        if ai.startHereSummary, let held {
            startHere = Array(held.startHere.compactMap { line -> ShownStartHere? in
                let keys = line.keys.filter { shown.contains($0) }
                return keys.isEmpty ? nil : ShownStartHere(line: line, keys: keys)
            }.prefix(3))
        } else {
            startHere = []
        }
        ui = KeyReducer.normalized(ui, navContext)
        onCountChange(totalCount)
    }

    /// The model's sentence for an entry, when that feature is on.
    func entrySummary(_ key: String) -> String? {
        guard settings.ai.isEnabled, settings.ai.entrySummaries else { return nil }
        return insights?.entrySummaries[key]
    }

    // MARK: - AI insights

    /// What a generation would be asked for now (nil with the provider off or no data).
    var currentRequest: InsightsRequest? {
        guard settings.ai.isEnabled, data != nil else { return nil }
        let keys = Set(unfiltered.values.flatMap { $0.map(\.key) }).sorted()
        return InsightsRequest(loadID: loadID, keys: keys, ai: settings.ai, asked: bannerEvents.map(bannerSignature) ?? [])
    }

    /// The banner feature as the model sees it: nil when off, else this load's new events.
    private var bannerEvents: [NotableEvent]? { settings.aiWritesBanners ? loadEvents : nil }

    private func currentInput() -> AIInput? {
        guard let data else { return nil }
        var timelines: [String: [TimelineEvent]] = [:]
        for list in unfiltered.values { for e in list { timelines[e.key] = data.timelines[e.key] ?? [] } }
        return AIInput(snapshot: data.snapshot, tabs: unfiltered, timelines: timelines, states: states, settings: settings.ai,
                       bannerEvents: bannerEvents)
    }

    /// Asks for insights when what they would be about changed: at once after a load, after a short pause after a
    /// done or snooze. One generation at a time; a newer need waits for it. After a failure, not again before the
    /// next load (or a change of the AI settings): never more often than the sync.
    func scheduleInsights() {
        guard let request = currentRequest else {
            debounce?.cancel(); debounce = nil
            if insights != nil || aiError != nil || aiBusy || runningRequest != nil {
                insights = nil; aiError = nil; aiBusy = false; aiRetrying = false
                runningRequest = nil; appliedRequest = nil; failedRequest = nil
                applyInsights()
            }
            return
        }
        if request == appliedRequest || request == runningRequest { return }
        if let f = failedRequest, f.loadID == request.loadID, f.ai == request.ai { return }
        if let input = currentInput(), let cached = insightsSource.cached(for: input) {
            debounce?.cancel(); debounce = nil
            onInsightsAnswer(cached, request.asked)
            take(cached, for: request)
            return
        }
        guard runningRequest == nil else { return }   // receiveInsights asks again when it ends
        debounce?.cancel()
        let isNewLoad = appliedRequest.map { $0.loadID != request.loadID || $0.ai != request.ai } ?? true
        // Only new data from a sync (or an AI settings change) asks the model. A done or snooze changes the visible
        // keys but not the facts: lines and rows for hidden entries are filtered locally, so no call is spent on it.
        debounce = nil
        if isNewLoad { startRequest() }
    }

    private func startRequest(force: Bool = false) {
        guard runningRequest == nil, let request = currentRequest, let input = currentInput(),
              request != appliedRequest else { return }
        runningRequest = request
        aiBusy = true
        lastStartForced = force
        if let startGeneration { startGeneration(input, request); return }
        let source = insightsSource
        Task.detached(priority: .utility) {
            let result: Result<AIInsights, Error>
            do { result = .success(try source.insights(for: input, force: force)) } catch { result = .failure(error) }
            await self.receiveInsights(result, for: request)
        }
    }

    /// A generation ended. Applied only while it still matches the data (else ignored, and asked again).
    func receiveInsights(_ result: Result<AIInsights, Error>, for request: InsightsRequest) {
        // The banner waits for this answer whether or not the panel still uses it (it matches by the events asked about).
        onInsightsAnswer(try? result.get(), request.asked)
        if runningRequest == request { runningRequest = nil }
        aiBusy = runningRequest != nil
        if !aiBusy { aiRetrying = false }
        // An answer is stale only when a newer sync or other AI settings came in meanwhile. A done or snooze during the
        // run just hides entries; the answer still applies and is filtered locally.
        guard let current = currentRequest, request.loadID == current.loadID, request.ai == current.ai else {
            NSLog("Notriage: AI insights for older data ignored")
            scheduleInsights()
            return
        }
        switch result {
        case .success(let value):
            take(value, for: request)
        case .failure(let error):
            NSLog("Notriage: AI insights failed: %@", String(describing: error))
            failedRequest = request
            aiError = AIFailure(error, provider: request.ai.provider)
        }
    }

    private func take(_ value: AIInsights, for request: InsightsRequest) {
        insights = value
        appliedRequest = request
        failedRequest = nil
        aiError = nil
        applyInsights()
    }

    /// "Retry" on the error line: ask again now, past the engine's memory of the failure. The line turns into
    /// "Summarising…" until the answer comes.
    func retryInsights() {
        guard currentRequest != nil, runningRequest == nil else { return }
        debounce?.cancel(); debounce = nil
        failedRequest = nil
        aiError = nil
        aiRetrying = true
        startRequest(force: true)
        if runningRequest == nil { aiRetrying = false }
    }

    // MARK: - The AI strip above the tabs

    /// Provider off and the line not dismissed: "Turn on AI summaries…" with Configure and Dismiss.
    var showsAISetupPrompt: Bool { !settings.ai.isEnabled && !settings.ai.setupPromptDismissed }
    /// The first generation (or a retry) is running and no lines are shown: "Summarising…" with a spinner.
    var showsAIGenerating: Bool {
        settings.ai.isEnabled && aiBusy && aiError == nil && startHere.isEmpty && (insights == nil || aiRetrying)
    }
    /// Lines are shown and a newer generation runs: a small spinner next to the AI mark, the lines stay.
    var showsAISpinnerByMark: Bool { aiBusy && !startHere.isEmpty }
    /// Nothing to show: the strip takes no space.
    var aiStripIsEmpty: Bool { !showsAISetupPrompt && !showsAIGenerating && startHere.isEmpty && aiError == nil }

    /// "Configure": the settings window on the AI pane.
    func configureAI() { onConfigureAI() }

    /// "Dismiss" on the setup line: hidden for good (saved in the settings).
    func dismissAISetupPrompt() { editSettings { $0.ai.setupPromptDismissed = true } }

    /// Renders: ask the source now, on this thread, and apply the result.
    func generateInsightsNow() {
        guard let request = currentRequest, let input = currentInput() else { return }
        debounce?.cancel(); debounce = nil
        runningRequest = request
        let result: Result<AIInsights, Error>
        do { result = .success(try insightsSource.insights(for: input)) } catch { result = .failure(error) }
        receiveInsights(result, for: request)
    }

    // MARK: - Overruling the model

    private func saveOverrules() { overruleStore.save(overruled) }

    /// Overrules for entries that are gone from GitHub's lists are dropped.
    private func pruneOverrules(_ snapshot: Snapshot) {
        guard !overruled.isEmpty else { return }
        let keys = Set(snapshot.items.map(\.key) + snapshot.mentions.map { itemKey(repo: $0.repo, number: $0.number) })
        let kept = overruled.intersection(keys)
        if kept != overruled { overruled = kept; saveOverrules() }
    }

    // MARK: - Settings

    /// Takes new settings and recomputes the tabs from the data in memory (no refetch). A changed snooze list
    /// takes effect at once: an open panel gets the new options and a card mid-snooze goes back to rest.
    /// Returns the keys that became visible, so the caller can fetch timelines it does not have yet.
    @discardableResult
    func updateSettings(_ new: Settings) -> Set<String> {
        guard new != settings else { return [] }
        let before = Set(visible.values.flatMap { $0.map(\.key) })
        let snoozeChanged = new.snooze != settings.snooze
        let agentsChanged = new.agents != settings.agents
        let stepsBefore = leftActions
        settings = new
        if agentsChanged {
            refreshAgentAvailability()
            // The steps left of rest changed (Address switched, a provider gone): every position there means something
            // else now, so a card left of rest goes back to rest.
            if leftActions != stepsBefore {
                if ui.slide < 0 { ui.slide = 0 }
                if drag != nil { drag = nil; if ui.slide < 0 { ui.slide = 0 } }
            }
        }
        if !new.ai.isEnabled { ui.setAsideOpen = false }
        if snoozeChanged {
            if isOpen { options = makeOptions(clock(), settings.snooze) }
            ui.slide = 0
            drag = nil
        }
        recompute()
        return Set(visible.values.flatMap { $0.map(\.key) }).subtracting(before)
    }

    /// Visible keys with no timeline in the loaded data (shown since the last load, e.g. after a rule changed).
    func keysWithoutTimeline(_ keys: Set<String>) -> Set<String> {
        guard let data else { return [] }
        return keys.filter { data.timelines[$0] == nil }
    }

    // MARK: - Panel lifecycle

    func panelDidOpen() {
        isOpen = true
        refreshAgentAvailability()
        options = makeOptions(clock(), settings.snooze)
        if entries(ui.tab).isEmpty {
            if let first = TriageTab.allCases.first(where: { !entries($0).isEmpty }) {
                KeyReducer.switchTab(&ui, to: first)
            } else if setAside.isEmpty, let first = allSetAside.first {
                // Only set-aside entries are left: a tab that has its set-aside row, not an empty one.
                KeyReducer.switchTab(&ui, to: first.entry.tab)
            }
        }
        ui = KeyReducer.normalized(ui, navContext)
        ui.slide = 0
        drag = nil
    }

    /// Closing writes nothing: what counts as new is decided by Done alone.
    func panelDidClose() {
        guard isOpen else { return }
        isOpen = false
        closePicker()
        ui.slide = 0
        drag = nil
        ui.expanded = []
        ui.setAsideOpen = false
        ui.marked = []
        ui.markAnchor = nil
        ui.markBase = []
        recompute()
    }

    // MARK: - Input

    func handle(_ key: KeyAction) {
        // The picker takes the arrows, Enter and Esc while it is open (the rest goes to its search field).
        if let picker {
            switch key {
            case .up: picker.move(-1)
            case .down: picker.move(1)
            case .enter: picker.pickSelected()
            case .escape: closePicker()
            default: break
            }
            return
        }
        // Any key during a drag puts the card back to rest; Esc does only that (it does not also close the panel).
        if let d = drag, !d.cancelled {
            cancelDrag()
            if key == .escape { return }
            if case .startHere = key { return }   // 1/2/3 do nothing while a card is being dragged
        }
        if key == .right && ui.slide == 0 { options = makeOptions(clock(), settings.snooze) }
        let before = KeyReducer.normalized(ui, navContext)
        let (next, effect) = KeyReducer.reduce(ui, key, navContext)
        ui = next
        if ui.slide != 0 { toast = nil }
        if let effect { perform(effect, before: before) }
    }

    func select(_ key: String) {
        guard ui.selected != key else { return }
        ui.selected = key
        ui.slide = 0
    }

    /// A click on a "Start here" line: the same as Enter on it.
    func activateStartHere(_ n: Int) {
        if let d = drag, !d.cancelled { cancelDrag() }
        guard startHere.indices.contains(n) else { return }
        ui.focus = .summary(n)
        ui.slide = 0
        handle(.enter)
    }

    /// A click on the set-aside row: select it and expand or collapse it.
    func toggleSetAside() {
        if let d = drag, !d.cancelled { cancelDrag() }
        guard !setAside.isEmpty else { return }
        ui.focus = .setAsideHeader
        ui.slide = 0
        handle(.enter)
    }

    /// A click on a set-aside card selects it; a double click opens it (the same rule as a tab entry, see `DoubleClick`).
    func clickSetAside(_ key: String, clickCount: Int) {
        if let d = drag, !d.cancelled { cancelDrag() }
        guard setAside.contains(where: { $0.key == key }) else { return }
        if ui.focus != .setAside(key) { ui.slide = 0 }
        ui.focus = .setAside(key)
        if clickCount == 2 { ui.slide = 0; handle(.enter) }
    }

    /// A double click on an entry: select it and open it, the same path as Enter.
    func doubleClick(_ key: String) {
        if let d = drag, !d.cancelled { cancelDrag() }
        let before = KeyReducer.normalized(ui, navContext)
        let (next, effect) = KeyReducer.doubleClick(ui, on: key, navContext)
        ui = next
        if let effect { perform(effect, before: before) }
    }

    // MARK: - Drag along the slide axis (pointer or trackpad)

    /// The card's horizontal offset as drawn: following the drag, else at the keyboard's slide position.
    func cardOffset(_ key: String) -> CGFloat {
        guard slides(key) else { return 0 }
        if let d = drag, !d.cancelled {
            return SlideAxis.visualOffset(forOffset: d.position, optionCount: options.count, leftSteps: leftSteps)
        }
        return SlideAxis.offset(forSlide: ui.slide)
    }

    func slide(of key: String) -> Int { slides(key) ? ui.slide : 0 }
    func isDragging(_ key: String) -> Bool { drag.map { !$0.cancelled } == true && slides(key) }

    /// Whether `key`'s card moves on the slide axis now. During a drag: the card dragged, or every marked card when it
    /// is one of them. Otherwise the keyboard's: every marked card while the marks are acted on, else the focused card
    /// (or the set-aside row).
    func slides(_ key: String) -> Bool {
        if let d = drag, !d.cancelled { return d.batch ? ui.marked.contains(key) : d.key == key }
        return ui.actsOnMarked ? ui.marked.contains(key) : ui.slideTarget == key
    }

    /// How many marked entries the slide and the entry keys act on now: 0 when they act on one card (or the set-aside
    /// row), as without marks.
    var markedInPlay: Int {
        if let d = drag, !d.cancelled { return d.batch ? ui.marked.count : 0 }
        return ui.actsOnMarked ? ui.marked.count : 0
    }

    func isMarked(_ key: String) -> Bool { ui.marked.contains(key) }

    // MARK: - Marks by pointer (long press, Cmd+click)

    /// Cmd+click on a card, or a long press: its mark on or off, and the focus on it. Tab entries only.
    func toggleMark(_ key: String) {
        guard picker == nil, entries(ui.tab).contains(where: { $0.key == key }) else { return }
        if let d = drag, !d.cancelled { cancelDrag() }
        longPressToggle = nil
        ui.slide = 0
        ui.selected = key
        if ui.marked.contains(key) { ui.marked.remove(key) } else { ui.marked.insert(key) }
        ui.markAnchor = nil
    }

    /// A long press on a card toggles its mark at once (so it shows while the button is still down). `press` names the
    /// pointer press (`PointerPress.current`): when a drag starts in that same press, the toggle is undone.
    func longPress(_ key: String, press: Double?) {
        guard drag == nil else { return }
        toggleMark(key)
        if let press, entries(ui.tab).contains(where: { $0.key == key }) { longPressToggle = (key, press) }
    }

    /// A horizontal drag started on an entry of the active tab, an expanded set-aside entry or the set-aside row
    /// (`UIState.setAsideHeaderKey`, expanded or not): it becomes the selection; the card starts where it stands.
    /// `press` names the pointer press for a mouse drag (`PointerPress.current`), nil for a trackpad swipe.
    func dragBegan(_ key: String, press: Double? = nil) {
        guard picker == nil else { return }   // the picker covers the list
        // A long press that turned into a drag is a drag: its mark goes back as it was.
        if let lp = longPressToggle, let press, lp.key == key, lp.press == press {
            if ui.marked.contains(key) { ui.marked.remove(key) } else { ui.marked.insert(key) }
        }
        longPressToggle = nil
        if entries(ui.tab).contains(where: { $0.key == key }) {
            select(key)
        } else if ui.setAsideOpen, setAside.contains(where: { $0.key == key }) {
            if ui.focus != .setAside(key) { ui.focus = .setAside(key); ui.slide = 0 }
        } else if key == UIState.setAsideHeaderKey, !setAside.isEmpty {
            if ui.focus != .setAsideHeader { ui.focus = .setAsideHeader; ui.slide = 0 }
        } else {
            return
        }
        if ui.slide == 0 { options = makeOptions(clock(), settings.snooze) }
        drag = Drag(key: key, base: SlideAxis.offset(forSlide: ui.slide), batch: ui.marked.contains(key))
    }

    func dragChanged(_ key: String, translation: CGFloat) {
        guard var d = drag, d.key == key, !d.cancelled, ui.slideTarget == key else { return }
        d.translation = translation
        drag = d
        let s = SlideAxis.slide(forOffset: d.position, optionCount: options.count, leftSteps: leftSteps)
        if s != ui.slide { ui.slide = s }
        if s != 0 { toast = nil }
    }

    /// Let go: confirm the snooze step or the done the card is at, or (under the first step) back to rest.
    func dragEnded(_ key: String, translation: CGFloat) {
        guard let d = drag, d.key == key else { return }
        drag = nil
        guard !d.cancelled, ui.slideTarget == key else { return }
        let s = SlideAxis.slide(forOffset: d.base + translation, optionCount: options.count, leftSteps: leftSteps)
        let before = KeyReducer.normalized(ui, navContext)
        // An unmarked card dragged acts alone: the marks are out of play for the release and stay as they were.
        var state = ui
        if !d.batch { state.marked = [] }
        var (next, effect) = KeyReducer.release(state, at: s, navContext)
        if !d.batch { next.marked = ui.marked; next.markAnchor = ui.markAnchor; next.markBase = ui.markBase }
        ui = next
        if let effect { perform(effect, before: d.batch ? before : without(marksOf: before)) }
    }

    private func without(marksOf state: UIState) -> UIState {
        var s = state
        s.marked = []
        return s
    }

    /// Esc or another key during a drag: back to rest, the rest of the gesture is ignored.
    func cancelDrag() {
        guard drag != nil else { return }
        drag?.cancelled = true
        ui.slide = 0
    }

    /// The gesture went away without an end (the view was torn down, the system took the pointer): back to rest.
    func dragAbandoned(_ key: String) {
        guard let d = drag, d.key == key else { return }
        drag = nil
        if !d.cancelled, ui.slideTarget == key { ui.slide = 0 }
    }

    /// Puts the selection on the entry with `key` (a banner was clicked): its tab, or the set-aside list when it is
    /// there. When it is gone, opens `tab` (or leaves the tab as is when that is empty). True when the entry was found.
    @discardableResult
    func focusEntry(_ key: String?, tab: TriageTab) -> Bool {
        if picker != nil { closePicker() }
        if let d = drag, !d.cancelled { cancelDrag() }
        ui.slide = 0
        if let key {
            let tabs = [tab] + TriageTab.allCases.filter { $0 != tab }
            if let found = tabs.first(where: { entries($0).contains { $0.key == key } }) {
                KeyReducer.switchTab(&ui, to: found)
                ui.selected = key
                ui = KeyReducer.normalized(ui, navContext)
                return true
            }
            if let aside = allSetAside.first(where: { $0.key == key }) {
                KeyReducer.clearMarks(&ui)   // also in the same tab: the keys act on the card jumped to, not on marks
                KeyReducer.switchTab(&ui, to: aside.entry.tab)
                ui.setAsideOpen = true
                ui.focus = .setAside(key)
                ui = KeyReducer.normalized(ui, navContext)
                return true
            }
        }
        if !entries(tab).isEmpty { selectTab(tab) }
        return false
    }

    func selectTab(_ tab: TriageTab) {
        KeyReducer.switchTab(&ui, to: tab)
        ui.selected = nil
        ui = KeyReducer.normalized(ui, navContext)
    }

    /// The menu bar item's "Mark Tab Done" / "Mark Everything Done": the same path as the keys.
    /// With the panel closed, the tab acted on is the one the panel would open on.
    func markDone(allTabs: Bool) {
        if picker != nil { closePicker() }
        if !isOpen, entries(ui.tab).isEmpty, let first = TriageTab.allCases.first(where: { !entries($0).isEmpty }) {
            KeyReducer.switchTab(&ui, to: first)
            ui = KeyReducer.normalized(ui, navContext)
        }
        handle(allTabs ? .doneAll : .doneTab)
    }

    /// A click on a label in the gap: a snooze option (n > 0), or a left step ("Done", "Address", "Copy"); confirms it.
    func pickSlide(_ slide: Int) {
        if let d = drag, !d.cancelled { cancelDrag() }
        ui.slide = slide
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
            s.markDone(at: now)
            dropOverrules([key])
            write(s)
            recompute()
            show("Marked done", canUndo: true)
        case .doneBatch(let keys, let allTabs):
            // `ui` was already moved on by the reducer; undo goes back to the tab and selection from before the key.
            let previous = keys.map { states[$0] ?? ItemState(key: $0) }
            undoStack.append(UndoStep(states: previous, tab: before.tab, selected: before.selected))
            writeDone(previous, now: now)
            show(Self.batchToast(count: keys.count, allTabs: allTabs), canUndo: true)
        case .doneMarked(let keys):
            guard !keys.isEmpty else { return }
            writeDone(rememberMarked(keys, before: before), now: now)
            show(Self.markedDoneToast(count: keys.count), canUndo: true)
        case .snoozeMarked(let keys, let index):
            guard !keys.isEmpty, options.indices.contains(index) else { return }
            let option = options[index]
            for var s in rememberMarked(keys, before: before) {
                snooze(&s, until: option.until, now: now)
                write(s)
            }
            recompute()
            show(Self.markedSnoozeToast(count: keys.count, label: option.label), canUndo: true)
        case .doneSetAside(let keys):
            guard !keys.isEmpty else { return }
            writeDone(rememberSetAsideRow(keys, before: before), now: now)
            show(Self.setAsideDoneToast(count: keys.count), canUndo: true)
        case .snoozeSetAside(let keys, let index):
            guard !keys.isEmpty, options.indices.contains(index) else { return }
            let option = options[index]
            for var s in rememberSetAsideRow(keys, before: before) {
                snooze(&s, until: option.until, now: now)
                write(s)
            }
            recompute()
            show(Self.setAsideSnoozeToast(count: keys.count, label: option.label), canUndo: true)
        case .snooze(let key, let index):
            guard options.indices.contains(index) else { return }
            let option = options[index]
            var s = remember(key)
            snooze(&s, until: option.until, now: now)
            write(s)
            recompute()
            show("Snoozed until \(inSentence(option.label))", canUndo: true)
        case .returnToTab(let key):
            let tab = TriageTab.allCases.first { (unfiltered[$0] ?? []).contains { $0.key == key } }
            overruled.insert(key)
            saveOverrules()
            recompute()
            show(tab.map { "Back in \($0.title)" } ?? "Back in its tab", canUndo: false)
        case .undo:
            guard let step = undoStack.popLast() else { return }
            if !step.overrules.isEmpty {
                overruled.formUnion(step.overrules)
                saveOverrules()
            }
            for s in step.states { write(s) }
            recompute()
            if let row = step.setAsideRow, allSetAside.contains(where: { $0.entry.tab == row.tab }) {
                // A bulk action on the set-aside row: the row is back, focused, expanded or collapsed as it was.
                KeyReducer.switchTab(&ui, to: row.tab)
                ui.setAsideOpen = row.open
                ui.focus = .setAsideHeader
                ui.slide = 0
            } else if step.tab == nil, let key = step.states.first?.key, let aside = allSetAside.first(where: { $0.key == key }) {
                // A set-aside row came back: the list opens on it, in its own tab.
                KeyReducer.switchTab(&ui, to: aside.entry.tab)
                ui.setAsideOpen = true
                ui.focus = .setAside(key)
                ui.slide = 0
            } else if let tab = step.tab {
                KeyReducer.switchTab(&ui, to: tab)
                ui.selected = step.selected
                // An action on marked entries: they come back marked, ready for another try.
                ui.marked = step.marked
                ui.markAnchor = nil
                ui.markBase = []
                ui = KeyReducer.normalized(ui, navContext)
            } else if let key = step.states.first?.key, let tab = TriageTab.allCases.first(where: { entries($0).contains { $0.key == key } }) {
                KeyReducer.switchTab(&ui, to: tab)
                ui.selected = key
            }
            show(step.states.count > 1 ? "\(step.states.count) restored" : "Restored", canUndo: false)
        case .address(let keys):
            openPicker(keys)
        case .copy(let keys):
            copyForAgent(keys)
        case .close:
            onClose()
        }
    }

    // MARK: - Address (hand entries to a coding-agent thread)

    /// Which providers can be offered: switched on in settings and installed.
    func refreshAgentAvailability() {
        let installed = agents.isInstalled
        agentProviders = settings.agents.enabledProviders.filter(installed)
    }

    /// The entries of `keys` that are shown, each with its full fetched timeline.
    private func handoffEntries(_ keys: [String]) -> [HandoffEntry] {
        keys.compactMap(entry).map { HandoffEntry(entry: $0, timeline: data?.timelines[$0.key] ?? []) }
    }

    /// The message a hand-off of `entries` sends (prompt from settings).
    func handoffMessage(_ entries: [HandoffEntry]) -> String {
        agentHandoffMessage(prompt: settings.agents.prompt, entries: entries.map { ($0.entry, $0.timeline) })
    }

    /// "Copy for agent": the hand-off message for `keys` on the pasteboard, a toast; nothing marked, the panel stays.
    /// Takes an array so a multi-selection can use it.
    func copyForAgent(_ keys: [String]) {
        if let d = drag, !d.cancelled { cancelDrag() }
        let list = handoffEntries(keys)
        ui.slide = 0
        guard !list.isEmpty, copyAvailable else { return }
        agents.pasteboard.setString(handoffMessage(list))
        show(Self.copyToast(count: list.count), canUndo: false)
    }

    /// "Copied for agent", "Copied 5 updates for agent".
    static func copyToast(count: Int) -> String { count == 1 ? "Copied for agent" : "Copied \(updates(count)) for agent" }
    /// After a thread was opened in the Claude app, with the message on the pasteboard.
    static let desktopCopiedToast = "Opened in Claude, message copied, paste it there"

    /// Opens the thread picker for `keys` (entries shown in the panel). Takes an array so a multi-selection can use it.
    func openPicker(_ keys: [String]) {
        if let d = drag, !d.cancelled { cancelDrag() }
        let list = keys.compactMap(entry)
        guard !list.isEmpty, addressAvailable else { return }
        picker?.cancel()
        let repos = Self.uniqueRepos(list)
        let folders = repos.compactMap { settings.agents.folder(for: $0) }
        let subject = list.count == 1 ? list[0].title : Self.updates(list.count)
        let p = AgentPicker(keys: list.map(\.key), subject: subject, providers: agentProviders, matchFolders: folders,
                            matchLabel: Self.matchLabel(repos.filter { settings.agents.folder(for: $0) != nil }), fullText: settings.agents.fullTextSearch,
                            resumeWhereCreated: settings.agents.resumesWhereCreated, services: agents)
        p.onPick = { [unowned self] row in self.pickAgentRow(row) }
        ui.slide = 0
        toast = nil
        picker = p
        p.start()
    }

    /// Esc in the picker (or the panel closed): the picker goes, the card is at rest.
    func closePicker() {
        picker?.cancel()
        picker = nil
        ui.slide = 0
    }

    /// The picker's header over threads in the entries' folders: "acme/web", "acme/web, acme/api", "3 repositories".
    static func matchLabel(_ mapped: [String]) -> String {
        mapped.count <= 2 ? mapped.joined(separator: ", ") : "\(mapped.count) repositories"
    }

    /// Repositories of `entries`, in order, each once (lowercased as keys are).
    static func uniqueRepos(_ entries: [Entry]) -> [String] {
        var seen = Set<String>()
        return entries.map { $0.repo.lowercased() }.filter { seen.insert($0).inserted }
    }

    /// The folder a new thread for `entries` starts in: the first mapped repository's; with none, asked for (and saved
    /// as the mapping when the entries share one repository). nil when the question was cancelled.
    private func newThreadFolder(_ entries: [Entry]) -> String? {
        let repos = Self.uniqueRepos(entries)
        if let f = repos.lazy.compactMap({ self.settings.agents.folder(for: $0) }).first { return f }
        guard let repo = repos.first, let chosen = agents.chooseFolder(repo), !chosen.isEmpty else { return nil }
        if repos.count == 1 { editSettings { $0.agents.setFolder(chosen, for: repo) } }
        return chosen
    }

    /// A row was picked: build the hand-off, start the agent, mark the entries and close the picker and the panel.
    /// A Claude thread created in the Claude app (with "Resume threads in: where they were created") opens there instead
    /// of a terminal; the message goes to the pasteboard (`claudeDesktopTakesMessage`), a toast says so and the panel
    /// stays open for it.
    func pickAgentRow(_ row: AgentPicker.Row) {
        guard let p = picker else { return }
        let list = p.keys.compactMap(entry)
        guard !list.isEmpty else { closePicker(); return }
        let target: AgentTarget
        switch row {
        case .header: return
        case .thread(let t): target = .existing(t)
        case .new(let provider):
            // Cancelled folder question: the picker stays open.
            guard let folder = newThreadFolder(list) else { return }
            target = .new(provider: provider, cwd: folder)
        }
        let provider: AgentProvider
        switch target {
        case .existing(let t): provider = t.provider
        case .new(let pr, _): provider = pr
        }
        let route = agentRoute(target: target, resumeWhereCreated: settings.agents.resumesWhereCreated)
        let request = AgentHandoffRequest(
            target: target, prompt: settings.agents.prompt,
            entries: handoffEntries(list.map(\.key)),
            terminalApp: TerminalApps.effective(settings.agents.terminalApp, available: agents.terminalApps()),
            route: route)
        let copyMessage = route == .desktopApp && !claudeDesktopTakesMessage
        do {
            try agents.launcher.launch(request) { [weak self] reason in
                // A desktop open that failed after it started (the CLI said no): the message is still on the pasteboard.
                self?.show("Could not open in \(provider.displayName): \(reason)", canUndo: false)
            }
        } catch {
            NSLog("Notriage: hand-off failed: %@", String(describing: error))
            closePicker()
            show("Could not \(route == .desktopApp ? "open" : "start") \(provider.displayName): \(error)", canUndo: false)
            return
        }
        if copyMessage { agents.pasteboard.setString(handoffMessage(request.entries)) }
        let now = clock()
        for e in list {
            var s = states[e.key] ?? ItemState(key: e.key)
            s.sentToAgent = provider
            s.sentToAgentAt = now
            write(s)
        }
        closePicker()
        if copyMessage { show(Self.desktopCopiedToast, canUndo: false) } else { onClose() }
    }

    // MARK: - Agent actions (the MCP server, see MCPBridge.swift)

    /// The tabs as the rules place them now (before snooze and done), in display order. Nil before the first load.
    private var triagedNow: [TriageTab: [Entry]]? {
        data.map { triage($0.snapshot, settings: settings.rules, timelines: $0.timelines) }
    }

    private func requireData() throws -> PanelData {
        guard let data else {
            throw MCPInboxError.unavailable(lastLoadFailed
                ? "the first sync from GitHub failed (\(errorText ?? "unknown error")); it is retried automatically."
                : "the first sync from GitHub is still running; try again in a moment.")
        }
        return data
    }

    /// Visible (in the panel's tabs or set aside), done or snoozed, as `applyState` decided it.
    private func agentStatus(_ e: Entry, data: PanelData, now: Date) -> MCPEntryStatus {
        if (unfiltered[e.tab] ?? []).contains(where: { $0.key == e.key }) { return .visible }
        let s = states[e.key]
        if let doneAt = s?.doneAt,
           doneStillHides(e, doneAt: doneAt, timeline: data.timelines[e.key], viewer: data.snapshot.viewer, settings: settings.done) {
            return .done(at: doneAt)
        }
        if let until = s?.snoozedUntil, until > now { return .snoozed(until: until) }
        return .visible
    }

    /// `list_inbox`: the panel's tabs in tab order, each in the order the panel shows it. Entries the model set aside
    /// are included where they stand in their tab (the panel shows them in the set-aside row); snoozed ones on request.
    func agentList(tab: TriageTab?, includeSnoozed: Bool) throws -> MCPInboxListing {
        let data = try requireData()
        let now = clock()
        var out: [MCPInboxEntry] = []
        for t in TriageTab.allCases where tab == nil || tab == t {
            for e in triagedNow?[t] ?? [] {
                switch agentStatus(e, data: data, now: now) {
                case .visible: out.append(MCPInboxEntry(e, sentToAgent: states[e.key]?.sentToAgent, backFromSnooze: agentBack(e, data: data, now: now)))
                case .snoozed(let until) where includeSnoozed:
                    out.append(MCPInboxEntry(e, snoozedUntil: until, sentToAgent: states[e.key]?.sentToAgent))
                default: break
                }
            }
        }
        return MCPInboxListing(viewer: data.snapshot.viewer, syncedAt: loadedAt ?? data.snapshot.fetchedAt, entries: out,
                               snoozeOptions: makeOptions(now, settings.snooze), tabs: tabs)
    }

    /// `get_entry`: one entry the rules place in a tab, with its loaded timeline; nil when the rules do not list it.
    func agentEntry(_ key: String) throws -> MCPInboxEntryDetail? {
        let data = try requireData()
        guard let e = agentTriaged(key) else { return nil }
        let status = agentStatus(e, data: data, now: clock())
        let s = states[key]
        let until: Date? = { if case .snoozed(let u) = status { return u }; return nil }()
        return MCPInboxEntryDetail(entry: MCPInboxEntry(e, snoozedUntil: until, sentToAgent: s?.sentToAgent,
                                                        backFromSnooze: status == .visible && agentBack(e, data: data, now: clock())), status: status,
                                   doneAt: s?.doneAt, viewer: data.snapshot.viewer, timeline: data.timelines[key])
    }

    private func agentBack(_ e: Entry, data: PanelData, now: Date) -> Bool {
        backFromSnooze(e, state: states[e.key], snapshot: data.snapshot, now: now, settings: settings, timeline: data.timelines[e.key]) != nil
    }

    private func agentTriaged(_ key: String) -> Entry? {
        guard let tabs = triagedNow else { return nil }
        for t in TriageTab.allCases { if let e = tabs[t]?.first(where: { $0.key == key }) { return e } }
        return nil
    }

    /// All keys must be placed in a tab by the rules (visible, set aside, snoozed or done); else nothing changes.
    private func requireAgentKeys(_ keys: [String]) throws {
        let missing = keys.filter { agentTriaged($0) == nil }
        if !missing.isEmpty { throw MCPInboxError.notInInbox(missing) }
    }

    /// `mark_done`: what Backspace does to each entry (done mark, "Return to tab" dropped), written to the store; the
    /// panel recomputes at once. No toast and nothing on the panel's undo stack: the agent has its own (`agentUndo`).
    func agentMarkDone(_ keys: [String]) throws -> MCPChange {
        _ = try requireData()
        try requireAgentKeys(keys)
        let now = clock()
        let keys = Self.unique(keys)
        let dropped = overruled.intersection(keys)
        if !dropped.isEmpty { overruled.subtract(dropped); saveOverrules() }
        agentChange(keys, action: .done, overrules: dropped) { $0.markDone(at: now) }
        return MCPChange(keys: keys)
    }

    /// `snooze`: what a snooze step does to each entry (wake time, when, the checks at the time for waking early).
    func agentSnooze(_ keys: [String], until target: MCPSnoozeTarget) throws -> MCPChange {
        _ = try requireData()
        let now = clock()
        let options = makeOptions(now, settings.snooze)
        let until: Date, label: String
        switch target {
        case .option(let i):
            guard options.indices.contains(i) else { throw MCPInboxError.unknownSnoozeOption(options: options.map(\.label)) }
            until = options[i].until; label = options[i].label
        case .optionLabel(let l):
            let wanted = l.trimmingCharacters(in: .whitespaces)
            guard let o = options.first(where: { $0.label.caseInsensitiveCompare(wanted) == .orderedSame }) else {
                throw MCPInboxError.unknownSnoozeOption(options: options.map(\.label))
            }
            until = o.until; label = o.label
        case .until(let d):
            guard d > now else { throw MCPInboxError.snoozeInPast(now: now) }
            until = d; label = mcpISO(d)
        }
        try requireAgentKeys(keys)
        let keys = Self.unique(keys)
        agentChange(keys, action: .snoozed, label: label) { snooze(&$0, until: until, now: now) }
        return MCPChange(keys: keys, until: until, label: label)
    }

    /// `undo`: reverts the latest agent step not undone yet. An entry whose state changed since (in the panel, or by a
    /// later step) is left as it is and reported as skipped.
    func agentUndo() throws -> MCPUndo {
        guard let step = agentUndoStack.popLast() else { return MCPUndo(action: nil) }
        var restored: [String] = [], skipped: [String] = []
        for (old, written) in zip(step.before, step.after) {
            let current = states[old.key] ?? ItemState(key: old.key)
            if current == written { write(old); restored.append(old.key) } else { skipped.append(old.key) }
        }
        let overrules = step.overrules.intersection(restored)
        if !overrules.isEmpty { overruled.formUnion(overrules); saveOverrules() }
        if !restored.isEmpty {
            agentSettled()
            lastAgentChange = AgentChange(action: .undone, count: restored.count, at: clock())
        }
        return MCPUndo(action: step.action == .done ? "mark_done" : "snooze", restored: restored, skipped: skipped)
    }

    /// What an agent did last through the MCP server, shown as one line in the Agents settings pane.
    struct AgentChange: Equatable {
        enum Action: Equatable { case done, snoozed, undone }
        var action: Action
        var count: Int
        var at: Date
        /// Snooze: the option label (or the ISO time asked for).
        var label: String? = nil

        /// "Last change by an agent: 3 marked done, 14:02".
        func line(now: Date) -> String {
            let what: String
            switch action {
            case .done: what = "\(count) marked done"
            case .snoozed: what = "\(count) snoozed" + (label.map { " until \(inSentence($0))" } ?? "")
            case .undone: what = "\(count) restored by undo"
            }
            return "Last change by an agent: \(what), \(TimeFormat(now: now).clock(at))"
        }
    }
    private(set) var lastAgentChange: AgentChange?

    private struct AgentStep {
        var action: AgentChange.Action
        var before: [ItemState]
        var after: [ItemState]
        var overrules: Set<String>
    }
    @ObservationIgnored private var agentUndoStack: [AgentStep] = []
    /// Agent undo steps kept at most.
    static let agentUndoLimit = 50

    private func agentChange(_ keys: [String], action: AgentChange.Action, label: String? = nil, overrules: Set<String> = [],
                             edit: (inout ItemState) -> Void) {
        var before: [ItemState] = [], after: [ItemState] = []
        for key in keys {
            let old = states[key] ?? ItemState(key: key)
            var new = old
            edit(&new)
            write(new)
            before.append(old); after.append(new)
        }
        agentUndoStack.append(AgentStep(action: action, before: before, after: after, overrules: overrules))
        if agentUndoStack.count > Self.agentUndoLimit { agentUndoStack.removeFirst(agentUndoStack.count - Self.agentUndoLimit) }
        agentSettled()
        lastAgentChange = AgentChange(action: action, count: keys.count, at: clock(), label: label)
    }

    /// After an agent's change: recompute as a sync does (the selection moves on when the focused entry went), and a
    /// drag on a card that is gone ends.
    private func agentSettled() {
        recompute()
        if let d = drag, entry(d.key) == nil, d.key != UIState.setAsideHeaderKey || setAside.isEmpty {
            drag = nil
            ui.slide = 0
        }
    }

    private static func unique(_ keys: [String]) -> [String] {
        var seen = Set<String>()
        return keys.filter { seen.insert($0).inserted }
    }

    // MARK: - Helpers

    private func entry(_ key: String) -> Entry? {
        for list in visible.values { if let e = list.first(where: { $0.key == key }) { return e } }
        return allSetAside.first { $0.key == key }?.entry
    }

    /// A done drops the "Return to tab" overrule of its entries; the last undo step remembers them.
    private func dropOverrules(_ keys: Set<String>) {
        let dropped = overruled.intersection(keys)
        guard !dropped.isEmpty else { return }
        overruled.subtract(dropped)
        saveOverrules()
        if !undoStack.isEmpty { undoStack[undoStack.count - 1].overrules = dropped }
    }

    /// Done for every state of a bulk action (whose undo step was just pushed): written, overrules dropped, recomputed.
    private func writeDone(_ previous: [ItemState], now: Date) {
        dropOverrules(Set(previous.map(\.key)))
        for var s in previous {
            s.markDone(at: now)
            write(s)
        }
        recompute()
    }

    /// One undo step for an action on marked entries: their states, and the tab, focus and marks to go back to.
    private func rememberMarked(_ keys: [String], before: UIState) -> [ItemState] {
        let previous = keys.map { states[$0] ?? ItemState(key: $0) }
        undoStack.append(UndoStep(states: previous, tab: before.tab, selected: before.selected, marked: before.marked))
        return previous
    }

    /// One undo step for a bulk action on the set-aside row: every entry's state as it was, and the row to go back to.
    private func rememberSetAsideRow(_ keys: [String], before: UIState) -> [ItemState] {
        let previous = keys.map { states[$0] ?? ItemState(key: $0) }
        undoStack.append(UndoStep(states: previous, tab: before.tab, selected: nil, setAsideRow: (before.setAsideOpen, before.tab)))
        return previous
    }

    /// A snooze until `until`, remembering when and the checks at the time (for waking on a change of checks).
    private func snooze(_ s: inout ItemState, until: Date, now: Date) {
        s.snoozedUntil = until
        s.snoozedAt = now
        s.checksWhenSnoozed = data?.snapshot.items.first(where: { $0.key == s.key })?.checks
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

import Foundation
import NotriageCore

/// Everything the panel shows, loaded in one go.
struct PanelData: Sendable {
    var snapshot: Snapshot
    var timelines: [String: [TimelineEvent]]   // keyed by itemKey
}

/// Where the panel's data comes from. The UI does not know about GitHub.
protocol PanelDataSource: Sendable {
    /// Blocking; called off the main thread.
    func load() throws -> PanelData
}

/// The rules the live source triages with, to know which timelines to fetch. Set by the app when settings change.
final class RulesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Settings.Rules
    init(_ rules: Settings.Rules) { value = rules }
    var rules: Settings.Rules {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// GitHub through the `gh` CLI: the snapshot, then the timelines of every entry the rules place in a tab.
struct LiveDataSource: PanelDataSource {
    var rules = RulesBox(Settings.Rules())

    func load() throws -> PanelData {
        let snapshot = try fetchSnapshot()
        let shown = Set(triage(snapshot, settings: rules.rules).values.flatMap { $0.map(\.key) })
        var refs: [TimelineRef] = []
        var seen = Set<String>()
        for item in snapshot.items where shown.contains(item.key) && seen.insert(item.key).inserted {
            refs.append(TimelineRef(repo: item.repo, number: item.number, isPullRequest: item.isPullRequest))
        }
        for m in snapshot.mentions {
            let key = itemKey(repo: m.repo, number: m.number)
            guard shown.contains(key), seen.insert(key).inserted else { continue }
            refs.append(TimelineRef(repo: m.repo, number: m.number, isPullRequest: m.url.contains("/pull/")))
        }
        let timelines = refs.isEmpty ? [:] : try fetchTimelines(refs, viewer: snapshot.viewer)
        return PanelData(snapshot: snapshot, timelines: timelines)
    }
}

/// Removes snoozed / done entries from the tabs. Live mode uses applyState from NotriageCore.
typealias HideFunction = ([TriageTab: [Entry]], Snapshot, [String: ItemState], Date, Settings) -> [TriageTab: [Entry]]

/// Live mode: applyState with the settings (wake rules, done behaviour).
func liveHide(_ tabs: [TriageTab: [Entry]], _ snapshot: Snapshot, _ states: [String: ItemState], _ now: Date, _ settings: Settings) -> [TriageTab: [Entry]] {
    applyState(tabs, snapshot: snapshot, states: states, now: now, settings: settings)
}

/// Demo stand-in for applyState: an entry is hidden while snoozed, or once done until it is updated after the done
/// (as applyState's default, and for good with "Bring back on new activity" off); no wake rules, so a snoozed demo
/// entry with failing CI stays snoozed.
func demoHide(_ tabs: [TriageTab: [Entry]], _ snapshot: Snapshot, _ states: [String: ItemState], _ now: Date, _ settings: Settings) -> [TriageTab: [Entry]] {
    tabs.mapValues { entries in
        entries.filter { e in
            guard let s = states[e.key] else { return true }
            if let doneAt = s.doneAt, e.updatedAt <= doneAt || !settings.done.reappearOnNewActivity { return false }
            if let until = s.snoozedUntil, until > now { return false }
            return true
        }
    }
}

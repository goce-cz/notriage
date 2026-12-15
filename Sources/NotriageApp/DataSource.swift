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

/// GitHub through the `gh` CLI: the snapshot, then the timelines of every entry the rules place in a tab.
struct LiveDataSource: PanelDataSource {
    func load() throws -> PanelData {
        let snapshot = try fetchSnapshot()
        let shown = Set(triage(snapshot).values.flatMap { $0.map(\.key) })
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
typealias HideFunction = ([TriageTab: [Entry]], Snapshot, [String: ItemState], Date) -> [TriageTab: [Entry]]

/// Demo stand-in for applyState: an entry is hidden while snoozed, or once done until it is updated after the done
/// (as applyState's default); no wake rules.
func demoHide(_ tabs: [TriageTab: [Entry]], _ snapshot: Snapshot, _ states: [String: ItemState], _ now: Date) -> [TriageTab: [Entry]] {
    tabs.mapValues { entries in
        entries.filter { e in
            guard let s = states[e.key] else { return true }
            if let doneAt = s.doneAt, e.updatedAt <= doneAt { return false }
            if let until = s.snoozedUntil, until > now { return false }
            return true
        }
    }
}

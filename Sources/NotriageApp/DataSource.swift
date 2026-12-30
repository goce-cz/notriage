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

/// GitHub through the `gh` CLI: the snapshot, then the timelines of every entry the rules place in a tab, and of the
/// reviewed pull requests that may belong in Reviewed (`timelineKeys`).
///
/// "Place in a tab" is `triage` alone, before snooze and done are applied, so done and snoozed entries get their
/// timelines too. That matters for done entries: `applyState` decides whether one comes back from its timeline (only
/// someone else's event after the done counts). A done entry without a fetched timeline would fall back to `updatedAt`
/// (which moves on the viewer's own comments too), show, and then hide again at the next sync once its timeline is
/// there; fetching every triaged entry's timeline avoids that flicker. Only an entry whose timeline could not be read
/// (a failed batch) falls back.
///
/// Timelines are kept between syncs (`TimelineCache`) and read again only for entries that are new or changed, so a
/// sync where nothing moved costs the snapshot alone. `fetchSnapshot` refuses to sync while the GraphQL allowance is
/// nearly used up; the error says when the next sync will run.
struct LiveDataSource: PanelDataSource {
    var rules = RulesBox(Settings.Rules())
    var timelineCache = TimelineCache()

    func load() throws -> PanelData {
        let rules = self.rules.rules
        let snapshot = try fetchSnapshot(includeReviewed: rules.showReviewed)
        let requests = timelineRequests(for: snapshot, shown: timelineKeys(for: snapshot, settings: rules))
        let timelines = try timelineCache.timelines(for: requests, viewer: snapshot.viewer) {
            try fetchTimelines($0, viewer: snapshot.viewer, reviewCounts: timelineReviewCounts(snapshot))
        }
        return PanelData(snapshot: snapshot, timelines: timelines)
    }
}

/// Removes snoozed / done entries from the tabs. Live mode uses applyState from NotriageCore. The last argument is
/// the loaded timelines (keyed by itemKey): a done entry comes back only for someone else's activity in it.
typealias HideFunction = ([TriageTab: [Entry]], Snapshot, [String: ItemState], Date, Settings, [String: [TimelineEvent]]) -> [TriageTab: [Entry]]

/// Live mode: applyState with the settings (wake rules, done behaviour) and the timelines.
func liveHide(_ tabs: [TriageTab: [Entry]], _ snapshot: Snapshot, _ states: [String: ItemState], _ now: Date, _ settings: Settings,
              _ timelines: [String: [TimelineEvent]]) -> [TriageTab: [Entry]] {
    applyState(tabs, snapshot: snapshot, states: states, now: now, settings: settings, timelines: timelines)
}

/// Demo stand-in for applyState: an entry is hidden while snoozed, or once done until someone else acts on it after
/// the done (applyState's done rule, `doneStillHides`, and for good with "Bring back on new activity" off); no wake
/// rules, so a snoozed demo entry with failing CI stays snoozed.
func demoHide(_ tabs: [TriageTab: [Entry]], _ snapshot: Snapshot, _ states: [String: ItemState], _ now: Date, _ settings: Settings,
              _ timelines: [String: [TimelineEvent]]) -> [TriageTab: [Entry]] {
    tabs.mapValues { entries in
        entries.filter { e in
            guard let s = states[e.key] else { return true }
            if let doneAt = s.doneAt, doneStillHides(e, doneAt: doneAt, timeline: timelines[e.key], viewer: snapshot.viewer, settings: settings.done) { return false }
            if let until = s.snoozedUntil, until > now { return false }
            return true
        }
    }
}

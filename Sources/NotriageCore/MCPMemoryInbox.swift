import Foundation

/// An `MCPInbox` over a fixed snapshot, its timelines, settings and a state store, combined as the app's live mode
/// does (`triage`, then `applyState`). Used by the tests and by `notriage mcp --demo`; it is also a reference for the
/// app's implementation: done, snooze and undo change the store exactly as the panel does.
public actor MCPMemoryInbox: MCPInbox {
    private var snapshot: Snapshot
    private var timelines: [String: [TimelineEvent]]
    private var settings: Settings
    private let store: StateStore
    private let clock: @Sendable () -> Date

    /// One undo step: each key's state before and after.
    private struct Step { var action: String; var before: [ItemState]; var after: [ItemState] }
    private var undoStack: [Step] = []

    public init(snapshot: Snapshot, timelines: [String: [TimelineEvent]] = [:], settings: Settings = Settings(),
                store: StateStore = InMemoryStore(), clock: @escaping @Sendable () -> Date = { Date() }) {
        self.snapshot = snapshot; self.timelines = timelines; self.settings = settings; self.store = store; self.clock = clock
    }

    /// Replaces the data, as a new sync would.
    public func update(snapshot: Snapshot, timelines: [String: [TimelineEvent]]) {
        self.snapshot = snapshot; self.timelines = timelines
    }

    public func update(settings: Settings) { self.settings = settings }

    /// The stored state of one key (for tests).
    public func state(_ key: String) throws -> ItemState? { try store.get(key) }

    // MARK: MCPInbox

    public func list(tab: Tab?, includeSnoozed: Bool) throws -> MCPInboxListing {
        let v = try view()
        var out: [MCPInboxEntry] = []
        for t in Tab.allCases where tab == nil || tab == t {
            for e in v.triaged[t] ?? [] {
                switch v.status(e) {
                case .visible: out.append(MCPInboxEntry(e, sentToAgent: v.states[e.key]?.sentToAgent, backFromSnooze: v.backFromSnooze(e)))
                case .snoozed(let until) where includeSnoozed:
                    out.append(MCPInboxEntry(e, snoozedUntil: until, sentToAgent: v.states[e.key]?.sentToAgent))
                default: break
                }
            }
        }
        return MCPInboxListing(viewer: snapshot.viewer, syncedAt: snapshot.fetchedAt, entries: out, snoozeOptions: v.options,
                               tabs: settings.rules.tabs)
    }

    public func entry(key: String) throws -> MCPInboxEntryDetail? {
        let v = try view()
        guard let e = v.entry(key) else { return nil }
        let s = v.states[key]
        let status = v.status(e)
        return MCPInboxEntryDetail(entry: MCPInboxEntry(e, snoozedUntil: { if case .snoozed(let u) = status { return u }; return nil }(),
                                                        sentToAgent: s?.sentToAgent, backFromSnooze: status == .visible && v.backFromSnooze(e)),
                                   status: status, doneAt: s?.doneAt, viewer: snapshot.viewer, timeline: timelines[key])
    }

    public func markDone(keys: [String]) throws -> MCPChange {
        let v = try view()
        try require(keys, in: v)
        try change(keys, action: "mark_done") { $0.markDone(at: v.now) }
        return MCPChange(keys: keys)
    }

    public func snooze(keys: [String], until target: MCPSnoozeTarget) throws -> MCPChange {
        let v = try view()
        let until: Date, label: String
        switch target {
        case .option(let i):
            guard v.options.indices.contains(i) else { throw MCPInboxError.unknownSnoozeOption(options: v.options.map(\.label)) }
            until = v.options[i].until; label = v.options[i].label
        case .optionLabel(let l):
            guard let o = v.options.first(where: { $0.label.caseInsensitiveCompare(l.trimmingCharacters(in: .whitespaces)) == .orderedSame }) else {
                throw MCPInboxError.unknownSnoozeOption(options: v.options.map(\.label))
            }
            until = o.until; label = o.label
        case .until(let d):
            guard d > v.now else { throw MCPInboxError.snoozeInPast(now: v.now) }
            until = d; label = mcpISO(d)
        }
        try require(keys, in: v)
        let checks = Dictionary(snapshot.items.map { ($0.key, $0.checks) }, uniquingKeysWith: { a, _ in a })
        try change(keys, action: "snooze") { s in
            s.snoozedUntil = until
            s.snoozedAt = v.now
            s.checksWhenSnoozed = checks[s.key] ?? nil
        }
        return MCPChange(keys: keys, until: until, label: label)
    }

    public func undo() throws -> MCPUndo {
        guard let step = undoStack.popLast() else { return MCPUndo(action: nil) }
        var restored: [String] = [], skipped: [String] = []
        for (old, written) in zip(step.before, step.after) {
            let current = try store.get(old.key) ?? ItemState(key: old.key)
            if sameState(current, written) { try store.put(old); restored.append(old.key) } else { skipped.append(old.key) }
        }
        return MCPUndo(action: step.action, restored: restored, skipped: skipped)
    }

    // MARK: Helpers

    private func view() throws -> InboxView {
        InboxView(snapshot: snapshot, timelines: timelines, settings: settings, states: try store.all(), now: clock())
    }

    private func require(_ keys: [String], in v: InboxView) throws {
        let missing = keys.filter { v.entry($0) == nil }
        if !missing.isEmpty { throw MCPInboxError.notInInbox(missing) }
    }

    private func change(_ keys: [String], action: String, edit: (inout ItemState) -> Void) throws {
        var before: [ItemState] = [], after: [ItemState] = []
        for key in keys {
            let old = try store.get(key) ?? ItemState(key: key)
            var new = old
            edit(&new)
            try store.put(new)
            before.append(old); after.append(new)
        }
        undoStack.append(Step(action: action, before: before, after: after))
    }
}

/// The inbox at one moment: the triaged tabs, what is visible after snooze and done, and why the rest is hidden.
struct InboxView {
    var snapshot: Snapshot
    var timelines: [String: [TimelineEvent]]
    var settings: Settings
    var states: [String: ItemState]
    var now: Date
    var triaged: [Tab: [Entry]]
    var visible: [Tab: [Entry]]
    var options: [SnoozeOption]

    init(snapshot: Snapshot, timelines: [String: [TimelineEvent]], settings: Settings, states: [String: ItemState], now: Date) {
        self.snapshot = snapshot; self.timelines = timelines; self.settings = settings; self.states = states; self.now = now
        triaged = triage(snapshot, settings: settings.rules, timelines: timelines)
        visible = applyState(triaged, snapshot: snapshot, states: states, now: now, settings: settings, timelines: timelines)
        options = snoozeOptions(settings.snooze, now: now)
    }

    func entry(_ key: String) -> Entry? {
        for tab in Tab.allCases { if let e = triaged[tab]?.first(where: { $0.key == key }) { return e } }
        return nil
    }

    func status(_ entry: Entry) -> MCPEntryStatus {
        if visible[entry.tab]?.contains(where: { $0.key == entry.key }) == true { return .visible }
        let s = states[entry.key]
        if let doneAt = s?.doneAt,
           doneStillHides(entry, doneAt: doneAt, timeline: timelines[entry.key], viewer: snapshot.viewer, settings: settings.done) {
            return .done(at: doneAt)
        }
        if let until = s?.snoozedUntil, until > now { return .snoozed(until: until) }
        return .visible
    }

    /// The entry came back from a snooze that ran out (see `backFromSnooze`).
    func backFromSnooze(_ entry: Entry) -> Bool {
        NotriageCore.backFromSnooze(entry, state: states[entry.key], snapshot: snapshot, now: now, settings: settings,
                                    timeline: timelines[entry.key]) != nil
    }
}

/// Two states equal up to the precision the SQLite store keeps dates in.
func sameState(_ a: ItemState, _ b: ItemState) -> Bool {
    func near(_ x: Date?, _ y: Date?) -> Bool {
        switch (x, y) {
        case (nil, nil): return true
        case let (x?, y?): return abs(x.timeIntervalSince(y)) < 0.001
        default: return false
        }
    }
    return a.key == b.key && near(a.snoozedUntil, b.snoozedUntil) && near(a.snoozedAt, b.snoozedAt) && a.checksWhenSnoozed == b.checksWhenSnoozed
        && near(a.doneAt, b.doneAt) && near(a.lastSeenAt, b.lastSeenAt) && a.sentToAgent == b.sentToAgent && near(a.sentToAgentAt, b.sentToAgentAt)
}

// MARK: - Demo data

public extension MCPMemoryInbox {
    /// A small made-up inbox for `notriage mcp --demo`: one entry in each tab, a short timeline on each.
    static func demo(now: Date = Date()) -> MCPMemoryInbox {
        let h: (Double) -> Date = { now.addingTimeInterval(-$0 * 3600) }
        let viewer = "you"
        let items = [
            Item(repo: "acme/api", number: 412, title: "Add rate limiting to the public endpoints", url: "https://github.com/acme/api/pull/412",
                 author: "dana", updatedAt: h(1), requestedUsers: [viewer], reviewRequests: [ReviewRequest(user: viewer, at: h(2))]),
            Item(repo: "acme/web", number: 88, title: "Dark mode for the settings page", url: "https://github.com/acme/web/pull/88",
                 author: "lee", updatedAt: h(3), requestedTeams: [TeamRef(org: "acme", slug: "frontend")],
                 reviewRequests: [ReviewRequest(team: TeamRef(org: "acme", slug: "frontend"), at: h(4))]),
            Item(repo: "acme/api", number: 405, title: "Retry webhooks with backoff", url: "https://github.com/acme/api/pull/405",
                 author: viewer, updatedAt: h(5), checks: .failure),
            Item(repo: "acme/infra", number: 31, title: "Rotate the staging certificates", url: "https://github.com/acme/infra/issues/31",
                 author: "sam", isPullRequest: false, updatedAt: h(26), assignees: [viewer]),
        ]
        let mentions = [Mention(repo: "acme/docs", number: 7, title: "Document the new release process", url: "https://github.com/acme/docs/issues/7",
                                isDirect: true, author: "kim", updatedAt: h(8))]
        let snapshot = Snapshot(viewer: viewer, items: items, mentions: mentions,
                                teamMembers: ["acme/frontend": [viewer, "lee", "ari"]], fetchedAt: now)
        let timelines: [String: [TimelineEvent]] = [
            "acme/api#412": [
                TimelineEvent(id: "1", kind: .reviewRequested, actor: "dana", at: h(2), detail: "you"),
                TimelineEvent(id: "2", kind: .comment, actor: "dana", at: h(1.5), body: "Limits are per API key; see the table in the description."),
            ],
            "acme/web#88": [TimelineEvent(id: "3", kind: .reviewRequested, actor: "lee", at: h(4), detail: "@acme/frontend")],
            "acme/api#405": [
                TimelineEvent(id: "4", kind: .pushed, actor: viewer, at: h(6), detail: "2 commits"),
                TimelineEvent(id: "5", kind: .ciFailed, actor: "CI", at: h(5)),
            ],
            "acme/infra#31": [TimelineEvent(id: "6", kind: .comment, actor: "sam", at: h(26), body: "Expires on Friday.")],
            "acme/docs#7": [TimelineEvent(id: "7", kind: .comment, actor: "kim", at: h(8), body: "@you can you check the release checklist?")],
        ]
        return MCPMemoryInbox(snapshot: snapshot, timelines: timelines)
    }
}

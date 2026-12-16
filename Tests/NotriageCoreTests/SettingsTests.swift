import Foundation
import Testing
@testable import NotriageCore

// Reuses fixtures from RulesTests.swift (t, me, core, pr, issue, mention, only, isEmpty),
// ApplyStateTests.swift (ent, snoozed, done, req) and SnoozeOptionsTests.swift (prague, at).

func runWith(_ rules: Settings.Rules, _ items: [Item] = [], mentions: [Mention] = [], teams: [String: [String]] = [:]) -> [Tab: [Entry]] {
    triage(Snapshot(viewer: me, items: items, mentions: mentions, teamMembers: teams, fetchedAt: t(1000)), settings: rules)
}

func rules(_ change: (inout Settings.Rules) -> Void) -> Settings.Rules { var r = Settings.Rules(); change(&r); return r }
func settings(_ change: (inout Settings) -> Void) -> Settings { var s = Settings(); change(&s); return s }

func shownWith(_ s: Settings, _ e: Entry, items: [Item] = [], mentions: [Mention] = [], states: [ItemState], now: Double = 100) -> Bool {
    let snap = Snapshot(viewer: me, items: items, mentions: mentions, fetchedAt: t(now))
    var tabs: [Tab: [Entry]] = [:]
    for tab in Tab.allCases { tabs[tab] = [] }
    tabs[e.tab] = [e]
    let r = applyState(tabs, snapshot: snap, states: Dictionary(uniqueKeysWithValues: states.map { ($0.key, $0) }), now: t(now), settings: s)
    return r[e.tab]?.contains(e) == true
}

let coreTeam = [core.key: [me, "alice", "bob"]]

// MARK: - Defaults

@Test func defaultsMatchBuiltInBehaviour() {
    let s = Settings()
    let r = s.rules
    #expect([r.hideOthersDrafts, r.teamHideWhenPickedUp, r.teamCommentCountsAsPickedUp, r.mineShowChangesRequested, r.mineShowFailingCI,
             r.mineShowOpenThreads, r.mineShowReadyToMerge, r.mineReadyOnlyWithoutAutoMerge, r.mineIncludeDrafts,
             r.assignedIncludeIssues, r.assignedIncludePullRequests, r.showTeamMentions, r.showDirectMentionsInDrafts].allSatisfy { $0 })
    #expect(s.wake.onReviewRequest && s.wake.onDirectMention && s.wake.onOwnCIFailure)
    #expect(s.done.reappearOnNewActivity)
    #expect(s.snooze.presets == SnoozePreset.defaults && s.snooze.workingDaysOnly)
    #expect(s.sync.intervalSeconds == 300 && s.sync.clampedIntervalSeconds == 300)
    #expect(!s.notifications.bannersEnabled)
    #expect(s.ai.provider == .off && s.ai.model == nil && !s.ai.isEnabled)
    #expect(s.ai.startHereSummary && s.ai.entrySummaries && s.ai.setAsideUnimportant && !s.ai.setupPromptDismissed)
    #expect(s.shortcuts.togglePanel == .defaultTogglePanel)
}

@Test func savedSyncIntervalKeepsItsValue() throws {
    // Files written when the default was 2 minutes keep what they say; only a missing value takes the new default.
    #expect(try decodeSettings(#"{"sync": {"intervalSeconds": 120}}"#).sync.intervalSeconds == 120)
    #expect(try decodeSettings(#"{"sync": {}}"#).sync.intervalSeconds == 300)
}

@Test func decodeSetupPromptDismissed() throws {
    // Files from before the setting existed: not dismissed.
    #expect(try decodeSettings(#"{"ai": {"provider": "off", "model": null}}"#).ai.setupPromptDismissed == false)
    #expect(try decodeSettings(#"{"ai": {"setupPromptDismissed": true}}"#).ai.setupPromptDismissed == true)
    var s = Settings()
    s.ai.setupPromptDismissed = true
    #expect(try SettingsStore.decode(SettingsStore.encode(s)) == s)
    #expect(throws: (any Error).self) { try decodeSettings(#"{"ai": {"setupPromptDismissed": "yes"}}"#) }
}

@Test func explicitDefaultSettingsEqualNoSettings() {
    // A mixed snapshot touching every rule gives the same tabs with and without explicit defaults.
    let items = [
        pr(1, users: [me]), pr(2, draft: true, users: [me]), pr(3, teams: [core]),
        pr(4, teams: [core], reviews: [Review(author: "alice", state: .commented, submittedAt: t(1))]),
        pr(5, author: me, decision: .changesRequested), pr(6, author: me, checks: .failure),
        pr(7, author: me, decision: .approved, mergeable: true, autoMerge: true), pr(8, author: me, draft: true, checks: .failure),
        pr(9, assignees: [me]), issue(10, assignees: [me]),
    ]
    let mentions = [mention(20), mention(21, direct: false), mention(22, draft: true)]
    let snap = Snapshot(viewer: me, items: items, mentions: mentions, teamMembers: coreTeam, fetchedAt: t(1000))
    #expect(triage(snap) == triage(snap, settings: .init()))
    #expect(snoozeOptions(now: at(prague, 2026, 12, 18, 8), calendar: prague)
            == snoozeOptions(Settings.Snooze(), now: at(prague, 2026, 12, 18, 8), calendar: prague))
}

// MARK: - Rules toggles

@Test func hideOthersDraftsOff() throws {
    let draft = pr(1, draft: true, users: [me])
    #expect(isEmpty(runWith(.init(), [draft])))
    let e = try #require(only(runWith(rules { $0.hideOthersDrafts = false }, [draft])))
    #expect(e.tab == .direct)
    // Team and assigned too.
    #expect(try #require(only(runWith(rules { $0.hideOthersDrafts = false }, [pr(2, draft: true, teams: [core])], teams: coreTeam))).tab == .team)
    #expect(try #require(only(runWith(rules { $0.hideOthersDrafts = false }, [pr(3, draft: true, assignees: [me])]))).tab == .assigned)
    // Team mentions on drafts are still dropped: this toggle is about tabs 1 to 4.
    #expect(isEmpty(runWith(rules { $0.hideOthersDrafts = false }, mentions: [mention(4, direct: false, draft: true)])))
}

@Test func teamHideWhenPickedUpOff() throws {
    let approved = pr(1, teams: [core], reviews: [Review(author: "alice", state: .approved, submittedAt: t(1))])
    #expect(isEmpty(runWith(.init(), [approved], teams: coreTeam)))
    #expect(try #require(only(runWith(rules { $0.teamHideWhenPickedUp = false }, [approved], teams: coreTeam))).tab == .team)
    // Still only the viewer's teams.
    #expect(isEmpty(runWith(rules { $0.teamHideWhenPickedUp = false }, [approved], teams: [core.key: ["alice"]])))
}

@Test(arguments: [ReviewState.commented, .dismissed])
func teamCommentDoesNotCountWhenOff(_ state: ReviewState) throws {
    let item = pr(1, teams: [core], reviews: [Review(author: "alice", state: state, submittedAt: t(1))])
    #expect(isEmpty(runWith(.init(), [item], teams: coreTeam)))
    #expect(try #require(only(runWith(rules { $0.teamCommentCountsAsPickedUp = false }, [item], teams: coreTeam))).tab == .team)
}

@Test(arguments: [ReviewState.approved, .changesRequested])
func teamRealReviewStillCountsWhenCommentOff(_ state: ReviewState) {
    let item = pr(1, teams: [core], reviews: [Review(author: "alice", state: state, submittedAt: t(1))])
    #expect(isEmpty(runWith(rules { $0.teamCommentCountsAsPickedUp = false }, [item], teams: coreTeam)))
}

// Own PR with every blocker at once: changes requested, CI red, one open thread, and (were the decision approved) mergeable.
func blockedEverywhere(decision: ReviewDecision = .changesRequested) -> Item {
    pr(1, author: me, decision: decision, checks: .failure, mergeable: true,
       reviews: [Review(author: "alice", state: .changesRequested, submittedAt: t(1))],
       threads: [ReviewThread(isResolved: false, lastCommentAuthor: "alice")])
}

@Test func mineFallThroughInPriorityOrder() throws {
    let item = blockedEverywhere()
    #expect(try #require(only(runWith(.init(), [item]))).reason == "alice requested changes, 1 open thread")
    let noCR = rules { $0.mineShowChangesRequested = false }
    #expect(try #require(only(runWith(noCR, [item]))).reason == "CI is failing")
    let noCRnoCI = rules { $0.mineShowChangesRequested = false; $0.mineShowFailingCI = false }
    #expect(try #require(only(runWith(noCRnoCI, [item]))).reason == "1 open thread")
    let none = rules { $0.mineShowChangesRequested = false; $0.mineShowFailingCI = false; $0.mineShowOpenThreads = false }
    #expect(isEmpty(runWith(none, [item])))  // not approved, so not ready either
}

@Test func mineFailingCIOff() throws {
    let red = pr(1, author: me, checks: .failure)
    #expect(try #require(only(runWith(.init(), [red]))).reason == "CI is failing")
    #expect(isEmpty(runWith(rules { $0.mineShowFailingCI = false }, [red])))
    // Red CI still blocks "ready" even when not shown on its own.
    #expect(isEmpty(runWith(rules { $0.mineShowFailingCI = false }, [pr(2, author: me, decision: .approved, checks: .failure, mergeable: true)])))
}

@Test func mineOpenThreadsOffFallsToReady() throws {
    let item = pr(1, author: me, decision: .approved, mergeable: true, threads: [ReviewThread(isResolved: false, lastCommentAuthor: "alice")])
    #expect(try #require(only(runWith(.init(), [item]))).reason == "1 open thread")
    #expect(try #require(only(runWith(rules { $0.mineShowOpenThreads = false }, [item]))).tone == .ready)
    #expect(isEmpty(runWith(rules { $0.mineShowOpenThreads = false; $0.mineShowReadyToMerge = false }, [item])))
}

@Test func mineReadyToMergeOff() throws {
    let item = pr(1, author: me, decision: .approved, mergeable: true)
    #expect(try #require(only(runWith(.init(), [item]))).tone == .ready)
    #expect(isEmpty(runWith(rules { $0.mineShowReadyToMerge = false }, [item])))
    // Blockers are unaffected.
    #expect(try #require(only(runWith(rules { $0.mineShowReadyToMerge = false }, [pr(2, author: me, checks: .failure)]))).reason == "CI is failing")
}

@Test func mineReadyWithAutoMerge() throws {
    let item = pr(1, author: me, decision: .approved, mergeable: true, autoMerge: true)
    #expect(isEmpty(runWith(.init(), [item])))
    #expect(try #require(only(runWith(rules { $0.mineReadyOnlyWithoutAutoMerge = false }, [item]))).tone == .ready)
}

@Test func mineIncludeDraftsOff() throws {
    let draft = pr(1, author: me, draft: true, checks: .failure)
    #expect(try #require(only(runWith(.init(), [draft]))).tab == .mine)
    #expect(isEmpty(runWith(rules { $0.mineIncludeDrafts = false }, [draft])))
    // Non-drafts unaffected.
    #expect(try #require(only(runWith(rules { $0.mineIncludeDrafts = false }, [pr(2, author: me, checks: .failure)]))).tab == .mine)
}

@Test func assignedKindToggles() throws {
    let items = [pr(1, assignees: [me]), issue(2, assignees: [me])]
    #expect(runWith(.init(), items)[.assigned]?.map(\.number).sorted() == [1, 2])
    #expect(runWith(rules { $0.assignedIncludeIssues = false }, items)[.assigned]?.map(\.number) == [1])
    #expect(runWith(rules { $0.assignedIncludePullRequests = false }, items)[.assigned]?.map(\.number) == [2])
}

@Test func assignedOffLetsMentionThrough() throws {
    // An item no longer shown in Assigned is not de-duplicated away from Mentions.
    let r = runWith(rules { $0.assignedIncludeIssues = false }, [issue(2, assignees: [me])], mentions: [mention(2)])
    #expect(try #require(only(r)).tab == .mention)
}

@Test func showTeamMentionsOff() {
    let ms = [mention(1), mention(2, direct: false)]
    #expect(runWith(.init(), mentions: ms)[.mention]?.map(\.number).sorted() == [1, 2])
    #expect(runWith(rules { $0.showTeamMentions = false }, mentions: ms)[.mention]?.map(\.number) == [1])
    // A direct mention of the same item still wins.
    let both = [mention(3, direct: false), mention(3, direct: true)]
    #expect(runWith(rules { $0.showTeamMentions = false }, mentions: both)[.mention]?.map(\.reason) == ["You were mentioned"])
}

@Test func showDirectMentionsInDraftsOff() {
    let ms = [mention(1, draft: true), mention(2)]
    #expect(runWith(.init(), mentions: ms)[.mention]?.map(\.number).sorted() == [1, 2])
    #expect(runWith(rules { $0.showDirectMentionsInDrafts = false }, mentions: ms)[.mention]?.map(\.number) == [2])
}

// MARK: - Wake and done

@Test func wakeOnReviewRequestOff() {
    let item = pr(1, users: [me], requests: [req(me, 50)])
    #expect(shownWith(Settings(), ent(1), items: [item], states: [snoozed(1)]))
    #expect(!shownWith(settings { $0.wake.onReviewRequest = false }, ent(1), items: [item], states: [snoozed(1)]))
    // Other wake rules still work.
    #expect(shownWith(settings { $0.wake.onReviewRequest = false }, ent(1), items: [item], mentions: [mention(1, updated: 50)], states: [snoozed(1)]))
}

@Test func wakeOnDirectMentionOff() {
    let ms = [mention(1, updated: 50)]
    #expect(shownWith(Settings(), ent(1), mentions: ms, states: [snoozed(1)]))
    #expect(!shownWith(settings { $0.wake.onDirectMention = false }, ent(1), mentions: ms, states: [snoozed(1)]))
}

@Test func wakeOnOwnCIFailureOff() {
    let item = pr(1, author: me, checks: .failure)
    #expect(shownWith(Settings(), ent(1, tab: .mine), items: [item], states: [snoozed(1, checks: .success)]))
    #expect(!shownWith(settings { $0.wake.onOwnCIFailure = false }, ent(1, tab: .mine), items: [item], states: [snoozed(1, checks: .success)]))
}

@Test func doneStaysHiddenWithoutReappear() {
    let newer = ent(1, updated: 50)
    #expect(shownWith(Settings(), newer, states: [done(1, at: 10)]))
    #expect(!shownWith(settings { $0.done.reappearOnNewActivity = false }, newer, states: [done(1, at: 10)]))
    // No done mark: unaffected.
    #expect(shownWith(settings { $0.done.reappearOnNewActivity = false }, newer, states: [ItemState(key: newer.key)]))
}

// MARK: - Snooze calendar days

@Test func snoozeCalendarDays() {
    let fri = at(prague, 2026, 12, 18, 8)
    let s = settings { $0.snooze.workingDaysOnly = false }.snooze
    let o = snoozeOptions(s, now: fri, calendar: prague)
    #expect(o.map(\.label) == ["Today 16:00", "Tomorrow 9:00", "Sun 9:00", "Mon 9:00", "Tue 9:00"])
    #expect(o.map { prague.component(.day, from: $0.until) } == [18, 19, 20, 21, 22])
    // Working days (default) skip the weekend.
    #expect(snoozeOptions(Settings.Snooze(), now: fri, calendar: prague).map(\.label) == ["Today 16:00", "Mon 9:00", "Tue 9:00", "Wed 9:00", "Thu 9:00"])
    // Same through the plain parameter, across a year boundary.
    let nye = snoozeOptions([.init(dayOffset: 2, hour: 9)], now: at(prague, 2026, 12, 31, 8), calendar: prague, workingDaysOnly: false)
    #expect(nye.map(\.until) == [at(prague, 2027, 1, 2, 9)])
}

@Test func snoozeCustomPresetsFromSettings() {
    var s = Settings.Snooze()
    s.presets = [.init(dayOffset: 0, hour: 18, minute: 30)]
    #expect(snoozeOptions(s, now: at(prague, 2026, 12, 15, 8), calendar: prague).map(\.label) == ["Today 18:30"])
}

// MARK: - Sync interval

@Test(arguments: [(0, 30), (-5, 30), (29, 30), (30, 30), (120, 120), (3600, 3600), (3601, 3600), (Int.max, 3600)])
func syncIntervalClamped(_ c: (Int, Int)) {
    var s = Settings.Sync()
    s.intervalSeconds = c.0
    #expect(s.clampedIntervalSeconds == c.1)
    #expect(Settings.Sync.clamp(c.0) == c.1)
}

// MARK: - Decoding

func decodeSettings(_ json: String) throws -> Settings { try SettingsStore.decode(Data(json.utf8)) }

@Test func decodeEmptyObjectGivesDefaults() throws {
    #expect(try decodeSettings("{}") == Settings())
    #expect(try decodeSettings(#"{"rules": {}, "ai": {}}"#) == Settings())
}

@Test func decodeMissingKeysTakeDefaults() throws {
    let s = try decodeSettings(#"{"rules": {"showTeamMentions": false}, "sync": {"intervalSeconds": 300}, "ai": {"provider": "claudeCLI", "model": "opus"}}"#)
    var expected = Settings()
    expected.rules.showTeamMentions = false
    expected.sync.intervalSeconds = 300
    expected.ai.provider = .claudeCLI
    expected.ai.model = "opus"
    #expect(s == expected)
}

@Test func decodeIgnoresUnknownKeys() throws {
    let s = try decodeSettings(#"{"future": 1, "rules": {"someNewToggle": true, "mineIncludeDrafts": false}, "hotkey": "cmd+shift+n"}"#)
    #expect(s == settings { $0.rules.mineIncludeDrafts = false })
}

@Test func decodeOwnActivity() throws {
    // Files from before the setting existed: the default (one quiet line).
    #expect(try decodeSettings(#"{"rules": {"hideOthersDrafts": false}}"#).timeline.ownActivity == .collapsed)
    #expect(try decodeSettings(#"{"timeline": {}}"#).timeline.ownActivity == .collapsed)
    for mode in Settings.OwnActivity.allCases {
        #expect(try decodeSettings(#"{"timeline": {"ownActivity": "\#(mode.rawValue)"}}"#).timeline.ownActivity == mode)
    }
    #expect(throws: (any Error).self) { try decodeSettings(#"{"timeline": {"ownActivity": "loud"}}"#) }
}

@Test func decodeEventOrder() throws {
    // Newest first by default, also for files from before the setting existed.
    #expect(Settings().timeline.eventOrder == .newestFirst)
    #expect(try decodeSettings(#"{"rules": {"hideOthersDrafts": false}}"#).timeline.eventOrder == .newestFirst)
    #expect(try decodeSettings(#"{"timeline": {"ownActivity": "full"}}"#).timeline.eventOrder == .newestFirst)
    #expect(try decodeSettings(#"{"timeline": {"eventOrder": null}}"#).timeline.eventOrder == .newestFirst)
    #expect(Settings.EventOrder.allCases.map(\.rawValue) == ["newestFirst", "oldestFirst"])
    for order in Settings.EventOrder.allCases {
        #expect(try decodeSettings(#"{"timeline": {"eventOrder": "\#(order.rawValue)"}}"#).timeline.eventOrder == order)
    }
    #expect(throws: (any Error).self) { try decodeSettings(#"{"timeline": {"eventOrder": "sideways"}}"#) }
    // Stored as a readable string.
    var s = Settings()
    s.timeline.eventOrder = .oldestFirst
    #expect(String(decoding: try SettingsStore.encode(s), as: UTF8.self).contains(#""eventOrder" : "oldestFirst""#))
}

@Test func decodeNullTakesDefault() throws {
    #expect(try decodeSettings(#"{"rules": null, "wake": {"onDirectMention": null}}"#) == Settings())
}

@Test(arguments: ["", "not json", "[]", #"{"rules": {"showTeamMentions": "yes"}}"#, #"{"ai": {"provider": "gpt"}}"#, #"{"sync": "fast"}"#])
func decodeInvalidThrows(_ json: String) {
    #expect(throws: (any Error).self) { try decodeSettings(json) }
}

@Test func encodeDecodeRoundTripsEveryField() throws {
    var s = Settings()
    s.rules.hideOthersDrafts = false; s.rules.teamCommentCountsAsPickedUp = false; s.rules.mineShowOpenThreads = false
    s.wake.onOwnCIFailure = false; s.done.reappearOnNewActivity = false
    s.snooze.presets = [.init(dayOffset: 1, hour: 10, minute: 15)]; s.snooze.workingDaysOnly = false
    s.sync.intervalSeconds = 600; s.notifications.bannersEnabled = true
    s.ai.provider = .codexCLI; s.ai.model = "o3"; s.ai.entrySummaries = false; s.ai.setupPromptDismissed = true
    s.timeline.ownActivity = .hidden; s.timeline.eventOrder = .oldestFirst
    s.shortcuts.togglePanel = KeyShortcut(key: 96, modifiers: [.command, .shift])
    #expect(try SettingsStore.decode(SettingsStore.encode(s)) == s)
    let text = String(decoding: try SettingsStore.encode(s), as: UTF8.self)
    #expect(text.contains("\n  \"ai\" : {"))  // pretty-printed, readable by hand
}

// MARK: - Store

func tempDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("notriage-settings-\(UUID().uuidString)", isDirectory: true)
}

@Test func storeMissingFileGivesDefaultsWithoutError() {
    let store = SettingsStore(url: tempDir().appendingPathComponent("settings.json"))
    let (s, error) = store.load()
    #expect(s == Settings())
    #expect(error == nil)
}

@Test func storeSaveCreatesDirectoryAndRoundTrips() throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = SettingsStore(url: dir.appendingPathComponent("nested/settings.json"))
    let s = settings { $0.rules.assignedIncludeIssues = false; $0.sync.intervalSeconds = 45; $0.ai.provider = .claudeCLI }
    try store.save(s)
    let (loaded, error) = store.load()
    #expect(error == nil)
    #expect(loaded == s)
    // Overwrite works too.
    try store.save(Settings())
    #expect(store.load().settings == Settings())
}

@Test func storeGarbageFileFallsBackWithError() throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("settings.json")
    try Data("{ this is not json".utf8).write(to: url)
    let (s, error) = SettingsStore(url: url).load()
    #expect(s == Settings())
    #expect(error != nil)
    // The bad file is left alone for the user to fix.
    #expect(try String(contentsOf: url, encoding: .utf8) == "{ this is not json")
}

@Test func storeDefaultPath() {
    let p = SettingsStore.defaultPath().path
    #expect(p.hasSuffix("/Library/Application Support/Notriage/settings.json"))
}

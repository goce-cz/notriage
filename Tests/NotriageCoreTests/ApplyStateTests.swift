import Foundation
import Testing
@testable import NotriageCore

// Reuses `t`, `me`, `pr`, `issue`, `mention` from RulesTests.swift. Times are minutes from `base`.
// Snooze taken at t(0), until t(600); "now" is t(100) unless stated.

func ent(_ number: Int, tab: Tab = .direct, repo: String = "acme/app", updated: Double = 0) -> Entry {
    Entry(tab: tab, repo: repo, number: number, title: "E\(number)", url: "u", reason: "r", tone: .review, updatedAt: t(updated))
}

func snoozed(_ number: Int, repo: String = "acme/app", at: Double? = 0, until: Double = 600, checks: CheckState? = nil, done: Double? = nil) -> ItemState {
    ItemState(key: itemKey(repo: repo, number: number), snoozedUntil: t(until), snoozedAt: at.map(t), checksWhenSnoozed: checks, doneAt: done.map(t))
}

func done(_ number: Int, repo: String = "acme/app", at: Double) -> ItemState {
    ItemState(key: itemKey(repo: repo, number: number), doneAt: t(at))
}

/// Applies `states` to a single entry and says whether it is still shown.
func shown(_ e: Entry, items: [Item] = [], mentions: [Mention] = [], states: [ItemState], now: Double = 100, viewer: String = me) -> Bool {
    let snap = Snapshot(viewer: viewer, items: items, mentions: mentions, fetchedAt: t(now))
    var tabs: [Tab: [Entry]] = [:]
    for tab in Tab.allCases { tabs[tab] = [] }
    tabs[e.tab] = [e]
    let r = applyState(tabs, snapshot: snap, states: Dictionary(uniqueKeysWithValues: states.map { ($0.key, $0) }), now: t(now))
    return r[e.tab]?.contains(e) == true
}

let req = { (user: String, at: Double) in ReviewRequest(user: user, at: t(at)) }

// MARK: - Basics

@Test func noStateShowsEverythingAndKeepsAllTabs() {
    let tabs: [Tab: [Entry]] = [.direct: [ent(1), ent(2), ent(3)], .mention: [ent(9, tab: .mention)]]
    let r = applyState(tabs, snapshot: Snapshot(viewer: me, fetchedAt: t(0)), states: [:], now: t(100))
    #expect(Set(r.keys) == Set(Tab.allCases))
    #expect(r[.direct] == tabs[.direct])
    #expect(r[.mention] == tabs[.mention])
    #expect(r[.team] == [])
}

@Test func emptyStateRowIsLikeNoRow() {
    #expect(shown(ent(1), states: [ItemState(key: itemKey(repo: "acme/app", number: 1), lastSeenAt: t(50))]))
}

@Test func hidingPreservesOrderAndMatchesKeyCaseInsensitively() {
    let tabs: [Tab: [Entry]] = [.direct: [ent(1), ent(2, repo: "Acme/App"), ent(3), ent(4)]]
    let states = [snoozed(2), done(4, at: 10)]
    let r = applyState(tabs, snapshot: Snapshot(viewer: me, fetchedAt: t(0)),
                       states: Dictionary(uniqueKeysWithValues: states.map { ($0.key, $0) }), now: t(100))
    #expect(r[.direct]?.map(\.number) == [1, 3])
    #expect(Set(r.keys) == Set(Tab.allCases))
}

// MARK: - Snooze and expiry

@Test func activeSnoozeHides() {
    #expect(!shown(ent(1), items: [pr(1)], states: [snoozed(1)]))
    #expect(!shown(ent(1, tab: .mention), states: [snoozed(1)]))   // mention entry with no Item
}

@Test func expiredSnoozeShows() {
    #expect(shown(ent(1), items: [pr(1)], states: [snoozed(1, until: 100)]))  // until == now
    #expect(shown(ent(1), items: [pr(1)], states: [snoozed(1, until: 50)]))
    #expect(!shown(ent(1), items: [pr(1)], states: [snoozed(1, until: 101)]))
}

// MARK: - Wake rule a: review (re)requested

@Test func wakeOnReviewRequestForViewer() {
    #expect(shown(ent(1), items: [pr(1, requests: [req("jirist", 5)])], states: [snoozed(1)]))
    #expect(shown(ent(1), items: [pr(1, requests: [req("JiRiSt", 5)])], states: [snoozed(1)]))
    #expect(shown(ent(1), items: [pr(1, requests: [req("jirist", -50), req("jirist", 5)])], states: [snoozed(1)]))
}

@Test func noWakeOnOtherOrOlderRequests() {
    #expect(!shown(ent(1), items: [pr(1, requests: [req("jirist", -5)])], states: [snoozed(1)]))
    #expect(!shown(ent(1), items: [pr(1, requests: [req("jirist", 0)])], states: [snoozed(1)]))      // == snoozedAt
    #expect(!shown(ent(1), items: [pr(1, requests: [req("someone", 5)])], states: [snoozed(1)]))
    let team = ReviewRequest(team: TeamRef(org: "acme", slug: "core"), at: t(5))
    #expect(!shown(ent(1), items: [pr(1, requests: [team])], states: [snoozed(1)]))
    #expect(!shown(ent(1), items: [pr(1, requests: [req("jirist", 5)])], states: [snoozed(1, at: nil)]))  // no snoozedAt
    // A request on a different item does not wake this one.
    #expect(!shown(ent(1), items: [pr(1), pr(2, requests: [req("jirist", 5)])], states: [snoozed(1)]))
}

// MARK: - Wake rule b: direct mention

@Test func wakeOnDirectMention() {
    #expect(shown(ent(1), items: [pr(1)], mentions: [mention(1, updated: 5)], states: [snoozed(1)]))
    #expect(shown(ent(1, tab: .mention), mentions: [mention(1, updated: 5)], states: [snoozed(1)]))          // no Item
    #expect(shown(ent(1), items: [pr(1)], mentions: [mention(1, repo: "ACME/app", updated: 5)], states: [snoozed(1)]))
}

@Test func noWakeOnTeamOrOlderOrOtherMentions() {
    #expect(!shown(ent(1), items: [pr(1)], mentions: [mention(1, direct: false, updated: 5)], states: [snoozed(1)]))
    #expect(!shown(ent(1), items: [pr(1)], mentions: [mention(1, updated: 0)], states: [snoozed(1)]))
    #expect(!shown(ent(1), items: [pr(1)], mentions: [mention(1, updated: -5)], states: [snoozed(1)]))
    #expect(!shown(ent(1), items: [pr(1)], mentions: [mention(2, updated: 5)], states: [snoozed(1)]))
    #expect(!shown(ent(1), items: [pr(1)], mentions: [mention(1, repo: "acme/other", updated: 5)], states: [snoozed(1)]))
    #expect(!shown(ent(1), items: [pr(1)], mentions: [mention(1, updated: 5)], states: [snoozed(1, at: nil)]))
}

// MARK: - Wake rule c: own PR turned red

@Test(arguments: [CheckState?.none, .success, .pending])
func wakeOnOwnPRTurningRed(_ before: CheckState?) {
    #expect(shown(ent(1, tab: .mine), items: [pr(1, author: "jirist", checks: .failure)], states: [snoozed(1, checks: before)]))
    #expect(shown(ent(1, tab: .mine), items: [pr(1, author: "JIRIST", checks: .failure)], states: [snoozed(1, checks: before)]))
    // Works even without snoozedAt.
    #expect(shown(ent(1, tab: .mine), items: [pr(1, author: "jirist", checks: .failure)], states: [snoozed(1, at: nil, checks: before)]))
}

@Test func noWakeOnRedThatWasAlreadyRedOrNotMine() {
    #expect(!shown(ent(1, tab: .mine), items: [pr(1, author: "jirist", checks: .failure)], states: [snoozed(1, checks: .failure)]))
    #expect(!shown(ent(1), items: [pr(1, author: "mkral", checks: .failure)], states: [snoozed(1, checks: .success)]))
    #expect(!shown(ent(1, tab: .mine), items: [pr(1, author: "jirist", checks: .pending)], states: [snoozed(1, checks: .success)]))
    #expect(!shown(ent(1, tab: .mine), items: [pr(1, author: "jirist", checks: nil)], states: [snoozed(1, checks: .success)]))
}

// MARK: - Things that do not wake

@Test func noWakeOnCommentsApprovalsOrGreenCI() {
    // New activity (updatedAt after snoozedAt), e.g. a comment.
    #expect(!shown(ent(1, updated: 50), items: [pr(1, updated: 50)], states: [snoozed(1)]))
    // An approval.
    let approved = pr(1, author: "jirist", updated: 50, decision: .approved, reviews: [Review(author: "mkral", state: .approved, submittedAt: t(50))])
    #expect(!shown(ent(1, tab: .mine, updated: 50), items: [approved], states: [snoozed(1)]))
    // CI turned green.
    #expect(!shown(ent(1, tab: .mine), items: [pr(1, author: "jirist", checks: .success)], states: [snoozed(1, checks: .failure)]))
    // Team mention.
    #expect(!shown(ent(1), items: [pr(1)], mentions: [mention(1, direct: false, updated: 50)], states: [snoozed(1)]))
}

// MARK: - Done

@Test func doneHidesUntilSomethingNew() {
    #expect(!shown(ent(1, updated: 0), states: [done(1, at: 10)]))
    #expect(!shown(ent(1, updated: 10), states: [done(1, at: 10)]))   // equal: nothing new
    #expect(shown(ent(1, updated: 11), states: [done(1, at: 10)]))
    #expect(shown(ent(1, tab: .mention, updated: 11), states: [done(1, at: 10)]))
}

// MARK: - Combinations

@Test func doneAndSnoozeCombined() {
    // Reappeared after done, but still under an active, unwoken snooze: hidden.
    #expect(!shown(ent(1, updated: 50), items: [pr(1, updated: 50)], states: [snoozed(1, done: 10)]))
    // Reappeared and the snooze was woken: shown.
    #expect(shown(ent(1, updated: 50), items: [pr(1, updated: 50, requests: [req("jirist", 50)])], states: [snoozed(1, done: 10)]))
    // Reappeared and the snooze expired: shown.
    #expect(shown(ent(1, updated: 50), items: [pr(1, updated: 50)], states: [snoozed(1, until: 60, done: 10)], now: 70))
    // Not reappeared, snooze expired: still hidden by done.
    #expect(!shown(ent(1, updated: 5), items: [pr(1, updated: 5)], states: [snoozed(1, until: 60, done: 10)], now: 70))
    // Not reappeared, snooze woken: still hidden by done.
    #expect(!shown(ent(1, updated: 5), items: [pr(1, updated: 5, requests: [req("jirist", 5)])], states: [snoozed(1, done: 10)]))
}

@Test func multipleWakeRulesAndMixedTabs() {
    let items = [pr(1, requests: [req("jirist", 5)]), pr(2), pr(3, author: "jirist", checks: .failure)]
    let tabs: [Tab: [Entry]] = [.direct: [ent(1), ent(2)], .mine: [ent(3, tab: .mine)], .mention: [ent(4, tab: .mention), ent(5, tab: .mention)]]
    let states = [snoozed(1), snoozed(2), snoozed(3, checks: .success), snoozed(4), snoozed(5)]
    let snap = Snapshot(viewer: me, items: items, mentions: [mention(4, updated: 5), mention(5, direct: false, updated: 5)], fetchedAt: t(100))
    let r = applyState(tabs, snapshot: snap, states: Dictionary(uniqueKeysWithValues: states.map { ($0.key, $0) }), now: t(100))
    #expect(r[.direct]?.map(\.number) == [1])
    #expect(r[.mine]?.map(\.number) == [3])
    #expect(r[.mention]?.map(\.number) == [4])
    #expect(r[.team] == [] && r[.assigned] == [])
}

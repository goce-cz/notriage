import Foundation
import Testing
@testable import NotriageCore

// Reuses `t`, `me`, `pr`, `mention`, `core`, `req` from RulesTests.swift / ApplyStateTests.swift.

/// One sync: triage, then hide the keys in `hidden` (standing in for snooze / done), then notableEvents.
private func sync(_ previous: NotableBaseline?, items: [Item] = [], mentions: [Mention] = [], hidden: Set<String> = [],
                  timelines: [String: [TimelineEvent]] = [:], teams: [String: [String]] = [:]) -> (events: [NotableEvent], baseline: NotableBaseline) {
    let snap = Snapshot(viewer: me, items: items, mentions: mentions, teamMembers: teams, fetchedAt: t(1000))
    let visible = triage(snap).mapValues { $0.filter { !hidden.contains($0.key) } }
    return notableEvents(previous: previous, snapshot: snap, visible: visible, timelines: timelines)
}

private func comment(_ id: String, by actor: String, at: Double, _ body: String) -> TimelineEvent {
    TimelineEvent(id: id, kind: .comment, actor: actor, at: t(at), body: body)
}

private let k1 = itemKey(repo: "acme/app", number: 1)
private let k2 = itemKey(repo: "acme/app", number: 2)

@Suite struct NewEventsTests {
    @Test func firstSyncIsSilent() {
        let r = sync(nil, items: [pr(1, users: [me], requests: [req(me, 10)])], mentions: [mention(2, updated: 5)])
        #expect(r.events.isEmpty)
        #expect(r.baseline.requests[k1] == t(10))
        #expect(r.baseline.mentions[k2] == .distantPast)
    }

    @Test func newRequest() {
        let base = sync(nil).baseline
        let asked = TimelineEvent(id: "r", kind: .reviewRequested, actor: "lhorak", at: t(20), detail: "you")
        let r = sync(base, items: [pr(1, users: [me], requests: [req(me, 20)])], timelines: [k1: [asked]])
        #expect(r.events.count == 1)
        let e = r.events.first
        #expect(e?.kind == .reviewRequest(isReRequest: false))
        #expect(e?.key == k1 && e?.tab == .direct && e?.actor == "lhorak" && e?.title == "PR 1" && e?.at == t(20))
    }

    @Test func unchangedSyncIsSilent() {
        let items = [pr(1, users: [me], requests: [req(me, 20)])]
        let first = sync(nil, items: items)
        let second = sync(first.baseline, items: items, mentions: [])
        #expect(second.events.isEmpty)
        #expect(sync(second.baseline, items: items).events.isEmpty)
    }

    @Test func reRequest() {
        let reviewed = Review(author: me, state: .commented, submittedAt: t(30))
        let first = sync(nil, items: [pr(1, users: [], requests: [req(me, 20)], reviews: [reviewed])])
        let r = sync(first.baseline, items: [pr(1, users: [me], requests: [req(me, 20), req(me, 40)], reviews: [reviewed])])
        #expect(r.events.map(\.kind) == [.reviewRequest(isReRequest: true)])
        #expect(r.events.first?.at == t(40))
    }

    @Test func newMentionWithExcerpt() {
        let base = sync(nil).baseline
        let c = comment("c", by: "lhorak", at: 50, "**@jirist** could you check the `retry` logic?\n\n> quoted\nSecond line [here](https://x).\nThird")
        let r = sync(base, mentions: [mention(2, updated: 50)], timelines: [k2: [c]])
        #expect(r.events.count == 1)
        let e = r.events.first
        #expect(e?.kind == .directMention && e?.actor == "lhorak" && e?.tab == .mention && e?.at == t(50))
        #expect(e?.excerpt == "@jirist could you check the retry logic? Second line here.")
        // Same comment again: nothing; a newer mentioning comment: news.
        let again = sync(r.baseline, mentions: [mention(2, updated: 60)], timelines: [k2: [c]])
        #expect(again.events.isEmpty)
        let c2 = comment("c2", by: "mkral", at: 70, "ping @JIRIST")
        let newer = sync(again.baseline, mentions: [mention(2, updated: 70)], timelines: [k2: [c, c2]])
        #expect(newer.events.first?.actor == "mkral")
    }

    @Test func mentionWithoutCommentCountsOnceWhilePresent() {
        let base = sync(nil).baseline
        let r = sync(base, mentions: [mention(2, updated: 50)])
        #expect(r.events.count == 1 && r.events.first?.actor == nil && r.events.first?.excerpt == nil)
        // The notification's time moves (any activity on the thread): not news.
        #expect(sync(r.baseline, mentions: [mention(2, updated: 90)]).events.isEmpty)
        // Read (gone), then mentioned again: news.
        let gone = sync(r.baseline)
        #expect(sync(gone.baseline, mentions: [mention(2, updated: 120)]).events.count == 1)
    }

    @Test func commentByViewerOrOtherLoginDoesNotCount() {
        let mine = comment("a", by: me, at: 10, "@jirist note to self")
        let other = comment("b", by: "x", at: 20, "@jirist-bot and @jiristx and @jirist/team")
        #expect(mentioningComment([mine, other], viewer: me) == nil)
        let ok = comment("c", by: "x", at: 30, "(@jirist) ok")
        #expect(mentioningComment([mine, other, ok], viewer: me)?.id == "c")
    }

    @Test func teamMentionIgnored() {
        let base = sync(nil).baseline
        #expect(sync(base, mentions: [mention(2, direct: false, updated: 50)]).events.isEmpty)
    }

    @Test func teamRequestIgnored() {
        let base = sync(nil).baseline
        let item = pr(1, teams: [core], requests: [ReviewRequest(team: core, at: t(20))])
        let r = sync(base, items: [item], teams: [core.key: [me, "a"]])
        #expect(r.events.isEmpty)
    }

    @Test func hiddenEntryIgnoredAndStaysQuietWhenItReturns() {
        let base = sync(nil).baseline
        let items = [pr(1, users: [me], requests: [req(me, 20)])]
        let hidden = sync(base, items: items, mentions: [mention(1, updated: 20)], hidden: [k1])
        #expect(hidden.events.isEmpty)
        // Snooze expired: visible again, nothing newer.
        #expect(sync(hidden.baseline, items: items, mentions: [mention(1, updated: 20)]).events.isEmpty)
    }

    @Test func wokenEntryCounts() {
        let base = sync(nil).baseline
        let snoozedSync = sync(base, items: [pr(1, users: [me], requests: [req(me, 20)])], hidden: [k1])
        // A re-request while snoozed wakes the entry (applyState); here it simply is visible again.
        let r = sync(snoozedSync.baseline, items: [pr(1, users: [me], requests: [req(me, 20), req(me, 60)])])
        #expect(r.events.map(\.kind) == [.reviewRequest(isReRequest: true)])
        // A direct mention wakes a snoozed mention entry.
        let m0 = sync(r.baseline, mentions: [mention(2, updated: 10)], hidden: [k2], timelines: [k2: [comment("a", by: "x", at: 10, "@jirist hi")]])
        #expect(m0.events.isEmpty)
        let m1 = sync(m0.baseline, mentions: [mention(2, updated: 80)],
                      timelines: [k2: [comment("a", by: "x", at: 10, "@jirist hi"), comment("b", by: "y", at: 80, "@jirist again")]])
        #expect(m1.events.map(\.key) == [k2])
    }

    @Test func twoEventsAtOnceNewestFirst() {
        let base = sync(nil).baseline
        let r = sync(base, items: [pr(1, users: [me], requests: [req(me, 20)])], mentions: [mention(2, updated: 40)])
        #expect(r.events.map(\.key) == [k2, k1])
    }

    @Test func requestWinsOverMentionOnTheSameEntry() {
        let base = sync(nil).baseline
        let r = sync(base, items: [pr(1, users: [me], requests: [req(me, 20)])], mentions: [mention(1, updated: 30)],
                     timelines: [k1: [comment("a", by: "x", at: 30, "@jirist")]])
        #expect(r.events.map(\.kind) == [.reviewRequest(isReRequest: false)])
        // The mention was recorded too: the next sync is silent.
        #expect(sync(r.baseline, items: [pr(1, users: [me], requests: [req(me, 20)])], mentions: [mention(1, updated: 30)],
                     timelines: [k1: [comment("a", by: "x", at: 30, "@jirist")]]).events.isEmpty)
    }

    @Test func entryLeavingAndComingBack() {
        let reviewed = Review(author: me, state: .approved, submittedAt: t(30))
        let first = sync(nil, items: [pr(1, users: [me], requests: [req(me, 20)])])
        // Reviewed: the request is gone, the item leaves the search entirely.
        let gone = sync(first.baseline)
        // Back without a new request (e.g. the search flickered): quiet.
        #expect(sync(gone.baseline, items: [pr(1, users: [me], requests: [req(me, 20)])]).events.isEmpty)
        // Back because of a new request: news, as a re-request.
        let back = sync(gone.baseline, items: [pr(1, users: [me], requests: [req(me, 20), req(me, 50)], reviews: [reviewed])])
        #expect(back.events.map(\.kind) == [.reviewRequest(isReRequest: true)])
    }

    @Test func excerptTrimming() {
        let long = String(repeating: "word ", count: 60)
        let e = plainExcerpt(long)
        #expect(e != nil && e!.count <= 141 && e!.hasSuffix("…"))
        #expect(plainExcerpt("```\ncode\n```\n# Title\n- item ![img](x)") == "Title item")
        #expect(plainExcerpt("> only a quote") == nil)
        #expect(plainExcerpt(nil) == nil)
    }
}

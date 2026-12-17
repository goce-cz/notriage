import Foundation
import Testing
@testable import NotriageCore

// Reuses `t`, `me`, `pr`, `mention`, `ent`, `snoozed`, `req`, `ev` (minutes from `base`) and `zoned`, `at`, `prague`.
// Snoozed at t(0) until t(600) unless stated; "now" is t(700).

private func back(_ e: Entry, items: [Item] = [], mentions: [Mention] = [], state: ItemState?, now: Double = 700,
                  settings: Settings = .init(), timeline: [TimelineEvent]? = nil) -> SnoozeReturn? {
    backFromSnooze(e, state: state, snapshot: Snapshot(viewer: me, items: items, mentions: mentions, fetchedAt: t(now)),
                   now: t(now), settings: settings, timeline: timeline)
}

// MARK: - When the mark shows

@Test func expiredSnoozeOnItsOwnIsBack() {
    #expect(back(ent(1), state: snoozed(1)) == SnoozeReturn(snoozedAt: t(0), until: t(600)))
    #expect(back(ent(1), state: snoozed(1), now: 600) != nil, "at the wake time itself")
}

@Test func notBackWhileSnoozedOrWithoutASnooze() {
    #expect(back(ent(1), state: snoozed(1), now: 599) == nil, "still snoozed")
    #expect(back(ent(1), state: nil) == nil)
    #expect(back(ent(1), state: ItemState(key: ent(1).key, lastSeenAt: t(5))) == nil)
    #expect(back(ent(1), state: snoozed(1, at: nil)) == nil, "no snoozedAt: not known when, no mark")
}

@Test func doneAfterSnoozingRemovesTheMark() {
    #expect(back(ent(1), state: snoozed(1, done: 650)) == nil, "done after the wake")
    #expect(back(ent(1), state: snoozed(1, done: 300)) == nil, "done while snoozed")
    #expect(back(ent(1), state: snoozed(1, at: 100, until: 600, done: 50)) != nil, "an older done before the snooze does not count")
}

@Test func snoozedAgainReplacesTheMark() {
    // A new snooze (at t(650) until t(900)) hides the entry; once it runs out the mark is back, from the new snooze.
    let again = snoozed(1, at: 650, until: 900)
    #expect(back(ent(1), state: again, now: 700) == nil)
    #expect(back(ent(1), state: again, now: 950) == SnoozeReturn(snoozedAt: t(650), until: t(900)))
}

// MARK: - Woken early: no mark

@Test func wokenEarlyByAReviewRequestHasNoMark() {
    let p = pr(1, requests: [req(me, 300)])
    #expect(back(ent(1), items: [p], state: snoozed(1)) == nil)
    // A request before the snooze, or for someone else, did not wake it.
    #expect(back(ent(1), items: [pr(1, requests: [req(me, -10)])], state: snoozed(1)) != nil)
    #expect(back(ent(1), items: [pr(1, requests: [req("someone", 300)])], state: snoozed(1)) != nil)
    // With that wake rule off it ran out on its own.
    var s = Settings()
    s.wake.onReviewRequest = false
    #expect(back(ent(1), items: [p], state: snoozed(1), settings: s) != nil)
}

@Test func wokenEarlyByADirectMentionHasNoMark() {
    #expect(back(ent(1), mentions: [mention(1, updated: 300)], state: snoozed(1)) == nil)
    #expect(back(ent(1), mentions: [mention(1, direct: false, updated: 300)], state: snoozed(1)) != nil, "a team mention does not wake")
}

@Test func wokenEarlyByOwnCITurningRedHasNoMark() {
    let red = pr(1, author: me, checks: .failure)
    #expect(back(ent(1), items: [red], state: snoozed(1, checks: .success)) == nil)
    #expect(back(ent(1), items: [red], state: snoozed(1, checks: .failure)) != nil, "red when snoozed: not a wake")
    // Red during the snooze and green again since: the timeline shows it.
    let green = pr(1, author: me, checks: .success)
    let tl = [ev("c", .ciFailed, "ci", 300), ev("p", .ciPassed, "ci", 400)]
    #expect(back(ent(1), items: [green], state: snoozed(1, checks: .success), timeline: tl) == nil)
    #expect(back(ent(1), items: [pr(1, checks: .failure)], state: snoozed(1, checks: .success)) != nil, "someone else's pull request")
}

// MARK: - New activity removes it

@Test func othersActivityAfterTheWakeRemovesTheMark() {
    #expect(back(ent(1), state: snoozed(1), timeline: [ev("1", .comment, "mkral", 650, "hi")]) == nil)
    #expect(back(ent(1), state: snoozed(1), timeline: [ev("1", .comment, me, 650, "mine")]) != nil, "the viewer's own activity keeps it")
    #expect(back(ent(1), state: snoozed(1), timeline: [ev("1", .comment, "mkral", 300, "while snoozed")]) != nil, "activity during the snooze keeps it")
    // Without a timeline GitHub's updatedAt decides.
    #expect(back(ent(1, updated: 650), state: snoozed(1)) == nil)
    #expect(back(ent(1, updated: 500), state: snoozed(1)) != nil)
}

// MARK: - The phrase after the clock (fixed clock and calendar)

@Test func phraseSameDay() {
    let now = at(prague, 2026, 12, 17, 15, 0)   // Thursday
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 17, 8, 30), now: now, calendar: prague) == "from this morning")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 17, 11, 59), now: now, calendar: prague) == "from this morning")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 17, 12, 0), now: now, calendar: prague) == "from earlier today")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 17, 0, 10), now: at(prague, 2026, 12, 17, 0, 40), calendar: prague) == "from this morning")
}

@Test func phraseYesterdayAndThisWeek() {
    let now = at(prague, 2026, 12, 17, 9, 0)    // Thursday
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 16, 23, 50), now: now, calendar: prague) == "from yesterday")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 15, 14, 0), now: now, calendar: prague) == "from Tue")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 11, 14, 0), now: now, calendar: prague) == "from Fri", "six days back")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 10, 14, 0), now: now, calendar: prague) == "from 10 Dec", "a week back")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 3, 9, 0), now: now, calendar: prague) == "from 3 Dec")
}

@Test func phraseAcrossAWeekend() {
    let monday = at(prague, 2026, 12, 21, 9, 5)
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 18, 16, 20), now: monday, calendar: prague) == "from Fri")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 19, 10, 0), now: monday, calendar: prague) == "from Sat")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 20, 22, 0), now: monday, calendar: prague) == "from yesterday", "Sunday")
}

@Test func phraseAcrossAYearBoundary() {
    let newYear = at(prague, 2027, 1, 1, 10, 0)  // Friday
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 31, 18, 0), now: newYear, calendar: prague) == "from yesterday")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 28, 9, 0), now: newYear, calendar: prague) == "from Mon")
    #expect(snoozedFromPhrase(at(prague, 2026, 12, 3, 9, 0), now: at(prague, 2027, 1, 4, 9, 0), calendar: prague) == "from 3 Dec")
    #expect(snoozedFromPhrase(at(prague, 2025, 12, 3, 9, 0), now: at(prague, 2027, 1, 4, 9, 0), calendar: prague) == "from 3 Dec 2025",
            "over a year back: with the year")
}

@Test func phraseFollowsTheCalendarsTimeZone() {
    // 23:30 in Prague is the next morning in Tokyo.
    let tokyo = zoned("Asia/Tokyo")
    let snoozedAt = at(prague, 2026, 12, 16, 23, 30), now = at(prague, 2026, 12, 17, 9, 0)
    #expect(snoozedFromPhrase(snoozedAt, now: now, calendar: prague) == "from yesterday")
    #expect(snoozedFromPhrase(snoozedAt, now: now, calendar: tokyo) == "from this morning")
}

@Test func tooltipGivesTheFullFacts() {
    let now = at(prague, 2026, 12, 17, 10, 0)
    let r = SnoozeReturn(snoozedAt: at(prague, 2026, 12, 16, 14, 10), until: at(prague, 2026, 12, 17, 9, 0))
    #expect(snoozeReturnTooltip(r, now: now, calendar: prague) == "Snoozed yesterday 14:10 until today 9:00")
    let weekend = SnoozeReturn(snoozedAt: at(prague, 2026, 12, 18, 16, 20), until: at(prague, 2026, 12, 21, 9, 0))
    #expect(snoozeReturnTooltip(weekend, now: at(prague, 2026, 12, 23, 8, 0), calendar: prague) == "Snoozed Fri 16:20 until Mon 9:00")
    let old = SnoozeReturn(snoozedAt: at(prague, 2026, 11, 27, 9, 5), until: at(prague, 2026, 12, 3, 9, 0))
    #expect(snoozeReturnTooltip(old, now: at(prague, 2027, 1, 2, 9, 0), calendar: prague) == "Snoozed 27 Nov 2026 9:05 until 3 Dec 2026 9:00")
}

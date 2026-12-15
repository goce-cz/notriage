import Foundation
import Testing
@testable import NotriageCore

// Reuses `t` and `me` from RulesTests.swift.

private let utc = TimeZone(identifier: "UTC")!
private func limit(_ remaining: Int, resetAt minutes: Double, cost: Int = 1) -> GitHubRateLimit {
    GitHubRateLimit(cost: cost, remaining: remaining, resetAt: t(minutes))
}

@Suite struct RateLimitTests {
    @Test func backoffOnlyBelowReserveBeforeReset() {
        #expect(rateLimitBackoff(nil, now: t(0)) == nil)
        #expect(rateLimitBackoff(limit(4000, resetAt: 30), now: t(0)) == nil)
        #expect(rateLimitBackoff(limit(500, resetAt: 30), now: t(0)) == nil)
        #expect(rateLimitBackoff(limit(499, resetAt: 30), now: t(0)) == t(30))
        #expect(rateLimitBackoff(limit(0, resetAt: 30), now: t(31)) == nil, "the window has reset")
        #expect(rateLimitBackoff(limit(900, resetAt: 30), now: t(0), reserve: 1000) == t(30))
    }

    @Test func lowestRemainingOfLatestWindowWins() {
        let a = limit(4000, resetAt: 60), b = limit(3990, resetAt: 60)
        #expect(newerRateLimit(nil, a) == a)
        #expect(newerRateLimit(a, b) == b)
        #expect(newerRateLimit(b, a) == b, "an answer that arrives late does not raise remaining")
        let next = limit(4990, resetAt: 120)
        #expect(newerRateLimit(b, next) == next, "a new window")
        #expect(newerRateLimit(next, b) == next, "an answer from the old window")
    }

    @Test func messages() {
        let reset = ISO8601DateFormatter().date(from: "2026-12-15T14:05:00Z")!
        #expect(rateLimitMessage(resetAt: reset, exhausted: false, timeZone: utc) == "GitHub rate limit nearly used up; next sync after 14:05")
        #expect(rateLimitMessage(resetAt: reset, exhausted: true, timeZone: utc) == "GitHub rate limit used up; next sync after 14:05")
        #expect(rateLimitMessage(resetAt: nil, exhausted: true).hasPrefix("GitHub rate limit used up; next sync after"))
        #expect(String(describing: GitHubError.rateLimited(resetAt: nil, exhausted: false)).hasPrefix("GitHub rate limit nearly used up"))
    }

    @Test func recognisesRateLimitErrors() {
        #expect(isRateLimitText("API rate limit exceeded for user ID 123."))
        #expect(isRateLimitText("gh: API rate limit already exceeded for user ID 1. (HTTP 403)"))
        #expect(!isRateLimitText("You have exceeded a secondary rate limit"))
        #expect(!isRateLimitText("Could not resolve to a Repository"))
    }

    @Test func meterAndAllowanceCheck() throws {
        let meter = GitHubCostMeter()
        try checkRateLimitAllowance(now: t(0), meter: meter)
        let (value, cost, requests) = meter.measure { () -> Int in
            meter.record(limit(4000, resetAt: 60, cost: 5))
            meter.record(limit(3995, resetAt: 60, cost: 2))
            return 7
        }
        #expect(value == 7 && cost == 7 && requests == 2 && meter.totalCost == 7)
        #expect(meter.last?.remaining == 3995)
        try checkRateLimitAllowance(now: t(0), meter: meter)

        meter.record(limit(120, resetAt: 60))
        #expect(throws: GitHubError.self) { try checkRateLimitAllowance(now: t(0), meter: meter) }
        try checkRateLimitAllowance(now: t(61), meter: meter)

        meter.recordExhausted(resetAt: t(90))
        do {
            try checkRateLimitAllowance(now: t(0), meter: meter)
            Issue.record("expected a throw")
        } catch let GitHubError.rateLimited(resetAt, exhausted) {
            #expect(resetAt == t(90) && exhausted)
        }
    }
}

@Suite struct QuerySizeTests {
    @Test func searchPagesAskForWhatIsLeft() {
        #expect(searchPageFirst(issueCount: 3, fetched: 0, pageSize: 50) == 3)
        #expect(searchPageFirst(issueCount: 0, fetched: 0, pageSize: 50) == 1)
        #expect(searchPageFirst(issueCount: 120, fetched: 0, pageSize: 50) == 50)
        #expect(searchPageFirst(issueCount: 120, fetched: 100, pageSize: 50) == 20)
        #expect(searchPageFirst(issueCount: 5, fetched: 5, pageSize: 50) == 1, "more appeared since the count")
    }

    @Test func countDocumentIsOneConnectionPerSearch() {
        let doc = searchCountDocument()
        #expect(doc.contains("rateLimit { cost remaining resetAt }"))
        #expect(doc.contains("viewer { login }"))
        #expect(doc.components(separatedBy: "search(type: ISSUE, first: 1,").count == 5)
        #expect(!doc.contains("nodes"))
    }

    @Test func reviewsSizedFromTheSnapshot() {
        #expect(reviewsFirstPage(knownCount: nil) == timelineReviewsFirstPage)
        #expect(reviewsFirstPage(knownCount: 0) == 1)
        #expect(reviewsFirstPage(knownCount: 4) == 5)
        #expect(reviewsFirstPage(knownCount: 62) == timelineWindow)

        let a = TimelineRef(repo: "acme/app", number: 1, isPullRequest: true)
        let b = TimelineRef(repo: "acme/app", number: 2, isPullRequest: true)
        let doc = timelineDocument([a, b], reviewCounts: [a.key: 3])
        #expect(doc.contains("rateLimit { cost remaining resetAt }"))
        #expect(doc.contains("reviews(last: 4)"))
        #expect(doc.contains("reviews(last: \(timelineReviewsFirstPage))"))
        #expect(!doc.contains("fragment TimelineIssue"))
    }

    private func item(_ json: String) throws -> TLItem {
        try JSONDecoder.triage.decode(TLItem.self, from: Data(json.utf8))
    }
    private func review(_ id: String) -> String {
        #"{"id":"\#(id)","state":"COMMENTED","body":"x","submittedAt":"2026-01-01T00:00:00Z"}"#
    }

    @Test func olderReviewsOnlyWhenTruncatedAndShort() throws {
        let complete = try item(#"{"id":"PR1","reviews":{"pageInfo":{"hasPreviousPage":false,"startCursor":"c"},"nodes":[\#(review("r1"))]}}"#)
        #expect(olderReviewsWanted(complete) == nil)

        var short = try item(#"{"id":"PR1","reviews":{"pageInfo":{"hasPreviousPage":true,"startCursor":"c2"},"nodes":[\#(review("r2")),\#(review("r3"))]}}"#)
        let wanted = try #require(olderReviewsWanted(short))
        #expect(wanted.id == "PR1" && wanted.cursor == "c2" && wanted.count == timelineWindow - 2)

        let older = try JSONDecoder.triage.decode(TLConnection<TLReview>.self, from: Data(
            #"{"pageInfo":{"hasPreviousPage":false,"startCursor":"c1"},"nodes":[\#(review("r1"))]}"#.utf8))
        prependReviews(older, to: &short)
        #expect(short.reviews?.all.map(\.id) == ["r1", "r2", "r3"])
        #expect(short.reviews?.truncated == false)
        #expect(olderReviewsWanted(short) == nil)

        let full = (0..<timelineWindow).map { review("r\($0)") }.joined(separator: ",")
        let atWindow = try item(#"{"id":"PR1","reviews":{"pageInfo":{"hasPreviousPage":true,"startCursor":"c"},"nodes":[\#(full)]}}"#)
        #expect(olderReviewsWanted(atWindow) == nil, "already the last \(timelineWindow)")
    }
}

@Suite struct TimelineCacheTests {
    private func item(_ number: Int, updated: Double, checks: CheckState? = nil, reviews: Int = 0) -> Item {
        Item(repo: "acme/app", number: number, title: "PR \(number)", url: "https://github.com/acme/app/pull/\(number)", author: "mkral",
             updatedAt: t(updated), checks: checks,
             reviews: (0..<reviews).map { Review(author: "x", state: .commented, submittedAt: t(Double($0))) })
    }
    private func event(_ id: String) -> TimelineEvent { TimelineEvent(id: id, kind: .comment, actor: "x", at: t(0), body: id) }

    @Test func signatureFollowsUpdatedAtAndChecks() {
        let a = item(1, updated: 10, checks: .pending)
        #expect(timelineSignature(a) == timelineSignature(item(1, updated: 10, checks: .pending)))
        #expect(timelineSignature(a) != timelineSignature(item(1, updated: 11, checks: .pending)))
        #expect(timelineSignature(a) != timelineSignature(item(1, updated: 10, checks: .success)))
        #expect(timelineSignature(a) != timelineSignature(item(1, updated: 10)))
        let m = Mention(repo: "acme/app", number: 1, title: "x", url: "u", isDirect: true, updatedAt: t(10))
        var m2 = m; m2.updatedAt = t(11)
        #expect(timelineSignature(m) != timelineSignature(m2))
    }

    @Test func requestsCoverShownItemsAndMentionsOnce() {
        let snap = Snapshot(viewer: me, items: [item(1, updated: 0, reviews: 3), item(2, updated: 0)],
                            mentions: [Mention(repo: "acme/app", number: 1, title: "x", url: "https://github.com/acme/app/pull/1", isDirect: true, updatedAt: t(0)),
                                       Mention(repo: "acme/lib", number: 7, title: "x", url: "https://github.com/acme/lib/issues/7", isDirect: true, updatedAt: t(0))],
                            fetchedAt: t(0))
        let shown: Set = [itemKey(repo: "acme/app", number: 1), itemKey(repo: "acme/lib", number: 7)]
        let requests = timelineRequests(for: snap, shown: shown)
        #expect(requests.map(\.ref.key) == [itemKey(repo: "acme/app", number: 1), itemKey(repo: "acme/lib", number: 7)])
        #expect(requests[0].ref.isPullRequest && !requests[1].ref.isPullRequest)
        #expect(requests[0].signature.hasPrefix("item|") && requests[1].signature.hasPrefix("mention|"))
        #expect(timelineReviewCounts(snap) == [itemKey(repo: "acme/app", number: 1): 3, itemKey(repo: "acme/app", number: 2): 0])
    }

    @Test func fetchesOnlyNewAndChanged() throws {
        let cache = TimelineCache()
        let r1 = TimelineRequest(ref: TimelineRef(repo: "acme/app", number: 1, isPullRequest: true), signature: "a")
        let r2 = TimelineRequest(ref: TimelineRef(repo: "acme/app", number: 2, isPullRequest: true), signature: "a")
        var asked: [[String]] = []
        func fetch(_ refs: [TimelineRef]) -> [String: [TimelineEvent]] {
            asked.append(refs.map(\.key))
            return Dictionary(uniqueKeysWithValues: refs.map { ($0.key, [event("\($0.number)-\(asked.count)")]) })
        }

        var got = try cache.timelines(for: [r1, r2], viewer: me, fetch: fetch)
        #expect(asked == [[r1.ref.key, r2.ref.key]])
        #expect(got[r1.ref.key] == [event("1-1")])

        got = try cache.timelines(for: [r1, r2], viewer: me, fetch: fetch)
        #expect(asked.count == 1, "nothing changed, nothing fetched")
        #expect(got[r2.ref.key] == [event("2-1")])

        var r2b = r2; r2b.signature = "b"
        got = try cache.timelines(for: [r1, r2b], viewer: me, fetch: fetch)
        #expect(asked.last == [r2.ref.key])
        #expect(got[r2.ref.key] == [event("2-2")] && got[r1.ref.key] == [event("1-1")])

        got = try cache.timelines(for: [r2b], viewer: me, fetch: fetch)
        #expect(asked.count == 2 && got.keys.sorted() == [r2.ref.key], "a dropped item leaves the cache")
        #expect(cache.keys == [r2.ref.key])

        got = try cache.timelines(for: [r1, r2b], viewer: me, fetch: fetch)
        #expect(asked.last == [r1.ref.key], "it comes back as new")

        _ = try cache.timelines(for: [r1, r2b], viewer: "someone-else", fetch: fetch)
        #expect(asked.last == [r1.ref.key, r2.ref.key], "another viewer starts over")
    }

    @Test func failedFetchKeepsOldTimelineAndRetries() throws {
        let cache = TimelineCache()
        let r1 = TimelineRequest(ref: TimelineRef(repo: "acme/app", number: 1, isPullRequest: true), signature: "a")
        _ = try cache.timelines(for: [r1], viewer: me) { _ in [r1.ref.key: [event("old")]] }
        var r1b = r1; r1b.signature = "b"
        let got = try cache.timelines(for: [r1b], viewer: me) { _ in [:] }
        #expect(got[r1.ref.key] == [event("old")], "the last good timeline stays")
        #expect(cache.stale([r1b], viewer: me) == [r1b], "and is fetched again next time")

        #expect(throws: GitHubError.self) {
            try cache.timelines(for: [r1b], viewer: me) { _ in throw GitHubError.rateLimited(resetAt: nil, exhausted: true) }
        }
    }
}

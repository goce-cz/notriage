import Foundation
import Testing
@testable import NotriageCore

// The Reviewed tab. Reuses `t`, `me`, `pr`, `core` from RulesTests.swift.

/// PR 1 by mkral, reviewed by the viewer at minute 10.
private func reviewed(users: [String] = [], teams: [TeamRef] = [], assignees: [String] = [], draft: Bool = false, author: String = "mkral",
                      updated: Double = 100) -> Item {
    pr(1, author: author, draft: draft, updated: updated, assignees: assignees, users: users, teams: teams,
       reviews: [Review(author: me, state: .commented, submittedAt: t(10))])
}
private let mine1 = CommentThread(id: "T1", startedBy: me.uppercased()), mine2 = CommentThread(id: "T2", startedBy: me)
private let theirs = CommentThread(id: "T3", startedBy: "lhorak")

private func reply(_ at: Double, by actor: String = "lhorak", in thread: CommentThread = mine1, bot: Bool? = nil, published: Double? = nil,
                   body: String = "x") -> TimelineEvent {
    TimelineEvent(id: "r\(at)\(actor)", kind: .comment, actor: actor, at: t(at), body: body, place: .threadReply, thread: thread,
                  publishedAt: published.map(t), isBot: bot)
}
private func comment(_ at: Double, by actor: String = "lhorak", place: CommentPlace? = .conversation, bot: Bool? = nil, body: String = "x") -> TimelineEvent {
    TimelineEvent(id: "c\(at)\(actor)", kind: .comment, actor: actor, at: t(at), body: body, place: place, isBot: bot)
}
private func event(_ kind: TimelineKind, _ at: Double, by actor: String = "mkral") -> TimelineEvent {
    TimelineEvent(id: "e\(at)\(kind)", kind: kind, actor: actor, at: t(at))
}

private func snap(_ item: Item, mentions: [Mention] = []) -> Snapshot {
    Snapshot(viewer: me, items: [item], mentions: mentions, fetchedAt: t(1000))
}
private func tabs(_ item: Item, _ timeline: [TimelineEvent]?, mentions: [Mention] = [], rules: Settings.Rules = .init()) -> [Tab: [Entry]] {
    triage(snap(item, mentions: mentions), settings: rules, timelines: timeline.map { [item.key: $0] } ?? [:])
}
private func reason(_ timeline: [TimelineEvent]) -> String? { tabs(reviewed(), timeline)[.reviewed]?.first?.reason }

@Suite struct ReviewedTests {
    @Test func placeInTheTabOrder() {
        #expect(Tab.allCases == [.direct, .team, .reviewed, .mine, .assigned, .mention])
        #expect(Tab.reviewed.title == "Reviewed")
    }

    @Test func replyInMyThread() throws {
        let e = try #require(only(tabs(reviewed(), [reply(20)])))
        #expect(e.tab == .reviewed && e.tone == .neutral && e.reason == "lhorak replied in your thread" && e.newsAt == t(20))
    }

    @Test func whatDoesNotCount() {
        let nothing: [[TimelineEvent]] = [
            [], [reply(20, in: theirs)], [reply(5)], [comment(5)], [reply(20, by: me)], [comment(20, by: me)],
            [event(.pushed, 20), event(.ciFailed, 21), event(.ciPassed, 22), event(.reviewRequested, 23), event(.reopened, 24)],
            [event(.approved, 20, by: "lhorak"), event(.changesRequested, 21, by: "lhorak"), comment(22, place: .review), comment(23, place: .threadStart)],
            [comment(20, place: nil)],
            [comment(20, by: "netlify", bot: true), reply(21, by: "copilot", bot: true)],
        ]
        for timeline in nothing { #expect(isEmpty(tabs(reviewed(), timeline)), "\(timeline.map(\.id))") }
        #expect(isEmpty(tabs(reviewed(), nil)), "no timeline, not known")
        #expect(isEmpty(tabs(reviewed(draft: true), [reply(20)])), "a draft")
        #expect(isEmpty(tabs(reviewed(author: me), [reply(20)])), "the viewer's own")
        #expect(isEmpty(tabs(pr(1, reviews: [Review(author: "lhorak", state: .approved, submittedAt: t(1))]), [comment(20)])), "never reviewed")
    }

    @Test func myLastWordAnswersWhatCameBefore() {
        #expect(reason([reply(20), reply(30, by: me)]) == nil, "answered in a thread")
        #expect(reason([comment(20), comment(30, by: me)]) == nil, "answered at the top level")
        #expect(reason([reply(20), event(.pushed, 30, by: me)]) == "lhorak replied in your thread", "a push is no answer")
        #expect(reason([comment(20), comment(30, by: me), comment(40)]) == "1 new comment since your last comment")
    }

    @Test func replyDraftedBeforeMyReviewAndSubmittedAfter() {
        #expect(reason([reply(5, published: 20)]) == "lhorak replied in your thread")
        #expect(reason([reply(5, published: 9)]) == nil)
    }

    @Test func reasons() {
        #expect(reason([reply(20), reply(21)]) == "2 replies in your thread")
        #expect(reason([reply(20), reply(21, in: mine2)]) == "2 replies in your threads")
        #expect(reason([comment(20)]) == "1 new comment since your review")
        #expect(reason([comment(20), comment(21)]) == "2 new comments since your review")
        #expect(reason([reply(20), comment(21), comment(22)]) == "lhorak replied in your thread, 2 new comments")
        #expect(reason([comment(20), comment(21, place: .review, body: "@\(me) see this")]) == "1 new comment since your review, you were mentioned")
    }

    @Test func precedence() throws {
        #expect(try #require(only(tabs(reviewed(users: [me]), [reply(20)]))).tab == .direct)
        #expect(try #require(only(tabs(reviewed(teams: [core]), [reply(20)]))).tab == .team)
        #expect(try #require(only(tabs(reviewed(assignees: [me]), [reply(20)]))).tab == .reviewed)
        #expect(try #require(only(tabs(reviewed(assignees: [me]), [event(.pushed, 20)]))).tab == .assigned, "nothing new: still assigned")
        #expect(try #require(only(tabs(reviewed(), [reply(20)], mentions: [mention(1)]))).tab == .reviewed)
        #expect(try #require(only(tabs(reviewed(), [reply(20, in: theirs)], mentions: [mention(1)]))).tab == .mention)
    }

    private func shown(_ item: Item, _ timeline: [TimelineEvent], _ state: ItemState, now: Double = 1000, mentions: [Mention] = []) -> Bool {
        let s = snap(item, mentions: mentions), lines = [item.key: timeline]
        return applyState(triage(s, timelines: lines), snapshot: s, states: [item.key: state], now: t(now), timelines: lines)[.reviewed]?.isEmpty == false
    }

    @Test func doneUntilTheNextQualifyingEvent() {
        let item = reviewed()
        let done = ItemState(key: item.key, doneAt: t(25))
        #expect(!shown(item, [reply(20)], done))
        #expect(!shown(item, [reply(20), event(.pushed, 30), event(.ciFailed, 31), event(.approved, 32, by: "tnovak"), reply(33, in: theirs),
                              comment(34, by: "netlify", bot: true)], done), "a push, CI, a review, another thread, a bot")
        #expect(shown(item, [reply(20), reply(30)], done))
        #expect(shown(item, [reply(20), comment(30)], done))
        #expect(shown(item, [reply(20), reply(22, published: 30)], done), "submitted after the done")
        #expect(shown(item, [reply(20), reply(30, in: theirs, body: "@\(me) what do you think?")], done), "a mention anywhere, as before")
    }

    @Test func snoozeIsNotWokenByReplies() {
        let item = reviewed()
        let snoozed = ItemState(key: item.key, snoozedUntil: t(500), snoozedAt: t(25))
        #expect(!shown(item, [reply(20), reply(30), comment(31)], snoozed, now: 100))
        #expect(shown(item, [reply(20)], snoozed, now: 501))
        #expect(shown(item, [reply(20)], snoozed, now: 100, mentions: [mention(1, updated: 30)]), "a direct mention still wakes it")
    }

    @Test func settingOff() throws {
        var rules = Settings.Rules()
        rules.showReviewed = false
        #expect(isEmpty(tabs(reviewed(), [reply(20)], rules: rules)))
        #expect(rules.tabs == [.direct, .team, .mine, .assigned, .mention])
        #expect(timelineKeys(for: snap(reviewed()), settings: rules).isEmpty)
        let decoded = try SettingsStore.decode(Data(#"{"rules": {"showReviewed": false}}"#.utf8))
        #expect(!decoded.rules.showReviewed && Settings().rules.showReviewed)
        #expect(try SettingsStore.decode(SettingsStore.encode(decoded)) == decoded)
    }

    @Test func timelinesOnlyForCandidatesThatChanged() {
        #expect(timelineKeys(for: snap(reviewed())) == [reviewed().key])
        #expect(timelineKeys(for: snap(reviewed(updated: 10))).isEmpty, "nothing since the review")
        #expect(timelineKeys(for: snap(pr(1, updated: 100))).isEmpty, "not reviewed, in no tab")
    }

    @Test func noBannerForTheTab() {
        let s = snap(reviewed()), lines = [reviewed().key: [reply(20), comment(21)]]
        let r = notableEvents(previous: NotableBaseline(), snapshot: s, visible: triage(s, timelines: lines), timelines: lines)
        #expect(r.events.isEmpty)
    }

    @Test func searchDocuments() {
        #expect(searchCountDocument().contains("reviewed: search("))
        #expect(!searchCountDocument(includeReviewed: false).contains("reviewed-by"))
        let sizes = PageSizes(search: 50, nested: 100, threads: 10)
        #expect(!searchDocument([("reviewed", "q", nil, 5)], sizes: sizes).contains("reviewThreads"), "no threads for reviewed pull requests")
        #expect(searchDocument([("mine", "q", nil, 5)], sizes: sizes).contains("reviewThreads(first: 10)"))
    }

    /// The parsing: thread author, drafted replies, bots and top-level comments, from a response as GitHub sends it.
    @Test func parsing() throws {
        let json = #"""
            {"id":"PR1","url":"u",
             "timelineItems":{"pageInfo":{"hasPreviousPage":false},"nodes":[
               {"__typename":"IssueComment","id":"I1","body":"top","createdAt":"2026-01-02T10:00:00Z","author":{"__typename":"User","login":"lhorak"}},
               {"__typename":"IssueComment","id":"I2","body":"deployed","createdAt":"2026-01-02T10:01:00Z","author":{"__typename":"Bot","login":"netlify"}}]},
             "reviews":{"pageInfo":{"hasPreviousPage":false},"nodes":[
               {"id":"R1","state":"COMMENTED","body":"overall","submittedAt":"2026-01-01T10:00:00Z","author":{"__typename":"User","login":"\#(me)"},
                "comments":{"totalCount":1,"nodes":[{"id":"C1","body":"why?","createdAt":"2026-01-01T09:50:00Z","author":{"__typename":"User","login":"\#(me)"},"replyTo":null}]}},
               {"id":"R2","state":"COMMENTED","body":"","submittedAt":"2026-01-01T12:00:00Z","author":{"__typename":"User","login":"mkral"},
                "comments":{"totalCount":1,"nodes":[{"id":"C2","body":"because","createdAt":"2026-01-01T09:59:00Z","author":{"__typename":"User","login":"mkral"},
                  "replyTo":{"id":"C1","author":{"login":"\#(me)"}}}]}}]}}
            """#
        let item = try JSONDecoder.triage.decode(TLItem.self, from: Data(json.utf8))
        let ev = timelineEvents(item, ref: TimelineRef(repo: "acme/app", number: 1, isPullRequest: true), viewer: me)
        let by = Dictionary(uniqueKeysWithValues: ev.map { ($0.id, $0) })
        #expect(by["R1"]?.place == .review && by["C1"]?.place == .threadStart && by["C1"]?.thread == nil)
        #expect(by["C2"]?.place == .threadReply && by["C2"]?.thread == CommentThread(id: "C1", startedBy: me))
        #expect(by["C2"].map { $0.visibleAt > $0.at } == true)
        #expect(by["I1"]?.place == .conversation && by["I1"]?.isBot == false && by["I2"]?.isBot == true)
        let pull = pr(1, reviews: [Review(author: me, state: .commented, submittedAt: by["C1"]!.visibleAt)])
        #expect(reviewedNews(pull, timeline: ev, viewer: me)?.reason == "mkral replied in your thread, 1 new comment")
    }
}

@Test func mcpListsReviewed() async throws {
    let item = reviewed()
    let inbox = MCPMemoryInbox(snapshot: snap(item), timelines: [item.key: [reply(20)]], clock: { t(1000) })
    let tools = MCPTools(inbox: inbox)
    let list = try await tools.call(name: "list_inbox", arguments: ["tab": "reviewed"])
    let listed = try #require((list.structured?["tabs"] as? [[String: Any]])?.first)
    #expect(listed["title"] as? String == "Reviewed" && listed["count"] as? Int == 1)
    let entry = try await tools.call(name: "get_entry", arguments: ["key": item.key])
    #expect(!entry.isError && entry.structured?["reason"] as? String == "lhorak replied in your thread")
    var off = Settings(); off.rules.showReviewed = false
    await inbox.update(settings: off)
    let without = try await tools.call(name: "list_inbox", arguments: [:])
    #expect((without.structured?["tabs"] as? [[String: Any]])?.compactMap { $0["tab"] as? String } == ["direct", "team", "mine", "assigned", "mention"])
}

@Test func aiInputHasReviewed() throws {
    let item = reviewed(), lines = [item.key: [reply(20)]]
    var ai = Settings.AI(); ai.provider = .claudeCLI
    let prompt = try #require(buildAIPrompt(AIInput(snapshot: snap(item), tabs: triage(snap(item), timelines: lines), timelines: lines, states: [:], settings: ai)))
    #expect(prompt.visibleKeys == [item.key] && prompt.payload.contains("tab=reviewed") && prompt.system.contains("reviewed = "))
}

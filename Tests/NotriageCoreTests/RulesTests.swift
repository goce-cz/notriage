import Foundation
import Testing
@testable import NotriageCore

// MARK: - Fixtures

let base = Date(timeIntervalSince1970: 1_800_000_000)
func t(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }

let me = "jirist"
let core = TeamRef(org: "acme", slug: "core")
let web = TeamRef(org: "acme", slug: "web")

func pr(_ number: Int, author: String = "mkral", repo: String = "acme/app", draft: Bool = false, updated: Double = 0,
        assignees: [String] = [], decision: ReviewDecision? = nil, checks: CheckState? = nil, mergeable: Bool? = nil,
        autoMerge: Bool = false, users: [String] = [], teams: [TeamRef] = [], requests: [ReviewRequest] = [],
        reviews: [Review] = [], threads: [ReviewThread] = []) -> Item {
    Item(repo: repo, number: number, title: "PR \(number)", url: "https://github.com/\(repo)/pull/\(number)", author: author,
         isPullRequest: true, isDraft: draft, updatedAt: t(updated), assignees: assignees, reviewDecision: decision, checks: checks,
         mergeable: mergeable, autoMergeEnabled: autoMerge, requestedUsers: users, requestedTeams: teams, reviewRequests: requests,
         reviews: reviews, threads: threads)
}

func issue(_ number: Int, author: String = "mkral", repo: String = "acme/app", updated: Double = 0, assignees: [String] = []) -> Item {
    Item(repo: repo, number: number, title: "Issue \(number)", url: "https://github.com/\(repo)/issues/\(number)", author: author,
         isPullRequest: false, updatedAt: t(updated), assignees: assignees)
}

func mention(_ number: Int, repo: String = "acme/app", direct: Bool = true, draft: Bool = false, updated: Double = 0) -> Mention {
    Mention(repo: repo, number: number, title: "Mention \(number)", url: "https://github.com/\(repo)/pull/\(number)",
            isDirect: direct, isDraft: draft, updatedAt: t(updated))
}

func run(_ items: [Item] = [], mentions: [Mention] = [], teams: [String: [String]] = [:], viewer: String = me) -> [Tab: [Entry]] {
    triage(Snapshot(viewer: viewer, items: items, mentions: mentions, teamMembers: teams, fetchedAt: t(1000)))
}

/// The only entry across all tabs, with its tab. Fails if there is not exactly one.
func only(_ r: [Tab: [Entry]], sourceLocation: SourceLocation = #_sourceLocation) -> Entry? {
    let all = Tab.allCases.flatMap { r[$0] ?? [] }
    #expect(all.count == 1, "expected exactly one entry, got \(all.map { "\($0.tab): \($0.reason)" })", sourceLocation: sourceLocation)
    return all.count == 1 ? all[0] : nil
}

func isEmpty(_ r: [Tab: [Entry]]) -> Bool { Tab.allCases.allSatisfy { r[$0]?.isEmpty == true } }

// MARK: - General

@Test func everyTabIsAKeyEvenWhenEmpty() {
    let r = run()
    #expect(Set(r.keys) == Set(Tab.allCases))
    #expect(isEmpty(r))
}

@Test func entryFieldsAreCopied() throws {
    let item = pr(7, repo: "acme/api", updated: 42, users: [me])
    let e = try #require(only(run([item])))
    #expect(e == Entry(tab: .direct, repo: "acme/api", number: 7, title: "PR 7", url: "https://github.com/acme/api/pull/7",
                       reason: "mkral asked for your review", tone: .review, updatedAt: t(42)))
}

// MARK: - 1. direct

@Test func directAsked() throws {
    let e = try #require(only(run([pr(1, users: [me])])))
    #expect(e.tab == .direct && e.tone == .review && e.reason == "mkral asked for your review")
}

@Test func directReRequested() throws {
    let item = pr(1, users: [me],
                  requests: [ReviewRequest(user: me, at: t(0)), ReviewRequest(user: me, at: t(20))],
                  reviews: [Review(author: me, state: .changesRequested, submittedAt: t(10))])
    #expect(try #require(only(run([item]))).reason == "mkral re-requested your review")
}

@Test func directReviewAfterLatestRequestIsNotReRequest() throws {
    // v reviewed after the (only) request; the request is still pending (e.g. new one with no event) -> plain ask.
    let item = pr(1, users: [me], requests: [ReviewRequest(user: me, at: t(0))],
                  reviews: [Review(author: me, state: .commented, submittedAt: t(10))])
    #expect(try #require(only(run([item]))).reason == "mkral asked for your review")
}

@Test func directReviewWithNoRequestEventIsPlainAsk() throws {
    let item = pr(1, users: [me], reviews: [Review(author: me, state: .commented, submittedAt: t(10))])
    #expect(try #require(only(run([item]))).reason == "mkral asked for your review")
}

@Test func directReRequestIgnoresOtherPeoplesRequestsAndReviews() throws {
    let item = pr(1, users: [me],
                  requests: [ReviewRequest(user: "alice", at: t(20)), ReviewRequest(user: me, at: t(5))],
                  reviews: [Review(author: "alice", state: .approved, submittedAt: t(10))])
    #expect(try #require(only(run([item]))).reason == "mkral asked for your review")
}

@Test func directHiddenOnOthersDraft() {
    #expect(isEmpty(run([pr(1, draft: true, users: [me])])))
}

@Test func directNotForOwnPR() throws {
    // Requested on my own PR (odd but possible): it is "mine", never "direct".
    let item = pr(1, author: me, decision: .approved, checks: .success, mergeable: true, users: [me])
    #expect(try #require(only(run([item]))).tab == .mine)
}

@Test func directNotForIssue() {
    #expect(isEmpty(run([issue(1)])))
}

// MARK: - 2. team

@Test func teamWaiting() throws {
    let item = pr(1, teams: [core], requests: [ReviewRequest(team: core, at: t(0))])
    let e = try #require(only(run([item], teams: ["acme/core": [me, "alice", "mkral"]])))
    #expect(e.tab == .team && e.tone == .review && e.reason == "mkral asked @acme/core")
}

@Test func teamPickedUpByCommentOnlyReview() {
    let item = pr(1, teams: [core], requests: [ReviewRequest(team: core, at: t(0))],
                  reviews: [Review(author: "alice", state: .commented, submittedAt: t(5))])
    #expect(isEmpty(run([item], teams: ["acme/core": [me, "alice"]])))
}

@Test(arguments: [ReviewState.approved, .changesRequested, .commented, .dismissed])
func teamPickedUpByAnyReviewState(_ state: ReviewState) {
    let item = pr(1, teams: [core], requests: [ReviewRequest(team: core, at: t(0))],
                  reviews: [Review(author: "alice", state: state, submittedAt: t(5))])
    #expect(isEmpty(run([item], teams: ["acme/core": [me, "alice"]])))
}

@Test func teamReviewBeforeLatestRequestDoesNotCount() throws {
    let item = pr(1, teams: [core],
                  requests: [ReviewRequest(team: core, at: t(0)), ReviewRequest(team: core, at: t(30))],
                  reviews: [Review(author: "alice", state: .approved, submittedAt: t(10))])
    #expect(try #require(only(run([item], teams: ["acme/core": [me, "alice"]]))).tab == .team)
}

@Test func teamReviewWithNoRequestEventCounts() {
    let item = pr(1, teams: [core], reviews: [Review(author: "alice", state: .commented, submittedAt: t(-100))])
    #expect(isEmpty(run([item], teams: ["acme/core": [me, "alice"]])))
}

@Test func teamReviewByAuthorDoesNotCount() throws {
    let item = pr(1, author: "alice", teams: [core], requests: [ReviewRequest(team: core, at: t(0))],
                  reviews: [Review(author: "alice", state: .commented, submittedAt: t(5))])
    #expect(try #require(only(run([item], teams: ["acme/core": [me, "alice"]]))).reason == "alice asked @acme/core")
}

@Test func teamReviewByViewerDoesNotCount() throws {
    let item = pr(1, teams: [core], requests: [ReviewRequest(team: core, at: t(0))],
                  reviews: [Review(author: me, state: .commented, submittedAt: t(5))])
    #expect(try #require(only(run([item], teams: ["acme/core": [me, "alice"]]))).tab == .team)
}

@Test func teamReviewByNonMemberDoesNotCount() throws {
    let item = pr(1, teams: [core], requests: [ReviewRequest(team: core, at: t(0))],
                  reviews: [Review(author: "outsider", state: .approved, submittedAt: t(5))])
    #expect(try #require(only(run([item], teams: ["acme/core": [me, "alice"]]))).tab == .team)
}

@Test func teamRequestForOtherTeamDoesNotResetPickup() {
    // alice reviewed after core's request; a later request for web must not make core look unpicked.
    let item = pr(1, teams: [core], requests: [ReviewRequest(team: core, at: t(0)), ReviewRequest(team: web, at: t(20))],
                  reviews: [Review(author: "alice", state: .commented, submittedAt: t(10))])
    #expect(isEmpty(run([item], teams: ["acme/core": [me, "alice"]])))
}

@Test func teamUnknownMembershipCountsAsMineAndWaiting() throws {
    let item = pr(1, teams: [core], reviews: [Review(author: "alice", state: .approved, submittedAt: t(5))])
    let e = try #require(only(run([item], teams: [:])))
    #expect(e.tab == .team && e.reason == "mkral asked @acme/core")
}

@Test func teamViewerNotAMember() {
    #expect(isEmpty(run([pr(1, teams: [core])], teams: ["acme/core": ["alice", "bob"]])))
}

@Test func teamFirstQualifyingTeamIsNamed() throws {
    // core is not v's team, web is -> reason names web.
    let item = pr(1, teams: [core, web])
    let e = try #require(only(run([item], teams: ["acme/core": ["alice"], "acme/web": [me]])))
    #expect(e.reason == "mkral asked @acme/web")
}

@Test func teamPickedUpTeamSkippedForNextTeam() throws {
    let item = pr(1, teams: [core, web], reviews: [Review(author: "alice", state: .commented, submittedAt: t(5))])
    let e = try #require(only(run([item], teams: ["acme/core": [me, "alice"], "acme/web": [me, "bob"]])))
    #expect(e.reason == "mkral asked @acme/web")
}

@Test func teamHiddenOnOthersDraft() {
    #expect(isEmpty(run([pr(1, draft: true, teams: [core])], teams: ["acme/core": [me]])))
}

@Test func teamNotForOwnPR() {
    // My own PR requested from my team, waiting on others: hidden (not team, and mine has nothing to do).
    #expect(isEmpty(run([pr(1, author: me, teams: [core])], teams: ["acme/core": [me, "alice"]])))
}

// MARK: - 3. mine

@Test func mineChangesRequestedUsesMostRecentReviewer() throws {
    let item = pr(1, author: me, decision: .changesRequested,
                  reviews: [Review(author: "alice", state: .changesRequested, submittedAt: t(1)),
                            Review(author: "bob", state: .changesRequested, submittedAt: t(3)),
                            Review(author: "carol", state: .approved, submittedAt: t(5))])
    let e = try #require(only(run([item])))
    #expect(e.tab == .mine && e.tone == .blocked && e.reason == "bob requested changes")
}

@Test func mineChangesRequestedFallback() throws {
    let item = pr(1, author: me, decision: .changesRequested)
    #expect(try #require(only(run([item]))).reason == "Changes requested")
}

@Test func mineChangesRequestedWithThreads() throws {
    let one = pr(1, author: me, decision: .changesRequested,
                 reviews: [Review(author: "alice", state: .changesRequested, submittedAt: t(1))],
                 threads: [ReviewThread(isResolved: false, lastCommentAuthor: "alice"),
                           ReviewThread(isResolved: true, lastCommentAuthor: "alice"),
                           ReviewThread(isResolved: false, lastCommentAuthor: me)])
    #expect(try #require(only(run([one]))).reason == "alice requested changes, 1 open thread")
    let two = pr(1, author: me, decision: .changesRequested,
                 threads: [ReviewThread(isResolved: false, lastCommentAuthor: "alice"),
                           ReviewThread(isResolved: false, lastCommentAuthor: nil)])
    #expect(try #require(only(run([two]))).reason == "Changes requested, 2 open threads")
}

@Test func mineChangesRequestedBeatsFailingCI() throws {
    let item = pr(1, author: me, decision: .changesRequested, checks: .failure,
                  reviews: [Review(author: "alice", state: .changesRequested, submittedAt: t(1))])
    #expect(try #require(only(run([item]))).reason == "alice requested changes")
}

@Test func mineFailingCI() throws {
    let e = try #require(only(run([pr(1, author: me, checks: .failure)])))
    #expect(e.tone == .blocked && e.reason == "CI is failing")
}

@Test func mineFailingCIBeatsThreadsAndApproval() throws {
    let item = pr(1, author: me, decision: .approved, checks: .failure, mergeable: true,
                  threads: [ReviewThread(isResolved: false, lastCommentAuthor: "alice")])
    #expect(try #require(only(run([item]))).reason == "CI is failing")
}

@Test func mineOpenThreads() throws {
    let one = pr(1, author: me, threads: [ReviewThread(isResolved: false, lastCommentAuthor: "alice")])
    let e = try #require(only(run([one])))
    #expect(e.tone == .blocked && e.reason == "1 open thread")
    let three = pr(1, author: me, threads: [ReviewThread(isResolved: false, lastCommentAuthor: "alice"),
                                            ReviewThread(isResolved: false, lastCommentAuthor: nil),
                                            ReviewThread(isResolved: false, lastCommentAuthor: "bob")])
    #expect(try #require(only(run([three]))).reason == "3 open threads")
}

@Test func mineThreadsBeatApproval() throws {
    let item = pr(1, author: me, decision: .approved, checks: .success, mergeable: true,
                  threads: [ReviewThread(isResolved: false, lastCommentAuthor: "alice")])
    #expect(try #require(only(run([item]))).reason == "1 open thread")
}

@Test func mineThreadsAnsweredByViewerOrResolvedDoNotCount() {
    let item = pr(1, author: me, threads: [ReviewThread(isResolved: false, lastCommentAuthor: "JIRIST"),
                                           ReviewThread(isResolved: true, lastCommentAuthor: "alice")])
    #expect(isEmpty(run([item])))
}

@Test func mineReady() throws {
    let item = pr(1, author: me, decision: .approved, checks: .success, mergeable: true,
                  reviews: [Review(author: "alice", state: .approved, submittedAt: t(1)),
                            Review(author: "bob", state: .changesRequested, submittedAt: t(2)),
                            Review(author: "bob", state: .approved, submittedAt: t(3)),
                            Review(author: "carol", state: .approved, submittedAt: t(4)),
                            Review(author: "carol", state: .dismissed, submittedAt: t(5)),
                            Review(author: "dave", state: .commented, submittedAt: t(6))])
    let e = try #require(only(run([item])))
    #expect(e.tab == .mine && e.tone == .ready && e.reason == "Approved by 2, ready to merge")
}

@Test func mineReadyWithNoChecksAndNoApprovingReviews() throws {
    let item = pr(1, author: me, decision: .approved, checks: nil, mergeable: true)
    #expect(try #require(only(run([item]))).reason == "Approved, ready to merge")
}

@Test func mineAutoMergeSuppressesReady() {
    #expect(isEmpty(run([pr(1, author: me, decision: .approved, checks: .success, mergeable: true, autoMerge: true)])))
}

@Test func minePendingChecksSuppressReady() {
    #expect(isEmpty(run([pr(1, author: me, decision: .approved, checks: .pending, mergeable: true)])))
}

@Test(arguments: [false, nil] as [Bool?])
func mineNotMergeableSuppressesReady(_ mergeable: Bool?) {
    #expect(isEmpty(run([pr(1, author: me, decision: .approved, checks: .success, mergeable: mergeable)])))
}

@Test func mineDraftIsNeverReadyButStillShowsBlockers() throws {
    #expect(isEmpty(run([pr(1, author: me, draft: true, decision: .approved, checks: .success, mergeable: true)])))
    let e = try #require(only(run([pr(2, author: me, draft: true, checks: .failure)])))
    #expect(e.tab == .mine && e.reason == "CI is failing")
}

@Test func mineWaitingOnOthersHidden() {
    #expect(isEmpty(run([pr(1, author: me, decision: .reviewRequired, checks: .success, mergeable: true, users: ["alice"])])))
    #expect(isEmpty(run([pr(2, author: me)])))
}

@Test func mineNotForIssues() {
    #expect(isEmpty(run([issue(1, author: me)])))
}

// MARK: - 4. assigned

@Test func assignedPR() throws {
    let e = try #require(only(run([pr(1, assignees: ["alice", me])])))
    #expect(e.tab == .assigned && e.tone == .neutral && e.reason == "Assigned to you")
}

@Test func assignedIssue() throws {
    let e = try #require(only(run([issue(1, assignees: [me])])))
    #expect(e.tab == .assigned && e.reason == "Issue assigned to you")
}

@Test func assignedOwnItemIsNotAssigned() {
    #expect(isEmpty(run([issue(1, author: me, assignees: [me])])))
    #expect(isEmpty(run([pr(2, author: me, assignees: [me])])))
}

@Test func assignedHiddenOnOthersDraft() {
    #expect(isEmpty(run([pr(1, draft: true, assignees: [me])])))
}

// MARK: - 5. mention

@Test func mentionDirectAndTeam() {
    let r = run(mentions: [mention(1, direct: true, updated: 2), mention(2, direct: false, updated: 1)])
    #expect(r[.mention]?.map(\.reason) == ["You were mentioned", "Your team was mentioned"])
    #expect(r[.mention]?.allSatisfy { $0.tone == .neutral && $0.tab == .mention } == true)
}

@Test func mentionDirectOnOthersDraftIsShown() throws {
    // The draft item itself is hidden, but the direct mention gets through.
    let r = run([pr(1, draft: true, users: [me])], mentions: [mention(1, direct: true, draft: true)])
    let e = try #require(only(r))
    #expect(e.tab == .mention && e.reason == "You were mentioned")
}

@Test func mentionTeamOnDraftIsDropped() {
    #expect(isEmpty(run(mentions: [mention(1, direct: false, draft: true)])))
}

@Test func mentionDeduplicatedAgainstEveryOtherTab() {
    let items = [pr(1, users: [me]), pr(2, teams: [core]), pr(3, author: me, checks: .failure), issue(4, assignees: [me])]
    let r = run(items, mentions: (1...5).map { mention($0) })
    #expect(r[.mention]?.map(\.number) == [5])
    #expect(r[.direct]?.count == 1 && r[.team]?.count == 1 && r[.mine]?.count == 1 && r[.assigned]?.count == 1)
}

@Test func mentionDedupIsCaseInsensitiveOnRepo() {
    #expect(run([pr(1, repo: "Acme/App", users: [me])], mentions: [mention(1, repo: "acme/app")])[.mention]?.isEmpty == true)
}

@Test func mentionDedupOnlyMatchesSameRepo() {
    #expect(run([pr(1, repo: "acme/app", users: [me])], mentions: [mention(1, repo: "acme/other")])[.mention]?.count == 1)
}

@Test func mentionOfItemNotShownElsewhereStillAppears() {
    // My own PR waiting on others is not in "mine", so its mention is shown.
    #expect(run([pr(1, author: me)], mentions: [mention(1)])[.mention]?.count == 1)
}

@Test func mentionSameItemTwiceShownOncePreferringDirect() throws {
    let r = run(mentions: [mention(1, direct: false), mention(1, direct: true)])
    #expect(try #require(only(r)).reason == "You were mentioned")
}

// MARK: - Precedence

@Test func directBeatsTeamAndAssigned() throws {
    let item = pr(1, assignees: [me], users: [me], teams: [core])
    #expect(try #require(only(run([item], teams: ["acme/core": [me]]))).tab == .direct)
}

@Test func teamBeatsAssigned() throws {
    let item = pr(1, assignees: [me], teams: [core])
    #expect(try #require(only(run([item], teams: ["acme/core": [me]]))).tab == .team)
}

@Test func pickedUpTeamFallsThroughToAssigned() throws {
    let item = pr(1, assignees: [me], teams: [core], reviews: [Review(author: "alice", state: .commented, submittedAt: t(1))])
    #expect(try #require(only(run([item], teams: ["acme/core": [me, "alice"]]))).tab == .assigned)
}

// MARK: - Case-insensitive logins

@Test func loginsAreCaseInsensitive() throws {
    let v = "JiRiSt"
    // direct + re-request detection
    let d = pr(1, users: ["jirist"], requests: [ReviewRequest(user: "JIRIST", at: t(10))],
               reviews: [Review(author: "jiRIST", state: .commented, submittedAt: t(5))])
    #expect(try #require(only(run([d], viewer: v))).reason == "mkral re-requested your review")
    // team membership, author and reviewer matching
    let tm = pr(2, author: "Alice", teams: [core], reviews: [Review(author: "ALICE", state: .commented, submittedAt: t(1))])
    #expect(try #require(only(run([tm], teams: ["acme/core": ["JIRIST", "alice"]], viewer: v))).tab == .team)
    let tm2 = pr(3, teams: [core], reviews: [Review(author: "BOB", state: .commented, submittedAt: t(1))])
    #expect(isEmpty(run([tm2], teams: ["acme/core": ["jirist", "bob"]], viewer: v)))
    // own PR, own thread replies
    let mine = pr(4, author: "JIRIST", threads: [ReviewThread(isResolved: false, lastCommentAuthor: "jirist"),
                                                 ReviewThread(isResolved: false, lastCommentAuthor: "Alice")])
    #expect(try #require(only(run([mine], viewer: v))).reason == "1 open thread")
    // own draft is not hidden; assignee
    #expect(try #require(only(run([pr(5, author: "jirist", draft: true, checks: .failure)], viewer: v))).tab == .mine)
    #expect(try #require(only(run([issue(6, assignees: ["JIRIST"])], viewer: v))).tab == .assigned)
    #expect(isEmpty(run([issue(7, author: "jIrIsT", assignees: ["jirist"])], viewer: v)))
}

// MARK: - Sorting

@Test func sortedNewestFirstThenRepoThenNumber() {
    let items = [
        issue(2, repo: "acme/b", updated: 10, assignees: [me]),
        issue(3, repo: "acme/a", updated: 10, assignees: [me]),
        issue(9, repo: "acme/z", updated: 30, assignees: [me]),
        issue(1, repo: "acme/a", updated: 10, assignees: [me]),
        issue(2, repo: "acme/a", updated: 5, assignees: [me]),
    ]
    let r = run(items, mentions: [mention(1, repo: "x/y", updated: 1), mention(2, repo: "x/y", updated: 3)])
    #expect(r[.assigned]?.map(\.ref) == ["acme/z #9", "acme/a #1", "acme/a #3", "acme/b #2", "acme/a #2"])
    #expect(r[.mention]?.map(\.number) == [2, 1])
}

@Test func outputDoesNotDependOnInputOrder() {
    let items = [pr(1, updated: 1, users: [me]), pr(2, updated: 1, users: [me]), pr(3, updated: 2, users: [me])]
    #expect(run(items) == run(items.reversed()))
}

// MARK: - End to end through JSON

@Test func snapshotRoundTripsThroughTriageCoders() throws {
    let s = Snapshot(viewer: me, items: [pr(1, users: [me], requests: [ReviewRequest(user: me, at: t(1))])],
                     mentions: [mention(2)], teamMembers: ["acme/core": [me]], fetchedAt: t(100))
    let decoded = try JSONDecoder.triage.decode(Snapshot.self, from: JSONEncoder.triage.encode(s))
    #expect(triage(decoded) == triage(s))
}

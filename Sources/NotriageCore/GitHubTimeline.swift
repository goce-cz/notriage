import Foundation

// Fetches the recent timeline of pull requests and issues through `gh api graphql`. Read-only.
//
// Each request asks for up to `timelineBatchSize` items, one alias per item:
//   i0: repository(owner:, name:) { pullRequest(number:) { ...TimelinePR } }   (or issue(number:) { ...TimelineIssue })
// A pull request reads three connections:
//   - timelineItems(last: 60) filtered to the event types we show (no reviews, see below),
//   - reviews(last: 60) with each review's inline comments: replies in a review thread are stored
//     as one-comment reviews that the timeline leaves out, so reviews come from here only. GitHub
//     prices a query by the nodes it could return, and the comments inside each review make this the
//     expensive part, so each pull request asks for as many as the snapshot says it has (plus one for
//     the viewer's pending review; `timelineReviewsFirstPage` when unknown) and a follow-up request
//     reads older ones (up to 60 in all) only for the pull requests that turn out to have more,
//   - the last commit's statusCheckRollup, for the derived CI event.
// When a connection has older entries than were fetched, events older than the oldest fetched entry
// are dropped, so the two connections cover the same stretch of time.

/// Recent events of each item, oldest first, keyed by TimelineRef.key. An item that could not be
/// read gets no key (and a warning on stderr). Throws only when gh cannot be run at all or every
/// request failed.
///
/// `reviewCounts` (by TimelineRef.key, see `timelineReviewCounts`) sizes each pull request's first page of reviews.
public func fetchTimelines(_ refs: [TimelineRef], viewer: String, reviewCounts: [String: Int] = [:]) throws -> [String: [TimelineEvent]] {
    var unique: [TimelineRef] = []
    var seen: Set<String> = []
    for ref in refs where seen.insert(ref.key).inserted { unique.append(ref) }
    guard !unique.isEmpty else { return [:] }

    let batches = stride(from: 0, to: unique.count, by: timelineBatchSize).map {
        Array(unique[$0..<min($0 + timelineBatchSize, unique.count)])
    }
    let collector = BatchCollector(count: batches.count)
    // A few requests at a time; GitHub's secondary rate limits frown on more.
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 4
    for (index, batch) in batches.enumerated() {
        queue.addOperation {
            do {
                collector.set(index, .success(try fetchTimelineBatch(batch, viewer: viewer, reviewCounts: reviewCounts)))
            } catch {
                collector.set(index, .failure(error))
            }
        }
    }
    queue.waitUntilAllOperationsAreFinished()

    var result: [String: [TimelineEvent]] = [:]
    var failures: [Error] = []
    for (batch, outcome) in zip(batches, collector.results) {
        switch outcome {
        case .success(let events)?:
            result.merge(events) { first, _ in first }
        case .failure(let error)?:
            if case GitHubError.ghNotRunnable = error { throw error }
            if case GitHubError.rateLimited = error { throw error }
            failures.append(error)
            warn("could not read the timeline of \(batch.map(\.displayRef).joined(separator: ", ")): \(error)")
        case nil:
            break
        }
    }
    if failures.count == batches.count, let first = failures.first { throw first }
    return result
}

// MARK: - Sizes

/// Items per GraphQL request.
let timelineBatchSize = 10
/// Timeline items and reviews read per item.
let timelineWindow = 60
/// Commits are read apart from the other events, so a rebase of a long branch cannot push comments out of the window.
let timelineCommitWindow = 40
/// Reviews read in the batch request; the rest of `timelineWindow` comes from a follow-up when there are more.
let timelineReviewsFirstPage = 20
/// Inline comments read per review.
let reviewCommentsPerReview = 50
/// Status contexts read for the derived CI event.
let checkContextsRead = 100
// Bodies are cut by `cleanMarkdownBody` (Markdown.swift) to `markdownBodyCharacterLimit` / `markdownBodyLineLimit`.

private final class BatchCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Result<[String: [TimelineEvent]], Error>?]
    init(count: Int) { storage = Array(repeating: nil, count: count) }
    func set(_ index: Int, _ value: Result<[String: [TimelineEvent]], Error>) {
        lock.lock(); storage[index] = value; lock.unlock()
    }
    var results: [Result<[String: [TimelineEvent]], Error>?] { lock.lock(); defer { lock.unlock() }; return storage }
}

private extension TimelineRef {
    var displayRef: String { "\(repo) #\(number)" }
}

// MARK: - Query

private let actorFields = "actor { login }"

/// The last `last` reviews (before the cursor, if given) with their inline comments.
private func reviewsConnection(last: Int, before cursor: String?) -> String {
    let before = cursor.map { ", before: \(gqlString($0))" } ?? ""
    return "reviews(last: \(last)\(before)) { pageInfo { hasPreviousPage startCursor } nodes { "
        + "id url state body submittedAt createdAt author { __typename login } "
        + "comments(first: \(reviewCommentsPerReview)) { totalCount nodes { id url body createdAt author { __typename login } replyTo { id author { login } } } } } }"
}

private let timelineFragments = """
fragment TimelinePR on PullRequest {
  id url
  timelineItems(last: \(timelineWindow), itemTypes: [ISSUE_COMMENT, REVIEW_REQUESTED_EVENT, HEAD_REF_FORCE_PUSHED_EVENT, MERGED_EVENT, CLOSED_EVENT, REOPENED_EVENT, READY_FOR_REVIEW_EVENT]) {
    pageInfo { hasPreviousPage }
    nodes {
      __typename
      ... on IssueComment { id url body createdAt author { __typename login } }
      ... on ReviewRequestedEvent { id createdAt \(actorFields) requestedReviewer { __typename ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Team { slug organization { login } } } }
      ... on HeadRefForcePushedEvent { id createdAt \(actorFields) }
      ... on MergedEvent { id createdAt url \(actorFields) }
      ... on ClosedEvent { id createdAt url \(actorFields) }
      ... on ReopenedEvent { id createdAt \(actorFields) }
      ... on ReadyForReviewEvent { id createdAt url \(actorFields) }
    }
  }
  pushes: timelineItems(last: \(timelineCommitWindow), itemTypes: [PULL_REQUEST_COMMIT]) {
    nodes { __typename ... on PullRequestCommit { id url commit { oid committedDate author { name user { login } } } } }
  }
  commits(last: 1) {
    nodes { commit { oid committedDate statusCheckRollup { state contexts(first: \(checkContextsRead)) {
      nodes { __typename ... on CheckRun { completedAt } ... on StatusContext { createdAt } }
    } } } }
  }
}
fragment TimelineIssue on Issue {
  url
  timelineItems(last: \(timelineWindow), itemTypes: [ISSUE_COMMENT, CLOSED_EVENT, REOPENED_EVENT]) {
    pageInfo { hasPreviousPage }
    nodes {
      __typename
      ... on IssueComment { id url body createdAt author { __typename login } }
      ... on ClosedEvent { id createdAt url \(actorFields) }
      ... on ReopenedEvent { id createdAt \(actorFields) }
    }
  }
}
"""

/// Reviews to ask for in the batch: the known count plus one (a pending review of the viewer's is counted by
/// `reviews(last:)` but not by the snapshot), within 1...timelineWindow.
func reviewsFirstPage(knownCount: Int?) -> Int {
    guard let knownCount else { return timelineReviewsFirstPage }
    return min(max(knownCount + 1, 1), timelineWindow)
}

func timelineDocument(_ refs: [TimelineRef], reviewCounts: [String: Int] = [:]) -> String {
    var lines = ["query {", "  \(rateLimitField)"]
    for (index, ref) in refs.enumerated() {
        let parts = ref.repo.split(separator: "/", maxSplits: 1).map(String.init)
        let owner = parts.first ?? "", name = parts.count > 1 ? parts[1] : ""
        let reviews = reviewsConnection(last: reviewsFirstPage(knownCount: reviewCounts[ref.key]), before: nil)
        let field = ref.isPullRequest ? "pullRequest(number: \(ref.number)) { ...TimelinePR \(reviews) }" : "issue(number: \(ref.number)) { ...TimelineIssue }"
        lines.append("  i\(index): repository(owner: \(gqlString(owner)), name: \(gqlString(name))) { \(field) }")
    }
    lines.append("}")
    var fragments = timelineFragments
    // GraphQL rejects unused fragments.
    if !refs.contains(where: \.isPullRequest) { fragments = String(fragments[fragments.range(of: "fragment TimelineIssue")!.lowerBound...]) }
    if !refs.contains(where: { !$0.isPullRequest }) { fragments = String(fragments[..<fragments.range(of: "fragment TimelineIssue")!.lowerBound]) }
    return lines.joined(separator: "\n") + "\n" + fragments
}

// MARK: - Response

struct TLReviewer: Decodable {
    struct Org: Decodable { var login: String }
    var __typename: String
    var login: String?
    var slug: String?
    var organization: Org?
}

struct TLNode: Decodable {
    struct CommitAuthor: Decodable { var name: String?; var user: Login? }
    struct Commit: Decodable { var oid: String; var committedDate: Date?; var author: CommitAuthor? }
    var __typename: String
    var id: String?
    var url: String?
    var body: String?
    var createdAt: Date?
    var author: Login?
    var actor: Login?
    var requestedReviewer: TLReviewer?
    var commit: Commit?
}

struct TLComment: Decodable {
    var id: String
    var url: String?
    var body: String?
    var createdAt: Date?
    var author: Login?
    /// The thread's first comment (GitHub keeps every reply attached to it); nil for that comment itself.
    var replyTo: Root?
    struct Root: Decodable { var id: String; var author: Login? }
}

struct TLReview: Decodable {
    struct Comments: Decodable { var totalCount: Int?; var nodes: [TLComment?]? }
    var id: String
    var url: String?
    var state: String
    var body: String?
    var submittedAt: Date?
    var createdAt: Date?
    var author: Login?
    var comments: Comments?
}

struct TLBackwardPage: Decodable { var hasPreviousPage: Bool; var startCursor: String? }
struct TLConnection<T: Decodable>: Decodable {
    var pageInfo: TLBackwardPage?
    var nodes: [T?]?
    var all: [T] { (nodes ?? []).compactMap { $0 } }
    var truncated: Bool { pageInfo?.hasPreviousPage == true }
}

struct TLRollup: Decodable {
    struct Context: Decodable { var __typename: String; var completedAt: Date?; var createdAt: Date? }
    struct Contexts: Decodable { var nodes: [Context?]? }
    var state: String
    var contexts: Contexts?
}

struct TLLastCommit: Decodable {
    struct Commit: Decodable { var oid: String; var committedDate: Date?; var statusCheckRollup: TLRollup? }
    var commit: Commit
}

struct TLItem: Decodable {
    var id: String?
    var url: String?
    var timelineItems: TLConnection<TLNode>?
    var reviews: TLConnection<TLReview>?
    var pushes: TLConnection<TLNode>?
    var commits: Nodes<TLLastCommit>?
}

struct TLRepository: Decodable {
    var pullRequest: TLItem?
    var issue: TLItem?
}

private func fetchTimelineBatch(_ refs: [TimelineRef], viewer: String, reviewCounts: [String: Int]) throws -> [String: [TimelineEvent]] {
    // The `rateLimit` key decodes as an empty TLRepository (all its fields are optional) and is never looked up.
    let data = try runGraphQL(timelineDocument(refs, reviewCounts: reviewCounts), as: [String: TLRepository?].self)
    var result: [String: [TimelineEvent]] = [:]
    var items: [(ref: TimelineRef, item: TLItem)] = []
    for (index, ref) in refs.enumerated() {
        guard let repository = data["i\(index)"] ?? nil else {
            warn("no timeline for \(ref.displayRef): repository not found or not readable")
            continue
        }
        guard let item = ref.isPullRequest ? repository.pullRequest : repository.issue else {
            warn("no timeline for \(ref.displayRef): \(ref.isPullRequest ? "pull request" : "issue") not found")
            continue
        }
        items.append((ref, item))
    }
    try fetchOlderReviews(&items)
    for (ref, item) in items {
        result[ref.key] = timelineEvents(item, ref: ref, viewer: viewer)
    }
    return result
}

/// How many older reviews to read for an item, or nil when its reviews are complete or already `timelineWindow` long.
func olderReviewsWanted(_ item: TLItem) -> (id: String, cursor: String, count: Int)? {
    guard let reviews = item.reviews, reviews.truncated, let cursor = reviews.pageInfo?.startCursor, let id = item.id else { return nil }
    let have = reviews.nodes?.count ?? 0
    guard have < timelineWindow else { return nil }
    return (id, cursor, min(timelineWindow - have, 100))
}

/// Prepends an older page of reviews; the item is then truncated only if that page has older ones still.
func prependReviews(_ older: TLConnection<TLReview>, to item: inout TLItem) {
    guard var reviews = item.reviews else { return }
    reviews.nodes = (older.nodes ?? []) + (reviews.nodes ?? [])
    reviews.pageInfo = older.pageInfo
    item.reviews = reviews
}

/// Reads the reviews before the first page for the pull requests that have more, in one request per round,
/// until each has `timelineWindow` reviews or no older ones. A failed request leaves the items as they are
/// (their older events are then cut off, as for any truncated connection).
private func fetchOlderReviews(_ items: inout [(ref: TimelineRef, item: TLItem)]) throws {
    struct Older: Decodable { var reviews: TLConnection<TLReview>? }
    var previousCursors: [Int: String] = [:]
    while true {
        let wanted = items.indices.compactMap { index -> (Int, String, String, Int)? in
            guard let w = olderReviewsWanted(items[index].item), previousCursors[index] != w.cursor else { return nil }
            return (index, w.id, w.cursor, w.count)
        }
        guard !wanted.isEmpty else { return }
        var lines = ["query {", "  \(rateLimitField)"]
        for (index, id, cursor, count) in wanted {
            lines.append("  r\(index): node(id: \(gqlString(id))) { ... on PullRequest { \(reviewsConnection(last: count, before: cursor)) } }")
            previousCursors[index] = cursor
        }
        lines.append("}")
        // As in the batch, the `rateLimit` key decodes as an empty Older and is never looked up.
        let data: [String: Older?]
        do {
            data = try runGraphQL(lines.joined(separator: "\n"), as: [String: Older?].self)
        } catch {
            if case GitHubError.ghNotRunnable = error { throw error }
            if case GitHubError.rateLimited = error { throw error }
            warn("could not read older reviews of \(wanted.map { items[$0.0].ref.displayRef }.joined(separator: ", ")): \(error)")
            return
        }
        for (index, _, _, _) in wanted {
            guard let older = (data["r\(index)"] ?? nil)?.reviews else { continue }
            prependReviews(older, to: &items[index].item)
        }
    }
}

// MARK: - Mapping

/// Turns one item's response into events, oldest first.
func timelineEvents(_ item: TLItem, ref: TimelineRef, viewer: String) -> [TimelineEvent] {
    var events: [TimelineEvent] = []
    var seen: Set<String> = []
    func add(_ event: TimelineEvent) {
        if seen.insert(event.id).inserted { events.append(event) }
    }
    // The oldest moment both connections fully cover; older events are dropped.
    var cutoff: Date?
    func raiseCutoff(_ date: Date?) {
        guard let date else { return }
        cutoff = max(cutoff ?? date, date)
    }

    // Reviews and their inline comments; added after the timeline, but needed first to split pushes.
    var reviewEvents: [TimelineEvent] = []
    if let reviews = item.reviews {
        for review in reviews.all where review.state != "PENDING" {
            let actor = review.author?.login ?? "ghost"
            let at = review.submittedAt ?? review.createdAt
            let body = cleanMarkdownBody(review.body)
            if let at {
                switch review.state {
                case "APPROVED":
                    reviewEvents.append(TimelineEvent(id: review.id, kind: .approved, actor: actor, at: at, body: body, url: review.url))
                case "CHANGES_REQUESTED":
                    reviewEvents.append(TimelineEvent(id: review.id, kind: .changesRequested, actor: actor, at: at, body: body, url: review.url))
                case "COMMENTED":
                    if let body { reviewEvents.append(TimelineEvent(id: review.id, kind: .comment, actor: actor, at: at, body: body, url: review.url,
                                                                              place: .review, isBot: review.author?.isBot)) }
                default:
                    break // DISMISSED: the verdict no longer stands; its inline comments still count
                }
            }
            let comments = (review.comments?.nodes ?? []).compactMap { $0 }
            if let total = review.comments?.totalCount, total > comments.count {
                warn("\(ref.displayRef): a review has \(total) inline comments; only the first \(comments.count) are shown")
            }
            for comment in comments {
                guard let body = cleanMarkdownBody(comment.body), let at = comment.createdAt ?? at else { continue }
                let thread = comment.replyTo.map { CommentThread(id: $0.id, startedBy: $0.author?.login ?? "ghost") }
                reviewEvents.append(TimelineEvent(id: comment.id, kind: .comment, actor: comment.author?.login ?? "ghost", at: at, body: body, url: comment.url,
                                                  place: thread == nil ? .threadStart : .threadReply, thread: thread,
                                                  publishedAt: review.submittedAt.flatMap { $0 > at ? $0 : nil }, isBot: comment.author?.isBot))
            }
        }
        if reviews.truncated {
            raiseCutoff(reviews.all.compactMap { $0.submittedAt ?? $0.createdAt }.min())
        }
    }

    // Timeline items, in GitHub's order, with consecutive commits by one author grouped.
    // Events and commits come as two connections; put them in time order (ties keep events' and commits' own order).
    let events0 = item.timelineItems?.all ?? []
    let nodes = (events0 + (item.pushes?.all ?? [])).enumerated().sorted { a, b in
        let x = a.element.createdAt ?? a.element.commit?.committedDate ?? .distantPast
        let y = b.element.createdAt ?? b.element.commit?.committedDate ?? .distantPast
        return x != y ? x < y : a.offset < b.offset
    }.map(\.element)
    let reviewDates = reviewEvents.map(\.at)
    var pendingPush: (first: String, last: TLNode, count: Int, author: String)?
    func flushPush() {
        guard let push = pendingPush, let at = push.last.commit?.committedDate else { pendingPush = nil; return }
        add(TimelineEvent(id: "push:\(push.first)", kind: .pushed, actor: push.author, at: at,
                          detail: push.count == 1 ? "1 commit" : "\(push.count) commits", url: push.last.url))
        pendingPush = nil
    }
    for node in nodes {
        if node.__typename == "PullRequestCommit" {
            guard let id = node.id, let commit = node.commit else { continue }
            let author = commit.author?.user?.login ?? commit.author?.name ?? "ghost"
            if let push = pendingPush, push.author == author,
               !reviewDates.contains(where: { date in
                   guard let previous = push.last.commit?.committedDate, let current = commit.committedDate else { return false }
                   return date > previous && date <= current
               }) {
                pendingPush = (push.first, node, push.count + 1, author)
            } else {
                flushPush()
                pendingPush = (id, node, 1, author)
            }
            continue
        }
        guard let event = timelineEvent(node, viewer: viewer) else { continue }
        flushPush()
        add(event)
    }
    flushPush()
    if item.timelineItems?.truncated == true {
        // Commits do not count: a rebase gives every commit a new date, which is no measure of how far back
        // the window reaches and would drop every review made before the rebase.
        raiseCutoff(events0.compactMap(\.createdAt).min())
    }

    // A merge also closes the pull request; keep only the merge.
    let merges = events.filter { $0.kind == .merged }.map(\.at)
    events.removeAll { event in event.kind == .closed && merges.contains { abs($0.timeIntervalSince(event.at)) < 60 } }

    for event in reviewEvents { add(event) }

    // CI, derived from the last commit.
    if let commit = item.commits?.all.last?.commit, let rollup = commit.statusCheckRollup {
        let kind: TimelineKind?
        switch rollup.state {
        case "FAILURE", "ERROR": kind = .ciFailed
        case "SUCCESS": kind = .ciPassed
        default: kind = nil // PENDING, EXPECTED
        }
        let finished = (rollup.contexts?.nodes ?? []).compactMap { $0 }.compactMap { $0.completedAt ?? $0.createdAt }.max()
        if let kind, let at = finished ?? commit.committedDate {
            add(TimelineEvent(id: "ci:\(commit.oid):\(rollup.state)", kind: kind, actor: "CI", at: at,
                              detail: nil, url: item.url.map { "\($0)/checks" }))
        }
    }

    if let cutoff { events.removeAll { $0.at < cutoff } }
    // Stable sort: events at the same moment keep the order they were added in.
    return events.enumerated().sorted { a, b in
        a.element.at != b.element.at ? a.element.at < b.element.at : a.offset < b.offset
    }.map(\.element)
}

/// The event for a non-commit timeline item, or nil for anything that is not shown.
private func timelineEvent(_ node: TLNode, viewer: String) -> TimelineEvent? {
    guard let id = node.id, let at = node.createdAt else { return nil }
    let actor = node.actor?.login ?? "ghost"
    switch node.__typename {
    case "IssueComment":
        guard let body = cleanMarkdownBody(node.body) else { return nil }
        return TimelineEvent(id: id, kind: .comment, actor: node.author?.login ?? "ghost", at: at, body: body, url: node.url,
                             place: .conversation, isBot: node.author?.isBot)
    case "ReviewRequestedEvent":
        return TimelineEvent(id: id, kind: .reviewRequested, actor: actor, at: at, detail: requestedDetail(node.requestedReviewer, viewer: viewer))
    case "HeadRefForcePushedEvent":
        return TimelineEvent(id: id, kind: .pushed, actor: actor, at: at, detail: "force-pushed")
    case "MergedEvent":
        return TimelineEvent(id: id, kind: .merged, actor: actor, at: at, url: node.url)
    case "ClosedEvent":
        return TimelineEvent(id: id, kind: .closed, actor: actor, at: at, url: node.url)
    case "ReopenedEvent":
        return TimelineEvent(id: id, kind: .reopened, actor: actor, at: at)
    case "ReadyForReviewEvent":
        return TimelineEvent(id: id, kind: .readyForReview, actor: actor, at: at, url: node.url)
    default:
        return nil
    }
}

/// "you", a login, or "@org/slug".
func requestedDetail(_ reviewer: TLReviewer?, viewer: String) -> String {
    guard let reviewer else { return "ghost" }
    if reviewer.__typename == "Team", let slug = reviewer.slug {
        return "@\(reviewer.organization?.login ?? "?")/\(slug)"
    }
    guard let login = reviewer.login else { return "ghost" }
    return login.caseInsensitiveCompare(viewer) == .orderedSame ? "you" : login
}

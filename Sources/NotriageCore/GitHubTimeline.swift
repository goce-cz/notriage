import Foundation

// Fetches the recent timeline of pull requests and issues through `gh api graphql`. Read-only.
//
// Each request asks for up to `timelineBatchSize` items, one alias per item:
//   i0: repository(owner:, name:) { pullRequest(number:) { ...TimelinePR } }   (or issue(number:) { ...TimelineIssue })
// A pull request reads three connections:
//   - timelineItems(last: 60) filtered to the event types we show (no reviews, see below),
//   - reviews(last: 60) with each review's inline comments: replies in a review thread are stored
//     as one-comment reviews that the timeline leaves out, so reviews come from here only,
//   - the last commit's statusCheckRollup, for the derived CI event.
// When a connection has older entries than were fetched, events older than the oldest fetched entry
// are dropped, so the two connections cover the same stretch of time.

/// Recent events of each item, oldest first, keyed by TimelineRef.key. An item that could not be
/// read gets no key (and a warning on stderr). Throws only when gh cannot be run at all or every
/// request failed.
public func fetchTimelines(_ refs: [TimelineRef], viewer: String) throws -> [String: [TimelineEvent]] {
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
                collector.set(index, .success(try fetchTimelineBatch(batch, viewer: viewer)))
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
/// Inline comments read per review.
let reviewCommentsPerReview = 50
/// Status contexts read for the derived CI event.
let checkContextsRead = 100
/// Bodies longer than this are cut.
let timelineBodyLimit = 500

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

private let timelineFragments = """
fragment TimelinePR on PullRequest {
  url
  timelineItems(last: \(timelineWindow), itemTypes: [ISSUE_COMMENT, REVIEW_REQUESTED_EVENT, PULL_REQUEST_COMMIT, HEAD_REF_FORCE_PUSHED_EVENT, MERGED_EVENT, CLOSED_EVENT, REOPENED_EVENT, READY_FOR_REVIEW_EVENT]) {
    pageInfo { hasPreviousPage }
    nodes {
      __typename
      ... on IssueComment { id url bodyText createdAt author { login } }
      ... on ReviewRequestedEvent { id createdAt \(actorFields) requestedReviewer { __typename ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Team { slug organization { login } } } }
      ... on PullRequestCommit { id url commit { oid committedDate author { name user { login } } } }
      ... on HeadRefForcePushedEvent { id createdAt \(actorFields) }
      ... on MergedEvent { id createdAt url \(actorFields) }
      ... on ClosedEvent { id createdAt url \(actorFields) }
      ... on ReopenedEvent { id createdAt \(actorFields) }
      ... on ReadyForReviewEvent { id createdAt url \(actorFields) }
    }
  }
  reviews(last: \(timelineWindow)) {
    pageInfo { hasPreviousPage }
    nodes {
      id url state bodyText submittedAt createdAt author { login }
      comments(first: \(reviewCommentsPerReview)) { totalCount nodes { id url bodyText createdAt author { login } } }
    }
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
      ... on IssueComment { id url bodyText createdAt author { login } }
      ... on ClosedEvent { id createdAt url \(actorFields) }
      ... on ReopenedEvent { id createdAt \(actorFields) }
    }
  }
}
"""

func timelineDocument(_ refs: [TimelineRef]) -> String {
    var lines = ["query {"]
    for (index, ref) in refs.enumerated() {
        let parts = ref.repo.split(separator: "/", maxSplits: 1).map(String.init)
        let owner = parts.first ?? "", name = parts.count > 1 ? parts[1] : ""
        let field = ref.isPullRequest ? "pullRequest(number: \(ref.number)) { ...TimelinePR }" : "issue(number: \(ref.number)) { ...TimelineIssue }"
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
    var bodyText: String?
    var createdAt: Date?
    var author: Login?
    var actor: Login?
    var requestedReviewer: TLReviewer?
    var commit: Commit?
}

struct TLComment: Decodable {
    var id: String
    var url: String?
    var bodyText: String?
    var createdAt: Date?
    var author: Login?
}

struct TLReview: Decodable {
    struct Comments: Decodable { var totalCount: Int?; var nodes: [TLComment?]? }
    var id: String
    var url: String?
    var state: String
    var bodyText: String?
    var submittedAt: Date?
    var createdAt: Date?
    var author: Login?
    var comments: Comments?
}

struct TLBackwardPage: Decodable { var hasPreviousPage: Bool }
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
    var url: String?
    var timelineItems: TLConnection<TLNode>?
    var reviews: TLConnection<TLReview>?
    var commits: Nodes<TLLastCommit>?
}

struct TLRepository: Decodable {
    var pullRequest: TLItem?
    var issue: TLItem?
}

private func fetchTimelineBatch(_ refs: [TimelineRef], viewer: String) throws -> [String: [TimelineEvent]] {
    let data = try runGraphQL(timelineDocument(refs), as: [String: TLRepository?].self)
    var result: [String: [TimelineEvent]] = [:]
    for (index, ref) in refs.enumerated() {
        guard let repository = data["i\(index)"] ?? nil else {
            warn("no timeline for \(ref.displayRef): repository not found or not readable")
            continue
        }
        guard let item = ref.isPullRequest ? repository.pullRequest : repository.issue else {
            warn("no timeline for \(ref.displayRef): \(ref.isPullRequest ? "pull request" : "issue") not found")
            continue
        }
        result[ref.key] = timelineEvents(item, ref: ref, viewer: viewer)
    }
    return result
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
            let body = plainBody(review.bodyText)
            if let at {
                switch review.state {
                case "APPROVED":
                    reviewEvents.append(TimelineEvent(id: review.id, kind: .approved, actor: actor, at: at, body: body, url: review.url))
                case "CHANGES_REQUESTED":
                    reviewEvents.append(TimelineEvent(id: review.id, kind: .changesRequested, actor: actor, at: at, body: body, url: review.url))
                case "COMMENTED":
                    if let body { reviewEvents.append(TimelineEvent(id: review.id, kind: .comment, actor: actor, at: at, body: body, url: review.url)) }
                default:
                    break // DISMISSED: the verdict no longer stands; its inline comments still count
                }
            }
            let comments = (review.comments?.nodes ?? []).compactMap { $0 }
            if let total = review.comments?.totalCount, total > comments.count {
                warn("\(ref.displayRef): a review has \(total) inline comments; only the first \(comments.count) are shown")
            }
            for comment in comments {
                guard let body = plainBody(comment.bodyText), let at = comment.createdAt ?? at else { continue }
                reviewEvents.append(TimelineEvent(id: comment.id, kind: .comment, actor: comment.author?.login ?? "ghost", at: at, body: body, url: comment.url))
            }
        }
        if reviews.truncated {
            raiseCutoff(reviews.all.compactMap { $0.submittedAt ?? $0.createdAt }.min())
        }
    }

    // Timeline items, in GitHub's order, with consecutive commits by one author grouped.
    let nodes = item.timelineItems?.all ?? []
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
        raiseCutoff(nodes.compactMap { $0.createdAt ?? $0.commit?.committedDate }.min())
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
        guard let body = plainBody(node.bodyText) else { return nil }
        return TimelineEvent(id: id, kind: .comment, actor: node.author?.login ?? "ghost", at: at, body: body, url: node.url)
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

/// Plain text for display: trimmed, trailing spaces and runs of blank lines removed, cut to about
/// `timelineBodyLimit` characters. Nil when nothing is left.
func plainBody(_ text: String?, limit: Int = timelineBodyLimit) -> String? {
    guard let text else { return nil }
    var lines: [String] = []
    var lastBlank = false
    for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
        let line = String(raw).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
        if blank && lastBlank { continue }
        lines.append(blank ? "" : line)
        lastBlank = blank
    }
    var body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty else { return nil }
    if body.count > limit {
        var cut = String(body.prefix(limit))
        // Prefer to end on a word boundary when one is near.
        if let space = cut.lastIndex(where: { $0 == " " || $0 == "\n" }), cut.distance(from: space, to: cut.endIndex) < 40 {
            cut = String(cut[..<space])
        }
        body = cut.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
    return body
}

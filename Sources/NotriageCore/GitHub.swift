import Foundation

// Fetches everything the rules need from GitHub by shelling out to the `gh` CLI.
// Read-only: one GraphQL request per search (run in parallel), REST calls for team members and
// unread notifications, and batched GraphQL lookups of mentioned PRs/issues.

/// Errors raised while talking to GitHub through `gh`.
public enum GitHubError: Error, CustomStringConvertible {
    case ghNotRunnable(String)
    case ghFailed(command: String, status: Int32, stderr: String)
    case badResponse(command: String, detail: String)
    case graphQL([String])
    /// The GraphQL allowance is (nearly) used up; no request was made, or GitHub refused it.
    case rateLimited(resetAt: Date?, exhausted: Bool)
    case timedOut(command: String, seconds: Int)

    public var description: String {
        switch self {
        case .ghNotRunnable(let detail):
            return "Could not run the gh CLI: \(detail)"
        case .ghFailed(let command, let status, let stderr):
            let hint = stderr.localizedCaseInsensitiveContains("auth login") ? " (not signed in? run `gh auth login`)" : ""
            return "`\(command)` failed with exit code \(status)\(hint): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
        case .badResponse(let command, let detail):
            return "Unexpected response from `\(command)`: \(detail)"
        case .graphQL(let messages):
            return "GitHub GraphQL error: \(messages.joined(separator: "; "))"
        case .rateLimited(let resetAt, let exhausted):
            return rateLimitMessage(resetAt: resetAt, exhausted: exhausted)
        case .timedOut(let command, let seconds):
            return "`\(command)` did not finish within \(seconds) s and was stopped"
        }
    }
}

/// Fetches everything the rules need from GitHub.
///
/// Searches and the long connections of a pull request (reviews, review threads, review-request
/// events, pending review requests) are paginated to the end; the page sizes only change how many
/// requests that takes and can be shrunk to exercise pagination. GitHub accepts 1...100 and the
/// values are clamped to that.
///
/// GitHub prices a GraphQL query by how many nodes it could return, so the sizes are chosen to keep
/// that low (see `PageSizes`): a cheap first request counts the results of each search, each search
/// then asks for exactly that many, and review threads (whose last comment is a nested connection,
/// the expensive part) come `threadPageSize` at a time, with the rest fetched only for the pull
/// requests that have more.
///
/// Throws `GitHubError.rateLimited` without asking GitHub when the last known allowance is below
/// `rateLimitReserve` and the window has not reset yet.
///
/// `includeReviewed: false` leaves out the search for pull requests the viewer reviewed (the Reviewed tab). Those come
/// without review threads: the timeline, which is read anyway, says who replied where.
public func fetchSnapshot(includeReviewed: Bool = true, searchPageSize: Int = 50, nestedPageSize: Int = 100, threadPageSize: Int = 10) throws -> Snapshot {
    try checkRateLimitAllowance()
    let clamp = { (n: Int) in min(max(n, 1), 100) }
    let sizes = PageSizes(search: clamp(searchPageSize), nested: clamp(nestedPageSize), threads: clamp(threadPageSize))
    let search = try runSearches(sizes, includeReviewed: includeReviewed)
    let items = search.items
    let teamMembers = fetchTeamMembers(for: items)
    let mentions = try fetchMentions(items: items)
    return Snapshot(viewer: search.viewer, items: items, mentions: mentions, teamMembers: teamMembers, fetchedAt: Date())
}

// MARK: - Running gh

struct GHResult {
    var status: Int32
    var stdout: Data
    var stderr: String
}

/// Reads a pipe to the end on a background thread, so a full stderr pipe cannot block the child.
final class PipeDrain: @unchecked Sendable {
    private var data = Data()
    private let done = DispatchSemaphore(value: 0)
    init(_ handle: FileHandle) {
        Thread.detachNewThread { [self] in
            self.data = handle.readDataToEndOfFile()
            self.done.signal()
        }
    }
    func wait() -> Data { done.wait(); return data }
}

/// Where gh was found, or every place that was tried. Looked up once per process: an app started
/// from Finder or launchd does not get the shell's PATH, so the usual install locations come first.
struct GHLocation: Sendable {
    var path: String?
    var tried: [String]
}

/// Directories appended to the child's PATH so gh can find git and credential helpers.
private let fallbackPathDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

/// Order: $NOTRIAGE_GH, /opt/homebrew/bin/gh, /usr/local/bin/gh, /usr/bin/gh, then the directories of
/// PATH (what `/usr/bin/env gh` would search).
func locateGH(environment: [String: String] = ProcessInfo.processInfo.environment,
              isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> GHLocation {
    var tried: [String] = []
    func attempt(_ path: String) -> String? {
        tried.append(path)
        return isExecutable(path) ? path : nil
    }
    if let override = environment["NOTRIAGE_GH"], !override.isEmpty {
        if let found = attempt(override) { return GHLocation(path: found, tried: tried) }
    } else {
        tried.append("$NOTRIAGE_GH (unset)")
    }
    for candidate in ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"] {
        if let found = attempt(candidate) { return GHLocation(path: found, tried: tried) }
    }
    let pathDirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
    for dir in pathDirs {
        let candidate = (dir as NSString).appendingPathComponent("gh")
        if tried.contains(candidate) { continue }
        if isExecutable(candidate) { return GHLocation(path: candidate, tried: tried + [candidate]) }
    }
    tried.append("PATH=\(environment["PATH"] ?? "(unset)")")
    return GHLocation(path: nil, tried: tried)
}

/// Looked up on first use and cached (global lets are initialised lazily and exactly once).
let ghLocation: GHLocation = locateGH()

/// PATH for the child: the inherited one with the usual binary directories appended.
func childPath(_ inherited: String?) -> String {
    var dirs = (inherited ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
    for dir in fallbackPathDirectories where !dirs.contains(dir) { dirs.append(dir) }
    return dirs.joined(separator: ":")
}

/// A gh call still running after this long is stopped, so one stalled request cannot hold up a
/// refresh for good. Generous because `gh api notifications --paginate` reads every page in one call.
let ghTimeout = 90

func runGH(_ args: [String]) throws -> GHResult {
    guard let gh = ghLocation.path else {
        throw GitHubError.ghNotRunnable("gh not found; looked at \(ghLocation.tried.joined(separator: ", ")). Set NOTRIAGE_GH to its full path.")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: gh)
    process.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = childPath(env["PATH"])
    env["GH_PROMPT_DISABLED"] = "1"
    env["NO_COLOR"] = "1"
    env["GH_NO_UPDATE_NOTIFIER"] = "1"
    process.environment = env
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice
    do { try process.run() } catch { throw GitHubError.ghNotRunnable("\(gh): \(error.localizedDescription)") }
    let stop = DispatchWorkItem { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(ghTimeout), execute: stop)
    let errDrain = PipeDrain(err.fileHandleForReading)
    let stdout = out.fileHandleForReading.readDataToEndOfFile()
    let stderr = String(decoding: errDrain.wait(), as: UTF8.self)
    process.waitUntilExit()
    stop.cancel()
    if process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGTERM {
        throw GitHubError.timedOut(command: commandLine(args), seconds: ghTimeout)
    }
    if process.terminationStatus == 127 {
        throw GitHubError.ghNotRunnable(stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return GHResult(status: process.terminationStatus, stdout: stdout, stderr: stderr)
}

func commandLine(_ args: [String]) -> String {
    // Keep the long GraphQL document out of error messages.
    (["gh"] + args.map { $0.hasPrefix("query=") ? "query=…" : $0 }).joined(separator: " ")
}

/// Runs gh and decodes stdout; throws on a non-zero exit.
func ghJSON<T: Decodable>(_ type: T.Type, _ args: [String]) throws -> T {
    let result = try runGH(args)
    guard result.status == 0 else {
        throw GitHubError.ghFailed(command: commandLine(args), status: result.status, stderr: result.stderr)
    }
    return try decode(type, result.stdout, command: commandLine(args))
}

func decode<T: Decodable>(_ type: T.Type, _ data: Data, command: String) throws -> T {
    do {
        return try JSONDecoder.triage.decode(type, from: data)
    } catch {
        throw GitHubError.badResponse(command: command, detail: String(describing: error))
    }
}

func warn(_ message: String) {
    FileHandle.standardError.write(Data("warning: \(message)\n".utf8))
}

// MARK: - GraphQL searches

/// Page sizes of the snapshot queries.
///
/// The cost of a query is the number of connection requests it could need: one per connection field
/// for every node its parents could return. Under a search of `n` results each connection of a result
/// costs `n` whatever its own `first:`; only connections with a connection inside multiply. That is
/// review threads (`comments(last: 1)` in each), so they get a small first page, while reviews,
/// review-request events and pending requests ask for `nested` at once for free.
struct PageSizes {
    /// Largest search page; a search asks for as many results as it has, up to this.
    var search: Int
    /// Reviews, review-request events and pending requests per page, and every follow-up page.
    var nested: Int
    /// Review threads in the search's first page.
    var threads: Int
}

private let searchQueries: [(alias: String, query: String)] = [
    ("direct", "is:open is:pr draft:false archived:false user-review-requested:@me"),
    ("team", "is:open is:pr draft:false archived:false review-requested:@me -user-review-requested:@me"),
    ("mine", "is:open is:pr archived:false author:@me"),
    ("assigned", "is:open archived:false assignee:@me -author:@me"),
    // Last: a result another search also has is taken from there, with its review threads.
    (reviewedAlias, "is:open is:pr draft:false archived:false reviewed-by:@me -author:@me"),
]
private let reviewedAlias = "reviewed"

private func activeSearches(includeReviewed: Bool) -> [(alias: String, query: String)] {
    includeReviewed ? searchQueries : searchQueries.filter { $0.alias != reviewedAlias }
}

/// A GraphQL string literal.
func gqlString(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

/// `, after: "cursor"`, or nothing for the first page.
func afterArgument(_ cursor: String?) -> String {
    cursor.map { ", after: \(gqlString($0))" } ?? ""
}

let pageInfoFields = "pageInfo { hasNextPage endCursor }"
private let reviewerFields = "requestedReviewer { __typename ... on User { login } ... on Team { slug organization { login } } }"

// The paginated connections of a pull request; used by the search fragment and by the follow-up query.
private func reviewsConnection(_ size: Int, after cursor: String?) -> String {
    "reviews(first: \(size)\(afterArgument(cursor)), states: [APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED]) { nodes { state submittedAt author { login } } \(pageInfoFields) }"
}
private func threadsConnection(_ size: Int, after cursor: String?) -> String {
    "reviewThreads(first: \(size)\(afterArgument(cursor))) { nodes { isResolved comments(last: 1) { nodes { author { login } } } } \(pageInfoFields) }"
}
private func requestsConnection(_ size: Int, after cursor: String?) -> String {
    "reviewRequests(first: \(size)\(afterArgument(cursor))) { nodes { \(reviewerFields) } \(pageInfoFields) }"
}
private func timelineConnection(_ size: Int, after cursor: String?) -> String {
    "timelineItems(first: \(size)\(afterArgument(cursor)), itemTypes: [REVIEW_REQUESTED_EVENT]) { nodes { ... on ReviewRequestedEvent { createdAt \(reviewerFields) } } \(pageInfoFields) }"
}

private func searchFragments(_ sizes: PageSizes, threads: Bool) -> String {
    let nested = sizes.nested
    return """
    fragment PR on PullRequest {
      id number title url isDraft updatedAt
      repository { nameWithOwner }
      headRefName baseRefName headRepository { nameWithOwner }
      author { login }
      assignees(first: 20) { nodes { login } \(pageInfoFields) }
      reviewDecision
      mergeable
      autoMergeRequest { enabledAt }
      commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
      \(requestsConnection(nested, after: nil))
      \(timelineConnection(nested, after: nil))
      \(reviewsConnection(nested, after: nil))
      \(threads ? threadsConnection(sizes.threads, after: nil) : "")
    }
    fragment Iss on Issue {
      number title url updatedAt
      repository { nameWithOwner }
      author { login }
      assignees(first: 20) { nodes { login } \(pageInfoFields) }
    }
    """
}

/// The viewer and the number of results of each search: one connection request per search, so it costs 1.
func searchCountDocument(includeReviewed: Bool = true) -> String {
    var lines = ["query {", "  \(rateLimitField)", "  viewer { login }"]
    for search in activeSearches(includeReviewed: includeReviewed) {
        lines.append("  \(search.alias): search(type: ISSUE, first: 1, query: \(gqlString(search.query))) { issueCount }")
    }
    lines.append("}")
    return lines.joined(separator: "\n")
}

/// One request for the next page of each given search, `first` results each.
func searchDocument(_ pages: [(alias: String, query: String, cursor: String?, first: Int)], sizes: PageSizes) -> String {
    var lines = ["query {", "  \(rateLimitField)"]
    for page in pages {
        lines.append("  \(page.alias): search(type: ISSUE, first: \(page.first)\(afterArgument(page.cursor)), query: \(gqlString(page.query))) "
                     + "{ issueCount nodes { __typename ...PR ...Iss } \(pageInfoFields) }")
    }
    lines.append("}")
    return lines.joined(separator: "\n") + "\n" + searchFragments(sizes, threads: pages.contains { $0.alias != reviewedAlias })
}

/// How many results to ask for: what the search still has by its last count, at least 1, at most `pageSize`.
func searchPageFirst(issueCount: Int, fetched: Int, pageSize: Int) -> Int {
    min(max(issueCount - fetched, 1), pageSize)
}

/// Follow-up query for the remaining pages of a pull request's connections; nil cursors are left out.
private func pullRequestPagesDocument(id: String, reviews: String?, threads: String?, timeline: String?, requests: String?, size: Int) -> String {
    var fields: [String] = []
    if let requests { fields.append(requestsConnection(size, after: requests)) }
    if let reviews { fields.append(reviewsConnection(size, after: reviews)) }
    if let threads { fields.append(threadsConnection(size, after: threads)) }
    if let timeline { fields.append(timelineConnection(size, after: timeline)) }
    return "query {\n  \(rateLimitField)\n  node(id: \(gqlString(id))) {\n    ... on PullRequest {\n      \(fields.joined(separator: "\n      "))\n    }\n  }\n}"
}

struct GQLError: Decodable { var message: String; var type: String? }
struct GQLResponse<D: Decodable>: Decodable {
    var data: D?
    var errors: [GQLError]?
}

private struct SearchCountData: Decodable {
    struct Count: Decodable { var issueCount: Int }
    var viewer: Login?
    var direct: Count?
    var team: Count?
    var mine: Count?
    var assigned: Count?
    var reviewed: Count?

    func count(for alias: String) -> Int? {
        switch alias {
        case "direct": return direct?.issueCount
        case "team": return team?.issueCount
        case "mine": return mine?.issueCount
        case "assigned": return assigned?.issueCount
        case reviewedAlias: return reviewed?.issueCount
        default: return nil
        }
    }
}

private struct SearchData: Decodable {
    var viewer: Login?
    var direct: SearchResult?
    var team: SearchResult?
    var mine: SearchResult?
    var assigned: SearchResult?
    var reviewed: SearchResult?

    func result(for alias: String) -> SearchResult? {
        switch alias {
        case "direct": return direct
        case "team": return team
        case "mine": return mine
        case "assigned": return assigned
        case reviewedAlias: return reviewed
        default: return nil
        }
    }
}

private struct PullRequestPagesData: Decodable {
    struct PullRequestPages: Decodable {
        var reviews: Connection<SearchNode.ReviewNode>?
        var reviewThreads: Connection<SearchNode.ThreadNode>?
        var timelineItems: Connection<SearchNode.EventNode>?
        var reviewRequests: Connection<SearchNode.RequestNode>?
    }
    var node: PullRequestPages?
}

struct Login: Decodable {
    var login: String
    /// Asked for only where it matters (timeline comments): "User", "Bot", ...
    var __typename: String?
    /// A bot account: GitHub's type (GraphQL leaves "[bot]" off the login), or the login as REST writes it.
    var isBot: Bool { __typename == "Bot" || login.lowercased().hasSuffix("[bot]") }
}
struct Nodes<T: Decodable>: Decodable {
    var nodes: [T?]?
    var all: [T] { (nodes ?? []).compactMap { $0 } }
}

struct PageInfo: Decodable {
    var hasNextPage: Bool
    var endCursor: String?
}

/// A connection that may have more pages.
struct Connection<T: Decodable>: Decodable {
    var nodes: [T?]?
    var pageInfo: PageInfo?
    var all: [T] { (nodes ?? []).compactMap { $0 } }
    var hasNextPage: Bool { pageInfo?.hasNextPage == true }

    /// The cursor to continue from, or nil when this is the last page. `previous` guards against
    /// a server that keeps returning the same cursor.
    func nextCursor(after previous: String? = nil) -> String? {
        guard hasNextPage, let cursor = pageInfo?.endCursor, cursor != previous else { return nil }
        return cursor
    }

    /// Appends the nodes of a follow-up page and returns the cursor of the page after it, if any.
    mutating func append(_ page: Connection<T>?, after previous: String) -> String? {
        guard let page else { return nil }
        nodes = (nodes ?? []) + (page.nodes ?? [])
        return page.nextCursor(after: previous)
    }
}

private struct SearchResult: Decodable {
    var issueCount: Int
    var nodes: [SearchNode?]?
    var pageInfo: PageInfo?
}

private struct Reviewer: Decodable {
    struct Org: Decodable { var login: String }
    var __typename: String
    var login: String?
    var slug: String?
    var organization: Org?

    var userLogin: String? { __typename == "User" ? login : nil }
    var team: TeamRef? {
        guard __typename == "Team", let slug, let org = organization?.login else { return nil }
        return TeamRef(org: org, slug: slug)
    }
}

/// A search hit: PullRequest or Issue (fields of the other fragment are absent).
private struct SearchNode: Decodable {
    struct Repo: Decodable { var nameWithOwner: String }
    struct Rollup: Decodable { var state: String }
    struct Commit: Decodable { var statusCheckRollup: Rollup? }
    struct CommitNode: Decodable { var commit: Commit }
    struct RequestNode: Decodable { var requestedReviewer: Reviewer? }
    struct EventNode: Decodable { var createdAt: Date?; var requestedReviewer: Reviewer? }
    struct ReviewNode: Decodable { var state: String; var submittedAt: Date?; var author: Login? }
    struct CommentNode: Decodable { var author: Login? }
    struct ThreadNode: Decodable { var isResolved: Bool; var comments: Nodes<CommentNode>? }

    var __typename: String
    var id: String?
    var number: Int?
    var title: String?
    var url: String?
    var isDraft: Bool?
    var updatedAt: Date?
    var repository: Repo?
    var headRefName: String?
    var baseRefName: String?
    var headRepository: Repo?
    var author: Login?
    var assignees: Connection<Login>?
    var reviewDecision: String?
    var mergeable: String?
    var autoMergeRequest: AutoMerge?
    var commits: Nodes<CommitNode>?
    var reviewRequests: Connection<RequestNode>?
    var timelineItems: Connection<EventNode>?
    var reviews: Connection<ReviewNode>?
    var reviewThreads: Connection<ThreadNode>?

    struct AutoMerge: Decodable { var enabledAt: Date? }

    var ref: String? {
        guard let repo = repository?.nameWithOwner, let number else { return nil }
        return "\(repo) #\(number)"
    }

    func toItem() -> Item? {
        guard __typename == "PullRequest" || __typename == "Issue",
              let number, let title, let url, let updatedAt, let repo = repository?.nameWithOwner else { return nil }
        var item = Item(repo: repo, number: number, title: title, url: url, author: author?.login ?? "ghost",
                        isPullRequest: __typename == "PullRequest", isDraft: isDraft ?? false, updatedAt: updatedAt,
                        assignees: assignees?.all.map(\.login) ?? [])
        guard item.isPullRequest else { return item }

        item.headRefName = headRefName
        item.baseRefName = baseRefName
        item.headRepo = headRepository?.nameWithOwner
        item.reviewDecision = reviewDecision.flatMap(mapReviewDecision)
        item.checks = commits?.all.last?.commit.statusCheckRollup.flatMap { mapCheckState($0.state) }
        item.mergeable = mergeable.flatMap(mapMergeable)
        item.autoMergeEnabled = autoMergeRequest != nil
        let requested = reviewRequests?.all.compactMap(\.requestedReviewer) ?? []
        item.requestedUsers = requested.compactMap(\.userLogin)
        item.requestedTeams = requested.compactMap(\.team)
        item.reviewRequests = (timelineItems?.all ?? []).compactMap { event -> ReviewRequest? in
            guard let at = event.createdAt, let reviewer = event.requestedReviewer else { return nil }
            if let user = reviewer.userLogin { return ReviewRequest(user: user, at: at) }
            if let team = reviewer.team { return ReviewRequest(team: team, at: at) }
            return nil
        }.sorted { $0.at < $1.at }
        item.reviews = (reviews?.all ?? []).compactMap { review -> Review? in
            guard let at = review.submittedAt, let state = mapReviewState(review.state) else { return nil }
            return Review(author: review.author?.login ?? "ghost", state: state, submittedAt: at)
        }.sorted { $0.submittedAt < $1.submittedAt }
        item.threads = (reviewThreads?.all ?? []).map { thread in
            ReviewThread(isResolved: thread.isResolved,
                         lastCommentAuthor: thread.comments?.all.last.map { $0.author?.login ?? "ghost" })
        }
        return item
    }
}

private func mapReviewDecision(_ s: String) -> ReviewDecision? {
    switch s {
    case "APPROVED": return .approved
    case "CHANGES_REQUESTED": return .changesRequested
    case "REVIEW_REQUIRED": return .reviewRequired
    default: return nil
    }
}

private func mapCheckState(_ s: String) -> CheckState? {
    switch s {
    case "SUCCESS": return .success
    case "FAILURE", "ERROR": return .failure
    case "PENDING", "EXPECTED": return .pending
    default: return nil
    }
}

private func mapMergeable(_ s: String) -> Bool? {
    switch s {
    case "MERGEABLE": return true
    case "CONFLICTING": return false
    default: return nil
    }
}

private func mapReviewState(_ s: String) -> ReviewState? {
    switch s {
    case "APPROVED": return .approved
    case "CHANGES_REQUESTED": return .changesRequested
    case "COMMENTED": return .commented
    case "DISMISSED": return .dismissed
    default: return nil // PENDING and anything new
    }
}

/// Runs one GraphQL document. A response with both `data` and `errors` is kept and the errors are
/// printed as warnings; `isUsable` decides whether the data is enough to go on with.
func runGraphQL<D: Decodable>(_ document: String, as type: D.Type, isUsable: (D) -> Bool = { _ in true }) throws -> D {
    let args = ["api", "graphql", "-f", "query=\(document)"]
    let result = try runGH(args)
    let command = commandLine(args)
    if let limit = (try? JSONDecoder.triage.decode(GQLResponse<RateLimitData>.self, from: result.stdout))?.data?.rateLimit {
        GitHubCostMeter.shared.record(limit)
    }
    // gh exits non-zero when the response carries `errors`, but still prints the body.
    guard let response = try? JSONDecoder.triage.decode(GQLResponse<D>.self, from: result.stdout) else {
        if result.status != 0 {
            try throwIfRateLimited(result.stderr + "\n" + String(decoding: result.stdout, as: UTF8.self))
            throw GitHubError.ghFailed(command: command, status: result.status, stderr: result.stderr)
        }
        _ = try decode(GQLResponse<D>.self, result.stdout, command: command) // rethrows the decoding error
        throw GitHubError.badResponse(command: command, detail: "undecodable body")
    }
    let messages = (response.errors ?? []).map(\.message)
    guard let data = response.data, isUsable(data) else {
        if (response.errors ?? []).contains(where: { $0.type == "RATE_LIMITED" }) || messages.contains(where: isRateLimitText) {
            try throwIfRateLimited(nil)
        }
        if !messages.isEmpty { throw GitHubError.graphQL(messages) }
        throw GitHubError.ghFailed(command: command, status: result.status, stderr: result.stderr)
    }
    for message in messages { warn("GitHub GraphQL: \(message)") }
    return data
}

/// The `rateLimit` field every document asks for; decoded on its own so the data types need not know about it.
struct RateLimitData: Decodable { var rateLimit: GitHubRateLimit? }
let rateLimitField = "rateLimit { cost remaining resetAt }"

/// Turns GitHub's "API rate limit exceeded" into `GitHubError.rateLimited` with the reset time (read from the
/// free REST endpoint) and remembers it so the following syncs wait. `text` nil means it is known to be one.
func throwIfRateLimited(_ text: String?) throws {
    if let text, !isRateLimitText(text) { return }
    let reset = fetchGraphQLResetTime()
    GitHubCostMeter.shared.recordExhausted(resetAt: reset)
    throw GitHubError.rateLimited(resetAt: reset, exhausted: true)
}

private func runSearches(_ sizes: PageSizes, includeReviewed: Bool) throws -> (viewer: String, items: [Item]) {
    struct SearchProgress {
        var alias: String
        var query: String
        var cursor: String?
        var finished = false
        var issueCount = 0
        var nodes: [SearchNode] = []
    }
    var searches = activeSearches(includeReviewed: includeReviewed).map { SearchProgress(alias: $0.alias, query: $0.query) }

    // The viewer and how many results each search has, so each page asks for no more than that.
    let counts = try runGraphQL(searchCountDocument(includeReviewed: includeReviewed), as: SearchCountData.self, isUsable: { $0.viewer != nil })
    let viewer = counts.viewer?.login
    for index in searches.indices {
        // A count that came back null (its error was already printed) is fetched with a full page.
        let count = counts.count(for: searches[index].alias) ?? sizes.search
        searches[index].issueCount = count
        if count == 0 { searches[index].finished = true }
    }

    // One request per search that has results, all at once: asked for together in one document they
    // can take long enough for GitHub to give up with a 504.
    let initial = searches
    var failure: Error?
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: initial.count) { index in
        var search = initial[index]
        do {
            while !search.finished {
                let first = searchPageFirst(issueCount: search.issueCount, fetched: search.nodes.count, pageSize: sizes.search)
                let document = searchDocument([(search.alias, search.query, search.cursor, first)], sizes: sizes)
                let data = try runGraphQL(document, as: SearchData.self)
                // A search that came back null (its error was already printed) stops here.
                guard let page = data.result(for: search.alias) else { search.finished = true; break }
                let nodes = (page.nodes ?? []).compactMap { $0 }
                search.issueCount = page.issueCount
                search.nodes += nodes
                let previous = search.cursor
                if page.pageInfo?.hasNextPage == true, let cursor = page.pageInfo?.endCursor, cursor != previous, !nodes.isEmpty {
                    search.cursor = cursor
                } else {
                    search.finished = true
                }
            }
        } catch {
            lock.withLock { if failure == nil { failure = error } }
            return
        }
        lock.withLock { searches[index] = search }
    }
    if let failure { throw failure }
    guard let viewer else { throw GitHubError.badResponse(command: "gh api graphql", detail: "no viewer login") }

    for search in searches where search.issueCount > search.nodes.count {
        warn("search \"\(search.alias)\" matched \(search.issueCount) results but only \(search.nodes.count) could be fetched (GitHub search stops at 1000)")
    }

    var items: [Item] = []
    var seen: Set<String> = []
    for search in searches {
        for var node in search.nodes {
            guard let ref = node.ref, seen.insert(ref).inserted else { continue }
            warnIfTruncated(node, ref: ref)
            try fetchRemainingPages(of: &node, ref: ref, pageSize: sizes.nested)
            if let item = node.toItem() { items.append(item) }
        }
    }
    return (viewer, items)
}

/// Connections that are fetched as a single page; say so if that page was not the whole list.
private func warnIfTruncated(_ node: SearchNode, ref: String) {
    if node.assignees?.hasNextPage == true {
        warn("\(ref) has more than 20 assignees; only the first 20 are used")
    }
}

/// Follows the reviews, review threads, review-request events and pending review requests of a pull
/// request to their last page, appending to the nodes already fetched so they stay oldest first.
private func fetchRemainingPages(of node: inout SearchNode, ref: String, pageSize: Int) throws {
    guard node.__typename == "PullRequest" else { return }
    var reviewsCursor = node.reviews?.nextCursor()
    var threadsCursor = node.reviewThreads?.nextCursor()
    var timelineCursor = node.timelineItems?.nextCursor()
    var requestsCursor = node.reviewRequests?.nextCursor()
    var more: Bool { reviewsCursor != nil || threadsCursor != nil || timelineCursor != nil || requestsCursor != nil }
    guard more else { return }
    guard let id = node.id else {
        warn("\(ref) has more reviews, threads or review requests than were fetched, but no node id to fetch the rest")
        return
    }

    while more {
        let document = pullRequestPagesDocument(id: id, reviews: reviewsCursor, threads: threadsCursor, timeline: timelineCursor,
                                                requests: requestsCursor, size: pageSize)
        let data = try runGraphQL(document, as: PullRequestPagesData.self, isUsable: { $0.node != nil })
        guard let pages = data.node else { return }
        if let cursor = reviewsCursor {
            reviewsCursor = node.reviews?.append(pages.reviews, after: cursor) ?? nil
        }
        if let cursor = threadsCursor {
            threadsCursor = node.reviewThreads?.append(pages.reviewThreads, after: cursor) ?? nil
        }
        if let cursor = timelineCursor {
            timelineCursor = node.timelineItems?.append(pages.timelineItems, after: cursor) ?? nil
        }
        if let cursor = requestsCursor {
            requestsCursor = node.reviewRequests?.append(pages.reviewRequests, after: cursor) ?? nil
        }
    }
}

// MARK: - Team members

private func fetchTeamMembers(for items: [Item]) -> [String: [String]] {
    var teams: [TeamRef] = []
    var seen: Set<String> = []
    for item in items {
        for team in item.requestedTeams + item.reviewRequests.compactMap(\.team) where seen.insert(team.key).inserted {
            teams.append(team)
        }
    }
    var members: [String: [String]] = [:]
    for team in teams {
        do {
            let pages = try ghJSON([[Login]].self, ["api", "orgs/\(team.org)/teams/\(team.slug)/members", "--paginate", "--slurp"])
            members[team.key] = pages.flatMap { $0 }.map(\.login)
        } catch {
            warn("could not read members of team \(team.key): \(error)")
        }
    }
    return members
}

// MARK: - Mentions

private struct Notification: Decodable {
    struct Subject: Decodable { var title: String?; var url: String?; var type: String } // title is null for some workflow runs
    struct Repo: Decodable { var full_name: String; var html_url: String }
    var reason: String
    var unread: Bool
    var updated_at: Date
    var subject: Subject
    var repository: Repo
}

private func fetchMentions(items: [Item]) throws -> [Mention] {
    // The endpoint returns unread notifications only (all=false is the default).
    let pages = try ghJSON([[Notification]].self, ["api", "notifications", "--paginate", "--slurp"])
    let byRef = Dictionary(items.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
    var mentions: [Mention] = []
    var unknown: [Int] = [] // indices of mentions whose subject is not among the fetched items
    for n in pages.flatMap({ $0 }) where n.unread {
        let isDirect: Bool
        switch n.reason {
        case "mention": isDirect = true
        case "team_mention": isDirect = false
        default: continue
        }
        guard n.subject.type == "PullRequest" || n.subject.type == "Issue", let title = n.subject.title,
              let apiURL = n.subject.url, let number = apiURL.split(separator: "/").last.flatMap({ Int($0) }) else { continue }
        let isPR = n.subject.type == "PullRequest"
        let repo = n.repository.full_name
        let webURL = "\(n.repository.html_url)/\(isPR ? "pull" : "issues")/\(number)"
        var mention = Mention(repo: repo, number: number, title: title, url: webURL, isDirect: isDirect, updatedAt: n.updated_at)
        if let item = byRef[mention.ref] {
            mention.isDraft = item.isDraft
            mention.author = item.author
        } else {
            unknown.append(mentions.count)
        }
        mentions.append(mention)
    }

    // Every fetched item is open; any other subject is looked up and dropped unless it is open.
    // One that could not be read is kept.
    let details = lookUpSubjects(unknown.map { (mentions[$0].repo, mentions[$0].number) })
    var closed: Set<Int> = []
    for index in unknown {
        guard let detail = details[mentions[index].ref] else { continue }
        if !detail.isOpen { closed.insert(index); continue }
        mentions[index].isDraft = detail.isDraft ?? false
        mentions[index].author = detail.author?.login ?? "ghost"
    }
    return mentions.indices.filter { !closed.contains($0) }.map { mentions[$0] }
}

/// Issues and pull requests looked up per GraphQL request.
private let subjectBatchSize = 50

private struct SubjectDetail: Decodable {
    var prState: String?    // OPEN, CLOSED or MERGED
    var issueState: String? // OPEN or CLOSED
    var isDraft: Bool?
    var author: Login?
    var isOpen: Bool { (prState ?? issueState) == "OPEN" }
}

private struct SubjectRepo: Decodable { var issueOrPullRequest: SubjectDetail? }

/// State, draft flag and author of each issue or pull request, keyed by "owner/name #number".
/// One that could not be read is missing, with a warning.
private func lookUpSubjects(_ subjects: [(repo: String, number: Int)]) -> [String: SubjectDetail] {
    var details: [String: SubjectDetail] = [:]
    let lock = NSLock()
    // A few requests at a time; GitHub's secondary rate limits frown on more.
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 4
    for start in stride(from: 0, to: subjects.count, by: subjectBatchSize) {
        let batch = Array(subjects[start..<min(start + subjectBatchSize, subjects.count)])
        queue.addOperation {
            // Tried twice: a failed batch keeps all its mentions, most of them likely closed.
            let document = subjectsDocument(batch)
            let data: [String: SubjectRepo?]
            do {
                data = try (try? runGraphQL(document, as: [String: SubjectRepo?].self)) ?? runGraphQL(document, as: [String: SubjectRepo?].self)
            } catch {
                warn("could not read details of \(batch.map { "\($0.repo) #\($0.number)" }.joined(separator: ", ")): \(error)")
                return
            }
            for (index, subject) in batch.enumerated() {
                let ref = "\(subject.repo) #\(subject.number)"
                if let detail = data["s\(index)"]??.issueOrPullRequest {
                    lock.withLock { details[ref] = detail }
                } else {
                    warn("could not read details of \(ref)")
                }
            }
        }
    }
    queue.waitUntilAllOperationsAreFinished()
    return details
}

/// One alias per subject: s0, s1, ... The two `state` fields are aliased apart because their enum
/// types differ, which GraphQL does not allow under one name.
private func subjectsDocument(_ subjects: [(repo: String, number: Int)]) -> String {
    var lines = ["query {", "  \(rateLimitField)"]
    for (index, subject) in subjects.enumerated() {
        let parts = subject.repo.split(separator: "/", maxSplits: 1).map(String.init)
        let owner = parts.first ?? "", name = parts.count > 1 ? parts[1] : ""
        lines.append("  s\(index): repository(owner: \(gqlString(owner)), name: \(gqlString(name))) { issueOrPullRequest(number: \(subject.number)) { "
                     + "... on PullRequest { prState: state isDraft author { login } } ... on Issue { issueState: state author { login } } } }")
    }
    lines.append("}")
    return lines.joined(separator: "\n")
}

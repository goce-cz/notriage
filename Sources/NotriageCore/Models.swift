import Foundation

// Shared contract between the GitHub fetcher (GitHub.swift) and the rules (Rules.swift).
// The fetcher fills a Snapshot; the rules turn a Snapshot into tabs. Neither knows about the other.

public struct TeamRef: Codable, Hashable, Sendable {
    public var org: String
    public var slug: String
    public init(org: String, slug: String) { self.org = org; self.slug = slug }
    /// "org/slug", also the key used in Snapshot.teamMembers.
    public var key: String { "\(org)/\(slug)" }
}

public enum ReviewDecision: String, Codable, Sendable { case approved, changesRequested, reviewRequired }
public enum CheckState: String, Codable, Sendable { case success, failure, pending }
public enum ReviewState: String, Codable, Sendable { case approved, changesRequested, commented, dismissed }

/// One submitted review. Pending (unsubmitted) reviews are never included.
public struct Review: Codable, Equatable, Sendable {
    public var author: String
    public var state: ReviewState
    public var submittedAt: Date
    public init(author: String, state: ReviewState, submittedAt: Date) { self.author = author; self.state = state; self.submittedAt = submittedAt }
}

/// A "review requested" timeline event. Exactly one of `user` / `team` is set.
public struct ReviewRequest: Codable, Equatable, Sendable {
    public var user: String?
    public var team: TeamRef?
    public var at: Date
    public init(user: String? = nil, team: TeamRef? = nil, at: Date) { self.user = user; self.team = team; self.at = at }
}

public struct ReviewThread: Codable, Equatable, Sendable {
    public var isResolved: Bool
    public var lastCommentAuthor: String?
    public init(isResolved: Bool, lastCommentAuthor: String?) { self.isResolved = isResolved; self.lastCommentAuthor = lastCommentAuthor }
}

/// An open pull request or issue that one of the searches returned.
public struct Item: Codable, Equatable, Sendable {
    public var repo: String              // "owner/name"
    public var number: Int
    public var title: String
    public var url: String
    public var author: String
    public var isPullRequest: Bool       // false for issues
    public var isDraft: Bool
    public var updatedAt: Date
    public var assignees: [String]
    // Pull requests only; empty / nil for issues.
    public var reviewDecision: ReviewDecision?
    public var checks: CheckState?       // rollup of the last commit; nil when there are no checks
    public var mergeable: Bool?          // nil when GitHub has not computed it
    public var autoMergeEnabled: Bool
    public var requestedUsers: [String]  // reviewers still requested, by login
    public var requestedTeams: [TeamRef] // teams still requested
    public var reviewRequests: [ReviewRequest] // request events, oldest first
    public var reviews: [Review]         // submitted reviews, oldest first
    public var threads: [ReviewThread]
    // Pull requests only; nil for issues and for items cached before these fields existed.
    public var headRefName: String?      // the PR's branch, e.g. "feature/a"
    public var baseRefName: String?      // the branch it merges into, e.g. "main"
    public var headRepo: String?         // "owner/name" of the head repository; differs from `repo` for forks, nil when unknown

    public init(repo: String, number: Int, title: String, url: String, author: String, isPullRequest: Bool = true, isDraft: Bool = false,
                updatedAt: Date, assignees: [String] = [], reviewDecision: ReviewDecision? = nil, checks: CheckState? = nil, mergeable: Bool? = nil,
                autoMergeEnabled: Bool = false, requestedUsers: [String] = [], requestedTeams: [TeamRef] = [], reviewRequests: [ReviewRequest] = [],
                reviews: [Review] = [], threads: [ReviewThread] = [],
                headRefName: String? = nil, baseRefName: String? = nil, headRepo: String? = nil) {
        self.repo = repo; self.number = number; self.title = title; self.url = url; self.author = author
        self.isPullRequest = isPullRequest; self.isDraft = isDraft; self.updatedAt = updatedAt; self.assignees = assignees
        self.reviewDecision = reviewDecision; self.checks = checks; self.mergeable = mergeable; self.autoMergeEnabled = autoMergeEnabled
        self.requestedUsers = requestedUsers; self.requestedTeams = requestedTeams; self.reviewRequests = reviewRequests
        self.reviews = reviews; self.threads = threads
        self.headRefName = headRefName; self.baseRefName = baseRefName; self.headRepo = headRepo
    }
    public var ref: String { "\(repo) #\(number)" }
}

/// An unread notification whose reason is a mention.
public struct Mention: Codable, Equatable, Sendable {
    public var repo: String
    public var number: Int
    public var title: String
    public var url: String               // web URL
    public var isDirect: Bool            // true: you were mentioned by name; false: one of your teams was
    public var isDraft: Bool             // the subject is a draft pull request
    public var author: String?           // author of the subject, when known
    public var updatedAt: Date
    public init(repo: String, number: Int, title: String, url: String, isDirect: Bool, isDraft: Bool = false, author: String? = nil, updatedAt: Date) {
        self.repo = repo; self.number = number; self.title = title; self.url = url; self.isDirect = isDirect; self.isDraft = isDraft; self.author = author; self.updatedAt = updatedAt
    }
    public var ref: String { "\(repo) #\(number)" }
}

/// Everything the rules need, fetched in one sync.
public struct Snapshot: Codable, Equatable, Sendable {
    public var viewer: String                     // your login
    public var items: [Item]                      // de-duplicated by repo + number
    public var mentions: [Mention]
    /// Members by TeamRef.key, for every team requested on any item. A team missing here means
    /// its membership could not be read; it does not mean the team is empty.
    public var teamMembers: [String: [String]]
    public var fetchedAt: Date
    public init(viewer: String, items: [Item] = [], mentions: [Mention] = [], teamMembers: [String: [String]] = [:], fetchedAt: Date = Date()) {
        self.viewer = viewer; self.items = items; self.mentions = mentions; self.teamMembers = teamMembers; self.fetchedAt = fetchedAt
    }
}

public enum Tab: String, Codable, CaseIterable, Sendable {
    case direct, team, reviewed, mine, assigned, mention
    public var title: String {
        switch self {
        case .direct: return "Asked of you"
        case .team: return "Team"
        case .reviewed: return "Reviewed"
        case .mine: return "Your PRs"
        case .assigned: return "Assigned"
        case .mention: return "Mentions"
        }
    }
}

/// The colour of an entry's dot.
public enum Tone: String, Codable, Sendable { case review, blocked, ready, neutral }

/// One row in a tab.
public struct Entry: Codable, Equatable, Sendable {
    public var tab: Tab
    public var repo: String
    public var number: Int
    public var title: String
    public var url: String
    public var reason: String            // the grey sentence, e.g. "mkral asked for your review"
    public var tone: Tone
    public var updatedAt: Date
    /// Reviewed only: the latest event that counts there. A done entry comes back for a later one and for nothing else
    /// (`doneStillHides`). nil in the other tabs, where anyone else's activity brings an entry back.
    public var newsAt: Date?
    public init(tab: Tab, repo: String, number: Int, title: String, url: String, reason: String, tone: Tone, updatedAt: Date, newsAt: Date? = nil) {
        self.tab = tab; self.repo = repo; self.number = number; self.title = title; self.url = url; self.reason = reason; self.tone = tone; self.updatedAt = updatedAt; self.newsAt = newsAt
    }
    public var ref: String { "\(repo) #\(number)" }
}

public extension JSONEncoder {
    static var triage: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e }
}
public extension JSONDecoder {
    static var triage: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

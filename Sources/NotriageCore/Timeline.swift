import Foundation

// Contract for the per-entry timeline. Types are fixed; fetchTimelines is implemented in GitHubTimeline.swift.

public enum TimelineKind: String, Codable, Sendable {
    case comment            // issue comment, review comment, or the text of a review; `body` is set
    case approved           // review: approved
    case changesRequested   // review: changes requested
    case reviewRequested    // `detail` = who was asked: a login, "you", or "@org/team"
    case pushed             // `detail` = e.g. "2 commits"
    case ciFailed
    case ciPassed
    case merged, closed, reopened, readyForReview
}

public struct TimelineEvent: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: TimelineKind
    public var actor: String          // login; "ghost" when unknown
    public var at: Date
    /// GitHub-flavoured Markdown source, cleaned by `cleanMarkdownBody`: HTML comments removed,
    /// `<details>` folded to a "▸ summary" line, long bodies cut at a block boundary (about 1200
    /// characters or 25 lines) with open code fences closed and a final "…" line.
    public var body: String?
    public var detail: String?
    public var url: String?           // web link to the event, when GitHub gives one
    public init(id: String, kind: TimelineKind, actor: String, at: Date, body: String? = nil, detail: String? = nil, url: String? = nil) {
        self.id = id; self.kind = kind; self.actor = actor; self.at = at; self.body = body; self.detail = detail; self.url = url
    }
}

/// The request for one item's timeline.
public struct TimelineRef: Hashable, Sendable {
    public var repo: String
    public var number: Int
    public var isPullRequest: Bool
    public init(repo: String, number: Int, isPullRequest: Bool) { self.repo = repo; self.number = number; self.isPullRequest = isPullRequest }
    public var key: String { itemKey(repo: repo, number: number) }
}

/// Events newer than `since` (all of them when nil), oldest first. Pure helper for the panel.
public func events(_ all: [TimelineEvent], since: Date?) -> [TimelineEvent] {
    guard let since else { return all }
    return all.filter { $0.at > since }
}

// MARK: - Own activity

/// The event was done by the viewer (login compared case-insensitively). Everything else counts as someone
/// else's: people, bots, the derived CI events ("CI", "ghost"). Automation posting under the viewer's own
/// account is the viewer's.
public func isOwn(_ event: TimelineEvent, viewer: String) -> Bool {
    !viewer.isEmpty && event.actor.caseInsensitiveCompare(viewer) == .orderedSame
}

/// Some event after `date` was done by someone other than the viewer.
public func hasOthersActivity(_ events: [TimelineEvent], after date: Date, viewer: String) -> Bool {
    events.contains { $0.at > date && !isOwn($0, viewer: viewer) }
}

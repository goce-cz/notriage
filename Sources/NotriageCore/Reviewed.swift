import Foundation

// The Reviewed tab: someone else's open pull request the viewer has reviewed, shown while the conversation went on after
// the viewer's own last word. Pure: no I/O, no clock.
//
// Two kinds of event count, by a person other than the viewer: a reply in a review thread the viewer started, and a
// top-level comment. Pushes, CI, other people's reviews, replies in other threads, review requests and state changes do
// not, and neither does anything by a bot account.

/// What was said since the viewer's own last review or comment on a pull request they reviewed.
struct ReviewedNews: Equatable {
    var replies: [TimelineEvent]     // in threads the viewer started
    var comments: [TimelineEvent]    // top-level
    /// The viewer's last word was a comment or a reply, not a review.
    var sinceComment: Bool
    /// A comment naming "@viewer" newer than every reply and comment above (it may be anywhere, e.g. in someone's review).
    var laterMention: Date?
    /// The latest moment that brings the entry back after Done.
    var latest: Date

    /// "lhorak replied in your thread", "2 replies in your threads, 1 new comment", "3 new comments since your review".
    var reason: String {
        var parts: [String] = []
        if replies.count == 1 {
            parts.append("\(replies[0].actor) replied in your thread")
        } else if !replies.isEmpty {
            let threads = Set(replies.map { $0.thread?.id ?? $0.id }).count
            parts.append("\(replies.count) replies in your \(threads == 1 ? "thread" : "threads")")
        }
        if !comments.isEmpty {
            let text = comments.count == 1 ? "1 new comment" : "\(comments.count) new comments"
            parts.append(replies.isEmpty ? "\(text) since your \(sinceComment ? "last comment" : "review")" : text)
        }
        if laterMention != nil { parts.append("you were mentioned") }
        return parts.joined(separator: ", ")
    }
}

/// Someone else's open, non-draft pull request the viewer has submitted a review on.
private func isReviewed(_ item: Item, viewer: String) -> Bool {
    item.isPullRequest && !item.isDraft && item.author.caseInsensitiveCompare(viewer) != .orderedSame
        && lastReview(item, viewer: viewer) != nil
}

private func lastReview(_ item: Item, viewer: String) -> Date? {
    item.reviews.filter { $0.author.caseInsensitiveCompare(viewer) == .orderedSame }.map(\.submittedAt).max()
}

/// What qualifies `item` for the Reviewed tab, nil when nothing does (or its timeline is not known).
func reviewedNews(_ item: Item, timeline: [TimelineEvent]?, viewer: String) -> ReviewedNews? {
    guard let timeline, isReviewed(item, viewer: viewer), let reviewed = lastReview(item, viewer: viewer) else { return nil }
    // The viewer's last word. A reply in a thread is stored by GitHub as a review of its own, so `reviewed` covers it too.
    let own = timeline.filter { isOwn($0, viewer: viewer) && [.comment, .approved, .changesRequested].contains($0.kind) }
    let last = own.map(\.visibleAt).reduce(reviewed, max)
    let ownLast = own.filter { $0.visibleAt == last }
    let sinceComment = !ownLast.isEmpty && ownLast.allSatisfy { $0.place == .conversation || $0.place == .threadReply }

    let later = timeline.filter { $0.kind == .comment && $0.visibleAt > last && !isOwn($0, viewer: viewer) && $0.isBot != true }
    let replies = later.filter { $0.place == .threadReply && $0.thread?.startedBy.caseInsensitiveCompare(viewer) == .orderedSame }
    let comments = later.filter { $0.place == .conversation }
    guard let latest = (replies + comments).map(\.visibleAt).max() else { return nil }
    let mention = mentioningComment(later, viewer: viewer)?.visibleAt
    let laterMention = mention.flatMap { $0 > latest ? $0 : nil }
    return ReviewedNews(replies: replies, comments: comments, sinceComment: sinceComment, laterMention: laterMention,
                        latest: laterMention ?? latest)
}

/// The keys whose timeline a sync needs: every entry the rules place in a tab, and the reviewed pull requests that may
/// belong in Reviewed, which only their timeline can tell. One that has not changed since the viewer's last review
/// cannot, so it is left out.
public func timelineKeys(for snapshot: Snapshot, settings: Settings.Rules = .init()) -> Set<String> {
    var keys = Set(triage(snapshot, settings: settings).values.flatMap { $0.map(\.key) })
    guard settings.showReviewed else { return keys }
    for item in snapshot.items where isReviewed(item, viewer: snapshot.viewer) {
        if let last = lastReview(item, viewer: snapshot.viewer), item.updatedAt > last { keys.insert(item.key) }
    }
    return keys
}

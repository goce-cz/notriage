import Foundation

// What is new since the last sync, for notification banners. Pure: no I/O, no clock.
//
// Only two kinds of event count: a review requested from the viewer by name (also a re-request) and a direct
// mention of the viewer. Everything else (team requests, CI, comments, assignments) never produces an event.

public struct NotableEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case reviewRequest(isReRequest: Bool)
        case directMention
    }
    public var kind: Kind
    public var key: String          // itemKey
    public var at: Date             // when it happened (request time, mentioning comment, or the notification's time)
    /// Who asked or mentioned; nil when not known.
    public var actor: String?
    public var title: String
    public var repo: String
    public var number: Int
    public var url: String
    /// The tab the entry is shown in.
    public var tab: Tab
    /// Mentions only: the first line or two of the mentioning comment as plain text, when it was found.
    public var excerpt: String?
    public init(kind: Kind, key: String, at: Date, actor: String?, title: String, repo: String, number: Int, url: String,
                tab: Tab, excerpt: String? = nil) {
        self.kind = kind; self.key = key; self.at = at; self.actor = actor; self.title = title; self.repo = repo
        self.number = number; self.url = url; self.tab = tab; self.excerpt = excerpt
    }
    public var ref: String { "\(repo) #\(number)" }
}

/// What the previous syncs already saw. Kept in memory only: the first sync after launch is silent by design.
public struct NotableBaseline: Equatable, Sendable {
    /// Per item key: the latest review request for the viewer seen so far; `Date.distantPast` when the item was seen
    /// without any such request event. Remembered while the entry is hidden (snoozed, done, gone from the search), so
    /// an entry that comes back without a newer request is not news.
    public var requests: [String: Date] = [:]
    /// Per item key: the latest mentioning comment seen so far; `Date.distantPast` when a direct mention was there but
    /// its comment could not be found (dropped again when the mention goes away, so a later mention counts).
    public var mentions: [String: Date] = [:]
    public init(requests: [String: Date] = [:], mentions: [String: Date] = [:]) { self.requests = requests; self.mentions = mentions }
}

/// The events of this sync and the baseline for the next one.
///
/// - `visible`: the tabs as shown after snooze and done. Hidden entries never produce an event, but what they carry
///   is still recorded, so they stay quiet when they reappear for no new reason. An entry woken by a newer request or
///   mention is visible again and does produce one.
/// - Review request: the entry is in the direct tab and either the item was never seen before or its latest request
///   for the viewer is newer than the one remembered. It is a re-request when the viewer had reviewed before that
///   request or an older request had already been seen.
/// - Direct mention: the entry is in any tab, a direct mention of it is in the snapshot, and either the mentioning
///   comment (latest timeline comment by someone else containing "@viewer") is newer than the one remembered, or no
///   mention of it was remembered at all.
/// - At most one event per entry (the request wins). `previous == nil`: no events, only the baseline.
/// - Order: newest first.
public func notableEvents(previous: NotableBaseline?, snapshot: Snapshot, visible: [Tab: [Entry]],
                          timelines: [String: [TimelineEvent]]) -> (events: [NotableEvent], baseline: NotableBaseline) {
    let viewer = snapshot.viewer.lowercased()
    var next = previous ?? NotableBaseline()
    var events: [NotableEvent] = []
    var eventKeys = Set<String>()

    var tabOf: [String: Tab] = [:]
    var entryOf: [String: Entry] = [:]
    for tab in Tab.allCases {
        for e in visible[tab] ?? [] where tabOf[e.key] == nil { tabOf[e.key] = tab; entryOf[e.key] = e }
    }
    let direct = Set((visible[.direct] ?? []).map(\.key))

    // Review requests.
    var seenItems = Set<String>()
    for item in snapshot.items where seenItems.insert(item.key).inserted {
        let key = item.key
        let latest = item.reviewRequests.filter { $0.user?.lowercased() == viewer }.map(\.at).max()
        let known = previous?.requests[key]
        let stamp = latest ?? .distantPast
        next.requests[key] = max(known ?? .distantPast, stamp)
        guard previous != nil, direct.contains(key) else { continue }
        let isNew: Bool
        if let known { isNew = stamp > known } else { isNew = true }
        guard isNew else { continue }
        let reviewedBefore = latest.map { at in item.reviews.contains { $0.author.lowercased() == viewer && $0.submittedAt < at } } ?? false
        let olderSeen = known.map { $0 != .distantPast } ?? false
        // Who asked: the timeline's request event, else the author (who usually does the asking).
        let actor = requester(timelines[key] ?? [], viewer: viewer, near: latest) ?? item.author
        events.append(NotableEvent(kind: .reviewRequest(isReRequest: reviewedBefore || olderSeen), key: key, at: latest ?? item.updatedAt,
                                   actor: actor, title: item.title, repo: item.repo, number: item.number, url: item.url,
                                   tab: .direct))
        eventKeys.insert(key)
    }

    // Direct mentions.
    var mentioned = Set<String>()
    for m in snapshot.mentions where m.isDirect {
        let key = itemKey(repo: m.repo, number: m.number)
        guard mentioned.insert(key).inserted else { continue }
        let comment = mentioningComment(timelines[key] ?? [], viewer: viewer)
        let known = previous?.mentions[key]
        let stamp = comment?.at ?? .distantPast
        next.mentions[key] = max(known ?? .distantPast, stamp)
        guard previous != nil, let tab = tabOf[key], !eventKeys.contains(key) else { continue }
        let isNew: Bool
        if let known { isNew = stamp > known } else { isNew = true }
        guard isNew else { continue }
        let e = entryOf[key]
        events.append(NotableEvent(kind: .directMention, key: key, at: comment?.at ?? m.updatedAt, actor: comment?.actor,
                                   title: e?.title ?? m.title, repo: m.repo, number: m.number, url: e?.url ?? m.url, tab: tab,
                                   excerpt: comment.flatMap { plainExcerpt($0.body) }))
        eventKeys.insert(key)
    }
    // A mention that went away (read) without a known comment time is forgotten, so the next one counts.
    for (key, at) in next.mentions where at == .distantPast && !mentioned.contains(key) { next.mentions[key] = nil }

    events.sort { $0.at != $1.at ? $0.at > $1.at : $0.key < $1.key }
    return (events, next)
}

/// Who asked for the viewer's review: the timeline's review-request event for "you" closest to (at or before) `near`,
/// else the latest one.
private func requester(_ timeline: [TimelineEvent], viewer: String, near: Date?) -> String? {
    let asks = timeline.filter { $0.kind == .reviewRequested && ($0.detail == "you" || $0.detail?.lowercased() == viewer) && $0.actor != "ghost" }
    if let near, let hit = asks.filter({ $0.at <= near.addingTimeInterval(60) }).max(by: { $0.at < $1.at }) { return hit.actor }
    return asks.max(by: { $0.at < $1.at })?.actor
}

/// The latest comment by someone else that mentions "@viewer" (case-insensitive, whole login).
public func mentioningComment(_ timeline: [TimelineEvent], viewer: String) -> TimelineEvent? {
    let v = viewer.lowercased()
    guard !v.isEmpty else { return nil }
    let pattern = "(^|[^A-Za-z0-9_/-])@" + NSRegularExpression.escapedPattern(for: v) + "(?![A-Za-z0-9_-]|/[A-Za-z0-9])"
    guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
    return timeline.filter { e in
        guard e.kind == .comment, e.actor.lowercased() != v, let body = e.body else { return false }
        return re.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) != nil
    }.max { $0.at < $1.at }
}

/// The first one or two lines of a Markdown body as plain text, cut at about `limit` characters on a word boundary.
/// Code blocks, quotes, images, HTML and Markdown punctuation are left out. Nil when nothing readable is left.
public func plainExcerpt(_ markdown: String?, limit: Int = 140) -> String? {
    guard let markdown else { return nil }
    var lines: [String] = []
    var inFence = false
    for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle(); continue }
        if inFence || trimmed.hasPrefix(">") || trimmed.hasPrefix("|") || trimmed.hasPrefix("▸") || trimmed == "…" { continue }
        let line = plainInline(trimmed)
        if line.isEmpty { continue }
        lines.append(line)
        if lines.count == 2 { break }
    }
    guard !lines.isEmpty else { return nil }
    let text = lines.joined(separator: " ")
    guard text.count > limit else { return text }
    let cut = String(text.prefix(limit))
    let atWord = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
    return atWord.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-–")) + "…"
}

private func plainInline(_ line: String) -> String {
    var s = line
    func re(_ pattern: String, _ template: String) {
        s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
    re("^#{1,6}\\s+", "")                       // headings
    re("^([-*+]|\\d+[.)])\\s+(\\[[ xX]\\]\\s+)?", "")  // list markers, task boxes
    re("^([-*_]\\s*){3,}$", "")                  // rules
    re("!\\[[^\\]]*\\]\\([^)]*\\)", "")          // images
    re("<img\\b[^>]*>", "")
    re("\\[([^\\]]*)\\]\\([^)]*\\)", "$1")       // links keep their text
    re("<[^>]+>", "")                            // other HTML tags
    re("`+([^`]*)`+", "$1")                      // code spans
    re("(\\*\\*|__|~~)(.+?)\\1", "$2")           // bold, strikethrough
    re("(?<![A-Za-z0-9])[*_]([^*_]+)[*_](?![A-Za-z0-9])", "$1")  // emphasis
    re("\\s+", " ")
    return s.trimmingCharacters(in: .whitespaces)
}

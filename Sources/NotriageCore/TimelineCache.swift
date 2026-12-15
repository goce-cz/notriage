import Foundation

// Keeps fetched timelines between syncs so an entry's timeline is read again only when the entry changed.
//
// An entry's timeline is fetched again when its signature changes. For a search result (Item) the signature
// is `updatedAt` (moved by comments, reviews, pushes, review requests, merges and closes) plus the check
// state, which drives the derived CI event and changes without moving `updatedAt`. For a mention that is not
// a search result it is the notification's `updatedAt`, which moves on new activity in the thread.

/// One timeline to have: the item and what it looked like in the snapshot.
public struct TimelineRequest: Hashable, Sendable {
    public var ref: TimelineRef
    public var signature: String
    public init(ref: TimelineRef, signature: String) { self.ref = ref; self.signature = signature }
}

/// What a timeline of the item depends on, as far as the snapshot shows it.
public func timelineSignature(_ item: Item) -> String {
    "item|\(item.updatedAt.timeIntervalSince1970)|\(item.checks?.rawValue ?? "-")"
}

/// For a mention that is not among the search results.
public func timelineSignature(_ mention: Mention) -> String {
    "mention|\(mention.updatedAt.timeIntervalSince1970)"
}

/// The timelines to have for a sync: every item and mention whose key is in `shown`, once each, items first.
public func timelineRequests(for snapshot: Snapshot, shown: Set<String>) -> [TimelineRequest] {
    var requests: [TimelineRequest] = []
    var seen = Set<String>()
    for item in snapshot.items where shown.contains(item.key) && seen.insert(item.key).inserted {
        requests.append(TimelineRequest(ref: TimelineRef(repo: item.repo, number: item.number, isPullRequest: item.isPullRequest),
                                        signature: timelineSignature(item)))
    }
    for m in snapshot.mentions {
        let key = itemKey(repo: m.repo, number: m.number)
        guard shown.contains(key), seen.insert(key).inserted else { continue }
        requests.append(TimelineRequest(ref: TimelineRef(repo: m.repo, number: m.number, isPullRequest: m.url.contains("/pull/")),
                                        signature: timelineSignature(m)))
    }
    return requests
}

/// Submitted reviews of each pull request in the snapshot, by item key, to size the timeline query (`fetchTimelines`).
public func timelineReviewCounts(_ snapshot: Snapshot) -> [String: Int] {
    Dictionary(snapshot.items.filter(\.isPullRequest).map { ($0.key, $0.reviews.count) }, uniquingKeysWith: { first, _ in first })
}

/// Timelines kept in memory between syncs, keyed by item key. Thread-safe.
public final class TimelineCache: @unchecked Sendable {
    private struct Entry { var signature: String; var events: [TimelineEvent] }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var viewer: String?

    public init() {}

    /// Keys currently cached.
    public var keys: Set<String> { lock.withLock { Set(entries.keys) } }

    /// The requests whose timeline is missing or was fetched for another signature (or another viewer).
    public func stale(_ requests: [TimelineRequest], viewer: String) -> [TimelineRequest] {
        lock.withLock {
            guard self.viewer == viewer else { return requests }
            return requests.filter { entries[$0.ref.key]?.signature != $0.signature }
        }
    }

    /// Timelines for all `requests`: cached ones as they are, the stale ones from `fetch`. Entries for items
    /// no longer requested are dropped. An item `fetch` returned nothing for keeps its previous timeline, if
    /// any, under its old signature, so it is fetched again next time.
    public func timelines(for requests: [TimelineRequest], viewer: String,
                          fetch: ([TimelineRef]) throws -> [String: [TimelineEvent]]) throws -> [String: [TimelineEvent]] {
        let toFetch = stale(requests, viewer: viewer)
        let fetched = toFetch.isEmpty ? [:] : try fetch(toFetch.map(\.ref))
        return lock.withLock {
            if self.viewer != viewer { entries = [:]; self.viewer = viewer }
            for request in toFetch {
                if let events = fetched[request.ref.key] {
                    entries[request.ref.key] = Entry(signature: request.signature, events: events)
                }
            }
            let wanted = Set(requests.map(\.ref.key))
            entries = entries.filter { wanted.contains($0.key) }
            return entries.mapValues(\.events)
        }
    }
}

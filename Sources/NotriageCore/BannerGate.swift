import Foundation

/// Decides when the banner for a sync's new events is posted, and with which text. Pure: the caller passes the time
/// and carries out the actions (post a banner, call `tick` again at a time).
///
/// - A sync with new events and AI banner text in effect waits for the model, at most `timeout` after the sync.
///   A matching answer with a banner posts that banner; an answer without one, a failure, or the deadline posts the
///   fixed wording (`Banner.make`). Without AI banner text the fixed wording is posted at once.
/// - "Matching": the answer was asked about exactly these events (`bannerSignature`), records that it was written for
///   them (`AIInsights.bannerFor`) and was generated no earlier than the sync. So a cached result is never re-posted.
/// - Never twice: the events are posted once, then forgotten. A late answer finds nothing pending and is ignored.
/// - A new sync with new events while one is pending posts the pending one's fixed wording first.
public struct BannerGate: Sendable {
    public struct Pending: Equatable, Sendable {
        public var events: [NotableEvent]
        public var signature: [String]
        /// When the sync was applied; an answer generated before it is not for these events.
        public var since: Date
        public var deadline: Date
    }

    public enum Action: Equatable, Sendable {
        /// Post one banner for these events: the model's text, or the fixed wording when nil.
        case post([NotableEvent], AIBanner?)
        /// Call `tick` at this time.
        case wake(at: Date)
    }

    public var timeout: TimeInterval
    public private(set) var pending: Pending?

    public init(timeout: TimeInterval = 20) { self.timeout = timeout }

    /// A sync was applied with these new events (newest first).
    public mutating func synced(_ events: [NotableEvent], waitForAI: Bool, now: Date) -> [Action] {
        guard !events.isEmpty else { return [] }
        var out: [Action] = []
        if let p = pending { out.append(.post(p.events, nil)); pending = nil }
        if waitForAI {
            let p = Pending(events: events, signature: bannerSignature(events), since: now, deadline: now.addingTimeInterval(timeout))
            pending = p
            out.append(.wake(at: p.deadline))
        } else {
            out.append(.post(events, nil))
        }
        return out
    }

    /// A generation ended: `result` nil for a failure; `asked` is the signature of the events it was asked about.
    public mutating func answered(_ result: AIInsights?, asked: [String]) -> Action? {
        guard let p = pending, asked == p.signature else { return nil }
        pending = nil
        if let r = result, r.bannerFor == p.signature, r.generatedAt >= p.since, let banner = r.banner {
            return .post(p.events, banner)
        }
        return .post(p.events, nil)
    }

    /// The time passed: past the deadline, the fixed wording.
    public mutating func tick(now: Date) -> Action? {
        guard let p = pending, now >= p.deadline else { return nil }
        pending = nil
        return .post(p.events, nil)
    }

    /// AI banner text was turned off while waiting: the fixed wording now.
    public mutating func flush() -> Action? {
        guard let p = pending else { return nil }
        pending = nil
        return .post(p.events, nil)
    }

    /// Banners were turned off: nothing is posted.
    public mutating func drop() { pending = nil }
}

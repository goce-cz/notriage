import Foundation

// GitHub's GraphQL rate limit: what each query cost, what is left, and when to stop syncing.
//
// Every GraphQL document asks for `rateLimit { cost remaining resetAt }`; `runGraphQL` hands the
// answer to `GitHubCostMeter.shared`. A sync is skipped while the last known allowance is below
// `rateLimitReserve` and the window has not reset yet (`rateLimitBackoff`).

/// The `rateLimit` object of one GraphQL response.
public struct GitHubRateLimit: Codable, Equatable, Sendable {
    /// Points the query that returned this cost.
    public var cost: Int
    /// Points left in the current window (shared with every other use of the same account).
    public var remaining: Int
    /// When the window resets to the full allowance.
    public var resetAt: Date
    public init(cost: Int, remaining: Int, resetAt: Date) { self.cost = cost; self.remaining = remaining; self.resetAt = resetAt }
}

/// Collects the rate-limit answers of all GraphQL requests in this process. Thread-safe.
public final class GitHubCostMeter: @unchecked Sendable {
    public static let shared = GitHubCostMeter()

    private let lock = NSLock()
    private var _last: GitHubRateLimit?
    private var _total = 0
    private var _requests = 0

    public init() {}

    /// The most recent view of the allowance: the lowest `remaining` seen in the latest window.
    public var last: GitHubRateLimit? { lock.withLock { _last } }
    /// Points spent by every request recorded so far.
    public var totalCost: Int { lock.withLock { _total } }
    /// GraphQL requests recorded so far.
    public var requestCount: Int { lock.withLock { _requests } }

    public func record(_ limit: GitHubRateLimit) {
        lock.withLock {
            _total += limit.cost
            _requests += 1
            _last = newerRateLimit(_last, limit)
        }
    }

    /// Notes that GitHub refused a request for the rate limit (nothing left until `resetAt`).
    public func recordExhausted(resetAt: Date?) {
        lock.withLock {
            let reset = resetAt ?? _last?.resetAt ?? Date().addingTimeInterval(15 * 60)
            _last = GitHubRateLimit(cost: 0, remaining: 0, resetAt: reset)
        }
    }

    /// Points and requests spent while `body` ran (concurrent use elsewhere in the process is counted too).
    public func measure<T>(_ body: () throws -> T) rethrows -> (value: T, cost: Int, requests: Int) {
        let (cost0, requests0) = lock.withLock { (_total, _requests) }
        let value = try body()
        let (cost1, requests1) = lock.withLock { (_total, _requests) }
        return (value, cost1 - cost0, requests1 - requests0)
    }
}

/// Of two answers, the one that describes the allowance now: a later window wins, and within one window
/// the lower `remaining` (requests run concurrently, so they can come back out of order).
func newerRateLimit(_ old: GitHubRateLimit?, _ new: GitHubRateLimit) -> GitHubRateLimit {
    guard let old else { return new }
    // resetAt can wobble by a second between responses of the same window.
    if new.resetAt.timeIntervalSince(old.resetAt) > 60 { return new }
    if old.resetAt.timeIntervalSince(new.resetAt) > 60 { return old }
    return new.remaining <= old.remaining ? new : old
}

/// Below this many points left, syncs wait for the window to reset.
public let rateLimitReserve = 500

/// When the next sync may run, or nil to sync now: the last known allowance is below `reserve` and its
/// window has not reset yet.
public func rateLimitBackoff(_ last: GitHubRateLimit?, now: Date, reserve: Int = rateLimitReserve) -> Date? {
    guard let last, last.remaining < reserve, last.resetAt > now else { return nil }
    return last.resetAt
}

/// "14:05" in the given time zone.
func clockString(_ date: Date, timeZone: TimeZone = .current) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = timeZone
    f.dateFormat = "HH:mm"
    return f.string(from: date)
}

/// The text shown when a sync is skipped or refused for the rate limit.
func rateLimitMessage(resetAt: Date?, exhausted: Bool, timeZone: TimeZone = .current) -> String {
    let head = exhausted ? "GitHub rate limit used up" : "GitHub rate limit nearly used up"
    guard let resetAt else { return "\(head); next sync after the limit resets (within the hour)" }
    return "\(head); next sync after \(clockString(resetAt, timeZone: timeZone))"
}

/// GitHub refused (or would refuse) a request for its rate limit; the message is meant for the user.
func isRateLimitText(_ text: String) -> Bool {
    let lower = text.lowercased()
    // Primary limit: "API rate limit exceeded for user ID …" / "API rate limit already exceeded …".
    // Secondary limits ("You have exceeded a secondary rate limit") clear within minutes and are left as they are.
    return lower.contains("api rate limit") && lower.contains("exceeded")
}

/// Throws `GitHubError.rateLimited` when the last known allowance says to wait. Called before each sync.
public func checkRateLimitAllowance(now: Date = Date(), meter: GitHubCostMeter = .shared) throws {
    if let until = rateLimitBackoff(meter.last, now: now) {
        throw GitHubError.rateLimited(resetAt: until, exhausted: meter.last?.remaining == 0)
    }
}

/// The GraphQL reset time from the REST `rate_limit` endpoint, which does not count against the limit.
func fetchGraphQLResetTime() -> Date? {
    struct Resources: Decodable {
        struct Limit: Decodable { var remaining: Int; var reset: TimeInterval }
        struct All: Decodable { var graphql: Limit? }
        var resources: All
    }
    guard let r = try? ghJSON(Resources.self, ["api", "rate_limit"]), let g = r.resources.graphql else { return nil }
    return Date(timeIntervalSince1970: g.reset)
}

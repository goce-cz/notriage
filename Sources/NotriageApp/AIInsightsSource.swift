import Foundation
import NotriageCore

/// Where the panel's AI insights come from. The panel never waits on it: `insights(for:)` runs off the main thread.
protocol InsightsSource: Sendable {
    /// Blocking; called off the main thread.
    func insights(for input: AIInput) throws -> AIInsights
    /// Insights already known for this input (no model call), to show at once. Cheap; may be called on the main thread.
    func cached(for input: AIInput) -> AIInsights?
}

extension InsightsSource {
    func cached(for input: AIInput) -> AIInsights? { nil }
}

/// The engine in NotriageCore (`generateInsights`), which runs the configured CLI and caches by input.
struct LiveInsightsSource: InsightsSource {
    func insights(for input: AIInput) throws -> AIInsights { try generateInsights(input) }
    func cached(for input: AIInput) -> AIInsights? { cachedInsights(for: input) }
}

/// Canned insights for the demo data, as in the design mock (see DemoData.insights).
struct DemoInsightsSource: InsightsSource {
    func insights(for input: AIInput) throws -> AIInsights { DemoData.insights }
    func cached(for input: AIInput) -> AIInsights? { DemoData.insights }
}

/// Another source without its cache: every request goes the asynchronous way (renders, self check).
struct UncachedInsightsSource: InsightsSource {
    var base: InsightsSource
    func insights(for input: AIInput) throws -> AIInsights { try base.insights(for: input) }
}

/// Fails every time; for the self check and the `--ai-error` render.
struct FailingInsightsSource: InsightsSource {
    var message = "claude exited with status 1"
    struct Failure: Error, CustomStringConvertible { var description: String }
    func insights(for input: AIInput) throws -> AIInsights { throw Failure(description: message) }
}

/// "Return to tab" on a set-aside entry overrules the model for that entry until it is next marked done.
/// Kept in memory by the panel and saved here, so a restart keeps them.
protocol OverruleStore: AnyObject {
    func load() -> Set<String>
    func save(_ keys: Set<String>)
}

/// UserDefaults (the app's own, or the suite named by `--defaults-suite` / NOTRIAGE_DEFAULTS_SUITE).
final class DefaultsOverruleStore: OverruleStore {
    static let key = "overruledSetAside"
    private let defaults: UserDefaults
    init(defaults: UserDefaults) { self.defaults = defaults }
    func load() -> Set<String> { Set(defaults.stringArray(forKey: Self.key) ?? []) }
    func save(_ keys: Set<String>) {
        if keys.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(keys.sorted(), forKey: Self.key) }
    }

    /// `--defaults-suite <name>` or NOTRIAGE_DEFAULTS_SUITE, else the app's standard defaults.
    static func forLaunch(arguments: [String], environment: [String: String]) -> DefaultsOverruleStore {
        var suite: String?
        if let i = arguments.firstIndex(of: "--defaults-suite"), i + 1 < arguments.count { suite = arguments[i + 1] }
        else if let s = environment["NOTRIAGE_DEFAULTS_SUITE"], !s.isEmpty { suite = s }
        return DefaultsOverruleStore(defaults: suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard)
    }
}

/// Demo mode, renders and the self check: nothing leaves memory.
final class InMemoryOverruleStore: OverruleStore {
    private(set) var keys: Set<String>
    init(_ keys: Set<String> = []) { self.keys = keys }
    func load() -> Set<String> { keys }
    func save(_ keys: Set<String>) { self.keys = keys }
}

/// What one generation was asked for. A result is applied only while this still matches the panel's data.
struct InsightsRequest: Equatable, Sendable {
    /// Counts successful loads; a new load always asks again (the engine's cache makes that cheap when nothing changed).
    var loadID: Int
    /// Every visible entry key (after snooze and done, before setting aside), sorted.
    var keys: [String]
    var ai: Settings.AI
}

/// A "Start here" line as shown: only its entries that are still visible.
struct ShownStartHere: Equatable {
    var line: StartHereLine
    /// `line.keys` that are visible in a tab, in the line's order. Never empty; the first is the jump target.
    var keys: [String]
    var target: String { keys[0] }
    /// The imperative first sentence ("Re-review #1482.") and the rest, drawn bold / quiet as in the mock.
    var parts: (lead: String, rest: String) { Self.split(line.text) }

    static func split(_ text: String) -> (lead: String, rest: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let r = t.range(of: ". "), r.lowerBound > t.startIndex else { return (t, "") }
        let lead = String(t[..<r.lowerBound]) + "."
        let rest = String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? (t, "") : (lead, rest)
    }

    static func == (a: ShownStartHere, b: ShownStartHere) -> Bool { a.line == b.line && a.keys == b.keys }
}

/// An entry the model set aside, with its reason.
struct SetAsideEntry: Equatable {
    var entry: Entry
    var reason: String
    var key: String { entry.key }
}

/// "claude: rate limited (429)…" from an error, one line, short enough for the quiet line.
func shortReason(_ error: Error, limit: Int = 160) -> String {
    let full = String(describing: error)
    let first = full.split(whereSeparator: \.isNewline).first.map(String.init) ?? full
    let trimmed = first.trimmingCharacters(in: .whitespaces)
    return trimmed.count > limit ? String(trimmed.prefix(limit - 1)) + "…" : trimmed
}

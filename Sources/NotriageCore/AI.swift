import Foundation

// Contract for the AI features. Types are fixed; generateInsights is implemented in AIEngine.swift.
// The panel never waits on a model: insights are generated after a sync, off the main thread, and cached.

/// One "Start here" line: a single action, verb first, e.g. "Re-review #1482. mkral addressed both of your points."
public struct StartHereLine: Codable, Equatable, Sendable {
    public var text: String
    /// Entry keys (itemKey) this line covers. The first is where the panel jumps. A stack of pull requests
    /// is one line with all of its entries here, bottom of the stack first.
    public var keys: [String]
    public init(text: String, keys: [String]) { self.text = text; self.keys = keys }
}

public struct AIInsights: Codable, Equatable, Sendable {
    /// At most three, most actionable first. Empty when nothing is worth saying.
    public var startHere: [StartHereLine]
    /// One sentence per entry key, only for entries whose thread is long enough to need it.
    public var entrySummaries: [String: String]
    /// Entry key -> short reason, for entries the model judges need nothing from the user.
    public var setAside: [String: String]
    public var generatedAt: Date
    public init(startHere: [StartHereLine] = [], entrySummaries: [String: String] = [:], setAside: [String: String] = [:], generatedAt: Date = Date()) {
        self.startHere = startHere; self.entrySummaries = entrySummaries; self.setAside = setAside; self.generatedAt = generatedAt
    }
    public static let empty = AIInsights(generatedAt: .distantPast)
}

/// Everything the engine may look at. `tabs` are the entries currently visible (after snooze/done);
/// snoozed and done entries must never be mentioned.
public struct AIInput: Sendable {
    public var snapshot: Snapshot
    public var tabs: [Tab: [Entry]]
    public var timelines: [String: [TimelineEvent]]
    public var states: [String: ItemState]
    public var settings: Settings.AI
    public init(snapshot: Snapshot, tabs: [Tab: [Entry]], timelines: [String: [TimelineEvent]], states: [String: ItemState], settings: Settings.AI) {
        self.snapshot = snapshot; self.tabs = tabs; self.timelines = timelines; self.states = states; self.settings = settings
    }
}

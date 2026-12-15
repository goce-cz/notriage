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
    /// The notification text for the new events of the sync this was generated for (cleaned and clamped in code);
    /// nil when there were none, the feature is off, or the model wrote nothing usable.
    public var banner: AIBanner?
    /// The new events (`bannerSignature`) this result was asked to write a banner for: [] for none, nil when the
    /// banner feature was off. A banner is only ever used for exactly this set (see `BannerGate`).
    public var bannerFor: [String]?
    public init(startHere: [StartHereLine] = [], entrySummaries: [String: String] = [:], setAside: [String: String] = [:], generatedAt: Date = Date(),
                banner: AIBanner? = nil, bannerFor: [String]? = nil) {
        self.startHere = startHere; self.entrySummaries = entrySummaries; self.setAside = setAside; self.generatedAt = generatedAt
        self.banner = banner; self.bannerFor = bannerFor
    }
    public static let empty = AIInsights(generatedAt: .distantPast)
}

/// The text of one macOS notification about a sync's new events, written by the model. Plain text, one line each.
public struct AIBanner: Codable, Equatable, Sendable {
    public var title: String
    public var body: String
    public init(title: String, body: String) { self.title = title; self.body = body }
}

/// Everything the engine may look at. `tabs` are the entries currently visible (after snooze/done);
/// snoozed and done entries must never be mentioned.
public struct AIInput: Sendable {
    public var snapshot: Snapshot
    public var tabs: [Tab: [Entry]]
    public var timelines: [String: [TimelineEvent]]
    public var states: [String: ItemState]
    public var settings: Settings.AI
    /// The banner feature: nil = off (no banner task in the prompt); otherwise the new notable events of this sync
    /// ([] when there are none), which the model writes one notification about.
    public var bannerEvents: [NotableEvent]?
    public init(snapshot: Snapshot, tabs: [Tab: [Entry]], timelines: [String: [TimelineEvent]], states: [String: ItemState], settings: Settings.AI,
                bannerEvents: [NotableEvent]? = nil) {
        self.snapshot = snapshot; self.tabs = tabs; self.timelines = timelines; self.states = states; self.settings = settings
        self.bannerEvents = bannerEvents
    }
}

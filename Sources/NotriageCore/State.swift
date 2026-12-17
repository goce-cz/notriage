import Foundation

// Contract for local triage state (snooze, done, last seen). Types here are fixed;
// the functions and SQLiteStore at the bottom are implemented in StateLogic.swift / SQLiteStore.swift.

/// Key of an item or mention across the app: "owner/name#123" (repo lowercased).
public func itemKey(repo: String, number: Int) -> String { "\(repo.lowercased())#\(number)" }
public extension Entry { var key: String { itemKey(repo: repo, number: number) } }
public extension Item { var key: String { itemKey(repo: repo, number: number) } }

/// What the user did with one entry. A row with all fields nil is equivalent to no row.
public struct ItemState: Codable, Equatable, Sendable {
    public var key: String
    public var snoozedUntil: Date?
    public var snoozedAt: Date?
    /// CI state of the item at the moment it was snoozed, to detect "turned red since".
    public var checksWhenSnoozed: CheckState?
    public var doneAt: Date?
    /// When the user last had this entry in front of them; the timeline shows what is newer.
    public var lastSeenAt: Date?
    /// The entry was handed to a coding-agent thread ("Address"); cleared when it is marked done.
    public var sentToAgent: AgentProvider?
    public var sentToAgentAt: Date?
    public init(key: String, snoozedUntil: Date? = nil, snoozedAt: Date? = nil, checksWhenSnoozed: CheckState? = nil, doneAt: Date? = nil, lastSeenAt: Date? = nil,
                sentToAgent: AgentProvider? = nil, sentToAgentAt: Date? = nil) {
        self.key = key; self.snoozedUntil = snoozedUntil; self.snoozedAt = snoozedAt; self.checksWhenSnoozed = checksWhenSnoozed; self.doneAt = doneAt; self.lastSeenAt = lastSeenAt
        self.sentToAgent = sentToAgent; self.sentToAgentAt = sentToAgentAt
    }

    /// Marked done now: the done time set and the "sent to agent" mark cleared.
    public mutating func markDone(at date: Date) {
        doneAt = date
        sentToAgent = nil
        sentToAgentAt = nil
    }
}

/// Persistence of ItemState. Undo is done by the caller: read the old state, later put it back.
public protocol StateStore: AnyObject {
    func get(_ key: String) throws -> ItemState?
    func put(_ state: ItemState) throws      // insert or replace
    func all() throws -> [String: ItemState]
}

public final class InMemoryStore: StateStore {
    private var rows: [String: ItemState] = [:]
    public init() {}
    public func get(_ key: String) throws -> ItemState? { rows[key] }
    public func put(_ state: ItemState) throws { rows[state.key] = state }
    public func all() throws -> [String: ItemState] { rows }
}

/// A configurable snooze preset: a number of working days from today plus a time of day.
public struct SnoozePreset: Codable, Equatable, Sendable {
    public var dayOffset: Int   // 0 = today; counts working days (Mon to Fri) only
    public var hour: Int
    public var minute: Int
    public init(dayOffset: Int, hour: Int, minute: Int = 0) { self.dayOffset = dayOffset; self.hour = hour; self.minute = minute }
    public static let defaults: [SnoozePreset] = [
        .init(dayOffset: 0, hour: 16), .init(dayOffset: 1, hour: 9), .init(dayOffset: 2, hour: 9), .init(dayOffset: 3, hour: 9), .init(dayOffset: 4, hour: 9),
    ]
}

/// A preset resolved against the current time, ready to show: label "Today 16:00", "Tomorrow 9:00", "Thu 9:00".
public struct SnoozeOption: Equatable, Sendable {
    public var label: String
    public var until: Date
    public init(label: String, until: Date) { self.label = label; self.until = until }
}

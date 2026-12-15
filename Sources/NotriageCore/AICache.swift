import Foundation

/// The last few AI results on disk, by prompt hash, most recent first. Thread-safe.
///
/// File: ~/Library/Application Support/Notriage/ai-cache.json (overridable). A missing or unreadable
/// file is an empty cache; a write failure is ignored (the cache is only an optimisation).
public final class AICache: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var key: String
        public var insights: AIInsights
        public var storedAt: Date
        /// Provider and model that produced it (informational).
        public var provider: String
        public var model: String?
    }
    private struct File: Codable { var version: Int; var entries: [Entry] }

    public let url: URL?
    public let capacity: Int
    private let lock = NSLock()
    private var entries: [Entry]? = nil  // loaded lazily

    /// `url` nil keeps the cache in memory only.
    public init(url: URL? = AICache.defaultPath(), capacity: Int = 8) {
        self.url = url; self.capacity = max(capacity, 1)
    }

    public static func defaultPath() -> URL {
        SettingsStore.defaultPath().deletingLastPathComponent().appendingPathComponent("ai-cache.json")
    }

    public func get(_ key: String) -> AIInsights? {
        lock.lock(); defer { lock.unlock() }
        return loaded().first { $0.key == key }?.insights
    }

    /// The most recently stored result, whatever its key (for continuity between generations).
    public func latest() -> Entry? {
        lock.lock(); defer { lock.unlock() }
        return loaded().first
    }

    public func put(_ key: String, _ insights: AIInsights, provider: Settings.AIProvider, model: String?, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var list = loaded().filter { $0.key != key }
        list.insert(Entry(key: key, insights: insights, storedAt: now, provider: provider.rawValue, model: model), at: 0)
        if list.count > capacity { list.removeLast(list.count - capacity) }
        entries = list
        guard let url else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]
            try e.encode(File(version: 1, entries: list)).write(to: url, options: .atomic)
        } catch {
            warn("could not write the AI cache: \(error)")
        }
    }

    private func loaded() -> [Entry] {
        if let entries { return entries }
        var list: [Entry] = []
        if let url, let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder.triage.decode(File.self, from: data), file.version == 1 {
            list = Array(file.entries.prefix(capacity))
        }
        entries = list
        return list
    }
}

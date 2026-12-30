import Foundation

/// User settings. Every field defaults to the app's built-in behaviour, so `Settings()` changes nothing.
///
/// Decoding is forgiving about shape: a missing key (or group) takes its default and unknown keys are ignored,
/// so files written by older or newer versions keep working. A value of the wrong type, an unknown enum value
/// or malformed JSON makes the whole file invalid; `SettingsStore.load()` then returns defaults plus the error.
public struct Settings: Codable, Equatable, Sendable {
    public var rules = Rules()
    public var wake = Wake()
    public var done = Done()
    public var snooze = Snooze()
    public var sync = Sync()
    public var notifications = Notifications()
    public var ai = AI()
    public var timeline = Timeline()
    public var shortcuts = Shortcuts()
    public var agents = Agents()
    public var mcp = MCP()

    public init(rules: Rules = .init(), wake: Wake = .init(), done: Done = .init(), snooze: Snooze = .init(),
                sync: Sync = .init(), notifications: Notifications = .init(), ai: AI = .init(), timeline: Timeline = .init(),
                shortcuts: Shortcuts = .init(), agents: Agents = .init(), mcp: MCP = .init()) {
        self.rules = rules; self.wake = wake; self.done = done; self.snooze = snooze
        self.sync = sync; self.notifications = notifications; self.ai = ai; self.timeline = timeline
        self.shortcuts = shortcuts; self.agents = agents; self.mcp = mcp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings.Defaults.value
        rules = try c.value(.rules, d.rules)
        wake = try c.value(.wake, d.wake)
        done = try c.value(.done, d.done)
        snooze = try c.value(.snooze, d.snooze)
        sync = try c.value(.sync, d.sync)
        notifications = try c.value(.notifications, d.notifications)
        ai = try c.value(.ai, d.ai)
        timeline = try c.value(.timeline, d.timeline)
        shortcuts = try c.value(.shortcuts, d.shortcuts)
        agents = try c.value(.agents, d.agents)
        mcp = try c.value(.mcp, d.mcp)
    }

    private enum Defaults { static let value = Settings() }

    /// The model writes banner text: AI on, "Write banner text" on and banners on.
    public var aiWritesBanners: Bool { ai.isEnabled && ai.bannerText && notifications.bannersEnabled }

    // MARK: Rules (which items land in which tab)

    public struct Rules: Codable, Equatable, Sendable {
        /// Someone else's draft never appears in Asked of you / Team / Assigned.
        public var hideOthersDrafts = true
        /// A team review request disappears once a teammate has reviewed (after the latest request).
        /// When false, every request to one of the viewer's teams shows regardless of reviews.
        public var teamHideWhenPickedUp = true
        /// A teammate's plain comment review counts as picking the request up. When false, only
        /// approved / changes-requested reviews do. Ignored when `teamHideWhenPickedUp` is false.
        public var teamCommentCountsAsPickedUp = true
        /// The Reviewed tab: pull requests you reviewed where someone replied in your thread or commented since. When
        /// false the tab is gone and its search is not made.
        public var showReviewed = true
        // Your PRs: reasons in priority order. A disabled reason is skipped and the next one is considered.
        public var mineShowChangesRequested = true
        public var mineShowFailingCI = true
        public var mineShowOpenThreads = true
        public var mineShowReadyToMerge = true
        /// "Ready to merge" only when auto-merge is off (with auto-merge on, GitHub merges it for you).
        public var mineReadyOnlyWithoutAutoMerge = true
        /// Your own drafts can appear in Your PRs.
        public var mineIncludeDrafts = true
        public var assignedIncludeIssues = true
        public var assignedIncludePullRequests = true
        /// Mentions of one of your teams appear in Mentions.
        public var showTeamMentions = true
        /// Direct mentions on a draft pull request appear in Mentions (team mentions on drafts never do).
        public var showDirectMentionsInDrafts = true

        /// The tabs that exist with these rules, in display order.
        public var tabs: [Tab] { Tab.allCases.filter { $0 != .reviewed || showReviewed } }

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Rules()
            hideOthersDrafts = try c.value(.hideOthersDrafts, d.hideOthersDrafts)
            teamHideWhenPickedUp = try c.value(.teamHideWhenPickedUp, d.teamHideWhenPickedUp)
            teamCommentCountsAsPickedUp = try c.value(.teamCommentCountsAsPickedUp, d.teamCommentCountsAsPickedUp)
            showReviewed = try c.value(.showReviewed, d.showReviewed)
            mineShowChangesRequested = try c.value(.mineShowChangesRequested, d.mineShowChangesRequested)
            mineShowFailingCI = try c.value(.mineShowFailingCI, d.mineShowFailingCI)
            mineShowOpenThreads = try c.value(.mineShowOpenThreads, d.mineShowOpenThreads)
            mineShowReadyToMerge = try c.value(.mineShowReadyToMerge, d.mineShowReadyToMerge)
            mineReadyOnlyWithoutAutoMerge = try c.value(.mineReadyOnlyWithoutAutoMerge, d.mineReadyOnlyWithoutAutoMerge)
            mineIncludeDrafts = try c.value(.mineIncludeDrafts, d.mineIncludeDrafts)
            assignedIncludeIssues = try c.value(.assignedIncludeIssues, d.assignedIncludeIssues)
            assignedIncludePullRequests = try c.value(.assignedIncludePullRequests, d.assignedIncludePullRequests)
            showTeamMentions = try c.value(.showTeamMentions, d.showTeamMentions)
            showDirectMentionsInDrafts = try c.value(.showDirectMentionsInDrafts, d.showDirectMentionsInDrafts)
        }
    }

    // MARK: Wake (what brings a snoozed entry back early)

    public struct Wake: Codable, Equatable, Sendable {
        /// Your review is (re-)requested after you snoozed.
        public var onReviewRequest = true
        /// You are mentioned by name after you snoozed.
        public var onDirectMention = true
        /// CI on your own pull request turns red after you snoozed.
        public var onOwnCIFailure = true

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Wake()
            onReviewRequest = try c.value(.onReviewRequest, d.onReviewRequest)
            onDirectMention = try c.value(.onDirectMention, d.onDirectMention)
            onOwnCIFailure = try c.value(.onOwnCIFailure, d.onOwnCIFailure)
        }
    }

    // MARK: Done

    public struct Done: Codable, Equatable, Sendable {
        /// A done entry comes back when someone other than you acts on the item after it was marked done
        /// (see `applyState`). When false it stays hidden until the user undoes it.
        public var reappearOnNewActivity = true

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            reappearOnNewActivity = try c.value(.reappearOnNewActivity, Done().reappearOnNewActivity)
        }
    }

    // MARK: Snooze

    public struct Snooze: Codable, Equatable, Sendable {
        public var presets: [SnoozePreset] = SnoozePreset.defaults
        /// Preset day offsets skip Saturday and Sunday. When false they count calendar days.
        public var workingDaysOnly = true

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Snooze()
            presets = try c.value(.presets, d.presets)
            workingDaysOnly = try c.value(.workingDaysOnly, d.workingDaysOnly)
        }
    }

    // MARK: Sync

    public struct Sync: Codable, Equatable, Sendable {
        public static let allowedSeconds: ClosedRange<Int> = 30...3600
        /// As stored; use `clampedIntervalSeconds` when scheduling.
        public var intervalSeconds = 300

        public init() {}

        /// `intervalSeconds` limited to `allowedSeconds` (30 s to 1 h).
        public var clampedIntervalSeconds: Int { Sync.clamp(intervalSeconds) }
        public static func clamp(_ seconds: Int) -> Int { min(max(seconds, allowedSeconds.lowerBound), allowedSeconds.upperBound) }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            intervalSeconds = try c.value(.intervalSeconds, Sync().intervalSeconds)
        }
    }

    // MARK: Notifications

    public struct Notifications: Codable, Equatable, Sendable {
        public var bannersEnabled = false

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            bannersEnabled = try c.value(.bannersEnabled, Notifications().bannersEnabled)
        }
    }

    // MARK: Timeline (how an entry's events are shown)

    /// How the viewer's own events (comments, pushes, reviews, requests) appear in an entry's timeline.
    public enum OwnActivity: String, Codable, CaseIterable, Sendable {
        /// Each run of own events of one kind is one quiet line: "You commented · 3".
        case collapsed
        /// Like anyone else's, worded "You commented".
        case full
        /// Not shown and not counted.
        case hidden
    }

    /// Which way an entry's events run, top to bottom. Stored as "newestFirst" / "oldestFirst".
    public enum EventOrder: String, Codable, CaseIterable, Sendable {
        /// The latest event on top; the "New since" divider below the new events, "N earlier events" last.
        case newestFirst
        /// The latest event at the bottom, as in a GitHub thread; "N earlier events" first.
        case oldestFirst
    }

    public struct Timeline: Codable, Equatable, Sendable {
        public var ownActivity: OwnActivity = .collapsed
        public var eventOrder: EventOrder = .newestFirst

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ownActivity = try c.value(.ownActivity, Timeline().ownActivity)
            eventOrder = try c.value(.eventOrder, Timeline().eventOrder)
        }
    }

    // MARK: Shortcuts

    public struct Shortcuts: Codable, Equatable, Sendable {
        /// The global shortcut that opens and closes the panel; nil = none. Stored as
        /// `{"key": 45, "modifiers": ["control", "option"]}`, or the string `"none"`. Missing or null: the default
        /// (Control+Option+N). Any other value (another string, a key outside 0...127, an unknown modifier) makes the
        /// file invalid, like any other wrong value.
        public var togglePanel: KeyShortcut? = .defaultTogglePanel

        public static let noneValue = "none"

        public init() {}

        private enum CodingKeys: String, CodingKey { case togglePanel }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if (try? c.decodeNil(forKey: .togglePanel)) ?? true {
                togglePanel = Shortcuts().togglePanel   // missing or null
            } else if let text = try? c.decode(String.self, forKey: .togglePanel) {
                guard text == Shortcuts.noneValue else {
                    throw DecodingError.dataCorruptedError(forKey: .togglePanel, in: c,
                                                           debugDescription: "should be {\"key\": …, \"modifiers\": […]} or \"none\"")
                }
                togglePanel = nil
            } else {
                togglePanel = try c.decode(KeyShortcut.self, forKey: .togglePanel)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if let togglePanel { try c.encode(togglePanel, forKey: .togglePanel) } else { try c.encode(Shortcuts.noneValue, forKey: .togglePanel) }
        }
    }

    // MARK: AI (the three features apply only when provider != .off)

    public enum AIProvider: String, Codable, CaseIterable, Sendable {
        case off, claudeCLI, codexCLI
    }

    public struct AI: Codable, Equatable, Sendable {
        public var provider: AIProvider = .off
        /// nil = the tool's default model.
        public var model: String? = nil
        public var startHereSummary = true
        public var entrySummaries = true
        public var setAsideUnimportant = true
        /// Banners for new events carry a summary written by the model (same call) instead of the fixed wording.
        /// Only in effect while banners are on too (`Settings.aiWritesBanners`).
        public var bannerText = true
        /// The panel's "Turn on AI summaries…" line (shown while the provider is off) was dismissed for good.
        public var setupPromptDismissed = false

        public init() {}

        public var isEnabled: Bool { provider != .off }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = AI()
            provider = try c.value(.provider, d.provider)
            model = try c.decodeIfPresent(String.self, forKey: .model)
            startHereSummary = try c.value(.startHereSummary, d.startHereSummary)
            entrySummaries = try c.value(.entrySummaries, d.entrySummaries)
            setAsideUnimportant = try c.value(.setAsideUnimportant, d.setAsideUnimportant)
            bannerText = try c.value(.bannerText, d.bannerText)
            setupPromptDismissed = try c.value(.setupPromptDismissed, d.setupPromptDismissed)
        }
    }
}

extension Settings {
    // MARK: Agents ("Address": hand an entry to a Claude Code or Codex thread)

    /// One repository and the local folder its new agent threads start in.
    public struct RepoFolder: Codable, Equatable, Sendable {
        /// "owner/name", compared case-insensitively.
        public var repo: String
        /// Absolute path.
        public var path: String
        public init(repo: String, path: String) { self.repo = repo; self.path = path }
    }

    public struct Agents: Codable, Equatable, Sendable {
        public static let defaultPrompt = "Triage the following notification(s) and suggest actions"

        /// The Address and Copy steps exist on the slide axis (the first steps left, before Done at the far end).
        public var addressEnabled = true
        public var claudeEnabled = true
        public var codexEnabled = true
        /// Sent first, before the entries.
        public var prompt = Agents.defaultPrompt
        /// The picker's search also looks into the conversation text (off: titles and folders only).
        public var fullTextSearch = false
        /// Where new threads for a repository start.
        public var folders: [RepoFolder] = []
        /// The app that runs the launch script, as a bundle id; nil = whatever opens .command files.
        public var terminalApp: String? = nil
        /// Where an existing thread resumes: where it was created (a Claude desktop-app thread in the Claude app), or
        /// always in the terminal. New threads always start in the terminal.
        public var resumeIn = ResumePlace.whereCreated

        public enum ResumePlace: String, Codable, CaseIterable, Sendable {
            case whereCreated = "where-created"
            case terminal
        }

        public init() {}

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Agents()
            addressEnabled = try c.value(.addressEnabled, d.addressEnabled)
            claudeEnabled = try c.value(.claudeEnabled, d.claudeEnabled)
            codexEnabled = try c.value(.codexEnabled, d.codexEnabled)
            prompt = try c.value(.prompt, d.prompt)
            fullTextSearch = try c.value(.fullTextSearch, d.fullTextSearch)
            folders = try c.value(.folders, d.folders)
            terminalApp = try c.decodeIfPresent(String.self, forKey: .terminalApp)
            // An unknown value (from a newer version) falls back to the default rather than failing the whole file.
            resumeIn = (try? c.decodeIfPresent(String.self, forKey: .resumeIn)).flatMap { $0.flatMap(ResumePlace.init(rawValue:)) } ?? d.resumeIn
        }

        /// Existing threads resume where they were created.
        public var resumesWhereCreated: Bool { resumeIn == .whereCreated }

        /// The providers switched on, in a fixed order (Claude, then Codex).
        public var enabledProviders: [AgentProvider] {
            AgentProvider.allCases.filter { $0 == .claude ? claudeEnabled : codexEnabled }
        }

        /// The folder mapped to `repo` (case-insensitive), nil when none or empty.
        public func folder(for repo: String) -> String? {
            let r = repo.lowercased()
            return folders.first { $0.repo.lowercased() == r && !$0.path.isEmpty }?.path
        }

        /// Maps `repo` to `path`, replacing an existing mapping of the same repository.
        public mutating func setFolder(_ path: String, for repo: String) {
            if let i = folders.firstIndex(where: { $0.repo.lowercased() == repo.lowercased() }) {
                folders[i].path = path
            } else {
                folders.append(RepoFolder(repo: repo, path: path))
            }
        }
    }
}

extension Settings {
    // MARK: MCP server (coding agents list the inbox and mark entries done or snoozed)

    public struct MCP: Codable, Equatable, Sendable {
        /// Ports the settings accept (no privileged ports).
        public static let allowedPorts: ClosedRange<Int> = 1024...65535
        public static let defaultPort = Int(MCPHTTPServer.defaultPort)

        /// The app serves the inbox on 127.0.0.1 while it runs.
        public var enabled = true
        /// As stored; use `effectivePort` when listening.
        public var port = MCP.defaultPort

        public init() {}
        public init(enabled: Bool, port: Int) { self.enabled = enabled; self.port = port }

        /// `port` when it is in `allowedPorts`, else the default (a hand-edited file with a bad value still works).
        public var effectivePort: Int { MCP.isValid(port) ? port : MCP.defaultPort }
        public static func isValid(_ port: Int) -> Bool { allowedPorts.contains(port) }

        /// "http://127.0.0.1:47613/mcp".
        public var endpoint: String { "http://127.0.0.1:\(effectivePort)/mcp" }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = MCP()
            enabled = try c.value(.enabled, d.enabled)
            port = try c.value(.port, d.port)
        }
    }
}

private extension KeyedDecodingContainer {
    /// The value under `key`, or `fallback` when the key is missing or null. A present value of the wrong type throws.
    func value<T: Decodable>(_ key: Key, _ fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }
}

// MARK: - Persistence

/// Reads and writes settings as pretty-printed JSON, so the file can be read and edited by hand.
public final class SettingsStore: Sendable {
    public let url: URL

    public init(url: URL = SettingsStore.defaultPath()) { self.url = url }

    /// ~/Library/Application Support/Notriage/settings.json
    public static func defaultPath() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Notriage", isDirectory: true).appendingPathComponent("settings.json")
    }

    /// Never throws. A missing file gives defaults and no error. An unreadable or invalid file gives defaults
    /// and the error, for the caller to show; the caller should not save over that file without the user's say.
    public func load() -> (settings: Settings, error: Error?) {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            return (Settings(), nil)
        } catch {
            return (Settings(), error)
        }
        do {
            return (try SettingsStore.decode(data), nil)
        } catch {
            return (Settings(), error)
        }
    }

    /// Writes atomically, creating the directory if needed.
    public func save(_ settings: Settings) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SettingsStore.encode(settings).write(to: url, options: .atomic)
    }

    public static func encode(_ settings: Settings) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try e.encode(settings)
        data.append(0x0A)  // trailing newline, friendlier for editors
        return data
    }

    public static func decode(_ data: Data) throws -> Settings {
        try JSONDecoder().decode(Settings.self, from: data)
    }
}

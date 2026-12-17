import AppKit
import Observation
import NotriageCore

/// The app's settings as edited in the settings window: the current value, where it is saved, and the
/// "file could not be read" state.
///
/// - Every change goes to `onChange` right away (the panel recomputes from the data it has) and is saved
///   right away, or after `debounce` for text fields (`flush()` writes a pending save now).
/// - In-memory (demo mode, renders): no store; nothing is ever read or written.
/// - When the file exists but cannot be read, the app runs with defaults and `loadError` is shown. Nothing is
///   written while it is shown, even if settings are changed; "Replace with defaults" resets to defaults and
///   lifts that, and the file is written at the next change. So a hand-edited file is never overwritten silently.
@MainActor @Observable
final class SettingsController {
    private(set) var settings: Settings
    /// "settings.json could not be read: …" message, while the notice is shown.
    private(set) var loadError: String?
    /// The last save failed (shown quietly in the window).
    private(set) var saveError: String?

    @ObservationIgnored let store: SettingsStore?
    /// Model names the AI pane's model box offers (Codex's come from the CLI).
    @ObservationIgnored var models = ModelLists()
    /// The panel's global shortcut as registered (the General pane shows its warning and suspends it while recording).
    /// Registers nothing until the app sets up the real one (`AppDelegate.setUpHotKey`).
    var hotKey = HotKeyController(registrar: InertHotKeyRegistrar())
    /// For `--render-settings --recording` only: the shortcut field draws as if recording (nothing is suspended).
    @ObservationIgnored var previewRecording = false
    /// For `--render-settings --hotkey-rejected` only: the line shown for a refused key press while recording.
    @ObservationIgnored var previewRejection: String?
    /// Agents pane: whether a provider's CLI is on this Mac ("not installed" otherwise). Fixed in renders.
    @ObservationIgnored var agentInstalled: (AgentProvider) -> Bool = { locateAICLI($0.aiProvider).path != nil }
    /// Agents pane: the terminal apps that can run the launch script (installed and declared to open .command files).
    @ObservationIgnored lazy var terminalApps: [(id: String, name: String)] = TerminalApps.available()
    /// Agents pane: "Choose…" on a repository's folder (an open panel in the app).
    @ObservationIgnored var chooseFolder: (_ repo: String) -> String? = { AgentFolderPanel.choose(repo: $0) }
    /// Agents pane, MCP server: whether it listens (set by the app's `MCPServerController`; fixed in renders).
    var mcpStatus: MCPServerStatus = .off
    /// Agents pane, MCP server: the last change an agent made through it (reads the panel model, so the line updates).
    @ObservationIgnored var mcpLastChange: () -> PanelModel.AgentChange? = { nil }
    /// Agents pane: "Copy" next to a registration command (the general pasteboard in the app; a recording one in checks).
    @ObservationIgnored var pasteboard: AgentPasteboard = SystemPasteboard()
    /// Called after every change with (old, new).
    @ObservationIgnored var onChange: (Settings, Settings) -> Void = { _, _ in }
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private(set) var hasPendingSave = false

    /// Reads `store` once. A missing file gives defaults without an error.
    init(store: SettingsStore) {
        self.store = store
        let (loaded, error) = store.load()
        settings = loaded
        loadError = error.map(Self.describe)
    }

    /// Demo mode and renders: never reads or writes a file.
    init(inMemory settings: Settings = Settings()) {
        store = nil
        self.settings = settings
    }

    /// Demo mode gets in-memory settings (AI on, with canned insights); otherwise the file at `url` (see `settingsURL`).
    static func forLaunch(demo: Bool, url: URL) -> SettingsController {
        demo ? SettingsController(inMemory: DemoData.aiSettings) : SettingsController(store: SettingsStore(url: url))
    }

    /// `--settings <path>` or the `NOTRIAGE_SETTINGS` environment variable, else ~/Library/Application Support/Notriage/settings.json.
    static func settingsURL(arguments: [String], environment: [String: String]) -> URL {
        if let i = arguments.firstIndex(of: "--settings"), i + 1 < arguments.count {
            return URL(fileURLWithPath: (arguments[i + 1] as NSString).expandingTildeInPath)
        }
        if let path = environment["NOTRIAGE_SETTINGS"], !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return SettingsStore.defaultPath()
    }

    var fileURL: URL? { store?.url }
    var isInMemory: Bool { store == nil }
    /// Saving is held back until the user chooses "Replace with defaults".
    var isSavingBlocked: Bool { loadError != nil }

    // MARK: - Changes

    /// Applies `mutate`; when it changed anything, tells `onChange` and saves (after `debounce`, if given).
    func update(debounce: Duration = .zero, _ mutate: (inout Settings) -> Void) {
        var next = settings
        mutate(&next)
        guard next != settings else { return }
        let old = settings
        settings = next
        onChange(old, next)
        scheduleSave(debounce: debounce)
    }

    /// "Replace with defaults" in the notice: defaults from now on; the file is written at the next change.
    func replaceWithDefaults() {
        loadError = nil
        let old = settings
        settings = Settings()
        if old != settings { onChange(old, settings) }
    }

    /// Writes a pending (debounced) save now. Called when the window closes and when the app quits.
    func flush() {
        guard hasPendingSave else { return }
        pendingSave?.cancel()
        pendingSave = nil
        save()
    }

    private func scheduleSave(debounce: Duration) {
        guard store != nil, !isSavingBlocked else { return }
        pendingSave?.cancel()
        pendingSave = nil
        if debounce <= .zero {
            save()
            return
        }
        hasPendingSave = true
        pendingSave = Task { @MainActor [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.pendingSave = nil
            self?.save()
        }
    }

    private func save() {
        hasPendingSave = false
        guard let store, !isSavingBlocked else { return }
        do {
            try store.save(settings)
            saveError = nil
        } catch {
            saveError = "Could not save settings: \(error.localizedDescription)"
            NSLog("Notriage: %@", saveError ?? "")
        }
    }

    /// For `--render-settings --load-error` only: show the notice without a file.
    func simulateLoadError(_ message: String) { loadError = message }

    // MARK: - Finder

    /// Selects the file in Finder; when it does not exist yet, opens the nearest folder that does.
    func revealInFinder() {
        guard let url = fileURL else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        var dir = url.deletingLastPathComponent()
        while !fm.fileExists(atPath: dir.path), dir.path != "/" { dir = dir.deletingLastPathComponent() }
        NSWorkspace.shared.open(dir)
    }

    // MARK: - Error text

    /// A readable reason: where in the file and what was wrong.
    static func describe(_ error: Error) -> String {
        func path(_ keys: [CodingKey]) -> String {
            var s = keys.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
            if s.hasPrefix(".") { s.removeFirst() }
            return s
        }
        guard let e = error as? DecodingError else {
            let ns = error as NSError
            if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
               let detail = underlying.userInfo[NSDebugDescriptionErrorKey] as? String { return detail }
            return error.localizedDescription
        }
        switch e {
        case .typeMismatch(let type, let c):
            return "\(path(c.codingPath)) should be \(typeName(type))"
        case .valueNotFound(let type, let c):
            return "\(path(c.codingPath)) is missing a \(typeName(type))"
        case .keyNotFound(let key, let c):
            return "\(path(c.codingPath + [key])) is missing"
        case .dataCorrupted(let c):
            if let underlying = c.underlyingError as NSError?,
               let detail = underlying.userInfo[NSDebugDescriptionErrorKey] as? String { return "not valid JSON (\(detail))" }
            let at = path(c.codingPath)
            return at.isEmpty ? c.debugDescription : "\(at): \(c.debugDescription)"
        @unknown default:
            return String(describing: e)
        }
    }

    private static func typeName(_ type: Any.Type) -> String {
        switch type {
        case is Bool.Type: return "true or false"
        case is Int.Type: return "a whole number"
        case is String.Type: return "a string"
        default: return "\(type)"
        }
    }
}

/// Model lists the CLIs can give (only Codex can: `codex debug models`), loaded off the main thread when the AI pane
/// shows a provider that has one, and kept for the session. A failed load (command missing, error, 5 s timeout,
/// unreadable output) leaves the list nil, so the box offers "Default" and free text; it is tried again next time.
@MainActor @Observable
final class ModelLists {
    private(set) var codex: [AIModelChoice]?
    private(set) var isLoading = false
    @ObservationIgnored var loader: @Sendable (Settings.AIProvider) -> [AIModelChoice]? = { listModels(for: $0) }

    init() {}
    /// Fixed lists (renders, self check): never runs anything.
    init(codex: [AIModelChoice]?) {
        self.codex = codex
        loader = { _ in nil }
    }

    func listed(for provider: Settings.AIProvider) -> [AIModelChoice]? { provider == .codexCLI ? codex : nil }

    /// Starts a load for `provider` when it can list models and none is held yet.
    func load(_ provider: Settings.AIProvider) {
        guard provider == .codexCLI, codex == nil, !isLoading else { return }
        isLoading = true
        let loader = loader
        Task.detached(priority: .utility) { [weak self] in
            let result = loader(provider)
            await self?.finish(result)
        }
    }

    private func finish(_ result: [AIModelChoice]?) {
        isLoading = false
        if let result { codex = result }
    }
}

/// When a control is enabled, as pure rules (the view and the self check use these).
enum SettingsUI {
    /// "Count comments as picking up" only matters while picked-up team requests are hidden.
    static func commentCountsEnabled(_ r: Settings.Rules) -> Bool { r.teamHideWhenPickedUp }
    /// "Only when auto-merge is off" only matters while "ready to merge" is shown.
    static func readyOnlyWithoutAutoMergeEnabled(_ r: Settings.Rules) -> Bool { r.mineShowReadyToMerge }
    /// The model box's first entry: no `--model` flag (stored as no value).
    static let defaultModelLabel = "Default"
    /// The model box's drop-down: "Default" (empty value), then for Claude the aliases from its help
    /// (`suggestedModels`), for Codex what `codex debug models` listed (`listed`, nil while unknown). Free text still works.
    static func modelChoices(for provider: Settings.AIProvider, listed: [AIModelChoice]? = nil) -> [AIModelChoice] {
        var out = [AIModelChoice(value: "", name: defaultModelLabel)]
        switch provider {
        case .off: break
        case .claudeCLI: out += suggestedModels(for: provider).map { AIModelChoice(value: $0, name: $0) }
        case .codexCLI: out += listed ?? []
        }
        return out
    }
    /// The value for what was typed or picked: a choice's shown name gives its value ("GPT-6-Luna" -> "gpt-6-luna",
    /// "Default" -> empty); anything else is kept as typed, trimmed.
    static func modelValue(_ text: String, choices: [AIModelChoice]) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = choices.first(where: { $0.name.caseInsensitiveCompare(t) == .orderedSame }) { return c.value }
        if t.caseInsensitiveCompare(defaultModelLabel) == .orderedSame { return "" }
        return t
    }
    /// What the model box's text is stored as: nil for empty (the tool's default, no --model flag).
    static func storedModel(_ text: String, choices: [AIModelChoice] = []) -> String? {
        let v = modelValue(text, choices: choices)
        return v.isEmpty ? nil : v
    }
    /// The Agents pane's options matter only while Address is on.
    static func agentOptionsEnabled(_ a: Settings.Agents) -> Bool { a.addressEnabled }
    /// The "Resume threads in" choices.
    static func resumePlaceName(_ p: Settings.Agents.ResumePlace) -> String {
        switch p {
        case .whereCreated: return "Where they were created"
        case .terminal: return "Always the terminal"
        }
    }
    /// One line under a provider's switch: what it does, or that its CLI is missing.
    static func agentProviderDetail(_ p: AgentProvider, installed: Bool) -> String {
        guard installed else { return "Not installed: the \(p == .claude ? "claude" : "codex") command was not found." }
        return p == .claude ? "New and existing Claude Code threads." : "New and existing Codex threads."
    }
    /// The terminal picker's choices: "System default" (nil), then the apps available, plus a stored app that is gone
    /// (shown so the choice is not silently changed; the launch falls back to the system default).
    static func terminalChoices(stored: String?, available: [(id: String, name: String)]) -> [(id: String?, name: String)] {
        var out: [(id: String?, name: String)] = [(nil, "System default")] + available.map { ($0.id, $0.name) }
        if let stored, !available.contains(where: { $0.id == stored }) {
            let name = TerminalApps.candidates.first { $0.id == stored }?.name ?? stored
            out.append((stored, "\(name) (not available)"))
        }
        return out
    }
    /// The three AI features need a provider.
    static func aiFeaturesEnabled(_ ai: Settings.AI) -> Bool { ai.isEnabled }
    /// "Write banner text" matters only while AI and banners are both on.
    static func aiBannerTextEnabled(_ s: Settings) -> Bool { s.ai.isEnabled && s.notifications.bannersEnabled }
    /// "Show my own activity", in menu order.
    static let ownActivityChoices: [(value: Settings.OwnActivity, label: String)] = [
        (.collapsed, "As one line"), (.full, "In full"), (.hidden, "Hidden"),
    ]
    /// "Event order", in menu order.
    static let eventOrderChoices: [(value: Settings.EventOrder, label: String)] = [
        (.newestFirst, "Newest first"), (.oldestFirst, "Oldest first"),
    ]
    /// The snooze list may not become empty.
    static func canRemovePreset(count: Int) -> Bool { count > 1 }
    static let maxDayOffset = 30

    /// Refresh picker: the fixed choices, plus the stored value when it is none of them.
    static let refreshChoices = [30, 60, 120, 300, 600, 1800, 3600]
    static func refreshOptions(current: Int) -> [(seconds: Int, label: String)] {
        var out = refreshChoices.map { ($0, refreshLabel($0)) }
        if !refreshChoices.contains(current) { out.append((current, "Custom (\(current) s)")) }
        return out
    }
    static func refreshLabel(_ s: Int) -> String {
        if s < 60 { return "\(s) s" }
        if s < 3600 { return "\(s / 60) min" }
        return "\(s / 3600) h"
    }

    /// The preset added by "Add Option": a day after the last one, at 9:00.
    static func newPreset(after presets: [SnoozePreset]) -> SnoozePreset {
        SnoozePreset(dayOffset: min((presets.last?.dayOffset ?? 0) + 1, maxDayOffset), hour: 9, minute: 0)
    }

    /// What each preset offers right now, in list order: its label, "passed for today", or a note that an
    /// earlier preset already gives the same time (the panel then shows it once).
    static func presetPreviews(_ snooze: Settings.Snooze, now: Date, calendar: Calendar = .current) -> [String] {
        var seen = Set<Date>()
        return snooze.presets.map { p in
            guard let o = snoozeOptions([p], now: now, calendar: calendar, workingDaysOnly: snooze.workingDaysOnly).first else {
                return p.dayOffset == 0 ? "passed for today" : "passed"
            }
            if !seen.insert(o.until).inserted { return "same as above" }
            return o.label
        }
    }

    /// "Today", "+1 day", "+3 working days".
    static func dayOffsetLabel(_ n: Int, workingDays: Bool) -> String {
        if n == 0 { return "Today" }
        let unit = workingDays ? "working day" : "day"
        return "+\(n) \(unit)\(n == 1 ? "" : "s")"
    }
}

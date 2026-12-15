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

/// When a control is enabled, as pure rules (the view and the self check use these).
enum SettingsUI {
    /// "Count comments as picking up" only matters while picked-up team requests are hidden.
    static func commentCountsEnabled(_ r: Settings.Rules) -> Bool { r.teamHideWhenPickedUp }
    /// "Only when auto-merge is off" only matters while "ready to merge" is shown.
    static func readyOnlyWithoutAutoMergeEnabled(_ r: Settings.Rules) -> Bool { r.mineShowReadyToMerge }
    /// The three AI features need a provider.
    static func aiFeaturesEnabled(_ ai: Settings.AI) -> Bool { ai.isEnabled }
    /// "Show my own activity", in menu order.
    static let ownActivityChoices: [(value: Settings.OwnActivity, label: String)] = [
        (.collapsed, "As one line"), (.full, "In full"), (.hidden, "Hidden"),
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

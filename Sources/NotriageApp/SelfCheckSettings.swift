import Foundation
import NotriageCore

/// `--selfcheck`, settings part: rules and presets through the model, the window's control rules, saving and
/// loading with temp files, the invalid-file path and demo mode. Never touches the real settings file.
extension SelfCheck {
    static func settingsChecks() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("notriage-selfcheck-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        func contents(_ url: URL) -> Data? { try? Data(contentsOf: url) }

        settingsInModel()
        settingsControls()

        // Saving: a missing file gives defaults and writes nothing; a change writes; a fresh load reads it back.
        let url = file("settings.json")
        let c = SettingsController(store: SettingsStore(url: url))
        check(c.loadError == nil && c.settings == Settings() && !exists(url), "missing file: defaults, nothing written")
        var changes = 0
        c.onChange = { _, _ in changes += 1 }
        c.update { $0.rules.mineShowFailingCI = false }
        check(changes == 1 && exists(url) && SettingsStore(url: url).load().settings.rules.mineShowFailingCI == false, "a change saves at once")
        c.update { $0.rules.mineShowFailingCI = false }
        check(changes == 1, "setting the same value is no change")
        c.update(debounce: .seconds(60)) { $0.ai.model = "sonnet" }
        check(changes == 2 && SettingsStore(url: url).load().settings.ai.model == nil && c.hasPendingSave, "a text field change waits (debounced)")
        c.flush()
        check(SettingsStore(url: url).load().settings.ai.model == "sonnet" && !c.hasPendingSave, "flush writes the pending save")
        c.update { $0.snooze.presets = [.init(dayOffset: 2, hour: 8, minute: 45)]; $0.sync.intervalSeconds = 600 }
        let back = SettingsStore(url: url).load()
        check(back.error == nil && back.settings == c.settings, "a fresh load reads back what was saved")

        // "Dismiss" on the AI setup line: saved, read back; an older file without the key loads as not dismissed.
        c.update { $0.ai.setupPromptDismissed = true }
        check(SettingsStore(url: url).load().settings.ai.setupPromptDismissed, "the setup line's dismissal is saved")
        let old = file("old.json")
        try? Data("{ \"ai\": { \"provider\": \"off\" }, \"sync\": { \"intervalSeconds\": 120 } }\n".utf8).write(to: old)
        let oldLoaded = SettingsStore(url: old).load()
        check(oldLoaded.error == nil && !oldLoaded.settings.ai.setupPromptDismissed && oldLoaded.settings.sync.intervalSeconds == 120,
              "an older file: not dismissed, its 2 min interval kept")
        check(Settings().sync.intervalSeconds == 300 && SettingsUI.refreshLabel(Settings().sync.intervalSeconds) == "5 min", "default refresh: 5 min")

        // The model box: Default first; Claude's aliases from its help; Codex's list from the CLI; names map to values.
        check(SettingsUI.modelChoices(for: .claudeCLI).map(\.name) == ["Default", "fable", "opus", "sonnet"], "Claude model choices")
        let listed = [AIModelChoice(value: "gpt-6-luna", name: "GPT-6-Luna")]
        check(SettingsUI.modelChoices(for: .codexCLI).map(\.name) == ["Default"]
              && SettingsUI.modelChoices(for: .codexCLI, listed: listed).map(\.value) == ["", "gpt-6-luna"], "Codex model choices")
        let codexChoices = SettingsUI.modelChoices(for: .codexCLI, listed: listed)
        check(SettingsUI.storedModel("GPT-6-Luna", choices: codexChoices) == "gpt-6-luna" && SettingsUI.storedModel("Default") == nil
              && SettingsUI.storedModel("  ") == nil && SettingsUI.storedModel(" my-model ") == "my-model", "model box values")
        let lists = ModelLists(codex: listed)
        lists.load(.codexCLI)
        check(lists.listed(for: .codexCLI) == listed && lists.listed(for: .claudeCLI) == nil && !lists.isLoading, "a held Codex list is not loaded again")

        // An invalid file: defaults and the notice; nothing written until "Replace with defaults" and a change after it.
        let badURL = file("bad.json")
        let bad = Data("{ \"rules\": { \"hideOthersDrafts\": \"yes\" } }\n".utf8)
        try? bad.write(to: badURL)
        let b = SettingsController(store: SettingsStore(url: badURL))
        check(b.settings == Settings() && b.isSavingBlocked && (b.loadError ?? "").contains("hideOthersDrafts"), "invalid file: defaults and a readable error")
        b.update { $0.rules.showTeamMentions = false }
        b.update(debounce: .milliseconds(1)) { $0.ai.model = "x" }
        b.flush()
        check(b.settings.rules.showTeamMentions == false && contents(badURL) == bad, "changes apply in memory but the invalid file is not written")
        b.replaceWithDefaults()
        check(b.loadError == nil && !b.isSavingBlocked && b.settings == Settings() && contents(badURL) == bad, "replace: defaults, still not written")
        b.update { $0.sync.intervalSeconds = 600 }
        let replaced = SettingsStore(url: badURL).load()
        check(replaced.error == nil && replaced.settings.sync.intervalSeconds == 600, "the first change after replacing writes a valid file")
        let syntax = file("syntax.json")
        try? Data("{ \"rules\": ".utf8).write(to: syntax)
        check((SettingsController(store: SettingsStore(url: syntax)).loadError ?? "").contains("not valid JSON"), "malformed JSON is reported as such")

        // Demo mode: in memory, never reads or writes the file.
        let demoURL = file("demo.json")
        try? bad.write(to: demoURL)
        let d = SettingsController.forLaunch(demo: true, url: demoURL)
        check(d.isInMemory && d.fileURL == nil && d.loadError == nil && d.settings == DemoData.aiSettings, "demo: in memory, the file is not read")
        d.update { $0.rules.assignedIncludeIssues = false }
        d.update(debounce: .milliseconds(1)) { $0.ai.model = "y" }
        d.flush()
        check(contents(demoURL) == bad && d.settings.rules.assignedIncludeIssues == false, "demo: changes apply, the file is untouched")
        let absent = file("absent.json")
        let d2 = SettingsController.forLaunch(demo: true, url: absent)
        d2.update { $0.done.reappearOnNewActivity = false }
        check(!exists(absent), "demo: no file is created")
        let live = SettingsController.forLaunch(demo: false, url: absent)
        live.update { $0.done.reappearOnNewActivity = false }
        check(exists(absent), "not demo: the file is created on the first change")

        // The app wiring in demo mode: a change reaches the panel at once, and nothing is written.
        let appURL = file("app.json")
        let app = AppDelegate(demo: true, settingsURL: appURL)
        app.model.apply(DemoData.panelData)
        check(app.model.entries(.assigned).contains { $0.key == "acme/api#861" }, "app: assigned issue shown by default")
        app.settings.update { $0.rules.assignedIncludeIssues = false }
        check(!app.model.entries(.assigned).contains { $0.key == "acme/api#861" } && app.model.settings == app.settings.settings && !exists(appURL),
              "app: a settings change recomputes the panel; demo writes nothing")

        // Where the file is.
        let both = SettingsController.settingsURL(arguments: ["app", "--settings", "/tmp/a.json"], environment: ["NOTRIAGE_SETTINGS": "/tmp/b.json"])
        let env = SettingsController.settingsURL(arguments: ["app"], environment: ["NOTRIAGE_SETTINGS": "/tmp/b.json"])
        let none = SettingsController.settingsURL(arguments: ["app"], environment: [:])
        check(both.path == "/tmp/a.json" && env.path == "/tmp/b.json" && none == SettingsStore.defaultPath(), "settings path: flag, then environment, then default")
    }

    /// Rules, done and snooze settings change what the demo panel shows, from the data in memory.
    private static func settingsInModel() {
        let m = DemoData.makeModel()
        m.apply(DemoData.panelData)
        func keys(_ tab: TriageTab) -> [String] { m.entries(tab).map(\.key) }
        func reason(_ key: String) -> String? { TriageTab.allCases.flatMap { m.entries($0) }.first { $0.key == key }?.reason }
        var s = Settings()

        check(keys(.mine).contains("acme/web#1475") && reason("acme/web#1475") == "CI is failing", "default: failing CI in Your PRs")
        s.rules.mineShowFailingCI = false
        m.updateSettings(s)
        check(!keys(.mine).contains("acme/web#1475"), "Show failing CI off: the failing PR leaves Your PRs")
        s.rules.mineShowChangesRequested = false
        m.updateSettings(s)
        check(reason("acme/api#897") == "2 open threads", "Show changes requested off: the next reason (open threads) shows")
        s.rules.mineShowReadyToMerge = false
        m.updateSettings(s)
        check(!keys(.mine).contains("acme/api#889"), "Show ready to merge off: the approved PR leaves")

        s = Settings()
        m.updateSettings(s)
        check(keys(.mine).count == 3 && reason("acme/api#897")?.contains("requested changes") == true, "back to defaults restores Your PRs")
        s.rules.assignedIncludeIssues = false
        m.updateSettings(s)
        check(keys(.assigned) == ["acme/web#1501", "acme/api#870"], "Assigned issues off: only the assigned PRs stay")
        s.rules.assignedIncludeIssues = true
        let appeared = m.updateSettings(s)
        check(appeared == ["acme/api#861"] && m.keysWithoutTimeline(appeared).isEmpty, "turning it back on reports the entry that appeared")
        s.rules.showTeamMentions = false
        m.updateSettings(s)
        check(keys(.mention) == ["acme/web#1431", "acme/docs#212", "acme/docs#205"], "Team mentions off: only the direct mentions stay")

        s = Settings()
        m.updateSettings(s)
        check(keys(.direct).contains("acme/web#1482"), "a done entry with new activity is back by default")
        s.done.reappearOnNewActivity = false
        m.updateSettings(s)
        check(!keys(.direct).contains("acme/web#1482"), "Bring back on new activity off: it stays hidden")

        // Snooze presets: the options offered change, and a card mid-snooze goes back to rest.
        s = Settings()
        m.updateSettings(s)
        m.panelDidOpen()
        check(m.optionLabels == snoozeOptions(Settings.Snooze(), now: DemoData.now).map(\.label), "default presets offered")
        m.handle(.right)
        check(m.ui.slide == 1, "snoozing")
        s.snooze.presets = [.init(dayOffset: 0, hour: 17, minute: 30)]
        m.updateSettings(s)
        check(m.optionLabels == ["Today 17:30"] && m.ui.slide == 0, "one preset: one option, the card back at rest")
        s.snooze.presets = [.init(dayOffset: 0, hour: 9), .init(dayOffset: 1, hour: 9), .init(dayOffset: 1, hour: 9)]
        m.updateSettings(s)
        check(m.optionLabels.count == 1 && m.optionLabels == snoozeOptions(s.snooze, now: DemoData.now).map(\.label),
              "a passed and a duplicate preset are left out")
        s.snooze.workingDaysOnly = false
        s.snooze.presets = [.init(dayOffset: 1, hour: 10)]
        m.updateSettings(s)
        check(m.optionLabels == ["Tomorrow 10:00"], "calendar days: +1 is tomorrow")
    }

    /// The window's control rules: dependent toggles, the snooze list, the refresh picker, previews.
    private static func settingsControls() {
        var r = Settings.Rules()
        check(SettingsUI.commentCountsEnabled(r) && SettingsUI.readyOnlyWithoutAutoMergeEnabled(r), "dependent toggles enabled by default")
        r.teamHideWhenPickedUp = false
        r.mineShowReadyToMerge = false
        check(!SettingsUI.commentCountsEnabled(r) && !SettingsUI.readyOnlyWithoutAutoMergeEnabled(r), "dependent toggles disabled with their parent off")
        var ai = Settings.AI()
        check(!SettingsUI.aiFeaturesEnabled(ai), "AI features disabled with provider Off")
        ai.provider = .codexCLI
        check(SettingsUI.aiFeaturesEnabled(ai), "AI features enabled with a provider")
        check(!SettingsUI.canRemovePreset(count: 1) && SettingsUI.canRemovePreset(count: 2), "the last snooze option cannot be removed")
        check(SettingsUI.newPreset(after: SnoozePreset.defaults) == SnoozePreset(dayOffset: 5, hour: 9)
              && SettingsUI.newPreset(after: [.init(dayOffset: 30, hour: 9)]).dayOffset == 30, "added option: a day after the last, at most 30")
        check(SettingsUI.refreshOptions(current: 120).count == 7 && SettingsUI.refreshOptions(current: 120).map(\.label).contains("2 min"),
              "refresh picker: the seven choices")
        check(SettingsUI.refreshOptions(current: 45).last.map { $0.seconds == 45 && $0.label == "Custom (45 s)" } == true, "refresh picker: a stored custom value")
        var snooze = Settings.Snooze()
        snooze.presets = [.init(dayOffset: 0, hour: 9), .init(dayOffset: 0, hour: 16, minute: 30), .init(dayOffset: 0, hour: 16, minute: 30)]
        check(SettingsUI.presetPreviews(snooze, now: DemoData.now) == ["passed for today", "Today 16:30", "same as above"], "preset previews")
        check(SettingsUI.dayOffsetLabel(0, workingDays: true) == "Today" && SettingsUI.dayOffsetLabel(1, workingDays: true) == "+1 working day"
              && SettingsUI.dayOffsetLabel(3, workingDays: false) == "+3 days", "day offset labels")
    }
}

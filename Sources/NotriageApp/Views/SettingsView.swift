import SwiftUI
import NotriageCore

/// The panes of the settings window, in sidebar order.
enum SettingsPane: String, CaseIterable, Identifiable {
    case reviews, prs, assigned, snooze, general, ai, agents
    var id: String { rawValue }

    var title: String {
        switch self {
        case .reviews: return "Reviews"
        case .prs: return "Your PRs"
        case .assigned: return "Assigned & Mentions"
        case .snooze: return "Snooze & Done"
        case .general: return "General"
        case .ai: return "AI"
        case .agents: return "Agents"
        }
    }

    var symbol: String {
        switch self {
        case .reviews: return "eye"
        case .prs: return "arrow.triangle.pull"
        case .assigned: return "at"
        case .snooze: return "moon.zzz"
        case .general: return "gearshape"
        case .ai: return "sparkles"
        case .agents: return "terminal"
        }
    }
}

/// Which pane the settings window shows. Shared with the window controller, so "Configure" in the panel can open
/// (or switch an open window to) the AI pane.
@MainActor @Observable
final class SettingsSelection {
    var pane: SettingsPane?
    init(_ pane: SettingsPane = .reviews) { self.pane = pane }
}

/// The settings window's content: a sidebar of panes, each a grouped Form. Native controls and system colours.
struct SettingsView: View {
    static let windowSize = NSSize(width: 760, height: 560)
    static let minSize = NSSize(width: 640, height: 420)

    let controller: SettingsController
    var now: () -> Date = Date.init
    @Bindable var selection = SettingsSelection()

    private var pane: SettingsPane? { selection.pane }

    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: $selection.pane) { p in
                Label(p.title, systemImage: p.symbol).tag(p)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 240)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            SettingsPaneView(pane: pane ?? .reviews, controller: controller, now: now)
        }
    }
}

/// One pane as a grouped Form. Separate from the window so it can be rendered on its own (`--render-settings`).
struct SettingsPaneView: View {
    let pane: SettingsPane
    let controller: SettingsController
    var now: () -> Date = Date.init

    var body: some View {
        Form {
            SettingsNotice(controller: controller)
            switch pane {
            case .reviews: ReviewsSection(c: controller)
            case .prs: YourPRsSection(c: controller)
            case .assigned:
                AssignedSection(c: controller)
                MentionsSection(c: controller)
            case .snooze:
                SnoozeSection(c: controller, now: now)
                WakeSection(c: controller)
                DoneSection(c: controller)
            case .general: GeneralSection(c: controller)
            case .ai: AISection(c: controller)
            case .agents:
                AgentsSection(c: controller)
                MCPSection(c: controller, now: now)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Helpers

extension SettingsController {
    /// A binding to one setting; setting it applies and saves (after `debounce`).
    func binding<T: Equatable>(_ path: WritableKeyPath<Settings, T>, debounce: Duration = .zero) -> Binding<T> {
        Binding(get: { self.settings[keyPath: path] },
                set: { value in self.update(debounce: debounce) { $0[keyPath: path] = value } })
    }
}

/// A switch with its label and a one-line description under it.
private struct ToggleRow: View {
    let title: String
    let detail: String
    let isOn: Binding<Bool>
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, _ detail: String, _ isOn: Binding<Bool>) {
        self.title = title; self.detail = detail; self.isOn = isOn
    }

    var body: some View {
        Toggle(isOn: isOn) {
            // A grouped Form dims the switch of a disabled row but not its label; dim the label too.
            Text(title).foregroundStyle(isEnabled ? .primary : .tertiary)
            Text(detail).foregroundStyle(isEnabled ? .secondary : .tertiary)
        }
    }
}

/// A section header with a quiet note under it.
private struct HeaderWithNote: View {
    let title: String
    let note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(note).font(.callout).fontWeight(.regular).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Notice

/// The file could not be read (or a save failed): shown at the top of every pane.
private struct SettingsNotice: View {
    let controller: SettingsController

    var body: some View {
        if let error = controller.loadError {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(controller.fileURL?.lastPathComponent ?? "settings.json") could not be read: \(error). Using defaults.")
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Changes are not saved until you replace the file.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    }
                    HStack {
                        Spacer()
                        Button("Reveal in Finder") { controller.revealInFinder() }
                        Button("Replace with defaults") { controller.replaceWithDefaults() }
                    }
                }
                .padding(.vertical, 2)
            }
        } else if let error = controller.saveError {
            Section {
                Label {
                    Text(error).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                }
            }
        }
    }
}

// MARK: - Sections

private struct ReviewsSection: View {
    let c: SettingsController
    var body: some View {
        Section("Reviews") {
            ToggleRow("Hide other people's drafts", "Drafts by others never appear in Asked of you, Team or Assigned.",
                      c.binding(\.rules.hideOthersDrafts))
            ToggleRow("Hide team requests once picked up", "A team review request disappears after a teammate reviews it.",
                      c.binding(\.rules.teamHideWhenPickedUp))
            ToggleRow("Count comments as picking up", "A teammate's comment-only review counts as taking the request.",
                      c.binding(\.rules.teamCommentCountsAsPickedUp))
                .disabled(!SettingsUI.commentCountsEnabled(c.settings.rules))
            ToggleRow("Show PRs I reviewed", "The Reviewed tab: someone replied in your review thread or commented since your review.",
                      c.binding(\.rules.showReviewed))
        }
    }
}

private struct YourPRsSection: View {
    let c: SettingsController
    var body: some View {
        Section {
            ToggleRow("Show changes requested", "A reviewer asked for changes.", c.binding(\.rules.mineShowChangesRequested))
            ToggleRow("Show failing CI", "Checks on the pull request are failing.", c.binding(\.rules.mineShowFailingCI))
            ToggleRow("Show open threads", "Review threads are waiting for your reply.", c.binding(\.rules.mineShowOpenThreads))
            ToggleRow("Show ready to merge", "Approved, mergeable and green.", c.binding(\.rules.mineShowReadyToMerge))
            ToggleRow("Only when auto-merge is off", "Skip \u{201C}ready to merge\u{201D} when GitHub will merge it for you.",
                      c.binding(\.rules.mineReadyOnlyWithoutAutoMerge))
                .disabled(!SettingsUI.readyOnlyWithoutAutoMergeEnabled(c.settings.rules))
            ToggleRow("Include your drafts", "Your draft pull requests can appear in Your PRs.", c.binding(\.rules.mineIncludeDrafts))
        } header: {
            HeaderWithNote(title: "Your PRs",
                           note: "The first reason that applies is shown; switching one off lets the next one show.")
        }
    }
}

private struct AssignedSection: View {
    let c: SettingsController
    var body: some View {
        Section("Assigned") {
            ToggleRow("Assigned issues", "Issues assigned to you appear in Assigned.", c.binding(\.rules.assignedIncludeIssues))
            ToggleRow("Assigned pull requests", "Other people's pull requests assigned to you appear in Assigned.",
                      c.binding(\.rules.assignedIncludePullRequests))
        }
    }
}

private struct MentionsSection: View {
    let c: SettingsController
    var body: some View {
        Section("Mentions") {
            ToggleRow("Team mentions", "Mentions of one of your teams appear in Mentions.", c.binding(\.rules.showTeamMentions))
            ToggleRow("Direct mentions in drafts", "Mentions of you on draft pull requests appear in Mentions.",
                      c.binding(\.rules.showDirectMentionsInDrafts))
        }
    }
}

private struct SnoozeSection: View {
    let c: SettingsController
    let now: () -> Date

    var body: some View {
        let snooze = c.settings.snooze
        Section {
            ForEach(Array(snooze.presets.enumerated()), id: \.offset) { i, _ in
                PresetRow(c: c, index: i, now: now)
            }
            .onMove { from, to in c.update { $0.snooze.presets.move(fromOffsets: from, toOffset: to) } }
            HStack {
                Button {
                    c.update { $0.snooze.presets.append(SettingsUI.newPreset(after: $0.snooze.presets)) }
                } label: {
                    Label("Add Option", systemImage: "plus")
                }
                Spacer()
                Button("Restore defaults") { c.update { $0.snooze.presets = SnoozePreset.defaults } }
                    .disabled(snooze.presets == SnoozePreset.defaults)
            }
        } header: {
            HeaderWithNote(title: "Snooze options",
                           note: "The panel offers these in time order and skips times that have passed.")
        }
        Section {
            ToggleRow("Count working days only", "+1 on a Friday is Monday. Off: calendar days, so +1 on a Friday is Saturday.",
                      c.binding(\.snooze.workingDaysOnly))
        }
    }
}

/// One snooze preset: day offset, time of day, what it gives right now, and move / remove buttons.
private struct PresetRow: View {
    let c: SettingsController
    let index: Int
    let now: () -> Date

    private var presets: [SnoozePreset] { c.settings.snooze.presets }

    var body: some View {
        let p = presets.indices.contains(index) ? presets[index] : SnoozePreset(dayOffset: 0, hour: 9)
        HStack(spacing: 8) {
            // Label and stepper separately: a labelled Stepper in a Form row spreads over the whole row.
            Text(SettingsUI.dayOffsetLabel(p.dayOffset, workingDays: c.settings.snooze.workingDaysOnly))
                .monospacedDigit()
                .frame(width: 124, alignment: .leading)
            Stepper("Days", value: day, in: 0...SettingsUI.maxDayOffset)
                .labelsHidden()
                .fixedSize()
            Text("at").foregroundStyle(.secondary)
            DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.field)
                .environment(\.locale, Locale(identifier: "en_GB"))   // 24-hour, like the labels
                .fixedSize()
            Spacer(minLength: 12)
            // Redrawn every minute, so "Today 16:00" turns into "passed for today" while the window is open.
            SwiftUI.TimelineView(.everyMinute) { _ in
                let previews = SettingsUI.presetPreviews(c.settings.snooze, now: now())
                Text(previews.indices.contains(index) ? previews[index] : "")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("What this option offers right now")
            }
            HStack(spacing: 2) {
                Button { move(by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0)
                    .help("Move up")
                Button { move(by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index >= presets.count - 1)
                    .help("Move down")
                Button { remove() } label: { Image(systemName: "minus.circle") }
                    .disabled(!SettingsUI.canRemovePreset(count: presets.count))
                    .help("Remove")
            }
            .buttonStyle(.borderless)
            .padding(.leading, 4)
        }
    }

    private var day: Binding<Int> {
        Binding(get: { presets.indices.contains(index) ? presets[index].dayOffset : 0 },
                set: { v in c.update { s in if s.snooze.presets.indices.contains(index) { s.snooze.presets[index].dayOffset = v } } })
    }

    /// Hour and minute as a Date on a fixed day, for the time field.
    private var time: Binding<Date> {
        let cal = Calendar.current
        let base = cal.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        return Binding(
            get: {
                let p = presets.indices.contains(index) ? presets[index] : SnoozePreset(dayOffset: 0, hour: 9)
                return cal.date(bySettingHour: p.hour, minute: p.minute, second: 0, of: base) ?? base
            },
            set: { d in
                let parts = cal.dateComponents([.hour, .minute], from: d)
                c.update { s in
                    guard s.snooze.presets.indices.contains(index) else { return }
                    s.snooze.presets[index].hour = parts.hour ?? 9
                    s.snooze.presets[index].minute = parts.minute ?? 0
                }
            })
    }

    private func move(by delta: Int) {
        c.update { s in
            let to = index + delta
            guard s.snooze.presets.indices.contains(index), s.snooze.presets.indices.contains(to) else { return }
            s.snooze.presets.swapAt(index, to)
        }
    }

    private func remove() {
        c.update { s in
            guard SettingsUI.canRemovePreset(count: s.snooze.presets.count), s.snooze.presets.indices.contains(index) else { return }
            s.snooze.presets.remove(at: index)
        }
    }
}

private struct WakeSection: View {
    let c: SettingsController
    var body: some View {
        Section("Wake a snoozed entry early when") {
            ToggleRow("Your review is requested", "Someone requests your review after you snoozed.", c.binding(\.wake.onReviewRequest))
            ToggleRow("You're mentioned", "Someone mentions you by name after you snoozed.", c.binding(\.wake.onDirectMention))
            ToggleRow("Your CI fails", "Checks on your own pull request turn red after you snoozed.", c.binding(\.wake.onOwnCIFailure))
        }
    }
}

private struct DoneSection: View {
    let c: SettingsController
    var body: some View {
        Section("Done") {
            ToggleRow("Bring back on new activity", "A done entry returns when someone else acts on it. Off: hidden until undone.",
                      c.binding(\.done.reappearOnNewActivity))
        }
    }
}

private struct GeneralSection: View {
    let c: SettingsController
    var body: some View {
        let current = c.settings.sync.intervalSeconds
        Section("General") {
            Picker(selection: c.binding(\.sync.intervalSeconds)) {
                ForEach(SettingsUI.refreshOptions(current: current), id: \.seconds) { o in
                    Text(o.label).tag(o.seconds)
                }
            } label: {
                Text("Refresh every")
                Text("How often GitHub is asked for news.")
            }
            ToggleRow("Show banners", "One new review request or mention shows its content; several at once show a count.",
                      c.binding(\.notifications.bannersEnabled))
            ShortcutRow(c: c)
        }
        Section("Timeline") {
            Picker(selection: c.binding(\.timeline.ownActivity)) {
                ForEach(SettingsUI.ownActivityChoices, id: \.value) { o in
                    Text(o.label).tag(o.value)
                }
            } label: {
                Text("Show my own activity")
                Text("Your comments, pushes and reviews in an entry's history.")
            }
            Picker(selection: c.binding(\.timeline.eventOrder)) {
                ForEach(SettingsUI.eventOrderChoices, id: \.value) { o in
                    Text(o.label).tag(o.value)
                }
            } label: {
                Text("Event order")
                Text("Which way an entry's history runs, top to bottom.")
            }
        }
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if let url = c.fileURL {
                    Text(url.path(percentEncoded: false))
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(url.path(percentEncoded: false))
                    Spacer(minLength: 8)
                    Button("Reveal in Finder") { c.revealInFinder() }
                } else {
                    Text("Demo mode: settings are kept in memory and not saved.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }
}

/// The panel's global shortcut: the recorder field, a clear button and Reset, and one line when something is wrong
/// (another app owns the combination, or the key pressed while recording is not allowed).
private struct ShortcutRow: View {
    let c: SettingsController
    private let recording = State(initialValue: false)
    private let rejection = State(initialValue: String?.none)

    var body: some View {
        let shortcut = c.settings.shortcuts.togglePanel
        let isRecording = recording.wrappedValue || c.previewRecording
        let line = isRecording ? (rejection.wrappedValue ?? c.previewRejection) : c.hotKey.warning
        LabeledContent {
            VStack(alignment: .trailing, spacing: 5) {
                HStack(spacing: 6) {
                    ShortcutRecorder(text: ShortcutKeys.display(shortcut), isPlaceholder: shortcut == nil,
                                     previewRecording: c.previewRecording,
                                     onRecordingChange: recordingChanged, onOutcome: outcome)
                        .frame(width: 130, height: 22)
                        .help(isRecording ? "Press the new shortcut. Esc cancels, Delete removes it." : "Click to record a new shortcut")
                    Button { c.update { $0.shortcuts.togglePanel = nil } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .disabled(shortcut == nil || isRecording)
                    .help("No global shortcut")
                    Button("Reset") { c.update { $0.shortcuts.togglePanel = .defaultTogglePanel } }
                        .disabled(shortcut == .defaultTogglePanel || isRecording)
                        .help("Back to \(ShortcutKeys.display(.defaultTogglePanel))")
                }
                if let line {
                    Label {
                        Text(line)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
        } label: {
            Text("Global shortcut")
            Text(shortcut == nil ? "None: open the panel from the menu bar." : "Opens and closes the panel from any app.")
        }
    }

    /// While recording, the current global shortcut is off, so pressing it records instead of toggling the panel.
    private func recordingChanged(_ on: Bool) {
        recording.wrappedValue = on
        rejection.wrappedValue = nil
        if on { c.hotKey.suspend() } else { c.hotKey.resume() }
    }

    private func outcome(_ o: ShortcutRecording.Outcome) {
        switch o {
        case .record(let s): c.update { $0.shortcuts.togglePanel = s }
        case .clear: c.update { $0.shortcuts.togglePanel = nil }
        case .reject(let p): rejection.wrappedValue = p.message
        case .cancel, .ignore: break
        }
    }
}

private struct AISection: View {
    let c: SettingsController
    var body: some View {
        let enabled = SettingsUI.aiFeaturesEnabled(c.settings.ai)
        Section {
            Picker("Provider", selection: c.binding(\.ai.provider)) {
                Text("Off").tag(Settings.AIProvider.off)
                Text("Claude CLI").tag(Settings.AIProvider.claudeCLI)
                Text("Codex CLI").tag(Settings.AIProvider.codexCLI)
            }
            LabeledContent {
                HStack(spacing: 4) {
                    TextField("Model", text: model, prompt: Text(SettingsUI.defaultModelLabel))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 150)
                    Menu {
                        ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                            Button(choice.name) { model.wrappedValue = choice.value }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Pick a model")
                }
                .disabled(!enabled)
            } label: {
                Text("Model").foregroundStyle(enabled ? .primary : .tertiary)
                Text("Leave empty to use the tool\u{2019}s default model.").foregroundStyle(enabled ? .secondary : .tertiary)
            }
            ToggleRow("\u{201C}Start here\u{201D} summary", "A short overview at the top of the panel.", c.binding(\.ai.startHereSummary))
                .disabled(!enabled)
            ToggleRow("Entry summaries", "A line about what happened, on each entry.", c.binding(\.ai.entrySummaries))
                .disabled(!enabled)
            ToggleRow("Set aside unimportant items", "Items that can wait move out of the way.", c.binding(\.ai.setAsideUnimportant))
                .disabled(!enabled)
            ToggleRow("Write banner text", "Banners summarise what is new instead of listing it. Needs Show banners.",
                      c.binding(\.ai.bannerText))
                .disabled(!SettingsUI.aiBannerTextEnabled(c.settings))
        } header: {
            HeaderWithNote(title: "AI", note: "Summaries come from the claude or codex command line tool on this Mac. "
                           + "Install it and run it once in Terminal to sign in.")
        }
        // Codex can list its models (`codex debug models`); loaded off the main thread, once per session.
        .task(id: c.settings.ai.provider) { c.models.load(c.settings.ai.provider) }
    }

    /// Empty (or "Default") means the tool's default (stored as no value). Saved a moment after typing stops.
    private var model: Binding<String> {
        Binding(get: { c.settings.ai.model ?? "" },
                set: { v in
                    c.update(debounce: .milliseconds(600)) { $0.ai.model = SettingsUI.storedModel(v, choices: choices) }
                })
    }

    private var choices: [AIModelChoice] {
        SettingsUI.modelChoices(for: c.settings.ai.provider, listed: c.models.listed(for: c.settings.ai.provider))
    }
}

// MARK: - Agents

/// "Address": handing an entry to a Claude Code or Codex thread.
private struct AgentsSection: View {
    let c: SettingsController

    var body: some View {
        let a = c.settings.agents
        let on = SettingsUI.agentOptionsEnabled(a)
        Section {
            ToggleRow("Address with an agent", "The first step left hands an entry to a Claude Code or Codex thread; "
                      + "the next copies it for an agent, to paste anywhere. Done stays the far end.",
                      c.binding(\.agents.addressEnabled))
            ToggleRow("Claude Code", SettingsUI.agentProviderDetail(.claude, installed: c.agentInstalled(.claude)),
                      c.binding(\.agents.claudeEnabled))
                .disabled(!on)
            ToggleRow("Codex", SettingsUI.agentProviderDetail(.codex, installed: c.agentInstalled(.codex)),
                      c.binding(\.agents.codexEnabled))
                .disabled(!on)
            ToggleRow("Search full conversation text", "Off: the search matches thread titles and folders only.",
                      c.binding(\.agents.fullTextSearch))
                .disabled(!on)
            Picker(selection: c.binding(\.agents.terminalApp)) {
                ForEach(SettingsUI.terminalChoices(stored: a.terminalApp, available: c.terminalApps), id: \.name) { choice in
                    Text(choice.name).tag(choice.id)
                }
            } label: {
                Text("Terminal app").foregroundStyle(on ? .primary : .tertiary)
                Text("Runs the agent. System default: the app that opens .command files.").foregroundStyle(on ? .secondary : .tertiary)
            }
            .disabled(!on)
            Picker(selection: c.binding(\.agents.resumeIn)) {
                ForEach(Settings.Agents.ResumePlace.allCases, id: \.self) { place in
                    Text(SettingsUI.resumePlaceName(place)).tag(place)
                }
            } label: {
                Text("Resume threads in").foregroundStyle(on ? .primary : .tertiary)
                Text("A Claude thread started in the Claude app can reopen there; the message is copied for you to paste. "
                     + "New threads always start in the terminal.").foregroundStyle(on ? .secondary : .tertiary)
            }
            .disabled(!on)
        } header: {
            HeaderWithNote(title: "Address", note: "The agent opens in a terminal window with the entry already sent to it "
                           + "(or in the Claude app, see Resume threads in). "
                           + "The entry stays in the inbox, marked as sent, until you mark it done.")
        }
        Section {
            TextEditor(text: prompt)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 64)
            HStack {
                Text("Sent first, followed by each entry and its activity.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Reset") { c.update { $0.agents.prompt = Settings.Agents.defaultPrompt } }
                    .disabled(a.prompt == Settings.Agents.defaultPrompt)
            }
        } header: {
            Text("Prompt")
        }
        .disabled(!on)
        Section {
            if a.folders.isEmpty {
                Text("None yet.").foregroundStyle(.secondary)
            }
            ForEach(Array(a.folders.enumerated()), id: \.offset) { i, _ in
                RepoFolderRow(c: c, index: i)
            }
            HStack {
                Button {
                    c.update { $0.agents.folders.append(Settings.RepoFolder(repo: "", path: "")) }
                } label: {
                    Label("Add Repository", systemImage: "plus")
                }
                Spacer()
            }
        } header: {
            HeaderWithNote(title: "Repository folders",
                           note: "New threads start in the repository\u{2019}s folder. Picking a new thread for a repository "
                           + "not listed asks for its folder and adds it here.")
        }
        .disabled(!on)
    }

    /// Saved a moment after typing stops.
    private var prompt: Binding<String> {
        Binding(get: { c.settings.agents.prompt },
                set: { v in c.update(debounce: .milliseconds(600)) { $0.agents.prompt = v } })
    }
}

// MARK: - MCP server

/// The MCP server coding agents use to list the inbox and mark entries done or snoozed: the switch, the port, the
/// status (and the last change an agent made), and the commands that register it with Claude Code and Codex.
private struct MCPSection: View {
    let c: SettingsController
    var now: () -> Date
    /// The port field as typed, until it is a valid port (nil: shows the stored port).
    private let draft = State(initialValue: String?.none)

    var body: some View {
        let m = c.settings.mcp
        let on = m.enabled
        let typed = draft.wrappedValue
        let invalid = typed.map { MCPSettingsText.port($0) == nil } ?? false
        Section {
            ToggleRow("Let agents triage through MCP", "Agents can list the inbox, read an entry and mark entries done or "
                      + "snoozed, as you would in the panel.", c.binding(\.mcp.enabled))
            LabeledContent {
                TextField("Port", text: port, prompt: Text(String(Settings.MCP.defaultPort)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
            } label: {
                Text("Port").foregroundStyle(on ? .primary : .tertiary)
                Text(invalid ? MCPSettingsText.portHint : "Where the server listens on 127.0.0.1. Default \(Settings.MCP.defaultPort).")
                    .foregroundStyle(invalid ? AnyShapeStyle(.orange) : AnyShapeStyle(on ? .secondary : .tertiary))
            }
            .disabled(!on)
            VStack(alignment: .leading, spacing: 4) {
                statusLine(on: on)
                if let change = c.mcpLastChange() {
                    Text(change.line(now: now())).font(.callout).foregroundStyle(.secondary)
                }
            }
        } header: {
            HeaderWithNote(title: "MCP server", note: "Changes stay in Notriage on this Mac; nothing is written to GitHub.")
        }
        Section {
            CommandRow(c: c, title: "Claude Code", command: MCPSettingsText.claudeCommand(port: m.effectivePort))
            CommandRow(c: c, title: "Codex", command: MCPSettingsText.codexCommand(port: m.effectivePort))
            Text("Requests are accepted from this Mac only and need no sign-in.")
                .font(.callout).foregroundStyle(.secondary)
        } header: {
            HeaderWithNote(title: "Register with an agent", note: "Run once in Terminal. The app must be running when the agent starts.")
        }
        .disabled(!on)
    }

    @ViewBuilder private func statusLine(on: Bool) -> some View {
        let text = MCPSettingsText.status(c.mcpStatus, settings: c.settings.mcp)
        if on && c.mcpStatus.isProblem {
            Label {
                Text(text)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            }
            .font(.callout).foregroundStyle(.secondary)
        } else {
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Applied as soon as it is a valid port (the server restarts a moment after typing stops).
    private var port: Binding<String> {
        Binding(get: { draft.wrappedValue ?? String(c.settings.mcp.port) },
                set: { v in
                    draft.wrappedValue = v
                    if let n = MCPSettingsText.port(v) { c.update(debounce: .milliseconds(600)) { $0.mcp.port = n } }
                })
    }
}

/// One registration command: what it is for, the command as selectable text, and Copy.
private struct CommandRow: View {
    let c: SettingsController
    let title: String
    let command: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(isEnabled ? .primary : .tertiary)
                Text(command)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(isEnabled ? .secondary : .tertiary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Copy") { c.pasteboard.setString(command) }
                .help("Copy the command")
        }
    }
}

/// One repository and its folder: the name (editable), the folder, Choose… and remove.
private struct RepoFolderRow: View {
    let c: SettingsController
    let index: Int

    private var folders: [Settings.RepoFolder] { c.settings.agents.folders }

    var body: some View {
        let f = folders.indices.contains(index) ? folders[index] : Settings.RepoFolder(repo: "", path: "")
        HStack(spacing: 8) {
            TextField("Repository", text: repo, prompt: Text("owner/name"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 170)
            Text(f.path.isEmpty ? "No folder" : shortFolder(f.path))
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .help(f.path)
            Spacer(minLength: 8)
            Button("Choose\u{2026}") {
                guard let path = c.chooseFolder(f.repo.isEmpty ? "the repository" : f.repo) else { return }
                c.update { s in if s.agents.folders.indices.contains(index) { s.agents.folders[index].path = path } }
            }
            Button {
                c.update { s in if s.agents.folders.indices.contains(index) { s.agents.folders.remove(at: index) } }
            } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Remove")
        }
    }

    private var repo: Binding<String> {
        Binding(get: { folders.indices.contains(index) ? folders[index].repo : "" },
                set: { v in
                    c.update(debounce: .milliseconds(600)) { s in
                        if s.agents.folders.indices.contains(index) { s.agents.folders[index].repo = v.trimmingCharacters(in: .whitespaces) }
                    }
                })
    }
}

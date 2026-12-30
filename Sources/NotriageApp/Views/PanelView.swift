import AppKit
import SwiftUI
import NotriageCore

/// The whole panel: tabs, the entries of the active tab, an optional error line, the key bar and the toast.
struct PanelView: View {
    let model: PanelModel
    /// false for offscreen rendering, where the list is drawn at full height without a ScrollView.
    var scrolls = true
    var maxHeight: CGFloat = 640
    /// The panel's width (offscreen renders try narrower ones).
    var width: CGFloat = Metrics.panelWidth
    /// Reports the panel's natural height so the window can fit it.
    var onHeightChange: (CGFloat) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme
    /// Plain `State` storage, not `@State`: on the macOS 27 SDK that is a macro whose plugin ships only with Xcode.
    private let listHeight = State(initialValue: CGFloat(0))

    /// Tab bar + key bar + a possible error line.
    private let chromeAllowance: CGFloat = 110

    var body: some View {
        let p = Palette.forScheme(scheme)
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                content
                // "Address": the thread picker covers the list (the panel grows to fit it when the list is short).
                if let picker = model.picker {
                    AgentPickerView(picker: picker, now: model.now, interactive: scrolls)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .background(p.bg)
                }
            }
            .frame(minHeight: model.picker == nil ? nil : Self.pickerHeight, alignment: .top)
            BottomBar(model: model)
        }
        .frame(width: width)
        .background(p.bg)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: Metrics.panelRadius).strokeBorder(p.line, lineWidth: 1))
        .overlay(alignment: .bottom) { ToastView(model: model).padding(.bottom, 54) }
        .font(.system(size: 14))
        .environment(\.palette, p)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in Color.clear.preference(key: PanelHeightKey.self, value: g.size.height) })
        .onPreferenceChange(PanelHeightKey.self) { onHeightChange($0) }
    }

    /// Height the picker needs: its header, search row and list.
    static let pickerHeight: CGFloat = AgentPickerView.listHeight + 100

    /// "Start here", the tabs, the list and the error line.
    @ViewBuilder private var content: some View {
        VStack(spacing: 0) {
            StartHereBlock(model: model, animated: scrolls)
            TabBar(model: model)
            if scrolls {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        list.background(GeometryReader { g in Color.clear.preference(key: ListHeightKey.self, value: g.size.height) })
                    }
                    .scrollIndicators(.automatic)
                    .frame(height: min(listHeight.wrappedValue, max(120, maxHeight - chromeAllowance - StartHereBlock.heightEstimate(model))))
                    .onPreferenceChange(ListHeightKey.self) { listHeight.wrappedValue = $0 }
                    .onChange(of: model.ui.focus) { _, focus in
                        guard let id = focus.flatMap(Self.scrollID) else { return }
                        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) }
                    }
                }
            } else {
                list
            }
            if let error = model.errorText { ErrorLine(text: error) }
        }
    }

    /// The list row a focus scrolls to (the "Start here" lines sit above the list).
    static func scrollID(_ focus: Focus) -> String? {
        switch focus {
        case .entry(let k): return k
        case .setAsideHeader: return SetAsideSection.headerID
        case .setAside(let k): return SetAsideSection.rowID(k)
        case .summary: return nil
        }
    }

    @ViewBuilder private var list: some View {
        let entries = model.entries(model.ui.tab)
        let format = model.timeFormat
        VStack(spacing: 2) {
            if model.isSyncing {
                SyncingState(failed: model.lastLoadFailed && !model.isLoading, spinner: scrolls)
            } else if model.isAllClear {
                AllDoneState(nextLine: model.nextWakeLine)
            } else if entries.isEmpty {
                EmptyState()
            }
            ForEach(entries, id: \.key) { e in
                PanelEntrySlot(model: model, entry: e, format: format)
            }
            if !model.setAside.isEmpty && !model.isSyncing { SetAsideSection(model: model, animated: scrolls) }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .top)
        .onPreferenceChange(EntryFramesKey.self) { frames in MainActor.assumeIsolated { model.entryFrames = frames } }
        // Links in comments open as usual; noting when lets a double click on a link leave the entry alone.
        .environment(\.openURL, OpenURLAction { _ in
            MainActor.assumeIsolated { model.linkOpenedAt = ProcessInfo.processInfo.systemUptime }
            return .systemAction
        })
    }
}

/// One entry card wired to the model: a tab entry, or (`setAside` given) an entry the model set aside, shown in the
/// expanded set-aside section with the model's reason. Both slide, open, expand and report their frame the same way;
/// only selecting differs (a set-aside card is focused as `.setAside`).
struct PanelEntrySlot: View {
    let model: PanelModel
    let entry: Entry
    let format: TimeFormat
    /// The model's reason, for an entry shown in the set-aside section (nil for a tab entry).
    var setAside: String?

    var body: some View {
        let key = entry.key
        let aside = setAside != nil
        EntrySlot(entry: entry, timeline: model.timeline(for: entry), format: format,
                  isSelected: model.ui.card == key, isMarked: !aside && model.isMarked(key), slide: model.slide(of: key), offset: model.cardOffset(key),
                  isDragging: model.isDragging(key), optionLabels: model.optionLabels, leftSteps: model.leftActions, aiNote: setAside, agentMark: model.agentMark(key),
                  snoozeReturn: model.snoozeReturn(key),
                  onToggleEarlier: { select(key, aside); model.handle(.space) },
                  onPickSlide: { model.pickSlide($0) },
                  onTap: { clicks in
                      // Cmd+click: the card's mark on or off (tab entries; a set-aside card is never marked).
                      if !aside, NSEvent.modifierFlags.contains(.command) { model.toggleMark(key); return }
                      let since = model.linkOpenedAt.map { ProcessInfo.processInfo.systemUptime - $0 }
                      let opens = DoubleClick.opensEntry(clickCount: clicks, secondsSinceLinkOpened: since)
                      if aside {
                          model.clickSetAside(key, clickCount: opens ? 2 : 1)
                      } else if opens {
                          model.doubleClick(key)
                      } else {
                          model.select(key)
                      }
                  },
                  onLongPress: aside ? nil : { model.longPress(key, press: PointerPress.current) },
                  drag: SlideDragHandlers(began: { model.dragBegan(key, press: PointerPress.current) },
                                          changed: { model.dragChanged(key, translation: $0) },
                                          ended: { model.dragEnded(key, translation: $0) },
                                          abandoned: { model.dragAbandoned(key) }))
            .id(aside ? SetAsideSection.rowID(key) : key)
            .background(GeometryReader { g in Color.clear.preference(key: EntryFramesKey.self, value: [key: g.frame(in: .global)]) })
    }

    private func select(_ key: String, _ aside: Bool) {
        if aside { model.clickSetAside(key, clickCount: 1) } else { model.select(key) }
    }
}

private struct ListHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Each card's frame in the window, for finding the card under a trackpad swipe.
struct EntryFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

private struct PanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One tab is empty while others are not: a quiet one-liner.
struct EmptyState: View {
    @Environment(\.palette) private var p
    var body: some View {
        Text("Nothing here").font(.system(size: 13)).foregroundStyle(p.t2)
            .frame(maxWidth: .infinity).padding(.vertical, 40).padding(.horizontal, 16)
    }
}

/// Before the first load has finished: a quiet line (no "All done", no "Nothing here").
/// After a failed first load the error line below says what went wrong and that it retries.
struct SyncingState: View {
    var failed = false
    /// The spinner is an AppKit control that offscreen rendering cannot draw (it shows a "not supported" sign there).
    var spinner = true
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 8) {
            if !failed && spinner { ProgressView().controlSize(.small) }
            Text(failed ? "Not synced yet" : "Syncing…").font(.system(size: 13)).foregroundStyle(p.t2)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40).padding(.horizontal, 16)
    }
}

/// Every tab is empty: a calm line, and when the next snoozed entry comes back.
struct AllDoneState: View {
    var nextLine: String?
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 6) {
            Text("All done. Nothing needs you right now.").font(.system(size: 14, weight: .medium)).foregroundStyle(p.t1)
            if let nextLine { Text(nextLine).font(.system(size: 12)).monospacedDigit().foregroundStyle(p.t2) }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 48).padding(.horizontal, 16)
    }
}

struct ErrorLine: View {
    let text: String
    @Environment(\.palette) private var p
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(p.t2).lineLimit(2).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
    }
}

/// The tabs on one line. When they do not fit (six tabs, large counts) they move closer together, then the text gets
/// smaller; a title never wraps. The size depends on neither the selection nor a running sync, so nothing jumps.
struct TabBar: View {
    let model: PanelModel
    @Environment(\.palette) private var p

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(font: 13, gap: 6, inset: 10)
            bar(font: 13, gap: 4, inset: 6)
            bar(font: 12, gap: 4, inset: 5)
            bar(font: 11, gap: 3, inset: 3)
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
    }

    private func bar(font: CGFloat, gap: CGFloat, inset: CGFloat) -> some View {
        HStack(spacing: 2) {
            ForEach(model.tabs, id: \.self) { tab in
                let on = tab == model.ui.tab
                let n = model.entries(tab).count
                HStack(spacing: gap) {
                    Text(tab.title).font(.system(size: font, weight: .semibold)).hidden()   // the width when selected
                        .overlay(alignment: .leading) {
                            Text(tab.title).font(.system(size: font, weight: on ? .semibold : .regular)).foregroundStyle(on ? p.t1 : p.t2)
                                .fixedSize()
                        }
                    if n > 0 {
                        Text("\(n)").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(on ? p.t1 : p.t2)
                            .padding(.horizontal, gap).padding(.vertical, 1)
                            .background(Capsule().fill(p.chip))
                    }
                }
                .lineLimit(1).fixedSize()
                .padding(.vertical, 6).padding(.horizontal, inset)
                .background(RoundedRectangle(cornerRadius: 7).fill(on ? p.sel : Color.clear))
                .contentShape(Rectangle())
                .onTapGesture { model.selectTab(tab) }
            }
            Spacer(minLength: 0)
            Color.clear.frame(width: 16, height: 16)
                .overlay { if model.isLoading && !model.isSyncing { ProgressView().controlSize(.mini) } }
        }
    }
}

/// Key hints that change with context, as in the mock.
/// When they do not fit on one line, the least important go first: "Next tab" (the tab strip is right above), then "Open".
struct BottomBar: View {
    let model: PanelModel
    @Environment(\.palette) private var p

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(dropped: 0)
            bar(dropped: 1)
            bar(dropped: 2)
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
    }

    private func bar(dropped: Int) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 4) { left(showOpen: dropped < 2) }
            Spacer(minLength: 8)
            HStack(spacing: 4) { right(showNextTab: dropped < 1) }
        }
    }

    @ViewBuilder private func left(showOpen: Bool) -> some View {
        let ui = model.ui
        if let picker = model.picker {
            hint("↑↓", "Move", .down)
            hint("↵", picker.selectedRow.map { picker.route(for: $0) } == .desktopApp ? "Open in Claude app" : "Send", .enter)
        } else {
            entryHints(ui, showOpen: showOpen)
        }
    }

    @ViewBuilder private func entryHints(_ ui: UIState, showOpen: Bool) -> some View {
        // On the set-aside row the slide acts on every set-aside entry: the hints say "all"; on marked entries, how many.
        let marks = model.markedInPlay
        let all = ui.focus == .setAsideHeader ? " all" : (marks > 0 ? " \(marks)" : "")
        let step = model.pendingLeftStep
        // The next step further left, when there is one: "← Copy", "← Done" (Done is the far end).
        let further = SlideAxis.leftStep(at: ui.slide - 1, model.leftActions).map { $0 == .address ? "Address" : ($0 == .copy ? "Copy" : "Done") }
        if step == .copy {
            if let further { hint("←", further, .left) }
            hint("→", "Back", .right)
            hint("↵", "Copy\(all) for agent", .enter)
        } else if step == .address {
            if let further { hint("←", further, .left) }
            hint("→", "Back", .right)
            hint("↵", "Address\(all) with agent", .enter)
        } else if step == .done {
            if let further { hint("←", further, .left) }
            hint("→", "Back", .right)
            hint("↵", "Done" + all, .enter)
        } else if ui.snoozeStep > 0, model.options.indices.contains(ui.snoozeStep - 1) {
            hint("←", "Sooner", .left)
            hint("→", "Later", .right)
            hint("↵", "Snooze\(all) until \(inSentence(model.options[ui.snoozeStep - 1].label))", .enter)
        } else if marks > 0 {
            // Marks at rest: how many, and what acts on them.
            Text("\(marks) selected").font(.system(size: 12, weight: .medium)).foregroundStyle(p.acc).lineLimit(1)
                .padding(.vertical, 4).padding(.leading, 6).padding(.trailing, 2)
            hint("X", ui.selected.map(ui.marked.contains) == true ? "Unselect" : "Select", .toggleMark)
            hint("→", "Snooze", .right)
            hint("⌫", "Done", .delete)
            if model.canUndo { hint("⌘Z", "Undo", .undo) }
        } else if case .summary? = ui.focus {
            hint("↵", "Go to entry", .enter)
        } else if ui.focus == .setAsideHeader {
            hint("→", "Snooze all", .right)
            if showOpen { hint("↵", ui.setAsideOpen ? "Collapse" : "Expand", .enter) }
            hint("⌫", "Done all", .delete)
            if model.canUndo { hint("⌘Z", "Undo", .undo) }
        } else if let card = ui.card {
            // A tab entry or a set-aside card: the same hints; a set-aside card adds R and leaves out the tab-wide
            // done (it would not take the set-aside entries).
            let aside = ui.selected == nil
            hint("→", "Snooze", .right)
            if showOpen { hint("↵", "Open", .enter) }
            if model.selectedIsCollapsible { hint("space", ui.expanded.contains(card) ? "Collapse" : "Expand", .space) }
            hint("⌫", "Done", .delete)
            if aside { hint("R", "Return to tab", .returnToTab) }
            if !aside && model.showsTabDoneHint { hint("⇧⌫", "All done", .doneTab) }
            if model.canUndo { hint("⌘Z", "Undo", .undo) }
        } else if model.canUndo {
            hint("⌘Z", "Undo", .undo)
        }
    }

    @ViewBuilder private func right(showNextTab: Bool) -> some View {
        if model.picker != nil || model.ui.slide != 0 { hint("esc", "Cancel", .escape) }
        else if !model.ui.marked.isEmpty { hint("esc", "Clear", .escape) }
        else if showNextTab { hint("⇥", "Next tab", .nextTab) }
    }

    private func hint(_ key: String, _ label: String, _ action: KeyAction) -> some View {
        HStack(spacing: 6) {
            KeyCap(text: key)
            Text(label).font(.system(size: 12)).foregroundStyle(p.t2).lineLimit(1)
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture { model.handle(action) }
    }
}

/// The pill above the key bar, with Undo; fades after 4 seconds.
struct ToastView: View {
    let model: PanelModel
    @Environment(\.palette) private var p

    var body: some View {
        ZStack {
            if let t = model.toast {
                HStack(spacing: 10) {
                    Text(t.text)
                    if t.canUndo {
                        Text("Undo").fontWeight(.semibold).underline().onTapGesture { model.handle(.undo) }
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(p.bg)
                .lineLimit(1)
                .padding(.vertical, 6).padding(.horizontal, 12)
                .background(Capsule().fill(p.t1))
                .transition(.opacity)
                .id(t.id)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.toast)
    }
}

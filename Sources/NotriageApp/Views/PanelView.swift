import SwiftUI
import NotriageCore

/// The whole panel: tabs, the entries of the active tab, an optional error line, the key bar and the toast.
struct PanelView: View {
    let model: PanelModel
    /// false for offscreen rendering, where the list is drawn at full height without a ScrollView.
    var scrolls = true
    var maxHeight: CGFloat = 640
    /// Reports the panel's natural height so the window can fit it.
    var onHeightChange: (CGFloat) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme
    @State private var listHeight: CGFloat = 0

    /// Tab bar + key bar + a possible error line.
    private let chromeAllowance: CGFloat = 110

    var body: some View {
        let p = Palette.forScheme(scheme)
        VStack(spacing: 0) {
            TabBar(model: model)
            if scrolls {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        list.background(GeometryReader { g in Color.clear.preference(key: ListHeightKey.self, value: g.size.height) })
                    }
                    .scrollIndicators(.automatic)
                    .frame(height: min(listHeight, max(120, maxHeight - chromeAllowance)))
                    .onPreferenceChange(ListHeightKey.self) { listHeight = $0 }
                    .onChange(of: model.ui.selected) { _, key in
                        guard let key else { return }
                        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(key) }
                    }
                }
            } else {
                list
            }
            if let error = model.errorText { ErrorLine(text: error) }
            BottomBar(model: model)
        }
        .frame(width: Metrics.panelWidth)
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

    @ViewBuilder private var list: some View {
        let entries = model.entries(model.ui.tab)
        let format = model.timeFormat
        VStack(spacing: 2) {
            if model.isAllClear {
                AllDoneState(nextLine: model.nextWakeLine)
            } else if entries.isEmpty {
                EmptyState()
            }
            ForEach(entries, id: \.key) { e in
                EntrySlot(entry: e, timeline: model.timeline(for: e), format: format,
                          isSelected: model.ui.selected == e.key, snoozeStep: model.ui.snoozeStep, optionLabels: model.optionLabels,
                          onToggleEarlier: { model.select(e.key); model.handle(.space) },
                          onPickSnooze: { model.pickSnooze($0) })
                    .id(e.key)
                    .onTapGesture { model.select(e.key) }
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

private struct ListHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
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

struct TabBar: View {
    let model: PanelModel
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: 2) {
            ForEach(TriageTab.allCases, id: \.self) { tab in
                let on = tab == model.ui.tab
                let n = model.entries(tab).count
                HStack(spacing: 6) {
                    Text(tab.title).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(on ? p.t1 : p.t2)
                    if n > 0 {
                        Text("\(n)").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(on ? p.t1 : p.t2)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(p.chip))
                    }
                }
                .padding(.vertical, 6).padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 7).fill(on ? p.sel : Color.clear))
                .contentShape(Rectangle())
                .onTapGesture { model.selectTab(tab) }
            }
            Spacer(minLength: 0)
            if model.isLoading { ProgressView().controlSize(.mini).padding(.trailing, 6) }
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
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
        if ui.snoozeStep > 0, model.options.indices.contains(ui.snoozeStep - 1) {
            hint("←", "Sooner", .left)
            hint("→", "Later", .right)
            hint("↵", "Snooze until \(inSentence(model.options[ui.snoozeStep - 1].label))", .enter)
        } else if ui.selected != nil {
            hint("→", "Snooze", .right)
            if showOpen { hint("↵", "Open", .enter) }
            if model.selectedIsCollapsible { hint("space", ui.selected.map { ui.expanded.contains($0) } == true ? "Collapse" : "Expand", .space) }
            hint("⌫", "Done", .delete)
            if model.showsTabDoneHint { hint("⇧⌫", "All done", .doneTab) }
            if model.canUndo { hint("⌘Z", "Undo", .undo) }
        } else if model.canUndo {
            hint("⌘Z", "Undo", .undo)
        }
    }

    @ViewBuilder private func right(showNextTab: Bool) -> some View {
        if model.ui.snoozeStep > 0 { hint("esc", "Cancel", .escape) } else if showNextTab { hint("⇥", "Next tab", .nextTab) }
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

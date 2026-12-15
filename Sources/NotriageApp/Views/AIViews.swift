import AppKit
import SwiftUI
import NotriageCore

/// The small outlined "AI" mark (`.aib` in the mock). While a generation runs it breathes, very faintly.
struct AIMark: View {
    var busy = false
    /// false for offscreen rendering (no animation there; a busy mark is just fainter).
    var animated = true
    @Environment(\.palette) private var p

    var body: some View {
        let mark = Text("AI").font(.system(size: 10, weight: .semibold)).tracking(0.4).foregroundStyle(p.t2)
            .padding(.horizontal, 4).padding(.vertical, 0.5)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.line, lineWidth: 1))
            .fixedSize()
            .help(busy ? "Updating…" : "Written by a model")
        if busy && animated {
            mark.phaseAnimator([1.0, 0.35]) { v, o in v.opacity(o) } animation: { _ in .easeInOut(duration: 1.2) }
        } else {
            mark.opacity(busy ? 0.45 : 1)
        }
    }
}

/// The strip above the tabs: "Start here" lines (up to three, one AI mark for the block, quiet text), or one quiet line
/// instead: AI not set up (Configure, Dismiss), the first generation running ("Summarising…"), or a failed
/// generation (Retry, and Configure when the fix is in settings; the full error in the tooltip). A failure with
/// earlier lines on screen adds its line under them. With nothing to say it takes no space.
struct StartHereBlock: View {
    let model: PanelModel
    var animated = true
    @Environment(\.palette) private var p

    static let setupText = "Turn on AI summaries to see what needs you first."
    static let generatingText = "Summarising\u{2026}"

    /// Roughly how tall the block is, so the list's share of the window leaves room for it.
    static func heightEstimate(_ model: PanelModel) -> CGFloat {
        if model.aiStripIsEmpty { return 0 }
        let quiet = (model.showsAISetupPrompt || model.showsAIGenerating ? 1 : 0) + (model.aiError != nil ? 1 : 0)
        return CGFloat(model.startHere.count + quiet) * 28 + 22
    }

    var body: some View {
        let lines = model.startHere
        if !model.aiStripIsEmpty {
            VStack(spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                    StartHereRow(index: i, line: line, isSelected: model.ui.focus == .summary(i),
                                 showMark: i == 0, busy: model.showsAISpinnerByMark, animated: animated)
                        .onTapGesture { model.activateStartHere(i) }
                }
                if model.showsAISetupPrompt {
                    QuietStripLine(text: Self.setupText) {
                        StripButton(title: "Configure", help: "Open the AI settings") { model.configureAI() }
                        StripButton(title: "Dismiss", help: "Hide this for good; AI stays off") { model.dismissAISetupPrompt() }
                    }
                } else if model.showsAIGenerating {
                    QuietStripLine(text: Self.generatingText, leading: { StripSpinner(animated: animated) }) { EmptyView() }
                }
                if let failure = model.aiError {
                    QuietStripLine(text: failure.message, help: failure.detail, showMark: lines.isEmpty) {
                        if failure.fixInSettings {
                            StripButton(title: "Configure", help: "Open the AI settings") { model.configureAI() }
                        }
                        StripButton(title: "Retry", help: "Ask again now") { model.retryInsights() }
                    }
                }
            }
            .padding(10)
            .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
        }
    }
}

/// One quiet line of the strip: an optional leading spinner, the text (one line, cut at the end), small buttons after
/// it, and the AI mark on the right.
private struct QuietStripLine<Leading: View, Buttons: View>: View {
    let text: String
    var help: String?
    var showMark = true
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var buttons: () -> Buttons
    @Environment(\.palette) private var p

    init(text: String, help: String? = nil, showMark: Bool = true,
         @ViewBuilder leading: @escaping () -> Leading = { EmptyView() }, @ViewBuilder buttons: @escaping () -> Buttons) {
        self.text = text; self.help = help; self.showMark = showMark; self.leading = leading; self.buttons = buttons
    }

    var body: some View {
        HStack(spacing: 8) {
            leading()
            Text(text).font(.system(size: 12)).foregroundStyle(p.t2)
                .lineLimit(1).truncationMode(.tail)
                .help(help ?? text)
                .layoutPriority(1)
            HStack(spacing: 6) { buttons() }.fixedSize()
            Spacer(minLength: 0)
            if showMark { AIMark() }
        }
        .padding(.vertical, 4).padding(.horizontal, 8)
    }
}

/// A small quiet text button in the strip (drawn by hand, so offscreen renders show it too).
struct StripButton: View {
    let title: String
    var help: String?
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(p.t1)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(hover ? p.line : p.chip))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help ?? title)
    }
}

/// A small spinner. Offscreen rendering cannot draw ProgressView (it shows a "not supported" sign), so renders get a
/// still arc of the same size instead.
struct StripSpinner: View {
    var animated = true
    @Environment(\.palette) private var p
    var body: some View {
        if animated {
            ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 14, height: 14)
        } else {
            Circle().trim(from: 0.1, to: 0.8).stroke(p.t2, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .frame(width: 11, height: 11).frame(width: 14, height: 14)
        }
    }
}

struct StartHereRow: View {
    let index: Int
    let line: ShownStartHere
    let isSelected: Bool
    let showMark: Bool
    var busy = false
    var animated = true
    @Environment(\.palette) private var p

    var body: some View {
        let (lead, rest) = line.parts
        HStack(alignment: .center, spacing: 10) {
            KeyCap(text: "\(index + 1)")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                (Text(lead).fontWeight(.semibold).foregroundColor(p.t1) + Text(rest.isEmpty ? "" : " \(rest)"))
                    .font(.system(size: 13)).foregroundStyle(p.t2)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if line.keys.count > 1 { StackMarker(count: line.keys.count) }
            }
            Spacer(minLength: 0)
            if showMark {
                HStack(spacing: 6) {
                    if busy { StripSpinner(animated: animated).help("Updating\u{2026}") }
                    AIMark()
                }
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? p.sel : Color.clear))
        .contentShape(Rectangle())
    }
}

/// A line about a stack of pull requests: two layered squares and "3 PRs", quiet.
struct StackMarker: View {
    let count: Int
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 1.5).strokeBorder(p.t2, lineWidth: 1).frame(width: 7, height: 7).offset(x: 3, y: 0)
                RoundedRectangle(cornerRadius: 1.5).fill(p.bg).frame(width: 7, height: 7).offset(x: 0, y: 3)
                RoundedRectangle(cornerRadius: 1.5).strokeBorder(p.t2, lineWidth: 1).frame(width: 7, height: 7).offset(x: 0, y: 3)
            }
            .frame(width: 10, height: 10, alignment: .topLeading)
            Text("\(count) PRs").font(.system(size: 12)).monospacedDigit()
        }
        .foregroundStyle(p.t2)
        .fixedSize()
        .help("A stack of \(count) pull requests; goes to the bottom one first")
    }
}

/// The muted row at the bottom of every tab: "5 updates set aside as unimportant", expandable into one-line rows.
struct SetAsideSection: View {
    let model: PanelModel
    var animated = true
    @Environment(\.palette) private var p

    static let headerID = "§set-aside"
    static func rowID(_ key: String) -> String { "§set-aside:\(key)" }

    var body: some View {
        let rows = model.setAside
        VStack(spacing: 2) {
            Rectangle().fill(p.line).frame(height: 1).padding(.horizontal, 16).padding(.vertical, 6)
            HStack(spacing: 10) {
                Circle().strokeBorder(p.grey, lineWidth: 1.5).frame(width: 8, height: 8)
                Text(rows.count == 1 ? "1 update set aside as unimportant" : "\(rows.count) updates set aside as unimportant")
                    .font(.system(size: 13)).foregroundStyle(p.t2)
                Spacer(minLength: 0)
                AIMark(busy: model.aiBusy && model.startHere.isEmpty, animated: animated)
            }
            .modifier(LowRowStyle(isSelected: model.ui.focus == .setAsideHeader))
            .id(Self.headerID)
            .onTapGesture { model.toggleSetAside() }
            if model.ui.setAsideOpen {
                ForEach(rows, id: \.key) { row in
                    SetAsideRow(row: row)
                        .modifier(LowRowStyle(isSelected: model.ui.focus == .setAside(row.key)))
                        .id(Self.rowID(row.key))
                        .onTapGesture { model.clickSetAside(row.key, clickCount: Self.clickCount()) }
                }
            }
        }
    }

    private static func clickCount() -> Int {
        guard let e = NSApp.currentEvent, e.type == .leftMouseUp || e.type == .leftMouseDown else { return 1 }
        return e.clickCount
    }
}

/// `.lowhead` / `.lowrow`: 6 x 10 padding, rounded selection, 6 pt in from the panel edge.
private struct LowRowStyle: ViewModifier {
    let isSelected: Bool
    @Environment(\.palette) private var p
    func body(content: Content) -> some View {
        content
            .padding(.vertical, 6).padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 9).fill(isSelected ? p.sel : Color.clear))
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
    }
}

/// Small grey dot, title, the model's reason in grey, repo #number on the right; one line.
struct SetAsideRow: View {
    let row: SetAsideEntry
    @Environment(\.palette) private var p
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(p.grey).frame(width: 8, height: 8).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 0.5 }
            (Text(row.entry.title).foregroundColor(p.t1) + Text(row.reason.isEmpty ? "" : " · \(row.reason)"))
                .font(.system(size: 13)).foregroundStyle(p.t2)
                .lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.entry.ref).font(.system(size: 12)).foregroundStyle(p.t2).lineLimit(1).fixedSize()
        }
    }
}

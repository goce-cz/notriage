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

/// "Start here": up to three numbered lines above the tabs, one AI mark for the block, quiet text.
/// A failed generation adds one quiet line (the lines from before stay).
struct StartHereBlock: View {
    let model: PanelModel
    var animated = true
    @Environment(\.palette) private var p

    /// Roughly how tall the block is, so the list's share of the window leaves room for it.
    static func heightEstimate(_ model: PanelModel) -> CGFloat {
        let rows = model.startHere.count + (model.aiError != nil ? 1 : 0)
        return rows == 0 ? 0 : CGFloat(rows) * 28 + 22
    }

    var body: some View {
        let lines = model.startHere
        if !lines.isEmpty || model.aiError != nil {
            VStack(spacing: 2) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                    StartHereRow(index: i, line: line, isSelected: model.ui.focus == .summary(i),
                                 showMark: i == 0, busy: model.aiBusy, animated: animated)
                        .onTapGesture { model.activateStartHere(i) }
                }
                if let error = model.aiError {
                    HStack(spacing: 10) {
                        Text("AI summary unavailable: \(error)").font(.system(size: 12)).foregroundStyle(p.t2)
                            .lineLimit(1).truncationMode(.tail)
                            .help(error)
                        Spacer(minLength: 0)
                        if lines.isEmpty { AIMark(busy: model.aiBusy, animated: animated) }
                    }
                    .padding(.vertical, 4).padding(.horizontal, 8)
                }
            }
            .padding(10)
            .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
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
            if showMark { AIMark(busy: busy, animated: animated) }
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

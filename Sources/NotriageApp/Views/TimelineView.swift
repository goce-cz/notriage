import AppKit
import SwiftUI
import NotriageCore

/// An entry's timeline: what happened up to the last done (an "earlier events" row, or those events dimmed),
/// the "New since" divider and the rows after it, in the order of `EntryTimeline.sections` (oldest or newest first);
/// a rail, icons or avatars, and times on the right.
struct TimelineView: View {
    let timeline: EntryTimeline
    let format: TimeFormat
    var onToggleEarlier: () -> Void = {}
    @Environment(\.palette) private var p

    /// The time column is as wide as its widest label, so all bubbles of one timeline line up (a CSS grid column in the mock).
    private var timeWidth: CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let widths = (timeline.above + timeline.rows).compactMap { row -> CGFloat? in
            guard let e = row.events.last else { return nil }
            return (format.clock(e.at) as NSString).size(withAttributes: [.font: font]).width
        }
        return ceil(widths.max() ?? 0) + 1
    }

    var body: some View {
        let width = timeWidth
        let sections = timeline.sections
        VStack(alignment: .leading, spacing: 0) {
            if let summary = timeline.aiSummary {
                // The rail runs on into the rows below, but not across a "New since" divider.
                let railEnds: Bool = { if case .rows? = sections.first { return false } else { return true } }()
                AISummaryRow(text: summary, isLast: railEnds)
                    .padding(.bottom, railEnds && !sections.isEmpty ? 12 : 0)
            }
            ForEach(Array(sections.enumerated()), id: \.offset) { i, section in
                switch section {
                case .rows(let list, let dimmed):
                    rows(list, width: width, dimmed: dimmed).padding(.bottom, i < sections.count - 1 ? 12 : 0)
                case .divider(let label):
                    SinceDivider(label: label).padding(.bottom, i < sections.count - 1 ? 8 : 0)
                }
            }
        }
    }

    /// `dimmed`: events from before the last done, shown on request; the "earlier events" row itself stays as is.
    private func rows(_ list: [TimelineRow], width: CGFloat, dimmed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, row in
                let isLast = i == list.count - 1
                switch row {
                case .event(let e) where e.kind == .comment:
                    CommentRow(event: e, time: format.clock(e.at), timeWidth: width, isLast: isLast, isOwn: isOwn(e, viewer: timeline.viewer))
                        .opacity(dimmed ? 0.5 : 1)
                case .event(let e):
                    EventRow(event: e, time: format.clock(e.at), timeWidth: width, isLast: isLast, isOwn: isOwn(e, viewer: timeline.viewer))
                        .opacity(dimmed ? 0.5 : 1)
                case .own(let line):
                    OwnRow(line: line, time: format.clock(line.last.at), timeWidth: width, isLast: isLast).opacity(dimmed ? 0.5 : 1)
                case .earlier(_, let label):
                    EarlierRow(label: label, isLast: isLast).onTapGesture(perform: onToggleEarlier)
                }
            }
        }
    }
}

struct SinceDivider: View {
    let label: String
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 8) {
            Text(label.uppercased()).font(.system(size: 11, weight: .medium)).tracking(0.44).foregroundStyle(p.t2).fixedSize()
            Rectangle().fill(p.line).frame(height: 1)
        }
    }
}

/// The left column: the icon, then the rail down to the next row.
private struct Node<Glyph: View>: View {
    let isLast: Bool
    @ViewBuilder let glyph: Glyph
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 0) {
            glyph
            if !isLast { Rectangle().fill(p.line).frame(width: 1).frame(maxHeight: .infinity) }
        }
        .frame(width: 22)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct TimeLabel: View {
    let text: String
    let width: CGFloat
    @Environment(\.palette) private var p
    var body: some View {
        Text(text).font(.system(size: 12)).monospacedDigit().foregroundStyle(p.t2).lineLimit(1).fixedSize()
            .frame(minWidth: width, alignment: .trailing).padding(.top, 3)
    }
}

/// A line such as "mkral pushed 2 commits", actor first.
struct EventRow: View {
    let event: TimelineEvent
    let time: String
    let timeWidth: CGFloat
    let isLast: Bool
    /// The viewer's own event: worded "You".
    var isOwn = false
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Node(isLast: isLast) { EventIcon(glyph: .of(event.kind)) }
            VStack(alignment: .leading, spacing: 5) {
                sentence.font(.system(size: 13)).foregroundStyle(p.t2).fixedSize(horizontal: false, vertical: true)
                if let body = event.body, !body.isEmpty { Bubble(text: body) }
            }
            .padding(.top, 2)
            .padding(.bottom, isLast ? 0 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            TimeLabel(text: time, width: timeWidth)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var actor: Text { Text(isOwn ? "You" : event.actor).fontWeight(.medium).foregroundColor(p.t1) }
    private var hasActor: Bool { !event.actor.isEmpty && event.actor != "ghost" }
    private func code(_ s: String) -> Text { Text(s).font(.system(size: 12, design: .monospaced)) }

    private var sentence: Text {
        let d = event.detail ?? ""
        switch event.kind {
        case .ciFailed, .ciPassed:
            let what = event.kind == .ciFailed ? "CI failed" : "CI passed"
            let tail = d.isEmpty ? Text("") : Text(" \(code(d))")
            return hasActor ? Text("\(actor) \(what)\(tail)") : Text("\(what)\(tail)")
        case .pushed:
            if d.lowercased().hasPrefix("force") { return Text("\(actor) force-pushed") }
            return Text("\(actor) pushed \(d.isEmpty ? "commits" : d)")
        case .reviewRequested:
            if d.isEmpty { return Text("\(actor) requested a review") }
            return Text("\(actor) asked \(d) for review")
        case .approved: return Text("\(actor) approved")
        case .changesRequested: return Text("\(actor) requested changes")
        case .merged: return Text("\(actor) merged")
        case .closed: return Text("\(actor) closed")
        case .reopened: return Text("\(actor) reopened")
        case .readyForReview: return Text("\(actor) marked it ready for review")
        case .comment: return Text("\(actor) commented")
        }
    }
}

/// "name commented" above a bubble, with the avatar on the rail.
struct CommentRow: View {
    let event: TimelineEvent
    let time: String
    let timeWidth: CGFloat
    let isLast: Bool
    /// The viewer's own comment: "You commented".
    var isOwn = false
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Node(isLast: isLast) { Avatar(login: event.actor) }
            VStack(alignment: .leading, spacing: 0) {
                Text("\(Text(isOwn ? "You" : event.actor).fontWeight(.medium).foregroundColor(p.t1)) commented")
                    .font(.system(size: 13)).foregroundStyle(p.t2)
                    .padding(.top, 2).padding(.bottom, 5)
                Bubble(text: event.body ?? "")
            }
            .padding(.bottom, isLast ? 0 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            TimeLabel(text: time, width: timeWidth)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The viewer's own events as one quiet line ("You commented · 3"): a small hollow dot on the rail instead of an
/// avatar or icon, smaller secondary text, no bubble. The time is that of the last event.
struct OwnRow: View {
    let line: OwnLine
    let time: String
    let timeWidth: CGFloat
    let isLast: Bool
    @Environment(\.palette) private var p

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Node(isLast: isLast) {
                Circle().strokeBorder(p.grey.opacity(0.9), lineWidth: 1).frame(width: 7, height: 7)
                    .frame(width: 22, height: 16)
            }
            Text(line.text).font(.system(size: 12)).foregroundStyle(p.t2.opacity(0.72)).lineLimit(1)
                .padding(.top, 1)
                .padding(.bottom, isLast ? 0 : 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(time).font(.system(size: 11)).monospacedDigit().foregroundStyle(p.t2.opacity(0.72)).lineLimit(1).fixedSize()
                .frame(minWidth: timeWidth, alignment: .trailing).padding(.top, 1.5)
        }
        .fixedSize(horizontal: false, vertical: true)
        .help(line.events.count > 1 ? "\(line.events.count) of your own events" : "Your own event")
    }
}

/// A comment body, rendered as Markdown, capped at about 12 lines with a "Show more" link.
struct Bubble: View {
    let text: String
    @Environment(\.palette) private var p

    var body: some View {
        CappedHeight(cap: Self.maxHeight) {
            MarkdownView(source: text)
                .foregroundStyle(p.t1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7).padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(p.bub))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(p.bubline, lineWidth: 1))
    }

    /// About 12 lines of 13 pt text; long comments (bot reports, pasted code) fade out there.
    static let maxHeight: CGFloat = 212
}

/// The model's sentence about a long thread: the sparkle on the rail, a small "AI summary" caption, the sentence.
struct AISummaryRow: View {
    let text: String
    let isLast: Bool
    @Environment(\.palette) private var p
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Node(isLast: isLast) { EventIcon(glyph: .sparkle) }
            VStack(alignment: .leading, spacing: 2) {
                Text("AI SUMMARY").font(.system(size: 11, weight: .medium)).tracking(0.44).foregroundStyle(p.t2).padding(.top, 3)
                Text(text).font(.system(size: 13)).foregroundStyle(p.t1).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, isLast ? 0 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// "N earlier events · Mon 11:02 to today 11:50"; Space or a click shows them.
struct EarlierRow: View {
    let label: String
    let isLast: Bool
    @Environment(\.palette) private var p
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Node(isLast: isLast) { EventIcon(glyph: .more) }
            Text(label).font(.system(size: 13)).foregroundStyle(p.t2)
                .padding(.top, 2).padding(.bottom, isLast ? 0 : 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
    }
}

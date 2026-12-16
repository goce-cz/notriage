import SwiftUI
import NotriageCore

/// Draws a comment body (GitHub-flavoured Markdown) compactly inside a bubble. Block structure comes
/// from `parseMarkdown` in NotriageCore; inline syntax from Foundation's Markdown parser.
struct MarkdownView: View {
    let source: String
    var body: some View { BlocksView(blocks: MarkdownCache.blocks(source), depth: 0) }
}

/// Parsed bodies, so keyboard navigation does not reparse every bubble on each redraw.
@MainActor enum MarkdownCache {
    private static var cache: [String: [MDBlock]] = [:]
    static func blocks(_ source: String) -> [MDBlock] {
        if let hit = cache[source] { return hit }
        if cache.count > 400 { cache.removeAll() }
        let blocks = parseMarkdown(source)
        cache[source] = blocks
        return blocks
    }
}

/// `--render` draws offscreen with ImageRenderer, which leaves AppKit-backed scroll views blank; code
/// blocks and tables are clipped instead of scrolling there.
enum RenderMode {
    static let offscreen = CommandLine.arguments.contains("--render")
    /// `--render ... --expand-bubbles` draws capped comments expanded, to check the "Show less" state.
    static let expandBubbles = offscreen && CommandLine.arguments.contains("--expand-bubbles")
}

enum MarkdownMetrics {
    static let fontSize: CGFloat = 13
    static let codeSize: CGFloat = 11.5
    static let blockSpacing: CGFloat = 6
}

private struct BlocksView: View {
    let blocks: [MDBlock]
    let depth: Int
    var body: some View {
        VStack(alignment: .leading, spacing: MarkdownMetrics.blockSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block, depth: depth)
            }
        }
    }
}

private struct BlockView: View {
    let block: MDBlock
    let depth: Int
    @Environment(\.palette) private var p

    var body: some View {
        switch block {
        case .paragraph(let text):
            InlineText(source: text)
        case .heading(let level, let text):
            InlineText(source: text, size: level == 1 ? 14.5 : level == 2 ? 14 : MarkdownMetrics.fontSize, weight: .semibold)
                .padding(.top, 1)
        case .code(let language, let text):
            CodeBlock(language: language, text: text)
        case .quote(let blocks):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill(p.quotebar).frame(width: 2.5)
                BlocksView(blocks: blocks, depth: depth).foregroundStyle(p.t2)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list(let list):
            ListBlock(list: list, depth: depth)
        case .table(let table):
            TableBlock(table: table)
        case .rule:
            Rectangle().fill(p.bubline).frame(height: 1).padding(.vertical, 2)
        }
    }
}

/// One run of inline Markdown: emphasis, strikethrough, code spans and links.
struct InlineText: View {
    let source: String
    var size: CGFloat = MarkdownMetrics.fontSize
    var weight: Font.Weight = .regular
    @Environment(\.palette) private var p

    var body: some View {
        Text(Self.attributed(source, size: size, palette: p))
            .font(.system(size: size, weight: weight))
            .lineSpacing(1.5)
            .tint(p.acc)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func attributed(_ s: String, size: CGFloat, palette p: Palette) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                           failurePolicy: .returnPartiallyParsedIfPossible)
        guard var a = try? AttributedString(markdown: s, options: opts) else { return AttributedString(s) }
        for run in a.runs {
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                a[run.range].font = .system(size: size - 1, design: .monospaced)
                a[run.range].backgroundColor = p.code
            }
            if intent.contains(.strikethrough) {
                a[run.range].strikethroughStyle = .single
            }
            if run.link != nil {
                a[run.range].foregroundColor = p.acc
            }
        }
        return a
    }
}

/// Monospaced, own background, scrolls sideways instead of wrapping; the language shows quietly.
private struct CodeBlock: View {
    let language: String?
    let text: String
    @Environment(\.palette) private var p

    var body: some View {
        let code = Text(verbatim: text.isEmpty ? " " : text)
            .font(.system(size: MarkdownMetrics.codeSize, design: .monospaced))
            .foregroundStyle(p.t1)
            .lineSpacing(1)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.vertical, 6).padding(.horizontal, 8)
        HorizontalScroller { code }
            .background(RoundedRectangle(cornerRadius: 6).fill(p.code))
            .overlay(alignment: .topTrailing) {
                if let language {
                    Text(language).font(.system(size: 10)).foregroundStyle(p.t2.opacity(0.8))
                        .lineLimit(1).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(p.code))
                }
            }
    }
}

/// A sideways scroller (clipped instead when rendering offscreen).
private struct HorizontalScroller<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        if RenderMode.offscreen {
            ProposedWidth { content }.clipped()
        } else {
            ScrollView(.horizontal, showsIndicators: false) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                // A drag that starts here is not the card's (see EntrySlot): a child gesture wins over the parent's.
                // It does nothing itself; clicks (no movement) still reach the entry, scrolling is wheel events.
                .gesture(DragGesture(minimumDistance: SlideAxis.minimumDrag))
        }
    }
}

/// Takes the proposed width whatever its content's width, and the content's height; content is
/// placed at the leading edge at its ideal size (so a wide child overflows instead of widening the parent).
private struct ProposedWidth: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let child = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: proposal.width ?? child.width, height: child.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .unspecified)
    }
}

private struct ListBlock: View {
    let list: MDList
    let depth: Int
    @Environment(\.palette) private var p

    /// Ordered markers share one width so the item texts line up.
    private var markerWidth: CGFloat {
        if list.items.contains(where: { $0.checked != nil }) { return 14 }
        guard list.ordered else { return 9 }
        let widest = "\(list.start + list.items.count - 1)."
        return ceil((widest as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: MarkdownMetrics.fontSize, weight: .regular)]).width) + 1
    }

    var body: some View {
        let width = markerWidth
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { i, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    marker(item, number: list.start + i).frame(width: width, alignment: list.ordered && item.checked == nil ? .trailing : .center)
                    BlocksView(blocks: item.blocks.isEmpty ? [.paragraph(" ")] : item.blocks, depth: depth + 1)
                }
            }
        }
        .padding(.leading, depth == 0 ? 2 : 0)
    }

    @ViewBuilder private func marker(_ item: MDListItem, number: Int) -> some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: 11.5))
                .foregroundStyle(checked ? p.acc : p.t2)
        } else if list.ordered {
            Text("\(number).").font(.system(size: MarkdownMetrics.fontSize)).monospacedDigit().foregroundStyle(p.t2)
        } else {
            Text(depth == 0 ? "•" : "◦").font(.system(size: MarkdownMetrics.fontSize, weight: .semibold)).foregroundStyle(p.t2)
        }
    }
}

/// A simple grid: bold header, a rule, rows; one line per cell, scrolling sideways when wide.
private struct TableBlock: View {
    let table: MDTable
    @Environment(\.palette) private var p

    private var columns: Int { max(table.header.count, table.rows.map(\.count).max() ?? 0) }

    private func alignment(_ column: Int) -> HorizontalAlignment {
        guard column < table.alignments.count else { return .leading }
        switch table.alignments[column] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var body: some View {
        HorizontalScroller {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                GridRow {
                    ForEach(0..<columns, id: \.self) { c in
                        cell(c < table.header.count ? table.header[c] : "", bold: true).gridColumnAlignment(alignment(c))
                    }
                }
                Rectangle().fill(p.bubline).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { c in cell(c < row.count ? row[c] : "", bold: false) }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func cell(_ text: String, bold: Bool) -> some View {
        Text(InlineText.attributed(text, size: 12, palette: p))
            .font(.system(size: 12, weight: bold ? .semibold : .regular))
            .tint(p.acc)
            .lineLimit(1)
            .fixedSize()
    }
}

// MARK: - Height cap

/// Caps its content at `cap` points with a fade and a "Show more" link; expanded, shows everything
/// with a "Show less" link under it. Content only a little taller than the cap is shown whole.
struct CappedHeight<Content: View>: View {
    var cap: CGFloat = 212
    @ViewBuilder let content: Content
    private let expanded = State(initialValue: RenderMode.expandBubbles)
    @Environment(\.palette) private var p

    var body: some View {
        CappedLayout(cap: cap, slack: 30, expanded: expanded.wrappedValue) {
            content
            VStack(spacing: 0) {
                LinearGradient(colors: [p.bub.opacity(0), p.bub], startPoint: .top, endPoint: .bottom).frame(height: 30)
                toggle("Show more", chevron: "chevron.down").frame(maxWidth: .infinity, alignment: .leading).background(p.bub)
            }
            toggle("Show less", chevron: "chevron.up").frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        }
        .clipped()
    }

    private func toggle(_ label: String, chevron: String) -> some View {
        Button {
            expanded.wrappedValue.toggle()
        } label: {
            HStack(spacing: 3) {
                Text(label)
                Image(systemName: chevron).font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(p.acc)
            .padding(.top, 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Subviews: content, the collapsed footer (fade + "Show more"), the expanded footer ("Show less").
/// A layout rather than measured state, so the cap also applies in a single offscreen render pass.
private struct CappedLayout: Layout {
    var cap: CGFloat
    var slack: CGFloat
    var expanded: Bool

    private func measure(_ subviews: Subviews, width: CGFloat?) -> (content: CGFloat, overflow: Bool) {
        let h = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        return (h, h > cap + slack)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let width = proposal.width ?? ideal.width
        let (h, overflow) = measure(subviews, width: proposal.width)
        guard overflow else { return CGSize(width: width, height: h) }
        if expanded {
            return CGSize(width: width, height: h + subviews[2].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        }
        return CGSize(width: width, height: cap)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let (h, overflow) = measure(subviews, width: bounds.width)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: width)
        let hidden = CGPoint(x: bounds.minX, y: bounds.maxY + 10_000)
        if overflow && !expanded {
            let fh = subviews[1].sizeThatFits(width).height
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY - fh), anchor: .topLeading, proposal: width)
        } else {
            subviews[1].place(at: hidden, anchor: .topLeading, proposal: width)
        }
        if overflow && expanded {
            subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + h), anchor: .topLeading, proposal: width)
        } else {
            subviews[2].place(at: hidden, anchor: .topLeading, proposal: width)
        }
    }
}

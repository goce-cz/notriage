import Foundation

// Comment bodies are GitHub-flavoured Markdown. This file holds the pure parts:
//   - `cleanMarkdownBody`: what the fetcher stores in `TimelineEvent.body` (HTML comments gone,
//     <details> folded to their summary, blank runs collapsed, cut at a block boundary);
//   - `parseMarkdown`: a light block-level parser producing `MDBlock`s for the app to draw;
//   - `inlineMarkdown`: rewrites what Foundation's inline Markdown parser does not handle
//     (images, inline HTML, bare URLs) into syntax it does.
// Inline syntax itself (emphasis, code spans, links) is left to `AttributedString(markdown:)`.

// MARK: - Cleanup and truncation

/// Characters and lines kept of a long body.
public let markdownBodyCharacterLimit = 1200
public let markdownBodyLineLimit = 25

/// The Markdown body to store and show: line endings normalised, HTML comments removed,
/// `<details>` blocks folded to a "▸ summary" line, trailing spaces and runs of blank lines (outside
/// code fences) removed, trimmed. Bodies longer than `maxCharacters` or `maxLines` are cut at a block
/// boundary where one is near, an open code fence is closed, and a "…" line is appended.
/// Nil when nothing is left.
public func cleanMarkdownBody(_ text: String?, maxCharacters: Int = markdownBodyCharacterLimit,
                              maxLines: Int = markdownBodyLineLimit) -> String? {
    guard let text else { return nil }
    var s = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    s = stripHTMLComments(s)
    s = foldDetails(s)

    // Line pass: trailing whitespace, blank runs; fences are left alone.
    var lines: [String] = []
    var fence: Fence?
    var lastBlank = true // drops leading blank lines
    for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
        var line = String(raw)
        if let open = fence {
            lines.append(line)
            if open.closes(line) { fence = nil }
            lastBlank = false
            continue
        }
        if let open = Fence(opening: line) { fence = open }
        line = line.replacingOccurrences(of: "[ \\t]+$", with: "", options: .regularExpression)
        let blank = line.isEmpty
        if blank && lastBlank { continue }
        lines.append(line)
        lastBlank = blank
    }
    while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
    guard !lines.isEmpty else { return nil }

    let total = lines.reduce(0) { $0 + $1.count + 1 } - 1
    if total <= maxCharacters && lines.count <= maxLines { return lines.joined(separator: "\n") }
    return truncateMarkdownLines(lines, maxCharacters: maxCharacters, maxLines: maxLines)
}

/// Cuts already cleaned lines; see `cleanMarkdownBody`.
private func truncateMarkdownLines(_ lines: [String], maxCharacters: Int, maxLines: Int) -> String {
    // How many whole lines fit, and where block boundaries are.
    var fit = 0, used = 0
    var fenceAfter: [Fence?] = []      // the fence open after line i
    var boundaries: [Int] = []         // line counts n such that lines[0..<n] ends a block
    var fence: Fence?
    for (i, line) in lines.enumerated() {
        let cost = line.count + (i == 0 ? 0 : 1)
        if fit == i, used + cost <= maxCharacters, i < maxLines { fit = i + 1; used += cost }
        if let open = fence {
            if open.closes(line) { fence = nil; boundaries.append(i + 1) }
        } else if let open = Fence(opening: line) {
            fence = open
            boundaries.append(i) // just before a fence
        } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
            boundaries.append(i)
        }
        fenceAfter.append(fence)
    }

    var kept: [String]
    if fit == 0 {
        // The first line alone is too long: cut it at a word boundary.
        kept = [cutLine(lines[0], to: maxCharacters)]
    } else {
        // Prefer the last block boundary within the fitting lines, unless it throws away more than half.
        let best = boundaries.filter { $0 <= fit && $0 > 0 }.max() ?? 0
        let charsAt = { (n: Int) in lines[0..<n].reduce(0) { $0 + $1.count + 1 } }
        let n = best > 0 && (charsAt(best) * 2 >= used || best * 2 >= fit) ? best : fit
        kept = Array(lines[0..<n])
        if n == fit, n < lines.count, fenceAfter[n - 1] == nil, used + 1 < maxCharacters - 40,
           !lines[n].trimmingCharacters(in: .whitespaces).isEmpty, n < maxLines {
            // The next line would not fit whole; keep its start when there is room for a useful part.
            let room = maxCharacters - used - 1
            if room >= 40 { kept.append(cutLine(lines[n], to: room)) }
        }
        if let open = fenceAfter[n - 1] { kept.append(open.closing) }
    }
    while let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty { kept.removeLast() }
    return (kept + ["", "…"]).joined(separator: "\n")
}

/// The start of `line`, at most `limit` characters, ending at a space when one is near.
private func cutLine(_ line: String, to limit: Int) -> String {
    var cut = String(line.prefix(max(1, limit)))
    if let space = cut.lastIndex(of: " "), cut.distance(from: space, to: cut.endIndex) < 60, space > cut.startIndex {
        cut = String(cut[..<space])
    }
    return cut.trimmingCharacters(in: .whitespaces) + " …"
}

/// Removes `<!-- ... -->` outside code; an unterminated comment runs to the end.
func stripHTMLComments(_ s: String) -> String {
    guard s.contains("<!--") else { return s }
    var out = ""
    var fence: Fence?
    var inComment = false
    for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
        var line = Substring(raw)
        if !inComment, let open = fence {
            out += line + "\n"
            if open.closes(String(line)) { fence = nil }
            continue
        }
        if !inComment, let open = Fence(opening: String(line)) {
            fence = open
            out += line + "\n"
            continue
        }
        var kept = ""
        var hadComment = inComment
        while !line.isEmpty {
            if inComment {
                guard let end = line.range(of: "-->") else { line = ""; break }
                line = line[end.upperBound...]
                inComment = false
            } else if let start = line.range(of: "<!--") {
                kept += line[..<start.lowerBound]
                line = line[start.upperBound...]
                inComment = true
                hadComment = true
            } else {
                kept += line
                line = ""
            }
        }
        // A line that held only a comment goes away entirely.
        if hadComment && kept.trimmingCharacters(in: .whitespaces).isEmpty { continue }
        out += kept + "\n"
    }
    if out.hasSuffix("\n") { out.removeLast() }
    return out
}

/// `<details>…<summary>S</summary>…</details>` becomes "▸ **S**": the content is collapsed on
/// GitHub too. Outside code fences only; nested details go with their parent.
func foldDetails(_ input: String) -> String {
    guard input.range(of: "<details", options: .caseInsensitive) != nil else { return input }
    let s = input
    var out: [String] = []
    var fence: Fence?
    var depth = 0
    var summary: String?
    var pending = "" // text of the details block, to find the summary in
    for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = String(raw)
        if depth == 0, let open = fence {
            out.append(line)
            if open.closes(line) { fence = nil }
            continue
        }
        if depth == 0, let open = Fence(opening: line) { fence = open; out.append(line); continue }
        // Details opened and closed on one line (bots put them in table cells) fold in place.
        var folded = line
        while depth == 0, let r = folded.range(of: "<details\\b[^>]*>(?:(?!<details).)*?</details>", options: [.regularExpression, .caseInsensitive]) {
            folded.replaceSubrange(r, with: "▸ **\(summaryText(String(folded[r])) ?? "Details")**")
        }
        var rest = Substring(folded)
        var keep = ""
        while !rest.isEmpty {
            if depth == 0 {
                guard let start = rest.range(of: "<details", options: .caseInsensitive) else { keep += rest; rest = ""; break }
                keep += rest[..<start.lowerBound]
                rest = rest[start.upperBound...]
                depth = 1; pending = ""; summary = nil
            } else {
                let open = rest.range(of: "<details", options: .caseInsensitive)
                let close = rest.range(of: "</details>", options: .caseInsensitive)
                if let close, open == nil || close.lowerBound < open!.lowerBound {
                    pending += rest[..<close.lowerBound]
                    rest = rest[close.upperBound...]
                    depth -= 1
                    if depth == 0 {
                        let s = summary ?? summaryText(pending) ?? "Details"
                        out.append(contentsOf: [keep.trimmingCharacters(in: .whitespaces).isEmpty ? nil : keep, "▸ **\(s)**"].compactMap { $0 })
                        keep = ""
                        out.append("")
                    }
                } else if let open {
                    pending += rest[..<open.upperBound]
                    rest = rest[open.upperBound...]
                    if depth == 1, summary == nil { summary = summaryText(pending) }
                    depth += 1
                } else {
                    pending += rest + "\n"
                    rest = ""
                }
            }
        }
        if depth == 0 {
            if !keep.trimmingCharacters(in: .whitespaces).isEmpty || line.trimmingCharacters(in: .whitespaces).isEmpty { out.append(keep) }
        } else if !keep.trimmingCharacters(in: .whitespaces).isEmpty {
            out.append(keep)
        }
    }
    if depth > 0 { // unterminated: fold what there is
        out.append("▸ **\(summary ?? summaryText(pending) ?? "Details")**")
    }
    return out.joined(separator: "\n")
}

private func summaryText(_ html: String) -> String? {
    guard let r = html.range(of: "<summary[^>]*>([\\s\\S]*?)</summary>", options: [.regularExpression, .caseInsensitive]) else { return nil }
    var inner = String(html[r])
    inner = inner.replacingOccurrences(of: "</?summary[^>]*>", with: "", options: [.regularExpression, .caseInsensitive])
    inner = inner.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    inner = inner.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
        .replacingOccurrences(of: "**", with: "")
    return inner.isEmpty ? nil : inner
}

/// A fenced code block's opening line: up to three spaces, then three or more ` or ~.
struct Fence: Equatable {
    var char: Character
    var count: Int
    var indent: Int
    var info: String

    init?(opening line: String) {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        guard let c = rest.first, c == "`" || c == "~" else { return nil }
        let n = rest.prefix { $0 == c }.count
        guard n >= 3 else { return nil }
        let info = rest.dropFirst(n).trimmingCharacters(in: .whitespaces)
        if c == "`" && info.contains("`") { return nil }
        self.char = c; self.count = n; self.indent = indent; self.info = info
    }

    func closes(_ line: String) -> Bool {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return false }
        let rest = line.dropFirst(indent)
        let n = rest.prefix { $0 == char }.count
        return n >= count && rest.dropFirst(n).trimmingCharacters(in: .whitespaces).isEmpty
    }

    var closing: String { String(repeating: " ", count: indent) + String(repeating: String(char), count: count) }
}

// MARK: - Block model

/// One block of a comment. Text fields hold inline Markdown (already passed through `inlineMarkdown`).
public indirect enum MDBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String?, text: String)
    case quote([MDBlock])
    case list(MDList)
    case table(MDTable)
    case rule
}

public struct MDList: Equatable, Sendable {
    public var ordered: Bool
    public var start: Int
    public var items: [MDListItem]
    public init(ordered: Bool, start: Int, items: [MDListItem]) { self.ordered = ordered; self.start = start; self.items = items }
}

public struct MDListItem: Equatable, Sendable {
    /// nil for a plain item, otherwise whether the task box is ticked.
    public var checked: Bool?
    public var blocks: [MDBlock]
    public init(checked: Bool? = nil, blocks: [MDBlock]) { self.checked = checked; self.blocks = blocks }
}

public enum MDAlignment: Equatable, Sendable { case leading, center, trailing }

public struct MDTable: Equatable, Sendable {
    public var header: [String]
    public var alignments: [MDAlignment]
    public var rows: [[String]]
    public init(header: [String], alignments: [MDAlignment], rows: [[String]]) { self.header = header; self.alignments = alignments; self.rows = rows }
}

// MARK: - Block parser

/// Parses Markdown into blocks. Covers paragraphs, ATX and setext headings, fenced and indented
/// code, block quotes (nested, with lazy continuation), bullet/ordered/task lists (nested by indent),
/// pipe tables and thematic breaks. HTML-only lines that leave nothing visible are dropped.
public func parseMarkdown(_ source: String) -> [MDBlock] {
    let lines = source.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        .map { expandTabs(String($0)) }
    var parser = BlockParser(lines: lines)
    return parser.parse()
}

private func expandTabs(_ line: String) -> String {
    guard line.contains("\t") else { return line }
    var out = ""
    for c in line {
        if c == "\t" { out += String(repeating: " ", count: 4 - out.count % 4) } else { out.append(c) }
    }
    return out
}

private func indentOf(_ line: String) -> Int { line.prefix { $0 == " " }.count }
private func isBlank(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).isEmpty }
private func dedent(_ line: String, _ n: Int) -> String { String(line.dropFirst(min(n, indentOf(line)))) }

private struct ListMarker {
    var ordered: Bool
    var bullet: Character   // '-', '*', '+', or '.' / ')' for ordered
    var number: Int
    var indent: Int         // spaces before the marker
    var contentIndent: Int  // column where the item's content starts
    var content: String
}

private func listMarker(_ line: String) -> ListMarker? {
    let indent = indentOf(line)
    let rest = line.dropFirst(indent)
    guard let first = rest.first else { return nil }
    var markerLen = 0
    var ordered = false
    var bullet: Character = first
    var number = 1
    if first == "-" || first == "*" || first == "+" {
        markerLen = 1
    } else if first.isNumber {
        let digits = rest.prefix { $0.isNumber }
        guard digits.count <= 9, let next = rest.dropFirst(digits.count).first, next == "." || next == ")" else { return nil }
        ordered = true; bullet = next; number = Int(digits) ?? 1
        markerLen = digits.count + 1
    } else {
        return nil
    }
    let after = rest.dropFirst(markerLen)
    if after.isEmpty { return ListMarker(ordered: ordered, bullet: bullet, number: number, indent: indent, contentIndent: indent + markerLen + 1, content: "") }
    guard after.first == " " else { return nil }
    let spaces = after.prefix { $0 == " " }.count
    let pad = spaces > 4 ? 1 : spaces
    return ListMarker(ordered: ordered, bullet: bullet, number: number, indent: indent,
                      contentIndent: indent + markerLen + pad, content: String(after.dropFirst(pad)))
}

private func isRule(_ line: String) -> Bool {
    let t = line.trimmingCharacters(in: .whitespaces)
    guard indentOf(line) <= 3, let c = t.first, c == "-" || c == "*" || c == "_" else { return false }
    let chars = t.filter { $0 != " " }
    return chars.count >= 3 && chars.allSatisfy { $0 == c }
}

private func atxHeading(_ line: String) -> (Int, String)? {
    guard indentOf(line) <= 3 else { return nil }
    let t = line.trimmingCharacters(in: .whitespaces)
    let hashes = t.prefix { $0 == "#" }.count
    guard (1...6).contains(hashes) else { return nil }
    let rest = t.dropFirst(hashes)
    guard rest.isEmpty || rest.first == " " else { return nil }
    var text = rest.trimmingCharacters(in: .whitespaces)
    if let r = text.range(of: "(^|\\s)#+$", options: .regularExpression) { text = String(text[..<r.lowerBound]) }
    return (hashes, text.trimmingCharacters(in: .whitespaces))
}

private func isQuote(_ line: String) -> Bool { indentOf(line) <= 3 && line.trimmingCharacters(in: .whitespaces).hasPrefix(">") }

private func stripQuote(_ line: String) -> String {
    var rest = line.drop { $0 == " " }
    rest = rest.dropFirst() // '>'
    if rest.first == " " { rest = rest.dropFirst() }
    return String(rest)
}

/// Cells of a pipe-table row; `|` inside code spans or escaped as `\|` does not split.
func tableCells(_ line: String) -> [String] {
    var t = line.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("|") { t.removeFirst() }
    if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
    var cells: [String] = []
    var cell = ""
    var inCode = false
    var escaped = false
    for c in t {
        if escaped { cell.append(c == "|" ? "|" : "\\\(c)"); escaped = false; continue }
        if c == "\\" { escaped = true; continue }
        if c == "`" { inCode.toggle() }
        if c == "|" && !inCode { cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = ""; continue }
        cell.append(c)
    }
    if escaped { cell.append("\\") }
    cells.append(cell.trimmingCharacters(in: .whitespaces))
    return cells
}

private func tableDelimiter(_ line: String) -> [MDAlignment]? {
    guard line.contains("-") else { return nil }
    let cells = tableCells(line)
    var result: [MDAlignment] = []
    for cell in cells {
        guard cell.range(of: "^:?-+:?$", options: .regularExpression) != nil else { return nil }
        let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
        result.append(left && right ? .center : right ? .trailing : .leading)
    }
    return result
}

private struct BlockParser {
    var lines: [String]
    var i = 0

    mutating func parse() -> [MDBlock] {
        var blocks: [MDBlock] = []
        var paragraph: [String] = []
        func flush() {
            guard !paragraph.isEmpty else { return }
            let text = inlineMarkdown(paragraph.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            paragraph = []
        }
        while i < lines.count {
            let line = lines[i]
            if isBlank(line) { flush(); i += 1; continue }

            // Setext heading underline.
            if !paragraph.isEmpty, indentOf(line) <= 3 {
                let t = line.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty, t.allSatisfy({ $0 == "=" }) || (t.allSatisfy({ $0 == "-" }) && t.count >= 2) {
                    let text = inlineMarkdown(paragraph.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
                    paragraph = []
                    blocks.append(.heading(level: t.first == "=" ? 1 : 2, text: text))
                    i += 1; continue
                }
            }
            if let fence = Fence(opening: line) {
                flush()
                i += 1
                var code: [String] = []
                while i < lines.count, !fence.closes(lines[i]) { code.append(dedent(lines[i], fence.indent)); i += 1 }
                i += 1 // closing fence (or past the end)
                let lang = fence.info.split(separator: " ").first.map(String.init)
                blocks.append(.code(language: lang?.isEmpty == false ? lang : nil, text: code.joined(separator: "\n")))
                continue
            }
            if paragraph.isEmpty, indentOf(line) >= 4 {
                var code: [String] = []
                while i < lines.count, isBlank(lines[i]) || indentOf(lines[i]) >= 4 { code.append(dedent(lines[i], 4)); i += 1 }
                while let last = code.last, isBlank(last) { code.removeLast() }
                blocks.append(.code(language: nil, text: code.joined(separator: "\n")))
                continue
            }
            if let (level, text) = atxHeading(line) {
                flush(); blocks.append(.heading(level: level, text: inlineMarkdown(text))); i += 1; continue
            }
            if isRule(line) { flush(); blocks.append(.rule); i += 1; continue }
            if isQuote(line) {
                flush()
                var inner: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    if isQuote(l) { inner.append(stripQuote(l)); i += 1; continue }
                    // Lazy continuation of a quoted paragraph.
                    if !isBlank(l), let last = inner.last, !isBlank(last), Fence(opening: l) == nil, listMarker(l) == nil,
                       atxHeading(l) == nil, !isRule(l) {
                        inner.append(l); i += 1; continue
                    }
                    break
                }
                var sub = BlockParser(lines: inner)
                blocks.append(.quote(sub.parse()))
                continue
            }
            if let marker = listMarker(line), paragraph.isEmpty || (!marker.ordered || marker.number == 1) && !marker.content.isEmpty {
                flush()
                blocks.append(.list(parseList(first: marker)))
                continue
            }
            if paragraph.isEmpty, line.contains("|"), i + 1 < lines.count, let aligns = tableDelimiter(lines[i + 1]) {
                let header = tableCells(line)
                if header.count == aligns.count || header.count > 1 {
                    i += 2
                    var rows: [[String]] = []
                    while i < lines.count, !isBlank(lines[i]), lines[i].contains("|") {
                        rows.append(tableCells(lines[i]).map(inlineMarkdown)); i += 1
                    }
                    blocks.append(.table(MDTable(header: header.map(inlineMarkdown), alignments: aligns, rows: rows)))
                    continue
                }
            }
            paragraph.append(line)
            i += 1
        }
        flush()
        return blocks
    }

    /// A list starting at the current line; consumes its items.
    mutating func parseList(first: ListMarker) -> MDList {
        var items: [MDListItem] = []
        var marker = first
        while true {
            var content: [String] = [marker.content]
            i += 1
            while i < lines.count {
                let l = lines[i]
                if isBlank(l) {
                    // A blank line continues the item only when indented content follows.
                    var j = i
                    while j < lines.count, isBlank(lines[j]) { j += 1 }
                    if j < lines.count, indentOf(lines[j]) >= marker.contentIndent {
                        content.append(contentsOf: Array(repeating: "", count: j - i)); i = j; continue
                    }
                    break
                }
                let ind = indentOf(l)
                if ind >= marker.contentIndent { content.append(dedent(l, marker.contentIndent)); i += 1; continue }
                if let m = listMarker(l) {
                    // A deeper marker short of the content column still nests (two-space indents under "1. ").
                    if m.indent > marker.indent { content.append(dedent(l, min(ind, marker.contentIndent))); i += 1; continue }
                    break
                }
                // Lazy continuation of the item's paragraph.
                if let last = content.last, !isBlank(last), Fence(opening: l) == nil, !isQuote(l), atxHeading(l) == nil, !isRule(l) {
                    content.append(l.trimmingCharacters(in: .whitespaces)); i += 1; continue
                }
                break
            }
            var checked: Bool?
            if let head = content.first, head.count >= 3, head.hasPrefix("["), Array(head)[2] == "]",
               head.count == 3 || Array(head)[3] == " " {
                let box = Array(head)[1]
                if box == " " || box == "x" || box == "X" {
                    checked = box != " "
                    content[0] = String(head.dropFirst(head.count == 3 ? 3 : 4))
                }
            }
            var sub = BlockParser(lines: content)
            items.append(MDListItem(checked: checked, blocks: sub.parse()))

            // Next item of the same list: same kind of marker, not indented past this one.
            var j = i
            while j < lines.count, isBlank(lines[j]) { j += 1 }
            guard j < lines.count, let next = listMarker(lines[j]), next.ordered == first.ordered, next.bullet == first.bullet,
                  next.indent < marker.contentIndent, !isRule(lines[j]) else { break }
            i = j
            marker = next
        }
        return MDList(ordered: first.ordered, start: first.number, items: items)
    }
}

// MARK: - Inline rewriting

/// Rewrites inline syntax Foundation's Markdown parser does not render into syntax it does:
/// images become a quiet "[image: alt]" link, inline HTML tags are converted (`<b>`, `<a href>`,
/// `<code>`, `<br>`, `<img>`) or dropped, and bare http(s) URLs become autolinks. Code spans are
/// left untouched.
public func inlineMarkdown(_ text: String) -> String {
    // Split into code spans and the rest.
    var out = ""
    var rest = Substring(text)
    while let open = rest.firstIndex(of: "`") {
        let ticks = rest[open...].prefix { $0 == "`" }
        let afterOpen = rest.index(open, offsetBy: ticks.count)
        guard let close = rest[afterOpen...].range(of: String(ticks)) else { break }
        out += rewriteInline(String(rest[..<open]))
        out += rest[open..<close.upperBound]
        rest = rest[close.upperBound...]
    }
    out += rewriteInline(String(rest))
    return out
}

private func rewriteInline(_ s: String) -> String {
    guard !s.isEmpty else { return s }
    var t = s
    func re(_ pattern: String, _ template: String, _ opts: NSString.CompareOptions = [.regularExpression, .caseInsensitive]) {
        t = t.replacingOccurrences(of: pattern, with: template, options: opts)
    }
    if t.contains("<") {
        re("<br\\s*/?>", "\n")
        // <img alt="x" src="y"> in either attribute order.
        t = replaceMatches(in: t, pattern: "<img\\b[^>]*>") { tag in
            let src = attribute("src", in: tag) ?? ""
            let alt = attribute("alt", in: tag) ?? ""
            return imageLink(alt: alt, url: src)
        }
        t = replaceMatches(in: t, pattern: "<a\\b[^>]*>([\\s\\S]*?)</a>") { tag in
            guard let href = attribute("href", in: tag) else { return tag.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression) }
            let inner = tag.replacingOccurrences(of: "^<a\\b[^>]*>|</a>$", with: "", options: [.regularExpression, .caseInsensitive])
            let label = inner.trimmingCharacters(in: .whitespaces)
            return label.isEmpty ? "" : "[\(label)](\(href))"
        }
        re("</?(b|strong)>", "**")
        re("</?(i|em)>", "*")
        re("</?(s|del|strike)>", "~~")
        re("</?(code|kbd|tt)>", "`")
        // Any other tag goes; text between tags stays.
        re("</?[a-zA-Z][a-zA-Z0-9-]*(\\s[^<>]*)?/?>", "")
    }
    if t.contains("![") {
        // Linked image: [![alt](img)](link) → one link to the target.
        t = replaceMatches(in: t, pattern: "\\[!\\[([^\\]]*)\\]\\(([^)\\s]*)[^)]*\\)\\]\\(([^)\\s]*)[^)]*\\)") { m in
            let parts = captureGroups(m, "\\[!\\[([^\\]]*)\\]\\(([^)\\s]*)[^)]*\\)\\]\\(([^)\\s]*)[^)]*\\)")
            return imageLink(alt: parts[0], url: parts[2])
        }
        t = replaceMatches(in: t, pattern: "!\\[([^\\]]*)\\]\\(([^)\\s]*)[^)]*\\)") { m in
            let parts = captureGroups(m, "!\\[([^\\]]*)\\]\\(([^)\\s]*)[^)]*\\)")
            return imageLink(alt: parts[0], url: parts[1])
        }
    }
    if t.contains("http") {
        // Bare URLs: not already in a link target, link text or autolink.
        t = replaceMatches(in: t, pattern: "(?<![(<\\[\"'=/])\\bhttps?://[^\\s<>()\\[\\]]*[^\\s<>()\\[\\].,;:!?'\"*_~]") { "<\($0)>" }
    }
    return t
}

private func imageLink(alt: String, url: String) -> String {
    let label = alt.trimmingCharacters(in: .whitespaces)
    let text = "\\[image\(label.isEmpty ? "" : ": \(label.replacingOccurrences(of: "]", with: ""))")\\]"
    return url.isEmpty ? text : "[\(text)](\(url))"
}

private func attribute(_ name: String, in tag: String) -> String? {
    let pattern = "\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
          let m = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
    for g in 2...4 {
        if let r = Range(m.range(at: g), in: tag) { return String(tag[r]) }
    }
    return nil
}

private func captureGroups(_ s: String, _ pattern: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return [] }
    return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
}

private func replaceMatches(in s: String, pattern: String, _ transform: (String) -> String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return s }
    let matches = regex.matches(in: s, range: NSRange(s.startIndex..., in: s))
    guard !matches.isEmpty else { return s }
    var out = ""
    var last = s.startIndex
    for m in matches {
        guard let r = Range(m.range, in: s) else { continue }
        out += s[last..<r.lowerBound]
        out += transform(String(s[r]))
        last = r.upperBound
    }
    out += s[last...]
    return out
}

import Foundation
import Testing
@testable import NotriageCore

// MARK: - cleanMarkdownBody

@Suite struct CleanMarkdownBodyTests {
    @Test func nilAndEmpty() {
        #expect(cleanMarkdownBody(nil) == nil)
        #expect(cleanMarkdownBody("  \n\n \r\n") == nil)
        #expect(cleanMarkdownBody("<!-- only a comment -->") == nil)
    }

    @Test func keepsMarkdownAndTrims() {
        let body = "\n\nHello **world**, see `code`.  \r\n\r\n\r\n\r\n- a\n- b\n\n"
        #expect(cleanMarkdownBody(body) == "Hello **world**, see `code`.\n\n- a\n- b")
    }

    @Test func blankRunsInsideFencesAreKept() {
        let body = "```\na\n\n\n\nb   \n```"
        #expect(cleanMarkdownBody(body) == body)
    }

    @Test func stripsHTMLComments() {
        let body = "<!-- bot: meta -->\nDeploy ready <!-- inline --> now.\n<!--\nmulti\nline\n-->\nDone."
        #expect(cleanMarkdownBody(body) == "Deploy ready  now.\nDone.")
    }

    @Test func unterminatedCommentRunsToTheEnd() {
        #expect(cleanMarkdownBody("Keep\n<!-- open\nhidden") == "Keep")
    }

    @Test func commentsInsideCodeAreKept() {
        let body = "```html\n<!-- keep me -->\n```"
        #expect(cleanMarkdownBody(body) == body)
    }

    @Test func foldsDetailsToSummary() {
        let body = "Preview ready.\n\n<details>\n<summary>Build log</summary>\n\nlots\nof\nlines\n</details>\n\nBye"
        #expect(cleanMarkdownBody(body) == "Preview ready.\n\n▸ **Build log**\n\nBye")
    }

    @Test func foldsNestedAndInlineDetails() {
        let body = "<details><summary><b>Outer</b></summary><details><summary>Inner</summary>x</details></details>\nAfter"
        #expect(cleanMarkdownBody(body) == "▸ **Outer**\nAfter")
    }

    @Test func foldsDetailsInsideATableCell() {
        let body = "| a | b |\n|---|---|\n| QR | <details><summary> Toggle QR </summary><br />![QR](https://x)</details> |\n| c | d |"
        #expect(cleanMarkdownBody(body) == "| a | b |\n|---|---|\n| QR | ▸ **Toggle QR** |\n| c | d |")
    }

    @Test func shortBodiesAreNotCut() {
        let body = String(repeating: "word ", count: 200).trimmingCharacters(in: .whitespaces) // 999 chars
        #expect(cleanMarkdownBody(body) == body)
    }

    @Test func cutsAtBlockBoundary() {
        let para = String(repeating: "x", count: 300)
        let body = [para, para, para, para, para].joined(separator: "\n\n") // ~1508 chars
        let cut = cleanMarkdownBody(body)!
        #expect(cut == [para, para, para, "…"].joined(separator: "\n\n"))
        #expect(cut.count <= markdownBodyCharacterLimit + 5)
    }

    @Test func cutsByLineCount() {
        let body = (1...40).map { "line \($0)" }.joined(separator: "\n")
        let cut = cleanMarkdownBody(body)!
        let lines = cut.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.first == "line 1")
        #expect(lines.last == "…")
        #expect(lines.count <= markdownBodyLineLimit + 2)
    }

    @Test func closesAnOpenFence() {
        let code = (1...60).map { "let v\($0) = \($0)" }.joined(separator: "\n")
        let body = "Look:\n```swift\n" + code + "\n```\nend"
        let cut = cleanMarkdownBody(body)!
        let lines = cut.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines[0] == "Look:")
        #expect(lines[1] == "```swift")
        #expect(Array(lines.suffix(3)) == ["```", "", "…"])
        // The result parses with the code block intact and closed.
        let blocks = parseMarkdown(cut)
        #expect(blocks.count == 3)
        if case .code(let lang, let text) = blocks[1] {
            #expect(lang == "swift")
            #expect(text.hasPrefix("let v1 = 1"))
        } else {
            Issue.record("expected a code block, got \(blocks[1])")
        }
    }

    @Test func prefersBoundaryBeforeAFence() {
        let intro = String(repeating: "intro ", count: 150) // 900 chars
        let code = (1...10).map { "line \($0) of a fairly long code listing here" }.joined(separator: "\n")
        let cut = cleanMarkdownBody(intro + "\n```\n" + code + "\n```")!
        #expect(cut == intro.trimmingCharacters(in: .whitespaces) + "\n\n…")
    }

    @Test func oneHugeLineIsCutAtAWord() {
        let body = String(repeating: "lorem ipsum ", count: 200)
        let cut = cleanMarkdownBody(body)!
        #expect(cut.count < markdownBodyCharacterLimit + 10)
        #expect(cut.hasSuffix("…"))
        #expect(!cut.contains("ipsu …"))
    }
}

// MARK: - parseMarkdown

@Suite struct ParseMarkdownTests {
    @Test func paragraphsKeepLineBreaks() {
        #expect(parseMarkdown("one\ntwo\n\nthree") == [.paragraph("one\ntwo"), .paragraph("three")])
    }

    @Test func headings() {
        #expect(parseMarkdown("# Title #\n## Sub\n#nope") == [.heading(level: 1, text: "Title"), .heading(level: 2, text: "Sub"), .paragraph("#nope")])
        #expect(parseMarkdown("Setext\n===\nTwo\n---") == [.heading(level: 1, text: "Setext"), .heading(level: 2, text: "Two")])
    }

    @Test func fencedCode() {
        let md = "Before\n```ts title=x\nconst a = 1;\n\n  if (a) {}\n```\nAfter"
        #expect(parseMarkdown(md) == [.paragraph("Before"), .code(language: "ts", text: "const a = 1;\n\n  if (a) {}"), .paragraph("After")])
        #expect(parseMarkdown("~~~~\n```\n~~~~") == [.code(language: nil, text: "```")])
        #expect(parseMarkdown("```\nunclosed") == [.code(language: nil, text: "unclosed")])
    }

    @Test func indentedCode() {
        #expect(parseMarkdown("Para\n\n    x = 1\n\n    y = 2\nAfter") == [.paragraph("Para"), .code(language: nil, text: "x = 1\n\ny = 2"), .paragraph("After")])
    }

    @Test func quotesWithLazyContinuationAndNesting() {
        let md = "> Quoted **reply**\nlazy line\n>\n> > nested\n\nMine"
        #expect(parseMarkdown(md) == [
            .quote([.paragraph("Quoted **reply**\nlazy line"), .quote([.paragraph("nested")])]),
            .paragraph("Mine"),
        ])
    }

    @Test func bulletAndTaskLists() {
        let md = "- [ ] todo\n- [x] done\n- plain\n  continued\n  - nested\n  - two"
        let expected: [MDBlock] = [.list(MDList(ordered: false, start: 1, items: [
            MDListItem(checked: false, blocks: [.paragraph("todo")]),
            MDListItem(checked: true, blocks: [.paragraph("done")]),
            MDListItem(checked: nil, blocks: [.paragraph("plain\ncontinued"), .list(MDList(ordered: false, start: 1, items: [
                MDListItem(blocks: [.paragraph("nested")]), MDListItem(blocks: [.paragraph("two")]),
            ]))]),
        ]))]
        #expect(parseMarkdown(md) == expected)
    }

    @Test func orderedListWithTwoSpaceNesting() {
        let md = "3. three\n  - sub\n4. four"
        let expected: [MDBlock] = [.list(MDList(ordered: true, start: 3, items: [
            MDListItem(blocks: [.paragraph("three"), .list(MDList(ordered: false, start: 1, items: [MDListItem(blocks: [.paragraph("sub")])]))]),
            MDListItem(blocks: [.paragraph("four")]),
        ]))]
        #expect(parseMarkdown(md) == expected)
    }

    @Test func looseListAndCodeInItem() {
        let md = "1. first\n\n   ```\n   code\n   ```\n2. second\n\nafter"
        let expected: [MDBlock] = [
            .list(MDList(ordered: true, start: 1, items: [
                MDListItem(blocks: [.paragraph("first"), .code(language: nil, text: "code")]),
                MDListItem(blocks: [.paragraph("second")]),
            ])),
            .paragraph("after"),
        ]
        #expect(parseMarkdown(md) == expected)
    }

    @Test func numberInParagraphDoesNotStartAList() {
        #expect(parseMarkdown("We shipped in\n2024. Then more.") == [.paragraph("We shipped in\n2024. Then more.")])
    }

    @Test func differentBulletStartsNewList() {
        let blocks = parseMarkdown("- a\n* b")
        #expect(blocks.count == 2)
    }

    @Test func rules() {
        #expect(parseMarkdown("a\n\n---\n\n* * *\nb") == [.paragraph("a"), .rule, .rule, .paragraph("b")])
    }

    @Test func tables() {
        let md = "| Name | Status |\n|:-----|------:|\n| `a\\|b` | **ok** |\n| c | |\nafter"
        #expect(parseMarkdown(md) == [
            .table(MDTable(header: ["Name", "Status"], alignments: [.leading, .trailing], rows: [["`a|b`", "**ok**"], ["c", ""]])),
            .paragraph("after"),
        ])
    }

    @Test func htmlOnlyLinesVanish() {
        #expect(parseMarkdown("<div align=\"center\">\n\nHi\n\n</div>") == [.paragraph("Hi")])
    }
}

// MARK: - inlineMarkdown

@Suite struct InlineMarkdownTests {
    @Test func images() {
        #expect(inlineMarkdown("see ![screen shot](https://x/a.png \"t\")") == "see [\\[image: screen shot\\]](https://x/a.png)")
        #expect(inlineMarkdown("![](https://x/a.png)") == "[\\[image\\]](https://x/a.png)")
        #expect(inlineMarkdown("[![badge](https://x/b.svg)](https://x/run)") == "[\\[image: badge\\]](https://x/run)")
    }

    @Test func htmlTags() {
        #expect(inlineMarkdown("<b>Bold</b> and <a href=\"https://x\">link</a><br>next") == "**Bold** and [link](https://x)\nnext")
        #expect(inlineMarkdown("<img src=\"https://x/i.png\" alt=\"Logo\" width=\"20\"/> Netlify") == "[\\[image: Logo\\]](https://x/i.png) Netlify")
        #expect(inlineMarkdown("<sub>small</sub> <span class=\"x\">t</span>") == "small t")
        #expect(inlineMarkdown("a < b and c > d") == "a < b and c > d")
    }

    @Test func bareURLsBecomeAutolinks() {
        #expect(inlineMarkdown("Preview: https://deploy.example.app/path?q=1.") == "Preview: <https://deploy.example.app/path?q=1>.")
        #expect(inlineMarkdown("[x](https://a.b) <https://c.d>") == "[x](https://a.b) <https://c.d>")
    }

    @Test func codeSpansAreUntouched() {
        #expect(inlineMarkdown("use `<b>` or ``![x](y)`` and <b>z</b>") == "use `<b>` or ``![x](y)`` and **z**")
        #expect(inlineMarkdown("`https://x.y`") == "`https://x.y`")
    }

    @Test func mentionsAndReferencesStayPlain() {
        #expect(inlineMarkdown("@mkral see #123 and acme/web#4") == "@mkral see #123 and acme/web#4")
    }
}

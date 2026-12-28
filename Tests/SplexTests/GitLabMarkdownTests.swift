import XCTest
import AppKit
@testable import Splex

@MainActor
final class GitLabMarkdownTests: XCTestCase {
    private let baseURL = URL(string: "http://h/gitlab")!
    private let projectURL = URL(string: "http://h/gitlab/grp/proj")

    private func render(_ markdown: String) -> NSAttributedString {
        GitLabMarkdown.render(markdown, projectURL: projectURL, baseURL: baseURL)
    }

    private func font(of text: NSAttributedString, at needle: String) -> NSFont? {
        let range = (text.string as NSString).range(of: needle)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
    }

    private func paragraphStyle(of text: NSAttributedString, at needle: String) -> NSParagraphStyle? {
        let range = (text.string as NSString).range(of: needle)
        guard range.location != NSNotFound else { return nil }
        return text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
    }

    func testImageSizeAttributesAreHidden() {
        let text = render("![截圖.png](/uploads/abc/a.png){width=900 height=474}")
        XCTAssertTrue(text.string.contains("[圖片] 截圖.png"))
        XCTAssertFalse(text.string.contains("{width="))
    }

    func testUnclosedImageAttributeIsLinear() {
        let source = "![a](u){" + String(repeating: "a=", count: 2000) + "b"
        let start = Date()
        let text = render(source)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        XCTAssertTrue(text.string.contains("{" + String(repeating: "a=", count: 2000) + "b"))
    }

    func testOnlyImageAttributesAreStripped() {
        let text = render("![甲](/a.png){width=1 height=2} ![乙](/b.png){width=3}\n\n[l](x){a=b}\n\n{k=v}").string
        XCTAssertFalse(text.contains("width="))
        XCTAssertTrue(text.contains("[圖片] 甲"))
        XCTAssertTrue(text.contains("[圖片] 乙"))
        XCTAssertTrue(text.contains("{a=b}"))
        XCTAssertTrue(text.contains("{k=v}"))
    }

    func testBlocksAreSeparatedByNewlines() {
        XCTAssertEqual(render("# 標題\n\n段落").string, "標題\n段落")
    }

    func testHeadingIsBoldNotLarger() {
        let text = render("# 標題\n\n段落")
        XCTAssertEqual(font(of: text, at: "標題"), Typography.textEmphasized)
        XCTAssertEqual(font(of: text, at: "標題")?.pointSize, 12)
        XCTAssertEqual(font(of: text, at: "段落"), Typography.text)
    }

    func testSoftBreakStaysLineBreak() {
        XCTAssertEqual(render("第一行\n第二行").string, "第一行\n第二行")
    }

    func testCRLFAndChineseLineBreaks() {
        XCTAssertEqual(render("甲\r\n乙\r\n\r\n丙").string, "甲\n乙\n丙")
    }

    func testListsHaveMarkersAndIndent() {
        let text = render("- a\n\n1. b\n\n- [ ] 待辦")
        XCTAssertTrue(text.string.contains("• a"), text.string)
        XCTAssertTrue(text.string.contains("1. b"), text.string)
        XCTAssertTrue(text.string.contains("[ ] 待辦"), text.string)
        XCTAssertEqual(paragraphStyle(of: text, at: "a")?.headIndent, 20)
        XCTAssertEqual(paragraphStyle(of: text, at: "b")?.headIndent, 20)
    }

    func testCodeIsMonospaced() {
        let text = render("行內 `code` 文字\n\n```\nblock line\n```")
        XCTAssertEqual(font(of: text, at: "code"), Typography.data)
        XCTAssertEqual(font(of: text, at: "block line"), Typography.data)
        XCTAssertEqual(font(of: text, at: "行內"), Typography.text)
    }

    func testHTMLIsShownAsText() {
        XCTAssertTrue(render("<details>x</details>").string.contains("<details>x</details>"))
    }

    /// 段落、清單、表格之間留 10pt，清單項目之間只留 2pt；表格的格子不加（會撐高格子）。
    func testBlocksAreSpacedAndListItemsAreClose() throws {
        let text = render("開頭段落\n\n1. 第一項\n2. 第二項\n\n| 欄 |\n|--|\n| 格 |\n\n結尾段落")
        XCTAssertEqual(GitLabMarkdown.blockSpacing, 10)
        XCTAssertEqual(paragraphStyle(of: text, at: "開頭段落")?.paragraphSpacing, GitLabMarkdown.blockSpacing)
        XCTAssertEqual(paragraphStyle(of: text, at: "第一項")?.paragraphSpacing, GitLabMarkdown.listItemSpacing, "同一份清單的項目之間只留一點")
        XCTAssertEqual(paragraphStyle(of: text, at: "第二項")?.paragraphSpacing, GitLabMarkdown.blockSpacing, "清單和表格之間要留")
        XCTAssertEqual(paragraphStyle(of: text, at: "格")?.paragraphSpacing ?? 0, 0)
        XCTAssertEqual(paragraphStyle(of: text, at: "結尾段落")?.paragraphSpacingBefore, GitLabMarkdown.blockSpacing, "表格後面的段落前面留")
    }

    private func tableBlock(of text: NSAttributedString, at needle: String) -> NSTextTableBlock? {
        paragraphStyle(of: text, at: needle)?.textBlocks.first as? NSTextTableBlock
    }

    func testTableIsLaidOutAsTextTable() throws {
        let text = render("| 欄 | 值 |\n|---|---|\n| 甲 | 一 |")
        XCTAssertFalse(text.string.contains("|"), text.string)
        let header = try XCTUnwrap(tableBlock(of: text, at: "欄"))
        let cell = try XCTUnwrap(tableBlock(of: text, at: "一"))
        XCTAssertEqual(header.table.numberOfColumns, 2)
        XCTAssertTrue(header.table === cell.table)
        XCTAssertEqual([header.startingRow, header.startingColumn], [0, 0])
        XCTAssertEqual([cell.startingRow, cell.startingColumn], [1, 1])
        XCTAssertEqual(tableBlock(of: text, at: "值")?.startingColumn, 1)
        XCTAssertEqual(tableBlock(of: text, at: "甲")?.startingRow, 1)
        XCTAssertEqual(font(of: text, at: "欄"), Typography.textEmphasized)
        XCTAssertEqual(font(of: text, at: "甲"), Typography.text)
        XCTAssertNotNil(header.backgroundColor)
        XCTAssertNil(cell.backgroundColor)
    }

    /// 比照 GitLab：表格撐滿容器，欄寬依內容比例分配（不平分），格內留白上下 8、左右 12。
    func testTableFillsWidthAndSplitsColumnsByContent() throws {
        let text = render("| 站 | 位址 |\n|---|---|\n| 錦水 | 192.168.0.1:8795 |")
        let table = try XCTUnwrap(tableBlock(of: text, at: "錦水")?.table)
        XCTAssertEqual(table.valueType(for: .width), .percentageValueType)
        XCTAssertEqual(table.value(for: .width), 100, "撐滿容器")
        let narrow = try XCTUnwrap(tableBlock(of: text, at: "錦水"))
        let wide = try XCTUnwrap(tableBlock(of: text, at: "192.168"))
        XCTAssertEqual(narrow.valueType(for: .width), .percentageValueType, "欄寬照內容比例分配，不平分")
        XCTAssertGreaterThan(wide.value(for: .width), narrow.value(for: .width) * 2)
        XCTAssertEqual(tableBlock(of: text, at: "站")?.value(for: .width) ?? 0, narrow.value(for: .width), accuracy: 0.01)
        XCTAssertEqual(narrow.width(for: .padding, edge: .minX), 12)
        XCTAssertEqual(narrow.width(for: .padding, edge: .minY), 8)
    }

    func testFitTableWidthsFollowsFontChange() throws {
        let text = NSMutableAttributedString(attributedString: render("| 欄 | 值 |\n|---|---|\n| 一段比較長的內容 | 短 |"))
        let wide = try XCTUnwrap(tableBlock(of: text, at: "一段"))
        let before = wide.value(for: .width)
        text.addAttribute(.font, value: NSFont.systemFont(ofSize: 24), range: NSRange(location: 0, length: text.length))
        GitLabMarkdown.fitTableWidths(in: text)
        XCTAssertNotEqual(wide.value(for: .width), before, "字放大後重新量欄寬")
    }

    // MARK: - 比照 GitLab 的標題、分隔線、引用、巢狀清單

    private func ruleBlock(of text: NSAttributedString, at needle: String) -> NSTextBlock? {
        paragraphStyle(of: text, at: needle)?.textBlocks.first.flatMap { $0 is NSTextTableBlock ? nil : $0 }
    }

    /// 標題帶層級給閱讀區換字級；`#`、`##` 下面有底線，`###` 以下沒有。標題前面多留 16pt。
    func testHeadingsCarryLevelAndTopTwoLevelsHaveRule() throws {
        let text = render("前言\n\n# 一級\n\n## 二級\n\n### 三級")
        func level(_ needle: String) -> Int? {
            let range = (text.string as NSString).range(of: needle)
            return text.attribute(GitLabMarkdown.headingLevelKey, at: range.location, effectiveRange: nil) as? Int
        }
        XCTAssertEqual([level("一級"), level("二級"), level("三級")], [1, 2, 3])
        XCTAssertNil(level("前言"))
        let rule = try XCTUnwrap(ruleBlock(of: text, at: "二級"))
        XCTAssertEqual(rule.width(for: .border, edge: .maxY), 1)
        XCTAssertEqual(rule.width(for: .border, edge: .minX), 0)
        XCTAssertNotNil(ruleBlock(of: text, at: "一級"))
        XCTAssertNil(ruleBlock(of: text, at: "三級"))
        XCTAssertEqual(paragraphStyle(of: text, at: "前言")?.paragraphSpacing, GitLabMarkdown.headingSpacingBefore)
        XCTAssertEqual([ReadingType.headingSize(level: 1), ReadingType.headingSize(level: 2),
                        ReadingType.headingSize(level: 3), ReadingType.headingSize(level: 4)], [20, 17, 15, 13])
    }

    /// 解析器把 `---` 變成「⸻」；畫成一條橫線，不留那個字。
    func testThematicBreakIsDrawnAsLine() throws {
        let text = render("上\n\n---\n\n下")
        XCTAssertFalse(text.string.contains("⸻"), text.string)
        let location = (text.string as NSString).range(of: "上").location + 2
        let style = try XCTUnwrap(text.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle)
        let line = try XCTUnwrap(style.textBlocks.first)
        XCTAssertEqual(line.width(for: .border, edge: .maxY), 1)
    }

    /// 引用左邊一條直線，文字和直線隔開；清單的縮排照舊。
    func testQuoteHasLeftBar() throws {
        let text = render("> 引用的話")
        let bar = try XCTUnwrap(ruleBlock(of: text, at: "引用的話"))
        XCTAssertEqual(bar.width(for: .border, edge: .minX), 3)
        XCTAssertEqual(bar.width(for: .padding, edge: .minX), 10)
        XCTAssertEqual(bar.width(for: .border, edge: .maxY), 0)
    }

    func testNestedBulletUsesHollowMarker() {
        let text = render("- 外層\n  - 內層")
        XCTAssertTrue(text.string.contains("• 外層"), text.string)
        XCTAssertTrue(text.string.contains("◦ 內層"), text.string)
    }

    func testTableWithChineseKeepsSurroundingParagraphs() throws {
        let text = render("前言\n\n| 欄位 | 值 |\n|---|---|\n| 甲乙 | 一二 |\n\n後記")
        XCTAssertTrue(text.string.hasPrefix("前言\n"), text.string)
        XCTAssertTrue(text.string.hasSuffix("\n後記"), text.string)
        XCTAssertNotNil(tableBlock(of: text, at: "一二"))
        XCTAssertNil(tableBlock(of: text, at: "前言"))
        XCTAssertNil(tableBlock(of: text, at: "後記"))
    }

    func testTableCellKeepsInlineFormatting() throws {
        let text = render("| 名稱 | 位置 |\n|---|---|\n| `code` | [文件](/docs/a) |")
        XCTAssertEqual(font(of: text, at: "code"), Typography.data)
        let range = (text.string as NSString).range(of: "文件")
        let link = text.attribute(.link, at: range.location, effectiveRange: nil) as? URL
        XCTAssertEqual(link?.absoluteString, "http://h/gitlab/docs/a")
        XCTAssertEqual(tableBlock(of: text, at: "文件")?.startingColumn, 1)
    }

    func testTableColumnAlignment() {
        let text = render("| 左 | 中 | 右 |\n|:--|:-:|--:|\n| a | b | c |")
        XCTAssertEqual(paragraphStyle(of: text, at: "a")?.alignment, .left)
        XCTAssertEqual(paragraphStyle(of: text, at: "b")?.alignment, .center)
        XCTAssertEqual(paragraphStyle(of: text, at: "c")?.alignment, .right)
        XCTAssertEqual(paragraphStyle(of: text, at: "中")?.alignment, .center)
    }

    func testTableEmptyCellKeepsColumns() throws {
        let text = render("| 甲 | 乙 |\n|---|---|\n|  | 二 |\n| 三 | 四 |")
        let second = try XCTUnwrap(tableBlock(of: text, at: "二"))
        XCTAssertEqual([second.startingRow, second.startingColumn], [1, 1])
        let third = try XCTUnwrap(tableBlock(of: text, at: "三"))
        XCTAssertEqual([third.startingRow, third.startingColumn], [2, 0])
        var emptyCellRows: [Int] = []
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let block = (value as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock,
                  block.startingColumn == 0, block.startingRow == 1 else { return }
            emptyCellRows.append(block.startingRow)
            XCTAssertTrue((text.string as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        XCTAssertFalse(emptyCellRows.isEmpty)
    }

    func testTwoTablesAreSeparate() throws {
        let text = render("| a |\n|---|\n| 1 |\n\n中間\n\n| b |\n|---|\n| 2 |")
        let first = try XCTUnwrap(tableBlock(of: text, at: "1"))
        let second = try XCTUnwrap(tableBlock(of: text, at: "2"))
        XCTAssertFalse(first.table === second.table)
        XCTAssertNil(tableBlock(of: text, at: "中間"))
    }

    func testImageBecomesTextLink() throws {
        let text = render("![截圖](/uploads/abc/a.png)")
        XCTAssertTrue(text.string.contains("[圖片] 截圖"), text.string)
        let range = (text.string as NSString).range(of: "截圖")
        XCTAssertEqual(text.attribute(.link, at: range.location, effectiveRange: nil) as? URL,
                       URL(string: "http://h/gitlab/grp/proj/-/uploads/abc/a.png"))
        XCTAssertTrue(render("![](/uploads/abc/a.png)").string.contains("[圖片] a.png"))
    }

    func testResolveRules() {
        func resolve(_ reference: String) -> URL? {
            GitLabMarkdown.resolve(reference, projectURL: projectURL, baseURL: baseURL)
        }
        XCTAssertEqual(resolve("https://x.test/a"), URL(string: "https://x.test/a"))
        XCTAssertEqual(resolve("/uploads/def/a.pdf"), URL(string: "http://h/gitlab/grp/proj/-/uploads/def/a.pdf"))
        XCTAssertEqual(resolve("/grp/other/-/issues/1"), URL(string: "http://h/gitlab/grp/other/-/issues/1"))
        XCTAssertEqual(resolve("docs/x.md"), URL(string: "http://h/gitlab/grp/proj/docs/x.md"))
    }

    func testUploadsRuleOnlyForGitLab() {
        XCTAssertEqual(GitLabMarkdown.resolve("/uploads/abc/f.png", projectURL: projectURL, baseURL: baseURL, source: .gitLab),
                       URL(string: "http://h/gitlab/grp/proj/-/uploads/abc/f.png"))
        let gitLab = GitLabMarkdown.render("[f](/uploads/abc/f.png)", projectURL: projectURL, baseURL: baseURL, source: .gitLab)
        XCTAssertEqual(gitLab.attribute(.link, at: 0, effectiveRange: nil) as? URL,
                       URL(string: "http://h/gitlab/grp/proj/-/uploads/abc/f.png"))
        let gitHub = GitLabMarkdown.render(
            "[f](/uploads/abc/f.png)", projectURL: URL(string: "https://github.com/octo/demo"),
            baseURL: URL(string: "https://github.com")!, source: .gitHub)
        XCTAssertEqual(gitHub.attribute(.link, at: 0, effectiveRange: nil) as? URL,
                       URL(string: "https://github.com/uploads/abc/f.png"), "GitHub 沒有 /uploads/ 規則，照根相對連結解析")
    }

    /// 知道專案 id 時，附件照 GitLab 自己渲染的網址：`<網站>/-/project/<id>/uploads/...`。
    /// GitLab 19.5 的 `/api/v4/markdown` 對 `/uploads/<hash>/<檔名>` 產生的就是這個；`<專案>/-/uploads/...` 在網頁上是錯誤連結。
    func testUploadsUseProjectIDRouteWhenKnown() {
        XCTAssertEqual(
            GitLabMarkdown.resolve("/uploads/abc/a.md", projectURL: projectURL, baseURL: baseURL, projectID: 4, source: .gitLab),
            URL(string: "http://h/gitlab/-/project/4/uploads/abc/a.md"), "網站有路徑前綴時接在前綴後面")
        let text = GitLabMarkdown.render(
            "[交接文件](/uploads/abc/2026-11-18-pcs-bms-checkpoint.md)", projectURL: projectURL, baseURL: baseURL,
            projectID: 4, source: .gitLab)
        XCTAssertEqual(text.attribute(.link, at: 0, effectiveRange: nil) as? URL,
                       URL(string: "http://h/gitlab/-/project/4/uploads/abc/2026-11-18-pcs-bms-checkpoint.md"))
        XCTAssertEqual(
            GitLabMarkdown.resolve("/grp/other/-/issues/1", projectURL: projectURL, baseURL: baseURL, projectID: 4, source: .gitLab),
            URL(string: "http://h/gitlab/grp/other/-/issues/1"), "其他根相對連結不受影響")
        XCTAssertEqual(
            GitLabMarkdown.resolve("/uploads/abc/f.png", projectURL: URL(string: "https://github.com/octo/demo"),
                                   baseURL: URL(string: "https://github.com")!, projectID: 4, source: .gitHub),
            URL(string: "https://github.com/uploads/abc/f.png"), "GitHub 沒有這條規則")
    }

    func testUploadsWithSubgroupAndPathPrefixBase() {
        let base = URL(string: "https://h.test/prefix")!
        let project = URL(string: "https://h.test/prefix/grp/sub/proj")!
        XCTAssertEqual(GitLabMarkdown.resolve("/uploads/abc/f.png", projectURL: project, baseURL: base, source: .gitLab),
                       URL(string: "https://h.test/prefix/grp/sub/proj/-/uploads/abc/f.png"))
    }

    func testChangedFinalParagraphRequiresAnUnchangedParsedPrefix() {
        func prepare(_ markdown: String) -> GitLabMarkdown.Prepared {
            GitLabMarkdown.prepare(markdown, trimOnlyBareWebLinks: true)
        }

        let prefix = "## 標題\n\n- **內容**與 [連結](guide.md)\n\n"
        let old = prepare(prefix + "狀態一\n")
        let change = GitLabMarkdown.changedFinalParagraph(from: old, to: prepare(prefix + "狀態二\n\n"))
        XCTAssertEqual(change?.old, "狀態一")
        XCTAssertEqual(change?.new, "狀態二")
        XCTAssertNil(GitLabMarkdown.changedFinalParagraph(from: old, to: prepare(prefix + "**狀態二**")))
        XCTAssertNil(GitLabMarkdown.changedFinalParagraph(from: old, to: prepare("## 另一個標題\n\n狀態二")))
    }

    func testLinksUseResolvedURL() {
        let text = render("[附件](/uploads/def/a.pdf)")
        XCTAssertEqual(text.attribute(.link, at: 0, effectiveRange: nil) as? URL,
                       URL(string: "http://h/gitlab/grp/proj/-/uploads/def/a.pdf"))
    }

    /// 中文裡直接貼的網址：自動連結停在全形標點或中文字之前（比照 GitLab），後面的字不算進連結。
    func testBareURLStopsBeforeFullWidthPunctuationAndCJK() throws {
        let mr = "http://h/gitlab/grp/proj/-/merge_requests/7"
        let text = render("MR：\(mr)。合併等使用者確認。")
        XCTAssertEqual(text.string, "MR：\(mr)。合併等使用者確認。")
        let start = (text.string as NSString).range(of: mr).location
        var range = NSRange()
        let link = text.attribute(.link, at: start, effectiveRange: &range) as? URL
        XCTAssertEqual(link, URL(string: mr))
        XCTAssertEqual(range, NSRange(location: start, length: (mr as NSString).length), "連結只涵蓋網址本身")
        XCTAssertNil(text.attribute(.link, at: start + (mr as NSString).length, effectiveRange: nil), "「。」不是連結")

        let cjk = render("見 https://example.com/a/b說明")
        let cjkStart = (cjk.string as NSString).range(of: "https").location
        XCTAssertEqual(cjk.attribute(.link, at: cjkStart, effectiveRange: nil) as? URL, URL(string: "https://example.com/a/b"))
        XCTAssertNil(cjk.attribute(.link, at: (cjk.string as NSString).range(of: "說").location, effectiveRange: nil))
    }

    /// 自己寫的 [文字](網址) 不受影響：連結文字是中文也整段都是連結。
    func testExplicitLinkWithChineseTextStaysWhole() {
        let text = render("[合併請求](http://h/gitlab/grp/proj/-/merge_requests/7)")
        var range = NSRange()
        XCTAssertEqual(text.attribute(.link, at: 0, effectiveRange: &range) as? URL,
                       URL(string: "http://h/gitlab/grp/proj/-/merge_requests/7"))
        XCTAssertEqual(range, NSRange(location: 0, length: 4))
    }

    func testListContinuationLinesAlignWithItemText() {
        let text = render("- 甲\n  乙")
        XCTAssertEqual(text.string, "• 甲\n乙")
        let first = paragraphStyle(of: text, at: "甲")
        XCTAssertEqual(first?.firstLineHeadIndent, 0)
        XCTAssertEqual(first?.headIndent, 20)
        let continuation = paragraphStyle(of: text, at: "乙")
        XCTAssertEqual(continuation?.firstLineHeadIndent, 20)
        XCTAssertEqual(continuation?.headIndent, 20)
    }

    func testListSecondParagraphAlignsWithItemText() {
        let text = render("- 甲\n\n  乙")
        XCTAssertEqual(text.string, "• 甲\n乙")
        XCTAssertEqual(paragraphStyle(of: text, at: "乙")?.firstLineHeadIndent, 20)
    }

    func testBlockHTMLHasNoExtraBlankLine() {
        XCTAssertEqual(render("<details>x</details>\n\n段落").string, "<details>x</details>\n段落")
    }

    // MARK: - HTML 的 <img>

    /// GitHub 拖圖進 issue 產生的就是這種寫法，自己一行、會被當成 HTML 區塊。
    func testHTMLImageBlockBecomesTextLink() throws {
        let source = "說明\n\n<img width=\"900\" alt=\"2 4 段卸載\" src=\"https://github.com/user-attachments/assets/5ee08cc3\" />\n\n下一段"
        let text = render(source)
        XCTAssertEqual(text.string, "說明\n[圖片] 2 4 段卸載\n下一段")
        let range = (text.string as NSString).range(of: "2 4 段卸載")
        XCTAssertEqual(text.attribute(.link, at: range.location, effectiveRange: nil) as? URL,
                       URL(string: "https://github.com/user-attachments/assets/5ee08cc3"))
    }

    func testInlineHTMLImageKeepsSurroundingText() {
        let text = render("看 <img src='/uploads/abc/a.png' alt='截圖'> 這張").string
        XCTAssertEqual(text, "看 [圖片] 截圖 這張")
    }

    func testHTMLImageWithoutAltUsesFileNameAndResolvesRelativeSource() throws {
        let text = render("<img src=\"/uploads/abc/a.png\">")
        XCTAssertEqual(text.string, "[圖片] a.png")
        XCTAssertEqual(text.attribute(.link, at: 5, effectiveRange: nil) as? URL,
                       URL(string: "http://h/gitlab/grp/proj/-/uploads/abc/a.png"))
    }

    func testHTMLImageAltWithBracketsAndEntities() {
        let text = render("<img alt=\"[A] &amp; B\" src=\"https://e/x.png\">").string
        XCTAssertEqual(text, "[圖片] [A] & B")
    }

    func testHTMLImageWithoutSourceStaysAsText() {
        XCTAssertEqual(render("<img alt=\"x\">").string, "<img alt=\"x\">")
    }

    func testHTMLImageInCodeStaysAsText() {
        let text = render("行內 `<img src=\"a.png\">`\n\n```\n<img src=\"b.png\">\n```").string
        XCTAssertTrue(text.contains("<img src=\"a.png\">"), text)
        XCTAssertTrue(text.contains("<img src=\"b.png\">"), text)
        XCTAssertFalse(text.contains("[圖片]"), text)
    }
}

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
        XCTAssertEqual(paragraphStyle(of: text, at: "a")?.headIndent, 16)
        XCTAssertEqual(paragraphStyle(of: text, at: "b")?.headIndent, 16)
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

    func testTableKeepsSource() {
        let source = "| 欄 | 值 |\n|---|---|\n| 甲 | 一 |"
        let text = render(source)
        XCTAssertEqual(text.string, source)
        XCTAssertEqual(font(of: text, at: "甲"), Typography.data)
    }

    func testTableWithChineseKeepsSource() {
        let source = "前言\n\n| 欄位 | 值 |\n|---|---|\n| 甲乙 | 一二 |\n\n後記"
        let text = render(source)
        XCTAssertEqual(text.string, "前言\n| 欄位 | 值 |\n|---|---|\n| 甲乙 | 一二 |\n後記")
        XCTAssertEqual(font(of: text, at: "一二"), Typography.data)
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

    func testUploadsWithSubgroupAndPathPrefixBase() {
        let base = URL(string: "https://h.test/prefix")!
        let project = URL(string: "https://h.test/prefix/grp/sub/proj")!
        XCTAssertEqual(GitLabMarkdown.resolve("/uploads/abc/f.png", projectURL: project, baseURL: base, source: .gitLab),
                       URL(string: "https://h.test/prefix/grp/sub/proj/-/uploads/abc/f.png"))
    }

    func testLinksUseResolvedURL() {
        let text = render("[附件](/uploads/def/a.pdf)")
        XCTAssertEqual(text.attribute(.link, at: 0, effectiveRange: nil) as? URL,
                       URL(string: "http://h/gitlab/grp/proj/-/uploads/def/a.pdf"))
    }

    func testListContinuationLinesAlignWithItemText() {
        let text = render("- 甲\n  乙")
        XCTAssertEqual(text.string, "• 甲\n乙")
        let first = paragraphStyle(of: text, at: "甲")
        XCTAssertEqual(first?.firstLineHeadIndent, 0)
        XCTAssertEqual(first?.headIndent, 16)
        let continuation = paragraphStyle(of: text, at: "乙")
        XCTAssertEqual(continuation?.firstLineHeadIndent, 16)
        XCTAssertEqual(continuation?.headIndent, 16)
    }

    func testListSecondParagraphAlignsWithItemText() {
        let text = render("- 甲\n\n  乙")
        XCTAssertEqual(text.string, "• 甲\n乙")
        XCTAssertEqual(paragraphStyle(of: text, at: "乙")?.firstLineHeadIndent, 16)
    }

    func testBlockHTMLHasNoExtraBlankLine() {
        XCTAssertEqual(render("<details>x</details>\n\n段落").string, "<details>x</details>\n段落")
    }
}

import XCTest
@testable import Splex

/// 語法上色：各語言的關鍵字、字串、註解、數字、型別，以及中文字元的位移。
final class GitSyntaxHighlighterTests: XCTestCase {
    /// 回傳 (種類, 文字)，方便閱讀斷言。
    private func tokens(_ line: String, _ language: GitSyntaxLanguage) -> [(GitSyntaxToken.Kind, String)] {
        let units = Array(line.utf16)
        return GitSyntaxHighlighter.tokens(in: line, language: language).map { token in
            (token.kind, String(decoding: units[token.range], as: UTF16.self))
        }
    }

    private func assertTokens(
        _ line: String, _ language: GitSyntaxLanguage, _ expected: [(GitSyntaxToken.Kind, String)],
        file: StaticString = #filePath, line number: UInt = #line
    ) {
        let actual = tokens(line, language)
        XCTAssertEqual(actual.map(\.0), expected.map(\.0), "種類：\(actual)", file: file, line: number)
        XCTAssertEqual(actual.map(\.1), expected.map(\.1), file: file, line: number)
    }

    func testLanguageFromExtension() {
        XCTAssertEqual(GitSyntaxLanguage.forPath("UI/GitDiffView.swift"), .swift)
        XCTAssertEqual(GitSyntaxLanguage.forPath("apps/page.tsx"), .typescript)
        XCTAssertEqual(GitSyntaxLanguage.forPath("ci.YML"), .yaml)
        XCTAssertNil(GitSyntaxLanguage.forPath("LICENSE"))
    }

    func testSwiftKeywordsTypesStringsAndComments() {
        assertTokens(#"    private let name: String = "a\"b" // 註解"#, .swift, [
            (.keyword, "private"), (.keyword, "let"), (.type, "String"), (.string, #""a\"b""#), (.comment, "// 註解"),
        ])
        assertTokens("let x = 42 /* inline */ + y1", .swift, [
            (.keyword, "let"), (.number, "42"), (.comment, "/* inline */"),
        ])
    }

    func testTypeScriptJsxAttributes() {
        assertTokens("allowRebind={parentOperation && Boolean(deviceType)}", .typescript, [(.type, "Boolean")])
        assertTokens("target: 'CONTROL_RESOURCE',", .typescript, [(.string, "'CONTROL_RESOURCE'")])
    }

    func testJsonAndYamlKeysUseTypeColor() {
        assertTokens(#"  "name": "splex", "count": 3, "ok": true"#, .json, [
            (.type, #""name""#), (.string, #""splex""#), (.type, #""count""#), (.number, "3"), (.type, #""ok""#),
            (.keyword, "true"),
        ])
        assertTokens("  runs-on: macos-15 # comment", .yaml, [(.type, "runs-on"), (.comment, "# comment")])
        assertTokens("- timeout: 30", .yaml, [(.type, "timeout"), (.number, "30")])
    }

    func testShellAndPythonCommentsAndKeywords() {
        assertTokens(#"if [ -f "$file" ]; then # check"#, .shell, [
            (.keyword, "if"), (.string, #""$file""#), (.keyword, "then"), (.comment, "# check"),
        ])
        assertTokens("def run(self) -> None:", .python, [(.keyword, "def"), (.keyword, "self"), (.keyword, "None")])
    }

    func testMarkdownHeadingAndInlineCode() {
        assertTokens("## 標題", .markdown, [(.keyword, "## 標題")])
        assertTokens("執行 `./Scripts/dev.sh run` 之後", .markdown, [(.string, "`./Scripts/dev.sh run`")])
    }

    func testChineseCharactersKeepCorrectOffsets() {
        let line = #"/// 中文 "字串""#
        let found = GitSyntaxHighlighter.tokens(in: line, language: .swift)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].range, 0..<line.utf16.count, "整行都是註解，位移以 UTF-16 計算")
    }
}

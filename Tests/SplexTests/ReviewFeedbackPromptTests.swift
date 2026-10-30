import XCTest
@testable import Splex

final class ReviewFeedbackPromptTests: XCTestCase {
    private let header = """
    請依照以下 code review 意見修改這個 worktree 的程式碼。
    行號是審閱當時的位置；如果已經變動，以引用的程式碼為準。
    """

    private func makeComment(path: String, oldPath: String? = nil,
                             side: ReviewCommentAnchor.Side = .new,
                             lines: ClosedRange<Int>, quoted: [String] = ["code"],
                             body: String = "body") -> ReviewComment {
        let rows = zip(lines, quoted + Array(repeating: "", count: max(0, lines.count - quoted.count)))
            .map { number, text in
                let entry = GitDiffRow.Side(number: number, text: text)
                return GitDiffRow(kind: .change,
                                  old: side == .old ? entry : nil,
                                  new: side == .new ? entry : nil)
            }
        let anchor = ReviewCommentAnchor(rows: rows, selection: IndexSet(rows.indices), clickedSide: nil)!
        let change = GitFileChange(status: oldPath == nil ? .modified : .renamed, path: path, oldPath: oldPath)
        return ReviewComment(change: change, anchor: anchor, body: body)
    }

    func testFormatsSpecExample() {
        let first = makeComment(path: "UI/TaskBarView.swift", lines: 88...90, quoted: [
            "statusLabel.textColor = .red",
            "statusLabel.font = .systemFont(ofSize: 11)",
            "statusLabel.stringValue = text",
        ], body: "改用設計系統的警告色，不要寫死顏色。")
        let second = makeComment(path: "Workspace/TaskGit.swift", side: .old, lines: 40...40, quoted: [
            "guard !branch.isEmpty else { throw TaskGitError.emptyBranch }",
        ], body: "這個檢查不能拿掉，空 branch 會讓後面的 git 指令失敗。")

        let expected = """
        \(header)

        1. UI/TaskBarView.swift 第 88–90 行
           > statusLabel.textColor = .red
           > statusLabel.font = .systemFont(ofSize: 11)
           > statusLabel.stringValue = text
           改用設計系統的警告色，不要寫死顏色。

        2. Workspace/TaskGit.swift 原本第 40 行（已刪除）
           > guard !branch.isEmpty else { throw TaskGitError.emptyBranch }
           這個檢查不能拿掉，空 branch 會讓後面的 git 指令失敗。
        """
        XCTAssertEqual(ReviewFeedbackPrompt.make([first, second]), expected)
    }

    func testSortsByPathThenLine() {
        let prompt = ReviewFeedbackPrompt.make([
            makeComment(path: "b.swift", lines: 5...5),
            makeComment(path: "a.swift", lines: 30...30),
            makeComment(path: "a.swift", lines: 2...2),
        ])
        XCTAssertTrue(prompt.contains("1. a.swift 第 2 行"))
        XCTAssertTrue(prompt.contains("2. a.swift 第 30 行"))
        XCTAssertTrue(prompt.contains("3. b.swift 第 5 行"))
    }

    func testRenamedOldSideMentionsOldPath() {
        let prompt = ReviewFeedbackPrompt.make([
            makeComment(path: "new.swift", oldPath: "old.swift", side: .old, lines: 3...3),
        ])
        XCTAssertTrue(prompt.contains("1. new.swift 原本第 3 行（已刪除；rename 前是 old.swift）"))
    }

    func testTruncatesLongQuotes() {
        let tenLines = (1...10).map { "line\($0)" }
        let prompt = ReviewFeedbackPrompt.make([makeComment(path: "a.swift", lines: 1...10, quoted: tenLines)])
        XCTAssertTrue(prompt.contains("   > line8\n   > …（共 10 行）\n"))
        XCTAssertFalse(prompt.contains("line9"))

        let longLine = String(repeating: "x", count: 250)
        let longPrompt = ReviewFeedbackPrompt.make([makeComment(path: "a.swift", lines: 1...1, quoted: [longLine])])
        XCTAssertTrue(longPrompt.contains("   > " + String(repeating: "x", count: 200) + "…\n"))
        XCTAssertFalse(longPrompt.contains(String(repeating: "x", count: 201)))
    }

    func testMultilineBodyAndBackticksStayIntact() {
        let prompt = ReviewFeedbackPrompt.make([
            makeComment(path: "a.swift", lines: 1...1, quoted: ["```swift"], body: "第一行\n第二行"),
        ])
        XCTAssertTrue(prompt.contains("   > ```swift\n   第一行\n   第二行"))
    }

    func testControlCharactersAreRemoved() {
        let prompt = ReviewFeedbackPrompt.make([
            makeComment(path: "a.swift", lines: 1...1, quoted: ["x\u{7F}y"], body: "a\u{1B}[201~b\u{07}c\td"),
        ])
        XCTAssertTrue(prompt.contains("   a[201~bc\td"))
        XCTAssertTrue(prompt.contains("   > xy"))
        for forbidden in ["\u{1B}", "\u{07}", "\u{7F}"] {
            XCTAssertFalse(prompt.contains(forbidden))
        }
    }

    func testControlCharactersInPathsAreRemoved() {
        let prompt = ReviewFeedbackPrompt.make([
            makeComment(path: "a\u{1B}[201~\nb.swift", oldPath: "o\u{1B}[201~\nld.swift", side: .old, lines: 3...3),
        ])
        let locationLine = prompt.components(separatedBy: "\n")[3]
        XCTAssertEqual(locationLine, "1. a[201~b.swift 原本第 3 行（已刪除；rename 前是 o[201~ld.swift）")
        XCTAssertFalse(prompt.contains("\u{1B}"))
    }
    private let failedTest = CheckFailureFeedback(
        name: "測試", command: "make test", exitCode: 2, timeoutMinutes: nil,
        outputTail: "FAIL a\nFAIL b")

    func testOnlyCheckFailureUsesFixHeader() {
        let expected = """
        請修正以下問題。

        檢查失敗：測試
        指令：make test
        結束碼：2
        輸出最後 40 行：
           FAIL a
           FAIL b
        """
        XCTAssertEqual(ReviewFeedbackPrompt.make([], checkFailure: failedTest), expected)
    }

    func testFailureBeforeComments() {
        let prompt = ReviewFeedbackPrompt.make([makeComment(path: "a.swift", lines: 1...1)],
                                               checkFailure: failedTest)
        XCTAssertTrue(prompt.hasPrefix("請修正以下問題。\n\n檢查失敗：測試\n"))
        XCTAssertFalse(prompt.contains("請依照以下 code review 意見"))
        let failureRange = try! XCTUnwrap(prompt.range(of: "檢查失敗：測試"))
        let commentRange = try! XCTUnwrap(prompt.range(of: "1. a.swift 第 1 行"))
        XCTAssertLessThan(failureRange.lowerBound, commentRange.lowerBound)
        XCTAssertTrue(prompt.contains("   FAIL b\n\n1. a.swift"))
    }

    func testTimeoutLine() {
        let timedOut = CheckFailureFeedback(name: "建置", command: "make", exitCode: nil,
                                            timeoutMinutes: 15, outputTail: "x")
        let prompt = ReviewFeedbackPrompt.make([], checkFailure: timedOut)
        XCTAssertTrue(prompt.contains("結束碼：逾時（15 分鐘）\n"))
    }

    func testCommentsOnlyUnchanged() {
        let comment = makeComment(path: "a.swift", lines: 1...1)
        let expected = """
        \(header)

        1. a.swift 第 1 行
           > code
           body
        """
        XCTAssertEqual(ReviewFeedbackPrompt.make([comment]), expected)
        XCTAssertEqual(ReviewFeedbackPrompt.make([comment], checkFailure: nil), expected)
    }

    func testSanitizedOutputStripsEscapes() {
        XCTAssertEqual(ReviewFeedbackPrompt.sanitizedOutput("\u{1B}[31mfail\u{1B}[0m\u{7}"), "fail")
        XCTAssertEqual(ReviewFeedbackPrompt.sanitizedOutput("a\tb\nc\r\u{0}d"), "a\tb\ncd")
    }

    func testFailureFieldsAreSanitized() {
        let dirty = CheckFailureFeedback(name: "測\u{1B}試", command: "make\u{7}\ntest", exitCode: 1,
                                         timeoutMinutes: nil, outputTail: "o\u{1B}[201~k")
        let prompt = ReviewFeedbackPrompt.make([], checkFailure: dirty)
        XCTAssertFalse(prompt.contains("\u{1B}"))
        XCTAssertTrue(prompt.contains("檢查失敗：測試\n指令：maketest\n"))
    }
}

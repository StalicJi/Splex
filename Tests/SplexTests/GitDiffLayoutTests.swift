import XCTest
@testable import Splex

/// diff 檢視器的對齊：行號、刪除與新增配對、補空、單欄模式、檔尾沒有換行的說明。
final class GitDiffLayoutTests: XCTestCase {
    private typealias Side = GitDiffRow.Side

    private func diff(_ text: String) -> GitDiff {
        GitOutputParser.diff(from: text, isTruncated: false)
    }

    private let sample = """
        diff --git a/page.tsx b/page.tsx
        index 1111111..2222222 100644
        --- a/page.tsx
        +++ b/page.tsx
        @@ -10,4 +10,5 @@ export function Page() {
           rebind={owner}
        -  allow={parent}
        +  allow={parent && device}
        +  extra={actions}
           options={list}
        -  done
        \\ No newline at end of file

        """

    func testSideBySidePairsDeletionsWithAdditionsAndPadsTheShorterSide() {
        let rows = GitDiffLayout.sideBySide(diff(sample))

        XCTAssertEqual(rows[0].kind, .hunkHeader("@@ -10,4 +10,5 @@ export function Page() {"))
        XCTAssertEqual(rows[1], GitDiffRow(kind: .context, old: Side(number: 10, text: "  rebind={owner}"),
                                           new: Side(number: 10, text: "  rebind={owner}")))
        XCTAssertEqual(rows[2], GitDiffRow(kind: .change, old: Side(number: 11, text: "  allow={parent}"),
                                           new: Side(number: 11, text: "  allow={parent && device}")),
                       "刪除與新增在同一列左右對照")
        XCTAssertEqual(rows[3], GitDiffRow(kind: .change, old: nil, new: Side(number: 12, text: "  extra={actions}")),
                       "新增比刪除多一行，舊側補空")
        XCTAssertEqual(rows[4].old?.number, 12)
        XCTAssertEqual(rows[4].new?.number, 13, "新增之後新側行號往後移")
        XCTAssertEqual(rows[5], GitDiffRow(kind: .change, old: Side(number: 13, text: "  done"), new: nil))
        XCTAssertEqual(rows.count, 6, "檔案標頭與檔尾沒有換行的說明不算一列")
    }

    func testUnifiedKeepsOneLinePerRowWithBothNumbers() {
        let rows = GitDiffLayout.unified(diff(sample))

        XCTAssertEqual(rows.map { [$0.old?.number, $0.new?.number] }, [
            [nil, nil], [10, 10], [11, nil], [nil, 11], [nil, 12], [12, 13], [13, nil],
        ])
    }

    func testSeparateChangeBlocksAreNotMerged() {
        let rows = GitDiffLayout.sideBySide(diff("""
            @@ -1,3 +1,3 @@
            -a
            +A
            -b
            +B

            """))

        XCTAssertEqual(rows.dropFirst().map { [$0.old?.text, $0.new?.text] }, [["a", "A"], ["b", "B"]],
                       "新增後面又出現刪除，是新的一段修改")
    }

    func testHunkHeaderWithoutLengths() {
        XCTAssertEqual(GitDiffLayout.startNumbers(of: "@@ -1 +1 @@").old, 1)
        XCTAssertEqual(GitDiffLayout.startNumbers(of: "@@ -0,0 +1,3 @@").new, 1)
        XCTAssertEqual(GitDiffLayout.startNumbers(of: "@@ -7516,6 +7516,30 @@ export").new, 7516)
    }
}

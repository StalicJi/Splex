import AppKit
import XCTest
@testable import Splex

/// diff 檢視器：上一個／下一個修改捲到 hunk 標頭、並排與單欄的列數、⌘C 複製選取列。
@MainActor
final class GitDiffViewTests: XCTestCase {
    /// 兩個 hunk 之間隔 80 行，第二個 hunk 一開始不在畫面上。
    private func makeDiff() -> GitDiff {
        var lines = ["@@ -1,81 +1,81 @@ first"]
        lines += (1...80).map { " line \($0)" }
        lines += ["-old", "+new", "@@ -200,2 +200,2 @@ second", " tail", "-gone", "+added"]
        return GitOutputParser.diff(from: lines.joined(separator: "\n") + "\n", isTruncated: false)
    }

    private func makeView() -> (GitDiffView, NSTableView) {
        let view = GitDiffView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.mode = .sideBySide
        view.show(makeDiff())
        view.layoutSubtreeIfNeeded()
        let table = view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first!
        return (view, table)
    }

    private func topRow(of table: NSTableView) -> Int {
        table.rows(in: table.enclosingScrollView!.contentView.documentVisibleRect).location
    }

    func testNextAndPreviousChangeScrollToHunkHeaders() {
        let (view, table) = makeView()
        XCTAssertEqual(topRow(of: table), 0)

        view.goToNextChange()
        let secondHunk = topRow(of: table)
        XCTAssertGreaterThan(secondHunk, 80, "捲到第二個 hunk 標頭")

        view.goToNextChange()
        XCTAssertEqual(topRow(of: table), secondHunk, "已經是最後一個 hunk，不再移動")

        view.goToPreviousChange()
        XCTAssertEqual(topRow(of: table), 0, "回到第一個 hunk")
    }

    func testUnifiedHasOneRowPerLine() {
        let (view, table) = makeView()
        let sideBySideRows = table.numberOfRows
        view.mode = .unified
        XCTAssertEqual(table.numberOfRows, sideBySideRows + 2, "並排時刪除與新增配成同一列，單欄時各自一列")
        view.mode = .sideBySide
    }

    func testCopyUsesSelectedLines() {
        let (view, table) = makeView()
        // 用獨立的剪貼簿，不覆蓋使用者的系統剪貼簿。
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        view.pasteboard = pasteboard
        table.selectRowIndexes(IndexSet([1, 2]), byExtendingSelection: false)
        NSApp.sendAction(Selector(("copy:")), to: table, from: nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "line 1\nline 2")
    }
}

import AppKit
import XCTest
@testable import Splex

/// diff 檢視器：上一個／下一個修改捲到 hunk 標頭、並排與單欄的列數、⌘C 複製選取列、長行的水平捲動。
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

    /// 長行（含中文）：表格不變寬，兩側文字一起水平平移，位移限制在最寬一行超出的範圍內。
    func testLongLinesScrollHorizontallyInBothModes() throws {
        let longLine = String(repeating: "很長的中文內容與 code identifier ", count: 12)
        let diff = GitOutputParser.diff(from: "@@ -1,1 +1,1 @@\n-\(longLine)舊\n+\(longLine)新\n", isTruncated: false)
        for mode in [GitDiffView.Mode.sideBySide, .unified] {
            let view = GitDiffView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
            view.mode = mode
            view.show(diff)
            view.layoutSubtreeIfNeeded()
            let table = try XCTUnwrap(view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first)

            XCTAssertTrue(view.canScrollHorizontally, "\(mode)：長行可以水平捲動")
            XCTAssertLessThanOrEqual(table.tableColumns.map(\.width).reduce(0, +), 800, "\(mode)：表格不比畫面寬，行號欄固定")
            view.scrollText(by: -200)
            XCTAssertEqual(view.textOffset, 200, "\(mode)：往左滑，文字往左平移")
            view.scrollText(by: -100_000)
            let maximum = view.textOffset
            XCTAssertGreaterThan(maximum, 200)
            XCTAssertLessThan(maximum, 100_000, "\(mode)：位移限制在最寬一行超出的範圍")
            view.scrollText(by: 100_000)
            XCTAssertEqual(view.textOffset, 0, "\(mode)：不會捲過最左邊")
        }
    }

    /// 刪三行、加三行：單欄 7 列，並排配對後只剩 4 列，所有列都在畫面上。
    private func makeReplacementDiff() -> GitDiff {
        GitOutputParser.diff(from: "@@ -1,3 +1,3 @@\n-a\n-b\n-c\n+x\n+y\n+z\n", isTruncated: false)
    }

    /// 回歸（2026-10-19 崩潰）：加欄位時 NSTableView 會立刻替畫面上的舊列建格子，
    /// 若 rows 已換成較短的新內容，就會用舊列號越界。
    func testSwitchingToModeWithFewerRowsDoesNotCrash() {
        let view = GitDiffView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.mode = .unified
        view.show(makeReplacementDiff())
        view.layoutSubtreeIfNeeded()
        let table = view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTableView }.first!
        XCTAssertEqual(table.numberOfRows, 7)

        view.mode = .sideBySide
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.numberOfRows, 4)
    }

    func testShowingShorterDiffDoesNotCrash() {
        let (view, table) = makeView()
        view.show(makeReplacementDiff())
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.numberOfRows, 4)
    }

    func testShortLinesDoNotScrollHorizontally() {
        let (view, _) = makeView()
        XCTAssertFalse(view.canScrollHorizontally)
        view.scrollText(by: -200)
        XCTAssertEqual(view.textOffset, 0)
    }
}

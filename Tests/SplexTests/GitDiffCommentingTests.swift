import AppKit
import XCTest
@testable import Splex

/// diff 檢視器的留言接點：沒設定 `commenting` 時和原本一樣；設定後雙擊、右鍵選單交給它，行號欄畫標記，
/// `GitChangesPane.reveal` 切到逐檔並捲到指定的行。
@MainActor
final class GitDiffCommentingTests: XCTestCase {
    /// 並排／單欄與「逐檔／全部」記在 UserDefaults（測試與 Debug App 共用），每個測試結束後還原。
    private static let defaultsKeys = ["SplexGitDiffMode", "SplexGitChangesScope"]
    private var savedDefaults: [String: Any] = [:]
    private var window: NSWindow?

    private let change = GitFileChange(status: .modified, path: "Sources/a.swift", oldPath: nil)

    override func setUp() async throws {
        try await super.setUp()
        for key in Self.defaultsKeys {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
        }
    }

    override func tearDown() async throws {
        window = nil
        for key in Self.defaultsKeys {
            UserDefaults.standard.set(savedDefaults[key], forKey: key)
        }
        try await super.tearDown()
    }

    /// 單欄：0 hunk、1 未修改 10/10、2 未修改 11/11、3 新增 12、4 未修改 12/13。
    private func makeDiff() -> GitDiff {
        GitOutputParser.diff(from: "@@ -10,3 +10,4 @@ f\n a\n b\n+c\n d\n", isTruncated: false)
    }

    private func makeView(mode: GitDiffView.Mode = .unified) -> GitDiffView {
        let view = GitDiffView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.mode = mode
        view.show(makeDiff(), path: change.path)
        view.layoutSubtreeIfNeeded()
        return view
    }

    func testWithoutCommentingThereIsNoMenuOrDoubleClick() {
        let view = makeView()
        XCTAssertNil(view.tableView.menu)
        XCTAssertNil(view.tableView.doubleAction)

        let commenting = RecordingCommenting()
        view.commenting = commenting
        view.commenting = nil
        XCTAssertNil(view.tableView.menu, "取消 commenting 後回到原本的行為")
        XCTAssertNil(view.tableView.doubleAction)
    }

    func testRequestCommentPassesRowsSideAndChange() throws {
        let view = makeView()
        let commenting = RecordingCommenting()
        view.commenting = commenting

        view.requestComment(selection: [2], clickedSide: .new)
        XCTAssertTrue(commenting.requests.isEmpty, "commentChange 為 nil 時不能留言")

        view.commentChange = change
        view.requestComment(selection: [2], clickedSide: .new)
        let request = try XCTUnwrap(commenting.requests.first)
        XCTAssertEqual(commenting.requests.count, 1)
        XCTAssertEqual(request.rows, GitDiffLayout.unified(makeDiff()))
        XCTAssertEqual(request.selection, IndexSet([2]))
        XCTAssertEqual(request.clickedSide, .new)
        XCTAssertEqual(request.change.path, change.path)
        XCTAssertTrue(request.anchorView === view.tableView, "popover 錨定在表格上")
        XCTAssertEqual(request.anchorRect, view.tableView.rect(ofRow: 2))

        view.requestComment(selection: [0], clickedSide: nil)
        XCTAssertEqual(commenting.requests.count, 1, "只有 hunk 標頭時不呼叫")
    }

    func testContextMenuOffersAddCommentOnlyWhenCommenting() throws {
        let view = makeView(mode: .sideBySide)
        let commenting = RecordingCommenting()
        view.commenting = commenting
        view.commentChange = change

        let menu = try XCTUnwrap(view.tableView.menu)
        XCTAssertEqual(menu.items.map(\.title), ["加入意見…"])
        let item = try XCTUnwrap(menu.items.first)
        let validator = try XCTUnwrap(item.target as? NSMenuItemValidation)

        view.tableView.selectRowIndexes([0], byExtendingSelection: false)
        XCTAssertFalse(validator.validateMenuItem(item), "只選到 hunk 標頭時停用")
        view.tableView.selectRowIndexes([0, 2], byExtendingSelection: false)
        XCTAssertTrue(validator.validateMenuItem(item))
        view.commentChange = nil
        XCTAssertFalse(validator.validateMenuItem(item), "沒有 commentChange 時停用")
        view.commentChange = change

        // 右鍵點在選取範圍外的列：先改成只選那一列，再依點的欄決定一側。
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        self.window = window
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let table = view.tableView
        view.tableView.selectRowIndexes([1], byExtendingSelection: false)
        let newTextColumn = try XCTUnwrap(table.tableColumns.firstIndex { $0.identifier.rawValue == "newText" })
        let cellRect = table.frameOfCell(atColumn: newTextColumn, row: 3)
        let point = table.convert(NSPoint(x: cellRect.midX, y: cellRect.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let shownMenu = try XCTUnwrap(table.menu(for: event))
        shownMenu.delegate?.menuNeedsUpdate?(shownMenu)
        XCTAssertEqual(table.selectedRowIndexes, IndexSet([3]), "點在選取範圍外的列時只選那一列")

        _ = NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
        let request = try XCTUnwrap(commenting.requests.last)
        XCTAssertEqual(request.selection, IndexSet([3]))
        XCTAssertEqual(request.clickedSide, .new, "並排時點在右欄是新側")
    }

    func testMarkersFollowCommenting() throws {
        let view = makeView()
        let commenting = RecordingCommenting()
        commenting.markers = [11: .current, 12: .stale]
        view.commenting = commenting
        view.commentChange = change

        XCTAssertEqual(marker(in: view, column: "newNumber", row: 2), .current)
        XCTAssertEqual(marker(in: view, column: "newNumber", row: 3), .stale)
        for row in [0, 1, 4] {
            XCTAssertNil(marker(in: view, column: "newNumber", row: row), "第 \(row) 列沒有意見")
        }
        for row in 0..<5 {
            XCTAssertNil(marker(in: view, column: "oldNumber", row: row), "新側的意見不畫在舊側的行號格")
            XCTAssertNil(marker(in: view, column: "text", row: row), "文字格不畫標記")
        }

        commenting.markers = [13: .current]
        view.reloadCommentMarkers()
        XCTAssertNil(marker(in: view, column: "newNumber", row: 2), "重繪後跟著更新")
        XCTAssertEqual(marker(in: view, column: "newNumber", row: 4), .current)

        view.commenting = nil
        XCTAssertNil(marker(in: view, column: "newNumber", row: 4), "取消 commenting 後不畫標記")
    }

    /// 表格是 key 時選取列的底色是強調色，強調色的標記會看不見：選取且強調時改用白色，stale 用半透明白色。
    func testMarkerColorStaysVisibleOnEmphasizedSelection() throws {
        let cell = GitDiffCellView()
        cell.configure(.number(11, style: .context), language: nil, commentMarker: .current)
        XCTAssertEqual(cell.commentMarkerColor, .controlAccentColor)
        cell.backgroundStyle = .emphasized
        XCTAssertEqual(cell.commentMarkerColor, .alternateSelectedControlTextColor)

        cell.configure(.number(11, style: .context), language: nil, commentMarker: .stale)
        XCTAssertEqual(cell.commentMarkerColor, NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.6))
        cell.backgroundStyle = .normal
        XCTAssertEqual(cell.commentMarkerColor, .secondaryLabelColor)

        cell.configure(.number(11, style: .context), language: nil, commentMarker: nil)
        XCTAssertNil(cell.commentMarkerColor)

        // 選取狀態由 NSTableRowView 傳給格子。
        let view = makeView()
        let commenting = RecordingCommenting()
        commenting.markers = [11: .current]
        view.commenting = commenting
        view.commentChange = change
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        self.window = window
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let table = view.tableView
        table.selectRowIndexes([2], byExtendingSelection: false)
        let rowView = try XCTUnwrap(table.rowView(atRow: 2, makeIfNecessary: true))
        rowView.isEmphasized = true
        let newNumber = try XCTUnwrap(table.tableColumns.firstIndex { $0.identifier.rawValue == "newNumber" })
        let markedCell = try XCTUnwrap(table.view(atColumn: newNumber, row: 2, makeIfNecessary: true) as? GitDiffCellView)
        XCTAssertEqual(markedCell.backgroundStyle, .emphasized)
        XCTAssertEqual(markedCell.commentMarkerColor, .alternateSelectedControlTextColor)
    }

    func testRevealSelectsFileAndScrollsToLine() throws {
        let pane = GitChangesPane()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        self.window = window
        window.contentView = pane.view
        pane.setScope(.all)
        pane.show(TwoFileChangeSource())
        pane.view.layoutSubtreeIfNeeded()

        pane.reveal(path: "b.swift", line: 250, side: .new)

        XCTAssertEqual(pane.scope, .singleFile, "切回逐檔")
        let diffView = try XCTUnwrap(descendants(of: GitDiffView.self, in: pane.view)
            .first { !$0.isHiddenOrHasHiddenAncestor })
        waitUntil("b.swift 的 diff 載入並捲到第 250 行") {
            guard let row = diffView.row(ofLine: 250, side: .new) else { return false }
            pane.view.layoutSubtreeIfNeeded()
            let table = diffView.tableView
            return NSLocationInRange(row, table.rows(in: table.visibleRect))
        }
        XCTAssertTrue(visibleTexts(in: pane.view).contains("b.swift"), "逐檔的路徑顯示 b.swift")

        pane.reveal(path: "missing.swift", line: 1, side: .new)
        XCTAssertNotNil(diffView.row(ofLine: 250, side: .new), "路徑不在目前的變更裡時什麼都不做")
    }

    // MARK: - 輔助

    private func marker(in view: GitDiffView, column identifier: String, row: Int) -> GitDiffCommentMarker? {
        let table = view.tableView
        guard let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == identifier }) else {
            return nil
        }
        return (table.view(atColumn: column, row: row, makeIfNecessary: true) as? GitDiffCellView)?.commentMarker
    }

    private func visibleTexts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root)
            .filter { !$0.isHiddenOrHasHiddenAncestor }
            .map(\.stringValue)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

/// 記錄留言請求；`markers` 依新側行號回傳標記。
@MainActor
private final class RecordingCommenting: GitDiffCommenting {
    struct Request {
        let rows: [GitDiffRow]
        let selection: IndexSet
        let clickedSide: ReviewCommentAnchor.Side?
        let change: GitFileChange
        let anchorView: NSView
        let anchorRect: NSRect
    }

    var markers: [Int: GitDiffCommentMarker] = [:]
    private(set) var requests: [Request] = []

    func commentMarker(for row: GitDiffRow, rows: [GitDiffRow], change: GitFileChange) -> GitDiffCommentMarker? {
        row.new.flatMap { markers[$0.number] }
    }

    func requestComment(rows: [GitDiffRow], selection: IndexSet, clickedSide: ReviewCommentAnchor.Side?,
                        change: GitFileChange, anchorView: NSView, anchorRect: NSRect) {
        requests.append(Request(rows: rows, selection: selection, clickedSide: clickedSide, change: change,
                                anchorView: anchorView, anchorRect: anchorRect))
    }
}

/// a.swift 三行未修改；b.swift 整個檔案 300 行新增，第 250 行一開始不在畫面上。
private struct TwoFileChangeSource: GitChangeSource {
    let changes = [
        GitFileChange(status: .modified, path: "a.swift", oldPath: nil),
        GitFileChange(status: .added, path: "b.swift", oldPath: nil),
    ]
    var emptyMessage: String { "沒有任何修改。" }

    func diff(of change: GitFileChange) async throws -> GitDiff {
        let lines = change.path == "a.swift"
            ? ["@@ -1,3 +1,3 @@", " x", " y", " z"]
            : ["@@ -0,0 +1,300 @@"] + (1...300).map { "+line \($0)" }
        return GitOutputParser.diff(from: lines.joined(separator: "\n") + "\n", isTruncated: false)
    }
}

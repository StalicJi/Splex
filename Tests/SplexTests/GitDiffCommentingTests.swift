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
        window?.orderOut(nil)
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

    // MARK: - 鍵盤留言（Return）

    /// 並排：0 hunk、1 未修改 a、2 修改 b→B（左右都有）、3 刪除 x（只有左側）、4 未修改 c。
    private func makeKeyboardDiffView() throws -> (GitDiffView, RecordingCommenting, NSWindow) {
        let view = GitDiffView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        view.mode = .sideBySide
        view.show(GitOutputParser.diff(from: "@@ -10,4 +10,3 @@ f\n a\n-b\n-x\n+B\n c\n", isTruncated: false),
                  path: change.path)
        let commenting = RecordingCommenting()
        view.commenting = commenting
        view.commentChange = change
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        self.window = window
        window.contentView = view
        window.orderFront(nil)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(view.tableView))
        return (view, commenting, window)
    }

    private func row(in view: GitDiffView, where predicate: (GitDiffRow) -> Bool) throws -> Int {
        try XCTUnwrap(view.rows.firstIndex(where: predicate))
    }

    func testReturnOnSelectedLinesOpensCommentEditor() throws {
        let (view, commenting, window) = try makeKeyboardDiffView()
        let modified = try row(in: view) { $0.old?.text == "b" && $0.new?.text == "B" }
        view.tableView.selectRowIndexes(IndexSet(integer: modified), byExtendingSelection: false)

        window.sendEvent(try key(.return, in: window))

        let request = try XCTUnwrap(commenting.requests.first, "Return＝加入意見…")
        XCTAssertEqual(commenting.requests.count, 1)
        XCTAssertEqual(request.selection, IndexSet(integer: modified))
        XCTAssertNil(request.clickedSide, "鍵盤沒有點在哪一欄，交給錨點決定")
        XCTAssertTrue(request.anchorView === view.tableView)
        XCTAssertEqual(request.anchorRect, view.tableView.rect(ofRow: modified), "popover 錨定在選取的列")
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: request.rows, selection: request.selection,
                                                       clickedSide: request.clickedSide))
        XCTAssertEqual(anchor.side, .new, "並排用鍵盤時預設錨定新版那一側")
        XCTAssertEqual(anchor.lines, 11...11)

        window.sendEvent(try key(.keypadEnter, in: window))
        XCTAssertEqual(commenting.requests.count, 2, "數字鍵盤的 Enter 也算")
        for modifiers: NSEvent.ModifierFlags in [.command, .shift, .option, .control] {
            window.sendEvent(try key(.return, modifiers: modifiers, in: window))
        }
        XCTAssertEqual(commenting.requests.count, 2, "有修飾鍵的 Return 不是加入意見")
    }

    func testReturnOnDeletedOnlySelectionAnchorsOldSide() throws {
        let (view, commenting, window) = try makeKeyboardDiffView()
        let deleted = try row(in: view) { $0.old?.text == "x" && $0.new == nil }
        view.tableView.selectRowIndexes(IndexSet(integer: deleted), byExtendingSelection: false)

        window.sendEvent(try key(.return, in: window))

        let request = try XCTUnwrap(commenting.requests.first)
        XCTAssertNil(request.clickedSide)
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: request.rows, selection: request.selection,
                                                       clickedSide: request.clickedSide))
        XCTAssertEqual(anchor.side, .old, "選取範圍只有刪除行時錨定舊版那一側")
        XCTAssertEqual(anchor.lines, 12...12)
    }

    func testReturnWithoutSelectionDoesNothing() throws {
        let (view, commenting, window) = try makeKeyboardDiffView()
        view.tableView.deselectAll(nil)

        window.sendEvent(try key(.return, in: window))
        XCTAssertTrue(commenting.requests.isEmpty, "沒有選取時不留言")

        view.tableView.selectRowIndexes([0], byExtendingSelection: false)
        window.sendEvent(try key(.return, in: window))
        XCTAssertTrue(commenting.requests.isEmpty, "只選到 hunk 標頭時不留言")
    }

    /// 進到 diff 後第一次按 ↓ 要選到程式碼，不是 hunk 標頭，Return 才能直接留言。
    func testArrowKeysSkipHunkHeaders() throws {
        let (view, _, window) = try makeKeyboardDiffView()
        let table = view.tableView
        XCTAssertFalse(table.delegate?.tableView?(table, shouldSelectRow: 0) ?? true, "hunk 標頭不能選取")
        XCTAssertTrue(table.delegate?.tableView?(table, shouldSelectRow: 1) ?? false)
        table.deselectAll(nil)

        window.sendEvent(try key(.down, in: window))
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 1), "↓ 跳過 hunk 標頭")
        window.sendEvent(try key(.up, in: window))
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 1), "↑ 不會停在 hunk 標頭")
    }

    /// Git 歷史共用 `GitChangesPane` 但不設定 `commenting`：Return 照原本交給表格，不留言也不改選取。
    func testReturnInGitHistoryDiffDoesNothing() throws {
        let pane = GitChangesPane()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        self.window = window
        window.contentView = pane.view
        window.orderFront(nil)
        pane.setScope(.singleFile)
        pane.show(TwoFileChangeSource())
        pane.view.layoutSubtreeIfNeeded()
        let diffView = try XCTUnwrap(descendants(of: GitDiffView.self, in: pane.view)
            .first { !$0.isHiddenOrHasHiddenAncestor })
        waitUntil("a.swift 的 diff 載入") { diffView.row(ofLine: 2, side: .new) != nil }
        XCTAssertNil(diffView.commenting, "Git 歷史沒有留言功能")
        let table = diffView.tableView
        let line = try XCTUnwrap(diffView.row(ofLine: 2, side: .new))
        table.selectRowIndexes(IndexSet(integer: line), byExtendingSelection: false)
        XCTAssertTrue(window.makeFirstResponder(table))

        window.sendEvent(try key(.return, in: window))

        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: line), "選取不變")
        XCTAssertTrue(window.firstResponder === table, "焦點留在 diff")
        XCTAssertTrue(window.childWindows?.isEmpty ?? true, "沒有打開任何 popover")
    }

    // MARK: - 輔助

    private func marker(in view: GitDiffView, column identifier: String, row: Int) -> GitDiffCommentMarker? {
        let table = view.tableView
        guard let column = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == identifier }) else {
            return nil
        }
        return (table.view(atColumn: column, row: row, makeIfNecessary: true) as? GitDiffCellView)?.commentMarker
    }

    private enum Key {
        case `return`, keypadEnter, up, down

        var keyCode: UInt16 {
            switch self {
            case .return: 36
            case .keypadEnter: 76
            case .up: 126
            case .down: 125
            }
        }

        var characters: String {
            switch self {
            case .return: "\r"
            case .keypadEnter: "\u{3}"
            case .up: String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
            case .down: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
            }
        }
    }

    /// 和實際按鍵一樣：方向鍵帶 numericPad 與 function 旗標。
    private func key(_ key: Key, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        var flags = modifiers
        if key == .up || key == .down { flags.formUnion([.numericPad, .function]) }
        return try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false,
            keyCode: key.keyCode))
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

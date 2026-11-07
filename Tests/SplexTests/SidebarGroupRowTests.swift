import AppKit
import XCTest
@testable import Splex

/// Sidebar 的群組列（spec 第 4 節、4.1、4.3）：列高與內容、點擊只收合、不能選取、狀態欄、成員的名稱，
/// 以及列變動時選取與閃爍都不能跟著跑掉。Task 8 之前群組列不能拖、不開 Workspace 右鍵選單。
/// 使用假引擎，不啟動 Shell。
@MainActor
final class SidebarGroupRowTests: XCTestCase {
    private let engine = FakeTerminalEngine()
    private let project = ProjectModel(id: ProjectID(), name: "l1-ems", rootDirectory: "/a/l1-ems")
    private let otherProject = ProjectModel(id: ProjectID(), name: "gateway", rootDirectory: "/a/gateway")
    private var window: NSWindow?
    private var manager: WorkspaceManager!
    private var sidebar: WorkspaceSidebarViewController!
    private var table: NSTableView!
    private var delegate: NSTableViewDelegate { table.delegate! }
    private var fakes: [WorkspaceID: FakeTerminalSession] = [:]
    private var ids: [String: WorkspaceID] = [:]

    /// 預設版面裡群組列的位置：前面有兩個未分組的 Workspace，所以成員編號是 ⌘3–7。
    private let groupRow = 2
    private let members = ["茂林案", "中華系整", "苗栗案", "屏東案", "部署"]

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
        try await super.tearDown()
    }

    // MARK: - 群組列的內容

    func testGroupRowIs28PointsAndShowsNameRangeAndChevron() throws {
        try makeDefaultSidebar()

        XCTAssertEqual(delegate.tableView!(table, heightOfRow: groupRow), 28)
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: 0), 60, "未分組的 Workspace 沿用 60pt")
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: groupRow + 1), 60, "成員沿用 60pt")
        let texts = visibleTexts(row: groupRow)
        XCTAssertTrue(texts.contains("l1-ems"), "\(texts)")
        XCTAssertTrue(texts.contains("⌘3–7"), "\(texts)")
        XCTAssertTrue(try isShowingSymbol("chevron.down", row: groupRow), "展開時朝下")

        manager.setGroupCollapsed(project.id, true)

        XCTAssertEqual(delegate.tableView!(table, heightOfRow: groupRow), 28)
        XCTAssertTrue(try isShowingSymbol("chevron.right", row: groupRow), "收合時朝右")
        let cell = try cell(row: groupRow)
        cell.layoutSubtreeIfNeeded()
        let range = try label("⌘3–7", row: groupRow)
        let chevron = try chevron(row: groupRow)
        XCTAssertLessThanOrEqual(range.convert(range.bounds, to: cell).maxX, chevron.convert(chevron.bounds, to: cell).minX,
                                 "chevron 在列尾，編號範圍在它前面")
        XCTAssertLessThanOrEqual(chevron.convert(chevron.bounds, to: cell).maxX, cell.bounds.maxX)
    }

    func testGroupRowShowsSingleNumberWhenOnlyOneMemberIsNumbered() throws {
        let ungrouped = (1...8).map { "w\($0)" }.map { (name: $0, project: ProjectModel?.none) }
        try makeSidebar(workspaces: ungrouped + [("g1", project), ("g2", project)], selecting: "w1")

        XCTAssertTrue(visibleTexts(row: 8).contains("⌘9"), "只有第一個成員排得到 ⌘9，不寫成 ⌘9–9：\(visibleTexts(row: 8))")
    }

    func testGroupRowHidesRangeWhenNoMemberIsNumbered() throws {
        let ungrouped = (1...9).map { "w\($0)" }.map { (name: $0, project: ProjectModel?.none) }
        try makeSidebar(workspaces: ungrouped + [("g1", project), ("g2", project)], selecting: "w1")

        XCTAssertEqual(visibleTexts(row: 9), ["l1-ems"], "沒有編號時只剩名稱")
    }

    func testGroupRowHasNoSelectionCard() throws {
        try makeDefaultSidebar()

        XCTAssertFalse(table.rowView(atRow: groupRow, makeIfNecessary: true) is WorkspaceTableRowView, "群組列不畫卡片")
        XCTAssertTrue(table.rowView(atRow: 0, makeIfNecessary: true) is WorkspaceTableRowView)
    }

    /// 名稱太長時截斷的是名稱，編號範圍與 chevron 維持完整，寬度取 Sidebar 的下限 220pt。
    func testLongProjectNameKeepsRangeAndChevronVisibleInNarrowSidebar() throws {
        let longProject = ProjectModel(
            id: ProjectID(), name: "一個名稱長到絕對放不下的 Project 用來確認截斷的位置", rootDirectory: "/a/long")
        try makeSidebar(
            workspaces: [("g1", longProject), ("g2", longProject)], selecting: "g1", width: 220, projects: [longProject])

        let cell = try cell(row: 0)
        cell.layoutSubtreeIfNeeded()
        let range = try label("⌘1–2", row: 0)
        let chevron = try chevron(row: 0)
        let chevronFrame = chevron.convert(chevron.bounds, to: cell)
        XCTAssertGreaterThanOrEqual(range.frame.width, range.intrinsicContentSize.width - 0.5, "編號範圍不壓縮")
        XCTAssertGreaterThanOrEqual(chevronFrame.width, chevron.intrinsicContentSize.width - 0.5, "chevron 不壓縮")
        XCTAssertLessThanOrEqual(chevronFrame.maxX, cell.bounds.maxX)
        XCTAssertEqual(cell.toolTip, "\(longProject.name)\n2 個 Workspace")
    }

    // MARK: - 點擊與選取

    func testClickingGroupRowOnlyTogglesCollapse() throws {
        try makeDefaultSidebar()
        let selected = manager.selectedWorkspace?.id
        XCTAssertTrue(table.target === sidebar, "點擊由 Sidebar 處理")
        XCTAssertNotNil(table.action)
        XCTAssertTrue(sidebar.responds(to: try XCTUnwrap(table.action)))

        sidebar.activateRow(groupRow)

        XCTAssertTrue(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(manager.selectedWorkspace?.id, selected, "不切換 Workspace")
        XCTAssertEqual(table.numberOfRows, 4, "兩個未分組、群組列、最後一個未分組")

        sidebar.activateRow(groupRow)

        XCTAssertFalse(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
        XCTAssertEqual(table.numberOfRows, 9)
    }

    /// 雙擊群組列只收合一次：第二下不處理，否則會收合又展開，或在列移動後打到別列。
    func testDoubleClickOnGroupRowTogglesOnce() throws {
        try makeDefaultSidebar()
        let selected = manager.selectedWorkspace?.id

        click(row: groupRow)
        click(row: groupRow, clickCount: 2)

        XCTAssertTrue(manager.isGroupCollapsed(project.id), "只收合一次")
        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
    }

    /// VoiceOver 的「按下」不經過滑鼠，要直接走和點擊相同的收合流程。
    func testAccessibilityPressTogglesGroup() throws {
        try makeDefaultSidebar()

        XCTAssertTrue(try cell(row: groupRow).accessibilityPerformPress())
        XCTAssertTrue(manager.isGroupCollapsed(project.id))

        XCTAssertTrue(try cell(row: groupRow).accessibilityPerformPress(), "重載後的 cell 一樣能按")
        XCTAssertFalse(manager.isGroupCollapsed(project.id))
    }

    func testActivatingWorkspaceRowOrOutOfRangeRowDoesNothing() throws {
        try makeDefaultSidebar()
        let selected = manager.selectedWorkspace?.id

        for row in [0, groupRow + 1, -1, table.numberOfRows] { sidebar.activateRow(row) }

        XCTAssertFalse(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
    }

    /// 真的走 NSTableView 的滑鼠流程：群組列不能選取，動作還是要送到，選取不動。
    func testRealClickOnGroupRowTogglesCollapseWithoutSelecting() throws {
        try makeDefaultSidebar()
        let selected = manager.selectedWorkspace?.id
        let selectedRow = table.selectedRow

        click(row: groupRow)

        XCTAssertTrue(manager.isGroupCollapsed(project.id), "點群組列要收合")
        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
        XCTAssertEqual(table.selectedRow, selectedRow)
    }

    func testRealClickOnWorkspaceRowSelectsIt() throws {
        try makeDefaultSidebar()

        click(row: groupRow + 2)

        XCTAssertEqual(manager.selectedWorkspace?.id, ids["中華系整"])
        XCTAssertEqual(table.selectedRow, groupRow + 2)
        XCTAssertFalse(manager.isGroupCollapsed(project.id))
    }

    /// 收合群組裡選取中的成員排在 X 前面，下面接另一個群組：點 X 之後前一個成員回到隱藏、列往上移，
    /// `clickedRow` 的舊列號此時指到下面的群組列，不能把那個群組收起來。
    func testClickingWorkspaceThatHidesPreviousSelectionDoesNotToggleNextGroup() throws {
        try makeSidebar(
            workspaces: [("a1", project), ("a2", project), ("x", nil), ("b1", otherProject), ("b2", otherProject)],
            selecting: "a1")
        manager.setGroupCollapsed(project.id, true)
        // 群組 l1-ems、a1（選取中）、x、群組 gateway、b1、b2
        XCTAssertEqual(table.numberOfRows, 6)

        click(row: 2)

        XCTAssertEqual(manager.selectedWorkspace?.id, ids["x"])
        XCTAssertEqual(table.numberOfRows, 5, "a1 回到隱藏")
        XCTAssertFalse(manager.isGroupCollapsed(otherProject.id), "不能收合沒點到的群組")
        XCTAssertEqual(table.selectedRow, 1)
    }

    func testGroupRowCannotBeSelected() throws {
        try makeDefaultSidebar()

        XCTAssertFalse(delegate.tableView!(table, shouldSelectRow: groupRow))
        XCTAssertTrue(delegate.tableView!(table, shouldSelectRow: 0))
        XCTAssertTrue(delegate.tableView!(table, shouldSelectRow: groupRow + 1))
    }

    // MARK: - 狀態欄

    func testExpandedGroupRowHidesStatusCollapsedShowsHiddenSummary() throws {
        try makeDefaultSidebar()
        for member in members { fakes[ids[member]!]!.isAtShellPrompt = true }
        fakes[ids["苗栗案"]!]!.isAtShellPrompt = false
        sidebar.reload()

        let expanded = try badge(row: groupRow)
        XCTAssertNil(expanded.status, "展開時不顯示")
        XCTAssertEqual(expanded.alphaValue, 0, "留寬但隱藏")
        XCTAssertFalse(expanded.isHidden, "isHidden 會讓 NSStackView 收掉欄位")

        manager.setGroupCollapsed(project.id, true)
        XCTAssertEqual(try badge(row: groupRow).status, .running, "被藏的成員有一個在跑")
        XCTAssertEqual(try badge(row: groupRow).alphaValue, 1)

        fakes[ids["苗栗案"]!]!.isAtShellPrompt = true
        sidebar.reload()
        XCTAssertEqual(try badge(row: groupRow).status, .idle, "全部閒置")

        manager.setGroupCollapsed(project.id, false)
        XCTAssertNil(try badge(row: groupRow).status)
        XCTAssertNil(try badge(row: groupRow).toolTip, "重用的 cell 不留收合時的狀態 tooltip")
    }

    /// The Fixed Column Rule：群組列、成員、未分組的狀態欄都在同一個 x、同樣 52pt，群組名稱對齊未分組的名稱。
    func testStatusColumnLinesUpAcrossRowKinds() throws {
        try makeDefaultSidebar()
        layoutWindow()
        let rows = [groupRow, groupRow + 1, 0]

        let frames = try rows.map { row -> NSRect in
            let cell = try cell(row: row)
            cell.layoutSubtreeIfNeeded()
            let badge = try badge(row: row)
            return badge.convert(badge.bounds, to: cell)
        }

        XCTAssertEqual(Set(frames.map(\.minX)).count, 1, "\(frames)")
        XCTAssertEqual(frames.map(\.width), [StatusBadge.fullWidth, StatusBadge.fullWidth, StatusBadge.fullWidth])
        XCTAssertEqual(try nameX("l1-ems", row: groupRow), try nameX("站場模擬器", row: 0), "群組名稱對齊未分組的名稱")
    }

    // MARK: - 成員的名稱

    func testMemberNameIndentedAndTruncatesMiddleWithTooltip() throws {
        try makeDefaultSidebar()
        layoutWindow()

        func assertLabels() throws {
            let member = try label("茂林案", row: try rowIndex(of: "茂林案"))
            XCTAssertEqual(member.lineBreakMode, .byTruncatingMiddle)
            XCTAssertEqual(member.toolTip, "茂林案", "完整名稱")
            let ungrouped = try label("站場模擬器", row: 0)
            XCTAssertEqual(ungrouped.lineBreakMode, .byTruncatingTail, "未分組維持尾端截斷")
            XCTAssertNil(ungrouped.toolTip, "未分組不變")
            XCTAssertEqual(
                try nameX("茂林案", row: try rowIndex(of: "茂林案")) - (try nameX("站場模擬器", row: 0)), 8, accuracy: 0.5,
                "名稱多內縮 8pt")
        }

        try assertLabels()
        // cell 會重用，換列之後成員與未分組的設定不能互相殘留。
        manager.setGroupCollapsed(project.id, true)
        manager.selectWorkspace(ids["茂林案"]!)
        layoutWindow()
        try assertLabels()
        manager.setGroupCollapsed(project.id, false)
        layoutWindow()
        try assertLabels()
    }

    func testGroupRowSpokenLabelAndTooltip() throws {
        try makeDefaultSidebar()
        XCTAssertEqual(try cell(row: groupRow).accessibilityLabel(), "l1-ems，群組，5 個 Workspace，已展開")

        manager.setGroupCollapsed(project.id, true)
        XCTAssertEqual(try cell(row: groupRow).accessibilityLabel(), "l1-ems，群組，5 個 Workspace，已收合", "沒人等你就不念")

        fakes[ids["茂林案"]!]!.simulateAttention(.bell)
        sidebar.reload()
        let row = try cell(row: groupRow)
        XCTAssertEqual(row.accessibilityLabel(), "l1-ems，群組，5 個 Workspace，1 個在等你，已收合")
        XCTAssertEqual(row.toolTip, "l1-ems\n5 個 Workspace", "完整名稱與成員數")
    }

    // MARK: - 列變動

    func testRowsShiftingAboveSelectionDoesNotChangeSelectedWorkspace() throws {
        try makeDefaultSidebar()
        manager.setGroupCollapsed(project.id, true)
        let selected = try XCTUnwrap(ids["部署"])
        manager.selectWorkspace(selected)
        let rowBefore = table.selectedRow
        XCTAssertEqual(rowBefore, try rowIndex(of: "部署"))

        // 收合、選取最後一個成員；前面被藏的成員響鈴，列出現在選取列上方
        let fake = try XCTUnwrap(fakes[ids["茂林案"]!])
        fake.simulateAttention(.bell)
        sidebar.reload()

        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
        XCTAssertEqual(table.selectedRow, try rowIndex(of: "部署"))
        XCTAssertEqual(table.selectedRow, rowBefore + 1, "選取跟著 Workspace 往下移")
    }

    /// 收合讓列數變少：表格留著的舊選取列號超出範圍或指到別列時，都不能切換 Workspace。
    func testCollapsingGroupAboveSelectionKeepsSelectedWorkspace() throws {
        try makeDefaultSidebar()
        let selected = try XCTUnwrap(ids["splex"])
        manager.selectWorkspace(selected)
        XCTAssertEqual(table.selectedRow, 8)

        manager.setGroupCollapsed(project.id, true)

        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
        XCTAssertEqual(table.selectedRow, 3)
    }

    func testHiddenMemberTurningWaitFlashesWhenItAppears() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "系統開著減少動態效果，不播放閃爍")
        try makeDefaultSidebar()
        manager.setGroupCollapsed(project.id, true)
        layoutWindow()
        XCTAssertFalse((0..<table.numberOfRows).contains { visibleTexts(row: $0).contains("茂林案") }, "收合時藏起來")

        try XCTUnwrap(fakes[ids["茂林案"]!]).simulateAttention(.bell)
        sidebar.reload()
        // 閃爍動畫只有 0.12 秒，不能等版面動畫結束再檢查。
        window?.contentView?.layoutSubtreeIfNeeded()

        let badge = try badge(row: try rowIndex(of: "茂林案"))
        XCTAssertEqual(badge.status, .waiting)
        XCTAssertTrue(badge.isFlashing, "列出現時收到轉變前的狀態（RUN），由非 WAIT 變 WAIT 要閃一次")
    }

    func testReloadWithSameRowsDoesNotReloadTable() throws {
        try makeDefaultSidebar()
        manager.setGroupCollapsed(project.id, true)
        for member in members { fakes[ids[member]!]!.isAtShellPrompt = false }
        sidebar.reload()
        try cell(row: groupRow).toolTip = "未重載"
        try label("站場模擬器", row: 0).toolTip = "未重載"

        sidebar.reload()
        // 被藏的成員狀態改變、但其他成員還在跑，彙總不變：列相等，也不重載。
        fakes[ids["茂林案"]!]!.isAtShellPrompt = true
        sidebar.reload()

        XCTAssertEqual(try cell(row: groupRow).toolTip, "未重載", "Row 相等時不呼叫 reloadData，防止 Sidebar 閃爍")
        XCTAssertEqual(try label("站場模擬器", row: 0).toolTip, "未重載")
    }

    /// `workspaces.json` 有重複的 WorkspaceID（手動編輯、合併衝突）時，App 啟動後第一次重載不能當掉。
    func testReloadSurvivesDuplicateWorkspaceIDsInDocument() throws {
        let id = WorkspaceID()
        var document = WorkspaceDocument()
        document.workspaces = ["甲", "乙"].map { name in
            WorkspaceModel(
                id: id, name: name, projectID: nil, workingDirectory: "/a/\(name)",
                createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
        }
        document.selectedWorkspaceID = id
        manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true })
        manager.restoreSessionsFromLastRun()
        sidebar = WorkspaceSidebarViewController(manager: manager)
        let window = AlwaysKeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = sidebar
        self.window = window
        table = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)

        sidebar.reload()

        XCTAssertEqual(table.numberOfRows, 2, "兩筆都列出來，不當掉")
    }

    // MARK: - 捲動

    /// 使用者捲離選取列時，上方被藏的成員轉 WAIT 只改列號，不能把清單拉回選取列，剛出現的 WAIT 列才不會被捲走。
    func testHiddenMemberAppearingAboveSelectionDoesNotScrollList() throws {
        try makeDefaultSidebar(height: Self.shortWindowHeight)
        manager.setGroupCollapsed(project.id, true)
        manager.selectWorkspace(try XCTUnwrap(ids["部署"]))
        let selectedRow = table.selectedRow
        scrollList(toY: 0)
        let origin = scrollOrigin
        XCTAssertFalse(isRowFullyVisible(selectedRow), "前提：已經捲離選取列：\(visibleListRect)")

        try XCTUnwrap(fakes[ids["茂林案"]!]).simulateAttention(.bell)
        sidebar.reload()

        XCTAssertEqual(table.selectedRow, selectedRow + 1, "列號照舊更新")
        XCTAssertEqual(scrollOrigin, origin, "選取的 Workspace 沒變就不捲動")
    }

    /// 2 秒一輪的狀態更新最常見：別的 Workspace 狀態改變讓表格重載，列號都沒變，也不能把清單拉回選取列。
    func testStatusChangeOnOtherRowDoesNotScrollList() throws {
        try makeDefaultSidebar(height: Self.shortWindowHeight)
        manager.selectWorkspace(try XCTUnwrap(ids["部署"]))
        let selectedRow = table.selectedRow
        scrollList(toY: 0)
        let origin = scrollOrigin
        XCTAssertFalse(isRowFullyVisible(selectedRow), "前提：已經捲離選取列：\(visibleListRect)")

        try XCTUnwrap(fakes[ids["站場模擬器"]!]).isAtShellPrompt = true
        sidebar.reload()

        XCTAssertEqual(try badge(row: 0).status, .idle, "前提：別列的狀態真的變了")
        XCTAssertEqual(table.selectedRow, selectedRow)
        XCTAssertEqual(scrollOrigin, origin, "選取的 Workspace 沒變就不捲動")
    }

    /// 點群組列展開會把選取列推出畫面：清單不能捲動，群組列留在游標下，原地再點一下還是收合，不會切換 Workspace。
    func testClickingGroupRowDoesNotScrollListSoSecondClickStaysOnGroupRow() throws {
        try makeDefaultSidebar(height: Self.shortWindowHeight)
        manager.setGroupCollapsed(project.id, true)
        let selected = try XCTUnwrap(ids["splex"])
        manager.selectWorkspace(selected)
        scrollList(toY: table.rect(ofRow: groupRow).minY)
        let origin = scrollOrigin
        XCTAssertTrue(isRowFullyVisible(groupRow), "前提：群組列在畫面上：\(visibleListRect)")

        click(row: groupRow)

        XCTAssertFalse(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(table.selectedRow, 8, "選取列被推到下面，列號照舊更新")
        XCTAssertFalse(isRowFullyVisible(8), "前提：選取列被推出畫面")
        XCTAssertEqual(scrollOrigin, origin, "點群組列不捲動")

        click(row: groupRow)

        XCTAssertTrue(manager.isGroupCollapsed(project.id), "原地再點一下還是點到群組列")
        XCTAssertEqual(manager.selectedWorkspace?.id, selected, "不切換 Workspace")
    }

    /// `⌥⌘S` 的選單貼在選取列下方；使用者把選取列捲出畫面時，貼過去會看不到，改在視窗中央彈出（nil）。
    func testSSHMenuAnchorsToSelectedRowOnlyWhenVisible() throws {
        try makeDefaultSidebar(height: Self.shortWindowHeight)
        manager.selectWorkspace(try XCTUnwrap(ids["部署"]))
        let selectedRow = table.selectedRow
        scrollList(toY: 0)
        XCTAssertFalse(isRowFullyVisible(selectedRow), "前提：選取列捲出畫面：\(visibleListRect)")

        XCTAssertNil(sidebar.sshMenuAnchor, "看不到選取列時改在視窗中央")

        table.scrollRowToVisible(selectedRow)
        XCTAssertTrue(isRowFullyVisible(selectedRow), "前提：選取列在畫面上")
        let rect = table.rect(ofRow: selectedRow)
        XCTAssertEqual(sidebar.sshMenuAnchor, NSPoint(x: rect.minX, y: rect.maxY))
    }

    func testSelectingOffscreenMemberScrollsItIntoView() throws {
        try makeDefaultSidebar(height: Self.shortWindowHeight)
        let target = try rowIndex(of: "部署")
        scrollList(toY: 0)
        XCTAssertFalse(isRowFullyVisible(target), "前提：目標在畫面外：\(visibleListRect)")

        manager.selectWorkspace(try XCTUnwrap(ids["部署"]))

        XCTAssertTrue(isRowFullyVisible(target), "切換選取要捲到看得見")
    }

    /// 跳到被藏的成員時，前一個選取的成員回到隱藏，新的成員可能剛好落在同一個列號；列號沒變，但選取換了，還是要捲過去。
    func testJumpingToHiddenMemberAtSameRowScrollsIntoView() throws {
        try makeDefaultSidebar(height: Self.shortWindowHeight)
        manager.setGroupCollapsed(project.id, true)
        manager.selectWorkspace(try XCTUnwrap(ids["茂林案"]))
        let row = table.selectedRow
        scrollList(toY: 0)
        XCTAssertFalse(isRowFullyVisible(row), "前提：選取列在畫面外：\(visibleListRect)")

        manager.selectWorkspace(try XCTUnwrap(ids["苗栗案"]))

        XCTAssertEqual(table.selectedRow, row, "前提：新的成員落在同一個列號")
        XCTAssertTrue(isRowFullyVisible(row), "切換選取要捲到看得見")
    }

    // MARK: - 拖放與右鍵（用識別值，不用列號）

    func testGroupRowIsDraggableAndOffersOnlyExpandCollapse() throws {
        try makeDefaultSidebar()
        layoutWindow()

        XCTAssertNotNil(writer(forRow: groupRow), "群組列可以拖")
        XCTAssertNotNil(writer(forRow: 0), "Workspace 列可以拖")
        XCTAssertEqual(try menuTitles(forRow: groupRow), ["收合"])
        manager.setGroupCollapsed(project.id, true)
        XCTAssertEqual(try menuTitles(forRow: groupRow), ["展開"])
        XCTAssertEqual(try menuTitles(forRow: 0).first, "重新命名…", "Workspace 列的選單換回來")
    }

    func testGroupRowContextMenuOffersExpandCollapse() throws {
        try makeDefaultSidebar()
        let menu = try XCTUnwrap(table.menu(for: mouseEvent(.rightMouseDown, row: groupRow)), "群組列也開選單")
        // 選單顯示前 AppKit 會呼叫 menuNeedsUpdate，用實際點擊的列重建內容。
        sidebar.prepareContextMenu(menu, forRow: groupRow)

        XCTAssertEqual(menu.items.map(\.title), ["收合"])
        perform(menu.items[0])
        XCTAssertTrue(manager.isGroupCollapsed(project.id))
        sidebar.prepareContextMenu(menu, forRow: groupRow)
        XCTAssertEqual(menu.items.map(\.title), ["展開"])
        perform(menu.items[0])
        XCTAssertFalse(manager.isGroupCollapsed(project.id))
    }

    func testRightClickActsOnOriginalWorkspaceAfterRowsShift() throws {
        try makeDefaultSidebar()
        let menu = try XCTUnwrap(table.menu)
        let splexRow = try rowIndex(of: "splex")
        sidebar.prepareContextMenu(menu, forRow: splexRow)

        // 選單開著時群組收合，列往上移；原本的列號現在指到別列。
        manager.setGroupCollapsed(project.id, true)
        XCTAssertNotEqual(try rowIndex(of: "splex"), splexRow)
        let close = try XCTUnwrap(menu.items.first { $0.title.hasPrefix("關閉") })
        perform(close)

        XCTAssertTrue(fakes[ids["splex"]!]!.isClosed, "動作作用在原本的 Workspace")
        XCTAssertFalse(fakes[ids["站場模擬器"]!]!.isClosed)
        XCTAssertFalse(fakes[ids["部署"]!]!.isClosed)
    }

    func testRightClickOnGroupActsOnOriginalGroupAfterRowsShift() throws {
        try makeSidebar(
            workspaces: [("a1", project), ("a2", project), ("b1", otherProject), ("b2", otherProject)], selecting: "a1")
        let menu = try XCTUnwrap(table.menu)
        sidebar.prepareContextMenu(menu, forRow: 0)

        manager.setGroupCollapsed(project.id, true)
        manager.moveWorkspaces([ids["a1"]!, ids["a2"]!], before: nil)
        perform(menu.items[0])

        XCTAssertFalse(manager.isGroupCollapsed(project.id), "原本是收合，再點一次展開")
        XCTAssertFalse(manager.isGroupCollapsed(otherProject.id), "不能動到現在落在第 0 列的群組")
    }

    func testGroupRowDragMovesWholeBlock() throws {
        try makeDefaultSidebar()
        let drag = try beginDrag(row: groupRow)

        // 拖到最後面（splex 之後）
        XCTAssertEqual(validate(drag, row: table.numberOfRows), .move)
        XCTAssertTrue(accept(drag, row: table.numberOfRows))

        XCTAssertEqual(manager.workspaces.map(\.id), ["站場模擬器", "設備模擬器", "splex"].map { ids[$0]! } + members.map { ids[$0]! })
        sidebar.finishDrag()
    }

    func testCollapsedGroupDragMovesHiddenMembersToo() throws {
        try makeDefaultSidebar()
        manager.setGroupCollapsed(project.id, true)
        let drag = try beginDrag(row: groupRow)
        let rowCount = table.numberOfRows

        XCTAssertTrue(accept(drag, row: rowCount))

        XCTAssertEqual(manager.workspaces.map(\.id), ["站場模擬器", "設備模擬器", "splex"].map { ids[$0]! } + members.map { ids[$0]! })
    }

    func testCollapsedMemberCannotBeDragged() throws {
        try makeDefaultSidebar()
        manager.setGroupCollapsed(project.id, true)
        manager.selectWorkspace(ids["苗栗案"]!)
        let visibleMemberRow = try rowIndex(of: "苗栗案")

        XCTAssertNil(writer(forRow: visibleMemberRow))
        manager.setGroupCollapsed(project.id, false)
        XCTAssertNotNil(writer(forRow: try rowIndex(of: "苗栗案")), "展開後可以在群組內拖")
    }

    func testDropAtEndBeyondDocumentCountWorks() throws {
        try makeDefaultSidebar()
        // 收合後可見列比文件少，放在最後面的列號（可見列數）小於文件索引；展開時反過來，驗證兩者互不相干。
        manager.setGroupCollapsed(project.id, true)
        manager.selectWorkspace(ids["站場模擬器"]!)
        let drag = try beginDrag(row: 0)

        XCTAssertEqual(validate(drag, row: table.numberOfRows), .move)
        XCTAssertTrue(accept(drag, row: table.numberOfRows))

        XCTAssertEqual(manager.workspaces.last?.id, ids["站場模擬器"], "放到尾端真的移動")
    }

    func testMemberDropOutsideOwnGroupIsRejected() throws {
        try makeDefaultSidebar()
        let drag = try beginDrag(row: groupRow + 1)

        XCTAssertEqual(validate(drag, row: 0), [], "成員不能離開群組")
        XCTAssertFalse(accept(drag, row: 0))
        XCTAssertEqual(manager.workspaces.map(\.name), ["站場模擬器", "設備模擬器"] + members + ["splex"])
    }

    func testDragIsForgottenWhenSessionEnds() throws {
        try makeDefaultSidebar()
        let drag = try beginDrag(row: 0)
        XCTAssertEqual(validate(drag, row: 2), .move)

        sidebar.finishDrag()

        XCTAssertEqual(validate(drag, row: 2), [], "拖曳結束後不再接受")
    }

    func testTerminalTransferOntoGroupRowIsRejected() throws {
        try makeDefaultSidebar()
        let pane = try XCTUnwrap(manager.workspace(ids["站場模擬器"]!)?.selectedTab?.activePaneID)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexDragTest-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([TerminalTransfer.pane(pane).pasteboardItem])
        let drag = SidebarFakeDraggingInfo(pasteboard: pasteboard, source: nil)

        XCTAssertEqual(
            table.dataSource?.tableView?(table, validateDrop: drag, proposedRow: groupRow, proposedDropOperation: .on), [])
        XCTAssertEqual(
            table.dataSource?.tableView?(table, validateDrop: drag, proposedRow: groupRow + 1, proposedDropOperation: .on), .move,
            "成員列照舊接受")
    }

    // MARK: - 鍵盤

    func testLeftArrowCollapsesAndRightArrowExpandsSelectedMembersGroup() throws {
        try makeDefaultSidebar()
        manager.selectWorkspace(try XCTUnwrap(ids["苗栗案"]))
        let selectedBefore = manager.selectedWorkspace?.id

        pressArrow(keyCode: 123)

        XCTAssertTrue(manager.isGroupCollapsed(project.id), "← 收合選取成員所在的群組")
        XCTAssertEqual(manager.selectedWorkspace?.id, selectedBefore, "收合不改選取")

        pressArrow(keyCode: 124)

        XCTAssertFalse(manager.isGroupCollapsed(project.id), "→ 展開")
    }

    func testArrowsPassThroughWhenSelectionIsNotInAGroup() throws {
        try makeDefaultSidebar()
        let selectedBefore = manager.selectedWorkspace?.id

        pressArrow(keyCode: 123)
        pressArrow(keyCode: 124)

        XCTAssertFalse(manager.isGroupCollapsed(project.id), "選取的 Workspace 不在群組內，不改任何群組")
        XCTAssertEqual(manager.selectedWorkspace?.id, selectedBefore)
    }

    // MARK: - 輔助
    private func pressArrow(keyCode: UInt16) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)
        table.keyDown(with: try! XCTUnwrap(event))
    }


    /// 矮到清單只放得下約兩列（約 130pt）：捲到頂端時，群組列之後的列都在畫面外，才看得出有沒有捲動。
    private static let shortWindowHeight: CGFloat = 270

    private func makeDefaultSidebar(height: CGFloat = 1000) throws {
        let members = members.map { (name: $0, project: Optional(project)) }
        try makeSidebar(
            workspaces: [("站場模擬器", nil), ("設備模擬器", nil)] + members + [("splex", nil)],
            selecting: "站場模擬器", height: height)
    }

    /// 走真實的通知路徑：Manager 的變更和主視窗一樣同步重載 Sidebar。
    private func makeSidebar(
        workspaces: [(name: String, project: ProjectModel?)], selecting selected: String, width: CGFloat = 260,
        height: CGFloat = 1000, projects extraProjects: [ProjectModel] = []
    ) throws {
        var document = WorkspaceDocument()
        document.projects = [project, otherProject] + extraProjects
        manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true })
        for workspace in workspaces {
            let id = try manager.createWorkspace(
                name: workspace.name, workingDirectory: workspace.project?.rootDirectory ?? "/a/\(workspace.name)",
                linkToProject: false, projectID: workspace.project?.id)
            ids[workspace.name] = id
            fakes[id] = try XCTUnwrap(engine.createdSessions.last)
        }
        manager.selectWorkspace(try XCTUnwrap(ids[selected]))

        sidebar = WorkspaceSidebarViewController(manager: manager)
        let window = AlwaysKeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = sidebar
        // 指定 contentViewController 時視窗會改成 View 的大小，要在之後才設定。
        window.setContentSize(NSSize(width: width, height: height))
        self.window = window
        table = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)
        manager.onChange = { [weak sidebar] _ in sidebar?.reload() }
        sidebar.reload()
        layoutWindow()
    }

    private func writer(forRow row: Int) -> NSPasteboardWriting? {
        table.dataSource?.tableView?(table, pasteboardWriterForRow: row)
    }

    private func menuTitles(forRow row: Int) throws -> [String] {
        let menu = try XCTUnwrap(table.menu)
        sidebar.prepareContextMenu(menu, forRow: row)
        return menu.items.map(\.title)
    }

    private func perform(_ item: NSMenuItem) {
        NSApp.sendAction(item.action!, to: item.target, from: item)
    }

    /// 模擬從第 `row` 列開始拖曳：寫進剪貼簿，來源是這個清單。
    private func beginDrag(row: Int) throws -> SidebarFakeDraggingInfo {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexDragTest-\(UUID().uuidString)"))
        addTeardownBlock { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([try XCTUnwrap(writer(forRow: row), "第 \(row) 列要能拖")])
        return SidebarFakeDraggingInfo(pasteboard: pasteboard, source: table)
    }

    private func validate(_ drag: SidebarFakeDraggingInfo, row: Int) -> NSDragOperation {
        table.dataSource?.tableView?(table, validateDrop: drag, proposedRow: row, proposedDropOperation: .above) ?? []
    }

    private func accept(_ drag: SidebarFakeDraggingInfo, row: Int) -> Bool {
        table.dataSource?.tableView?(table, acceptDrop: drag, row: row, dropOperation: .above) ?? false
    }

    private func layoutWindow() {
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    private var scrollOrigin: NSPoint {
        layoutWindow()
        return table.enclosingScrollView?.contentView.bounds.origin ?? .zero
    }

    private var visibleListRect: NSRect {
        layoutWindow()
        return table.enclosingScrollView?.documentVisibleRect ?? .zero
    }

    /// 視窗要在畫面上：`scrollRowToVisible` 看的是 `visibleRect`，視窗沒顯示時是空的，捲動量就不是真實的值。
    private func scrollList(toY y: CGFloat) {
        window?.orderFront(nil)
        layoutWindow()
        table.scroll(NSPoint(x: 0, y: y))
    }

    private func isRowFullyVisible(_ row: Int) -> Bool {
        visibleListRect.contains(table.rect(ofRow: row))
    }

    private func cell(row: Int) throws -> NSView {
        try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true), "第 \(row) 列沒有 cell")
    }

    private func visibleTexts(row: Int) -> [String] {
        descendants(of: NSTextField.self, in: table.view(atColumn: 0, row: row, makeIfNecessary: true))
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }.map(\.stringValue)
    }

    private func label(_ text: String, row: Int) throws -> NSTextField {
        try XCTUnwrap(descendants(of: NSTextField.self, in: try cell(row: row)).first { $0.stringValue == text },
                      "第 \(row) 列沒有「\(text)」：\(visibleTexts(row: row))")
    }

    private func badge(row: Int) throws -> StatusBadge {
        try XCTUnwrap(descendants(of: StatusBadge.self, in: try cell(row: row)).first)
    }

    private func chevron(row: Int) throws -> NSImageView {
        try XCTUnwrap(descendants(of: NSImageView.self, in: try cell(row: row)).last {
            !$0.isHiddenOrHasHiddenAncestor && $0.image != nil && !isInsideBadge($0)
        })
    }

    private func isInsideBadge(_ view: NSView) -> Bool {
        var current = view.superview
        while let ancestor = current {
            if ancestor is StatusBadge { return true }
            current = ancestor.superview
        }
        return false
    }

    private func isShowingSymbol(_ symbol: String, row: Int) throws -> Bool {
        let expected = try XCTUnwrap(NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
        return try chevron(row: row).image?.tiffRepresentation == expected.tiffRepresentation
    }

    /// 文字實際的起點，換算到 cell 座標。
    private func nameX(_ text: String, row: Int) throws -> CGFloat {
        let cell = try cell(row: row)
        cell.layoutSubtreeIfNeeded()
        let label = try label(text, row: row)
        return label.convert(label.bounds, to: cell).minX
    }

    private func rowIndex(of name: String) throws -> Int {
        try XCTUnwrap((0..<table.numberOfRows).first { visibleTexts(row: $0).contains(name) }, "看不到「\(name)」")
    }

    private func mouseEvent(_ type: NSEvent.EventType, row: Int, clickCount: Int = 1) -> NSEvent {
        let rect = table.rect(ofRow: row)
        return NSEvent.mouseEvent(
            with: type, location: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: clickCount, pressure: 1)!
    }

    /// 走 NSTableView 真正的滑鼠流程：它在 mouseDown 裡用追蹤迴圈等放開，所以先把放開事件排進佇列。
    private func click(row: Int, clickCount: Int = 1) {
        window?.makeFirstResponder(table)
        let down = mouseEvent(.leftMouseDown, row: row, clickCount: clickCount)
        window?.postEvent(mouseEvent(.leftMouseUp, row: row, clickCount: clickCount), atStart: false)
        table.mouseDown(with: down)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

/// NSTableView 只在 key window 處理點擊，而測試程序在背景，真的視窗成不了 key。
private final class AlwaysKeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

/// 代替系統的拖曳資訊：只提供剪貼簿與拖曳來源。
@MainActor
private final class SidebarFakeDraggingInfo: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let draggingLocation: NSPoint = .zero

    init(pasteboard: NSPasteboard, source: Any?) {
        draggingPasteboard = pasteboard
        draggingSource = source
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 0 }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

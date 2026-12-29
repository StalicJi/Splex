import AppKit
import XCTest
@testable import Splex

/// Sidebar 的群組列（spec 第 4 節、4.1、4.3）：列高與內容、點擊只收合、不能選取、收合時的整組狀態、成員的名稱、
/// 群組前後的留白、選取卡片（包住 SSH 列、選取被收起來時畫在群組列），以及列變動時選取與閃爍都不能跟著跑掉。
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

    /// 群組列 32pt，上方再留 10pt 白（算在列高裡）；收合時群組列也是群組的最後一列，下方再留 10pt。
    func testGroupRowIs32PointsPlusGapsAndShowsNameCountAndChevron() throws {
        try makeDefaultSidebar()

        XCTAssertEqual(delegate.tableView!(table, heightOfRow: groupRow), 32 + 10)
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: 0), 60, "未分組的 Workspace 沿用 60pt")
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: groupRow + 1), 60, "成員沿用 60pt")
        XCTAssertEqual(visibleTexts(row: groupRow), ["l1-ems", "5 個"])
        XCTAssertTrue(try isShowingSymbol("chevron.down", row: groupRow), "展開時朝下")

        manager.setGroupCollapsed(project.id, true)

        XCTAssertEqual(delegate.tableView!(table, heightOfRow: groupRow), 32 + 10 + 10)
        XCTAssertTrue(try isShowingSymbol("chevron.right", row: groupRow), "收合時朝右")
        let cell = try cell(row: groupRow)
        cell.layoutSubtreeIfNeeded()
        let count = try label("5 個", row: groupRow)
        let chevron = try chevron(row: groupRow)
        XCTAssertLessThanOrEqual(count.convert(count.bounds, to: cell).maxX, chevron.convert(chevron.bounds, to: cell).minX,
                                 "chevron 在列尾，成員數在它前面")
        XCTAssertLessThanOrEqual(chevron.convert(chevron.bounds, to: cell).maxX, cell.bounds.maxX)
    }

    func testSingleMemberGroupsShowCountIndentationAndShortcuts() throws {
        let missing = ProjectModel(id: ProjectID(), name: "D", rootDirectory: "/missing")
        var document = WorkspaceDocument()
        document.projects = [project, otherProject]
        document.workspaces = [
            storedWorkspace("S"), storedWorkspace("W", linkedTo: project),
            storedWorkspace(otherProject.name, linkedTo: otherProject), storedWorkspace("D", linkedTo: missing),
        ]
        try makeSidebar(document: document)

        XCTAssertEqual(table.numberOfRows, 6)
        XCTAssertEqual(visibleTexts(row: 1), [project.name, "1 個"])
        XCTAssertEqual(visibleTexts(row: 3), [otherProject.name, "1 個"])
        let rows = [(0, "S"), (2, "W"), (4, otherProject.name), (5, "D")]
        for (index, workspace) in rows.enumerated() {
            let (row, name) = workspace
            XCTAssertTrue(visibleTexts(row: row).contains(name))
            XCTAssertTrue(visibleTexts(row: row).contains("⌘\(index + 1)"))
        }
        let standaloneX = try nameX("S", row: 0)
        XCTAssertEqual(try nameX("W", row: 2) - standaloneX, 8, accuracy: 0.5)
        XCTAssertEqual(try nameX(otherProject.name, row: 4) - standaloneX, 8, accuracy: 0.5)
        XCTAssertEqual(try nameX("D", row: 5), standaloneX, accuracy: 0.5)
    }

    func testOnlyTaskIsGroupedWhileUnlinkedMainWorkspaceKeepsItsShortcut() throws {
        var document = WorkspaceDocument()
        document.projects = [project]
        var task = storedWorkspace("T", linkedTo: project)
        task.workingDirectory = project.rootDirectory + ".worktrees/t"
        document.workspaces = [storedWorkspace("主 Workspace"), task]
        try makeSidebar(document: document)

        XCTAssertEqual(table.numberOfRows, 3)
        XCTAssertTrue(visibleTexts(row: 0).contains("主 Workspace"))
        XCTAssertTrue(visibleTexts(row: 0).contains("⌘1"))
        XCTAssertEqual(visibleTexts(row: 1), [project.name, "1 個"])
        XCTAssertTrue(visibleTexts(row: 2).contains("T"))
        XCTAssertFalse(visibleTexts(row: 2).contains { $0.hasPrefix("⌘") })
    }

    func testDuplicateProjectIDsRenderOneGroupNamedAfterFirstProject() throws {
        let duplicate = ProjectModel(id: project.id, name: "第二筆", rootDirectory: "/elsewhere")
        var document = WorkspaceDocument()
        document.projects = [project, duplicate]
        document.workspaces = [storedWorkspace("W", linkedTo: duplicate)]
        try makeSidebar(document: document)

        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertEqual(visibleTexts(row: 0), [project.name, "1 個"])
        XCTAssertTrue(visibleTexts(row: 1).contains("W"))
    }

    func testSameNameAndRootWithDistinctProjectIDsCollapseAndDragIndependently() throws {
        let twin = ProjectModel(id: ProjectID(), name: project.name, rootDirectory: project.rootDirectory)
        let first = storedWorkspace("甲", linkedTo: project)
        let second = storedWorkspace("乙", linkedTo: twin)
        var document = WorkspaceDocument()
        document.projects = [project, twin]
        document.workspaces = [first, second]
        try makeSidebar(document: document)

        XCTAssertEqual(table.numberOfRows, 4)
        XCTAssertEqual(visibleTexts(row: 0), [project.name, "1 個"])
        XCTAssertEqual(visibleTexts(row: 2), [project.name, "1 個"])
        sidebar.activateRow(0)
        XCTAssertTrue(manager.isGroupCollapsed(project.id))
        XCTAssertFalse(manager.isGroupCollapsed(twin.id))
        XCTAssertEqual(table.numberOfRows, 3)
        XCTAssertFalse((0..<table.numberOfRows).contains { visibleTexts(row: $0).contains("甲") })
        XCTAssertTrue(visibleTexts(row: 2).contains("乙"))

        let drag = try beginDrag(row: 0)
        let drop = try XCTUnwrap(SidebarLayout.drop(
            proposedRow: table.numberOfRows, dragging: .group(project.id), entries: currentLayout(),
            workspaces: manager.workspaces))
        XCTAssertEqual(validate(drag, row: table.numberOfRows), .move)
        XCTAssertTrue(accept(drag, row: drop.row))
        XCTAssertEqual(manager.workspaces.map(\.id), [second.id, first.id])
        XCTAssertEqual(visibleTexts(row: 0), [project.name, "1 個"])
        XCTAssertEqual(visibleTexts(row: 2).last, "1 個")
        XCTAssertTrue(visibleTexts(row: 1).contains("乙"))
    }

    func testReloadSurvivesDuplicateWorkspaceIDsWithOneLinkedWorkspace() throws {
        let linked = storedWorkspace("甲", linkedTo: project)
        let unlinked = WorkspaceModel(
            id: linked.id, name: "乙", projectID: nil, workingDirectory: "/a/elsewhere",
            createdAt: linked.createdAt, updatedAt: linked.updatedAt)
        var document = WorkspaceDocument()
        document.projects = [project]
        document.workspaces = [linked, unlinked]
        try makeSidebar(document: document)

        sidebar.reload()
    }

    /// 提示一行放得下時維持 60pt，不然下面空一大塊；放不下才加高到 74pt 換兩行。Sidebar 拖寬後重新判斷。
    func testNoticeRowGrowsOnlyWhenTextNeedsTwoLines() throws {
        try makeSidebar(workspaces: [("a", nil), ("b", nil)], selecting: "a", width: 240)
        let b = try XCTUnwrap(ids["b"])
        let pane = try XCTUnwrap(manager.workspace(b)?.selectedTab?.activePaneID)
        let session = try XCTUnwrap(manager.sessionID(for: pane, in: b))

        _ = manager.raiseAgentAlert(.failed(agentID: "x", name: "lint", reason: nil), for: session)
        layoutWindow()
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: 1), 60, "「子代理失敗：lint」一行放得下")

        let long = "已經把登入 API 的錯誤處理改好，測試全部通過，接下來要不要順便整理 log 的格式？"
        _ = manager.raiseAgentAlert(.answered(long, at: Date()), for: session)
        layoutWindow()
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: 1), 74, "長的回答要兩行")
    }

    /// 右側只寫成員數，不寫 ⌘ 編號範圍（「5 個 · ⌘2–6」的 6 會被看成數量）：
    /// 有成員排得到編號、沒有成員排得到編號，Sidebar 寬或窄，都一樣。
    func testGroupRowShowsOnlyMemberCountWhetherOrNotMembersAreNumbered() throws {
        let oneNumbered = (1...8).map { "w\($0)" }.map { (name: $0, project: ProjectModel?.none) }
        try makeSidebar(
            workspaces: oneNumbered + [("g1", project), ("g2", project)], selecting: "w1", width: 360)
        XCTAssertEqual(visibleTexts(row: 8), ["l1-ems", "2 個"], "g1 排得到 ⌘9，也不寫編號")

        let noneNumbered = (1...9).map { "w\($0)" }.map { (name: $0, project: ProjectModel?.none) }
        try makeSidebar(workspaces: noneNumbered + [("g1", project), ("g2", project)], selecting: "w1")
        XCTAssertEqual(visibleTexts(row: 9), ["l1-ems", "2 個"])
    }

    /// 群組列像標題：32pt（加上方留白）、粗體名稱、名稱前一個灰色資料夾圖示，右側是成員數。
    func testGroupRowIs32PointsBoldWithFolderIconAndCount() throws {
        try makeTwoToSixSidebar()
        let row = 1

        XCTAssertEqual(delegate.tableView!(table, heightOfRow: row), 32 + 10)
        let name = try label("l1-ems", row: row)
        XCTAssertEqual(name.font, Typography.textEmphasized)
        XCTAssertEqual(visibleTexts(row: row), ["l1-ems", "5 個"], "5 個成員，編號 2～6 不寫出來")

        let cell = try cell(row: row)
        cell.layoutSubtreeIfNeeded()
        let icon = try folderIcon(row: row)
        XCTAssertEqual(icon.contentTintColor, .secondaryLabelColor)
        let iconFrame = icon.convert(icon.bounds, to: cell)
        let nameFrame = name.convert(name.bounds, to: cell)
        XCTAssertLessThanOrEqual(iconFrame.maxX, nameFrame.minX, "圖示在名稱前面")
        XCTAssertEqual(iconFrame.midY, nameFrame.midY, accuracy: 2, "和名稱同一行")
    }

    /// Sidebar 的下限 220pt：右側不寫 ⌘ 編號，名稱完整顯示不截斷；展開、收合（狀態欄有字）都一樣。
    /// 收合時 5 個成員都在跑，成員數前面多一組終端機計數（`◐ 5`），名稱仍放得下。
    func testNarrowSidebarShowsCountAndFullName() throws {
        try makeTwoToSixSidebar(width: 220)
        let row = 1

        for isCollapsed in [false, true] {
            manager.setGroupCollapsed(project.id, isCollapsed)
            layoutWindow()
            let state = isCollapsed ? "收合" : "展開"
            XCTAssertEqual(try badge(row: row).status == nil, !isCollapsed, "前提：只有收合時有狀態")
            XCTAssertEqual(
                textsOutsideBadge(row: row), isCollapsed ? ["l1-ems", "5", "5 個"] : ["l1-ems", "5 個"],
                "\(state)：右側不寫 ⌘ 編號")
            try assertNameFits("l1-ems", row: row, "\(state)：名稱完整顯示")
        }
    }

    /// 父層在左、子層在右：資料夾圖示從狀態欄左緣開始（和 Workspace 列狀態符號的左緣同一條線），
    /// 名稱緊接在圖示後面，所以群組名稱在成員名稱的左邊。
    func testFolderIconAlignsWithStatusGlyphAndGroupNameSitsLeftOfMemberNames() throws {
        try makeDefaultSidebar()
        layoutWindow()

        XCTAssertEqual(
            try alignmentX(try folderIcon(row: groupRow), row: groupRow), try alignmentX(try statusGlyph(row: 0), row: 0),
            accuracy: 0.5, "資料夾圖示對齊未分組列的狀態符號")
        XCTAssertEqual(
            try alignmentX(try folderIcon(row: groupRow), row: groupRow),
            try alignmentX(try statusGlyph(row: groupRow + 1), row: groupRow + 1), accuracy: 0.5, "也對齊成員的狀態符號")
        let icon = try folderIcon(row: groupRow)
        let name = try label("l1-ems", row: groupRow)
        XCTAssertEqual(
            try alignmentX(name, row: groupRow) - (try alignmentX(icon, row: groupRow)) - icon.alignmentRect(forFrame: icon.frame).width,
            Spacing.tight, accuracy: 0.5, "名稱緊接在圖示後面")
        XCTAssertLessThan(try alignmentX(name, row: groupRow), try alignmentX(try label("茂林案", row: groupRow + 1), row: groupRow + 1))
    }

    /// 收合且有成員在等你：右側是 WAIT 色塊（完整樣式），在名稱右邊、成員數左邊；Sidebar 最窄 220pt 時名稱仍完整。
    func testCollapsedGroupWithWaitingMemberShowsPlateBeforeCount() throws {
        try makeTwoToSixSidebar(width: 220)
        let row = 1
        manager.setGroupCollapsed(project.id, true)
        XCTAssertTrue(try XCTUnwrap(fakes[try XCTUnwrap(ids["苗栗案"])]).simulateAttention(.bell))
        sidebar.reload()
        layoutWindow()

        let badge = try badge(row: row)
        XCTAssertEqual(badge.status, .waiting)
        XCTAssertEqual(badge.symbolName, "circle.fill", "WAIT 是黃色實心圓")
        XCTAssertFalse(badge.isHiddenOrHasHiddenAncestor)
        let cell = try cell(row: row)
        let badgeFrame = badge.convert(badge.bounds, to: cell)
        let name = try label("l1-ems", row: row)
        let count = try label("5 個", row: row)
        XCTAssertGreaterThanOrEqual(badgeFrame.minX, name.convert(name.bounds, to: cell).maxX, "在名稱右邊")
        XCTAssertLessThanOrEqual(badgeFrame.maxX, count.convert(count.bounds, to: cell).minX, "在成員數左邊")
        try assertNameFits("l1-ems", row: row, "220pt 時名稱完整顯示")
        XCTAssertEqual(textsOutsideBadge(row: row), ["l1-ems", "5 個"], "WAIT 色塊佔了寬度，計數先收起來讓名稱放得下")
    }

    /// 收合時顯示整組最優先的狀態（只有符號）；展開時不顯示狀態，也不留寬。
    func testGroupStatusStyleFollowsSummary() throws {
        try makeSidebar(
            workspaces: [("站場模擬器", nil)] + members.map { (name: $0, project: Optional(project)) },
            selecting: "站場模擬器", failing: ["屏東案"])
        let row = 1
        manager.setGroupCollapsed(project.id, true)
        layoutWindow()

        XCTAssertEqual(try badge(row: row).status, .failed)
        XCTAssertFalse(visibleTexts(row: row).contains("FAIL"), "只有符號：\(visibleTexts(row: row))")

        manager.setGroupCollapsed(project.id, false)
        layoutWindow()
        XCTAssertTrue(try badge(row: row).isHiddenOrHasHiddenAncestor, "展開時不顯示")
        let cell = try cell(row: row)
        XCTAssertTrue(
            descendants(of: StatusBadge.self, in: cell).allSatisfy { $0.isHidden },
            "展開時狀態不留寬：隱藏的欄位由 NSStackView 收掉")
        XCTAssertEqual(visibleTexts(row: row), ["l1-ems", "5 個"])
    }

    /// 收合且整組 IDLE：只有符號，沒有狀態字。
    func testCollapsedIdleGroupShowsGlyphOnly() throws {
        try makeDefaultSidebar()
        for member in members { try XCTUnwrap(fakes[try XCTUnwrap(ids[member])]).isAtShellPrompt = true }
        manager.setGroupCollapsed(project.id, true)
        sidebar.reload()
        layoutWindow()

        let badge = try badge(row: groupRow)
        XCTAssertEqual(badge.status, .idle)
        XCTAssertFalse(badge.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(visibleTexts(row: groupRow).contains("IDLE"), "\(visibleTexts(row: groupRow))")
        XCTAssertEqual(visibleTexts(row: groupRow), ["l1-ems", "5 個"])
    }

    func testGroupRowHasNoSelectionCardWhileSelectionIsVisible() throws {
        try makeDefaultSidebar()

        XCTAssertFalse(table.rowView(atRow: groupRow, makeIfNecessary: true) is WorkspaceTableRowView)
        XCTAssertFalse(try rowView(groupRow).isShowingCard, "選取的 Workspace 看得到時，群組列不畫卡片")
        XCTAssertTrue(try rowView(0).isShowingCard)
    }

    /// 名稱太長、Sidebar 是下限 220pt：截斷名稱尾端，資料夾圖示、成員數與 chevron 維持完整。
    func testLongProjectNameTruncatesButKeepsCountAndChevronInNarrowSidebar() throws {
        let longProject = ProjectModel(
            id: ProjectID(), name: "一個名稱長到絕對放不下的 Project 用來確認截斷的位置", rootDirectory: "/a/long")
        try makeSidebar(
            workspaces: [("g1", longProject), ("g2", longProject)], selecting: "g1", width: 220, projects: [longProject])

        let cell = try cell(row: 0)
        cell.layoutSubtreeIfNeeded()
        let name = try label(longProject.name, row: 0)
        let count = try label("2 個", row: 0)
        let chevron = try chevron(row: 0)
        let chevronFrame = chevron.convert(chevron.bounds, to: cell)
        let icon = try folderIcon(row: 0)
        XCTAssertEqual(name.lineBreakMode, .byTruncatingTail)
        XCTAssertLessThan(name.alignmentRect(forFrame: name.frame).width, name.intrinsicContentSize.width, "名稱被截斷")
        XCTAssertGreaterThanOrEqual(icon.frame.width, icon.intrinsicContentSize.width - 0.5, "資料夾圖示不壓縮")
        XCTAssertGreaterThanOrEqual(
            count.alignmentRect(forFrame: count.frame).width, count.intrinsicContentSize.width - 0.5, "成員數不壓縮")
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

    /// 選取的 a1 收在收合的群組裡（卡片在群組列），下面接 x 與另一個群組：點 x 只切換選取，
    /// 選取不影響版面，列數不變，也不能把下面沒點到的群組收起來。
    func testClickingWorkspaceBelowCollapsedGroupDoesNotToggleNextGroup() throws {
        try makeSidebar(
            workspaces: [("a1", project), ("a2", project), ("x", nil), ("b1", otherProject), ("b2", otherProject)],
            selecting: "a1")
        manager.setGroupCollapsed(project.id, true)
        // 群組 l1-ems（卡片）、x、群組 gateway、b1、b2
        XCTAssertEqual(table.numberOfRows, 5)

        click(row: 1)

        XCTAssertEqual(manager.selectedWorkspace?.id, ids["x"])
        XCTAssertEqual(table.numberOfRows, 5, "選取不影響版面")
        XCTAssertFalse(manager.isGroupCollapsed(otherProject.id), "不能收合沒點到的群組")
        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertFalse(try rowView(0).isShowingCard, "卡片離開群組列")
        XCTAssertTrue(try rowView(1).isShowingCard)
    }

    func testGroupRowCannotBeSelected() throws {
        try makeDefaultSidebar()

        XCTAssertFalse(delegate.tableView!(table, shouldSelectRow: groupRow))
        XCTAssertTrue(delegate.tableView!(table, shouldSelectRow: 0))
        XCTAssertTrue(delegate.tableView!(table, shouldSelectRow: groupRow + 1))
    }

    // MARK: - 狀態欄

    /// 展開時不顯示狀態（也不留寬）；收合時是全部成員的彙總。
    func testGroupStatusShowsOnlyWhenCollapsedAndSummarizesAllMembers() throws {
        try makeDefaultSidebar()
        for member in members { fakes[ids[member]!]!.isAtShellPrompt = true }
        fakes[ids["苗栗案"]!]!.isAtShellPrompt = false
        sidebar.reload()

        let expanded = try badge(row: groupRow)
        XCTAssertNil(expanded.status, "展開時不顯示")
        XCTAssertTrue(expanded.isHidden, "不留寬：NSStackView 收掉隱藏的欄位")

        manager.setGroupCollapsed(project.id, true)
        XCTAssertEqual(try badge(row: groupRow).status, .running, "有一個成員在跑")
        XCTAssertFalse(try badge(row: groupRow).isHidden)
        XCTAssertEqual(try badge(row: groupRow).alphaValue, 1)

        fakes[ids["苗栗案"]!]!.isAtShellPrompt = true
        sidebar.reload()
        XCTAssertEqual(try badge(row: groupRow).status, .idle, "全部閒置")

        manager.setGroupCollapsed(project.id, false)
        XCTAssertNil(try badge(row: groupRow).status)
        XCTAssertTrue(try badge(row: groupRow).isHidden)
        XCTAssertNil(try badge(row: groupRow).toolTip, "重用的 cell 不留收合時的狀態 tooltip")
    }

    /// The Fixed Column Rule：成員與未分組的狀態欄在同一個 x、同樣 52pt。群組列是標題，狀態放在右側，
    /// 資料夾圖示的位置見 `testFolderIconAlignsWithStatusGlyphAndGroupNameSitsLeftOfMemberNames`。
    func testStatusColumnLinesUpAcrossWorkspaceRows() throws {
        try makeDefaultSidebar()
        layoutWindow()
        let rows = [groupRow + 1, 0]

        let frames = try rows.map { row -> NSRect in
            let cell = try cell(row: row)
            cell.layoutSubtreeIfNeeded()
            let badge = try badge(row: row)
            return badge.convert(badge.bounds, to: cell)
        }

        XCTAssertEqual(Set(frames.map(\.minX)).count, 1, "\(frames)")
        XCTAssertEqual(frames.map(\.width), [StatusBadge.size, StatusBadge.size])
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
        // cell 會重用，收合（成員的列消失）再展開之後，成員與未分組的設定不能互相殘留。
        manager.setGroupCollapsed(project.id, true)
        manager.selectWorkspace(ids["茂林案"]!)
        layoutWindow()
        XCTAssertEqual(try label("站場模擬器", row: 0).lineBreakMode, .byTruncatingTail)
        XCTAssertNil(try label("站場模擬器", row: 0).toolTip)
        manager.setGroupCollapsed(project.id, false)
        layoutWindow()
        try assertLabels()
    }

    // MARK: - 留白

    /// 群組列上方、群組最後一列下方的留白算在列高裡，由列框把 cell 放在留白以外：群組列的 cell 從留白下方開始，
    /// 最後一個成員的 cell 停在留白上方；選取卡片也不包到留白。
    func testGapsAreRowHeightAndRowViewPlacesCellOutsideThem() throws {
        try makeDefaultSidebar()
        let lastMember = try rowIndex(of: "部署")
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: lastMember), 60 + 10)
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: lastMember + 1), 60, "群組外的 splex 不留白")

        XCTAssertEqual(try cellFrameInRowView(groupRow).minY, 10, "群組列的 cell 從上方留白下面開始")
        XCTAssertEqual(try cellFrameInRowView(groupRow).height, 32)
        XCTAssertEqual(try cellFrameInRowView(lastMember).minY, 0)
        XCTAssertEqual(try cellFrameInRowView(lastMember).height, 60)
        XCTAssertEqual(try badgeFrame(row: lastMember), try badgeFrame(row: 0), "cell 裡的內容和沒有留白的列相同")

        manager.selectWorkspace(try XCTUnwrap(ids["部署"]))
        layoutWindow()
        let card = try XCTUnwrap(try rowView(lastMember).visibleCardFrame)
        XCTAssertLessThanOrEqual(card.maxY, 60 - 4 + 0.5, "卡片停在留白上方：\(card)")
        XCTAssertEqual(card.minY, 4, accuracy: 0.5)

        manager.setGroupCollapsed(project.id, true)
        layoutWindow()
        XCTAssertEqual(try cellFrameInRowView(groupRow).minY, 10, "收合時群組列上下都有留白，cell 在中間")
        XCTAssertEqual(try cellFrameInRowView(groupRow).height, 32)
        let groupCard = try XCTUnwrap(try rowView(groupRow).visibleCardFrame, "選取的部署被收起來，卡片在群組列")
        XCTAssertGreaterThanOrEqual(groupCard.minY, 10)
        XCTAssertLessThanOrEqual(groupCard.maxY, 10 + 32)
    }

    /// Task 18 的分隔線與導引線全部拿掉，群組之間只靠留白：列框裡沒有任何 1pt 的線。
    func testNoSeparatorOrGuideLineViews() throws {
        try makeSidebarWithMemberSSH()
        manager.selectWorkspace(try XCTUnwrap(ids["部署"]))
        layoutWindow()

        for row in 0..<table.numberOfRows {
            let rowView = try rowView(row)
            rowView.layoutSubtreeIfNeeded()
            let lines = descendants(of: NSView.self, in: rowView).filter { view in
                !view.isHiddenOrHasHiddenAncestor && (view.frame.width <= 1 || view.frame.height <= 1)
                    && !(view is NSTextField) && !(view is NSImageView) && view.frame.width + view.frame.height > 2
            }
            XCTAssertEqual(lines, [], "第 \(row) 列不能有線：\(lines.map(\.frame))")
        }
    }

    // MARK: - 選取卡片

    /// 選取的成員被收合藏起來：表格沒有選取列，卡片畫在群組列（群組列仍不能選取），語音加「含目前的 Workspace」；
    /// → 展開後卡片回到該成員，成員成為選取列。
    func testHiddenSelectionDrawsCardOnGroupRowAndExpandingMovesItBack() throws {
        try makeDefaultSidebar()
        manager.selectWorkspace(try XCTUnwrap(ids["苗栗案"]))
        manager.setGroupCollapsed(project.id, true)
        layoutWindow()

        XCTAssertEqual(table.selectedRow, -1, "表格沒有選取列")
        XCTAssertTrue(try rowView(groupRow).isShowingCard)
        XCTAssertEqual(try cardRows(), [groupRow], "只有群組列有卡片")
        XCTAssertFalse(delegate.tableView!(table, shouldSelectRow: groupRow), "群組列仍然不是選取列")
        XCTAssertEqual(
            try cell(row: groupRow).accessibilityLabel(), "l1-ems，群組，5 個 Workspace，終端機 5 個執行中，含目前的 Workspace，已收合")

        pressArrow(keyCode: 124)

        XCTAssertFalse(manager.isGroupCollapsed(project.id), "→ 展開")
        let member = try rowIndex(of: "苗栗案")
        XCTAssertEqual(table.selectedRow, member, "成為選取列")
        XCTAssertEqual(try cardRows(), [member], "卡片回到該成員")
        XCTAssertEqual(try cell(row: groupRow).accessibilityLabel(), "l1-ems，群組，5 個 Workspace，已展開")
    }

    /// 卡片包住選取的 Workspace 和它的 SSH 列：三段列框各畫一段，接起來是一張卡片，
    /// 圓角只在整張卡片的上下兩端；Sidebar 有鍵盤焦點時三段的外框一起加粗。
    func testSelectionCardWrapsSSHRows() throws {
        try makeSidebarWithMemberSSH()
        try XCTUnwrap(table as? SidebarTableView).increasesContrast = false
        try manager.addSSHConnection(
            name: "pj2603018-1", command: SSHCommand.parse("pj2603018-1.invalid").get(), to: try XCTUnwrap(ids["部署"]))
        manager.selectWorkspace(try XCTUnwrap(ids["部署"]))
        layoutWindow()
        let deploy = try rowIndex(of: "部署")
        let rows = [deploy, deploy + 1, deploy + 2]
        XCTAssertEqual(try rowIndex(of: "pj2603018-1"), deploy + 2, "前提：部署底下兩條 SSH 列")

        XCTAssertEqual(try cardRows(), rows)
        XCTAssertEqual(try rows.map { try rowView($0).cardSegment }, [.top, .middle, .bottom])
        let frames = try rows.map { row in
            let view = try rowView(row)
            return view.convert(try XCTUnwrap(view.visibleCardFrame), to: table)
        }
        for (upper, lower) in zip(frames, frames.dropFirst()) {
            XCTAssertEqual(upper.maxY, lower.minY, accuracy: 0.5, "段與段接在一起：\(frames)")
            XCTAssertEqual(upper.minX, lower.minX)
            XCTAssertEqual(upper.width, lower.width)
        }
        let top: CACornerMask = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        let bottom: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        XCTAssertEqual(try rows.map { try rowView($0).cardRoundedCorners }, [top, [], bottom], "只有兩端有圓角")

        let border = TechAccent.border(against: Chrome.selected, in: table.effectiveAppearance)
        XCTAssertEqual(try rows.map { try rowView($0).cardBorderColor }, Array(repeating: border, count: 3))
        XCTAssertEqual(try rows.map { try rowView($0).cardBorderWidth }, [1, 1, 1])
        window?.makeFirstResponder(table)
        XCTAssertEqual(try rows.map { try rowView($0).cardBorderColor }, Array(repeating: border, count: 3))
        XCTAssertEqual(try rows.map { try rowView($0).cardBorderWidth }, [2, 2, 2])
        window?.makeFirstResponder(nil)
        XCTAssertEqual(try rows.map { try rowView($0).cardBorderWidth }, [1, 1, 1])

        let halo = try XCTUnwrap(table.subviews.compactMap { $0 as? AccentHaloView }.first)
        XCTAssertEqual(halo.cardFrame, frames.reduce(.null) { $0.union($1) }, "單一光暈跨過所有接縫")
        XCTAssertFalse(halo.isDescendant(of: try rowView(deploy)), "光暈不在列框的裁切層裡")

    }

    /// 換選取只更新受影響列的列框，不重載表格（Sidebar 曾因重載閃爍）：舊卡片消失、新卡片出現；
    /// 選取換到收合群組裡的成員時，卡片移到群組列，語音也跟著更新。
    func testChangingSelectionMovesCardWithoutReloadingTable() throws {
        try makeDefaultSidebar()
        manager.setGroupCollapsed(project.id, true)
        try cell(row: groupRow).toolTip = "未重載"
        try label("站場模擬器", row: 0).toolTip = "未重載"
        XCTAssertEqual(try cardRows(), [0])

        manager.selectWorkspace(try XCTUnwrap(ids["設備模擬器"]))
        XCTAssertEqual(try cardRows(), [1])
        XCTAssertEqual(table.selectedRow, 1)

        manager.selectWorkspace(try XCTUnwrap(ids["屏東案"]))
        XCTAssertEqual(try cardRows(), [groupRow])
        XCTAssertEqual(table.selectedRow, -1)
        XCTAssertTrue(try XCTUnwrap(try cell(row: groupRow).accessibilityLabel()).contains("含目前的 Workspace"))

        XCTAssertEqual(try cell(row: groupRow).toolTip, "未重載", "換選取不呼叫 reloadData")
        XCTAssertEqual(try label("站場模擬器", row: 0).toolTip, "未重載")
    }

    func testGroupRowSpokenLabelAndTooltip() throws {
        try makeDefaultSidebar()
        XCTAssertEqual(try cell(row: groupRow).accessibilityLabel(), "l1-ems，群組，5 個 Workspace，已展開")

        manager.setGroupCollapsed(project.id, true)
        XCTAssertEqual(
            try cell(row: groupRow).accessibilityLabel(), "l1-ems，群組，5 個 Workspace，終端機 5 個執行中，已收合", "沒人等你就不念在等你")

        fakes[ids["茂林案"]!]!.simulateAttention(.bell)
        sidebar.reload()
        let row = try cell(row: groupRow)
        XCTAssertEqual(row.accessibilityLabel(), "l1-ems，群組，5 個 Workspace，1 個在等你，終端機 1 個輪到你、4 個執行中，已收合")
        XCTAssertEqual(row.toolTip, "l1-ems\n5 個 Workspace", "完整名稱與成員數")
    }

    // MARK: - 列變動

    /// 選取的部署收在收合的群組裡；同一組的茂林案響鈴只改群組列的狀態，不會長出列，選取與卡片都不動。
    func testHiddenMemberTurningWaitKeepsHiddenSelectionOnGroupRow() throws {
        try makeDefaultSidebar()
        manager.setGroupCollapsed(project.id, true)
        let selected = try XCTUnwrap(ids["部署"])
        manager.selectWorkspace(selected)
        XCTAssertEqual(table.selectedRow, -1)
        let rowCount = table.numberOfRows

        try XCTUnwrap(fakes[ids["茂林案"]!]).simulateAttention(.bell)
        sidebar.reload()

        XCTAssertEqual(try badge(row: groupRow).status, .waiting, "前提：群組列轉 WAIT")
        XCTAssertEqual(table.numberOfRows, rowCount, "收合的群組不因 WAIT 長出列")
        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
        XCTAssertEqual(table.selectedRow, -1)
        XCTAssertEqual(try cardRows(), [groupRow])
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

    func testReloadWithSameRowsDoesNotReloadTable() throws {
        try makeDefaultSidebar()
        manager.setGroupCollapsed(project.id, true)
        for member in members { fakes[ids[member]!]!.isAtShellPrompt = false }
        fakes[ids["茂林案"]!]!.isAtShellPrompt = true
        sidebar.reload()
        try cell(row: groupRow).toolTip = "未重載"
        try label("站場模擬器", row: 0).toolTip = "未重載"

        sidebar.reload()
        // 被藏的成員由 IDLE 變 EXIT：兩者都不計數，其他成員還在跑，彙總也不變：列相等，不重載。
        // （RUN 變 IDLE 會改變群組列的計數，那時本來就要重載。）
        manager.terminateSessions(in: ids["茂林案"]!)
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
            directoryExists: { _ in true }, locateConversation: { _ in nil })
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

    /// 使用者捲離選取列時，收合群組裡的成員轉 WAIT 讓群組列重載，不能把清單拉回選取列。
    func testHiddenMemberTurningWaitDoesNotScrollList() throws {
        try makeDefaultSidebar(height: Self.shortWindowHeight)
        manager.setGroupCollapsed(project.id, true)
        manager.selectWorkspace(try XCTUnwrap(ids["splex"]))
        let selectedRow = table.selectedRow
        scrollList(toY: 0)
        let origin = scrollOrigin
        XCTAssertFalse(isRowFullyVisible(selectedRow), "前提：已經捲離選取列：\(visibleListRect)")

        try XCTUnwrap(fakes[ids["茂林案"]!]).simulateAttention(.bell)
        sidebar.reload()

        XCTAssertEqual(try badge(row: groupRow).status, .waiting, "前提：群組列真的重載了")
        XCTAssertEqual(table.selectedRow, selectedRow)
        XCTAssertEqual(scrollOrigin, origin, "選取的 Workspace 沒變就不捲動")
    }

    /// 每秒一輪的狀態更新最常見：別的 Workspace 狀態改變讓表格重載，列號都沒變，也不能把清單拉回選取列。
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
        // 部署是群組最後一個成員，下方有留白；選單貼在卡片下緣，不貼在留白下面。
        XCTAssertEqual(sidebar.sshMenuAnchor, NSPoint(x: rect.minX, y: rect.maxY - SidebarRowGaps.height))
    }

    /// 選取被收進收合的群組時（表格沒有選取列），`⌥⌘S` 的選單貼在卡片所在的群組列下方，不退到視窗中央。
    func testSSHMenuAnchorsToGroupRowWhenSelectionIsHidden() throws {
        try makeDefaultSidebar()
        manager.selectWorkspace(try XCTUnwrap(ids["苗栗案"]))
        manager.setGroupCollapsed(project.id, true)
        window?.orderFront(nil)
        layoutWindow()
        XCTAssertEqual(table.selectedRow, -1, "前提：選取被收起來")

        let rect = table.rect(ofRow: groupRow)
        XCTAssertEqual(
            sidebar.sshMenuAnchor, NSPoint(x: rect.minX, y: rect.maxY - SidebarRowGaps.height),
            "收合的群組列下方有留白，選單貼在卡片下緣")
    }

    // MARK: - 點到留白

    /// 留白算在列高裡，但不屬於任何項目：點群組列上方的留白不收合群組，點最後一個成員下方的留白不切換選取。
    func testClickInGapsDoesNothing() throws {
        try makeDefaultSidebar()
        let selected = manager.selectedWorkspace?.id
        let selectedRow = table.selectedRow
        let groupRect = table.rect(ofRow: groupRow)
        let lastMember = try rowIndex(of: "部署")
        let lastMemberRect = table.rect(ofRow: lastMember)

        // 先點部署下方的留白：群組要是先被收起來，部署就沒有列了。
        click(atTablePoint: NSPoint(x: lastMemberRect.midX, y: lastMemberRect.maxY - SidebarRowGaps.height / 2))
        XCTAssertEqual(manager.selectedWorkspace?.id, selected, "部署下方的留白：不切換 Workspace")
        XCTAssertEqual(table.selectedRow, selectedRow)

        click(atTablePoint: NSPoint(x: groupRect.midX, y: groupRect.minY + SidebarRowGaps.height / 2))
        XCTAssertFalse(manager.isGroupCollapsed(project.id), "群組列上方的留白：收合狀態不變")

        click(row: groupRow)
        XCTAssertTrue(manager.isGroupCollapsed(project.id), "前提：點群組列本身照樣收合")
    }

    /// 選取被收起來時卡片畫在群組列上；Sidebar 是 first responder 時群組列的卡片外框一樣是強調色。
    func testHiddenSelectionCardOnGroupRowUsesAccentWhenFocused() throws {
        try makeDefaultSidebar()
        manager.selectWorkspace(try XCTUnwrap(ids["苗栗案"]))
        manager.setGroupCollapsed(project.id, true)
        layoutWindow()
        XCTAssertEqual(try cardRows(), [groupRow], "前提：卡片在群組列")
        let view = try rowView(groupRow)
        let sidebar = try XCTUnwrap(table as? SidebarTableView)
        for (name, increasesContrast) in [(NSAppearance.Name.aqua, false), (.darkAqua, false),
                                          (.aqua, true), (.darkAqua, true)] {
            view.appearance = try XCTUnwrap(NSAppearance(named: name))
            sidebar.increasesContrast = increasesContrast
            let border = TechAccent.border(against: Chrome.selected, in: view.effectiveAppearance)
            XCTAssertEqual(view.cardBorderColor, border)
            XCTAssertEqual(view.cardBorderWidth, 1)

            window?.makeFirstResponder(table)
            XCTAssertEqual(view.cardBorderColor, border)
            XCTAssertEqual(view.cardBorderWidth, 2)

            window?.makeFirstResponder(nil)
            XCTAssertEqual(view.cardBorderColor, border)
            XCTAssertEqual(view.cardBorderWidth, 1)
        }

    }

    func testSelectingOffscreenMemberScrollsItIntoView() throws {
        try makeDefaultSidebar(height: Self.shortWindowHeight)
        let target = try rowIndex(of: "部署")
        scrollList(toY: 0)
        XCTAssertFalse(isRowFullyVisible(target), "前提：目標在畫面外：\(visibleListRect)")

        manager.selectWorkspace(try XCTUnwrap(ids["部署"]))

        XCTAssertTrue(isRowFullyVisible(target), "切換選取要捲到看得見")
    }

    /// `⌘` 數字（文件順序的編號）跳到收合群組裡的成員：群組維持收合、卡片在群組列，群組列捲到看得見；
    /// 上一個／下一個 Workspace 走到同一組的另一個成員時，卡片留在群組列。
    func testNumberShortcutToCollapsedMemberKeepsGroupCollapsedWithCardOnGroupRow() throws {
        try makeDefaultSidebar(height: Self.shortWindowHeight)
        manager.setGroupCollapsed(project.id, true)
        manager.selectWorkspace(try XCTUnwrap(ids["splex"]))
        scrollList(toY: 0)
        XCTAssertFalse(isRowFullyVisible(groupRow), "前提：群組列在畫面外：\(visibleListRect)")

        manager.selectWorkspace(atIndex: 4)

        XCTAssertEqual(manager.selectedWorkspace?.id, ids["苗栗案"], "⌘5 是苗栗案")
        XCTAssertTrue(manager.isGroupCollapsed(project.id), "跳轉不展開群組")
        XCTAssertEqual(table.selectedRow, -1)
        XCTAssertEqual(try cardRows(), [groupRow])
        XCTAssertTrue(isRowFullyVisible(groupRow), "切換選取要捲到看得見卡片所在的群組列")

        manager.selectAdjacentWorkspace(offset: 1)

        XCTAssertEqual(manager.selectedWorkspace?.id, ids["屏東案"])
        XCTAssertTrue(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(try cardRows(), [groupRow])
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

    /// 收合時成員沒有列（選取中的也一樣），只能整組拖；展開後成員才能在群組內拖。
    func testCollapsedGroupOffersOnlyGroupRowToDrag() throws {
        try makeDefaultSidebar()
        manager.setGroupCollapsed(project.id, true)
        manager.selectWorkspace(ids["苗栗案"]!)

        XCTAssertFalse((0..<table.numberOfRows).contains { visibleTexts(row: $0).contains("苗栗案") }, "選取中也沒有列")
        XCTAssertNotNil(writer(forRow: groupRow), "群組列整組拖")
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

    func testSingleMemberAndItsGroupHeaderHaveIdenticalDropBehavior() throws {
        let otherMembers = ["G1", "G2", "G3"]
        for singletonFirst in [true, false] {
            let members = singletonFirst ? ["W"] + otherMembers : otherMembers + ["W"]
            let original = ["S1"] + members + ["S2"]
            let movedAcrossGroup = ["S1"] + (singletonFirst ? otherMembers + ["W"] : ["W"] + otherMembers) + ["S2"]
            let scenarios: [(target: String, order: [String]?)] = [
                ("S1", ["W", "S1"] + otherMembers + ["S2"]),
                ("清單尾端", ["S1"] + otherMembers + ["S2", "W"]),
                ("G2", singletonFirst ? nil : movedAcrossGroup),
                ("G3", singletonFirst ? movedAcrossGroup : nil),
                ("W", nil),
            ]
            for hasSSH in [false, true] {
                for scenario in scenarios + (hasSSH ? [("SSH", nil)] : []) {
                    for dragHeader in [false, true] {
                        try makeSingleMemberDragFixture(original, hasSSH: hasSSH)
                        let layout = currentLayout()
                        let workspaceRow = try rowIndex(of: "W")
                        let proposed: Int
                        switch scenario.target {
                        case "清單尾端": proposed = table.numberOfRows
                        case "SSH": proposed = workspaceRow + 1
                        default: proposed = try rowIndex(of: scenario.target)
                        }
                        let drag = try beginDrag(row: dragHeader ? workspaceRow - 1 : workspaceRow)
                        let dragging: SidebarDrag = dragHeader ? .group(project.id) : .workspace(try XCTUnwrap(ids["W"]))
                        let target = SidebarLayout.drop(
                            proposedRow: proposed, dragging: dragging, entries: layout, workspaces: manager.workspaces)
                        let context = "順序 \(original)，落點 \(scenario.target)，SSH \(hasSSH)，拖群組列 \(dragHeader)"

                        if let expected = scenario.order {
                            XCTAssertEqual(validate(drag, row: proposed), .move, context)
                            let adjusted = try XCTUnwrap(target, context)
                            XCTAssertTrue(accept(drag, row: adjusted.row), context)
                            XCTAssertEqual(manager.workspaces.map(\.name), expected, context)
                            let movedRow = try rowIndex(of: "W")
                            XCTAssertEqual(visibleTexts(row: movedRow - 1), [project.name, "1 個"], context)
                        } else {
                            XCTAssertNil(target, context)
                            XCTAssertEqual(validate(drag, row: proposed), [], context)
                            XCTAssertFalse(accept(drag, row: proposed), context)
                            XCTAssertEqual(manager.workspaces.map(\.name), original, context)
                        }
                        sidebar.finishDrag()
                    }
                }

                try makeSingleMemberDragFixture(original, hasSSH: hasSSH)
                let layout = currentLayout()
                let member = SidebarDrag.workspace(try XCTUnwrap(ids["W"]))
                for row in 0...layout.count {
                    let drop = SidebarLayout.drop(
                        proposedRow: row, dragging: member, entries: layout, workspaces: manager.workspaces)
                    XCTAssertEqual(drop, SidebarLayout.drop(
                        proposedRow: row, dragging: .group(project.id), entries: layout, workspaces: manager.workspaces))
                    if let drop {
                        XCTAssertEqual(drop, SidebarLayout.drop(
                            proposedRow: drop.row, dragging: member, entries: layout, workspaces: manager.workspaces))
                    }
                }
                let memberRow = try rowIndex(of: "W")
                let outsider = try XCTUnwrap(ids["S2"])
                let drop = try XCTUnwrap(SidebarLayout.drop(
                    proposedRow: memberRow, dragging: .workspace(outsider), entries: layout, workspaces: manager.workspaces))
                XCTAssertEqual(drop.row, memberRow - 1)
                XCTAssertEqual(drop.before, ids["W"])
                let drag = try beginDrag(row: try rowIndex(of: "S2"))
                XCTAssertEqual(validate(drag, row: memberRow), .move)
                XCTAssertTrue(accept(drag, row: drop.row))
                let expected = singletonFirst ? ["S1", "S2", "W"] + otherMembers : ["S1"] + otherMembers + ["S2", "W"]
                XCTAssertEqual(manager.workspaces.map(\.name), expected)
            }
        }
    }

    private func makeSingleMemberDragFixture(_ order: [String], hasSSH: Bool) throws {
        let setup = order.map { name -> (name: String, project: ProjectModel?) in
            let owner = name == "W" ? project : name.hasPrefix("G") ? otherProject : nil
            return (name, owner)
        }
        try makeSidebar(workspaces: setup, selecting: "S1")
        if hasSSH {
            try manager.addSSHConnection(
                name: "SSH", command: SSHCommand.parse("task.invalid").get(), to: try XCTUnwrap(ids["W"]))
            layoutWindow()
        }
    }

    private func currentLayout() -> [SidebarEntry] {
        SidebarLayout.entries(
            workspaces: manager.workspaces, projects: manager.projects,
            collapsed: manager.document.collapsedProjectIDs ?? [], status: { _ in nil },
            sshEntries: { manager.sshEntries(in: $0) })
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

    func testSingleMemberGroupClickAndArrowKeysHideMemberAndSSHWithoutChangingSelection() throws {
        try makeSidebar(workspaces: [("W", project)], selecting: "W")
        let member = try XCTUnwrap(ids["W"])
        try manager.addSSHConnection(name: "遠端", command: SSHCommand.parse("single.invalid").get(), to: member)
        layoutWindow()
        XCTAssertEqual(table.numberOfRows, 3)

        click(row: 0)
        try assertCollapsedSingleMemberSelection(member)
        click(row: 0)
        XCTAssertFalse(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(table.numberOfRows, 3)

        pressArrow(keyCode: 123)
        try assertCollapsedSingleMemberSelection(member)
        pressArrow(keyCode: 124)
        XCTAssertFalse(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(table.numberOfRows, 3)
        XCTAssertEqual(try cardRows(), [1, 2])
        XCTAssertEqual(manager.selectedWorkspace?.id, member)
    }

    private func assertCollapsedSingleMemberSelection(_ member: WorkspaceID) throws {
        layoutWindow()
        XCTAssertTrue(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertEqual(table.selectedRow, -1)
        XCTAssertEqual(try cardRows(), [0])
        XCTAssertEqual(manager.selectedWorkspace?.id, member)
    }

    func testAddingToCollapsedSingleMemberGroupKeepsSelectionCardOnHeader() throws {
        for select in [true, false] {
            try makeSidebar(workspaces: [("W", project), ("X", nil)], selecting: "W")
            let original = try XCTUnwrap(ids["W"])
            manager.setGroupCollapsed(project.id, true)
            let new = try manager.createWorkspace(
                name: "新增", workingDirectory: "/outside", linkToProject: false, select: select, projectID: project.id)
            layoutWindow()

            XCTAssertTrue(manager.isGroupCollapsed(project.id))
            XCTAssertEqual(table.numberOfRows, 2)
            XCTAssertTrue(visibleTexts(row: 0).contains("2 個"))
            XCTAssertEqual(manager.selectedWorkspace?.id, select ? new : original)
            XCTAssertEqual(try cardRows(), [0])
            manager.setGroupCollapsed(project.id, false)
            layoutWindow()
            XCTAssertTrue(visibleTexts(row: 2).contains("新增"))
            XCTAssertEqual(manager.workspaces.map(\.name), ["W", "新增", "X"])
        }
    }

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

    /// 選取被收起來（表格沒有選取列）時，↑／↓ 以群組列的位置當起點，移到上方或下方最近的可見 Workspace；
    /// 已收合時 ← 不做事。
    func testArrowKeysFromHiddenSelectionMoveToNearestVisibleWorkspace() throws {
        try makeDefaultSidebar()
        manager.selectWorkspace(try XCTUnwrap(ids["苗栗案"]))
        manager.setGroupCollapsed(project.id, true)
        XCTAssertEqual(table.selectedRow, -1, "前提：選取被收起來")

        pressArrow(keyCode: 123)
        XCTAssertTrue(manager.isGroupCollapsed(project.id), "← 不做事")
        XCTAssertEqual(manager.selectedWorkspace?.id, ids["苗栗案"])

        try pressVerticalArrow(keyCode: 125)
        XCTAssertEqual(manager.selectedWorkspace?.id, ids["splex"], "↓ 移到群組列下方最近的 Workspace")
        XCTAssertEqual(table.selectedRow, try rowIndex(of: "splex"))
        XCTAssertTrue(manager.isGroupCollapsed(project.id))

        manager.selectWorkspace(try XCTUnwrap(ids["苗栗案"]))
        try pressVerticalArrow(keyCode: 126)
        XCTAssertEqual(manager.selectedWorkspace?.id, ids["設備模擬器"], "↑ 移到群組列上方最近的 Workspace")
        XCTAssertEqual(table.selectedRow, 1)
    }

    /// 群組在清單最上面、選取被收起來時，↑ 上面沒有 Workspace，不做事。
    func testUpArrowFromHiddenSelectionAtTopDoesNothing() throws {
        try makeSidebar(workspaces: [("a1", project), ("a2", project), ("x", nil)], selecting: "a2")
        manager.setGroupCollapsed(project.id, true)

        try pressVerticalArrow(keyCode: 126)

        XCTAssertEqual(manager.selectedWorkspace?.id, ids["a2"])
        XCTAssertEqual(table.selectedRow, -1)
        XCTAssertEqual(try cardRows(), [0])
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

    /// 125 是 ↓、126 是 ↑；表格靠方向鍵字元判斷動作，事件要帶上。
    private func pressVerticalArrow(keyCode: UInt16) throws {
        window?.makeFirstResponder(table)
        let functionKey = keyCode == 125 ? NSDownArrowFunctionKey : NSUpArrowFunctionKey
        let characters = String(try XCTUnwrap(UnicodeScalar(functionKey)))
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        table.keyDown(with: event)
    }


    /// 矮到清單只放得下約兩列（約 130pt）：捲到頂端時，群組列之後的列都在畫面外，才看得出有沒有捲動。
    /// Sidebar 底部沒有 Quick Access 區塊後，清單拿到整個 Sidebar 扣掉標題列的高度。
    private static let shortWindowHeight: CGFloat = 154

    private func makeDefaultSidebar(height: CGFloat = 1000) throws {
        let members = members.map { (name: $0, project: Optional(project)) }
        try makeSidebar(
            workspaces: [("站場模擬器", nil), ("設備模擬器", nil)] + members + [("splex", nil)],
            selecting: "站場模擬器", height: height)
    }

    /// 前面一個未分組的 Workspace，成員編號 ⌘2–6：0 站場模擬器、1 群組列、2～6 成員、7 splex。
    private func makeTwoToSixSidebar(width: CGFloat = 260) throws {
        let members = members.map { (name: $0, project: Optional(project)) }
        try makeSidebar(
            workspaces: [("站場模擬器", nil)] + members + [("splex", nil)], selecting: "站場模擬器", width: width)
    }

    /// 名稱的對齊框（扣掉文字欄位的內距）不小於它要的寬度，代表沒有被截斷。
    private func assertNameFits(
        _ name: String, row: Int, _ message: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        try cell(row: row).layoutSubtreeIfNeeded()
        let label = try label(name, row: row)
        XCTAssertGreaterThanOrEqual(
            label.alignmentRect(forFrame: label.frame).width, label.intrinsicContentSize.width - 0.5, message,
            file: file, line: line)
    }

    /// 走真實的通知路徑：Manager 的變更和主視窗一樣同步重載 Sidebar。
    /// `failing` 裡的 Workspace 啟動失敗（FAIL），沒有假 Session。
    private func makeSidebar(
        workspaces: [(name: String, project: ProjectModel?)], selecting selected: String, width: CGFloat = 260,
        height: CGFloat = 1000, projects extraProjects: [ProjectModel] = [], failing: Set<String> = []
    ) throws {
        var document = WorkspaceDocument()
        document.projects = [project, otherProject] + extraProjects
        manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        for workspace in workspaces {
            engine.failNextSession = failing.contains(workspace.name)
            let id = try manager.createWorkspace(
                name: workspace.name, workingDirectory: workspace.project?.rootDirectory ?? "/a/\(workspace.name)",
                linkToProject: false, projectID: workspace.project?.id)
            ids[workspace.name] = id
            if !failing.contains(workspace.name) { fakes[id] = try XCTUnwrap(engine.createdSessions.last) }
        }
        manager.selectWorkspace(try XCTUnwrap(ids[selected]))

        try attachSidebar(width: width, height: height)
    }

    private func storedWorkspace(_ name: String, linkedTo project: ProjectModel? = nil) -> WorkspaceModel {
        WorkspaceModel(
            id: WorkspaceID(), name: name, projectID: project?.id, workingDirectory: "/a/\(name)",
            createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
    }

    private func makeSidebar(document: WorkspaceDocument) throws {
        manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        manager.restoreSessionsFromLastRun()
        try attachSidebar(width: 260, height: 1000)
    }

    private func attachSidebar(width: CGFloat, height: CGFloat) throws {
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

    /// 群組最後一個成員底下有 SSH 列：0 站場模擬器、1 群組列、2 茂林案、3 部署、4 autoserver（部署的 SSH，未連線）、5 splex。
    /// SSH 的 Host 一律用 `.invalid`。
    private func makeSidebarWithMemberSSH() throws {
        try makeSidebar(
            workspaces: [("站場模擬器", nil), ("茂林案", project), ("部署", project), ("splex", nil)],
            selecting: "站場模擬器")
        try manager.addSSHConnection(
            name: "autoserver", command: SSHCommand.parse("autoserver.invalid").get(), to: try XCTUnwrap(ids["部署"]))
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

    private func folderIcon(row: Int) throws -> NSImageView {
        let expected = try XCTUnwrap(NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil))
        return try XCTUnwrap(descendants(of: NSImageView.self, in: try cell(row: row)).first {
            !$0.isHiddenOrHasHiddenAncestor && $0.image?.tiffRepresentation == expected.tiffRepresentation
        }, "第 \(row) 列沒有資料夾圖示")
    }

    private func rowView(_ row: Int) throws -> SidebarTableRowView {
        try XCTUnwrap(table.rowView(atRow: row, makeIfNecessary: true) as? SidebarTableRowView, "第 \(row) 列不是 Sidebar 的列框")
    }

    /// 正在畫選取卡片的列。
    private func cardRows() throws -> [Int] {
        layoutWindow()
        return try (0..<table.numberOfRows).filter { try rowView($0).isShowingCard }
    }

    /// cell 在列框裡的位置（列框座標，原點在上）。
    private func cellFrameInRowView(_ row: Int) throws -> NSRect {
        let rowView = try rowView(row)
        rowView.layoutSubtreeIfNeeded()
        return try cell(row: row).frame
    }

    /// Workspace 列狀態欄裡的符號。
    private func statusGlyph(row: Int) throws -> NSImageView {
        try XCTUnwrap(descendants(of: NSImageView.self, in: try badge(row: row)).first, "第 \(row) 列沒有狀態符號")
    }

    /// 狀態欄的框；`view` 為 nil 時換算到 cell 座標。
    private func badgeFrame(row: Int, in view: NSView? = nil) throws -> NSRect {
        let cell = try cell(row: row)
        cell.layoutSubtreeIfNeeded()
        let badge = try badge(row: row)
        return badge.convert(badge.bounds, to: view ?? cell)
    }

    /// 狀態欄以外的文字（狀態欄裡的狀態字由 `StatusBadge` 自己管）。
    private func textsOutsideBadge(row: Int) -> [String] {
        descendants(of: NSTextField.self, in: table.view(atColumn: 0, row: row, makeIfNecessary: true))
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty && !isInsideBadge($0) }
            .map(\.stringValue)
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

    /// 排版用的對齊框左緣（NSStackView 對齊的是它），換算到 cell 座標。
    private func alignmentX(_ view: NSView, row: Int) throws -> CGFloat {
        let cell = try cell(row: row)
        cell.layoutSubtreeIfNeeded()
        let superview = try XCTUnwrap(view.superview)
        return superview.convert(view.alignmentRect(forFrame: view.frame), to: cell).minX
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

    /// 點在表格座標的某一點（例如留白）。點擊被忽略時放開事件沒有被追蹤迴圈取走，要清掉，免得影響下一次點擊。
    private func click(atTablePoint point: NSPoint) {
        window?.makeFirstResponder(table)
        let location = table.convert(point, to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        window?.postEvent(event(.leftMouseUp), atStart: false)
        table.mouseDown(with: event(.leftMouseDown))
        NSApp.discardEvents(matching: .leftMouseUp, before: nil)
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

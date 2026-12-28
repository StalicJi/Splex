import AppKit
import XCTest
@testable import Splex

/// Sidebar 的 SSH 列（spec 第 4 節、4.1、4.3、5.2）：列高與內容、`SSH` 前的連線圖示、點擊開啟、不能選取、
/// 未保存項目的保存按鈕、tooltip 與語音、終端機拖到 SSH 列，以及列出現或消失時選取與重載都不能跑掉。
/// 使用假引擎，不啟動 Shell，也不執行真的 ssh：「窗格正在跑 ssh」是直接設定假 Session 的 `sshCommand`。
@MainActor
final class SidebarSSHRowTests: XCTestCase {
    private let engine = FakeTerminalEngine()
    private var window: NSWindow?
    private var controller: MainWindowController?
    private var manager: WorkspaceManager!
    private var sidebar: WorkspaceSidebarViewController!
    private var table: NSTableView!
    private var delegate: NSTableViewDelegate { table.delegate! }
    private var ids: [String: WorkspaceID] = [:]
    private var fakes: [WorkspaceID: FakeTerminalSession] = [:]
    private var pjID: SSHConnectionID!

    /// 點 SSH 列或選單時交給主視窗的開啟要求。
    private struct OpenRequest: Equatable {
        let entry: SSHEntry.ID
        let workspace: WorkspaceID
        let mode: SSHOpenMode
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
        controller?.window?.orderOut(nil)
        controller = nil
        NSApp.dockTile.badgeLabel = nil
        try await super.tearDown()
    }

    // MARK: - 列的內容

    func testSSHRowIs24PointsWithTokenAndName() throws {
        try makeSidebar()
        XCTAssertEqual(
            try ["站場模擬器", "部署", "autoserver", "pj2603018-1", "splex", "dev@10.0.0.5"].map(rowIndex(of:)),
            [0, 1, 2, 3, 4, 5], "SSH 列緊接在所屬 Workspace 之後，保存的在前、未保存的在後")

        let row = try rowIndex(of: "autoserver")
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: row), 24)
        XCTAssertEqual(delegate.tableView!(table, heightOfRow: try rowIndex(of: "部署")), 60, "Workspace 列沿用 60pt")
        XCTAssertEqual(textsOutsideBadge(row: row), ["SSH", "autoserver"])
        let token = try label("SSH", row: row)
        XCTAssertEqual(token.font, Typography.token)
        XCTAssertEqual(token.textColor, .secondaryLabelColor)
        XCTAssertEqual(try label("autoserver", row: row).lineBreakMode, .byTruncatingHead)
        for text in visibleTexts(row: row) {
            XCTAssertFalse(text.contains("[SSH]") || text.contains("連線中") || text.contains("未連線"), "畫面上不寫狀態文字：\(text)")
        }
    }

    /// spec 4.3：Sidebar 最窄 220pt 時名稱約 90pt（估算）；長的連線目標頭部截斷，尾端的 host 看得到。
    func testLongTargetFitsNarrowSidebar() throws {
        try makeSidebar(width: 220)
        let target = "icpsi-lab@192.168.105.216"
        try XCTUnwrap(fakes[try XCTUnwrap(ids["splex"])]).sshCommand = try command(target)
        manager.refreshStatuses()
        let row = try rowIndex(of: target)
        let cell = try cell(row: row)
        cell.layoutSubtreeIfNeeded()
        let name = try label(target, row: row)

        XCTAssertEqual(name.lineBreakMode, .byTruncatingHead)
        XCTAssertGreaterThanOrEqual(name.frame.width, 80, "名稱約 90pt，實際 \(name.frame.width)pt")
        XCTAssertLessThanOrEqual(name.convert(name.bounds, to: cell).maxX, cell.bounds.maxX, "不超出列")
    }

    /// 狀態欄不再放狀態符號，但欄寬照留：`SSH` 與名稱的位置和 Task 18 相同（`SSH` 比未分組的名稱多 20pt，
    /// 名稱接在 `SSH` 後面 4pt），名稱寬度不受影響。
    func testStatusColumnKeepsWidthWithoutGlyph() throws {
        try makeSidebar()
        let row = try rowIndex(of: "autoserver")
        let deploy = try rowIndex(of: "部署")

        XCTAssertEqual(descendants(of: StatusBadge.self, in: try cell(row: row)), [], "狀態欄沒有任何符號")
        let token = try label("SSH", row: row)
        let name = try label("autoserver", row: row)
        XCTAssertEqual(
            try alignmentFrame(token, row: row).minX - (try alignmentFrame(try label("部署", row: deploy), row: deploy).minX),
            20, accuracy: 0.5)
        XCTAssertEqual(try alignmentFrame(name, row: row).minX - (try alignmentFrame(token, row: row).maxX), Spacing.tight, accuracy: 0.5)
        let icon = try connectionIcon(row: row)
        XCTAssertGreaterThanOrEqual(
            try alignmentFrame(icon, row: row).minX, StatusBadge.size + WorkspaceSidebarViewController.rowContentIndent - Spacing.tight,
            "圖示在狀態欄右邊，不佔狀態欄")
    }

    /// 連線中（含未保存的手打 ssh）：`SSH` 前 4pt 一個 12pt 的 `network`，`labelColor`，和 `SSH` 垂直置中。
    func testConnectedRowShowsNetworkIconBeforeToken() throws {
        try makeSidebar()
        for target in ["autoserver", "dev@10.0.0.5"] {
            let row = try rowIndex(of: target)
            let icon = try connectionIcon(row: row)
            XCTAssertTrue(try isShowing("network", in: icon), "\(target)：連線中是 network")
            XCTAssertEqual(icon.contentTintColor, .labelColor, target)
            XCTAssertEqual(icon.symbolConfiguration, NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
            let token = try label("SSH", row: row)
            XCTAssertEqual(
                try alignmentFrame(icon, row: row).maxX + Spacing.tight, try alignmentFrame(token, row: row).minX, accuracy: 0.5,
                "\(target)：圖示右緣＋4pt＝SSH 字樣左緣")
            XCTAssertEqual(try alignmentFrame(icon, row: row).midY, try alignmentFrame(token, row: row).midY, accuracy: 0.5)
        }
        XCTAssertEqual(try label("autoserver", row: try rowIndex(of: "autoserver")).textColor, .labelColor)
    }

    /// 未連線：`network.slash`、`secondaryLabelColor`，文字也轉灰；ssh 結束時重用的 cell 跟著換。
    func testDisconnectedRowShowsSlashedNetworkIconAndIsDimmed() throws {
        try makeSidebar()
        let disconnectedRow = try rowIndex(of: "pj2603018-1")
        let icon = try connectionIcon(row: disconnectedRow)
        XCTAssertTrue(try isShowing("network.slash", in: icon))
        XCTAssertEqual(icon.contentTintColor, .secondaryLabelColor)
        XCTAssertEqual(try label("pj2603018-1", row: disconnectedRow).textColor, .secondaryLabelColor)
        XCTAssertEqual(try label("SSH", row: disconnectedRow).textColor, .secondaryLabelColor)

        try XCTUnwrap(fakes[try XCTUnwrap(ids["部署"])]).sshCommand = nil
        manager.refreshStatuses()

        let ended = try rowIndex(of: "autoserver")
        XCTAssertTrue(try isShowing("network.slash", in: try connectionIcon(row: ended)))
        XCTAssertEqual(try connectionIcon(row: ended).contentTintColor, .secondaryLabelColor)
        XCTAssertEqual(try label("autoserver", row: ended).textColor, .secondaryLabelColor)
    }

    /// 群組、成員、SSH 三層分得出來：`SSH` 與名稱比成員名稱再內縮約 12pt；
    /// 名稱改等寬小字（Data），`SSH` 照舊是 Token 字型的灰字。
    func testSSHRowIndentsFurtherAndUsesMonospacedName() throws {
        try makeSidebar(groupedIn: ProjectModel(id: ProjectID(), name: "l1-ems", rootDirectory: "/a"))
        let member = try rowIndex(of: "部署")
        let row = try rowIndex(of: "autoserver")
        XCTAssertEqual(row, member + 1, "前提：部署是群組成員，SSH 列緊接在它底下")
        XCTAssertEqual(try label("部署", row: member).lineBreakMode, .byTruncatingMiddle, "前提：部署照成員排版")

        XCTAssertEqual(try textX("SSH", row: row) - (try textX("部署", row: member)), 12, accuracy: 0.5)
        let name = try label("autoserver", row: row)
        XCTAssertEqual(name.font, Typography.data)
        XCTAssertEqual(name.lineBreakMode, .byTruncatingHead, "頭部截斷照舊")
        XCTAssertEqual(try label("SSH", row: row).font, Typography.token)
        XCTAssertEqual(try label("SSH", row: row).textColor, .secondaryLabelColor)
        let ungroupedSSH = try rowIndex(of: "dev@10.0.0.5")
        XCTAssertEqual(
            try textX("SSH", row: ungroupedSSH), try textX("SSH", row: row), accuracy: 0.5, "SSH 列的內縮不分是不是群組成員")
    }

    /// 遠端響鈴時圖示轉成 WAIT 的顏色：狀態讀 `status(of:)`，多個窗格取彙總；顏色和 `StatusBadge` 同一個來源
    /// （終端機主題的黃色），不是寫死的系統黃。
    func testRemoteBellTintsNetworkIconWithWaitColor() throws {
        let previousPalette = StatusBadge.palette
        defer { StatusBadge.palette = previousPalette }
        StatusBadge.palette = ANSIPalette(
            red: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), green: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
            yellow: NSColor(srgbRed: 0.85, green: 0.45, blue: 0.05, alpha: 1),
            brightBlack: NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        try makeSidebar()
        let deploy = try XCTUnwrap(ids["部署"])
        let firstPane = try XCTUnwrap(manager.workspace(deploy)?.selectedTab?.activePaneID)
        manager.split(firstPane, placement: .right, in: deploy)
        let second = try XCTUnwrap(engine.createdSessions.last)
        second.sshCommand = try command("autoserver")
        manager.selectWorkspace(try XCTUnwrap(ids["站場模擬器"]))
        manager.refreshStatuses()
        XCTAssertEqual(try connectionIcon(row: try rowIndex(of: "autoserver")).contentTintColor, .labelColor, "前提：連線中、閒置")

        XCTAssertTrue(second.simulateAttention(.bell), "前提：部署不是正在看的 Workspace，響鈴要標示")
        sidebar.reload()

        let icon = try connectionIcon(row: try rowIndex(of: "autoserver"))
        XCTAssertTrue(try isShowing("network", in: icon), "還是連線中的圖示")
        let waitColor = StatusColors.symbolColor(for: .waiting, palette: StatusBadge.palette, appearance: icon.effectiveAppearance)
        XCTAssertEqual(try XCTUnwrap(icon.contentTintColor).resolvedSRGB, waitColor.resolvedSRGB)
        icon.effectiveAppearance.performAsCurrentDrawingAppearance {
            XCTAssertNotEqual(icon.contentTintColor?.resolvedSRGB, NSColor.systemYellow.resolvedSRGB, "不是系統黃")
        }
        XCTAssertEqual(try connectionIcon(row: try rowIndex(of: "pj2603018-1")).contentTintColor, .secondaryLabelColor, "未連線的項目不受影響")
    }

    /// 換終端機主題（色盤改變）時，響鈴中的圖示跟著換成新的黃色；不用等 Sidebar 重載。
    func testRingingIconFollowsPaletteChange() throws {
        let previousPalette = StatusBadge.palette
        defer { StatusBadge.palette = previousPalette }
        StatusBadge.palette = palette(yellow: NSColor(srgbRed: 0.85, green: 0.45, blue: 0.05, alpha: 1))
        try makeSidebar()
        let deploy = try XCTUnwrap(ids["部署"])
        XCTAssertTrue(try XCTUnwrap(fakes[deploy]).simulateAttention(.bell), "前提：部署不是正在看的 Workspace")
        sidebar.reload()
        let row = try rowIndex(of: "autoserver")
        let before = try XCTUnwrap(try connectionIcon(row: row).contentTintColor).resolvedSRGB

        StatusBadge.palette = palette(yellow: NSColor(srgbRed: 0.95, green: 0.85, blue: 0.1, alpha: 1))

        let icon = try connectionIcon(row: row)
        let expected = StatusColors.symbolColor(for: .waiting, palette: StatusBadge.palette, appearance: icon.effectiveAppearance)
        XCTAssertEqual(try XCTUnwrap(icon.contentTintColor).resolvedSRGB, expected.resolvedSRGB)
        XCTAssertNotEqual(expected.resolvedSRGB, before, "前提：兩個主題的黃色不同")
    }

    private func palette(yellow: NSColor) -> ANSIPalette {
        ANSIPalette(
            red: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), green: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
            yellow: yellow, brightBlack: NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
    }

    // MARK: - 點擊與選取

    func testClickOpensEntry() throws {
        try makeSidebar()
        var requests: [OpenRequest] = []
        sidebar.onOpenSSH = { requests.append(OpenRequest(entry: $0, workspace: $1, mode: $2)) }
        let selected = manager.selectedWorkspace?.id
        let selectedRow = table.selectedRow

        click(row: try rowIndex(of: "pj2603018-1"))

        let deploy = try XCTUnwrap(ids["部署"])
        XCTAssertEqual(requests, [OpenRequest(entry: .saved(pjID), workspace: deploy, mode: .jumpOrOpen)])
        XCTAssertEqual(manager.selectedWorkspace?.id, selected, "點擊本身不選取這一列，切換交給開啟流程")
        XCTAssertEqual(table.selectedRow, selectedRow)

        sidebar.activateRow(try rowIndex(of: "dev@10.0.0.5"))

        let splex = try XCTUnwrap(ids["splex"])
        XCTAssertEqual(
            requests.last, OpenRequest(entry: .unsaved(try command("dev@10.0.0.5")), workspace: splex, mode: .jumpOrOpen))
    }

    /// 雙擊時第二下不再開啟：否則第一下開啟後清單變動，第二下可能打到別列，或對同一列再送一次。
    func testDoubleClickOpensEntryOnce() throws {
        try makeSidebar()
        var requests: [OpenRequest] = []
        sidebar.onOpenSSH = { requests.append(OpenRequest(entry: $0, workspace: $1, mode: $2)) }
        let row = try rowIndex(of: "pj2603018-1")

        click(row: row)
        click(row: row, clickCount: 2)

        let deploy = try XCTUnwrap(ids["部署"])
        XCTAssertEqual(requests, [OpenRequest(entry: .saved(pjID), workspace: deploy, mode: .jumpOrOpen)])
    }

    /// VoiceOver 的「按下」不經過滑鼠，要直接走和點擊相同的開啟流程。
    func testAccessibilityPressOpensEntry() throws {
        try makeSidebar()
        var requests: [OpenRequest] = []
        sidebar.onOpenSSH = { requests.append(OpenRequest(entry: $0, workspace: $1, mode: $2)) }

        XCTAssertTrue(try sshCell(row: try rowIndex(of: "pj2603018-1")).accessibilityPerformPress())

        let deploy = try XCTUnwrap(ids["部署"])
        XCTAssertEqual(requests, [OpenRequest(entry: .saved(pjID), workspace: deploy, mode: .jumpOrOpen)])
    }

    /// 群組最後一條 SSH 列下方的留白不屬於那一列：點下去不開始連線，選取也不變；點在列本身照樣開啟。
    func testClickInGapBelowLastSSHRowDoesNotOpenEntry() throws {
        try makeSidebar(groupedIn: ProjectModel(id: ProjectID(), name: "l1-ems", rootDirectory: "/a"))
        var requests: [OpenRequest] = []
        sidebar.onOpenSSH = { requests.append(OpenRequest(entry: $0, workspace: $1, mode: $2)) }
        let selected = manager.selectedWorkspace?.id
        let selectedRow = table.selectedRow
        let row = try rowIndex(of: "pj2603018-1")
        XCTAssertEqual(row, try rowIndex(of: "splex") - 1, "前提：pj2603018-1 是群組最後一列")
        let rect = table.rect(ofRow: row)
        XCTAssertEqual(rect.height, 24 + SidebarRowGaps.height, "前提：下方有留白")

        click(atTablePoint: NSPoint(x: rect.midX, y: rect.maxY - SidebarRowGaps.height / 2))

        XCTAssertEqual(requests, [], "未連線的項目不能因為點到留白就開始連線")
        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
        XCTAssertEqual(table.selectedRow, selectedRow)

        click(atTablePoint: NSPoint(x: rect.midX, y: rect.minY + 12))
        let deploy = try XCTUnwrap(ids["部署"])
        XCTAssertEqual(requests, [OpenRequest(entry: .saved(pjID), workspace: deploy, mode: .jumpOrOpen)], "點在列本身照樣開啟")
    }

    /// `⌥⌘S` 的選單貼在選取卡片的最下面一列：選取的部署有 SSH 列時，貼在最後一條 SSH 列下方，不蓋住它自己的 SSH 列。
    func testSSHMenuAnchorsBelowLastSSHRowOfSelectedWorkspace() throws {
        try makeSidebar(selecting: "部署")
        window?.orderFront(nil)
        layoutWindow()
        let lastSSH = try rowIndex(of: "pj2603018-1")
        XCTAssertEqual(lastSSH, try rowIndex(of: "部署") + 2, "前提：部署底下兩條 SSH 列")

        let rect = table.rect(ofRow: lastSSH)
        XCTAssertEqual(sidebar.sshMenuAnchor, NSPoint(x: rect.minX, y: rect.maxY))
    }

    func testSSHRowCannotBeSelected() throws {
        try makeSidebar()

        XCTAssertFalse(delegate.tableView!(table, shouldSelectRow: try rowIndex(of: "autoserver")))
        XCTAssertFalse(delegate.tableView!(table, shouldSelectRow: try rowIndex(of: "dev@10.0.0.5")))
        XCTAssertTrue(delegate.tableView!(table, shouldSelectRow: try rowIndex(of: "部署")))
        let rowView = try XCTUnwrap(table.rowView(atRow: try rowIndex(of: "autoserver"), makeIfNecessary: true) as? SidebarTableRowView)
        XCTAssertFalse(rowView is WorkspaceTableRowView)
        XCTAssertFalse(rowView.isShowingCard, "選取的站場模擬器沒有 SSH 列，部署的 SSH 列不畫卡片")
    }

    /// spec 4.1：↑／↓ 只走 Workspace 列。
    func testArrowKeysSkipSSHRows() throws {
        try makeSidebar()
        try pressArrow(keyCode: 125)
        XCTAssertEqual(manager.selectedWorkspace?.id, ids["部署"], "前提：相鄰的 Workspace 列照常移動")

        try pressArrow(keyCode: 125)
        XCTAssertEqual(manager.selectedWorkspace?.id, ids["splex"], "↓ 跳過部署底下的 SSH 列")
        XCTAssertEqual(table.selectedRow, try rowIndex(of: "splex"))

        try pressArrow(keyCode: 126)
        XCTAssertEqual(manager.selectedWorkspace?.id, ids["部署"], "↑ 同樣跳過")
    }

    // MARK: - 保存按鈕

    func testSaveButtonOnlyOnUnsavedAndOnlyWhileHovered() throws {
        try makeSidebar()
        let manualCell = try sshCell(row: try rowIndex(of: "dev@10.0.0.5"))
        let button = try saveButton(in: manualCell)
        XCTAssertTrue(button.isHidden, "預設隱藏")

        manualCell.mouseEntered(with: try hoverEvent(.mouseEntered))
        XCTAssertFalse(button.isHidden, "滑過才出現")
        manualCell.mouseExited(with: try hoverEvent(.mouseExited))
        XCTAssertTrue(button.isHidden, "移開就收起")

        let savedCell = try sshCell(row: try rowIndex(of: "autoserver"))
        savedCell.mouseEntered(with: try hoverEvent(.mouseEntered))
        XCTAssertTrue(try saveButton(in: savedCell).isHidden, "保存的項目沒有保存按鈕")

        manualCell.mouseEntered(with: try hoverEvent(.mouseEntered))
        button.performClick(nil)

        let splex = try XCTUnwrap(ids["splex"])
        XCTAssertEqual(manager.sshConnections(in: splex).map(\.command), [try command("dev@10.0.0.5")])
        XCTAssertEqual(manager.sshEntries(in: splex).map(\.isSaved), [true], "連線中的窗格對到剛保存的連線")
    }

    /// spec 4.3：未保存項目的右鍵選單開著時也顯示保存按鈕，列重載也一樣；選單關閉後收起。
    func testSaveButtonShowsWhileItsContextMenuIsOpen() throws {
        try makeSidebar()
        let menu = try XCTUnwrap(table.menu)
        sidebar.prepareContextMenu(menu, forRow: try rowIndex(of: "dev@10.0.0.5"))
        sidebar.menuWillOpen(menu)
        XCTAssertFalse(try saveButton(row: "dev@10.0.0.5").isHidden)

        // 選單開著時別列的狀態改變，表格重載換成新的 cell。
        try XCTUnwrap(fakes[try XCTUnwrap(ids["站場模擬器"])]).isAtShellPrompt = true
        manager.refreshStatuses()
        XCTAssertEqual(try badge(row: 0).status, .idle, "前提：別列的狀態真的變了")
        XCTAssertFalse(try saveButton(row: "dev@10.0.0.5").isHidden, "重載後仍顯示")

        sidebar.menuDidClose(menu)
        XCTAssertTrue(try saveButton(row: "dev@10.0.0.5").isHidden)

        sidebar.prepareContextMenu(menu, forRow: try rowIndex(of: "部署"))
        sidebar.menuWillOpen(menu)
        XCTAssertTrue(try saveButton(row: "dev@10.0.0.5").isHidden, "別列的選單不影響")
    }

    /// 保存失敗（參數有 sshpass、已有相同參數的連線）時說明原因。
    /// 只檢查 alert 的內容，不實際顯示：測試環境顯示 NSAlert sheet 會丟出 AppKit 內部的錯誤（同 QuitConfirmationTests 的做法）。
    func testSaveFailureAlertExplainsReason() {
        let secret = WorkspaceSidebarViewController.saveFailureAlert(for: SSHCommandError.secretTool)
        XCTAssertEqual(secret.messageText, "無法保存連線")
        XCTAssertEqual(secret.informativeText, SSHCommandError.secretTool.message)
        XCTAssertEqual(
            WorkspaceSidebarViewController.saveFailureAlert(for: SSHConnectionError.duplicate).informativeText,
            SSHConnectionError.duplicate.message)
    }

    /// 別列的狀態改變會讓表格整個重載、換成新的 cell；新裝的 tracking area 不會補送 mouseEntered，
    /// 按鈕不能因此在游標底下消失，否則照原位置點下去打到的是列本身（開啟項目）。
    func testSaveButtonStaysWhenTableReloadsUnderCursor() throws {
        try makeSidebar()
        let row = try rowIndex(of: "dev@10.0.0.5")
        let rect = table.rect(ofRow: row)
        try moveMouse(to: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil))
        try sshCell(row: row).mouseEntered(with: try hoverEvent(.mouseEntered))
        XCTAssertFalse(try saveButton(row: "dev@10.0.0.5").isHidden, "前提：滑過時顯示")

        try XCTUnwrap(fakes[try XCTUnwrap(ids["站場模擬器"])]).isAtShellPrompt = true
        manager.refreshStatuses()
        layoutWindow()

        XCTAssertEqual(try badge(row: 0).status, .idle, "前提：別列的狀態真的變了，表格重載")
        XCTAssertFalse(try saveButton(row: "dev@10.0.0.5").isHidden, "游標還在這一列上，按鈕要留著")
    }

    /// Sidebar 表格裡第一個可以點的按鈕：走視窗真正的滑鼠流程，點保存只保存，不能同時開啟項目。
    func testClickingSaveButtonOnlySaves() throws {
        try makeSidebar()
        var requests: [OpenRequest] = []
        sidebar.onOpenSSH = { requests.append(OpenRequest(entry: $0, workspace: $1, mode: $2)) }
        let row = try rowIndex(of: "dev@10.0.0.5")
        let rect = table.rect(ofRow: row)
        try moveMouse(to: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil))
        let cell = try sshCell(row: row)
        cell.mouseEntered(with: try hoverEvent(.mouseEntered))
        layoutWindow()
        let button = try saveButton(in: cell)
        let location = center(of: button)
        try moveMouse(to: location)
        // 測試程序在背景，`sendEvent` 不會把這一下交給按鈕（實測）；照視窗分派滑鼠按下的做法：
        // hitTest 找到點中的 View，交給它的 mouseDown。按鈕藏起來時點中的是列，事件會一路傳到表格。
        let target = try XCTUnwrap(window?.contentView?.superview?.hitTest(location))
        XCTAssertTrue(target === button, "點中的是保存按鈕，不是列：\(target)")
        window?.postEvent(mouseEvent(.leftMouseUp, at: location), atStart: false)
        target.mouseDown(with: mouseEvent(.leftMouseDown, at: location))

        let splex = try XCTUnwrap(ids["splex"])
        XCTAssertEqual(manager.sshConnections(in: splex).map(\.command), [try command("dev@10.0.0.5")])
        XCTAssertEqual(requests, [], "按保存不能同時開啟項目")
    }

    /// 保存按鈕平常隱藏，VoiceOver 找不到：未保存的列本身提供「保存連線」動作，執行時和按鈕相同。
    func testUnsavedRowOffersSaveAsAccessibilityAction() throws {
        try makeSidebar()
        let actions = try sshCell(row: try rowIndex(of: "dev@10.0.0.5")).accessibilityCustomActions() ?? []
        XCTAssertEqual(actions.map(\.name), ["保存連線"])
        XCTAssertEqual(
            (try sshCell(row: try rowIndex(of: "autoserver")).accessibilityCustomActions() ?? []).map(\.name), [],
            "保存的項目沒有這個動作")

        XCTAssertTrue(try XCTUnwrap(actions.first?.handler)())

        let splex = try XCTUnwrap(ids["splex"])
        XCTAssertEqual(manager.sshConnections(in: splex).map(\.command), [try command("dev@10.0.0.5")])
        let reused = try sshCell(row: try rowIndex(of: "dev@10.0.0.5"))
        XCTAssertEqual((reused.accessibilityCustomActions() ?? []).map(\.name), [], "保存後（cell 可能重用）動作要拿掉")
    }

    // MARK: - tooltip 與語音

    func testTooltipAndSpokenLabel() throws {
        try makeSidebar()
        let row = try cell(row: try rowIndex(of: "autoserver"))
        let disconnected = try cell(row: try rowIndex(of: "pj2603018-1"))
        let manual = try cell(row: try rowIndex(of: "dev@10.0.0.5"))

        XCTAssertEqual(row.accessibilityLabel(), "autoserver，SSH，連線中，按下切換窗格")
        XCTAssertEqual(disconnected.accessibilityLabel(), "pj2603018-1，SSH，未連線，按下連線")
        XCTAssertEqual(manual.accessibilityLabel(), "dev@10.0.0.5，SSH，未保存，按下切換窗格")
        // tooltip：完整指令、窗格數、狀態
        XCTAssertEqual(row.toolTip, "ssh autoserver\n1 個窗格\n連線中")
        XCTAssertEqual(disconnected.toolTip, "ssh pj2603018-1\n0 個窗格\n未連線")
        XCTAssertEqual(manual.toolTip, "ssh dev@10.0.0.5\n1 個窗格\n未保存")
        XCTAssertEqual(try saveButton(in: manual).accessibilityLabel(), "保存連線：dev@10.0.0.5")
    }

    // MARK: - 拖放

    func testTerminalDropOnSSHRowTargetsItsWorkspace() throws {
        try makeSidebar()
        let station = try XCTUnwrap(ids["站場模擬器"])
        let deploy = try XCTUnwrap(ids["部署"])
        let pane = try XCTUnwrap(manager.workspace(station)?.selectedTab?.activePaneID)
        let drag = transferDrag(.pane(pane))
        let sshRow = try rowIndex(of: "pj2603018-1")

        XCTAssertEqual(
            table.dataSource?.tableView?(table, validateDrop: drag, proposedRow: sshRow, proposedDropOperation: .on), .move)
        XCTAssertTrue(table.dataSource?.tableView?(table, acceptDrop: drag, row: sshRow, dropOperation: .on) ?? false)

        XCTAssertTrue(paneIDs(in: deploy).contains(pane), "搬到 SSH 列所屬的 Workspace")
        XCTAssertFalse(paneIDs(in: station).contains(pane))
    }

    func testTerminalDropOnOwnWorkspacesSSHRowIsRejected() throws {
        try makeSidebar()
        let deploy = try XCTUnwrap(ids["部署"])
        let pane = try XCTUnwrap(manager.workspace(deploy)?.selectedTab?.activePaneID)

        XCTAssertEqual(
            table.dataSource?.tableView?(
                table, validateDrop: transferDrag(.pane(pane)), proposedRow: try rowIndex(of: "autoserver"),
                proposedDropOperation: .on), [], "終端機已經在這個 Workspace")
    }

    func testDepartmentTabDropUsesTheTargetWorkspaceForWorkspaceAndSSHRows() throws {
        let store = try DepartmentTestScene()
        try makeSidebar(departments: store.center)
        let source = try XCTUnwrap(ids["站場模擬器"])
        let occupied = try XCTUnwrap(ids["部署"])
        let taskWorkspace = try XCTUnwrap(ids["splex"])
        let tab = try XCTUnwrap(manager.workspace(source)?.selectedTab)
        _ = try store.center.createDepartment(DepartmentDraft(
            name: "PM-NCU", duty: "測試", workspaceID: source, agentType: .claude, paneID: tab.activePaneID))
        _ = try store.add("目標部門", workspaceID: occupied)
        let task = TaskModel(
            id: TaskID(), name: "任務", prompt: "測試", repositoryRoot: "/fixture", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fixture",
            worktreePath: "/fixture/task", workspaceID: taskWorkspace, state: .working, createdAt: Date())
        let tasks = TaskManager(workspaces: manager, git: FakeTaskGit(), document: TaskDocument(tasks: [task]), save: { _ in })
        sidebar.tasks = tasks
        manager.isTaskWorkspace = { [weak tasks] in tasks?.task(forWorkspace: $0) != nil }
        sidebar.reload()

        let mainWindow = try XCTUnwrap(window)
        var presented: [NSAlert] = []
        sidebar.presentTransferError = { [weak mainWindow] error, parent in
            XCTAssertTrue(parent === mainWindow)
            guard let block = error as? DepartmentTransferBlock else {
                XCTFail("應說明不能搬移的原因")
                return
            }
            presented.append(WorkspaceSidebarViewController.departmentTransferAlert(for: block))
        }
        var activations = 0
        sidebar.onActivateTerminal = { activations += 1 }
        let drag = try tabDrag(tab.id)
        let occupiedMessage = "這個 Workspace 已有部門 目標部門。一個 Workspace 只能有一個部門。"
        let taskMessage = "這是任務的 Workspace，不能放部門。"
        let restrictedRows = [
            ("部署", "部署", occupiedMessage), ("autoserver", "部署", occupiedMessage),
            ("splex", "splex", taskMessage), ("dev@10.0.0.5", "splex", taskMessage),
        ]
        for (rowName, workspaceName, message) in restrictedRows {
            let row = try rowIndex(of: rowName)
            XCTAssertEqual(
                table.dataSource?.tableView?(table, validateDrop: drag, proposedRow: row, proposedDropOperation: .on),
                .move)
            XCTAssertEqual(table.dataSource?.tableView?(table, acceptDrop: drag, row: row, dropOperation: .on), false)
            let alert = try XCTUnwrap(presented.popLast())
            XCTAssertEqual(alert.messageText, "PM-NCU 不能移到「\(workspaceName)」")
            XCTAssertEqual(alert.informativeText, message)
            XCTAssertEqual(alert.buttons.map(\.title), ["好"])
            XCTAssertEqual(manager.selectedWorkspace?.id, source)
            XCTAssertTrue(paneIDs(in: source).contains(tab.activePaneID))
        }
        XCTAssertEqual(activations, 0)

        _ = try store.add("任務內的部門", workspaceID: taskWorkspace)
        let taskRow = try rowIndex(of: "splex")
        XCTAssertEqual(table.dataSource?.tableView?(table, acceptDrop: drag, row: taskRow, dropOperation: .on), false)
        XCTAssertEqual(try XCTUnwrap(presented.popLast()).informativeText, taskMessage)

        let target = try manager.createWorkspace(
            name: "可搬移", workingDirectory: "/fixture", linkToProject: false, select: false)
        let allowedRow = try rowIndex(of: "可搬移")
        XCTAssertEqual(table.dataSource?.tableView?(
            table, validateDrop: drag, proposedRow: allowedRow, proposedDropOperation: .on), .move)
        XCTAssertEqual(table.dataSource?.tableView?(table, acceptDrop: drag, row: allowedRow, dropOperation: .on), true)
        XCTAssertTrue(presented.isEmpty)
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(manager.selectedWorkspace?.id, target)
        XCTAssertEqual(manager.department(at: tab.activePaneID, in: target)?.name, "PM-NCU")
        XCTAssertNotNil(tasks.task(forWorkspace: taskWorkspace))
    }

    func testDepartmentTabDropReportsSaveFailureWithoutChangingSelection() throws {
        let store = try DepartmentTestScene()
        let failure = CocoaError(.fileWriteNoPermission)
        let center = try DepartmentCenter(repository: store.repository, writeImmediately: { _ in throw failure })
        try makeSidebar(departments: center)
        let source = try XCTUnwrap(ids["站場模擬器"])
        let tab = try XCTUnwrap(manager.workspace(source)?.selectedTab)
        _ = try center.createDepartment(DepartmentDraft(
            name: "PM-NCU", duty: "測試", workspaceID: source, agentType: .claude, paneID: tab.activePaneID))
        let mainWindow = try XCTUnwrap(window)
        var errors: [CocoaError.Code] = []
        sidebar.presentTransferError = { [weak mainWindow] error, parent in
            XCTAssertTrue(parent === mainWindow)
            if let error = error as? CocoaError { errors.append(error.code) }
        }
        sidebar.onActivateTerminal = { XCTFail("存檔失敗不應切換終端機") }

        let drag = try tabDrag(tab.id)
        let row = try rowIndex(of: "部署")
        XCTAssertEqual(
            table.dataSource?.tableView?(table, validateDrop: drag, proposedRow: row, proposedDropOperation: .on), .move)
        XCTAssertEqual(table.dataSource?.tableView?(table, acceptDrop: drag, row: row, dropOperation: .on), false)

        XCTAssertEqual(errors, [failure.code])
        XCTAssertEqual(manager.selectedWorkspace?.id, source)
        XCTAssertEqual(manager.department(at: tab.activePaneID, in: source)?.name, "PM-NCU")
    }

    // MARK: - 列變動

    func testSSHRowAppearingAboveSelectionKeepsSelection() throws {
        try makeSidebar(selecting: "splex")
        let selected = try XCTUnwrap(ids["splex"])
        let rowBefore = table.selectedRow
        XCTAssertEqual(rowBefore, try rowIndex(of: "splex"))

        // 上方的 Workspace 手打 ssh，SSH 列出現在選取列上方。
        let station = try XCTUnwrap(fakes[try XCTUnwrap(ids["站場模擬器"])])
        station.sshCommand = try command("ops@10.0.0.7")
        manager.refreshStatuses()

        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
        XCTAssertEqual(table.selectedRow, rowBefore + 1, "選取跟著 Workspace 往下移")
        XCTAssertEqual(try rowIndex(of: "ops@10.0.0.7"), 1)

        // ssh 結束，列消失，選取跟著回來。
        station.sshCommand = nil
        manager.refreshStatuses()

        XCTAssertEqual(manager.selectedWorkspace?.id, selected)
        XCTAssertEqual(table.selectedRow, rowBefore)
    }

    func testUnchangedEntriesDoNotReloadTable() throws {
        try makeSidebar()
        try cell(row: try rowIndex(of: "autoserver")).toolTip = "未重載"
        try label("站場模擬器", row: 0).toolTip = "未重載"

        for _ in 0..<3 {
            manager.refreshStatuses()
            sidebar.reload()
        }

        XCTAssertEqual(try cell(row: try rowIndex(of: "autoserver")).toolTip, "未重載", "Row 相等時不呼叫 reloadData，防止 Sidebar 閃爍")
        XCTAssertEqual(try label("站場模擬器", row: 0).toolTip, "未重載")
    }

    // MARK: - 主視窗接線

    /// 主視窗把 SSH 列的點擊交給 `openSSH`：沒有連線中的窗格時向右分割，新窗格帶著 ssh 的啟動輸入。
    func testClickingSSHRowInMainWindowStartsSSHInNewPane() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        let id = try manager.createWorkspace(name: "部署", workingDirectory: "/a/部署", linkToProject: false)
        try manager.addSSHConnection(name: "autoserver", command: command("autoserver"), to: id)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? WorkspaceSidebarViewController)
        let sessionCount = engine.createdSessions.count

        sidebar.activateRow(1)

        XCTAssertEqual(engine.createdSessions.count, sessionCount + 1, "向右分割出新窗格")
        XCTAssertEqual(engine.createdSessions.last?.configuration.initialInput, try command("autoserver").launchInput)
    }

    // MARK: - 輔助

    private func command(_ text: String) throws -> SSHCommand {
        try SSHCommand.parse(text).get()
    }

    /// 三個 Workspace：部署有保存的 autoserver（窗格正在連）與 pj2603018-1（未連線），splex 的窗格手打 ssh（未保存）。
    /// 列：0 站場模擬器、1 部署、2 autoserver、3 pj2603018-1、4 splex、5 dev@10.0.0.5。
    /// 有 `project` 時站場模擬器與部署是它的成員，最上面多一條群組列，其餘列往下一列。
    private func makeSidebar(
        selecting selected: String = "站場模擬器", width: CGFloat = 260, groupedIn project: ProjectModel? = nil,
        departments: DepartmentCenter? = nil
    ) throws {
        var document = WorkspaceDocument()
        document.projects = project.map { [$0] } ?? []
        manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil }, departments: departments)
        for name in ["站場模擬器", "部署", "splex"] {
            let id = try manager.createWorkspace(
                name: name, workingDirectory: "/a/\(name)", linkToProject: false,
                projectID: name == "splex" ? nil : project?.id)
            ids[name] = id
            fakes[id] = try XCTUnwrap(engine.createdSessions.last)
        }
        let deploy = try XCTUnwrap(ids["部署"])
        try manager.addSSHConnection(name: "autoserver", command: command("autoserver"), to: deploy)
        pjID = try manager.addSSHConnection(name: "pj2603018-1", command: command("pj2603018-1"), to: deploy)
        try XCTUnwrap(fakes[deploy]).sshCommand = try command("autoserver")
        try XCTUnwrap(fakes[try XCTUnwrap(ids["splex"])]).sshCommand = try command("dev@10.0.0.5")
        manager.selectWorkspace(try XCTUnwrap(ids[selected]))
        manager.refreshStatuses()

        sidebar = WorkspaceSidebarViewController(manager: manager)
        let window = SSHRowTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 1000), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentViewController = sidebar
        // 指定 contentViewController 時視窗會改成 View 的大小，要在之後才設定。
        window.setContentSize(NSSize(width: width, height: 1000))
        self.window = window
        table = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)
        manager.onChange = { [weak sidebar] _ in sidebar?.reload() }
        sidebar.reload()
        layoutWindow()
    }

    private func layoutWindow() {
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func paneIDs(in workspaceID: WorkspaceID) -> [PaneID] {
        manager.workspace(workspaceID)?.tabs.flatMap(\.layout.paneIDs) ?? []
    }

    private func cell(row: Int) throws -> NSView {
        try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true), "第 \(row) 列沒有 cell")
    }

    private func sshCell(row: Int) throws -> SidebarSSHRowView {
        try XCTUnwrap(try cell(row: row) as? SidebarSSHRowView, "第 \(row) 列不是 SSH 列")
    }

    private func saveButton(in cell: NSView) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: cell).first, "SSH 列要有保存按鈕")
    }

    private func saveButton(row name: String) throws -> NSButton {
        try saveButton(in: try sshCell(row: try rowIndex(of: name)))
    }

    private func visibleTexts(row: Int) -> [String] {
        descendants(of: NSTextField.self, in: table.view(atColumn: 0, row: row, makeIfNecessary: true))
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }.map(\.stringValue)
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

    private func label(_ text: String, row: Int) throws -> NSTextField {
        try XCTUnwrap(descendants(of: NSTextField.self, in: try cell(row: row)).first { $0.stringValue == text },
                      "第 \(row) 列沒有「\(text)」：\(visibleTexts(row: row))")
    }

    private func badge(row: Int) throws -> StatusBadge {
        try XCTUnwrap(descendants(of: StatusBadge.self, in: try cell(row: row)).first)
    }

    /// `SSH` 字樣前的連線圖示（SSH 列裡唯一的圖片 View；保存按鈕是 NSButton）。
    private func connectionIcon(row: Int) throws -> NSImageView {
        try XCTUnwrap(descendants(of: NSImageView.self, in: try cell(row: row)).first, "第 \(row) 列沒有連線圖示")
    }

    private func isShowing(_ symbol: String, in imageView: NSImageView) throws -> Bool {
        let expected = try XCTUnwrap(NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
        return imageView.image?.tiffRepresentation == expected.tiffRepresentation
    }

    /// 排版用的對齊框（文字欄位扣掉 2pt 內距，就是文字實際的位置），換算到 cell 座標。
    private func alignmentFrame(_ view: NSView, row: Int) throws -> NSRect {
        let cell = try cell(row: row)
        cell.layoutSubtreeIfNeeded()
        let superview = try XCTUnwrap(view.superview)
        return superview.convert(view.alignmentRect(forFrame: view.frame), to: cell)
    }

    /// 文字實際的起點，換算到 cell 座標。
    private func textX(_ text: String, row: Int) throws -> CGFloat {
        let cell = try cell(row: row)
        cell.layoutSubtreeIfNeeded()
        let label = try label(text, row: row)
        return label.convert(label.bounds, to: cell).minX
    }

    private func rowIndex(of name: String) throws -> Int {
        try XCTUnwrap((0..<table.numberOfRows).first { visibleTexts(row: $0).contains(name) }, "看不到「\(name)」")
    }

    private func hoverEvent(_ type: NSEvent.EventType) throws -> NSEvent {
        try XCTUnwrap(NSEvent.enterExitEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }

    /// 125 是 ↓、126 是 ↑；表格靠方向鍵字元判斷動作，事件要帶上。
    private func pressArrow(keyCode: UInt16) throws {
        window?.makeFirstResponder(table)
        let functionKey = keyCode == 125 ? NSDownArrowFunctionKey : NSUpArrowFunctionKey
        let characters = String(try XCTUnwrap(UnicodeScalar(functionKey)))
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        table.keyDown(with: event)
    }

    private func mouseEvent(_ type: NSEvent.EventType, row: Int, clickCount: Int = 1) -> NSEvent {
        let rect = table.rect(ofRow: row)
        return mouseEvent(type, at: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil), clickCount: clickCount)
    }

    /// `location` 是視窗座標。
    private func mouseEvent(_ type: NSEvent.EventType, at location: NSPoint, clickCount: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: clickCount, pressure: 1)!
    }

    /// 測試視窗回報的游標位置（視窗座標）。
    private func moveMouse(to location: NSPoint) throws {
        try XCTUnwrap(window as? SSHRowTestWindow).mouseLocation = location
    }

    private func center(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// 點在表格座標的某一點（例如留白）。點擊被忽略時放開事件沒有被追蹤迴圈取走，要清掉，免得影響下一次點擊。
    private func click(atTablePoint point: NSPoint) {
        window?.makeFirstResponder(table)
        let location = table.convert(point, to: nil)
        window?.postEvent(mouseEvent(.leftMouseUp, at: location), atStart: false)
        table.mouseDown(with: mouseEvent(.leftMouseDown, at: location))
        NSApp.discardEvents(matching: .leftMouseUp, before: nil)
    }

    /// 走 NSTableView 真正的滑鼠流程：它在 mouseDown 裡用追蹤迴圈等放開，所以先把放開事件排進佇列。
    private func click(row: Int, clickCount: Int = 1) {
        window?.makeFirstResponder(table)
        let down = mouseEvent(.leftMouseDown, row: row, clickCount: clickCount)
        window?.postEvent(mouseEvent(.leftMouseUp, row: row, clickCount: clickCount), atStart: false)
        table.mouseDown(with: down)
    }

    /// 從窗格標題列或 Tab 拖來的終端機。
    private func transferDrag(_ transfer: TerminalTransfer, source: NSDraggingSource? = nil) -> SSHRowFakeDraggingInfo {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexDragTest-\(UUID().uuidString)"))
        addTeardownBlock { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([transfer.pasteboardItem])
        return SSHRowFakeDraggingInfo(pasteboard: pasteboard, source: source)
    }

    private func tabDrag(_ id: TabID) throws -> SSHRowFakeDraggingInfo {
        let strip = TabStripView()
        strip.update(items: [TabStripView.Item(id: id, title: "部門", status: nil)], selectedID: id)
        let tabButton = try XCTUnwrap(descendants(of: NSButton.self, in: strip).first {
            $0.identifier?.rawValue == id.description && $0.accessibilityRole() == .radioButton
        } as? NSDraggingSource)
        return transferDrag(.tab(id), source: tabButton)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

/// NSTableView 只在 key window 處理點擊與按鍵，而測試程序在背景，真的視窗成不了 key。
/// 游標位置也由測試指定（預設在視窗外），結果才不受執行測試時真實滑鼠的位置影響。
private final class SSHRowTestWindow: NSWindow {
    var mouseLocation = NSPoint(x: -10_000, y: -10_000)
    override var isKeyWindow: Bool { true }
    override var mouseLocationOutsideOfEventStream: NSPoint { mouseLocation }
}

/// 代替系統的拖曳資訊：只提供剪貼簿與拖曳來源。
@MainActor
private final class SSHRowFakeDraggingInfo: NSObject, @MainActor NSDraggingInfo {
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

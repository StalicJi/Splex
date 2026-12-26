import AppKit
import XCTest
@testable import Splex

/// Sidebar 的任務列與 CLI 開的任務：tooltip 寫出開啟者，建立時不搶選取與焦點（spec 6.2、8）。
/// 使用主視窗、假 git 與假終端機引擎。
@MainActor
final class SidebarTaskTooltipTests: XCTestCase {
    private static let repositoryRoot = "/w/splex"
    private static let origin = TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "主控")

    private var engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private var controller: MainWindowController?
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    /// 主控 Workspace（主工作目錄）；`existingTasks` 的 Workspace 也一起建立。
    private func makeController(existingTasks: [TaskOrigin?] = []) throws -> NSWindow {
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { [git] in $0 == Self.repositoryRoot || git.worktrees.contains($0) || $0.hasPrefix("/work/") },
            locateConversation: { _ in nil })
        _ = try workspaces.createWorkspace(name: "主控", workingDirectory: Self.repositoryRoot, linkToProject: false)
        let records = try existingTasks.enumerated().map { index, origin in
            let path = "/work/task-\(index)"
            let workspaceID = try workspaces.createWorkspace(name: "Task \(index)", workingDirectory: path, linkToProject: false)
            return TaskModel(
                id: TaskID(), name: "Task \(index)", prompt: "p", repositoryRoot: Self.repositoryRoot, baseBranch: "main",
                baseCommit: String(repeating: "a", count: 40), branch: "task/task-\(index)", worktreePath: path,
                workspaceID: workspaceID, state: .working, createdAt: Date(), origin: origin)
        }
        tasks = TaskManager(
            workspaces: workspaces, git: git, document: TaskDocument(tasks: records), save: { _ in },
            directoryExists: { [git] in $0 == Self.repositoryRoot || git.worktrees.contains($0) })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return try XCTUnwrap(controller.window)
    }

    func testOriginShowsInTaskTooltip() throws {
        let window = try makeController(existingTasks: [nil, Self.origin])
        let table = try sidebarTable(in: window)

        XCTAssertEqual(try taskLabel(table, row: 1).toolTip, "任務 · 進行中\n由 claude 執行")
        XCTAssertEqual(try taskLabel(table, row: 2).toolTip, "任務 · 進行中\n由 claude 執行\n由「主控」的終端機以 splex 開啟")
        XCTAssertEqual(try taskLabel(table, row: 2).stringValue, "任務 · 進行中", "列上的文字不變")
    }

    func testTooltipNamesCodex() throws {
        let window = try makeController(existingTasks: [Self.origin])
        var task = try XCTUnwrap(tasks.tasks.first)
        task.agentType = .codex
        XCTAssertEqual(task.tooltip(addingAgentAndOriginTo: "任務 · 進行中"),
                       "任務 · 進行中\n由 codex 執行\n由「主控」的終端機以 splex 開啟")
        XCTAssertEqual(task.tooltip(addingAgentAndOriginTo: nil), "由 codex 執行\n由「主控」的終端機以 splex 開啟")
        _ = window
    }

    /// 在主控的終端機裡以 splex 開任務：Sidebar 多一列，但選取與鍵盤焦點都留在原本的終端機。
    func testCLITaskKeepsSelectionAndFocus() async throws {
        engine.makeFocusView = { FocusableView() }
        let window = try makeController()
        let terminal = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertTrue(window.makeFirstResponder(terminal.focusView))
        let selected = workspaces.document.selectedWorkspaceID

        let id = try await tasks.create(
            TaskManager.Draft(repositoryRoot: Self.repositoryRoot, baseBranch: "main", name: "Fix Login", prompt: "把登入修好"),
            origin: Self.origin)
        // 讓建立之後排進主執行緒的重載、版面更新都跑完。
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertNotNil(tasks.task(id))
        XCTAssertEqual(workspaces.workspaces.count, 2, "任務 Workspace 已建立")
        XCTAssertEqual(workspaces.document.selectedWorkspaceID, selected, "不切換到新任務")
        XCTAssertTrue(window.firstResponder === terminal.focusView, "焦點留在原本的終端機：\(String(describing: window.firstResponder))")
    }


    // MARK: - 檢查狀態

    private func checkStatus(
        _ phase: TaskCheckStatus.Phase, stale: Bool = false, stepState: TaskCheckStep.StepState = .failed(exitCode: 1),
        stepName: String = "測試"
    ) -> TaskCheckStatus {
        let step = TaskCheckStep(checkID: CheckID(), name: stepName, command: "make test", state: stepState, duration: 3)
        return TaskCheckStatus(
            phase: phase, isStale: stale, modifiedPaths: [], steps: [step],
            startedAt: Date(timeIntervalSince1970: 1_792_000_000), finishedAt: Date(timeIntervalSince1970: 1_792_000_003),
            queuedBehind: nil)
    }

    private func applyCheckStatus(_ status: TaskCheckStatus) throws {
        let controller = try XCTUnwrap(controller)
        controller.checkStatusProvider = { _ in status }
        controller.taskChecks.onChange?()
    }

    private func rowCell(_ table: NSTableView, row: Int) throws -> NSView {
        try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true))
    }

    func testTaskLayerShowsCheckSummary() throws {
        let window = try makeController(existingTasks: [nil])
        let table = try sidebarTable(in: window)
        try applyCheckStatus(checkStatus(.failed(step: 0)))

        let label = try taskLabel(table, row: 1)
        XCTAssertEqual(label.stringValue, "任務 · 進行中 · 測試失敗", "狀態後接短句；符號在第二行尾端")
        let icons = descendants(of: NSImageView.self, in: try rowCell(table, row: 1)).filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.image?.accessibilityDescription == "測試失敗"
        }
        XCTAssertEqual(icons.count, 1, "第二行尾端有檢查符號")
        XCTAssertTrue(label.toolTip?.contains("第 1/1 項，結束碼 1") == true, "\(String(describing: label.toolTip))")
        XCTAssertTrue(try rowCell(table, row: 1).accessibilityLabel()?.contains("測試失敗") == true)
    }

    /// 220pt 的 Sidebar、任務層第二行很長：前段文字（任務狀態＋短句）截斷，尾端的檢查符號完整可見；
    /// 完整短句寫在 tooltip 與語音名稱。
    func testTaskLayerCheckSymbolStaysVisibleInNarrowSidebar() throws {
        let window = try makeController(existingTasks: [nil])
        window.orderFront(nil)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitView.setPosition(220, ofDividerAt: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        let table = try sidebarTable(in: window)
        XCTAssertFalse(table.isHiddenOrHasHiddenAncestor, "Sidebar 沒有收合")
        XCTAssertEqual(table.frame.width, 220, accuracy: 1, "Sidebar 縮到最窄 220pt")
        let phrase = "端對端整合測試資料庫遷移失敗"
        try applyCheckStatus(checkStatus(.failed(step: 0), stepName: "端對端整合測試資料庫遷移"))
        window.contentView?.layoutSubtreeIfNeeded()

        let cell = try rowCell(table, row: 1)
        cell.layoutSubtreeIfNeeded()
        let icons = descendants(of: NSImageView.self, in: cell).filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.image?.accessibilityDescription == phrase
        }
        XCTAssertEqual(icons.count, 1, "任務層第二行尾端有檢查符號")
        let icon = try XCTUnwrap(icons.first)
        let frame = icon.convert(icon.bounds, to: cell)
        XCTAssertGreaterThan(frame.width, 0, "符號沒有被壓扁")
        XCTAssertGreaterThanOrEqual(frame.width, icon.intrinsicContentSize.width - 0.5, "符號完整")
        XCTAssertTrue(cell.bounds.contains(frame), "符號在列裡面：\(frame) / \(cell.bounds)")
        XCTAssertEqual(icon.contentCompressionResistancePriority(for: .horizontal), .required)
        XCTAssertTrue(icon.toolTip?.contains(phrase) == true, "符號本身也有 tooltip：\(String(describing: icon.toolTip))")
        let count = try XCTUnwrap(descendants(of: NSTextField.self, in: cell).first {
            !$0.isHiddenOrHasHiddenAncestor && $0.toolTip == "還開著／全部終端機"
        }, "任務層顯示終端機數量")
        let countFrame = count.convert(count.bounds, to: cell)
        XCTAssertLessThanOrEqual(frame.maxX, countFrame.minX, "符號在數量前面、不重疊")
        let secondLine = try XCTUnwrap(icon.superview as? NSStackView)
        XCTAssertEqual(secondLine.customSpacing(after: icon), Spacing.small, "符號與數量之間留 Spacing.small")
        XCTAssertGreaterThan(countFrame.minX - frame.maxX, secondLine.spacing, "比一般間距寬")

        let label = try taskLabel(table, row: 1)
        XCTAssertLessThanOrEqual(label.convert(label.bounds, to: cell).maxX, frame.minX, "前段文字在符號前面截斷")
        XCTAssertTrue(label.toolTip?.contains(phrase) == true, "\(String(describing: label.toolTip))")
        XCTAssertTrue(cell.accessibilityLabel()?.contains(phrase) == true, "\(String(describing: cell.accessibilityLabel()))")
    }

    /// WAIT 的「回答完成」那一層：第二行尾端放不壓縮的符號，短句只在語音名稱與 tooltip。
    func testNoticeLayerKeepsTrailingCheckSymbol() throws {
        let window = try makeController(existingTasks: [nil])
        let table = try sidebarTable(in: window)
        let taskWorkspace = try XCTUnwrap(workspaces.workspaces.last)
        let tab = try XCTUnwrap(workspaces.workspace(taskWorkspace.id)?.selectedTab)
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        XCTAssertTrue(workspaces.raiseAgentAlert(.answered("改好了", at: Date()), for: sessionID))
        try applyCheckStatus(checkStatus(.failed(step: 0)))

        let cell = try rowCell(table, row: 1)
        let icons = descendants(of: NSImageView.self, in: cell).filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.image?.accessibilityDescription == "測試失敗"
        }
        XCTAssertEqual(icons.count, 1, "第二行尾端有檢查符號")
        XCTAssertEqual(icons.first?.contentCompressionResistancePriority(for: .horizontal), .required)
        XCTAssertTrue(icons.first?.toolTip?.contains("測試失敗") == true, "提示層的符號也有 tooltip：\(String(describing: icons.first?.toolTip))")
        XCTAssertTrue(cell.accessibilityLabel()?.contains("測試失敗") == true, "\(String(describing: cell.accessibilityLabel()))")
        let notice = try XCTUnwrap(descendants(of: NSTextField.self, in: cell).first { !$0.isHidden && $0.stringValue.contains("改好了") })
        XCTAssertTrue(notice.toolTip?.contains("測試失敗") == true, "\(String(describing: notice.toolTip))")
        XCTAssertFalse(notice.stringValue.contains("測試失敗"), "短句不寫在第二行文字")
    }

    /// 檢查執行中時間往前走、狀態不變：Sidebar 的列內容不變，不重載清單（tooltip 不帶經過時間）。
    func testRunningCheckDoesNotReloadSidebarAsTimePasses() throws {
        let window = try makeController(existingTasks: [nil])
        let table = try sidebarTable(in: window)
        func running(startedSecondsAgo seconds: TimeInterval) -> TaskCheckStatus {
            let step = TaskCheckStep(checkID: CheckID(), name: "測試", command: "make test", state: .running)
            return TaskCheckStatus(
                phase: .running(step: 0, of: 1), isStale: false, modifiedPaths: [], steps: [step],
                startedAt: Date().addingTimeInterval(-seconds), finishedAt: nil, queuedBehind: nil)
        }
        try applyCheckStatus(running(startedSecondsAgo: 65))
        let tooltip = try XCTUnwrap(try taskLabel(table, row: 1).toolTip)
        XCTAssertTrue(tooltip.hasSuffix("正在執行 測試（1/1）"), tooltip)
        // 重載會依列內容重新設定 tooltip；標記還在就代表沒有重載。
        try taskLabel(table, row: 1).toolTip = "未重載"

        try applyCheckStatus(running(startedSecondsAgo: 125))

        XCTAssertEqual(try taskLabel(table, row: 1).toolTip, "未重載", "狀態沒變時不重載 Sidebar")
    }

    func testStaleNotShownInSidebar() throws {
        let window = try makeController(existingTasks: [nil])
        let table = try sidebarTable(in: window)
        try applyCheckStatus(checkStatus(.failed(step: 0), stale: true))

        XCTAssertEqual(try taskLabel(table, row: 1).stringValue, "任務 · 進行中", "過期的結果不上 Sidebar")
        try applyCheckStatus(checkStatus(.incomplete))
        XCTAssertEqual(try taskLabel(table, row: 1).stringValue, "任務 · 進行中", "未完成不上 Sidebar")
    }

    // MARK: - 輔助

    private func sidebarTable(in window: NSWindow) throws -> NSTableView {
        try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
    }

    private func taskLabel(_ table: NSTableView, row: Int) throws -> NSTextField {
        let labels = descendants(of: NSTextField.self, in: table.view(atColumn: 0, row: row, makeIfNecessary: true))
        return try XCTUnwrap(labels.first { $0.stringValue.hasPrefix("任務 · ") }, "第 \(row) 列沒有任務狀態")
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

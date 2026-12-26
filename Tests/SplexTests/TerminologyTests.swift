import AppKit
import XCTest
@testable import Splex

/// 用詞統一：狀態、任務動作與快捷鍵在各處只用同一個名字。
@MainActor
final class TerminologyTests: XCTestCase {
    private let engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private var controller: MainWindowController?

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        try await super.tearDown()
    }

    private func makeWorkspaces() throws -> WorkspaceManager {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/app", "/work/app.worktrees/fix-login"].contains($0) },
            locateConversation: { _ in nil })
        _ = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        return workspaces
    }

    private func makeTask(state: TaskState, workspaceID: WorkspaceID = WorkspaceID()) -> TaskModel {
        TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "p", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: state, createdAt: Date())
    }

    // MARK: - 狀態名稱

    func testStatusSpokenNames() {
        XCTAssertEqual(SessionStatus.waiting.spokenName, "輪到你")
        let badge = StatusBadge()
        badge.status = .waiting
        XCTAssertEqual(badge.toolTip, "輪到你")
    }

    // MARK: - 快捷鍵提示

    func testShortcutHintsUseMenuModifierOrder() throws {
        let workspaces = try makeWorkspaces()
        let id = try XCTUnwrap(workspaces.selectedWorkspace?.id)
        let firstPane = try XCTUnwrap(workspaces.selectedWorkspace?.selectedTab?.activePaneID)
        workspaces.split(firstPane, placement: .right, in: id)
        workspaces.toggleZoom(in: id)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()

        var hints: [String] = []
        func collect(_ view: NSView) {
            view.toolTip.map { hints.append($0) }
            (view as? NSTextField).map { hints.append($0.stringValue) }
            view.subviews.forEach(collect)
        }
        window.contentView.map(collect)

        XCTAssertFalse(hints.contains { $0.contains("⌘⇧") }, "\(hints)")
        XCTAssertTrue(hints.contains("還原窗格（⇧⌘↩）"), "\(hints)")
        XCTAssertTrue(hints.contains("關閉窗格（⌘W）"), "\(hints)")
        XCTAssertTrue(hints.contains("已放大窗格（⇧⌘↩ 還原）"), "\(hints)")
    }

    // MARK: - Sidebar 右鍵

    func testSidebarContextMenuNamesWorkspaceSettingsAndTaskDiscard() throws {
        let workspaces = try makeWorkspaces()
        let taskWorkspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        let tasks = TaskManager(
            workspaces: workspaces, git: git,
            document: TaskDocument(tasks: [makeTask(state: .working, workspaceID: taskWorkspaceID)]), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        let table = try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
        let sidebar = try XCTUnwrap(table.delegate as? WorkspaceSidebarViewController)
        let menu = try XCTUnwrap(table.menu)

        sidebar.prepareContextMenu(menu, forRow: 0)
        XCTAssertTrue(menu.items.map(\.title).contains("Workspace 設定…"))
        XCTAssertTrue(menu.items.map(\.title).contains("刪除 Workspace…"))

        sidebar.prepareContextMenu(menu, forRow: 1)
        XCTAssertFalse(menu.items.map(\.title).contains("刪除 Workspace…"))
        let discard = try XCTUnwrap(menu.items.first { $0.title == "丟棄任務…" })
        menu.performActionForItem(at: menu.index(of: discard))

        waitUntil("顯示丟棄任務的確認") { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertTrue(texts(in: sheet.contentView).contains { $0.contains("要丟棄任務「") }, "\(texts(in: sheet.contentView))")
    }

    // MARK: - 孤兒任務區

    private func makeOrphanWindow(state: TaskState) throws -> NSWindow {
        let workspaces = try makeWorkspaces()
        let tasks = TaskManager(
            workspaces: workspaces, git: git, document: TaskDocument(tasks: [makeTask(state: state)]), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return try XCTUnwrap(controller.window)
    }

    private func buttonTitles(in root: NSView?) -> [String] {
        descendants(of: NSButton.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.title)
    }

    func testOrphanButtonsUseTaskTerms() throws {
        let missing = try makeOrphanWindow(state: .missing)
        let missingTitles = buttonTitles(in: missing.contentView)
        XCTAssertTrue(missingTitles.contains("丟棄任務…") && missingTitles.contains("只移除紀錄…"), "\(missingTitles)")
        XCTAssertFalse(missingTitles.contains("重試清理"))

        let failed = try makeOrphanWindow(state: .cleanupFailed(step: .removeWorktree, message: "rm 失敗"))
        let failedTitles = buttonTitles(in: failed.contentView)
        XCTAssertTrue(failedTitles.contains("重試清理") && failedTitles.contains("只移除紀錄…"), "\(failedTitles)")
        XCTAssertFalse(failedTitles.contains("丟棄任務…"))
    }

    func testOrphanTooltipKeepsFailureMessage() throws {
        let window = try makeOrphanWindow(state: .cleanupFailed(step: .removeWorktree, message: "rm 失敗"))
        let name = try XCTUnwrap(descendants(of: NSTextField.self, in: window.contentView)
            .first { $0.stringValue.hasPrefix("Fix Login（") })
        let explanation = try XCTUnwrap(TaskState.cleanupFailed(step: .removeWorktree, message: "").explanation)
        XCTAssertEqual(name.toolTip, "\(explanation)\n\n失敗訊息：rm 失敗")
    }

    // MARK: - 任務列

    func testTaskStatesExplainThemselves() throws {
        let bar = TaskBarView()
        bar.update(makeTask(state: .missing), context: TaskBarContext(unpastedComments: 0, agentStatus: .none))
        let missingLabel = try XCTUnwrap(descendants(of: NSTextField.self, in: bar).first { $0.stringValue == TaskState.missing.title })
        XCTAssertEqual(missingLabel.toolTip, TaskState.missing.explanation)
        XCTAssertNotNil(TaskState.missing.explanation)

        let failed = TaskState.cleanupFailed(step: .removeWorktree, message: "rm 失敗")
        bar.update(makeTask(state: failed), context: TaskBarContext(unpastedComments: 0, agentStatus: .none))
        let failedLabel = try XCTUnwrap(descendants(of: NSTextField.self, in: bar).first { $0.stringValue == failed.title })
        let tip = try XCTUnwrap(failedLabel.toolTip)
        XCTAssertTrue(tip.contains(try XCTUnwrap(failed.explanation)) && tip.contains("失敗訊息：rm 失敗"), tip)

        XCTAssertNil(TaskState.working.explanation)
        XCTAssertNil(TaskState.reviewing.explanation)
    }

    // MARK: - 輔助

    private func texts(in root: NSView?) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

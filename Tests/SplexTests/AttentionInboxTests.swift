import AppKit
import XCTest
@testable import Splex

@MainActor
final class AttentionInboxTests: XCTestCase {
    private final class TerminalFocusView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    private let engine: FakeTerminalEngine = {
        let engine = FakeTerminalEngine()
        engine.makeFocusView = { TerminalFocusView() }
        return engine
    }()
    private lazy var manager = WorkspaceManager(
        document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
        directoryExists: { _ in true }, locateConversation: { _ in nil })
    private let git = FakeTaskGit()
    private let checkName = "驗證登入後的工作區切換"
    private let checkID = CheckID()

    private struct Scene {
        let controller: MainWindowController
        let tasks: TaskManager
        let start: WorkspaceID
        let failed: TaskModel
        let review: TaskModel
        let reviewPane: FakeTerminalSession
        let unknownPane: FakeTerminalSession
    }

    func testTaskReasonsFollowReviewAvailabilityAndCheckPriority() {
        let workspaceID = WorkspaceID()
        let cases: [(TaskState, TaskCheckStatus, AgentPaneStatus, Bool, AttentionInbox.TaskItem.Reason?)] = [
            (.working, checkStatus(.failed(step: 0)), .idle, false, .failedCheck(checkName)),
            (.reviewing, checkStatus(.failed(step: 0)), .none, false, .failedCheck(checkName)),
            (.working, checkStatus(.failed(step: 0), isStale: true), .idle, false, .awaitingReview),
            (.working, checkStatus(.none), .idle, false, .awaitingReview),
            (.working, checkStatus(.none), .none, false, .awaitingReview),
            (.working, checkStatus(.none), .idle, true, nil),
            (.working, checkStatus(.none), .none, true, nil),
            (.working, checkStatus(.failed(step: 0)), .busy, false, nil),
            (.working, checkStatus(.failed(step: 0)), .waiting("等你授權"), false, nil),
            (.working, checkStatus(.none), .unknown, false, nil),
            (.reviewing, checkStatus(.passed), .idle, false, nil),
            (.missing, checkStatus(.failed(step: 0)), .none, false, nil),
        ]
        for (state, check, status, hasOpenTabAgents, expected) in cases {
            let task = makeTask("任務", workspaceID: workspaceID, state: state)
            let inbox = AttentionInbox(tasks: [.init(
                task: task, check: check, agentStatus: status, hasOpenWorktreeTabAgents: hasOpenTabAgents)])
            XCTAssertEqual(inbox.tasks.map(\.reason), expected.map { [$0] } ?? [], "\(state) / \(status) / \(check.phase)")
        }
    }

    func testOnlyUnknownPanesAreListedAndKeepTheirReadFailureReason() {
        let workspaceID = WorkspaceID()
        let sqliteFailureID = SessionID()
        let missingStatusID = SessionID()
        let inbox = AttentionInbox(panes: [
            .init(workspaceID: workspaceID, sessionID: SessionID(), agent: .codex, status: .idle),
            .init(workspaceID: workspaceID, sessionID: sqliteFailureID, agent: .codex,
                  status: .unknown(detail: .sqlite(databaseName: "state_5.sqlite", code: 26))),
            .init(workspaceID: workspaceID, sessionID: missingStatusID, agent: .claude, status: .unknown),
        ])
        XCTAssertEqual(inbox.unreadablePanes, [
            .init(workspaceID: workspaceID, sessionID: sqliteFailureID, reason: "無法讀取 state_5.sqlite（SQLite 錯誤 26）"),
            .init(workspaceID: workspaceID, sessionID: missingStatusID, reason: "未取得 Claude Code 的狀態資料"),
        ])
    }

    func testMenuListsAllWorkspacesInSectionOrderAndPrefersFailure() throws {
        let scene = try makeScene()
        let failedPane = try XCTUnwrap(engine.createdSessions.dropFirst().first)
        let waitingSession = try XCTUnwrap(manager.workspace(scene.review.workspaceID)?.selectedTab)
        manager.setAgentWaiting(
            AgentWaiting(text: "等你授權", since: Date()),
            for: try XCTUnwrap(waitingSession.paneSessions[waitingSession.activePaneID]))
        failedPane.simulateAttention(.bell)

        let titles = menu(in: scene.controller).items.map { $0.attributedTitle?.string ?? $0.title }

        XCTAssertEqual(manager.selectedWorkspace?.id, scene.start)
        XCTAssertEqual(titles.filter { $0.hasSuffix("）") && !$0.contains("\n") }, [
            "新的（1）", "看過、仍在等你（1）", "任務（2）", "讀不到狀態（1）",
        ])
        XCTAssertEqual(titles.filter { $0.hasPrefix("W2 · 修正登入\n") }, [
            "W2 · 修正登入\n檢查失敗：\(checkName)",
        ])
        XCTAssertTrue(titles.contains("W3 · 更新文件\n等你審閱"))
        XCTAssertTrue(titles.contains("W3 · Codex 窗格\n未取得 Codex 的狀態資料"))
        XCTAssertFalse(titles.contains("沒有需要注意的終端機"))
    }

    func testFailedCheckMenuActionSelectsWorkspaceAndRevealsItsChecks() throws {
        let scene = try makeScene()
        let window = try XCTUnwrap(scene.controller.window)
        manager.selectWorkspace(scene.failed.workspaceID)
        scene.controller.toggleGitHistory(nil)
        manager.selectWorkspace(scene.start)
        scene.controller.toggleGitHistory(nil)
        XCTAssertTrue(scene.controller.isGitHistoryVisible)

        try clickItem(startingWith: "W2 · 修正登入\n", in: scene.controller)

        XCTAssertEqual(manager.selectedWorkspace?.id, scene.failed.workspaceID)
        XCTAssertFalse(scene.controller.isGitHistoryVisible)
        XCTAssertEqual(scene.tasks.task(scene.failed.id)?.state, .reviewing)
        window.contentView?.layoutSubtreeIfNeeded()
        let visibleChecks = visibleText(in: window.contentView)
        XCTAssertTrue(visibleChecks.contains(checkName), "審閱畫面顯示該任務的檢查")
    }

    func testReviewMenuActionFocusesTaskAgentInAnotherTab() throws {
        let scene = try makeScene()
        try assertActionFocuses(
            "W3 · 更新文件\n等你審閱", target: scene.reviewPane, in: scene)
    }

    func testUnreadableMenuActionFocusesItsTerminal() throws {
        let scene = try makeScene()
        try assertActionFocuses("W3 · Codex 窗格\n", target: scene.unknownPane, in: scene)
    }

    func testBellHighlightsForFailedCheckAndResetsWhenCheckPasses() throws {
        let workspaceID = try workspace("W2")
        let task = makeTask("修正登入", workspaceID: workspaceID, state: .reviewing)
        let start = try workspace("W1")
        let (_, controller) = try makeController(tasks: [task])
        var status = checkStatus(.failed(step: 0))
        controller.checkStatusProvider = { [self] id in id == task.id ? status : checkStatus(.none) }
        let bell = try XCTUnwrap(controller.window?.toolbar?.flattenedItems.first {
            $0.itemIdentifier == MainWindowController.notificationsToolbarItem
        })
        XCTAssertEqual(manager.selectedWorkspace?.id, start)
        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertTrue(manager.stillWaitingSessions.isEmpty)
        controller.taskChecks.setAttachesFailure(false, for: task.id)

        try assertBell(bell, symbol: "bell.badge", highlighted: true)

        status = checkStatus(.passed)
        controller.taskChecks.setAttachesFailure(false, for: task.id)

        try assertBell(bell, symbol: "bell", highlighted: false)
    }

    func testManualCodexPaneShowsSQLiteReadFailureInMenu() throws {
        let codex = try CodexHomeFixture()
        addTeardownBlock { codex.remove() }
        try codex.writeCorruptDatabase(version: 6)
        _ = try workspace("背景")
        let pane = try XCTUnwrap(engine.createdSessions.last)
        let process = AgentProcess(pid: 4242, startedAt: Date(), workingDirectory: "/work/背景")
        pane.codingAgent = .codex
        pane.foregroundProcessID = process.pid
        pane.simulateTitleChange("手動 Codex")
        _ = try workspace("目前")
        let (tasks, controller) = try makeController(tasks: [], codex: (codex.home, process))
        XCTAssertTrue(tasks.tasks.isEmpty)
        XCTAssertTrue(manager.tabAgents.isEmpty)

        let refreshed = expectation(description: "讀完 Codex 狀態")
        controller.refreshAgents { refreshed.fulfill() }
        wait(for: [refreshed], timeout: 5)

        let item = try XCTUnwrap(menu(in: controller).items.first {
            $0.attributedTitle?.string.hasPrefix("背景 · 手動 Codex\n") == true
        })
        XCTAssertEqual(item.attributedTitle?.string, "背景 · 手動 Codex\n無法讀取 state_6.sqlite（SQLite 錯誤 26）")
    }

    func testSplitRatioChangeDoesNotRebuildAttentionInbox() throws {
        let background = try workspace("背景")
        let task = makeTask("修正登入", workspaceID: background, state: .reviewing)
        let start = try workspace("目前")
        let tab = try XCTUnwrap(manager.workspace(start)?.selectedTab)
        _ = try XCTUnwrap(manager.split(tab.activePaneID, placement: .right, in: start))
        let (_, controller) = try makeController(tasks: [task])
        var status = checkStatus(.failed(step: 0))
        controller.checkStatusProvider = { [self] id in id == task.id ? status : checkStatus(.none) }
        let bell = try XCTUnwrap(controller.window?.toolbar?.flattenedItems.first {
            $0.itemIdentifier == MainWindowController.notificationsToolbarItem
        })
        controller.taskChecks.setAttachesFailure(false, for: task.id)
        try assertBell(bell, symbol: "bell.badge", highlighted: true)

        // 先換底層資料但不發檢查變更通知。若拖曳重算清單，鈴鐺會提前恢復平常樣式。
        status = checkStatus(.passed)
        manager.setSplitRatio(0.65, at: [], tab: tab.id, in: start)

        XCTAssertEqual(manager.workspace(start)?.selectedTab?.layout.ratio(at: []), 0.65)
        try assertBell(bell, symbol: "bell.badge", highlighted: true)

        let refreshed = expectation(description: "代理定期刷新路徑會重算清單")
        controller.refreshAgents { refreshed.fulfill() }
        wait(for: [refreshed], timeout: 5)
        try assertBell(bell, symbol: "bell", highlighted: false)
    }

    private func makeScene() throws -> Scene {
        let start = try workspace("W1")
        let failedID = try workspace("W2")
        let failedPane = try XCTUnwrap(engine.createdSessions.last)
        failedPane.codingAgent = .claude
        failedPane.foregroundProcessID = 4201
        let reviewID = try workspace("W3")
        let reviewPane = try XCTUnwrap(engine.createdSessions.last)
        reviewPane.codingAgent = .claude
        reviewPane.foregroundProcessID = 4202
        manager.newTab(in: reviewID)
        let unknownPane = try XCTUnwrap(engine.createdSessions.last)
        unknownPane.codingAgent = .codex
        unknownPane.simulateTitleChange("Codex 窗格")
        manager.newTab(in: reviewID)
        manager.selectWorkspace(start)

        let failed = makeTask("修正登入", workspaceID: failedID)
        let review = makeTask("更新文件", workspaceID: reviewID)
        let (tasks, controller) = try makeController(tasks: [failed, review]) { home in
            try home.register(pid: 4201, sessionId: "w2", status: "idle")
            try home.register(pid: 4202, sessionId: "w3", status: "idle")
        }
        controller.checkStatusProvider = { [self] id in
            checkStatus(id == failed.id ? .failed(step: 0) : .none)
        }

        let read = expectation(description: "讀完兩個任務 agent 的閒置狀態")
        controller.refreshAgents { read.fulfill() }
        wait(for: [read], timeout: 5)
        XCTAssertEqual(controller.agentPaneStatus(of: failed), .idle)
        XCTAssertEqual(controller.agentPaneStatus(of: review), .idle)
        return Scene(
            controller: controller, tasks: tasks, start: start, failed: failed, review: review,
            reviewPane: reviewPane, unknownPane: unknownPane)
    }

    private func makeController(
        tasks records: [TaskModel], codex: (home: URL, process: AgentProcess)? = nil,
        prepare: (ClaudeHomeFixture) throws -> Void = { _ in }
    ) throws -> (TaskManager, MainWindowController) {
        _ = NSApplication.shared
        let home = try ClaudeHomeFixture()
        addTeardownBlock { home.remove() }
        try prepare(home)
        let tasks = TaskManager(
            workspaces: manager, git: git, document: TaskDocument(tasks: records), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager,
            agentSources: AgentSources(
                usage: AgentUsageHomeFixture.empty,
                activity: AgentActivitySource(
                    claude: ClaudeActivityReader(home: home.home),
                    codex: CodexActivityReader(home: codex?.home ?? home.home))),
            tasks: tasks,
            inspectProcess: { pid in
                guard let process = codex?.process, process.pid == pid else { return nil }
                return process
            },
            git: git, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        controller.window?.setFrameAutosaveName("")
        controller.window?.setContentSize(NSSize(width: 1400, height: 720))
        addTeardownBlock { @MainActor in
            controller.window?.orderOut(nil)
            NSApp.dockTile.badgeLabel = nil
        }
        return (tasks, controller)
    }

    private func workspace(_ name: String) throws -> WorkspaceID {
        try manager.createWorkspace(name: name, workingDirectory: "/work/\(name)", linkToProject: false)
    }

    private func makeTask(_ name: String, workspaceID: WorkspaceID, state: TaskState = .working) -> TaskModel {
        TaskModel(
            id: TaskID(), name: name, prompt: "", repositoryRoot: "/work", baseBranch: "main",
            baseCommit: "base", branch: "task/\(workspaceID.rawValue)", worktreePath: "/work/\(workspaceID.rawValue)",
            workspaceID: workspaceID, state: state, createdAt: Date())
    }

    private func checkStatus(_ phase: TaskCheckStatus.Phase, isStale: Bool = false) -> TaskCheckStatus {
        let steps: [TaskCheckStep] = switch phase {
        case .failed: [TaskCheckStep(
            checkID: checkID, name: checkName, command: "false", state: .failed(exitCode: 1), duration: nil)]
        case .passed: [TaskCheckStep(checkID: checkID, name: checkName, command: "true", state: .passed, duration: nil)]
        default: []
        }
        return TaskCheckStatus(
            phase: phase, isStale: isStale, modifiedPaths: [], steps: steps, startedAt: nil, finishedAt: nil)
    }

    private func menu(in controller: MainWindowController) -> NSMenu {
        let menu = controller.attentionMenu
        menu.menuNeedsUpdate(menu.menu)
        return menu.menu
    }

    private func clickItem(startingWith title: String, in controller: MainWindowController) throws {
        let item = try XCTUnwrap(menu(in: controller).items.first { $0.attributedTitle?.string.hasPrefix(title) == true }, title)
        XCTAssertTrue(item.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    }

    private func assertActionFocuses(_ title: String, target: FakeTerminalSession, in scene: Scene) throws {
        manager.selectWorkspace(scene.review.workspaceID)
        scene.controller.toggleGitHistory(nil)
        manager.selectWorkspace(scene.start)
        scene.controller.toggleGitHistory(nil)
        XCTAssertTrue(scene.controller.isGitHistoryVisible)
        let window = try XCTUnwrap(scene.controller.window)
        XCTAssertFalse(window.firstResponder === target.focusView)

        try clickItem(startingWith: title, in: scene.controller)

        XCTAssertEqual(manager.selectedWorkspace?.id, scene.review.workspaceID)
        XCTAssertFalse(scene.controller.isGitHistoryVisible)
        XCTAssertFalse(target.view.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(window.firstResponder === target.focusView)
    }

    private func visibleText(in view: NSView?) -> [String] {
        guard let view, !view.isHidden else { return [] }
        if let label = view as? NSTextField { return [label.stringValue] }
        return view.subviews.flatMap { visibleText(in: $0) }
    }

    private func assertBell(_ item: NSToolbarItem, symbol: String, highlighted: Bool) throws {
        let image = try XCTUnwrap(item.image)
        let expected = try XCTUnwrap(MainWindowController.toolbarImage(
            symbol: symbol, description: "", isHighlighted: highlighted))
        XCTAssertEqual(image.isTemplate, expected.isTemplate)
        XCTAssertEqual(image.tiffRepresentation, expected.tiffRepresentation, "鈴鐺應使用 \(symbol)")
    }
}

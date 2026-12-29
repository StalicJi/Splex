import AppKit
import XCTest
@testable import Splex

/// 任務列、Sidebar 的任務狀態、丟棄確認與清理未完成的任務區。使用假 git 與假終端機引擎。
@MainActor
final class TaskBarTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private var controller: MainWindowController?
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        try await super.tearDown()
    }

    /// 建立「App」與任務「Fix Login」兩個 Workspace，選取任務那個。
    private func makeController(
        taskState: TaskState = .working, agentType: TaskAgent = .claude,
        activitySource: AgentActivitySource = AgentUsageHomeFixture.emptyAgentSources.activity,
        worktreeExists: Bool = false, mergeCommitted: Bool = false
    ) throws -> (MainWindowController, NSWindow, TaskModel) {
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/app", "/work/app.worktrees/fix-login"].contains($0) },
            locateConversation: { _ in nil })
        _ = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: taskState, createdAt: Date())
        task.agentType = agentType
        task.mergeCommitted = mergeCommitted
        tasks = TaskManager(
            workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in },
            directoryExists: { _ in worktreeExists })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: workspaces,
            agentSources: AgentSources(
                usage: AgentUsageHomeFixture.empty,
                activity: activitySource),
            tasks: tasks,
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return (controller, try XCTUnwrap(controller.window), task)
    }

    // MARK: - 任務列

    func testTaskBarShowsBranchStateAndPrimaryAction() throws {
        let (_, window, task) = try makeController()
        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertFalse(bar.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(bar.frame.height, 28)
        XCTAssertTrue(texts(in: bar).contains("task/fix-login ← main · claude"), "\(texts(in: bar))")
        XCTAssertTrue(texts(in: bar).contains("進行中"))
        let primary = try button("審閱變更", in: bar)

        primary.performClick(nil)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertTrue(texts(in: bar).contains("審閱中"))
        XCTAssertNoThrow(try button("繼續修改", in: bar))
    }

    /// 名稱標籤的 tooltip 寫出執行的 agent；由 CLI 開啟的任務再多一行開啟者。列上的文字不變。
    func testOriginShowsInNameTooltip() throws {
        let bar = TaskBarView()
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix-login", worktreePath: "/w.worktrees/fix-login",
            workspaceID: WorkspaceID(), state: .working, createdAt: Date())
        let context = TaskBarContext(unpastedComments: 0, agentStatus: .busy)
        bar.update(task, context: context)
        let nameLabel = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == "Fix Login" })
        XCTAssertEqual(nameLabel.toolTip, "由 claude 執行", "手動建立的任務只有 agent 那一行")
        let textsWithoutOrigin = texts(in: bar)

        task.origin = TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "主控")
        bar.update(task, context: context)

        XCTAssertEqual(nameLabel.toolTip, "由 claude 執行\n由「主控」的終端機以 splex 開啟")
        XCTAssertEqual(texts(in: bar), textsWithoutOrigin, "列上的文字不變")
    }

    func testWorktreeTabAgentReplacesReviewHint() {
        let task = makeTask(in: .working)
        for status in [AgentPaneStatus.idle, .none] {
            XCTAssertEqual(
                TaskBarView.nextStep(for: task, status: status, worktreeTabAgents: .working),
                "Tab agent 還在這個 worktree 工作", "\(status)")
            XCTAssertEqual(
                TaskBarView.nextStep(for: task, status: status, worktreeTabAgents: .open),
                "worktree 還有 Tab agent 開著", "\(status)")
            XCTAssertEqual(
                TaskBarView.nextStep(for: task, status: status, worktreeTabAgents: .none),
                TaskBarView.nextStep(for: task, status: status), "\(status)")
        }
        XCTAssertEqual(
            TaskBarView.nextStep(for: task, status: .busy, worktreeTabAgents: .working), "claude 在做，等它做完再審閱")
    }

    func testWorktreeTabAgentsCountAsWorkingOnlyWhenOneIsBusy() {
        XCTAssertEqual(WorktreeTabAgents.summarize([]), .none)
        XCTAssertEqual(WorktreeTabAgents.summarize([.none, .none]), .none, "前景已不是 agent 的窗格不算開著")
        XCTAssertEqual(WorktreeTabAgents.summarize([.idle, .waiting("等你授權"), .unknown, .none]), .open)
        XCTAssertEqual(WorktreeTabAgents.summarize([.idle, .busy]), .working)
    }

    func testTaskBarForMissingAndCleanupFailedTasks() throws {
        let bar = TaskBarView()
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix-login", worktreePath: "/w.worktrees/fix-login",
            workspaceID: WorkspaceID(), state: .missing, createdAt: Date())
        bar.update(task, context: TaskBarContext(unpastedComments: 0, agentStatus: .none))
        XCTAssertTrue(texts(in: bar).contains("worktree 遺失"))
        XCTAssertNil(TaskBarView.nextStep(for: makeTask(in: .missing), status: .idle), "遺失時不加下一步")
        XCTAssertTrue(visibleButtons(in: bar).filter { $0.title != "" }.isEmpty, "遺失時沒有主要按鈕，只能從更多選單丟棄")
        let more = try XCTUnwrap(visibleButtons(in: bar).first { $0.accessibilityLabel() == "更多" })
        XCTAssertEqual(more.menu?.items.map(\.title), ["丟棄任務…", "只移除紀錄…"])

        task.state = .cleanupFailed(step: .removeWorktree, message: "fatal: locked")
        bar.update(task, context: TaskBarContext(unpastedComments: 0, agentStatus: .idle))
        XCTAssertTrue(texts(in: bar).contains("清理未完成"))
        XCTAssertNil(TaskBarView.nextStep(for: task, status: .idle), "清理未完成時不加下一步")
        XCTAssertTrue(texts(in: bar).contains { $0.contains("fatal: locked") })
        var actions: [TaskBarAction] = []
        bar.onAction = { actions.append($0) }
        try button("重試清理", in: bar).performClick(nil)
        XCTAssertEqual(actions, [.retryCleanup])
    }

    private func makeTask(in state: TaskState, agentType: TaskAgent = .claude) -> TaskModel {
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix-login", worktreePath: "/w.worktrees/fix-login",
            workspaceID: WorkspaceID(), state: state, createdAt: Date())
        task.agentType = agentType
        return task
    }

    func testBranchLabelEndsWithAgent() throws {
        let bar = TaskBarView()
        let context = TaskBarContext(unpastedComments: 0, agentStatus: .busy)
        for (agent, expected) in [(TaskAgent.claude, "task/fix-login ← main · claude"), (.codex, "task/fix-login ← main · codex")] {
            bar.update(makeTask(in: .working, agentType: agent), context: context)
            XCTAssertTrue(texts(in: bar).contains(expected), "\(texts(in: bar))")
        }
    }

    func testCodexNextSteps() {
        let cases: [(TaskState, AgentPaneStatus, String?)] = [
            (.working, .busy, "codex 在做或等授權，等它停下來再審閱"),
            (.reviewing, .busy, "codex 在做或等授權，等它停下來再貼意見"),
            (.working, .unknown, "讀不到 codex 的狀態"),
            (.working, .none, "沒有執行中的 codex，可以審閱"),
            (.working, .idle, "下一步：審閱（⌥⌘R）"),
        ]
        for (state, status, expected) in cases {
            XCTAssertEqual(TaskBarView.nextStep(for: makeTask(in: state, agentType: .codex), status: status), expected,
                           "\(state) / \(status)")
        }
    }

    func testIdleAgentTitle() {
        XCTAssertTrue(TaskState.working.title(unpastedComments: 0, idleAgent: .codex).contains("codex 閒置"))
        XCTAssertFalse(TaskState.working.title(unpastedComments: 0).contains("閒置"))
    }

    /// 640pt 的審閱中 codex 任務：branch 標籤用中間截斷，結尾的 `· codex` 保得住。
    func testCodexBranchLabelKeepsAgentAt640() throws {
        let (_, window, task) = try makeController(taskState: .reviewing, agentType: .codex)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 640, height: 480))
        window.contentView?.layoutSubtreeIfNeeded()

        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        let branch = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == "\(task.branch) ← main · codex" },
                                   "\(texts(in: bar))")
        XCTAssertTrue(branch.stringValue.hasSuffix("· codex"))
        XCTAssertEqual(branch.lineBreakMode, .byTruncatingMiddle)
        XCTAssertGreaterThan(branch.frame.width, 0)
        XCTAssertGreaterThan(branch.fittingSize.width, branch.frame.width, "branch 標籤真的被截斷")
    }

    func testTaskBarShowsNextStep() throws {
        let cases: [(TaskState, AgentPaneStatus, String)] = [
            (.working, .idle, "下一步：審閱（⌥⌘R）"),
            (.working, .busy, "claude 在做，等它做完再審閱"),
            (.working, .waiting("等你回覆"), "claude 在等你回覆"),
            (.working, .waiting("等你授權"), "claude 在等你授權"),
            (.working, .unknown, "claude 啟動中…"),
            (.working, .none, "沒有執行中的 claude，可以審閱"),
            (.reviewing, .idle, "下一步：貼意見（⌘↩）或合併（⇧⌘M）"),
            (.reviewing, .busy, "claude 在做，等它做完再貼意見"),
            (.reviewing, .waiting("等你授權"), "claude 在等你授權 · ⌥⌘R 回到終端機（意見保留）"),
        ]
        for (state, status, expected) in cases {
            XCTAssertEqual(TaskBarView.nextStep(for: makeTask(in: state), status: status), expected, "\(state) / \(status)")
        }

        let fixture = try ClaudeHomeFixture()
        defer { fixture.remove() }
        let (controller, window, task) = try makeController(activitySource: AgentActivitySource(home: fixture.home))
        workspaces.newTab(in: task.workspaceID)
        let tab = try XCTUnwrap(workspaces.workspace(task.workspaceID)?.selectedTab)
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let session = try XCTUnwrap(workspaces.liveSession(sessionID) as? FakeTerminalSession)
        session.codingAgent = .claude
        session.foregroundProcessID = 4243
        session.title = "claude"
        workspaces.selectTab(workspaces.workspace(task.workspaceID)?.tabs.first?.id ?? tab.id, in: task.workspaceID)
        try fixture.register(pid: 4243, sessionId: "s1", status: "idle", waitingFor: nil)
        try fixture.appendTranscript(sessionId: "s1", [])
        let done = expectation(description: "讀完 claude 狀態")
        controller.refreshAgents { done.fulfill() }
        wait(for: [done], timeout: 5)
        window.contentView?.layoutSubtreeIfNeeded()

        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        XCTAssertTrue(texts(in: bar).contains("下一步：審閱（⌥⌘R）"), "claude 在其他 Tab：\(texts(in: bar))")
        XCTAssertEqual(bar.accessibilityLabel(), "任務 Fix Login，進行中，下一步：審閱（⌥⌘R）", "VoiceOver 也念出下一步")
    }

    /// 每秒更新一次任務列；狀態沒變時不重建 ⋯ 選單，避免換掉使用者正打開的選單。
    func testMoreMenuIsKeptWhileStateIsUnchanged() throws {
        let bar = TaskBarView()
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix-login", worktreePath: "/w.worktrees/fix-login",
            workspaceID: WorkspaceID(), state: .working, createdAt: Date())
        bar.update(task, context: TaskBarContext(unpastedComments: 0, agentStatus: .busy))
        let more = try XCTUnwrap(descendants(of: NSButton.self, in: bar).first { $0.accessibilityLabel() == "更多" })
        let menu = try XCTUnwrap(more.menu)

        bar.update(task, context: TaskBarContext(unpastedComments: 2, agentStatus: .idle))
        XCTAssertTrue(more.menu === menu, "狀態沒變，沿用同一個選單")

        task.state = .missing
        bar.update(task, context: TaskBarContext(unpastedComments: 0, agentStatus: .idle))
        XCTAssertEqual(more.menu?.items.map(\.title), ["丟棄任務…", "只移除紀錄…"], "狀態改變時重建")
    }

    func testPrimaryButtonTooltipShowsShortcut() throws {
        let bar = TaskBarView()
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix-login", worktreePath: "/w.worktrees/fix-login",
            workspaceID: WorkspaceID(), state: .working, createdAt: Date())
        let context = TaskBarContext(unpastedComments: 0, agentStatus: .none)
        bar.update(task, context: context)
        XCTAssertEqual(try button("審閱變更", in: bar).toolTip, "審閱變更（⌥⌘R）")
        task.state = .reviewing
        bar.update(task, context: context)
        XCTAssertEqual(try button("繼續修改", in: bar).toolTip, "回到終端機，意見會保留（Esc／⌥⌘R）")
    }

    func testRefreshAgentsCompletesOnceWithoutAgentTerminals() throws {
        let (controller, _, _) = try makeController()
        let done = expectation(description: "沒有 AI 終端機時也呼叫 completion")
        done.assertForOverFulfill = true

        controller.refreshAgents { done.fulfill() }

        wait(for: [done], timeout: 5)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    func testNonTaskWorkspaceHasNoTaskBar() throws {
        let (_, window, _) = try makeController()
        workspaces.selectWorkspace(atIndex: 0)

        let bar = descendants(of: TaskBarView.self, in: window.contentView).first
        XCTAssertTrue(bar?.isHiddenOrHasHiddenAncestor ?? true)
    }

    func testFocusModeHidesTaskBar() throws {
        let (controller, window, _) = try makeController()
        controller.toggleFocusMode(nil)

        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        XCTAssertTrue(bar.isHiddenOrHasHiddenAncestor)
    }

    /// Focus Mode 只收終端機的外框；審閱畫面照樣顯示，所以審閱中要留著任務列，才有生命週期按鈕。
    func testFocusModeKeepsTaskBarWhileReviewing() throws {
        let (controller, window, task) = try makeController(taskState: .reviewing)
        controller.toggleFocusMode(nil)

        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        XCTAssertFalse(bar.isHiddenOrHasHiddenAncestor, "審閱中保留任務列")
        XCTAssertNoThrow(try button("繼續修改", in: bar))
        XCTAssertNoThrow(try button("合併…", in: bar))

        tasks.resumeWork(task.id)
        XCTAssertTrue(bar.isHiddenOrHasHiddenAncestor, "離開審閱後照舊隱藏")
    }

    /// 最小視窗、Sidebar 展開、下一步是最長的一句：先截斷下一步，狀態字與兩顆按鈕完整顯示。
    func testReviewTaskBarFitsAt640() throws {
        let fixture = try ClaudeHomeFixture()
        defer { fixture.remove() }
        let (controller, window, task) = try makeController(
            taskState: .reviewing, activitySource: AgentActivitySource(home: fixture.home))
        let tab = try XCTUnwrap(workspaces.workspace(task.workspaceID)?.selectedTab)
        let session = try XCTUnwrap(workspaces.liveSession(try XCTUnwrap(tab.paneSessions[tab.activePaneID]))
            as? FakeTerminalSession)
        session.codingAgent = .claude
        session.foregroundProcessID = 4244
        session.title = "claude"
        try fixture.register(pid: 4244, sessionId: "s1", status: "waiting", waitingFor: "permission prompt")
        try fixture.appendTranscript(sessionId: "s1", [])
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 640, height: 480))
        let done = expectation(description: "讀完 claude 狀態")
        controller.refreshAgents { done.fulfill() }
        wait(for: [done], timeout: 5)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(window.contentView?.frame.width ?? 0, 640, accuracy: 1)
        let sidebar = try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
        XCTAssertFalse(sidebar.isHiddenOrHasHiddenAncestor, "Sidebar 展開")
        let longest = "claude 在等你授權 · ⌥⌘R 回到終端機（意見保留）"
        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        let nextStep = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == longest }, "\(texts(in: bar))")
        XCTAssertGreaterThan(nextStep.fittingSize.width, nextStep.frame.width, "下一步最先被截斷")
        let branch = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == "task/fix-login ← main · claude" })
        XCTAssertGreaterThan(branch.fittingSize.width, branch.frame.width, "下一步壓完才截斷 branch")
        let name = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == "Fix Login" })
        XCTAssertLessThanOrEqual(name.fittingSize.width, name.frame.width + 0.5, "名稱最後才截斷")
        let state = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == "審閱中" })
        XCTAssertLessThanOrEqual(state.fittingSize.width, state.frame.width + 0.5, "狀態字不壓縮")

        var frames: [CGRect] = []
        for title in ["繼續修改", "合併…"] {
            let lifecycleButton = try button(title, in: bar)
            let frame = bar.convert(lifecycleButton.frame, from: lifecycleButton.superview)
            XCTAssertTrue(bar.bounds.contains(frame), "「\(title)」完整在任務列內：\(frame) / \(bar.bounds)")
            XCTAssertGreaterThanOrEqual(frame.width + 0.5, lifecycleButton.fittingSize.width, "「\(title)」不壓縮")
            frames.append(frame)
        }
        XCTAssertFalse(frames[0].intersects(frames[1]), "兩顆按鈕不重疊：\(frames)")
    }


    // MARK: - 檢查狀態

    private func failedSummary() -> TaskCheckSummary? {
        let step = TaskCheckStep(
            checkID: CheckID(), name: "測試", command: "make test", state: .failed(exitCode: 1), duration: 3)
        let status = TaskCheckStatus(
            phase: .failed(step: 0), isStale: false, modifiedPaths: [], steps: [step],
            startedAt: Date(timeIntervalSince1970: 1_792_000_000), finishedAt: Date(timeIntervalSince1970: 1_792_000_003),
            queuedBehind: nil)
        return TaskCheckSummary.make(status, taskNamed: { _ in nil }, autoRun: true, now: Date())
    }

    private func reviewingTask(name: String = "Fix Login") -> TaskModel {
        TaskModel(
            id: TaskID(), name: name, prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix-login", worktreePath: "/w.worktrees/fix-login",
            workspaceID: WorkspaceID(), state: .reviewing, createdAt: Date())
    }

    func testCheckSummaryFollowsState() throws {
        let bar = TaskBarView()
        bar.update(reviewingTask(), context: TaskBarContext(unpastedComments: 0, agentStatus: .idle, checkSummary: failedSummary()))

        let labels = visibleLabels(in: bar).map(\.stringValue)
        XCTAssertTrue(labels.contains("審閱中"), "\(labels)")
        XCTAssertTrue(labels.contains("測試失敗"), "\(labels)")
        let stateIndex = try XCTUnwrap(labels.firstIndex(of: "審閱中"))
        XCTAssertEqual(labels[stateIndex + 1], "·", "狀態字後面接分隔點，再接檢查短句")
        XCTAssertEqual(labels[stateIndex + 2], "測試失敗")
        let icon = try XCTUnwrap(descendants(of: NSImageView.self, in: bar).first { !$0.isHiddenOrHasHiddenAncestor && $0.toolTip != nil })
        XCTAssertEqual(icon.toolTip, failedSummary()?.tooltip, "tooltip 用 summary.tooltip")
        XCTAssertEqual(icon.image?.accessibilityDescription, "測試失敗")
        let checkLabel = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == "測試失敗" })
        XCTAssertEqual(checkLabel.toolTip, failedSummary()?.tooltip)
        XCTAssertTrue(bar.accessibilityLabel()?.contains("審閱中，測試失敗") == true, "\(String(describing: bar.accessibilityLabel()))")
    }

    func testNoChecksShowsNothing() {
        let bar = TaskBarView()
        bar.update(reviewingTask(), context: TaskBarContext(unpastedComments: 0, agentStatus: .idle, checkSummary: failedSummary()))
        bar.update(reviewingTask(), context: TaskBarContext(unpastedComments: 0, agentStatus: .idle, checkSummary: nil))

        let labels = visibleLabels(in: bar).map(\.stringValue)
        XCTAssertFalse(labels.contains("測試失敗"), "\(labels)")
        XCTAssertFalse(labels.contains("·"), "\(labels)")
        XCTAssertFalse(bar.accessibilityLabel()?.contains("測試失敗") == true)
    }

    /// 640pt 寬時，檢查短句比任務名稱先被截斷；狀態字與按鈕不壓縮。
    func testCheckSegmentCompressesBeforeName() throws {
        let bar = TaskBarView(frame: NSRect(x: 0, y: 0, width: 640, height: TaskBarView.height))
        let longName = "修正登入流程與工作階段逾時的問題並補上測試與文件"
        bar.update(
            reviewingTask(name: longName),
            context: TaskBarContext(unpastedComments: 0, agentStatus: .waiting("等你授權"), checkSummary: failedSummary()))
        bar.layoutSubtreeIfNeeded()

        let check = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == "測試失敗" })
        let name = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == longName })
        let state = try XCTUnwrap(visibleLabels(in: bar).first { $0.stringValue == "審閱中" })
        XCTAssertGreaterThan(check.fittingSize.width, check.frame.width + 0.5, "檢查短句先被截斷：\(check.frame) \(check.fittingSize)")
        XCTAssertLessThanOrEqual(state.fittingSize.width, state.frame.width + 0.5, "狀態字不壓縮")
        XCTAssertLessThanOrEqual(name.fittingSize.width, name.frame.width + 0.5, "名稱還沒被截斷")
    }

    // MARK: - Sidebar

    func testSidebarSecondLineShowsTaskState() throws {
        let (_, window, task) = try makeController()
        let table = try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
        XCTAssertTrue(rowTexts(table, row: 1).contains("任務 · 進行中"), "\(rowTexts(table, row: 1))")
        XCTAssertFalse(rowTexts(table, row: 0).contains { $0.hasPrefix("任務") }, "一般 Workspace 不顯示")

        workspaces.selectWorkspace(atIndex: 0)
        let session = try XCTUnwrap(engine.createdSessions.last)
        _ = session.simulateAttention(.notification(title: "Claude Code", body: "等待你的回覆"))
        XCTAssertTrue(rowTexts(table, row: 1).contains { $0.contains("等待你的回覆") }, "第 1 層：通知優先於任務狀態")
        XCTAssertEqual(workspaces.workspace(task.workspaceID)?.name, "Fix Login")

        let sessionID = try XCTUnwrap(workspaces.workspace(task.workspaceID)?.selectedTab?.paneSessions.values.first)
        XCTAssertTrue(workspaces.revealSession(sessionID))
        workspaces.selectWorkspace(atIndex: 0)
        XCTAssertTrue(rowTexts(table, row: 1).contains("任務 · 進行中"), "看過通知後回到任務狀態")

        workspaces.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: sessionID)
        XCTAssertTrue(rowTexts(table, row: 1).contains("在等你：等你授權"),
                      "第 2 層：claude 仍在等你優先於任務狀態：\(rowTexts(table, row: 1))")

        workspaces.setAgentWaiting(nil, for: sessionID)
        XCTAssertTrue(rowTexts(table, row: 1).contains("任務 · 進行中"), "\(rowTexts(table, row: 1))")
    }

    // MARK: - 丟棄

    func testDeletingTaskWorkspaceGoesThroughDiscard() throws {
        let (controller, window, _) = try makeController()

        controller.deleteWorkspace(nil)

        waitUntil("顯示丟棄任務的確認") { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertTrue(texts(in: sheet.contentView).contains { $0.contains("要丟棄任務「Fix Login」嗎？") },
                      "\(texts(in: sheet.contentView))")
    }

    func testDiscardConfirmationListsWhatWillBeDeleted() throws {
        let (controller, window, task) = try makeController()
        git.commitCountValue = 3
        git.uncommittedCountValue = 2

        controller.discardTask(task.id)
        waitUntil("顯示確認") { window.attachedSheet != nil }
        var sheet = try XCTUnwrap(window.attachedSheet)
        let detail = texts(in: sheet.contentView).joined(separator: "\n")
        XCTAssertTrue(detail.contains("3 個 commit") && detail.contains("2 個尚未 commit 的檔案")
                      && detail.contains("/work/app.worktrees/fix-login"), detail)

        try button("取消", in: sheet.contentView).performClick(nil)
        waitUntil("取消後關閉") { window.attachedSheet == nil }
        XCTAssertEqual(tasks.tasks.count, 1, "取消時不丟棄")

        controller.discardTask(task.id)
        waitUntil("再次顯示確認") { window.attachedSheet != nil }
        sheet = try XCTUnwrap(window.attachedSheet)
        try button("丟棄", in: sheet.contentView).performClick(nil)
        waitUntil("丟棄完成") { self.tasks.tasks.isEmpty }
        XCTAssertTrue(git.callNames().contains("removeWorktree") && git.callNames().contains("deleteBranch"))
        XCTAssertNil(workspaces.workspace(task.workspaceID))
    }

    func testDiscardAcknowledgesAllPathsAndReopensWhenEleventhChanges() throws {
        let (controller, window, task) = try makeController(worktreeExists: true)
        let original = ["01\ncontinued"] + (2...11).map { String(format: "%02d", $0) }
        git.hiddenChangesValue = original
        controller.discardTask(task.id)
        waitUntil("顯示第一張確認") { window.attachedSheet != nil }
        let first = try XCTUnwrap(window.attachedSheet)
        let detail = texts(in: first.contentView).joined(separator: "\n")
        XCTAssertTrue(detail.contains("修改（11 個檔案）：01\\ncontinued、02"), detail)
        XCTAssertTrue(detail.contains("、10 等 11 個檔案"), detail)
        XCTAssertFalse(detail.contains("、11"), detail)

        git.hiddenChangesValue = Array(original.dropLast()) + ["replacement"]
        try button("丟棄", in: first.contentView).performClick(nil)
        waitUntil("顯示更新後的確認") { window.attachedSheet.map { $0 !== first } == true }
        let second = try XCTUnwrap(window.attachedSheet)
        XCTAssertFalse(tasks.isBusy(task.id))
        XCTAssertNotNil(workspaces.workspace(task.workspaceID))
        XCTAssertFalse(git.callNames().contains("removeWorktree"))
        try button("丟棄", in: second.contentView).performClick(nil)
        waitUntil("確認過完整的新清單後完成") { self.tasks.task(task.id) == nil }
        XCTAssertEqual(git.callNames().filter { $0 == "removeWorktree" }.count, 1)
    }

    func testDiscardAfterAcknowledgingInspectionFailure() throws {
        for repeats in [true, false] {
            let (controller, window, task) = try makeController(worktreeExists: true)
            let failure = GitError.commandFailed(stderr: "fatal: filter failed")
            git.fail("hiddenWorktreeChanges", with: failure)
            if repeats {
                git.fail("hiddenWorktreeChanges", with: failure)
                git.fail("hiddenWorktreeChanges", with: failure)
            }
            controller.discardTask(task.id)
            waitUntil("顯示查詢失敗的確認") { window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let detail = texts(in: sheet.contentView).joined(separator: "\n")
            XCTAssertTrue(detail.contains("注意：無法檢查有沒有被 Git 標記隱藏的修改，可能會一起刪除。原因：fatal: filter failed\n無法復原。"), detail)
            try button("丟棄", in: sheet.contentView).performClick(nil)
            waitUntil("確認過查詢失敗後完成") { self.tasks.task(task.id) == nil }
            window.orderOut(nil)
        }
    }

    func testRetryOfMergedTaskExplainsWhatWasAlreadyMerged() throws {
        let (controller, window, task) = try makeController(
            taskState: .cleanupFailed(step: .deleteWorkspace, message: "preserved"), worktreeExists: true,
            mergeCommitted: true)
        git.hiddenChangesValue = ["hidden after merge"]
        git.hasLeftovers = false
        XCTAssertNil(window.attachedSheet)

        controller.retrySelectedTaskCleanup(nil)
        waitUntil("已合併任務的丟棄確認") { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let detail = try XCTUnwrap(texts(in: sheet.contentView).first { $0.contains("會刪除：") })
        XCTAssertTrue(detail.hasPrefix("這個任務已經合併到 main，丟棄只會清掉剩下的內容。\n"), detail)
        XCTAssertTrue(detail.contains("修改（1 個檔案）：hidden after merge"), detail)
        XCTAssertNotNil(workspaces.workspace(task.workspaceID))

        try button("丟棄", in: sheet.contentView).performClick(nil)
        waitUntil("丟棄確認後完成清理") { self.tasks.task(task.id) == nil }
    }

    func testMissingOrUnmodifiedWorktreeKeepsOriginalDiscardText() throws {
        for exists in [true, false] {
            let (controller, window, task) = try makeController(worktreeExists: exists)
            git.hiddenChangesValue = exists ? [] : ["must not be inspected"]
            let before = git.hiddenChangesCallCount
            controller.discardTask(task.id)
            waitUntil("顯示原本的丟棄確認") { window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let detail = try XCTUnwrap(texts(in: sheet.contentView).first { $0.contains("會刪除：") })
            XCTAssertEqual(detail, """
                會刪除：
                ・branch task/fix-login（相對建任務時多了 0 個 commit）
                ・worktree 資料夾 /work/app.worktrees/fix-login（含 0 個尚未 commit 的檔案）
                ・這個任務的 Workspace 與其中的終端機
                無法復原。
                """)
            XCTAssertEqual(git.hiddenChangesCallCount - before, exists ? 1 : 0)
            try button("取消", in: sheet.contentView).performClick(nil)
            waitUntil("取消丟棄確認") { window.attachedSheet == nil }
            XCTAssertNotNil(tasks.task(task.id))
            window.orderOut(nil)
        }
    }

    func testRetryDoesNotQueueConfirmationBehindAnotherSheet() throws {
        let (controller, window, task) = try makeController(
            taskState: .cleanupFailed(step: .removeWorktree, message: "locked"), worktreeExists: true)
        git.hiddenChangesValue = ["protected"]
        let other = NSAlert()
        other.messageText = "其他確認"
        other.beginSheetModal(for: window)
        controller.retrySelectedTaskCleanup(nil)
        waitUntil("重試已擋下並釋放忙碌") {
            self.git.hiddenChangesCallCount > 0 && !self.tasks.isBusy(task.id)
        }
        XCTAssertTrue(window.attachedSheet === other.window)
        XCTAssertNotNil(tasks.task(task.id))
        XCTAssertFalse(git.callNames().contains("removeWorktree"))
        window.endSheet(other.window)
        waitUntil("其他 sheet 關閉，沒有排隊的確認") { window.attachedSheet == nil }

        controller.retrySelectedTaskCleanup(nil)
        waitUntil("再次重試會顯示確認") { window.attachedSheet != nil }
        let confirmation = try XCTUnwrap(window.attachedSheet)
        XCTAssertTrue(texts(in: confirmation.contentView).joined(separator: "\n").contains("protected"))
        try button("取消", in: confirmation.contentView).performClick(nil)
        waitUntil("取消確認") { window.attachedSheet == nil }
        XCTAssertNotNil(tasks.task(task.id))
    }

    /// Workspace 已經刪掉、清理卻沒做完的任務，在 Sidebar 底部的任務區重試。
    func testCleanupFailedTaskWithoutWorkspaceAppearsInSidebarTaskArea() throws {
        let (_, window, _) = try makeController()
        XCTAssertNil(visibleButtons(in: window.contentView).first { $0.title == "重試清理" }, "沒有這類任務時不顯示任務區")

        let orphan = TaskModel(
            id: TaskID(), name: "舊任務", prompt: "p", repositoryRoot: "/work/app", baseBranch: "main", baseCommit: "a",
            branch: "task/old", worktreePath: "/work/app.worktrees/old", workspaceID: WorkspaceID(),
            state: .cleanupFailed(step: .removeWorktree, message: "fatal: locked"), createdAt: Date())
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [orphan]), save: { _ in })
        let issueList = makeIssueListDoubles()
        controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        let orphanWindow = try XCTUnwrap(controller?.window)
        window.orderOut(nil)

        XCTAssertTrue(texts(in: orphanWindow.contentView).contains { $0.contains("舊任務") })
        let retry = try XCTUnwrap(visibleButtons(in: orphanWindow.contentView).first { $0.title == "重試清理" })
        retry.performClick(nil)
        waitUntil("重試成功後移除") { self.tasks.tasks.isEmpty }
        XCTAssertEqual(git.callNames().suffix(2), ["removeWorktree", "deleteBranch"])
        XCTAssertNil(visibleButtons(in: orphanWindow.contentView).first { $0.title == "重試清理" })
    }

    /// Workspace 不見而被標成遺失的任務，也要出現在底部任務區，能從那裡丟棄。
    func testMissingTaskWithoutWorkspaceCanBeDiscardedFromSidebar() throws {
        let (_, firstWindow, _) = try makeController()
        firstWindow.orderOut(nil)
        let lost = TaskModel(
            id: TaskID(), name: "遺失任務", prompt: "p", repositoryRoot: "/work/app", baseBranch: "main", baseCommit: "a",
            branch: "task/lost", worktreePath: "/work/app.worktrees/lost", workspaceID: WorkspaceID(), state: .missing,
            createdAt: Date())
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [lost]), save: { _ in })
        let issueList = makeIssueListDoubles()
        controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        let window = try XCTUnwrap(controller?.window)

        XCTAssertTrue(texts(in: window.contentView).contains { $0.contains("遺失任務") })
        try button("丟棄任務…", in: window.contentView).performClick(nil)
        waitUntil("顯示丟棄確認") { window.attachedSheet != nil }
        try button("丟棄", in: window.attachedSheet?.contentView).performClick(nil)
        waitUntil("丟棄後移除") { self.tasks.tasks.isEmpty }
    }

    /// 清理一直失敗時的出口：「只移除紀錄…」先確認並列出要手動清掉的 branch 與資料夾。
    func testForgetFromTaskBarListsManualCleanupThenRemovesRecord() throws {
        let (_, window, task) = try makeController(taskState: .cleanupFailed(step: .removeWorktree, message: "fatal: x"))
        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        let more = try XCTUnwrap(visibleButtons(in: bar).first { $0.accessibilityLabel() == "更多" })
        let forget = try XCTUnwrap(more.menu?.items.first { $0.title == "只移除紀錄…" })
        more.menu?.performActionForItem(at: try XCTUnwrap(more.menu?.index(of: forget)))

        waitUntil("顯示確認") { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        let detail = texts(in: sheet.contentView).joined(separator: "\n")
        XCTAssertTrue(detail.contains("task/fix-login") && detail.contains("/work/app.worktrees/fix-login"), detail)
        try button("移除紀錄", in: sheet.contentView).performClick(nil)
        waitUntil("紀錄移除") { self.tasks.task(task.id) == nil }
    }

    // MARK: - 輔助

    private func rowTexts(_ table: NSTableView, row: Int) -> [String] {
        descendants(of: NSTextField.self, in: table.view(atColumn: 0, row: row, makeIfNecessary: true))
            .filter { !$0.isHidden }.map(\.stringValue)
    }

    private func texts(in root: NSView?) -> [String] {
        visibleLabels(in: root).map(\.stringValue)
    }

    private func visibleLabels(in root: NSView?) -> [NSTextField] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    private func visibleButtons(in root: NSView?) -> [NSButton] {
        descendants(of: NSButton.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    private func button(_ title: String, in root: NSView?) throws -> NSButton {
        try XCTUnwrap(visibleButtons(in: root).first { $0.title == title }, "找不到按鈕「\(title)」")
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

import XCTest
@testable import Splex

/// `splex task wait` 判斷「任務的 agent 停下來了沒」的規則（spec 4.3）。
@MainActor
final class AgentStopStateTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_792_000_000)
    private var clock = Date(timeIntervalSince1970: 1_792_000_000)
    private var paneStatus = AgentPaneStatus.busy
    private var workspace: SessionStatus? = .running
    private var tabPane = AgentPaneStatus.busy
    private var tabSession: SessionStatus? = .running

    private func makeTask(state: TaskState = .working, agentType: TaskAgent = .claude) -> TaskModel {
        TaskModel(
            id: TaskID(), name: "Fix", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix", worktreePath: "/w.worktrees/fix",
            workspaceID: WorkspaceID(), state: state, createdAt: start, agentType: agentType)
    }

    private func makeState() -> AgentStopState {
        AgentStopState(agentPaneStatus: { _ in self.paneStatus }, workspaceStatus: { _ in self.workspace }, now: { self.clock })
    }

    private func makeTabState() -> AgentStopState {
        AgentStopState(
            agentPaneStatus: { _ in self.paneStatus }, workspaceStatus: { _ in self.workspace },
            tabPaneStatus: { _ in self.tabPane }, tabSessionStatus: { _ in self.tabSession }, now: { self.clock })
    }

    private func makeTabAgent(id: TabAgentID = TabAgentID(), agentType: TaskAgent = .claude) -> TabAgentModel {
        TabAgentModel(
            id: id, paneID: PaneID(), name: "write-tests", agentType: agentType, workingDirectory: "/w",
            origin: TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "A"), createdAt: start)
    }

    private func advance(_ seconds: TimeInterval) { clock = clock.addingTimeInterval(seconds) }

    func testBusyIsRunning() {
        let result = makeState().evaluate(makeTask())
        XCTAssertEqual(result, .init(agent: "running", reason: nil, hasStopped: false))
    }

    func testEarlyIdleDoesNotStopUntilSeenRunningOr30Seconds() {
        let state = makeState()
        let task = makeTask()
        paneStatus = .idle
        advance(5)
        XCTAssertEqual(state.evaluate(task), .init(agent: "idle", reason: nil, hasStopped: false))
        advance(10)
        XCTAssertFalse(state.evaluate(task).hasStopped, "建立 15 秒還在寬限內")
        advance(15)
        XCTAssertTrue(state.evaluate(task).hasStopped, "建立超過 30 秒")

        let other = makeState()
        let task2 = makeTask()
        paneStatus = .busy
        _ = other.evaluate(task2)
        paneStatus = .idle
        advance(-20)
        XCTAssertTrue(other.evaluate(task2).hasStopped, "看過 running 後 idle 立刻算停下來")
    }

    /// 實機驗收：登入 shell 初始化花了 10～24 秒，claude 出現後初始化期間寫出 idle，不能當成已經做完。
    func testEarlyIdleGraceCountsFromLastSeenStarting() {
        let state = makeState()
        let task = makeTask()
        paneStatus = .none
        workspace = .running
        _ = state.evaluate(task)
        advance(40)
        XCTAssertEqual(state.evaluate(task).agent, "starting")
        paneStatus = .idle
        advance(1)
        XCTAssertFalse(state.evaluate(task).hasStopped, "從最後一次看到啟動中起算，還沒滿 30 秒")
        advance(28)
        XCTAssertFalse(state.evaluate(task).hasStopped)
        advance(1)
        XCTAssertTrue(state.evaluate(task).hasStopped)
    }

    func testTabEarlyIdleGraceCountsFromLastSeenStarting() {
        let state = makeTabState()
        let tab = makeTabAgent()
        tabPane = .none
        tabSession = .running
        _ = state.evaluate(tab)
        advance(25)
        _ = state.evaluate(tab)
        tabPane = .idle
        advance(10)
        XCTAssertFalse(state.evaluate(tab).hasStopped, "建立已 35 秒，但 agent 出現才 10 秒")
        advance(20)
        XCTAssertTrue(state.evaluate(tab).hasStopped)
    }

    func testIdleLongAfterLastSeenStartingStopsImmediately() {
        let state = makeTabState()
        let tab = makeTabAgent()
        tabPane = .none
        tabSession = .running
        _ = state.evaluate(tab)
        advance(300)
        tabPane = .idle
        XCTAssertTrue(state.evaluate(tab).hasStopped, "開完很久才來查，早已做完")
    }

    func testRestoredIdleAgentStopsImmediately() {
        paneStatus = .idle
        advance(3600)
        XCTAssertTrue(makeState().evaluate(makeTask()).hasStopped, "App 重開後沒看過啟動中，依建立時間算")
    }

    func testWaitingStopsWithReason() {
        paneStatus = .waiting("等你授權")
        XCTAssertEqual(makeState().evaluate(makeTask()), .init(agent: "waiting", reason: "等你授權", hasStopped: true))
    }

    func testWaitingCountsAsSeenForEarlyIdle() {
        let state = makeState()
        let task = makeTask()
        paneStatus = .waiting("等你授權")
        _ = state.evaluate(task)
        paneStatus = .idle
        XCTAssertTrue(state.evaluate(task).hasStopped)
    }

    func testUnknownStopsAfter30Seconds() {
        let state = makeState()
        let task = makeTask()
        paneStatus = .unknown
        let reason = "讀不到 claude 的狀態，可能在等你確認（例如信任資料夾），請到 Splex 查看"
        XCTAssertEqual(state.evaluate(task), .init(agent: "unknown", reason: reason, hasStopped: false))
        advance(29)
        XCTAssertFalse(state.evaluate(task).hasStopped)
        advance(1)
        XCTAssertEqual(state.evaluate(task), .init(agent: "unknown", reason: reason, hasStopped: true))
    }

    func testUnknownClockResetsWhenStateChanges() {
        let state = makeState()
        let task = makeTask()
        paneStatus = .unknown
        _ = state.evaluate(task)
        advance(25)
        paneStatus = .busy
        _ = state.evaluate(task)
        paneStatus = .unknown
        advance(10)
        XCTAssertFalse(state.evaluate(task).hasStopped)
    }

    func testStartingStopsAfter60Seconds() {
        let state = makeState()
        let task = makeTask()
        paneStatus = .none
        workspace = .running
        XCTAssertEqual(state.evaluate(task), .init(agent: "starting", reason: "claude 尚未啟動", hasStopped: false))
        advance(60)
        XCTAssertEqual(state.evaluate(task), .init(agent: "starting", reason: "claude 尚未啟動", hasStopped: true))
    }

    func testStartingGraceCountsFromFirstSightNotFromCreation() {
        let state = makeState()
        let task = makeTask()
        advance(3600)
        paneStatus = .none
        workspace = .running
        XCTAssertFalse(state.evaluate(task).hasStopped, "App 重啟後還原的任務，從第一次看到 starting 起算")
        advance(59)
        XCTAssertFalse(state.evaluate(task).hasStopped)
        advance(1)
        XCTAssertTrue(state.evaluate(task).hasStopped)
    }

    func testStartingClockResetsWhenStateChanges() {
        let state = makeState()
        let task = makeTask()
        paneStatus = .none
        workspace = .running
        _ = state.evaluate(task)
        advance(50)
        paneStatus = .busy
        _ = state.evaluate(task)
        paneStatus = .none
        advance(20)
        XCTAssertFalse(state.evaluate(task).hasStopped, "看到其他狀態就重新計時")
    }

    func testExitedWhenBackAtShell() {
        paneStatus = .none
        workspace = .idle
        XCTAssertEqual(
            makeState().evaluate(makeTask()),
            .init(agent: "exited", reason: "沒有執行中的 claude，終端機回到 shell（可能沒有安裝、啟動失敗或已結束）", hasStopped: true))
    }

    func testCodexReasonsNameCodex() {
        let task = makeTask(agentType: .codex)
        paneStatus = .unknown
        XCTAssertEqual(
            makeState().evaluate(task).reason,
            "讀不到 codex 的狀態（剛啟動、在等你確認，或同一個目錄有好幾個 codex 程序），請到 Splex 查看")
        paneStatus = .none
        workspace = .running
        XCTAssertEqual(makeState().evaluate(task).reason, "codex 尚未啟動")
        workspace = .idle
        XCTAssertEqual(
            makeState().evaluate(task).reason,
            "沒有執行中的 codex，終端機回到 shell（可能沒有安裝、啟動失敗或已結束）")
    }

    func testCodexDatabaseFailureExplainsUnknownForTaskAndTab() {
        let task = makeTask(agentType: .codex)
        let tab = makeTabAgent(agentType: .codex)
        let state = makeTabState()
        let reason = "讀不到 codex 的狀態：Codex 狀態資料庫（~/.codex/state_5.sqlite）無法讀取（SQLite 錯誤 14），請到 Splex 查看"

        paneStatus = .unknown
        tabPane = .unknown
        XCTAssertFalse(state.evaluate(task).hasStopped)
        XCTAssertFalse(state.evaluate(tab).hasStopped)

        advance(30)
        paneStatus = .unknown(detail: .sqlite(databaseName: "state_5.sqlite", code: 14))
        tabPane = paneStatus
        let expected = AgentStopState.Evaluation(agent: "unknown", reason: reason, hasStopped: true)
        XCTAssertEqual(state.evaluate(task), expected)
        XCTAssertEqual(state.evaluate(tab), expected)
    }

    func testReviewingTaskHasStopped() {
        let result = makeState().evaluate(makeTask(state: .reviewing))
        XCTAssertEqual(result, .init(agent: "running", reason: nil, hasStopped: true))
    }

    func testBellAndSubagentFailureDoNotStop() throws {
        let engine = FakeTerminalEngine()
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/a" }, locateConversation: { _ in nil })
        let workspaceID = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.first)
        let sessionID = try XCTUnwrap(manager.document.workspaces.first?.sessions.keys.first)
        manager.newTab(in: workspaceID)  // 使用者看著別的 Tab，響鈴與失敗提示才會記下
        XCTAssertTrue(session.simulateAttention(.bell))
        XCTAssertTrue(manager.raiseAgentAlert(.failed(agentID: "a", name: "建置", reason: nil), for: sessionID))
        XCTAssertTrue([SessionStatus.waiting, .failed].contains(manager.status(ofWorkspace: workspaceID)), "WorkspaceManager 的狀態確實被響鈴或失敗提示影響")

        var task = makeTask()
        task = TaskModel(
            id: task.id, name: task.name, prompt: task.prompt, repositoryRoot: task.repositoryRoot,
            baseBranch: task.baseBranch, baseCommit: task.baseCommit, branch: task.branch,
            worktreePath: task.worktreePath, workspaceID: workspaceID, state: .working, createdAt: start)
        paneStatus = .busy
        let state = AgentStopState(
            agentPaneStatus: { _ in self.paneStatus }, workspaceStatus: { manager.status(ofWorkspace: $0) }, now: { self.clock })

        XCTAssertEqual(state.evaluate(task), .init(agent: "running", reason: nil, hasStopped: false))
    }

    // MARK: - Tab agent

    func testTabStartingWhileSessionRuns() {
        let state = makeTabState()
        let tab = makeTabAgent()
        tabPane = .none
        tabSession = .running
        XCTAssertEqual(
            state.evaluate(tab),
            .init(agent: "starting", reason: "前景不是 claude（還在啟動，或已改跑別的程式）", hasStopped: false))
        advance(60)
        XCTAssertTrue(state.evaluate(tab).hasStopped)
    }

    func testTabExitedAtShell() {
        tabPane = .none
        tabSession = .idle
        XCTAssertEqual(
            makeTabState().evaluate(makeTabAgent()),
            .init(
                agent: "exited", reason: "沒有執行中的 claude，終端機回到 shell（可能沒有安裝、啟動失敗或已結束）",
                hasStopped: true))
    }

    func testTabIdleAndWaitingFollowTaskRules() {
        let state = makeTabState()
        let tab = makeTabAgent()
        tabPane = .idle
        advance(5)
        XCTAssertEqual(state.evaluate(tab), .init(agent: "idle", reason: nil, hasStopped: false))

        tabPane = .waiting("等你授權")
        XCTAssertEqual(state.evaluate(tab), .init(agent: "waiting", reason: "等你授權", hasStopped: true))

        let unknownState = makeTabState()
        tabPane = .unknown
        XCTAssertFalse(unknownState.evaluate(tab).hasStopped)
        advance(30)
        XCTAssertTrue(unknownState.evaluate(tab).hasStopped)
    }

    func testTaskAndTabMemoriesAreSeparate() {
        let uuid = UUID()
        let task = TaskModel(
            id: TaskID(uuid), name: "Fix", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix", worktreePath: "/w.worktrees/fix",
            workspaceID: WorkspaceID(), state: .working, createdAt: start)
        let tab = makeTabAgent(id: TabAgentID(uuid))
        let state = makeTabState()

        paneStatus = .busy
        _ = state.evaluate(task)
        advance(5)
        tabPane = .idle
        XCTAssertFalse(state.evaluate(tab).hasStopped, "任務看過忙，不能讓同 UUID 的 Tab 也算看過")
    }

    func testTaskStartingIgnoresTabAgentPanes() throws {
        let engine = FakeTerminalEngine()
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/a" }, locateConversation: { _ in nil })
        let workspaceID = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let taskSession = try XCTUnwrap(engine.createdSessions.first)
        let tabPaneInfo = try manager.openBackgroundTab(
            in: workspaceID, workingDirectory: "/work/a", launch: SessionLaunch(command: "claude", environment: [:])).get()
        let tabSessionFake = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertFalse(taskSession === tabSessionFake)
        manager.addTabAgent(TabAgentModel(
            id: TabAgentID(), paneID: tabPaneInfo.pane, name: "t", agentType: .claude, workingDirectory: "/work/a",
            origin: TaskOrigin(workspaceID: workspaceID, paneID: PaneID(), workspaceName: "A"), createdAt: start))
        let task = TaskModel(
            id: TaskID(), name: "Fix", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix", worktreePath: "/w.worktrees/fix",
            workspaceID: workspaceID, state: .working, createdAt: start)
        paneStatus = .none
        let state = AgentStopState(
            agentPaneStatus: { _ in self.paneStatus },
            workspaceStatus: { manager.status(ofWorkspaceExcludingTabAgents: $0) }, now: { self.clock })

        taskSession.isAtShellPrompt = true
        tabSessionFake.isAtShellPrompt = false
        XCTAssertEqual(state.evaluate(task).agent, "exited", "Tab agent 窗格在跑，任務窗格已回到 shell")

        taskSession.isAtShellPrompt = false
        tabSessionFake.isAtShellPrompt = true
        XCTAssertEqual(state.evaluate(task).agent, "starting", "任務窗格還在跑，Tab agent 窗格在 shell")
    }
}

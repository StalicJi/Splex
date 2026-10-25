import XCTest
@testable import Splex

/// `splex task wait` 判斷「任務的 agent 停下來了沒」的規則（spec 4.3）。
@MainActor
final class TaskAgentStateTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_792_000_000)
    private var clock = Date(timeIntervalSince1970: 1_792_000_000)
    private var paneStatus = AgentPaneStatus.busy
    private var workspace: SessionStatus? = .running

    private func makeTask(state: TaskState = .working, agentType: TaskAgent = .claude) -> TaskModel {
        TaskModel(
            id: TaskID(), name: "Fix", prompt: "p", repositoryRoot: "/w", baseBranch: "main",
            baseCommit: "a", branch: "task/fix", worktreePath: "/w.worktrees/fix",
            workspaceID: WorkspaceID(), state: state, createdAt: start, agentType: agentType)
    }

    private func makeState() -> TaskAgentState {
        TaskAgentState(agentPaneStatus: { _ in self.paneStatus }, workspaceStatus: { _ in self.workspace }, now: { self.clock })
    }

    private func advance(_ seconds: TimeInterval) { clock = clock.addingTimeInterval(seconds) }

    func testBusyIsRunning() {
        let result = makeState().evaluate(makeTask())
        XCTAssertEqual(result, .init(agent: "running", reason: nil, hasStopped: false))
    }

    func testEarlyIdleDoesNotStopUntilSeenRunningOr15Seconds() {
        let state = makeState()
        let task = makeTask()
        paneStatus = .idle
        advance(5)
        XCTAssertEqual(state.evaluate(task), .init(agent: "idle", reason: nil, hasStopped: false))
        advance(10)
        XCTAssertTrue(state.evaluate(task).hasStopped, "建立超過 15 秒")

        let other = makeState()
        let task2 = makeTask()
        paneStatus = .busy
        _ = other.evaluate(task2)
        paneStatus = .idle
        advance(-20)
        XCTAssertTrue(other.evaluate(task2).hasStopped, "看過 running 後 idle 立刻算停下來")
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
            "讀不到 codex 的狀態（剛啟動、在等你確認，或同一個目錄有多段 codex 對話），請到 Splex 查看")
        paneStatus = .none
        workspace = .running
        XCTAssertEqual(makeState().evaluate(task).reason, "codex 尚未啟動")
        workspace = .idle
        XCTAssertEqual(
            makeState().evaluate(task).reason,
            "沒有執行中的 codex，終端機回到 shell（可能沒有安裝、啟動失敗或已結束）")
    }

    func testReviewingTaskHasStopped() {
        let result = makeState().evaluate(makeTask(state: .reviewing))
        XCTAssertEqual(result, .init(agent: "running", reason: nil, hasStopped: true))
    }

    func testBellAndSubagentFailureDoNotStop() throws {
        let engine = FakeTerminalEngine()
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/a" })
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
        let state = TaskAgentState(
            agentPaneStatus: { _ in self.paneStatus }, workspaceStatus: { manager.status(ofWorkspace: $0) }, now: { self.clock })

        XCTAssertEqual(state.evaluate(task), .init(agent: "running", reason: nil, hasStopped: false))
    }
}

import XCTest
@testable import Splex

/// 用 Codex 程序的啟動時間與目錄找出它的對話（thread），再讀對話紀錄組成 AgentActivity。
final class CodexActivityReaderTests: XCTestCase {
    private var fixture: CodexHomeFixture!
    /// 2026-10-19 08:53Z：rollout 測試資料（2026-10-20）都在程序啟動之後。
    private let start = Date(timeIntervalSince1970: 1_792_400_000)
    private var process: AgentProcess { AgentProcess(pid: 4242, startedAt: start, workingDirectory: "/w") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try CodexHomeFixture()
    }

    override func tearDown() {
        fixture.remove()
        super.tearDown()
    }

    func testSingleCandidateThreadBecomesActivity() async throws {
        let rollout = try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        let activities = await reader().activities(for: [process])
        let activity = try XCTUnwrap(activities[4242])
        XCTAssertEqual(activity.sessionId, "th1")
        XCTAssertEqual(activity.status, .busy)
    }

    /// 結束 app 時 codex 還在忙，`codex resume` 接回後主對話最後的狀態事件仍是舊的 task_started，不能一直顯示忙碌。
    func testResumedMainThreadLeftBusyBeforeStartIsIdle() async throws {
        let rollout = try fixture.addThread(id: "old", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-19T08:00:00.000Z")])
        let activities = await reader().activities(for: [process])
        XCTAssertEqual(activities[4242]?.status, .idle)
    }

    func testMainThreadBusyAfterStartStaysBusy() async throws {
        let rollout = try fixture.addThread(id: "old", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        let activities = await reader().activities(for: [process])
        XCTAssertEqual(activities[4242]?.status, .busy)
    }

    func testSeveralCandidateThreadsMatchNothing() async throws {
        try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.addThread(id: "th2", cwd: "/w", createdAt: start + 3, updatedAt: start + 4)
        let activities = await reader().activities(for: [process])
        XCTAssertNil(activities[4242], "同目錄有好幾個 Codex 對話時分不出來，不猜")
    }

    func testResumedThreadUpdatedAfterStartMatches() async throws {
        try fixture.addThread(id: "old", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        let activities = await reader().activities(for: [process])
        XCTAssertEqual(activities[4242]?.sessionId, "old", "codex resume 接回的對話建立得早、但啟動後有更新")
    }

    func testExecAndSubagentThreadsAreIgnored() async throws {
        try fixture.addThread(id: "exec", cwd: "/w", source: "exec", createdAt: start + 1, updatedAt: start + 2)
        try fixture.addThread(id: "child", cwd: "/w", threadSource: "subagent", createdAt: start + 1, updatedAt: start + 2)
        try fixture.addThread(id: "cli", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.addThread(id: "before", cwd: "/w", createdAt: start - 100, updatedAt: start - 50)
        let activities = await reader().activities(for: [process])
        XCTAssertEqual(activities[4242]?.sessionId, "cli")
    }

    func testSubagentsFromSpawnEdges() async throws {
        try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        let rawls = try fixture.addThread(id: "c1", cwd: "/w", threadSource: "subagent", createdAt: start + 3, updatedAt: start + 4,
                                          nickname: "Rawls", role: "explorer")
        let wegener = try fixture.addThread(id: "c2", cwd: "/w", threadSource: "subagent", createdAt: start + 5, updatedAt: start + 6,
                                            nickname: "Wegener")
        try fixture.addSpawnEdge(parent: "th1", child: "c1")
        try fixture.addSpawnEdge(parent: "th1", child: "c2")
        try fixture.appendRollout(rawls, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:01.000Z"),
            CodexHomeFixture.toolCall("exec_command", at: "2026-10-20T10:00:02.000Z"),
        ])
        try fixture.appendRollout(wegener, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:03.000Z"),
            CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:09.000Z", lastMessage: "完成"),
        ])
        let activities = await reader().activities(for: [process])
        let subagents = try XCTUnwrap(activities[4242]).subagents
        XCTAssertEqual(subagents.map(\.name), ["Rawls（explorer）", "Wegener"])
        XCTAssertEqual(subagents.map(\.state), [.running, .completed])
        XCTAssertEqual(subagents.first?.activity, "exec_command")
    }

    /// 被中斷的子代理算停止；`codex resume` 前留下、沒做完的子代理不可能還在這個程序裡跑，也算停止。
    func testAbortedOrLeftoverSubagentsAreStopped() async throws {
        try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        let rollouts = try ["aborted", "leftover", "running"].enumerated().map { index, id in
            try fixture.addThread(id: id, cwd: "/w", threadSource: "subagent",
                                  createdAt: start + Double(3 + index), updatedAt: start + Double(4 + index), nickname: id)
        }
        for id in ["aborted", "leftover", "running"] { try fixture.addSpawnEdge(parent: "th1", child: id) }
        try fixture.appendRollout(rollouts[0], [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:01.000Z"),
            CodexHomeFixture.turnAborted(at: "2026-10-20T10:00:05.000Z"),
        ])
        try fixture.appendRollout(rollouts[1], [CodexHomeFixture.taskStarted(at: "2026-10-19T08:00:00.000Z")])
        try fixture.appendRollout(rollouts[2], [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:02.000Z")])
        let activities = await reader().activities(for: [process])
        let states = Dictionary(uniqueKeysWithValues: try XCTUnwrap(activities[4242]).subagents.map { ($0.id, $0.state) })
        XCTAssertEqual(states, ["aborted": .stopped, "leftover": .stopped, "running": .running])
    }

    /// 同目錄第二個 Codex 剛開、還沒寫出自己的對話時，候選只剩第一個的；兩個都不能對上。
    func testSecondCodexInSameDirectoryMatchesNothing() async throws {
        let rollout = try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        let second = AgentProcess(pid: 4343, startedAt: start + 1, workingDirectory: "/w")
        let activities = await reader().activities(for: [process, second])
        XCTAssertTrue(activities.isEmpty, "分不出哪個程序是 th1 的，不猜")
    }

    func testNewestDatabaseAndBrokenSchema() async throws {
        try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.sqlite("CREATE TABLE unrelated (x INTEGER);", version: 6)
        let activities = await reader().activities(for: [process])
        XCTAssertNil(activities[4242], "讀最新的 state_6；它沒有 threads 表時當作沒有資訊，不當機")
    }

    private func reader() -> CodexActivityReader {
        CodexActivityReader(home: fixture.home)
    }
}

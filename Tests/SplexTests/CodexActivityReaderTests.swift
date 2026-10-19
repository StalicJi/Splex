import XCTest
@testable import Splex

/// 用 Codex 程序的啟動時間與目錄找出它的對話（thread），再讀對話紀錄組成 AgentActivity。
final class CodexActivityReaderTests: XCTestCase {
    private var fixture: CodexHomeFixture!
    private let start = Date(timeIntervalSince1970: 1_792_500_000)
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

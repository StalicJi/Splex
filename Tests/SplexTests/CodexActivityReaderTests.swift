import os
import SQLite3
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
        let activities = await reader().activities(for: [process]).activities
        let activity = try XCTUnwrap(activities[4242])
        XCTAssertEqual(activity.sessionId, "th1")
        XCTAssertEqual(activity.status, .busy)
    }

    func testReadsCheckpointedWALDatabaseWithoutSidecarsOnFirstRead() async throws {
        let rollout = try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        try fixture.checkpointAndRemoveWALSidecars()
        let database = fixture.databaseURL()
        // 檔頭偏移 18、19 的值都是 2，表示資料庫讀寫格式仍是 WAL。
        XCTAssertEqual(try Data(contentsOf: database).dropFirst(18).prefix(2), Data([2, 2]))
        for suffix in ["-wal", "-shm"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: database.path + suffix))
        }

        let reading = await reader().activities(for: [process])
        let activity = try XCTUnwrap(reading.activities[process.pid])
        XCTAssertEqual(activity.sessionId, "th1")
        XCTAssertEqual(activity.status, .busy)
        XCTAssertTrue(reading.failures.isEmpty)
        for suffix in ["-wal", "-shm"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: database.path + suffix))
        }
    }

    func testOpensCheckpointedWALDatabaseDirectlyAsImmutable() throws {
        try fixture.addThread(id: "main", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.addThread(id: "child", cwd: "/w", threadSource: "subagent",
                              createdAt: start + 3, updatedAt: start + 4)
        try fixture.addSpawnEdge(parent: "main", child: "child")
        try fixture.checkpointAndRemoveWALSidecars()

        let attempts = OSAllocatedUnfairLock(initialState: [Bool]())
        let database = CodexStateDatabase(home: fixture.home) { immutable in
            attempts.withLock { $0.append(immutable) }
        }
        XCTAssertEqual(try database.candidateThreads(for: process).get().map(\.id), ["main"])
        XCTAssertEqual(try database.childThreads(of: "main").get().map(\.id), ["child"])
        XCTAssertEqual(attempts.withLock { $0 }, [true, true], "兩個查詢都只應開啟一次，直接使用 immutable")
    }

    func testRetriesAsImmutableWhenWALDisappearsAfterPreflight() throws {
        try fixture.addThread(id: "main", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.checkpointAndRemoveWALSidecars()
        let walURL = URL(fileURLWithPath: fixture.databaseURL().path + "-wal")
        try Data().write(to: walURL)

        let attempts = OSAllocatedUnfairLock(initialState: [Bool]())
        let database = CodexStateDatabase(home: fixture.home) { immutable in
            attempts.withLock { $0.append(immutable) }
            // 預檢時 WAL 還在，第一次交給 SQLite 開啟前才移除。
            if !immutable {
                do {
                    try FileManager.default.removeItem(at: walURL)
                } catch {
                    XCTFail("移除測試用 WAL 失敗：\(error)")
                }
            }
        }
        XCTAssertEqual(try database.candidateThreads(for: process).get().map(\.id), ["main"])
        XCTAssertEqual(attempts.withLock { $0 }, [false, true])
    }

    func testKeepsReadingKnownRolloutsWhenDatabaseFails() async throws {
        let main = try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        let child = try fixture.addThread(id: "child", cwd: "/w", threadSource: "subagent",
                                          createdAt: start + 3, updatedAt: start + 4)
        try fixture.addSpawnEdge(parent: "th1", child: "child")
        let started = CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")
        try fixture.appendRollout(main, [started])
        try fixture.appendRollout(child, [started])
        let reader = reader()
        let before = await reader.activities(for: [process])
        XCTAssertEqual(before.activities[process.pid]?.status, .busy)
        XCTAssertEqual(before.activities[process.pid]?.subagents.map(\.state), [.running])

        try fixture.writeCorruptDatabase(version: 6)
        let stillBusy = await reader.activities(for: [process])
        XCTAssertEqual(stillBusy.activities[process.pid]?.status, .busy)
        let complete = CodexHomeFixture.taskComplete(at: "2026-10-20T10:01:00.000Z", lastMessage: "完成")
        try fixture.appendRollout(main, [complete])
        try fixture.appendRollout(child, [complete])

        let after = await reader.activities(for: [process])
        let activity = try XCTUnwrap(after.activities[process.pid])
        XCTAssertEqual(activity.sessionId, "th1")
        XCTAssertEqual(activity.status, .idle)
        XCTAssertEqual(activity.lastReply, "完成")
        XCTAssertEqual(activity.subagents.map(\.id), ["child"])
        XCTAssertEqual(activity.subagents.map(\.state), [.completed])
        XCTAssertTrue(after.failures.isEmpty)
    }

    func testReportsReadFailureWithoutKnownThreadButNotForEmptyQuery() async throws {
        let reader = reader()
        let empty = await reader.activities(for: [process])
        XCTAssertTrue(empty.activities.isEmpty)
        XCTAssertTrue(empty.failures.isEmpty)

        try fixture.writeCorruptDatabase(version: 6)
        let broken = await reader.activities(for: [process])
        XCTAssertTrue(broken.activities.isEmpty)
        XCTAssertEqual(broken.failures[process.pid], .sqlite(databaseName: "state_6.sqlite", code: SQLITE_NOTADB))
    }

    func testDatabaseFailureDoesNotReuseThreadForNewOrReusedPID() async throws {
        try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        let reader = reader()
        let before = await reader.activities(for: [process])
        XCTAssertEqual(before.activities[process.pid]?.sessionId, "th1")
        try fixture.writeCorruptDatabase(version: 6)

        let reused = AgentProcess(pid: process.pid, startedAt: start + 1, workingDirectory: "/w")
        let new = AgentProcess(pid: 4343, startedAt: start, workingDirectory: "/other")
        let broken = await reader.activities(for: [reused, new])
        XCTAssertTrue(broken.activities.isEmpty)
        XCTAssertEqual(Set(broken.failures.keys), [reused.pid, new.pid])

        let removed = await reader.activities(for: [process])
        XCTAssertTrue(removed.activities.isEmpty)
        XCTAssertNotNil(removed.failures[process.pid], "上一輪沒出現的程序不能再用舊對話")
    }

    func testSuccessfulEmptyQueryClearsKnownThread() async throws {
        try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        let reader = reader()
        let before = await reader.activities(for: [process])
        XCTAssertEqual(before.activities[process.pid]?.sessionId, "th1")

        try fixture.sqlite("UPDATE threads SET archived = 1;")
        let empty = await reader.activities(for: [process])
        XCTAssertTrue(empty.activities.isEmpty)
        XCTAssertTrue(empty.failures.isEmpty)

        try fixture.writeCorruptDatabase(version: 6)
        let broken = await reader.activities(for: [process])
        XCTAssertTrue(broken.activities.isEmpty)
        XCTAssertNotNil(broken.failures[process.pid])
    }

    /// 那一輪真的中斷了（例如 app-server daemon 也結束）：主對話最後的狀態事件仍是舊的 task_started，
    /// 程序啟動後過了寬限期都沒有進度，不能一直顯示忙碌。
    func testResumedMainThreadLeftBusyBeforeStartIsIdle() async throws {
        let rollout = try fixture.addThread(id: "old", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-19T08:00:00.000Z")])
        let activities = await reader(now: start + 120).activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.status, .idle)
    }

    /// codex 0.164 的對話跑在 app-server daemon 裡，結束 app 後那一輪會繼續；`codex resume` 接回時它仍在進行。
    func testResumedTurnStillRunningInDaemonStaysBusy() async throws {
        let rollout = try fixture.addThread(id: "old", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        try fixture.appendRollout(rollout, [
            CodexHomeFixture.taskStarted(at: "2026-10-19T08:00:00.000Z"),
            CodexHomeFixture.toolCall("exec_command", at: "2026-10-19T08:54:00.000Z"),
        ])
        let activities = await reader(now: start + 600).activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.status, .busy, "程序啟動後還有進度，那一輪仍在 daemon 裡跑")
    }

    /// 接回後下一筆進度可能隔將近一分鐘才寫（工具呼叫會等 30–55 秒），寬限期內不能先判成閒置。
    func testResumedTurnWithinGraceStaysBusy() async throws {
        let rollout = try fixture.addThread(id: "old", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-19T08:00:00.000Z")])
        let activities = await reader(now: start + 30).activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.status, .busy)
    }

    func testThreadSettingsAppliedIsNotProgress() async throws {
        let rollout = try fixture.addThread(id: "old", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        try fixture.appendRollout(rollout, [
            CodexHomeFixture.taskStarted(at: "2026-10-19T08:00:00.000Z"),
            CodexHomeFixture.threadSettingsApplied(at: "2026-10-19T08:53:22.000Z"),
        ])
        let activities = await reader(now: start + 120).activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.status, .idle, "resume 啟動時寫的 thread_settings_applied 不算這一輪的進度")
    }

    func testMainThreadBusyAfterStartStaysBusy() async throws {
        let rollout = try fixture.addThread(id: "old", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        let activities = await reader().activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.status, .busy)
    }

    func testSeveralCandidateThreadsUseMostRecentlyUpdated() async throws {
        try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 5)
        try fixture.addThread(id: "th2", cwd: "/w", createdAt: start + 3, updatedAt: start + 4)
        let activities = await reader().activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.sessionId, "th1", "依最後更新時間選擇，不是建立時間或插入順序")
    }

    func testNewThreadInSameProcessUsesNewRollout() async throws {
        let original = try fixture.addThread(id: "original", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        let new = try fixture.addThread(id: "new", cwd: "/w", createdAt: start + 3, updatedAt: start + 4)
        try fixture.appendRollout(original, [
            CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:00.000Z", lastMessage: "上一段的回答"),
        ])
        try fixture.appendRollout(new, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:01:00.000Z")])
        let activities = await reader().activities(for: [process]).activities
        let activity = try XCTUnwrap(activities[4242])
        XCTAssertEqual(activity.sessionId, "new")
        XCTAssertEqual(activity.status, .busy)
        XCTAssertNil(activity.lastAnswer)
    }

    func testResumeInSameProcessUsesOldThreadUpdatedMostRecently() async throws {
        let initial = try fixture.addThread(id: "initial", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        let resumed = try fixture.addThread(id: "resumed", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        try fixture.appendRollout(initial, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        try fixture.appendRollout(resumed, [
            CodexHomeFixture.taskComplete(at: "2026-10-20T10:01:00.000Z", lastMessage: "接回後的回答"),
        ])
        let activities = await reader().activities(for: [process]).activities
        let activity = try XCTUnwrap(activities[4242])
        XCTAssertEqual(activity.sessionId, "resumed")
        XCTAssertEqual(activity.status, .idle)
        XCTAssertEqual(activity.lastAnswer, "接回後的回答")
        XCTAssertEqual(activity.lastReply, "接回後的回答")
    }

    func testClaudeCodeOriginatorIsIgnored() async throws {
        try fixture.addThread(id: "plugin", cwd: "/w", source: "vscode", threadSource: "", originator: "Claude Code",
                              createdAt: start + 3, updatedAt: start + 4)
        XCTAssertTrue(try CodexStateDatabase(home: fixture.home).candidateThreads(for: process).get().isEmpty,
                      "新格式查無候選時不能退回不含 originator 條件的查詢")
        try fixture.addThread(id: "tui", cwd: "/w", source: "vscode", createdAt: start + 1, updatedAt: start + 2)
        let activities = await reader().activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.sessionId, "tui", "經 daemon 的 TUI 主對話也可能是 vscode，不能用 source 區分外掛")
        XCTAssertEqual(try CodexStateDatabase(home: fixture.home).candidateThreads(for: process).get().map(\.id), ["tui"])
    }

    func testTuiSideChatIsIgnored() async throws {
        try fixture.addThread(id: "main", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.addThread(id: "side", cwd: "/w", threadSource: "tui_side_chat", createdAt: start + 3, updatedAt: start + 4)
        let activities = await reader().activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.sessionId, "main")
        XCTAssertEqual(try CodexStateDatabase(home: fixture.home).candidateThreads(for: process).get().map(\.id), ["main"])
    }

    func testNullOriginatorRemainsCandidate() async throws {
        try fixture.addThread(id: "legacy", cwd: "/w", originator: nil, createdAt: start + 1, updatedAt: start + 2)
        let activities = await reader().activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.sessionId, "legacy")
    }

    func testUpdatedAtSecondsAreUsedWhenMillisecondsAreNull() async throws {
        try fixture.addThread(id: "seconds", cwd: "/w", createdAt: start + 1, updatedAt: start + 6)
        try fixture.addThread(id: "milliseconds", cwd: "/w", createdAt: start + 2, updatedAt: start + 5)
        try fixture.sqlite("UPDATE threads SET updated_at_ms = NULL WHERE id = 'seconds';")
        let activities = await reader().activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.sessionId, "seconds")
    }

    func testDatabaseWithoutOriginatorStillMatches() async throws {
        let rollout = try fixture.addThread(id: "legacy", cwd: "/w", createdAt: start + 1, updatedAt: start + 4)
        try fixture.addThread(id: "earlier", cwd: "/w", createdAt: start + 2, updatedAt: start + 3)
        try fixture.addThread(id: "side", cwd: "/w", threadSource: "tui_side_chat", createdAt: start + 5, updatedAt: start + 6)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        try fixture.sqlite("""
            ATTACH DATABASE '\(fixture.home.appendingPathComponent(".codex/state_5.sqlite").path)' AS previous;
            CREATE TABLE threads AS
              SELECT id, rollout_path, cwd, archived, updated_at, updated_at_ms, source, thread_source FROM previous.threads;
            """, version: 6)
        let activities = await reader().activities(for: [process]).activities
        let activity = try XCTUnwrap(activities[4242])
        XCTAssertEqual(activity.sessionId, "legacy")
        XCTAssertEqual(activity.status, .busy)
        XCTAssertEqual(try CodexStateDatabase(home: fixture.home).candidateThreads(for: process).get().map(\.id), ["legacy", "earlier"])
    }

    func testResumedThreadUpdatedAfterStartMatches() async throws {
        try fixture.addThread(id: "old", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        let activities = await reader().activities(for: [process]).activities
        XCTAssertEqual(activities[4242]?.sessionId, "old", "codex resume 接回的對話建立得早、但啟動後有更新")
    }

    func testExecAndSubagentThreadsAreIgnored() async throws {
        try fixture.addThread(id: "exec", cwd: "/w", source: "exec", createdAt: start + 1, updatedAt: start + 2)
        try fixture.addThread(id: "child", cwd: "/w", threadSource: "subagent", createdAt: start + 1, updatedAt: start + 2)
        try fixture.addThread(id: "cli", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.addThread(id: "before", cwd: "/w", createdAt: start - 100, updatedAt: start - 50)
        let activities = await reader().activities(for: [process]).activities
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
        let activities = await reader().activities(for: [process]).activities
        let subagents = try XCTUnwrap(activities[4242]).subagents
        XCTAssertEqual(subagents.map(\.name), ["Rawls（explorer）", "Wegener"])
        XCTAssertEqual(subagents.map(\.state), [.running, .completed])
        XCTAssertEqual(subagents.first?.activity, "exec_command")
    }

    /// 被中斷的子代理算停止；`codex resume` 前留下、沒做完、啟動後過了寬限期都沒有進度的，也算停止。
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
        let activities = await reader(now: start + 120).activities(for: [process]).activities
        let states = Dictionary(uniqueKeysWithValues: try XCTUnwrap(activities[4242]).subagents.map { ($0.id, $0.state) })
        XCTAssertEqual(states, ["aborted": .stopped, "leftover": .stopped, "running": .running])
    }

    /// 子代理也跑在 app-server daemon 裡：resume 前留下的，啟動後有進度或還在寬限期內，都可能仍在跑。
    func testLeftoverSubagentStillRunningInDaemonOrWithinGraceIsRunning() async throws {
        try fixture.addThread(id: "th1", cwd: "/w", createdAt: start - 86_400, updatedAt: start + 5)
        let progressed = try fixture.addThread(id: "progressed", cwd: "/w", threadSource: "subagent",
                                               createdAt: start - 600, updatedAt: start + 6, nickname: "progressed")
        let quiet = try fixture.addThread(id: "quiet", cwd: "/w", threadSource: "subagent",
                                          createdAt: start - 600, updatedAt: start - 500, nickname: "quiet")
        for id in ["progressed", "quiet"] { try fixture.addSpawnEdge(parent: "th1", child: id) }
        try fixture.appendRollout(progressed, [
            CodexHomeFixture.taskStarted(at: "2026-10-19T08:50:00.000Z"),
            CodexHomeFixture.toolCall("exec_command", at: "2026-10-19T08:54:00.000Z"),
        ])
        try fixture.appendRollout(quiet, [CodexHomeFixture.taskStarted(at: "2026-10-19T08:50:00.000Z")])

        let withinGrace = await reader(now: start + 30).activities(for: [process]).activities
        XCTAssertEqual(try states(in: withinGrace), ["progressed": .running, "quiet": .running])

        let afterGrace = await reader(now: start + 600).activities(for: [process]).activities
        XCTAssertEqual(try states(in: afterGrace), ["progressed": .running, "quiet": .stopped],
                       "啟動後有進度的仍在 daemon 裡跑；過了寬限期都沒有進度的才算停止")
    }

    private func states(in activities: [Int32: AgentActivity]) throws -> [String: Subagent.State] {
        Dictionary(uniqueKeysWithValues: try XCTUnwrap(activities[4242]).subagents.map { ($0.id, $0.state) })
    }

    /// 同目錄第二個 Codex 剛開、還沒寫出自己的對話時，候選只剩第一個的；兩個都不能對上。
    func testSecondCodexInSameDirectoryMatchesNothing() async throws {
        let rollout = try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        let second = AgentProcess(pid: 4343, startedAt: start + 1, workingDirectory: "/w")
        let reader = reader()
        let before = await reader.activities(for: [process])
        XCTAssertEqual(before.activities[process.pid]?.sessionId, "th1")
        let ambiguous = await reader.activities(for: [process, second])
        XCTAssertTrue(ambiguous.activities.isEmpty, "分不出哪個程序是 th1 的，不猜")

        try fixture.writeCorruptDatabase(version: 6)
        let broken = await reader.activities(for: [process, second])
        XCTAssertTrue(broken.activities.isEmpty)
        XCTAssertTrue(broken.failures.isEmpty)
    }

    func testNewestDatabaseAndBrokenSchema() async throws {
        try fixture.addThread(id: "th1", cwd: "/w", createdAt: start + 1, updatedAt: start + 2)
        try fixture.sqlite("CREATE TABLE unrelated (x INTEGER);", version: 6)
        let reading = await reader().activities(for: [process])
        XCTAssertNil(reading.activities[process.pid], "最新的 state_6 缺少 threads 表，無法取得活動")
        XCTAssertEqual(reading.failures[process.pid], .sqlite(databaseName: "state_6.sqlite", code: SQLITE_ERROR))
    }

    func testReportsDirectoryListingFailureWhenCodexPathIsAFile() throws {
        let home = fixture.home.appendingPathComponent("other-home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let database = CodexStateDatabase(home: home)
        XCTAssertTrue(try database.candidateThreads(for: process).get().isEmpty)

        let codex = home.appendingPathComponent(".codex")
        try Data().write(to: codex)
        guard case .failure(.directory(let message)) = database.candidateThreads(for: process) else {
            return XCTFail("應回報無法列出 .codex 的實際錯誤")
        }
        XCTAssertThrowsError(try FileManager.default.contentsOfDirectory(atPath: codex.path)) {
            XCTAssertEqual(message, $0.localizedDescription)
        }
    }

    private func reader(now: Date = Date()) -> CodexActivityReader {
        CodexActivityReader(home: fixture.home, now: { now })
    }
}

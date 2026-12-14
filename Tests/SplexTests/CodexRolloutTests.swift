import XCTest
@testable import Splex

/// 解析一份 Codex rollout：一輪的開始與結束、最後回答、最後一個工具呼叫。
final class CodexRolloutTests: XCTestCase {
    private var fixture: CodexHomeFixture!
    private var url: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try CodexHomeFixture()
        url = try fixture.addThread(id: "th1", cwd: "/w", createdAt: Date(), updatedAt: Date())
    }

    override func tearDown() {
        fixture.remove()
        super.tearDown()
    }

    func testStatusFollowsTaskEvents() throws {
        try fixture.appendRollout(url, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        var rollout = CodexRollout(url: url)
        rollout.readNewLines()
        XCTAssertEqual(rollout.status, .busy)
        XCTAssertEqual(rollout.statusChangedAt, date("2026-10-20T10:00:00.000Z"))

        try fixture.appendRollout(url, [CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:05.000Z", lastMessage: "  好了\n")])
        rollout.readNewLines()
        XCTAssertEqual(rollout.status, .idle)
        XCTAssertEqual(rollout.statusChangedAt, date("2026-10-20T10:00:05.000Z"))
        XCTAssertEqual(rollout.lastAnswer, "好了")
        XCTAssertTrue(rollout.isFinished)
    }

    /// `lastReply` 是最後一輪完整的回覆（保留換行與 Markdown），只代表最近做完的那一輪。
    func testLastReplyKeepsFullTextOfLatestFinishedTurn() throws {
        let reply = "## 完成\n\n- 改了 `A.swift`\n- **測試** 通過\n" + String(repeating: "長", count: 300)
        try fixture.appendRollout(url, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z"),
            CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:05.000Z", lastMessage: "\n" + reply + "\n\n"),
        ])
        var rollout = CodexRollout(url: url)
        rollout.readNewLines()
        XCTAssertEqual(rollout.lastReply, reply)

        try fixture.appendRollout(url, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:01:00.000Z")])
        rollout.readNewLines()
        XCTAssertNil(rollout.lastReply, "新的一輪開始後，上一輪的回覆不算")

        try fixture.appendRollout(url, [CodexHomeFixture.turnAborted(at: "2026-10-20T10:01:05.000Z")])
        rollout.readNewLines()
        XCTAssertNil(rollout.lastReply, "被中斷的一輪沒有回覆")

        try fixture.appendRollout(url, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:02:00.000Z"),
            CodexHomeFixture.taskComplete(at: "2026-10-20T10:02:05.000Z", lastMessage: "  \n"),
        ])
        rollout.readNewLines()
        XCTAssertNil(rollout.lastReply, "只有空白的回覆當成沒有")
    }

    func testInterruptedTurnFollowsLatestEvent() throws {
        try fixture.appendRollout(url, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z"),
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:10.000Z"),
        ])
        var rollout = CodexRollout(url: url)
        rollout.readNewLines()
        XCTAssertEqual(rollout.status, .busy)
        XCTAssertEqual(rollout.statusChangedAt, date("2026-10-20T10:00:10.000Z"))
        XCTAssertFalse(rollout.isFinished)
    }

    /// 中斷的一輪結束在 turn_aborted：回到閒置，但沒有回答，不能沿用上一輪的回答。
    func testAbortedTurnIsIdleWithoutAnswer() throws {
        try fixture.appendRollout(url, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z"),
            CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:05.000Z", lastMessage: "上一輪"),
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:01:00.000Z"),
            CodexHomeFixture.turnAborted(at: "2026-10-20T10:01:03.000Z"),
        ])
        var rollout = CodexRollout(url: url)
        rollout.readNewLines()
        XCTAssertEqual(rollout.status, .idle)
        XCTAssertEqual(rollout.statusChangedAt, date("2026-10-20T10:01:03.000Z"))
        XCTAssertNil(rollout.lastAnswer)
        XCTAssertTrue(rollout.wasAborted)
        XCTAssertFalse(rollout.isFinished, "被中斷不算完成")
    }

    func testActivityAndTimesFromToolCalls() throws {
        try fixture.appendRollout(url, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z"),
            CodexHomeFixture.toolCall("exec_command", at: "2026-10-20T10:00:03.000Z"),
        ])
        var rollout = CodexRollout(url: url)
        rollout.readNewLines()
        XCTAssertEqual(rollout.activity, "exec_command")
        XCTAssertEqual(rollout.startedAt, date("2026-10-20T10:00:00.000Z"))
        XCTAssertEqual(rollout.lastActivityAt, date("2026-10-20T10:00:03.000Z"))
    }

    func testEmptyOrBrokenLinesMeanNoInformation() throws {
        var empty = CodexRollout(url: url)
        empty.readNewLines()
        XCTAssertNil(empty.status)

        try fixture.appendRollout(url, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z"),
            "{broken",
            CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:05.000Z", lastMessage: nil),
        ])
        var rollout = CodexRollout(url: url)
        rollout.readNewLines()
        XCTAssertEqual(rollout.status, .idle, "壞掉的行略過，其他行照常解析")
        XCTAssertNil(rollout.lastAnswer, "沒有 last_agent_message 時沒有預覽")
    }

    private func date(_ text: String) -> Date? {
        try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
    }
}

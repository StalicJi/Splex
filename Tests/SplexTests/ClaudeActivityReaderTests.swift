import XCTest
@testable import Splex

/// 不靠 mod，直接讀 Claude Code 自己寫的登記檔與對話紀錄。
final class ClaudeActivityReaderTests: XCTestCase {
    private var fixture: ClaudeHomeFixture!
    private var reader: ClaudeActivityReader!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try ClaudeHomeFixture()
        reader = ClaudeActivityReader(home: fixture.home)
    }

    override func tearDown() {
        fixture.remove()
        super.tearDown()
    }

    // MARK: - 主對話

    func testReadsStatusFromRegistration() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "waiting", waitingFor: "permission prompt")
        try fixture.appendTranscript(sessionId: "s1", [])
        let activities = await reader.activities(forPids: [4242])
        let activity = try XCTUnwrap(activities[4242])
        XCTAssertEqual(activity.sessionId, "s1")
        XCTAssertEqual(activity.status, .waiting("permission prompt"))
        XCTAssertEqual(activity.statusChangedAt, Date(timeIntervalSince1970: 1_792_000_000))
    }

    func testMissingOrMalformedRegistration() async throws {
        let missing = await reader.activities(forPids: [1])
        XCTAssertNil(missing[1])
        try fixture.register(pid: 2, sessionId: "old", status: nil)
        let old = await reader.activities(forPids: [2])
        XCTAssertNotNil(old[2])
        XCTAssertNil(old[2]?.status, "舊版沒有 status 欄位")
        try "not json".write(to: fixture.home.appendingPathComponent(".claude/sessions/3.json"), atomically: true, encoding: .utf8)
        let broken = await reader.activities(forPids: [3])
        XCTAssertNil(broken[3])
    }

    func testLastAnswerIsLatestAssistantTextPreview() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "idle")
        try fixture.appendTranscript(sessionId: "s1", [
            ClaudeHomeFixture.assistantText("第一則"),
            ClaudeHomeFixture.assistantText("  第二\n\n則  "),
            ClaudeHomeFixture.toolUse("Read", input: ["file_path": "/w/a.swift"]),
        ])
        let first = await reader.activities(forPids: [4242])
        XCTAssertEqual(first[4242]?.lastAnswer, "第二 則")
        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText(String(repeating: "長", count: 250))])
        let second = await reader.activities(forPids: [4242])
        XCTAssertEqual(second[4242]?.lastAnswer, String(repeating: "長", count: 200) + "…", "第二輪只讀新增的行")
    }

    func testSkipsMalformedTranscriptLines() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "idle")
        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText("好了"), "{broken"])
        let activities = await reader.activities(forPids: [4242])
        XCTAssertEqual(activities[4242]?.lastAnswer, "好了")
    }

    // MARK: - 子代理

    func testSubagentStatesFromMetaAndMainTranscript() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "busy")
        try fixture.addSubagent(sessionId: "s1", id: "a1", description: "讀程式", toolUseId: "t1", finished: false,
                                lines: [ClaudeHomeFixture.toolUse("Read", input: ["file_path": "/w/Sources/App.swift"],
                                                                  at: "2026-10-19T10:00:01.000Z")])
        try fixture.addSubagent(sessionId: "s1", id: "a2", description: "寫測試", toolUseId: "t2", finished: true,
                                lines: [ClaudeHomeFixture.assistantText("完成", at: "2026-10-19T10:00:02.000Z")])
        try fixture.addSubagent(sessionId: "s1", id: "a3", description: "建置", toolUseId: "t3", finished: false,
                                lines: [ClaudeHomeFixture.assistantText("建置中", at: "2026-10-19T10:00:03.000Z")])
        try fixture.addSubagent(sessionId: "s1", id: "a4", description: "部署", toolUseId: "t4", finished: true,
                                lines: [ClaudeHomeFixture.assistantText("x", at: "2026-10-19T10:00:04.000Z")])
        try fixture.addSubagent(sessionId: "s1", id: "a5", description: "掃描", toolUseId: "t5", finished: false,
                                lines: [ClaudeHomeFixture.assistantText("x", at: "2026-10-19T10:00:05.000Z")])
        try fixture.appendTranscript(sessionId: "s1", [
            ClaudeHomeFixture.taskNotification(toolUseId: "t3", status: "failed", summary: "建置失敗"),
            ClaudeHomeFixture.toolResult(for: "t4", isError: true, text: "工具連續失敗"),
            ClaudeHomeFixture.taskNotification(toolUseId: "t5", status: "killed", summary: "已停止"),
        ])
        let activities = await reader.activities(forPids: [4242])
        let subagents = try XCTUnwrap(activities[4242]).subagents
        XCTAssertEqual(subagents.map(\.id), ["a1", "a2", "a3", "a4", "a5"])
        XCTAssertEqual(subagents.map(\.state), [.running, .completed, .failed("建置失敗"), .failed("工具連續失敗"), .stopped])
        XCTAssertEqual(subagents.first?.name, "讀程式")
        XCTAssertEqual(subagents.first?.activity, "Read App.swift")
        XCTAssertEqual(subagents.first?.startedAt,
                       try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-10-19T10:00:01.000Z"))
    }

    func testSubagentWithoutToolUseShowsThinking() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        try fixture.addSubagent(sessionId: "s1", id: "a1", description: "讀程式", toolUseId: "t1", finished: false, lines: [])
        let activities = await reader.activities(forPids: [4242])
        let subagent = try XCTUnwrap(activities[4242]?.subagents.first)
        XCTAssertEqual(subagent.state, .running)
        XCTAssertEqual(subagent.activity, "思考中")
    }

    func testEventsListStartAndEndOfSubagents() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "busy")
        try fixture.addSubagent(sessionId: "s1", id: "a2", description: "寫測試", toolUseId: "t2", finished: true,
                                lines: [ClaudeHomeFixture.assistantText("開始", at: "2026-10-19T10:00:02.000Z"),
                                        ClaudeHomeFixture.assistantText("完成", at: "2026-10-19T10:00:06.000Z")])
        try fixture.addSubagent(sessionId: "s1", id: "a3", description: "建置", toolUseId: "t3", finished: false,
                                lines: [ClaudeHomeFixture.assistantText("建置中", at: "2026-10-19T10:00:03.000Z")])
        try fixture.appendTranscript(sessionId: "s1", [
            ClaudeHomeFixture.taskNotification(toolUseId: "t3", status: "failed", summary: "建置失敗")])
        let activities = await reader.activities(forPids: [4242])
        let activity = try XCTUnwrap(activities[4242])
        XCTAssertEqual(activity.events.map(\.text), ["寫測試 開始", "建置 開始", "建置 失敗", "寫測試 完成"],
                       "同一時間時「開始」排在結束前面")
    }
}

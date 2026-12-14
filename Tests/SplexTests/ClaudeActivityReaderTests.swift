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

    /// Claude Code 執行 Bash 指令期間 status 是 "shell"（2026-10-22 實機觀察）；它還在工作，要當成忙碌，
    /// 審閱意見才會被擋下而不是問「無法確認是否閒置」。
    func testShellStatusCountsAsBusy() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "shell")
        try fixture.appendTranscript(sessionId: "s1", [])
        let activities = await reader.activities(forPids: [4242])
        XCTAssertEqual(try XCTUnwrap(activities[4242]).status, .busy)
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

    /// 登記檔讀到寫一半的內容時沿用上一輪，WAIT 不會被撤掉又重新提示；檔案不在了（Claude 結束）才算沒有。
    func testUnreadableRegistrationKeepsPreviousStatus() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "waiting", waitingFor: "permission prompt")
        _ = await reader.activities(forPids: [4242])
        try "{\"sessionId\":\"s1\",\"sta".write(
            to: fixture.home.appendingPathComponent(".claude/sessions/4242.json"), atomically: true, encoding: .utf8)
        let halfWritten = await reader.activities(forPids: [4242])
        XCTAssertEqual(halfWritten[4242]?.status, .waiting("permission prompt"))
        try fixture.unregister(pid: 4242)
        let exited = await reader.activities(forPids: [4242])
        XCTAssertNil(exited[4242])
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

    /// `lastReply` 是最後一筆 user（工具結果或新的提問）之後所有 assistant 文字，照原文保留換行；
    /// 工具呼叫之前的過程文字不算，新的提問送出後就沒有。
    func testLastReplyIsAssistantTextAfterLastUserEntry() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "idle")
        try fixture.appendTranscript(sessionId: "s1", [
            ClaudeHomeFixture.userPrompt("補測試"),
            ClaudeHomeFixture.assistantText("我先看看檔案。"),
            ClaudeHomeFixture.toolUse("Read", input: ["file_path": "/w/a.swift"]),
            ClaudeHomeFixture.toolResult(for: "t0", isError: false, text: "內容"),
            ClaudeHomeFixture.assistantText("\n## 完成\n\n- 改了 `A.swift`\n"),
            ClaudeHomeFixture.assistantText("測試通過。"),
        ])
        let done = await reader.activities(forPids: [4242])
        XCTAssertEqual(done[4242]?.lastReply, "## 完成\n\n- 改了 `A.swift`\n\n測試通過。")

        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.userPrompt("再改一下")])
        let next = await reader.activities(forPids: [4242])
        XCTAssertNil(next[4242]?.lastReply, "新的提問送出後，上一輪的回覆不算")
        XCTAssertEqual(next[4242]?.lastAnswer, "測試通過。", "通知用的預覽不受影響")

        try fixture.appendTranscript(sessionId: "s1", [
            ClaudeHomeFixture.toolUse("Bash", input: ["command": "ls"]),
        ])
        let toolOnly = await reader.activities(forPids: [4242])
        XCTAssertNil(toolOnly[4242]?.lastReply, "只有工具呼叫、沒有文字時沒有回覆")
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

    /// Claude Code 2.1.29x 的子代理結束時不一定寫 finished；最後交回報告（SubagentHandback）就是完成了。
    func testSubagentEndingWithHandbackIsCompleted() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        try fixture.addSubagent(sessionId: "s1", id: "a1", description: "審查", toolUseId: "t1", finished: false,
                                lines: [ClaudeHomeFixture.toolUse("Read", input: ["file_path": "/w/a.swift"]),
                                        ClaudeHomeFixture.toolUse("SubagentHandback", input: [:])])
        let activities = await reader.activities(forPids: [4242])
        XCTAssertEqual(activities[4242]?.subagents.first?.state, .completed)
    }

    /// 上一次執行（例如 `claude --resume` 前）沒跑完的子代理，不可能還在這個程序裡跑，算停止。
    func testSubagentFromBeforeProcessStartIsStopped() async throws {
        try fixture.register(pid: 4242, sessionId: "s1", status: "busy",
                             startedAt: 1_792_000_000_000)  // 約 2026-10-16，介於兩個子代理的最後一行之間
        try fixture.appendTranscript(sessionId: "s1", [])
        try fixture.addSubagent(sessionId: "s1", id: "old", description: "上次的", toolUseId: "t1", finished: false,
                                lines: [ClaudeHomeFixture.toolUse("Bash", input: ["command": "make"], at: "2026-10-01T10:00:00.000Z")])
        try fixture.addSubagent(sessionId: "s1", id: "new", description: "這次的", toolUseId: "t2", finished: false,
                                lines: [ClaudeHomeFixture.toolUse("Bash", input: ["command": "make"], at: "2026-10-31T10:00:00.000Z")])
        let activities = await reader.activities(forPids: [4242])
        let states = Dictionary(uniqueKeysWithValues: (activities[4242]?.subagents ?? []).map { ($0.id, $0.state) })
        XCTAssertEqual(states["old"], .stopped)
        XCTAssertEqual(states["new"], .running)
    }

    // MARK: - 停放成背景 job

    /// Claude Code 2.1.319 會把對話停放（park）成背景 job（2026-11-07 實機觀察）：前景程序的登記檔停在 idle、
    /// 多了 parkedJobId；對話 fork 成新 session，交給 daemon 底下的背景程序（kind: bg、jobId 相同）繼續跑。
    /// 窗格顯示的是背景 job 的進度，所以狀態、最後回答與子代理都要讀背景 job 的。
    func testParkedSessionReadsBackgroundJob() async throws {
        try fixture.register(pid: 4242, sessionId: "front", status: "idle", parkedJobId: "job1")
        try fixture.appendTranscript(sessionId: "front", [ClaudeHomeFixture.assistantText("停放前的回答")])
        try fixture.register(pid: 5353, sessionId: "forked", status: "busy", statusUpdatedAt: 1_792_000_100_000, jobId: "job1")
        try fixture.appendTranscript(sessionId: "forked", [ClaudeHomeFixture.assistantText("背景 job 的回答")])
        try fixture.addSubagent(sessionId: "forked", id: "a1", description: "最終審查修正", toolUseId: "t1", finished: false,
                                lines: [ClaudeHomeFixture.toolUse("Bash", input: ["command": "make"])])
        // daemon 預先開好的備用程序也是 bg，但 jobId 不同，不能被認成這個窗格的 job。
        try fixture.register(pid: 6464, sessionId: "spare", status: "idle", jobId: "spare1")

        let activities = await reader.activities(forPids: [4242])
        let activity = try XCTUnwrap(activities[4242])
        XCTAssertEqual(activity.sessionId, "forked")
        XCTAssertEqual(activity.status, .busy)
        XCTAssertEqual(activity.statusChangedAt, Date(timeIntervalSince1970: 1_792_000_100))
        XCTAssertEqual(activity.lastAnswer, "背景 job 的回答")
        XCTAssertEqual(activity.subagents.map(\.name), ["最終審查修正"])
        XCTAssertEqual(activity.subagents.map(\.state), [.running])
        XCTAssertEqual(Set(activities.keys), [4242], "只回傳問到的 pid")
    }

    /// 背景 job 的登記檔讀到寫一半時沿用上一輪；退回前景的 idle 會被當成一輪回答結束而亮 WAIT。
    func testHalfWrittenJobRegistrationKeepsPreviousJobStatus() async throws {
        try fixture.register(pid: 4242, sessionId: "front", status: "idle", parkedJobId: "job1")
        try fixture.register(pid: 5353, sessionId: "forked", status: "busy", jobId: "job1")
        try fixture.appendTranscript(sessionId: "forked", [])
        _ = await reader.activities(forPids: [4242])
        try "{\"sessionId\":\"forked\",\"sta".write(
            to: fixture.home.appendingPathComponent(".claude/sessions/5353.json"), atomically: true, encoding: .utf8)
        let halfWritten = await reader.activities(forPids: [4242])
        XCTAssertEqual(halfWritten[4242]?.sessionId, "forked")
        XCTAssertEqual(halfWritten[4242]?.status, .busy)
    }

    /// 背景 job 結束（登記檔被刪）或從來找不到時，改用前景自己的登記檔。
    func testParkedSessionWithoutJobFallsBackToOwnRegistration() async throws {
        try fixture.register(pid: 4242, sessionId: "front", status: "idle", parkedJobId: "job1")
        try fixture.appendTranscript(sessionId: "front", [])
        try fixture.register(pid: 5353, sessionId: "forked", status: "busy", jobId: "job1")
        try fixture.appendTranscript(sessionId: "forked", [])
        let running = await reader.activities(forPids: [4242])
        XCTAssertEqual(running[4242]?.sessionId, "forked")

        try fixture.unregister(pid: 5353)
        let ended = await reader.activities(forPids: [4242])
        XCTAssertEqual(ended[4242]?.sessionId, "front")
        XCTAssertEqual(ended[4242]?.status, .idle)
    }
}

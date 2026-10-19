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
}

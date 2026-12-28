import Darwin
import os
import XCTest
@testable import Splex

@MainActor
final class BotLiveWorkTests: XCTestCase {
    func testRealClaudeReturnsOnceBeforeApprovingRealCodexWork() async throws {
        guard ProcessInfo.processInfo.environment["SPLEX_BOT_LIVE"] == "1" else {
            throw XCTSkip("SPLEX_BOT_LIVE 未啟用。")
        }
        let temp = try BotTemporaryDirectory()
        let groups = OSAllocatedUnfairLock(initialState: Set<pid_t>())
        let signals = ProcessGroupSignals(send: { pid, signal in
            groups.withLock { _ = $0.insert(pid) }
            ProcessGroupSignals.system.send(pid, signal)
        }, hasLiveMembers: ProcessGroupSignals.system.hasLiveMembers)
        let check = ProjectCheck(id: CheckID(), name: "開發檢查", command: "grep -Fx 'Modbus 延遲為毫秒' sample.txt")
        let f = try await BotWorkFixture(settings: ProjectCheckSettings(checks: [check]), realRunner: {
            BotTurnRunner(temporaryRoot: temp.url, group: signals)
        })
        defer { f.center.prepareForTermination() }
        let lead = try XCTUnwrap(f.coordinator.members(of: f.group).lead)
        var settings = lead.configuration
        settings.responsibility = """
        收到交辦時填寫 work，派開發者在 sample.txt 加上一行「Modbus 延遲為毫秒」，請先不要加入驗收標記。
        第一次審查一定退回，要求在 sample.txt 加上獨立一行「Splex review done」。
        之後看到那行與原本要求的文字才通過。
        """
        try f.center.edit(lead.id, configuration: settings)
        let base = try await f.run("rev-parse", "HEAD")
        try f.coordinator.send("@總監 請交辦開發者更新 sample.txt，審過後回報。", in: f.group.id)
        let deadline = ContinuousClock.now + .seconds(720)
        while ContinuousClock.now < deadline {
            if let work = f.center.works.first, [.awaitingDecision, .needsAttention].contains(work.state) { break }
            if f.center.messages(in: f.group.conversationID).contains(where: { $0.state == .failed }) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let work = try XCTUnwrap(f.center.works.first)
        XCTAssertEqual(work.state, .awaitingDecision, work.stateText)
        XCTAssertEqual(work.rejectionCount, 1)
        XCTAssertEqual(work.rounds.map(\.verdict), [.returnForChanges, .pass])
        XCTAssertEqual(work.rounds.compactMap { $0.check?.run?.outcome }, [.passed, .passed])
        let task = try f.task(work.id)
        let content = try String(contentsOfFile: task.worktreePath + "/sample.txt", encoding: .utf8)
        XCTAssertTrue(content.split(whereSeparator: \.isNewline).contains("Splex review done"))
        let head = try await f.run("rev-parse", "HEAD")
        let status = try await f.run("status", "--porcelain")
        XCTAssertEqual(head, base)
        XCTAssertTrue(status.isEmpty)
        let finished = groups.withLock { $0 }
        XCTAssertFalse(finished.isEmpty)
        XCTAssertTrue(finished.allSatisfy { !signals.hasLiveMembers($0) && kill($0, 0) == -1 })
    }
}

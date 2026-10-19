import AppKit
import XCTest
@testable import Splex

/// Supervisor 第三階段：窗格標題列的子代理計數，以及在等你、子代理失敗時進「需要注意」。
@MainActor
final class SupervisorMonitorTests: XCTestCase {
    private var directory: URL!
    private var engine = FakeTerminalEngine()

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SplexSupervisorMonitor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    // MARK: - 快照

    private struct AgentSpec {
        var id = "a1"
        var name = "定義 API schema"
        var status = "RUNNING"
        var failureReason: String?
    }

    private func snapshotJSON(agents: [AgentSpec], waiting: [(reporter: String, isMain: Bool?, text: String)] = [],
                              ended: Bool = false, pid: Int32 = 4242) -> String {
        let agentsJSON = agents.map { agent in
            let reason = agent.failureReason.map { "\"\($0)\"" } ?? "null"
            return """
            {"id":"\(agent.id)","name":"\(agent.name)","status":"\(agent.status)","isInferred":false,"activity":"",
             "failureReason":\(reason),"startedAt":1,"endedAt":null,"activityAt":1}
            """
        }.joined(separator: ",")
        let waitingJSON = waiting.map { entry in
            let isMain = entry.isMain.map { ",\"isMain\":\($0)" } ?? ""
            return "{\"reporter\":\"\(entry.reporter)\",\"text\":\"\(entry.text)\",\"at\":1\(isMain)}"
        }.joined(separator: ",")
        let updatedAt = Date().timeIntervalSince1970 * 1000
        return """
        {"version":1,"sessionId":"s1","pid":\(pid),"cwd":"/work/a","updatedAt":\(updatedAt),"ended":\(ended),
         "main":{"isRunning":true,"activity":""},"agents":[\(agentsJSON)],"tasks":[],"progress":null,
         "waiting":[\(waitingJSON)],"attention":[],"suggestions":[],"events":[]}
        """
    }

    private func decode(_ json: String) throws -> SupervisorSnapshot {
        try JSONDecoder().decode(SupervisorSnapshot.self, from: Data(json.utf8))
    }

    private func writeSnapshot(_ json: String) throws {
        try json.write(to: directory.appendingPathComponent("s1.json"), atomically: true, encoding: .utf8)
    }

    func testBadgeCountsRunningBlockedAndMainWaiting() throws {
        let agents = [AgentSpec(), AgentSpec(id: "a2", name: "做前端畫面", status: "BLOCKED"),
                      AgentSpec(id: "a3", name: "寫測試", status: "COMPLETED")]
        let running = try decode(snapshotJSON(agents: agents, waiting: [("做前端畫面", false, "等 API schema")]))
        XCTAssertEqual(running.badge, SupervisorBadge(running: 1, blocked: 1, waitingForUser: 0), "子代理的等待不算在等你")
        XCTAssertEqual(running.alerts, [])

        let waiting = try decode(snapshotJSON(agents: [], waiting: [("Supervisor", true, "要不要刪舊資料？")]))
        XCTAssertEqual(waiting.badge, SupervisorBadge(running: 0, blocked: 0, waitingForUser: 1))
        XCTAssertEqual(waiting.alerts, [.waiting("要不要刪舊資料？")])

        let oldFormat = try decode(snapshotJSON(agents: [], waiting: [("Supervisor", nil, "等")]))
        XCTAssertNil(oldFormat.badge, "mod 0.2.2 之前沒有 isMain，不當作在等你")

        XCTAssertNil(try decode(snapshotJSON(agents: [AgentSpec()], ended: true)).badge, "已結束的 session 不顯示計數")
        XCTAssertNil(try decode(snapshotJSON(agents: [AgentSpec(status: "COMPLETED")])).badge)
    }

    func testFailedAgentBecomesAlert() throws {
        let snapshot = try decode(snapshotJSON(agents: [AgentSpec(status: "FAILED", failureReason: "工具連續失敗")]))
        let alert = SupervisorAlert.failed(agentID: "a1", name: "定義 API schema", reason: "工具連續失敗")
        XCTAssertEqual(snapshot.alerts, [alert])
        XCTAssertEqual(alert.summary, "子代理失敗：定義 API schema（工具連續失敗）")
        XCTAssertEqual(AttentionReason.supervisor(alert).status, .failed)
        XCTAssertEqual(AttentionReason.supervisor(.waiting("x")).status, .waiting)
    }

    // MARK: - 監看與需要注意

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/a", "/work/b"].contains($0) })
    }

    /// A 的終端機跑著 Claude Code（pid 4242），畫面停在 B，使用者沒在看 A。
    private func makeBackgroundClaude(
        in manager: WorkspaceManager
    ) throws -> (workspace: WorkspaceID, sessionID: SessionID, monitor: SupervisorMonitor) {
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .claude
        session.foregroundProcessID = 4242
        _ = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        let monitor = SupervisorMonitor(manager: manager, store: SupervisorSnapshotStore(directory: directory))
        return (a, sessionID, monitor)
    }

    private func refresh(_ monitor: SupervisorMonitor) {
        let done = expectation(description: "讀完快照")
        monitor.refresh { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    func testMainWaitingRaisesAttentionOnceAndWithdrawsWhenResolved() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        var badgeChanges = 0
        monitor.onBadgesChange = { badgeChanges += 1 }

        try writeSnapshot(snapshotJSON(agents: [AgentSpec(), AgentSpec(id: "a2", name: "做前端畫面", status: "BLOCKED")]))
        refresh(monitor)
        XCTAssertEqual(monitor.badge(for: sessionID), SupervisorBadge(running: 1, blocked: 1, waitingForUser: 0))
        XCTAssertEqual(badgeChanges, 1)
        XCTAssertEqual(manager.attentionCount, 0, "代理之間互相卡住不提醒")

        try writeSnapshot(snapshotJSON(agents: [AgentSpec()], waiting: [("Supervisor", true, "要不要刪舊資料？")]))
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .waiting)
        XCTAssertEqual(manager.latestAttention(in: a)?.reason.summary, "在等你：要不要刪舊資料？")

        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 1, "同一件事不重複提示")

        try writeSnapshot(snapshotJSON(agents: [AgentSpec()]))
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 0, "主對話不再等待時撤掉提示")
        XCTAssertEqual(manager.status(of: sessionID, in: a), .running)
    }

    func testFailureShowsFailAndStaysClearedAfterJump() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try writeSnapshot(snapshotJSON(agents: [AgentSpec()]))
        refresh(monitor)

        try writeSnapshot(snapshotJSON(agents: [AgentSpec(status: "FAILED", failureReason: "逾時")]))
        refresh(monitor)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .failed)
        XCTAssertEqual(manager.status(ofWorkspace: a), .failed)

        XCTAssertTrue(manager.jumpToLatestAttention(), "⌘⇧U 跳到失敗的窗格")
        XCTAssertEqual(manager.selectedWorkspace?.id, a)
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 0, "看過之後，同一個失敗不會再冒出來")
    }

    func testExistingAlertsOnFirstSightAreNotRaised() throws {
        let manager = makeManager()
        let (_, _, monitor) = try makeBackgroundClaude(in: manager)
        try writeSnapshot(snapshotJSON(agents: [AgentSpec(status: "FAILED")]))
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 0, "第一次對應到時已經存在的失敗多半是舊的，不提示")
    }

    func testAlertForViewedPaneIsNotRaised() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .claude
        session.foregroundProcessID = 4242
        let monitor = SupervisorMonitor(manager: manager, store: SupervisorSnapshotStore(directory: directory))
        try writeSnapshot(snapshotJSON(agents: []))
        refresh(monitor)

        try writeSnapshot(snapshotJSON(agents: [], waiting: [("Supervisor", true, "確認")]))
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 0, "使用者正在看的窗格不提示")
        XCTAssertEqual(manager.selectedWorkspace?.id, a)
    }

    /// 快照讀到寫一半時沿用上一輪：在等你的提示不會被撤掉，下一輪也不會再提示一次。
    func testUnreadableSnapshotKeepsPreviousAlerts() throws {
        let manager = makeManager()
        let (_, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try writeSnapshot(snapshotJSON(agents: []))
        refresh(monitor)
        let waiting = snapshotJSON(agents: [], waiting: [("Supervisor", true, "要不要刪舊資料？")])
        try writeSnapshot(waiting)
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 1)
        let raisedAt = try XCTUnwrap(manager.attentionNotices.first?.receivedAt)

        try writeSnapshot(String(waiting.prefix(80)))
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 1, "讀不到的那一輪不撤掉提示")
        XCTAssertEqual(monitor.badge(for: sessionID), SupervisorBadge(running: 0, blocked: 0, waitingForUser: 1))

        try writeSnapshot(waiting)
        refresh(monitor)
        XCTAssertEqual(manager.attentionNotices.first?.receivedAt, raisedAt, "同一件事不重複提示")
    }

    /// 窗格的 Claude Code 還沒寫出快照時，不借用同目錄另一個 Claude Code 的快照。
    func testPaneDoesNotBorrowAnotherClaudesSnapshot() throws {
        let manager = makeManager()
        let (_, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try XCTUnwrap(engine.createdSessions.first).simulateWorkingDirectoryChange("/work/a")
        try writeSnapshot(snapshotJSON(agents: [AgentSpec()], pid: 999))
        refresh(monitor)
        XCTAssertNil(monitor.badge(for: sessionID), "同目錄、pid 999 的快照屬於別的 Claude Code")
    }

    func testNonClaudeSessionsAreIgnored() throws {
        let manager = makeManager()
        let (_, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try writeSnapshot(snapshotJSON(agents: [AgentSpec()]))
        refresh(monitor)
        XCTAssertNotNil(monitor.badge(for: sessionID))

        engine.createdSessions.first?.codingAgent = nil
        refresh(monitor)
        XCTAssertNil(monitor.badge(for: sessionID), "回到 Shell 後不顯示計數")
    }

    // MARK: - 標題列

    func testPaneHeaderShowsSupervisorBadge() {
        let header = PaneHeaderView(pane: PaneID())
        func show(_ badge: SupervisorBadge?) -> [String] {
            header.update(PaneHeader(title: "claude", status: .running, codingAgent: .claude, supervisor: badge,
                                     directory: "~/w", isZoomed: false, canZoom: false), isActive: true)
            return visibleTexts(in: header)
        }

        XCTAssertFalse(show(nil).contains { $0.contains("●") || $0.contains("WAIT") }, "沒有子代理時不顯示")
        XCTAssertTrue(show(SupervisorBadge(running: 2, blocked: 0, waitingForUser: 0)).contains("●2"))
        XCTAssertTrue(show(SupervisorBadge(running: 2, blocked: 1, waitingForUser: 0)).contains("●2 !1"))
        XCTAssertTrue(show(SupervisorBadge(running: 2, blocked: 1, waitingForUser: 1)).contains("WAIT 1"), "在等你時只顯示 WAIT")
        XCTAssertTrue(header.accessibilityLabel()?.contains("Claude Code 在等你決定") ?? false)
    }

    private func visibleTexts(in root: NSView) -> [String] {
        root.subviews.filter { !$0.isHidden }.flatMap { subview in
            ((subview as? NSTextField).map { [$0.stringValue] } ?? []) + visibleTexts(in: subview)
        }
    }
}

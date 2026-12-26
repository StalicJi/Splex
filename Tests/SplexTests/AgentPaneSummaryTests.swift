import XCTest
@testable import Splex

/// Inspector「AI 窗格」每張卡片的資料規則：哪些窗格算、標題、狀態、提示與第二行說明。
@MainActor
final class AgentPaneSummaryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_792_000_100)
    private let engine = FakeTerminalEngine()

    private func makeManager() throws -> (WorkspaceManager, WorkspaceID) {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/a" }, locateConversation: { _ in nil })
        let workspaceID = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        return (manager, workspaceID)
    }

    private func markAsAgent(_ session: FakeTerminalSession?, _ agent: CodingAgent, title: String = "Claude Code") throws {
        let session = try XCTUnwrap(session)
        session.codingAgent = agent
        session.foregroundProcessID = 4242
        session.title = title
    }

    private func summaries(_ manager: WorkspaceManager, _ workspaceID: WorkspaceID,
                           activity: AgentActivity? = nil) -> [AgentPaneSummary] {
        manager.agentPaneSummaries(in: workspaceID, activity: { _ in activity })
    }

    private func summary(sessionID: SessionID, notice: String? = nil, activity: AgentActivity? = nil) -> AgentPaneSummary {
        AgentPaneSummary(sessionID: sessionID, tabNumber: 1, title: "T", codingAgent: .claude, status: .running,
                         notice: notice, activity: activity, isActive: false)
    }

    private func summary(status: SessionStatus) -> AgentPaneSummary {
        AgentPaneSummary(sessionID: SessionID(), tabNumber: 1, title: "T", codingAgent: .claude, status: status,
                         notice: nil, activity: nil, isActive: false)
    }

    func testStatusCountsOrderWaitFailRunIdle() {
        let mixed = [SessionStatus.idle, .running, .idle, .failed, .waiting].map { summary(status: $0) }

        XCTAssertEqual(AgentPaneSummary.statusCounts(of: mixed), [
            .init(status: .waiting, count: 1), .init(status: .failed, count: 1),
            .init(status: .running, count: 1), .init(status: .idle, count: 2),
        ])
    }

    func testStatusCountsOmitZeroKindsAndIgnoreExited() {
        let summaries = [SessionStatus.running, .exited, .running].map { summary(status: $0) }

        XCTAssertEqual(AgentPaneSummary.statusCounts(of: summaries), [.init(status: .running, count: 2)])
    }

    func testStatusCountsOfNothingIsEmpty() {
        XCTAssertEqual(AgentPaneSummary.statusCounts(of: []), [])
    }

    func testStatusCountsDescriptionSentence() {
        let counts: [AgentPaneSummary.StatusCount] = [
            .init(status: .waiting, count: 1), .init(status: .failed, count: 1),
            .init(status: .running, count: 1), .init(status: .idle, count: 2),
        ]
        XCTAssertEqual(AgentPaneSummary.statusCountsDescription(counts),
                       "5 個 AI 窗格：1 個在等你、1 個失敗、1 個執行中、2 個閒置")
        XCTAssertEqual(AgentPaneSummary.statusCountsDescription([.init(status: .idle, count: 3)]), "3 個 AI 窗格：3 個閒置")
    }

    func testListsOnlyAgentPanesInTabOrder() throws {
        let (manager, workspaceID) = try makeManager()
        try markAsAgent(engine.createdSessions.last, .claude)
        let firstPane = try XCTUnwrap(manager.workspace(workspaceID)?.tabs[0].layout.paneIDs.first)
        manager.split(firstPane, placement: .right, in: workspaceID)
        manager.newTab(in: workspaceID)
        try markAsAgent(engine.createdSessions.last, .codex, title: "Codex")

        let result = summaries(manager, workspaceID)

        XCTAssertEqual(result.map(\.tabNumber), [1, 2])
        XCTAssertEqual(result.map(\.codingAgent), [.claude, .codex])
    }

    func testIsActiveFollowsSelectedTabAndActivePane() throws {
        let (manager, workspaceID) = try makeManager()
        try markAsAgent(engine.createdSessions.last, .claude)
        let firstPane = try XCTUnwrap(manager.workspace(workspaceID)?.tabs[0].layout.paneIDs.first)
        manager.split(firstPane, placement: .right, in: workspaceID)
        try markAsAgent(engine.createdSessions.last, .claude)
        manager.newTab(in: workspaceID)

        XCTAssertEqual(summaries(manager, workspaceID).map(\.isActive), [false, false])

        manager.selectTab(atIndex: 0, in: workspaceID)
        let secondPane = try XCTUnwrap(manager.workspace(workspaceID)?.tabs[0].layout.paneIDs.last)
        manager.setActivePane(secondPane, in: workspaceID)

        XCTAssertEqual(summaries(manager, workspaceID).map(\.isActive), [false, true])
    }

    func testTitleDropsAgentStatusGlyph() throws {
        let (manager, workspaceID) = try makeManager()
        try markAsAgent(engine.createdSessions.last, .claude, title: "◐ App 內 supervisor 測試")

        XCTAssertEqual(summaries(manager, workspaceID).first?.title, "App 內 supervisor 測試")
    }

    func testBlankTitleFallsBackToTerminal() throws {
        let (manager, workspaceID) = try makeManager()
        try markAsAgent(engine.createdSessions.last, .claude, title: "")

        XCTAssertEqual(summaries(manager, workspaceID).first?.title, "終端機")
    }

    func testGlyphOnlyTitleFallsBackToTerminal() throws {
        let (manager, workspaceID) = try makeManager()
        let session = engine.createdSessions.last
        for glyphOnly in ["✳ ", "◐", "  "] {
            try markAsAgent(session, .claude, title: glyphOnly)

            XCTAssertEqual(summaries(manager, workspaceID).first?.title, "終端機", "標題「\(glyphOnly)」")
        }
    }

    func testBlankLiveTitleUsesLastTitle() throws {
        let (manager, workspaceID) = try makeManager()
        let session = try XCTUnwrap(engine.createdSessions.last)
        manager.terminalSession(session, didChangeTitle: "✳ 整理 Inspector")
        try markAsAgent(session, .claude, title: "")

        XCTAssertEqual(summaries(manager, workspaceID).first?.title, "整理 Inspector")
    }

    func testStatusMatchesWorkspaceManager() throws {
        let (manager, workspaceID) = try makeManager()
        try markAsAgent(engine.createdSessions.last, .claude)
        let sessionID = try XCTUnwrap(summaries(manager, workspaceID).first?.sessionID)

        manager.raiseAgentAlert(.answered("好了", at: now), for: sessionID)

        let result = try XCTUnwrap(summaries(manager, workspaceID).first)
        XCTAssertEqual(result.status, .waiting)
        XCTAssertEqual(result.status, manager.status(of: sessionID, in: workspaceID))
    }

    func testNoticeText() throws {
        let (manager, workspaceID) = try makeManager()
        try markAsAgent(engine.createdSessions.last, .claude)
        let sessionID = try XCTUnwrap(summaries(manager, workspaceID).first?.sessionID)
        // 失敗提示在使用者正在看那個終端機時不會產生，所以切到另一個 Tab。
        manager.newTab(in: workspaceID)
        func notice() -> String? { summaries(manager, workspaceID).first?.notice }

        XCTAssertNil(notice())

        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: now), for: sessionID)
        XCTAssertEqual(notice(), "在等你：等你授權")

        manager.raiseAgentAlert(.failed(agentID: "a", name: "建置", reason: nil), for: sessionID)
        XCTAssertEqual(notice(), "子代理失敗：建置", "提示優先於仍在等你")

    }

    func testAnsweredNoticeText() throws {
        let (manager, workspaceID) = try makeManager()
        try markAsAgent(engine.createdSessions.last, .claude)
        let sessionID = try XCTUnwrap(summaries(manager, workspaceID).first?.sessionID)

        manager.raiseAgentAlert(.answered("好了", at: now), for: sessionID)

        XCTAssertEqual(summaries(manager, workspaceID).first?.notice, "回答完成")
    }

    func testDetail() throws {
        let sessionID = SessionID()
        let idle = AgentActivity(sessionId: "s", status: .idle, statusChangedAt: now.addingTimeInterval(-30),
                                 lastAnswer: nil, subagents: [])

        XCTAssertEqual(summary(sessionID: sessionID, notice: "回答完成", activity: idle).detail(now: now), .notice("回答完成"))
        XCTAssertEqual(summary(sessionID: sessionID, activity: idle).detail(now: now), .lastAction("閒置 30 秒"))
        XCTAssertNil(summary(sessionID: sessionID).detail(now: now))
    }

    /// 閒置時寫「閒置 N」，在忙或在等你時寫「N 前有動作」；幾秒內才動過就寫「剛剛有動作」。
    func testLastActionText() {
        let lastAction = Date(timeIntervalSince1970: 1_792_233_290)
        let soon = Date(timeIntervalSince1970: 1_792_233_291)
        let later = Date(timeIntervalSince1970: 1_792_233_320)
        XCTAssertEqual(AgentPaneSummary.lastActionText(since: lastAction, now: soon, isIdle: true), "剛剛有動作")
        XCTAssertEqual(AgentPaneSummary.lastActionText(since: lastAction, now: soon, isIdle: false), "剛剛有動作")
        XCTAssertEqual(AgentPaneSummary.lastActionText(since: lastAction, now: later, isIdle: true), "閒置 30 秒")
        XCTAssertEqual(AgentPaneSummary.lastActionText(since: lastAction, now: later, isIdle: false), "30 秒前有動作")
    }
}

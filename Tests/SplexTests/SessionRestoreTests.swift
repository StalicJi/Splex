import XCTest
@testable import Splex

/// 重新開啟 App 時自動重新啟動上次還在執行的終端機，並接回 AI CLI 的對話。使用假引擎與假的對話查詢。
@MainActor
final class SessionRestoreTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    /// false 模擬 AI CLI 在前景但讀不到它的對話（狀態檔還沒寫好，或對話還沒有內容）。
    private var locatesConversations = true

    /// 前景有 AI CLI 時回傳固定的對話 ID，模擬 CLI 狀態檔裡的紀錄。
    private func makeManager(document: WorkspaceDocument = WorkspaceDocument()) -> WorkspaceManager {
        WorkspaceManager(
            document: document,
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a", "/work/a/src"].contains($0) },
            locateConversation: { [unowned self] session in
                guard locatesConversations else { return nil }
                return session.codingAgent.map { AgentConversation(agent: $0, id: "conversation-\($0.rawValue)") }
            })
    }

    /// 模擬關閉 App 再打開：存下結束前的文件，換一個新引擎建立 manager。
    private func relaunch(_ manager: WorkspaceManager) -> WorkspaceManager {
        manager.prepareForTermination()
        let saved = manager.document
        engine = FakeTerminalEngine()
        return makeManager(document: saved)
    }

    func testRelaunchResumesAgentConversationAndRestartsPlainShell() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(pane, placement: .right, in: id)
        let claude = engine.createdSessions[0]
        claude.codingAgent = .claude
        claude.simulateWorkingDirectoryChange("/work/a/src")

        let restored = relaunch(manager)
        XCTAssertTrue(engine.createdSessions.isEmpty, "建立 manager 時還不啟動，等 App 呼叫恢復")
        restored.restoreSessionsFromLastRun()

        XCTAssertEqual(restored.runningSessionCount(in: id), 2, "兩個窗格都重新啟動")
        let resumed = try XCTUnwrap(engine.createdSessions.first { $0.configuration.command != nil })
        let expected = AgentConversation(agent: .claude, id: "conversation-claude").resumeLaunch
        XCTAssertEqual(resumed.configuration.command, expected.command)
        XCTAssertEqual(resumed.configuration.environment[AgentConversation.resumeEnvironmentKey], "conversation-claude")
        XCTAssertEqual(resumed.configuration.workingDirectory, "/work/a/src", "在 AI CLI 原本的目錄接回")
        XCTAssertEqual(engine.createdSessions.filter { $0.configuration.command == nil }.count, 1, "一般窗格開回 Shell")
        XCTAssertFalse(restored.workspace(id)?.sessions.values.contains { $0.restartsOnLaunch == true } ?? true,
                       "恢復後不再標記，下次只看這次結束時的狀態")
        XCTAssertEqual(restored.workspace(id)?.tabs.map(\.layout), manager.workspace(id)?.tabs.map(\.layout),
                       "版面與窗格不變，只有 Session 換新")
    }

    /// App 當掉或被強制結束時沒有經過 prepareForTermination：存檔裡還是執行中，也要重新啟動並接回最近記下的對話。
    func testRelaunchAfterCrashUsesConversationRecordedFromTitleChange() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = engine.createdSessions[0]
        session.codingAgent = .codex
        session.simulateTitleChange("codex")
        XCTAssertEqual(manager.workspace(id)?.sessions.values.first?.agentConversation,
                       AgentConversation(agent: .codex, id: "conversation-codex"), "標題變動時記下對話")

        let crashed = manager.document
        engine = FakeTerminalEngine()
        let restored = makeManager(document: crashed)
        restored.restoreSessionsFromLastRun()

        let resumed = try XCTUnwrap(engine.createdSessions.first)
        XCTAssertEqual(resumed.configuration.environment[AgentConversation.resumeEnvironmentKey], "conversation-codex")
    }

    func testAgentLeftBeforeQuitRestartsPlainShell() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = engine.createdSessions[0]
        session.codingAgent = .copilot
        session.simulateTitleChange("copilot")
        session.codingAgent = nil

        let restored = relaunch(manager)
        restored.restoreSessionsFromLastRun()

        XCTAssertNil(try XCTUnwrap(engine.createdSessions.first).configuration.command, "結束前已回到 Shell，不接回對話")
    }

    // MARK: - 接回中就結束

    /// 有一段 claude 對話、已重新開啟並開始接回的 App；claude 還沒上線。
    private func makeResumingManager() throws -> (manager: WorkspaceManager, session: FakeTerminalSession) {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        engine.createdSessions[0].codingAgent = .claude
        let restored = relaunch(manager)
        restored.restoreSessionsFromLastRun()
        return (restored, try XCTUnwrap(engine.createdSessions.first))
    }

    private func conversationResumedAfterRelaunch(_ manager: WorkspaceManager) throws -> String? {
        let restored = relaunch(manager)
        restored.restoreSessionsFromLastRun()
        return try XCTUnwrap(engine.createdSessions.first)
            .configuration.environment[AgentConversation.resumeEnvironmentKey]
    }

    func testQuitBeforeAgentStartsKeepsConversation() throws {
        let (manager, _) = try makeResumingManager()

        XCTAssertEqual(try conversationResumedAfterRelaunch(manager), "conversation-claude")
    }

    /// 啟動途中 shell 會改標題；這時查不到對話是因為 agent 還沒上線，App 當掉也要接得回。
    func testTitleChangeBeforeAgentStartsKeepsConversation() throws {
        let (manager, session) = try makeResumingManager()

        session.simulateTitleChange("~/a")

        XCTAssertEqual(manager.workspaces.first?.sessions.values.first?.agentConversation?.id, "conversation-claude")
    }

    /// agent 已上線，但還沒寫好自己的狀態檔。
    func testQuitBeforeAgentRegistersKeepsConversation() throws {
        let (manager, session) = try makeResumingManager()
        session.codingAgent = .claude
        locatesConversations = false

        XCTAssertEqual(try conversationResumedAfterRelaunch(manager), "conversation-claude")
    }

    /// 接回失敗（例如對話已刪除）會留在 shell：停在提示字元就不再接回。
    func testResumeThatFellBackToShellIsForgotten() throws {
        let (manager, session) = try makeResumingManager()
        session.isAtShellPrompt = true

        XCTAssertNil(try conversationResumedAfterRelaunch(manager))
    }

    /// agent 上線過又離開，即使現在在跑別的程式，也不再接回。
    func testAgentThatStartedAndLeftIsForgotten() throws {
        let (manager, session) = try makeResumingManager()
        session.codingAgent = .claude
        locatesConversations = false
        session.simulateTitleChange("claude")
        session.codingAgent = nil

        XCTAssertNil(try conversationResumedAfterRelaunch(manager))
    }

    /// 換成另一個 agent，原本那段不再接回。
    func testDifferentAgentReplacesPendingConversation() throws {
        let (manager, session) = try makeResumingManager()
        session.codingAgent = .codex
        locatesConversations = false

        XCTAssertNil(try conversationResumedAfterRelaunch(manager))
    }

    /// 接回成功之後恢復原本的規則：查不到對話（例如 /clear 之後還沒有內容）就不接回。
    func testConversationClearedAfterResumeIsForgotten() throws {
        let (manager, session) = try makeResumingManager()
        session.codingAgent = .claude
        session.simulateTitleChange("claude")
        locatesConversations = false

        XCTAssertNil(try conversationResumedAfterRelaunch(manager))
    }

    func testSessionsEndedBeforeQuitStayStopped() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        manager.terminateSessions(in: id)
        XCTAssertEqual(manager.runningSessionCount(in: id), 0)
        XCTAssertEqual(manager.workspace(id)?.tabs.count, 1, "窗格還在，只是終端機已結束")

        let restored = relaunch(manager)
        restored.restoreSessionsFromLastRun()

        XCTAssertTrue(engine.createdSessions.isEmpty, "使用者自己結束的終端機重開後維持已結束")
    }

    func testManualRestartDoesNotResumeConversation() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        engine.createdSessions[0].codingAgent = .claude
        let restored = relaunch(manager)

        let pane = try XCTUnwrap(restored.workspace(id)?.selectedTab?.activePaneID)
        restored.restartSession(in: pane, workspaceID: id)

        XCTAssertNil(try XCTUnwrap(engine.createdSessions.first).configuration.command, "按「重新啟動」是開一般 Shell")
    }
}

import XCTest
@testable import Splex

@MainActor
final class AgentSourceInjectionTests: XCTestCase {
    func testMainWindowReadsClaudeAndCodexActivityFromInjectedHome() async throws {
        let codex = try CodexHomeFixture()
        defer { codex.remove() }
        let claude = try ClaudeHomeFixture(home: codex.home)
        try claude.register(pid: 4242, sessionId: "claude-session", status: "busy")

        let directory = "/work/agent-sources"
        let start = Date(timeIntervalSince1970: 1_792_000_000)
        let rollout = try codex.addThread(id: "codex-thread", cwd: directory, createdAt: start + 1, updatedAt: start + 2)
        try codex.appendRollout(rollout, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z"),
            CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:01.000Z", lastMessage: "Codex 已完成")
        ])

        let engine = FakeTerminalEngine()
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == directory }, locateConversation: { _ in nil })
        let workspace = try manager.createWorkspace(name: "Agents", workingDirectory: directory, linkToProject: false)
        let claudePane = try XCTUnwrap(manager.workspace(workspace)?.selectedTab?.activePaneID)
        let claudeSession = try XCTUnwrap(engine.createdSessions.last)
        let codexSessionID = try XCTUnwrap(manager.split(claudePane, placement: .right, in: workspace))
        let tab = try XCTUnwrap(manager.workspace(workspace)?.selectedTab)
        let codexPane = try XCTUnwrap(tab.paneSessions.first { $0.value == codexSessionID }?.key)
        let codexSession = try XCTUnwrap(engine.createdSessions.last)
        claudeSession.codingAgent = .claude
        claudeSession.foregroundProcessID = 4242
        codexSession.codingAgent = .codex
        codexSession.foregroundProcessID = 4243

        func tabAgent(_ agentType: TaskAgent, at pane: PaneID) -> TabAgentModel {
            TabAgentModel(
                id: TabAgentID(), paneID: pane, name: agentType.rawValue, agentType: agentType,
                workingDirectory: directory, origin: TaskOrigin(workspaceID: workspace, paneID: pane, workspaceName: "Agents"),
                createdAt: start)
        }
        let claudeAgent = tabAgent(.claude, at: claudePane)
        let codexAgent = tabAgent(.codex, at: codexPane)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentSources(home: codex.home, cliPath: "/nonexistent/splex"),
            inspectProcess: { pid in
                guard pid == 4243 else { return nil }
                return AgentProcess(pid: pid, startedAt: start, workingDirectory: directory)
            },
            logRoot: TestCheckLogs.root, gitLab: issueList.gitLab, gitHub: issueList.gitHub,
            scopeResolver: issueList.scopeResolver, issueListDefaults: issueList.defaults)
        controller.window?.setFrameAutosaveName("")
        defer { controller.window?.orderOut(nil) }

        func refresh() async {
            let done = expectation(description: "讀完 agent 狀態")
            controller.refreshAgents { done.fulfill() }
            await fulfillment(of: [done], timeout: 5)
        }
        await refresh()
        XCTAssertEqual(controller.tabAgentPaneStatus(of: claudeAgent), .busy)
        XCTAssertEqual(controller.tabAgentPaneStatus(of: codexAgent), .idle)

        try claude.register(pid: 4242, sessionId: "claude-session", status: "idle", statusUpdatedAt: 1_792_000_100_000)
        await refresh()
        XCTAssertEqual(controller.tabAgentPaneStatus(of: claudeAgent), .idle)
    }

    func testForegroundConversationLookupUsesInjectedHome() throws {
        let claude = try ClaudeHomeFixture()
        defer { claude.remove() }
        let emptyHome = FileManager.default.temporaryDirectory.appending(path: "SplexEmptyConversationHome-\(UUID())")
        try FileManager.default.createDirectory(at: emptyHome, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: emptyHome) }

        let pid = ProcessInfo.processInfo.processIdentifier
        try claude.register(pid: pid, sessionId: "claude-conversation", status: "idle")
        try claude.appendTranscript(sessionId: "claude-conversation", [ClaudeHomeFixture.assistantText("測試回覆")])
        let session = FakeTerminalSession(configuration: TerminalSessionConfiguration())
        session.codingAgent = .claude
        session.foregroundProcessID = pid

        let locateConversation = WorkspaceManager.foregroundAgentConversation(home: claude.home)
        XCTAssertEqual(locateConversation(session)?.id, "claude-conversation")
        let locateInEmptyHome = WorkspaceManager.foregroundAgentConversation(home: emptyHome)
        XCTAssertNil(locateInEmptyHome(session))
    }
}

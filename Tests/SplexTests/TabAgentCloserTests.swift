import XCTest
@testable import Splex

/// `tab.close` 的規則：只能關自己開的、agent 停下來才關、只關 agent 那一格（Tab agent CLI spec 4.8）。
@MainActor
final class TabAgentCloserTests: XCTestCase {
    private static let now = Date(timeIntervalSince1970: 1_792_670_400)

    private var engine = FakeTerminalEngine()
    private var paneStatus = AgentPaneStatus.idle
    /// 覆寫終端機狀態（例如響鈴時的 WAIT）；nil 時照 `WorkspaceManager` 的判斷。
    private var sessionStatus: SessionStatus?
    /// Tab agent 的建立時間；預設夠久，`idle` 立刻算停下來。
    private var createdAt = now.addingTimeInterval(-3600)
    private var manager: WorkspaceManager!
    private var launcher: TabAgentLauncher!
    private var closer: TabAgentCloser!
    private var workspace = WorkspaceID()
    private var opener = PaneID()

    override func setUp() async throws {
        manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/a" }, locateConversation: { _ in nil })
        workspace = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        opener = try XCTUnwrap(manager.workspace(workspace)?.selectedTab?.activePaneID)
        launcher = TabAgentLauncher(
            workspaces: manager, inspectProcess: { _ in nil }, now: { [unowned self] in createdAt })
        let state = AgentStopState(
            agentPaneStatus: { _ in .none }, workspaceStatus: { _ in nil },
            tabPaneStatus: { [unowned self] _ in paneStatus },
            tabSessionStatus: { [unowned self] tab in
                sessionStatus ?? manager.location(ofTabAgent: tab).map { manager.status(of: $0.sessionID, in: $0.workspaceID) }
            },
            now: { Self.now })
        closer = TabAgentCloser(workspaces: manager, agentState: state)
    }

    private func launch(by pane: PaneID? = nil) throws -> TabAgentModel {
        let origin = TaskOrigin(workspaceID: workspace, paneID: pane ?? opener, workspaceName: "A")
        let request = TabAgentRequest(name: "review", prompt: "看一下", agentType: .claude, workingDirectory: "/work/a")
        return try launcher.launch(request, by: origin)
    }

    private func fakeSession(of tab: TabAgentModel) throws -> FakeTerminalSession {
        let location = try XCTUnwrap(manager.location(ofTabAgent: tab))
        return try XCTUnwrap(manager.liveSession(location.sessionID) as? FakeTerminalSession)
    }

    private func assertNotStopped(
        _ tab: TabAgentModel, agent: String, reasonContains text: String? = nil, _ message: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try closer.close(tab, by: opener), message, file: file, line: line) { error in
            guard case TabAgentCloseError.agentNotStopped(let actual, let reason) = error else {
                return XCTFail("應該是 agentNotStopped：\(error)", file: file, line: line)
            }
            XCTAssertEqual(actual, agent, file: file, line: line)
            if let text { XCTAssertTrue(reason?.contains(text) == true, reason ?? "nil", file: file, line: line) }
        }
        XCTAssertEqual(manager.tabAgents, [tab], "被拒時紀錄與 Tab 都留著", file: file, line: line)
    }

    func testClosesIdleTabAndReleasesSlot() throws {
        let tab = try launch()
        let session = try fakeSession(of: tab)
        let selected = manager.workspace(workspace)?.selectedTabID

        try closer.close(tab, by: opener)

        XCTAssertEqual(manager.tabAgents, [], "名額釋出")
        XCTAssertEqual(manager.workspace(workspace)?.tabs.count, 1)
        XCTAssertEqual(manager.workspace(workspace)?.selectedTabID, selected, "使用者正在看的 Tab 不變")
        XCTAssertTrue(session.isClosed)
    }

    func testRejectsTabOpenedByAnotherTerminal() throws {
        let other = PaneID()
        let tab = try launch(by: other)

        XCTAssertThrowsError(try closer.close(tab, by: opener)) { error in
            XCTAssertEqual(error as? TabAgentCloseError, .notOpener)
        }

        XCTAssertEqual(manager.tabAgents, [tab])
    }

    func testTabAgentCannotCloseItself() throws {
        let tab = try launch()

        XCTAssertThrowsError(try closer.close(tab, by: tab.paneID)) { error in
            XCTAssertEqual(error as? TabAgentCloseError, .notOpener)
        }
    }

    func testRejectsBusyWaitingAndUnknown() throws {
        let tab = try launch()

        paneStatus = .busy
        assertNotStopped(tab, agent: "running")
        paneStatus = .waiting("等你授權")
        assertNotStopped(tab, agent: "waiting", reasonContains: "等你授權")
        paneStatus = .unknown
        assertNotStopped(tab, agent: "unknown")
    }

    func testRejectsIdleRightAfterLaunch() throws {
        createdAt = Self.now
        let tab = try launch()

        assertNotStopped(tab, agent: "idle", reasonContains: "剛啟動", "描述可能還沒送出")
    }

    func testRejectsOtherProgramInForeground() throws {
        let tab = try launch()
        paneStatus = .none

        assertNotStopped(tab, agent: "starting")
    }

    func testClosesExitedTabAtPrompt() throws {
        let tab = try launch()
        paneStatus = .none
        try fakeSession(of: tab).isAtShellPrompt = true

        try closer.close(tab, by: opener)

        XCTAssertEqual(manager.tabAgents, [])
    }

    /// 響鈴時終端機狀態是 WAIT 而不是 RUN，`AgentStopState` 會把還在跑的程式算成 `exited`。
    func testRejectsExitedTabWhoseForegroundProgramRangTheBell() throws {
        let tab = try launch()
        paneStatus = .none
        sessionStatus = .waiting

        assertNotStopped(tab, agent: "exited", reasonContains: "還有別的程式")
    }

    func testRejectsExitedTabWithBackgroundJob() throws {
        let tab = try launch()
        paneStatus = .none
        let session = try fakeSession(of: tab)
        session.isAtShellPrompt = true
        session.hasOtherProcessesOnTerminal = true

        assertNotStopped(tab, agent: "exited", reasonContains: "還有別的程式")
    }

    func testKeepsPanesTheUserSplitOff() throws {
        let tab = try launch()
        let agentSession = try fakeSession(of: tab)
        manager.split(tab.paneID, placement: .right, in: workspace)
        let userSession = try XCTUnwrap(engine.createdSessions.last)

        try closer.close(tab, by: opener)

        XCTAssertEqual(manager.workspace(workspace)?.tabs.count, 2, "Tab 裡還有使用者的窗格，所以留著")
        XCTAssertTrue(agentSession.isClosed)
        XCTAssertFalse(userSession.isClosed)
        XCTAssertEqual(manager.tabAgents, [])
    }
}

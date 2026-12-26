import XCTest
@testable import Splex

/// 長指令結束提示：背景窗格的長指令結束時提出「需要注意」，走既有的 `raiseAttention` 流程。
@MainActor
final class CommandFinishAttentionTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var appIsActive = true
    private var rule = CommandFinishRule.default

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a", "/work/b"].contains($0) },
            isAppActive: { [unowned self] in self.appIsActive },
            commandFinishRule: { [unowned self] in self.rule }, locateConversation: { _ in nil })
    }

    private func createWorkspace(_ name: String, in manager: WorkspaceManager) throws -> WorkspaceID {
        try manager.createWorkspace(
            name: name, workingDirectory: "/work/\(name.lowercased())", linkToProject: false)
    }

    /// 建立 A、B 兩個 Workspace，B 為目前選取的 Workspace，回傳在背景執行的 A 的終端機。
    private func makeBackgroundSession(
        in manager: WorkspaceManager
    ) throws -> (background: WorkspaceID, selected: WorkspaceID, session: FakeTerminalSession) {
        let a = try createWorkspace("A", in: manager)
        let session = try XCTUnwrap(engine.createdSessions.last)
        let b = try createWorkspace("B", in: manager)
        return (a, b, session)
    }

    private func sessionID(of workspaceID: WorkspaceID, in manager: WorkspaceManager) throws -> SessionID {
        try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.paneSessions.values.first)
    }

    /// 模擬一個長指令：前景出現指令（定期比對記下 argv）、回到 Shell、再收到結束事件。
    private func finishLongCommand(
        _ session: FakeTerminalSession,
        arguments: [String],
        exitCode: Int?,
        duration: TimeInterval = 12,
        in manager: WorkspaceManager
    ) {
        session.foregroundArguments = arguments
        manager.refreshStatuses()
        session.foregroundArguments = ["-zsh"]
        session.simulateCommandFinished(exitCode: exitCode, duration: duration)
    }

    func testBackgroundFailureRaisesFailNoticeWithCommandName() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        let id = try sessionID(of: a, in: manager)

        finishLongCommand(session, arguments: ["sh", "-c", "sleep 12; exit 2"], exitCode: 2, in: manager)

        XCTAssertEqual(
            manager.latestAttention(in: a)?.reason.summary, "指令失敗（結束碼 2，12 秒）：sh -c sleep 12; exit 2")
        XCTAssertEqual(manager.status(of: id, in: a), .failed)
        XCTAssertEqual(manager.status(ofWorkspace: a), .failed)
    }

    func testBackgroundSuccessRaisesWait() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        let id = try sessionID(of: a, in: manager)

        finishLongCommand(session, arguments: ["make", "build"], exitCode: 0, in: manager)

        XCTAssertEqual(manager.status(of: id, in: a), .waiting)
        XCTAssertTrue(try XCTUnwrap(manager.latestAttention(in: a)?.reason.summary).hasPrefix("指令完成（12 秒）"))
    }

    func testViewedPaneDoesNotRaise() throws {
        let manager = makeManager()
        let b = try createWorkspace("B", in: manager)
        let session = try XCTUnwrap(engine.createdSessions.last)

        finishLongCommand(session, arguments: ["make"], exitCode: 0, in: manager)

        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertNil(manager.latestAttention(in: b))
    }

    func testViewedPaneRaisesWhenAppInactive() throws {
        let manager = makeManager()
        let b = try createWorkspace("B", in: manager)
        let session = try XCTUnwrap(engine.createdSessions.last)
        var raised: [AttentionNotice] = []
        manager.onAttentionRaised = { raised.append($0) }
        appIsActive = false

        finishLongCommand(session, arguments: ["make"], exitCode: 0, in: manager)

        XCTAssertNotNil(manager.latestAttention(in: b))
        XCTAssertEqual(raised.count, 1)
    }

    func testCoveredActivePaneRaises() throws {
        let manager = makeManager()
        let b = try createWorkspace("B", in: manager)
        let session = try XCTUnwrap(engine.createdSessions.last)
        manager.isTerminalCovered = { true }

        finishLongCommand(session, arguments: ["make"], exitCode: 0, in: manager)

        XCTAssertNotNil(manager.latestAttention(in: b))
    }

    func testSeeingPaneClearsNotice() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        finishLongCommand(session, arguments: ["make"], exitCode: 0, in: manager)
        XCTAssertEqual(manager.attentionCount, 1)

        manager.selectWorkspace(a)

        XCTAssertEqual(manager.attentionCount, 0)
    }

    func testTypingInPaneClearsNotice() throws {
        let manager = makeManager()
        let (_, _, session) = try makeBackgroundSession(in: manager)
        finishLongCommand(session, arguments: ["make"], exitCode: 0, in: manager)
        XCTAssertEqual(manager.attentionCount, 1)

        session.simulateUserInput()

        XCTAssertEqual(manager.attentionCount, 0)
    }

    func testCommandNoticeReplacesBellInSamePane() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        session.simulateAttention(.bell)

        finishLongCommand(session, arguments: ["make"], exitCode: 0, in: manager)

        XCTAssertEqual(manager.attentionCount, 1)
        guard case .command = manager.latestAttention(in: a)?.reason else {
            return XCTFail("同一窗格的響鈴應被長指令提示取代")
        }
    }

    func testAnsweredAgentKeepsRowWaitWhileNewestNoticeIsFailure() throws {
        let manager = makeManager()
        let (a, _, _) = try makeBackgroundSession(in: manager)
        let b = try XCTUnwrap(manager.selectedWorkspace?.id)
        manager.selectWorkspace(a)
        manager.newTab(in: a)
        let second = try XCTUnwrap(engine.createdSessions.last)
        manager.selectWorkspace(b)
        let firstID = try XCTUnwrap(
            manager.workspace(a)?.tabs.first?.paneSessions.values.first)
        XCTAssertTrue(manager.raiseAgentAlert(.answered("好了", at: Date()), for: firstID))

        finishLongCommand(second, arguments: ["make"], exitCode: 2, in: manager)

        XCTAssertEqual(manager.status(ofWorkspace: a), .waiting)
        XCTAssertTrue(try XCTUnwrap(manager.latestAttention(in: a)?.reason.summary).hasPrefix("指令失敗"))
    }

    func testEventAfterPaneClosedIsIgnored() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        let pane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        session.foregroundArguments = ["make"]
        manager.refreshStatuses()

        manager.closePane(pane, in: a)
        session.simulateCommandFinished(exitCode: 0, duration: 12)

        XCTAssertEqual(manager.attentionCount, 0)
    }

    func testDisabledRuleDoesNotRaise() throws {
        let manager = makeManager()
        let (_, _, session) = try makeBackgroundSession(in: manager)
        rule = CommandFinishRule(isEnabled: false, minimumDuration: 10)

        finishLongCommand(session, arguments: ["make"], exitCode: 0, in: manager)

        XCTAssertEqual(manager.attentionCount, 0)
    }

    func testSecondCommandInSamePaneReplacesFirstNotice() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)

        finishLongCommand(session, arguments: ["make"], exitCode: 0, in: manager)
        finishLongCommand(session, arguments: ["npm", "test"], exitCode: 1, in: manager)

        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(
            manager.latestAttention(in: a)?.reason.summary, "指令失敗（結束碼 1，12 秒）：npm test")
    }

    func testRuleIsReadWhenCommandFinishes() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        rule = CommandFinishRule(isEnabled: false, minimumDuration: 10)
        session.foregroundArguments = ["make"]
        manager.refreshStatuses()
        session.foregroundArguments = ["-zsh"]
        rule = .default

        session.simulateCommandFinished(exitCode: 0, duration: 12)

        XCTAssertNotNil(manager.latestAttention(in: a))
    }
}

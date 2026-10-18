import XCTest
@testable import Splex

/// 「需要注意」提示的規則：哪些終端機事件會被標示、何時清除、⌘⇧U 的跳轉順序。
@MainActor
final class WorkspaceAttentionTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var appIsActive = true
    private var changes: [WorkspaceChange] = []

    private func makeManager() -> WorkspaceManager {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a", "/work/b", "/work/c"].contains($0) },
            isAppActive: { [unowned self] in self.appIsActive })
        manager.onChange = { [unowned self] in self.changes.append($0) }
        return manager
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
        XCTAssertEqual(manager.selectedWorkspace?.id, b)
        return (a, b, session)
    }

    // MARK: - 標示

    func testAttentionFromBackgroundWorkspaceIsMarkedOnWorkspaceAndTab() throws {
        let manager = makeManager()
        let (a, b, session) = try makeBackgroundSession(in: manager)
        let notification = TerminalAttention.notification(title: "Claude Code", body: "等待你的回覆")

        XCTAssertTrue(session.simulateAttention(notification))

        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(manager.latestAttention(in: a)?.reason, .terminal(notification))
        let tabA = try XCTUnwrap(manager.workspace(a)?.selectedTab?.id)
        XCTAssertTrue(manager.tabNeedsAttention(tabA, in: a))
        XCTAssertNil(manager.latestAttention(in: b))
        XCTAssertTrue(changes.contains(.attention), "提示改變時要通知 UI 更新")
    }

    /// 有新提示時通知訂閱者（系統通知用）；同一個終端機的提示內容沒變（例如連續響鈴）不重複。
    func testAttentionRaisedCallbackFiresOncePerNewNotice() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        var raised: [AttentionNotice] = []
        manager.onAttentionRaised = { raised.append($0) }

        session.simulateAttention(.bell)
        session.simulateAttention(.bell)
        XCTAssertEqual(raised.map(\.reason), [.terminal(.bell)], "連續響鈴只通知一次")

        let notification = TerminalAttention.notification(title: "Claude Code", body: "等待你的回覆")
        session.simulateAttention(notification)
        XCTAssertEqual(raised.map(\.reason), [.terminal(.bell), .terminal(notification)], "內容不同時再通知")
        XCTAssertEqual(raised.last?.workspaceID, a)
    }

    /// 通知列表依新到舊排列；點其中一筆切到那個終端機並清除它的提示。
    func testRevealSessionSelectsTerminalAndClearsItsNotice() throws {
        let manager = makeManager()
        let (a, b, sessionA) = try makeBackgroundSession(in: manager)
        let sessionB = try XCTUnwrap(engine.createdSessions.last)
        _ = try createWorkspace("C", in: manager)
        sessionA.simulateAttention(.bell)
        sessionB.simulateAttention(.bell)
        XCTAssertEqual(manager.attentionNotices.map(\.workspaceID), [b, a], "新的在前")
        let noticeA = try XCTUnwrap(manager.attentionNotices.last)

        XCTAssertTrue(manager.revealSession(noticeA.sessionID))
        XCTAssertEqual(manager.selectedWorkspace?.id, a)
        XCTAssertEqual(manager.attentionNotices.map(\.workspaceID), [b], "看過的提示清除")
        XCTAssertFalse(manager.revealSession(SessionID()), "找不到終端機時不動作")
    }

    /// 終端機搬到別的 Workspace 時，還沒看到的提示跟著改歸屬，Sidebar 標在新的 Workspace 上。
    func testTransferMovesPendingAttentionToTargetWorkspace() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        let c = try createWorkspace("C", in: manager)
        XCTAssertTrue(session.simulateAttention(.bell))
        let tab = try XCTUnwrap(manager.workspace(a)?.selectedTab?.id)

        appIsActive = false
        XCTAssertTrue(manager.transfer(.tab(tab), to: c))

        XCTAssertNil(manager.latestAttention(in: a))
        XCTAssertEqual(manager.latestAttention(in: c)?.reason, .terminal(.bell))
        XCTAssertEqual(manager.attentionCount, 1)
    }

    func testAttentionFromVisibleActivePaneIsIgnoredWhileAppIsActive() throws {
        let manager = makeManager()
        let id = try createWorkspace("A", in: manager)
        let session = try XCTUnwrap(engine.createdSessions.first)

        XCTAssertFalse(session.simulateAttention(.bell), "正在看的終端機響鈴只發出提示音，不標示")
        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertNil(manager.latestAttention(in: id))
    }

    func testVisiblePaneIsMarkedWhileAppIsInactiveAndClearedOnActivation() throws {
        let manager = makeManager()
        let id = try createWorkspace("A", in: manager)
        let session = try XCTUnwrap(engine.createdSessions.first)
        appIsActive = false

        XCTAssertTrue(session.simulateAttention(.bell), "Splex 在背景時，使用者沒有在看任何終端機")
        XCTAssertNotNil(manager.latestAttention(in: id))

        appIsActive = true
        manager.appDidBecomeActive()

        XCTAssertEqual(manager.attentionCount, 0, "回到 Splex 時，正在顯示的作用中窗格視為已看到")
    }

    func testRepeatedAttentionKeepsOneEntryWithLatestMessage() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)

        session.simulateAttention(.notification(title: "Claude Code", body: "第一則"))
        session.simulateAttention(.notification(title: "Claude Code", body: "第二則"))

        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(manager.latestAttention(in: a)?.reason.summary, "第二則")
    }

    func testAttentionSummaryFallsBackToTitleThenBellText() {
        XCTAssertEqual(TerminalAttention.notification(title: "Claude Code", body: "完成").summary, "完成")
        XCTAssertEqual(TerminalAttention.notification(title: "Claude Code", body: "").summary, "Claude Code")
        XCTAssertEqual(TerminalAttention.bell.summary, "終端機響鈴")
    }

    // MARK: - 清除

    func testFocusingTerminalClearsAttention() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        session.simulateAttention(.bell)

        session.simulateFocus()

        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertNil(manager.latestAttention(in: a))
    }

    func testSelectingWorkspaceClearsOnlyItsVisibleActivePane() throws {
        let manager = makeManager()
        let a = try createWorkspace("A", in: manager)
        let firstPane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        manager.split(firstPane, placement: .right, in: a)
        manager.setActivePane(firstPane, in: a)
        let secondPane = try XCTUnwrap(
            manager.workspace(a)?.selectedTab?.layout.paneIDs.first { $0 != firstPane })
        let paneSessions = engine.createdSessions
        _ = try createWorkspace("B", in: manager)
        paneSessions.forEach { $0.simulateAttention(.bell) }
        XCTAssertEqual(manager.attentionCount, 2)

        manager.selectWorkspace(a)

        XCTAssertEqual(manager.attentionCount, 1, "只有正在顯示的作用中窗格算已看到")
        XCTAssertEqual(manager.latestAttention(in: a)?.sessionID, manager.sessionID(for: secondPane, in: a))
    }

    func testTerminatingSessionsRemovesAttention() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        session.simulateAttention(.bell)

        manager.terminateSessions(in: a)

        XCTAssertEqual(manager.attentionCount, 0)
    }

    func testShellExitRemovesAttention() throws {
        let manager = makeManager()
        let (_, _, session) = try makeBackgroundSession(in: manager)
        session.simulateAttention(.bell)

        session.simulateProcessExit()

        XCTAssertEqual(manager.attentionCount, 0)
    }

    // MARK: - 跳轉（⌘⇧U）

    func testJumpVisitsNewestAttentionFirst() throws {
        let manager = makeManager()
        let a = try createWorkspace("A", in: manager)
        let sessionA = try XCTUnwrap(engine.createdSessions.last)
        let b = try createWorkspace("B", in: manager)
        let sessionB = try XCTUnwrap(engine.createdSessions.last)
        _ = try createWorkspace("C", in: manager)
        sessionA.simulateAttention(.bell)
        sessionB.simulateAttention(.bell)

        XCTAssertTrue(manager.jumpToLatestAttention())
        XCTAssertEqual(manager.selectedWorkspace?.id, b)
        XCTAssertEqual(manager.attentionCount, 1)

        XCTAssertTrue(manager.jumpToLatestAttention())
        XCTAssertEqual(manager.selectedWorkspace?.id, a)
        XCTAssertEqual(manager.attentionCount, 0)

        XCTAssertFalse(manager.jumpToLatestAttention(), "沒有需要注意的終端機時不做任何事")
        XCTAssertEqual(manager.selectedWorkspace?.id, a)
    }

    func testJumpSelectsTabAndPaneOfAttention() throws {
        let manager = makeManager()
        let a = try createWorkspace("A", in: manager)
        let firstTab = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        let firstSession = try XCTUnwrap(engine.createdSessions.last)
        manager.newTab(in: a)
        XCTAssertNotEqual(manager.workspace(a)?.selectedTabID, firstTab.id)
        firstSession.simulateAttention(.bell)

        XCTAssertTrue(manager.jumpToLatestAttention())

        XCTAssertEqual(manager.workspace(a)?.selectedTabID, firstTab.id)
        XCTAssertEqual(manager.workspace(a)?.selectedTab?.activePaneID, firstTab.activePaneID)
        XCTAssertEqual(manager.attentionCount, 0)
    }
}

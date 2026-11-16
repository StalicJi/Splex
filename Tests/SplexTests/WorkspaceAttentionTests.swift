import XCTest
@testable import Splex

/// 「需要注意」提示的規則：哪些終端機事件會被標示、何時清除、⌘⇧U 的跳轉順序。
@MainActor
final class WorkspaceAttentionTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var appIsActive = true
    private var changes: [WorkspaceChange] = []
    /// 每次讀時間就往後 1 秒，造訪先後才分得出來。
    private var clockTicks: TimeInterval = 0

    private func makeManager() -> WorkspaceManager {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a", "/work/b", "/work/c", "/work/d"].contains($0) },
            isAppActive: { [unowned self] in self.appIsActive },
            now: { [unowned self] in
                self.clockTicks += 1
                return Date(timeIntervalSince1970: self.clockTicks)
            })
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

    /// Claude Code 自己送的桌面通知（閒置、等授權）和 `AgentMonitor` 讀登記檔的提示重複，而且不會隨新一輪撤掉，
    /// 被放大窗格蓋住時會一直卡在 WAIT，所以 claude 窗格的通知不標示；響鈴與其他程式的通知照舊。
    func testNotificationFromClaudePaneIsIgnored() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        session.codingAgent = .claude

        XCTAssertFalse(session.simulateAttention(
            .notification(title: "Claude Code", body: "Claude is waiting for your input")))
        XCTAssertNil(manager.latestAttention(in: a), "claude 窗格的通知交給 AgentMonitor，不重複標示")

        XCTAssertTrue(session.simulateAttention(.bell), "claude 窗格的響鈴仍要標示")
        XCTAssertEqual(manager.latestAttention(in: a)?.reason, .terminal(.bell))
    }

    func testNotificationFromOtherProgramIsStillMarked() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        session.codingAgent = .codex
        let notification = TerminalAttention.notification(title: "Codex", body: "完成")

        XCTAssertTrue(session.simulateAttention(notification))
        XCTAssertEqual(manager.latestAttention(in: a)?.reason, .terminal(notification))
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

    // MARK: - claude 仍在等你

    /// 背景 Workspace A 的 claude 在等授權：有一筆還沒看的等待提示，也記下「仍在等」。
    private func makeWaitingClaude(
        in manager: WorkspaceManager
    ) throws -> (background: WorkspaceID, selected: WorkspaceID, sessionID: SessionID) {
        let (a, b, _) = try makeBackgroundSession(in: manager)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: sessionID))
        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date(timeIntervalSince1970: 100)), for: sessionID)
        return (a, b, sessionID)
    }

    func testAgentWaitingKeepsWaitStatusAfterNoticeIsSeen() throws {
        let manager = makeManager()
        let (a, _, sessionID) = try makeWaitingClaude(in: manager)

        XCTAssertTrue(manager.revealSession(sessionID))

        XCTAssertEqual(manager.attentionCount, 0, "看過的提示不再計入")
        XCTAssertEqual(manager.status(of: sessionID, in: a), .waiting, "claude 還在等，維持 WAIT")
        XCTAssertEqual(manager.status(ofWorkspace: a), .waiting)
        XCTAssertEqual(manager.stillWaiting(in: a), AgentWaiting(text: "等你授權", since: Date(timeIntervalSince1970: 100)))
    }

    // MARK: - Sidebar 第二行

    /// Workspace A 分成兩個窗格，第二個窗格跑 claude（標題「✳ Test-M」）；回傳第二個窗格，B 為目前選取。
    private func makeSplitWorkspace(
        in manager: WorkspaceManager
    ) throws -> (workspace: WorkspaceID, claudeSession: FakeTerminalSession, claudeSessionID: SessionID) {
        let a = try createWorkspace("A", in: manager)
        let firstPane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        manager.split(firstPane, placement: .right, in: a)
        let secondPane = try XCTUnwrap(
            manager.workspace(a)?.selectedTab?.layout.paneIDs.first { $0 != firstPane })
        let claudeSession = try XCTUnwrap(engine.createdSessions.last)
        claudeSession.codingAgent = .claude
        claudeSession.title = "✳ Test-M"
        let claudeSessionID = try XCTUnwrap(manager.sessionID(for: secondPane, in: a))
        _ = try createWorkspace("B", in: manager)
        return (a, claudeSession, claudeSessionID)
    }

    func testAttentionLineOmitsPaneNameWhenWorkspaceHasOnePane() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        session.simulateAttention(.bell)

        XCTAssertEqual(manager.attentionLine(in: a), "終端機響鈴", "只有一個窗格時不必標是哪個")
    }

    /// 有好幾個窗格時要分得出是哪個在等，被放大窗格蓋住的窗格也一樣；窗格名稱拿掉 AI CLI 的狀態符號。
    func testAttentionLineNamesPaneWhenWorkspaceHasSeveralPanes() throws {
        let manager = makeManager()
        let (a, claudeSession, _) = try makeSplitWorkspace(in: manager)

        claudeSession.simulateAttention(.bell)

        XCTAssertEqual(manager.attentionLine(in: a), "Test-M · 終端機響鈴")
    }

    func testAttentionLineNamesStillWaitingPane() throws {
        let manager = makeManager()
        let (a, _, claudeSessionID) = try makeSplitWorkspace(in: manager)
        manager.raiseAgentAlert(.waiting("等你授權"), for: claudeSessionID)
        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date(timeIntervalSince1970: 100)), for: claudeSessionID)
        XCTAssertTrue(manager.revealSession(claudeSessionID))

        XCTAssertEqual(manager.attentionLine(in: a), "Test-M · 在等你：等你授權", "看過提示但 claude 還在等")
    }

    func testAttentionLineIsNilWithoutNotice() throws {
        let manager = makeManager()
        let (a, _, _) = try makeSplitWorkspace(in: manager)

        XCTAssertNil(manager.attentionLine(in: a))
    }

    func testStillWaitingSkipsSessionsWithUnseenNotice() throws {
        let manager = makeManager()
        let (a, _, sessionID) = try makeWaitingClaude(in: manager)

        XCTAssertNil(manager.stillWaiting(in: a), "還有沒看的提示時，第二行先顯示提示")
        XCTAssertEqual(manager.agentWaiting(for: sessionID)?.text, "等你授權")
    }

    func testSettingSameAgentWaitingSendsNoChange() throws {
        let manager = makeManager()
        let (_, _, sessionID) = try makeWaitingClaude(in: manager)
        changes.removeAll()

        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date(timeIntervalSince1970: 100)), for: sessionID)
        XCTAssertFalse(changes.contains(.attention), "沒有變動不通知")

        manager.setAgentWaiting(nil, for: sessionID)
        XCTAssertTrue(changes.contains(.attention))
        XCTAssertNil(manager.agentWaiting(for: sessionID))
    }

    func testWaitingOutranksFailedNotice() throws {
        let manager = makeManager()
        let (a, _, _) = try makeBackgroundSession(in: manager)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        XCTAssertTrue(manager.raiseAgentAlert(.failed(agentID: "a1", name: "建置", reason: nil), for: sessionID))
        XCTAssertEqual(manager.status(of: sessionID, in: a), .failed)

        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: sessionID)

        XCTAssertEqual(manager.status(of: sessionID, in: a), .waiting)
    }

    func testAgentWaitingClearsWhenSessionEnds() throws {
        let manager = makeManager()
        let (a, _, sessionID) = try makeWaitingClaude(in: manager)

        manager.terminateSessions(in: a)

        XCTAssertEqual(manager.status(of: sessionID, in: a), .exited)
        XCTAssertNil(manager.agentWaiting(for: sessionID))
        XCTAssertNil(manager.stillWaiting(in: a))
    }

    func testLaunchFailedSessionIsNotCounted() throws {
        let manager = makeManager()
        engine.failNextSession = true
        let a = try createWorkspace("A", in: manager)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        _ = try createWorkspace("B", in: manager)

        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: sessionID)

        XCTAssertEqual(manager.status(of: sessionID, in: a), .failed)
        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertNil(manager.agentWaiting(for: sessionID), "程序不在就不算在等")
    }

    /// Review Focus 3：仍在等的終端機拖到別的 Workspace，到了那裡仍是 WAIT。
    func testTransferredWaitingSessionStaysWaiting() throws {
        let manager = makeManager()
        let (a, _, sessionID) = try makeWaitingClaude(in: manager)
        let c = try createWorkspace("C", in: manager)
        let tab = try XCTUnwrap(manager.workspace(a)?.selectedTab?.id)

        XCTAssertTrue(manager.transfer(.tab(tab), to: c))

        XCTAssertEqual(manager.attentionCount, 0, "搬過去後選取並顯示它，提示算看過")
        XCTAssertEqual(manager.status(ofWorkspace: c), .waiting)
        XCTAssertEqual(manager.stillWaiting(in: c)?.text, "等你授權")
        XCTAssertNil(manager.stillWaiting(in: a))
        XCTAssertEqual(manager.status(of: sessionID, in: c), .waiting)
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

    /// spec C4：先跑沒看過的提示，再依上次造訪由舊到新繞「仍在等」的 claude，跳過目前畫面上的那一個。
    func testJumpRotatesThroughStillWaitingAgents() throws {
        let manager = makeManager()
        let (s1, s2, s3, d) = try makeFourWorkspaces(in: manager)
        XCTAssertTrue(manager.revealSession(s1), "s1 較早造訪")
        XCTAssertTrue(manager.revealSession(s3))
        manager.selectWorkspace(d)
        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: s1)
        manager.setAgentWaiting(AgentWaiting(text: "等你回覆", since: Date()), for: s3)
        XCTAssertTrue(try XCTUnwrap(fakeSession(s2, in: manager)).simulateAttention(.bell))
        XCTAssertEqual(manager.stillWaitingSessions, [s1, s3])

        var visited: [SessionID?] = []
        for _ in 0..<4 {
            XCTAssertTrue(manager.jumpToLatestAttention())
            visited.append(displayedSession(in: manager))
        }
        XCTAssertEqual(visited, [s2, s1, s3, s1], "新提示在前，之後最久沒去看的在前，目前畫面上的跳過")

        manager.setAgentWaiting(nil, for: s1)
        manager.setAgentWaiting(nil, for: s3)
        XCTAssertNil(manager.nextAttentionTarget())
        XCTAssertFalse(manager.jumpToLatestAttention(), "都不再等時不做任何事")
    }

    func testJumpSkipsCurrentlyDisplayedSession() throws {
        let manager = makeManager()
        let a = try createWorkspace("A", in: manager)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: sessionID)

        XCTAssertEqual(manager.stillWaitingSessions, [sessionID])
        XCTAssertNil(manager.nextAttentionTarget(), "只有畫面上的那一個在等時沒有下一個")
        XCTAssertFalse(manager.jumpToLatestAttention())
    }

    /// Review Focus 2：直接點進終端機也算去看過，⇧⌘U 改去另一個比較久沒看的。
    func testFocusingTerminalCountsAsVisit() throws {
        let manager = makeManager()
        let (s1, _, s3, d) = try makeFourWorkspaces(in: manager)
        XCTAssertTrue(manager.revealSession(s1))
        XCTAssertTrue(manager.revealSession(s3))
        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: s1)
        manager.setAgentWaiting(AgentWaiting(text: "等你回覆", since: Date()), for: s3)

        try XCTUnwrap(fakeSession(s1, in: manager)).simulateFocus()
        manager.selectWorkspace(d)

        XCTAssertEqual(manager.stillWaitingSessions, [s3, s1])
        XCTAssertEqual(manager.nextAttentionTarget(), s3)
    }

    // MARK: - 回答完成（The Answered Rule）

    /// 正在看的窗格回答完成也是 WAIT，但不發系統通知；看到就算處理的提示（例如等你授權）照舊不提出。
    func testAnsweredOnViewedPaneShowsWaitWithoutSystemNotification() throws {
        let manager = makeManager()
        let a = try createWorkspace("A", in: manager)
        let sessionID = try XCTUnwrap(displayedSession(in: manager))
        var raised: [AttentionNotice] = []
        manager.onAttentionRaised = { raised.append($0) }

        XCTAssertFalse(manager.raiseAgentAlert(.waiting("等你授權"), for: sessionID))
        XCTAssertTrue(manager.raiseAgentAlert(.answered("好了", at: Date()), for: sessionID))

        XCTAssertEqual(manager.status(of: sessionID, in: a), .waiting)
        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertTrue(raised.isEmpty, "正在看，不發系統通知")
    }

    /// 背景的回答完成照常發系統通知。
    func testAnsweredInBackgroundSendsSystemNotification() throws {
        let manager = makeManager()
        let (a, _, _) = try makeBackgroundSession(in: manager)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        var raised: [AttentionNotice] = []
        manager.onAttentionRaised = { raised.append($0) }

        let answeredAt = Date()

        XCTAssertTrue(manager.raiseAgentAlert(.answered("好了", at: answeredAt), for: sessionID))

        XCTAssertEqual(raised.map(\.reason), [.agent(.answered("好了", at: answeredAt))])
    }

    /// 看到（⇧⌘U 跳過去、點進窗格、回到 App）都只算看到，不清掉回答完成。
    func testSeeingTerminalKeepsAnsweredNotice() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        XCTAssertTrue(manager.raiseAgentAlert(.answered("好了", at: Date()), for: sessionID))

        XCTAssertTrue(manager.revealSession(sessionID))
        session.simulateFocus()
        manager.appDidBecomeActive()

        XCTAssertEqual(displayedSession(in: manager), sessionID, "前提：正在看這個窗格")
        XCTAssertEqual(manager.attentionCount, 1, "看到不算回應")
        XCTAssertEqual(manager.status(of: sessionID, in: a), .waiting)
    }

    /// 在窗格裡輸入就是回應了，回答完成清掉。
    func testUserInputClearsAnsweredNotice() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        XCTAssertTrue(manager.raiseAgentAlert(.answered("好了", at: Date()), for: sessionID))
        XCTAssertTrue(manager.revealSession(sessionID))
        changes.removeAll()

        session.simulateUserInput()

        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertTrue(changes.contains(.attention))
        XCTAssertNotEqual(manager.status(of: sessionID, in: a), .waiting)
    }

    /// 在別的窗格輸入不影響這個窗格的回答完成。
    func testUserInputInAnotherPaneKeepsAnsweredNotice() throws {
        let manager = makeManager()
        let (a, _, _) = try makeBackgroundSession(in: manager)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        XCTAssertTrue(manager.raiseAgentAlert(.answered("好了", at: Date()), for: sessionID))
        let other = try XCTUnwrap(engine.createdSessions.last)
        changes.removeAll()

        other.simulateUserInput()

        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertFalse(changes.contains(.attention), "沒有提示被清掉就不通知 UI")
    }

    /// AI CLI 開始新的一輪時，上一輪的回答完成撤掉；其他種類的提示不動。
    func testWithdrawAnsweredKeepsOtherKinds() throws {
        let manager = makeManager()
        let (a, _, session) = try makeBackgroundSession(in: manager)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        XCTAssertTrue(manager.raiseAgentAlert(.answered("好了", at: Date()), for: sessionID))

        manager.withdrawAgentAnswered(for: sessionID)
        XCTAssertEqual(manager.attentionCount, 0)

        session.simulateAttention(.bell)
        manager.withdrawAgentAnswered(for: sessionID)
        XCTAssertEqual(manager.attentionCount, 1, "響鈴不是回答完成，不撤")
    }

    // MARK: - 輔助

    /// A、B、C 各一個終端機，最後選取空著的 D；回傳 A、B、C 的 SessionID 與 D。
    private func makeFourWorkspaces(
        in manager: WorkspaceManager
    ) throws -> (SessionID, SessionID, SessionID, WorkspaceID) {
        let ids = try ["A", "B", "C"].map { name in
            let id = try createWorkspace(name, in: manager)
            return try XCTUnwrap(manager.workspace(id)?.selectedTab?.paneSessions.values.first)
        }
        let d = try createWorkspace("D", in: manager)
        return (ids[0], ids[1], ids[2], d)
    }

    private func fakeSession(_ sessionID: SessionID, in manager: WorkspaceManager) -> FakeTerminalSession? {
        manager.liveSession(sessionID) as? FakeTerminalSession
    }

    // MARK: - 主管 Workspace 不套用回答完成

    private func backgroundSessionID(of workspace: WorkspaceID, in manager: WorkspaceManager) throws -> SessionID {
        let tab = try XCTUnwrap(manager.workspace(workspace)?.selectedTab)
        return try XCTUnwrap(tab.paneSessions[tab.activePaneID])
    }

    func testAnsweredAlertSuppressedForSupervisorWorkspace() throws {
        let manager = makeManager()
        let (a, _, _) = try makeBackgroundSession(in: manager)
        let sessionID = try backgroundSessionID(of: a, in: manager)
        manager.suppressesAnsweredAlert = { $0 == a }
        var raised: [AttentionNotice] = []
        manager.onAttentionRaised = { raised.append($0) }

        XCTAssertFalse(manager.raiseAgentAlert(.answered("好了", at: Date()), for: sessionID))

        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertNil(manager.latestAttention(in: a))
        XCTAssertTrue(raised.isEmpty)
    }

    func testWaitingAlertStillRaisedForSupervisorWorkspace() throws {
        let manager = makeManager()
        let (a, _, _) = try makeBackgroundSession(in: manager)
        let sessionID = try backgroundSessionID(of: a, in: manager)
        manager.suppressesAnsweredAlert = { $0 == a }
        var raised: [AttentionNotice] = []
        manager.onAttentionRaised = { raised.append($0) }

        XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: sessionID))

        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(raised.count, 1)
    }

    func testOtherWorkspacesUnaffected() throws {
        let manager = makeManager()
        let (a, b, _) = try makeBackgroundSession(in: manager)
        let sessionID = try backgroundSessionID(of: a, in: manager)
        manager.suppressesAnsweredAlert = { $0 == b }

        XCTAssertTrue(manager.raiseAgentAlert(.answered("好了", at: Date()), for: sessionID))
        XCTAssertEqual(manager.attentionCount, 1)
    }

    private func displayedSession(in manager: WorkspaceManager) -> SessionID? {
        manager.selectedWorkspace?.selectedTab.flatMap { $0.paneSessions[$0.activePaneID] }
    }
}


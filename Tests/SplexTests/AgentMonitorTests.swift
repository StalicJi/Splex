import AppKit
import XCTest
@testable import Splex

/// 窗格標題列的子代理計數，以及在等你、子代理失敗、回答完成時進「需要注意」。
/// 資料來自 Claude Code 自己寫的檔案（`ClaudeHomeFixture` 模擬），不需要 mod。
@MainActor
final class AgentMonitorTests: XCTestCase {
    private var fixture: ClaudeHomeFixture!
    private var codexFixture: CodexHomeFixture!
    /// Codex 程序的啟動時間；假終端機的 pid 不是真的程序，用 `inspectProcess` 注入。
    private let codexStart = Date(timeIntervalSince1970: 1_792_400_000)
    private var engine = FakeTerminalEngine()
    private static let pid: Int32 = 4242

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try ClaudeHomeFixture()
        codexFixture = try CodexHomeFixture()
    }

    override func tearDown() {
        fixture.remove()
        codexFixture.remove()
        super.tearDown()
    }

    // MARK: - 計數與提示的規則

    func testBadgeAndAlertsFromActivity() {
        let busy = activity(status: .busy)
        let waiting = activity(status: .waiting("permission prompt"), subagents: [running("a1")])
        XCTAssertEqual(waiting.badge, AgentBadge(running: 1))
        XCTAssertEqual(waiting.alerts(after: busy), [.waiting("等你授權")])
        XCTAssertEqual(activity(status: .waiting("input needed")).alerts(after: busy), [.waiting("等你回覆")])
        XCTAssertEqual(activity(status: .waiting("dialog open")).alerts(after: busy), [.waiting("等你處理（dialog open）")])
        XCTAssertNil(activity(status: .idle).badge)
        let failed = activity(status: .busy, subagents: [failedAgent("a3", name: "建置", reason: "建置失敗")])
        XCTAssertEqual(failed.alerts(after: busy), [.failed(agentID: "a3", name: "建置", reason: "建置失敗")])
        let answered = activity(status: .idle, changedAt: Date(timeIntervalSince1970: 100), lastAnswer: "好了")
        XCTAssertEqual(answered.alerts(after: busy), [.answered("好了", at: Date(timeIntervalSince1970: 100))])
        XCTAssertEqual(answered.alerts(after: waiting), [.answered("好了", at: Date(timeIntervalSince1970: 100))])
        XCTAssertEqual(answered.alerts(after: activity(status: .idle)), [], "一直閒置不是剛回答完")
        XCTAssertEqual(answered.alerts(after: nil), [], "沒看過上一輪時不知道是不是剛回答完")
        XCTAssertEqual(activity(status: .busy, lastAnswer: "好了").alerts(after: busy), [], "還在忙時不是回答完成")
        XCTAssertEqual(AgentAlert.answered("好了", at: .distantPast).summary, "回答完成：好了")
        XCTAssertEqual(AgentAlert.waiting("等你授權").summary, "在等你：等你授權")
        XCTAssertEqual(AgentAlert.failed(agentID: "a", name: "建置", reason: "逾時").summary, "子代理失敗：建置（逾時）")
        XCTAssertEqual(AttentionReason.agent(.failed(agentID: "a", name: "n", reason: nil)).status, .failed)
        XCTAssertEqual(AttentionReason.agent(.answered("好了", at: .distantPast)).status, .waiting)
    }

    // MARK: - 監看與需要注意

    func testMainWaitingRaisesAttentionOnceAndWithdrawsWhenResolved() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        var badgeChanges = 0
        monitor.onBadgesChange = { badgeChanges += 1 }
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        try fixture.addSubagent(sessionId: "s1", id: "a1", description: "讀程式", toolUseId: "t1", finished: false, lines: [])
        refresh(monitor)
        XCTAssertEqual(monitor.badge(for: sessionID), AgentBadge(running: 1))
        XCTAssertEqual(badgeChanges, 1)
        XCTAssertEqual(manager.attentionCount, 0)

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "waiting", waitingFor: "permission prompt")
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .waiting)
        XCTAssertEqual(manager.latestAttention(in: a)?.reason.summary, "在等你：等你授權")

        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 1, "同一件事不重複提示")

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 0, "不再等待時撤掉提示")
        XCTAssertEqual(manager.status(of: sessionID, in: a), .running)
    }

    func testFailureShowsFailAndStaysClearedAfterJump() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try startBusySession(withSubagent: "a1", toolUseId: "t1")
        refresh(monitor)

        try fixture.appendTranscript(sessionId: "s1", [
            ClaudeHomeFixture.taskNotification(toolUseId: "t1", status: "failed", summary: "逾時")])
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
        try startBusySession(withSubagent: "a1", toolUseId: "t1")
        try fixture.appendTranscript(sessionId: "s1", [
            ClaudeHomeFixture.taskNotification(toolUseId: "t1", status: "failed", summary: "逾時")])
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 0, "第一次對應到時已經存在的失敗多半是舊的，不提示")
    }

    func testAlertForViewedPaneIsNotRaised() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .claude
        session.foregroundProcessID = Self.pid
        let monitor = AgentMonitor(manager: manager, activitySource: AgentActivitySource(home: fixture.home))
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        refresh(monitor)

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "waiting", waitingFor: "input needed")
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 0, "使用者正在看的窗格不提示")
        XCTAssertEqual(manager.selectedWorkspace?.id, a)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .waiting, "沒有提示，但 claude 在等，仍是 WAIT")
    }

    func testNonClaudeSessionsAreIgnored() throws {
        let manager = makeManager()
        let (_, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try startBusySession(withSubagent: "a1", toolUseId: "t1")
        refresh(monitor)
        XCTAssertNotNil(monitor.badge(for: sessionID))

        engine.createdSessions.first?.codingAgent = nil
        refresh(monitor)
        XCTAssertNil(monitor.badge(for: sessionID), "回到 Shell 後不顯示計數")
    }

    func testAnsweredRaisedOnceWhenTurnEnds() throws {
        let manager = makeManager()
        let (a, _, monitor) = try makeBackgroundClaude(in: manager)
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        refresh(monitor)

        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText("好了")])
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle", statusUpdatedAt: 1_792_000_100_000)
        refresh(monitor)
        XCTAssertEqual(manager.latestAttention(in: a)?.reason.summary, "回答完成：好了")
        let raisedAt = try XCTUnwrap(manager.attentionNotices.first?.receivedAt)

        refresh(monitor)
        XCTAssertEqual(manager.attentionNotices.first?.receivedAt, raisedAt, "同一次回答只提示一次")
    }

    /// 回答完成要轉發給任務檢查（帶 Session、agent 與所在 Workspace），不論提示是否真的發出。
    func testAnsweredIsForwardedWithSessionAndAgent() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        var forwarded: [(SessionID, CodingAgent, WorkspaceID)] = []
        monitor.onAgentAnswered = { forwarded.append(($0, $1, $2)) }
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        refresh(monitor)
        XCTAssertTrue(forwarded.isEmpty)

        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText("好了")])
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle", statusUpdatedAt: 1_792_000_100_000)
        refresh(monitor)
        XCTAssertEqual(forwarded.count, 1)
        XCTAssertEqual(forwarded.first?.0, sessionID)
        XCTAssertEqual(forwarded.first?.1, .claude)
        XCTAssertEqual(forwarded.first?.2, a)

        refresh(monitor)
        XCTAssertEqual(forwarded.count, 1, "同一次回答只轉發一次")
    }

    func testDepartmentTurnSuppressesOnlyPeerRepliesAndStillForwardsEveryAnswer() async throws {
        enum Scenario: CaseIterable { case peer, user, silent, typed, peerWithSubagent, userWithSubagent }
        for (index, scenario) in Scenario.allCases.enumerated() {
            let store = try DepartmentTestScene()
            let manager = WorkspaceManager(
                document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
                directoryExists: { _ in true }, isAppActive: { false }, locateConversation: { _ in nil },
                departments: store.center)
            let workspace = try manager.createWorkspace(name: "SITE", workingDirectory: "/site", linkToProject: false)
            let tab = try XCTUnwrap(manager.workspace(workspace)?.selectedTab)
            let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
            let terminal = try XCTUnwrap(manager.liveSession(sessionID) as? FakeTerminalSession)
            let pid = Self.pid + Int32(index)
            let session = "department-\(index)"
            terminal.codingAgent = .claude
            terminal.foregroundProcessID = pid
            let site = try store.center.createDepartment(DepartmentDraft(
                name: "SITE", duty: "網站", workspaceID: workspace, agentType: .claude, paneID: tab.activePaneID))
            let ems = try store.add("EMS")
            let conversation = try store.open(ems, site)
            let monitor = AgentMonitor(manager: manager, activitySource: AgentActivitySource(home: fixture.home))
            defer { monitor.stop() }
            var answered: [SessionID] = []
            var notifications: [SessionID] = []
            monitor.onAgentAnswered = { id, _, _ in answered.append(id) }
            manager.onAttentionRaised = { notifications.append($0.sessionID) }
            try fixture.register(pid: pid, sessionId: session, status: "idle")
            await withCheckedContinuation { continuation in monitor.refresh { continuation.resume() } }

            if scenario == .typed {
                terminal.simulateUserInput()
            } else {
                _ = try store.send(conversation, from: .department(ems.id), to: .department(site.id))
                let channel = try XCTUnwrap(monitor.departmentChannel)
                let delivered = await channel.deliverNext(to: site.id)
                XCTAssertTrue(delivered)
            }
            try fixture.register(pid: pid, sessionId: session, status: "busy", statusUpdatedAt: 1_792_000_010_000)
            await withCheckedContinuation { continuation in monitor.refresh { continuation.resume() } }
            let peerOnly = scenario == .peer || scenario == .peerWithSubagent
            let hasSubagent = scenario == .peerWithSubagent || scenario == .userWithSubagent
            if peerOnly || scenario == .user || scenario == .userWithSubagent {
                let recipient: DepartmentRecipient = peerOnly ? .department(ems.id) : .user
                _ = try store.send(conversation, from: .department(site.id), to: recipient)
            }
            try fixture.appendTranscript(sessionId: session, [ClaudeHomeFixture.assistantText("已完成")])
            if hasSubagent {
                try fixture.addSubagent(sessionId: session, id: "background", description: "測試", toolUseId: "t1",
                                        finished: false, lines: [])
            }
            try fixture.register(pid: pid, sessionId: session, status: "idle", statusUpdatedAt: 1_792_000_020_000)
            await withCheckedContinuation { continuation in monitor.refresh { continuation.resume() } }
            if hasSubagent {
                XCTAssertTrue(answered.isEmpty, "背景子代理還在工作")
                XCTAssertTrue(notifications.isEmpty, "背景子代理還在工作")
                XCTAssertEqual(manager.attentionCount, 0)
                try fixture.addSubagent(sessionId: session, id: "background", description: "測試", toolUseId: "t1",
                                        finished: true, lines: [])
                await withCheckedContinuation { continuation in monitor.refresh { continuation.resume() } }
                await withCheckedContinuation { continuation in monitor.refresh { continuation.resume() } }
            }

            XCTAssertEqual(answered, [sessionID], "\(scenario) 都只轉發一次回答完成")
            XCTAssertEqual(notifications, peerOnly ? [] : [sessionID], "\(scenario) 的系統通知")
            XCTAssertEqual(manager.attentionCount, peerOnly ? 0 : 1, "\(scenario) 的窗格提示")
            let records = try store.conversation(conversation).entries.compactMap { entry -> String? in
                if case .system(let notice) = entry { return notice.body }
                return nil
            }
            XCTAssertEqual(records, scenario == .silent ? ["SITE 停下來了，沒有傳訊息"] : [])
        }
    }

    func testCodexDepartmentClearsSubmittedDraftAfterTurnBetweenPolls() async throws {
        let codex = try CodexHomeFixture()
        defer { codex.remove() }
        let start = Date(timeIntervalSince1970: 1_792_400_000)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func at(_ t: TimeInterval) -> String { iso.string(from: start.addingTimeInterval(t)) }
        final class Clock { var now = Date() }
        let clock = Clock()
        let store = try DepartmentTestScene()
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil,
            directoryExists: { _ in true }, isAppActive: { false }, locateConversation: { _ in nil }, now: { clock.now },
            departments: store.center)
        let workspace = try manager.createWorkspace(name: "SITE", workingDirectory: "/site", linkToProject: false)
        let tab = try XCTUnwrap(manager.workspace(workspace)?.selectedTab)
        let terminal = try XCTUnwrap(manager.liveSession(try XCTUnwrap(tab.paneSessions[tab.activePaneID])) as? FakeTerminalSession)
        terminal.codingAgent = .codex
        terminal.foregroundProcessID = 6161
        let site = try store.center.createDepartment(DepartmentDraft(
            name: "SITE", duty: "網站", workspaceID: workspace, agentType: .codex, paneID: tab.activePaneID))
        let ems = try store.add("EMS")
        let thread = try store.open(ems, site)
        let rollout = try codex.addThread(id: "th", cwd: "/site", createdAt: start, updatedAt: start.addingTimeInterval(5))
        try codex.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: at(1)), CodexHomeFixture.taskComplete(at: at(2), lastMessage: "好")])
        let monitor = AgentMonitor(manager: manager, activitySource: AgentActivitySource(home: codex.home),
                                   inspectProcess: { AgentProcess(pid: $0, startedAt: start, workingDirectory: "/site") })
        defer { monitor.stop() }
        func refresh() async { await withCheckedContinuation { c in monitor.refresh { c.resume() } } }
        await refresh()
        clock.now = start.addingTimeInterval(10)
        terminal.simulateUserInput(submitted: true)
        try codex.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: at(10.1)), CodexHomeFixture.turnAborted(at: at(10.7))])
        await refresh()
        _ = try store.send(thread, from: .department(ems.id), to: .department(site.id))
        for _ in 0..<5 { await refresh(); await Task.yield(); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(terminal.sentTexts.count, 1)
    }

    /// 使用者正在看那個窗格時，回答完成仍要轉發，檢查照常觸發。
    func testAnsweredForwardedEvenWhileUserIsViewing() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        manager.selectWorkspace(a)
        var forwarded: [SessionID] = []
        monitor.onAgentAnswered = { session, _, _ in forwarded.append(session) }
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        refresh(monitor)

        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText("好了")])
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle", statusUpdatedAt: 1_792_000_100_000)
        refresh(monitor)

        XCTAssertEqual(manager.selectedWorkspace?.id, a, "前提：使用者正在看這個窗格")
        XCTAssertEqual(forwarded, [sessionID])
    }

    /// agent 在忙的每一輪都通知（level 規則），讓過期判斷拿得到最後一次看到工作的時間。
    func testWorkingForwardedEveryPoll() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        var forwarded: [(SessionID, CodingAgent, WorkspaceID)] = []
        monitor.onAgentWorking = { forwarded.append(($0, $1, $2)) }
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])

        refresh(monitor)
        refresh(monitor)

        XCTAssertEqual(forwarded.count, 2)
        XCTAssertEqual(forwarded.first?.0, sessionID)
        XCTAssertEqual(forwarded.first?.1, .claude)
        XCTAssertEqual(forwarded.first?.2, a)
    }

    /// 開始新的一輪（例如審閱意見自動送出，不是使用者打字）時，上一輪的回答完成撤掉。
    func testNewTurnWithdrawsAnsweredNotice() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        refresh(monitor)
        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText("好了")])
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle", statusUpdatedAt: 1_792_000_100_000)
        refresh(monitor)
        XCTAssertEqual(manager.latestAttention(in: a)?.reason.summary, "回答完成：好了", "前提：有回答完成的提示")

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy", statusUpdatedAt: 1_792_000_200_000)
        refresh(monitor)

        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .running)
    }

    /// claude 窗格響鈴後緊接著讀到回答完成時，同一件事只跳一次系統通知。
    /// （claude 窗格的桌面通知已不標示，見 `WorkspaceAttentionTests.testNotificationFromClaudePaneIsIgnored`。）
    func testSecondAlertWithinMergeWindowDoesNotNotifyAgain() throws {
        let manager = makeManager()
        let (_, _, monitor) = try makeBackgroundClaude(in: manager)
        var raised = 0
        manager.onAttentionRaised = { _ in raised += 1 }
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        refresh(monitor)

        try XCTUnwrap(engine.createdSessions.first).simulateAttention(.bell)
        XCTAssertEqual(raised, 1)
        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText("好了")])
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle", statusUpdatedAt: 1_792_000_100_000)
        refresh(monitor)
        XCTAssertEqual(raised, 1, "5 秒內的第二筆只更新內容")
        XCTAssertEqual(manager.attentionCount, 1)
    }

    func testRegistrationRemovedClearsBadgeAndWaiting() throws {
        let manager = makeManager()
        let (_, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try startBusySession(withSubagent: "a1", toolUseId: "t1")
        refresh(monitor)
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "waiting", waitingFor: "permission prompt")
        refresh(monitor)
        XCTAssertNotNil(monitor.badge(for: sessionID))
        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(manager.agentWaiting(for: sessionID)?.text, "等你授權")

        try fixture.unregister(pid: Self.pid)
        refresh(monitor)
        XCTAssertNil(monitor.badge(for: sessionID), "Claude Code 結束後不顯示計數")
        XCTAssertEqual(manager.attentionCount, 0, "也撤掉在等你的提示")
        XCTAssertNil(manager.agentWaiting(for: sessionID), "讀不到登記檔就不算在等")
    }

    /// 等待開始的時間取自登記檔的 statusUpdatedAt，每一輪讀取都一樣，「已等 N 分鐘」才不會歸零。
    func testAgentWaitingSinceComesFromStatusChange() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        refresh(monitor)
        XCTAssertNil(manager.agentWaiting(for: sessionID))

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "waiting", waitingFor: "permission prompt",
                             statusUpdatedAt: 1_792_000_100_000)
        refresh(monitor)
        let expected = AgentWaiting(text: "等你授權", since: Date(timeIntervalSince1970: 1_792_000_100))
        XCTAssertEqual(manager.agentWaiting(for: sessionID), expected)

        XCTAssertTrue(manager.revealSession(sessionID))
        refresh(monitor)
        XCTAssertEqual(manager.agentWaiting(for: sessionID), expected, "看過之後仍在等，時間不變")
        XCTAssertEqual(manager.status(of: sessionID, in: a), .waiting)

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        refresh(monitor)
        XCTAssertNil(manager.agentWaiting(for: sessionID), "claude 開始忙就不再等")
        XCTAssertEqual(manager.status(of: sessionID, in: a), .running)
    }

    /// claude 主對話閒置時終端機是 IDLE，開始忙回到 RUN；離開 claude 後不再沿用閒置。
    func testIdleConversationMakesTerminalIdle() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle")
        try fixture.appendTranscript(sessionId: "s1", [])
        refresh(monitor)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .idle)

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        refresh(monitor)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .running)

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle")
        refresh(monitor)
        engine.createdSessions.first?.codingAgent = nil
        refresh(monitor)
        XCTAssertEqual(manager.status(of: sessionID, in: a), .running, "回到 Shell 後看前景程序，不沿用 claude 的閒置")
    }

    /// 離開 claude 回到 Shell（不再是監看對象）時，也要清掉「仍在等」。
    func testLeavingClaudeClearsAgentWaiting() throws {
        let manager = makeManager()
        let (_, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "waiting", waitingFor: "input needed")
        refresh(monitor)
        XCTAssertEqual(manager.agentWaiting(for: sessionID)?.text, "等你回覆")

        engine.createdSessions.first?.codingAgent = nil
        refresh(monitor)
        XCTAssertNil(manager.agentWaiting(for: sessionID))
    }

    /// 重開 App 接回對話時，claude 已在前景但還沒寫出登記檔；之後才讀到的舊回答與舊失敗不是剛發生的事。
    func testRegistrationAppearingLaterDoesNotRaiseOldAlerts() throws {
        let manager = makeManager()
        let (_, _, monitor) = try makeBackgroundClaude(in: manager)
        refresh(monitor)

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle", statusUpdatedAt: 1_792_000_100_000)
        try fixture.appendTranscript(sessionId: "s1", [
            ClaudeHomeFixture.assistantText("上次的回答"),
            ClaudeHomeFixture.taskNotification(toolUseId: "t1", status: "failed", summary: "逾時"),
        ])
        try fixture.addSubagent(sessionId: "s1", id: "a1", description: "建置", toolUseId: "t1", finished: false, lines: [])
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 0)
    }

    /// 一直閒置時 status 時間變了也不是新的回答（例如 Claude Code 重寫登記檔）。
    func testIdleToIdleDoesNotRaiseAnswered() throws {
        let manager = makeManager()
        let (_, _, monitor) = try makeBackgroundClaude(in: manager)
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle", statusUpdatedAt: 1_792_000_100_000)
        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText("好了")])
        refresh(monitor)

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle", statusUpdatedAt: 1_792_000_200_000)
        refresh(monitor)
        XCTAssertEqual(manager.attentionCount, 0)
    }

    // MARK: - Codex

    func testCodexPaneShowsRunningSubagentsBadge() throws {
        let manager = makeManager()
        let (_, sessionID, monitor) = try makeBackgroundCodex(in: manager)
        let main = try codexFixture.addThread(id: "th1", cwd: "/work/a", createdAt: codexStart + 1, updatedAt: codexStart + 2)
        let child = try codexFixture.addThread(id: "c1", cwd: "/work/a", threadSource: "subagent",
                                               createdAt: codexStart + 3, updatedAt: codexStart + 4, nickname: "Rawls")
        try codexFixture.addSpawnEdge(parent: "th1", child: "c1")
        try codexFixture.appendRollout(main, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        try codexFixture.appendRollout(child, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:01.000Z")])
        refresh(monitor)
        XCTAssertEqual(monitor.badge(for: sessionID), AgentBadge(running: 1))
        XCTAssertEqual(monitor.activity(for: sessionID)?.status, .busy)
    }

    func testCodexAnsweredRaisedWhenTurnCompletes() throws {
        let manager = makeManager()
        let (a, _, monitor) = try makeBackgroundCodex(in: manager)
        let main = try codexFixture.addThread(id: "th1", cwd: "/work/a", createdAt: codexStart + 1, updatedAt: codexStart + 2)
        try codexFixture.appendRollout(main, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        refresh(monitor)

        try codexFixture.appendRollout(main, [CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:05.000Z", lastMessage: "好了")])
        refresh(monitor)
        XCTAssertEqual(manager.latestAttention(in: a)?.reason.summary, "回答完成：好了")
    }

    /// Codex 自己送的通知（OSC 9）和 Splex 讀到的回答完成是同一件事，只跳一次系統通知。
    func testCodexNotificationAndAnsweredMergeIntoOne() throws {
        let manager = makeManager()
        let (_, _, monitor) = try makeBackgroundCodex(in: manager)
        var raised = 0
        manager.onAttentionRaised = { _ in raised += 1 }
        let main = try codexFixture.addThread(id: "th1", cwd: "/work/a", createdAt: codexStart + 1, updatedAt: codexStart + 2)
        try codexFixture.appendRollout(main, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        refresh(monitor)

        try XCTUnwrap(engine.createdSessions.first).simulateAttention(.notification(title: "Codex", body: "好了"))
        XCTAssertEqual(raised, 1)
        try codexFixture.appendRollout(main, [CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:05.000Z", lastMessage: "好了")])
        refresh(monitor)
        XCTAssertEqual(raised, 1, "5 秒內的第二筆只更新內容")
        XCTAssertEqual(manager.attentionCount, 1)
    }

    /// Codex 的紀錄沒有「等授權」事件；同一個窗格從 claude 換成 Codex 時，claude 留下的「仍在等」也要清掉。
    func testCodexPaneNeverSetsAgentWaiting() throws {
        let manager = makeManager()
        let (a, sessionID, monitor) = try makeBackgroundCodex(in: manager)
        let session = try XCTUnwrap(engine.createdSessions.first)
        session.codingAgent = .claude
        session.foregroundProcessID = Self.pid
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "waiting", waitingFor: "permission prompt")
        refresh(monitor)
        XCTAssertNotNil(manager.agentWaiting(for: sessionID), "前提：claude 在等")

        session.codingAgent = .codex
        session.foregroundProcessID = 4343
        let main = try codexFixture.addThread(id: "th1", cwd: "/work/a", createdAt: codexStart + 1, updatedAt: codexStart + 2)
        try codexFixture.appendRollout(main, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        refresh(monitor)
        XCTAssertNotNil(monitor.activity(for: sessionID), "前提：讀得到 Codex 的狀態")
        XCTAssertNil(manager.agentWaiting(for: sessionID))
        XCTAssertNil(manager.stillWaiting(in: a))
    }

    func testSeveralCodexThreadsUseMostRecentlyUpdatedActivity() throws {
        let manager = makeManager()
        let (_, sessionID, monitor) = try makeBackgroundCodex(in: manager)
        for (index, id) in ["th1", "th2"].enumerated() {
            let rollout = try codexFixture.addThread(id: id, cwd: "/work/a", createdAt: codexStart + 1,
                                                    updatedAt: codexStart + Double(index + 2))
            try codexFixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z")])
        }
        refresh(monitor)
        XCTAssertEqual(monitor.activity(for: sessionID)?.sessionId, "th2")
        XCTAssertEqual(monitor.activity(for: sessionID)?.status, .busy)
    }

    func testCodexDatabaseReadFailureReachesPaneStatusAndClearsOnRecovery() throws {
        let manager = makeManager()
        let (workspaceID, sessionID, monitor) = try makeBackgroundCodex(in: manager)
        let task = TaskModel(
            id: TaskID(), name: "修正", prompt: "檢查狀態", repositoryRoot: "/work/a", baseBranch: "main",
            baseCommit: "a", branch: "task/fix", worktreePath: "/work/a", workspaceID: workspaceID,
            state: .working, createdAt: codexStart, agentType: .codex)
        try codexFixture.sqlite("CREATE TABLE unrelated (x INTEGER);", version: 6)

        refresh(monitor)
        XCTAssertNil(monitor.activity(for: sessionID))
        XCTAssertEqual(monitor.paneStatus(of: task), .unknown(detail: .sqlite(databaseName: "state_6.sqlite", code: 1)))

        try FileManager.default.removeItem(at: codexFixture.databaseURL(version: 6))
        refresh(monitor)
        XCTAssertEqual(monitor.paneStatus(of: task), .unknown)
    }

    /// A 的終端機跑著 Codex（pid 4343，在 /work/a 啟動），畫面停在 B，使用者沒在看 A。
    private func makeBackgroundCodex(
        in manager: WorkspaceManager
    ) throws -> (workspace: WorkspaceID, sessionID: SessionID, monitor: AgentMonitor) {
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .codex
        session.foregroundProcessID = 4343
        _ = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        let start = codexStart
        let monitor = AgentMonitor(
            manager: manager,
            activitySource: AgentActivitySource(
                claude: ClaudeActivityReader(home: fixture.home),
                codex: CodexActivityReader(home: codexFixture.home)),
            inspectProcess: { pid in AgentProcess(pid: pid, startedAt: start, workingDirectory: "/work/a") })
        return (a, sessionID, monitor)
    }

    // MARK: - Tab agent

    func testTabAgentPaneStatusFollowsItsPane() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        let launcher = TabAgentLauncher(workspaces: manager, inspectProcess: { _ in nil })
        let tab = try launcher.launch(
            TabAgentRequest(name: "write-tests", prompt: "補測試", agentType: .claude, workingDirectory: "/work/a"),
            by: TaskOrigin(workspaceID: a, paneID: pane, workspaceName: "A"))
        let session = try XCTUnwrap(engine.createdSessions.last)
        let monitor = AgentMonitor(manager: manager, activitySource: AgentActivitySource(home: fixture.home))
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")

        refresh(monitor)
        XCTAssertEqual(monitor.paneStatus(ofTabAgent: tab), .none, "前景還不是 claude")

        session.codingAgent = .claude
        session.foregroundProcessID = Self.pid
        refresh(monitor)
        XCTAssertEqual(monitor.paneStatus(ofTabAgent: tab), .busy)
    }

    /// claude Tab agent 閒置時給它最後的回覆，在忙時不給。
    func testClaudeTabAgentLastReplyOnlyWhenIdle() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        let launcher = TabAgentLauncher(workspaces: manager, inspectProcess: { _ in nil })
        let tab = try launcher.launch(
            TabAgentRequest(name: "write-tests", prompt: "補測試", agentType: .claude, workingDirectory: "/work/a"),
            by: TaskOrigin(workspaceID: a, paneID: pane, workspaceName: "A"))
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .claude
        session.foregroundProcessID = Self.pid
        let monitor = AgentMonitor(manager: manager, activitySource: AgentActivitySource(home: fixture.home))
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle")
        try fixture.appendTranscript(sessionId: "s1", [
            ClaudeHomeFixture.userPrompt("補測試"),
            ClaudeHomeFixture.assistantText("完成：\n- 補了 3 個測試"),
        ])

        refresh(monitor)
        XCTAssertEqual(monitor.paneStatus(ofTabAgent: tab), .idle)
        XCTAssertEqual(monitor.lastReply(ofTabAgent: tab), "完成：\n- 補了 3 個測試")

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        refresh(monitor)
        XCTAssertEqual(monitor.paneStatus(ofTabAgent: tab), .busy)
        XCTAssertNil(monitor.lastReply(ofTabAgent: tab))
    }

    /// codex Tab agent 做完一輪時給完整回覆；新的一輪開始後就沒有（不會拿上一輪的回覆當結果）。
    func testCodexTabAgentLastReplyOnlyWhenIdle() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        let launcher = TabAgentLauncher(workspaces: manager, inspectProcess: { _ in nil })
        let tab = try launcher.launch(
            TabAgentRequest(name: "review", prompt: "看一下", agentType: .codex, workingDirectory: "/work/a"),
            by: TaskOrigin(workspaceID: a, paneID: pane, workspaceName: "A"))
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .codex
        session.foregroundProcessID = 4343
        let start = codexStart
        let monitor = AgentMonitor(
            manager: manager,
            activitySource: AgentActivitySource(
                claude: ClaudeActivityReader(home: fixture.home),
                codex: CodexActivityReader(home: codexFixture.home)),
            inspectProcess: { pid in AgentProcess(pid: pid, startedAt: start, workingDirectory: "/work/a") })
        let rollout = try codexFixture.addThread(id: "th1", cwd: "/work/a", createdAt: codexStart + 1, updatedAt: codexStart + 2)
        try codexFixture.appendRollout(rollout, [
            CodexHomeFixture.taskStarted(at: "2026-10-20T10:00:00.000Z"),
            CodexHomeFixture.taskComplete(at: "2026-10-20T10:00:05.000Z", lastMessage: "完成：\n- 改了 A"),
        ])

        refresh(monitor)
        XCTAssertEqual(monitor.paneStatus(ofTabAgent: tab), .idle)
        XCTAssertEqual(monitor.lastReply(ofTabAgent: tab), "完成：\n- 改了 A")

        try codexFixture.appendRollout(rollout, [CodexHomeFixture.taskStarted(at: "2026-10-20T10:01:00.000Z")])
        refresh(monitor)
        XCTAssertEqual(monitor.paneStatus(ofTabAgent: tab), .busy)
        XCTAssertNil(monitor.lastReply(ofTabAgent: tab))
    }

    // MARK: - 標題列

    func testPaneHeaderShowsSubagentCount() {
        let header = PaneHeaderView(pane: PaneID())
        func show(_ badge: AgentBadge?) -> [String] {
            header.update(PaneHeader(title: "claude", status: .running, codingAgent: .claude, agentBadge: badge,
                                     directory: "~/w", isZoomed: false, canZoom: false), isActive: true)
            return visibleTexts(in: header)
        }

        XCTAssertFalse(show(nil).contains { $0.contains("子代理") || $0.contains("WAIT") }, "沒有子代理時不顯示")
        XCTAssertTrue(show(AgentBadge(running: 2)).contains("子代理 2"))
        XCTAssertTrue(header.accessibilityLabel()?.contains("子代理：2 個執行中") ?? false)
    }

    // MARK: - 輔助

    // MARK: - 即時讀取

    func testReplacedRefreshStillCallsEarlierCompletion() throws {
        let manager = makeManager()
        let (_, _, monitor) = try makeBackgroundClaude(in: manager)
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle")
        let first = expectation(description: "第一次的 completion")
        let second = expectation(description: "第二次的 completion")
        monitor.refresh { first.fulfill() }
        monitor.refresh { second.fulfill() }
        wait(for: [first, second], timeout: 5)
    }

    func testRefreshedActivityReadsCurrentStatus() async throws {
        let manager = makeManager()
        let (_, sessionID, monitor) = try makeBackgroundClaude(in: manager)
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "idle")
        let idle = await monitor.refreshedActivity(for: sessionID)
        XCTAssertEqual(idle?.status, .idle)

        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        let busy = await monitor.refreshedActivity(for: sessionID)
        XCTAssertEqual(busy?.status, .busy)
    }

    private func activity(status: AgentActivity.Status?, changedAt: Date? = nil, lastAnswer: String? = nil,
                          subagents: [Subagent] = []) -> AgentActivity {
        AgentActivity(sessionId: "s1", status: status, statusChangedAt: changedAt, lastAnswer: lastAnswer, subagents: subagents)
    }

    private func running(_ id: String) -> Subagent {
        Subagent(id: id, name: "讀程式", state: .running, activity: "思考中", startedAt: nil, lastActivityAt: nil)
    }

    private func failedAgent(_ id: String, name: String, reason: String) -> Subagent {
        Subagent(id: id, name: name, state: .failed(reason), activity: "思考中", startedAt: nil, lastActivityAt: nil)
    }

    private func startBusySession(withSubagent id: String, toolUseId: String) throws {
        try fixture.register(pid: Self.pid, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        try fixture.addSubagent(sessionId: "s1", id: id, description: "建置", toolUseId: toolUseId, finished: false, lines: [])
    }

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/a", "/work/b"].contains($0) }, locateConversation: { _ in nil })
    }

    /// A 的終端機跑著 Claude Code（pid 4242），畫面停在 B，使用者沒在看 A。
    private func makeBackgroundClaude(
        in manager: WorkspaceManager
    ) throws -> (workspace: WorkspaceID, sessionID: SessionID, monitor: AgentMonitor) {
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .claude
        session.foregroundProcessID = Self.pid
        _ = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        let sessionID = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions.values.first)
        let monitor = AgentMonitor(manager: manager, activitySource: AgentActivitySource(home: fixture.home))
        return (a, sessionID, monitor)
    }

    private func refresh(_ monitor: AgentMonitor) {
        let done = expectation(description: "讀完狀態")
        monitor.refresh { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    private func visibleTexts(in root: NSView) -> [String] {
        root.subviews.filter { !$0.isHidden }.flatMap { subview in
            ((subview as? NSTextField).map { [$0.stringValue] } ?? []) + visibleTexts(in: subview)
        }
    }
}

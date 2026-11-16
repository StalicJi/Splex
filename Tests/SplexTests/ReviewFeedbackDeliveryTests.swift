import XCTest
@testable import Splex

/// 貼上審閱意見：窗格搜尋順序、狀態判斷、只貼不送 Return。
@MainActor
final class ReviewFeedbackDeliveryTests: XCTestCase {
    private let engine = FakeTerminalEngine()
    private var workspaces: WorkspaceManager!
    private var task: TaskModel!
    private var statuses: [SessionID: AgentActivity] = [:]

    override func setUpWithError() throws {
        try super.setUpWithError()
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/app.worktrees/fix-login" })
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: .reviewing,
            createdAt: Date())
    }

    private var delivery: ReviewFeedbackDelivery {
        ReviewFeedbackDelivery(workspaces: workspaces) { [statuses] in statuses[$0] }
    }

    private var workspace: WorkspaceModel { workspaces.workspace(task.workspaceID)! }

    private func session(of pane: PaneID, in tab: TerminalTabModel) -> FakeTerminalSession {
        let sessionID = tab.paneSessions[pane]!
        return workspaces.liveSession(sessionID) as! FakeTerminalSession
    }

    private func markIdle(_ session: FakeTerminalSession, in tab: TerminalTabModel, pane: PaneID) {
        session.codingAgent = .claude
        statuses[tab.paneSessions[pane]!] = activity(.idle)
    }

    private func activity(_ status: AgentActivity.Status?) -> AgentActivity {
        AgentActivity(sessionId: "s", status: status, statusChangedAt: nil, lastAnswer: nil, subagents: [])
    }

    func testPastesIntoActiveAgentPaneWithoutReturn() async {
        let tab = workspace.selectedTab!
        let claude = session(of: tab.activePaneID, in: tab)
        markIdle(claude, in: tab, pane: tab.activePaneID)

        let outcome = await delivery.paste("意見", intoTask: task, allowUnknownStatus: false)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(claude.sentTexts, ["意見"])
    }

    func testPrefersActivePaneThenSameTabThenOtherTabs() async {
        let tab1 = workspace.selectedTab!
        let paneA = tab1.activePaneID
        workspaces.split(paneA, placement: .right, in: task.workspaceID)
        let tab1After = workspace.selectedTab!
        let paneB = tab1After.layout.paneIDs.first { $0 != paneA }!
        workspaces.setActivePane(paneA, in: task.workspaceID)
        workspaces.newTab(in: task.workspaceID)
        let tab2 = workspace.selectedTab!
        let paneC = tab2.activePaneID
        // 回到 Tab1，作用中窗格是 A（shell）。
        workspaces.setActivePane(paneA, in: task.workspaceID)
        XCTAssertEqual(workspace.selectedTabID, tab1.id)

        let a = session(of: paneA, in: workspace.tabs[0])
        let b = session(of: paneB, in: workspace.tabs[0])
        let c = session(of: paneC, in: workspace.tabs[1])
        markIdle(b, in: workspace.tabs[0], pane: paneB)
        markIdle(c, in: workspace.tabs[1], pane: paneC)

        let first = await delivery.paste("X", intoTask: task, allowUnknownStatus: false)
        XCTAssertEqual(first, .pasted)
        XCTAssertEqual(b.sentTexts, ["X"])
        XCTAssertTrue(a.sentTexts.isEmpty)
        XCTAssertTrue(c.sentTexts.isEmpty)

        b.codingAgent = nil
        let second = await delivery.paste("Y", intoTask: task, allowUnknownStatus: false)
        XCTAssertEqual(second, .pasted)
        XCTAssertEqual(c.sentTexts, ["Y"])
        XCTAssertEqual(workspace.selectedTabID, tab2.id)
        XCTAssertEqual(workspace.selectedTab?.activePaneID, paneC)
    }

    func testNoAgentPaneGivesNoAgent() async {
        let tab = workspace.selectedTab!
        let shell = session(of: tab.activePaneID, in: tab)

        let outcome = await delivery.paste("意見", intoTask: task, allowUnknownStatus: true)

        XCTAssertEqual(outcome, .noAgent)
        XCTAssertTrue(shell.sentTexts.isEmpty)
    }

    func testCodexTaskPastesIntoCodexPaneEvenWhenClaudeIsActive() async {
        task.agentType = .codex
        let tab = workspace.selectedTab!
        let claudePane = tab.activePaneID
        workspaces.split(claudePane, placement: .right, in: task.workspaceID)
        let splitTab = workspace.selectedTab!
        let codexPane = splitTab.layout.paneIDs.first { $0 != claudePane }!
        workspaces.setActivePane(claudePane, in: task.workspaceID)
        let claude = session(of: claudePane, in: splitTab)
        let codex = session(of: codexPane, in: splitTab)
        markIdle(claude, in: splitTab, pane: claudePane)
        markIdle(codex, in: splitTab, pane: codexPane)
        codex.codingAgent = .codex

        let outcome = await delivery.paste("意見", intoTask: task, allowUnknownStatus: false)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(codex.sentTexts, ["意見"])
        XCTAssertTrue(claude.sentTexts.isEmpty)
    }

    func testClaudeTaskIgnoresCodexPane() async {
        let tab = workspace.selectedTab!
        let codex = session(of: tab.activePaneID, in: tab)
        markIdle(codex, in: tab, pane: tab.activePaneID)
        codex.codingAgent = .codex

        let outcome = await delivery.paste("意見", intoTask: task, allowUnknownStatus: true)

        XCTAssertEqual(outcome, .noAgent)
        XCTAssertTrue(codex.sentTexts.isEmpty)
    }

    func testBusyAndWaitingAreBlocked() async {
        let tab = workspace.selectedTab!
        let pane = tab.activePaneID
        let claude = session(of: pane, in: tab)
        markIdle(claude, in: tab, pane: pane)
        let sessionID = tab.paneSessions[pane]!

        statuses[sessionID] = activity(.busy)
        let busy = await delivery.paste("意見", intoTask: task, allowUnknownStatus: true)
        XCTAssertEqual(busy, .busy)

        statuses[sessionID] = activity(.waiting("permission prompt"))
        let waiting = await delivery.paste("意見", intoTask: task, allowUnknownStatus: true)
        XCTAssertEqual(waiting, .waiting("permission prompt"))
        XCTAssertTrue(claude.sentTexts.isEmpty)
    }

    func testUnknownStatusNeedsPermission() async {
        let tab = workspace.selectedTab!
        let pane = tab.activePaneID
        let claude = session(of: pane, in: tab)
        claude.codingAgent = .claude
        let sessionID = tab.paneSessions[pane]!

        let noActivity = await delivery.paste("意見", intoTask: task, allowUnknownStatus: false)
        XCTAssertEqual(noActivity, .statusUnknown)
        statuses[sessionID] = activity(nil)
        let noStatus = await delivery.paste("意見", intoTask: task, allowUnknownStatus: false)
        XCTAssertEqual(noStatus, .statusUnknown)
        XCTAssertTrue(claude.sentTexts.isEmpty)

        statuses[sessionID] = nil
        let allowed = await delivery.paste("意見", intoTask: task, allowUnknownStatus: true)
        XCTAssertEqual(allowed, .pasted)
        statuses[sessionID] = activity(nil)
        let allowedLegacy = await delivery.paste("意見", intoTask: task, allowUnknownStatus: true)
        XCTAssertEqual(allowedLegacy, .pasted)
        XCTAssertEqual(claude.sentTexts, ["意見", "意見"])
    }

    // MARK: - 貼上後送出 Return

    func testSubmitSendsReturnAfterPaste() async {
        let tab = workspace.selectedTab!
        let claude = session(of: tab.activePaneID, in: tab)
        markIdle(claude, in: tab, pane: tab.activePaneID)

        let outcome = await delivery.paste("指令", intoTask: task, allowUnknownStatus: false, submit: true)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(claude.sentTexts, ["指令"])
        XCTAssertEqual(claude.sentReturnKeys, 1)
    }

    func testDefaultDoesNotSendReturn() async {
        let tab = workspace.selectedTab!
        let claude = session(of: tab.activePaneID, in: tab)
        markIdle(claude, in: tab, pane: tab.activePaneID)

        _ = await delivery.paste("意見", intoTask: task, allowUnknownStatus: false)

        XCTAssertEqual(claude.sentReturnKeys, 0)
    }

    func testBusyDoesNotSendAnything() async {
        let tab = workspace.selectedTab!
        let claude = session(of: tab.activePaneID, in: tab)
        claude.codingAgent = .claude
        statuses[tab.paneSessions[tab.activePaneID]!] = activity(.busy)

        let outcome = await delivery.paste("指令", intoTask: task, allowUnknownStatus: false, submit: true)

        XCTAssertEqual(outcome, .busy)
        XCTAssertTrue(claude.sentTexts.isEmpty)
        XCTAssertEqual(claude.sentReturnKeys, 0)
    }

    /// 使用者在窗格裡打了字還沒送出：送出 Return 會把草稿連同訊息一起送出，所以不貼也不送（敲門與 `task send` 都走這裡）。
    func testSubmitIsBusyWhenPaneHasUnsentInput() async {
        let tab = workspace.selectedTab!
        let claude = session(of: tab.activePaneID, in: tab)
        markIdle(claude, in: tab, pane: tab.activePaneID)
        claude.simulateUserInput(.text)

        let outcome = await delivery.paste("指令", intoTask: task, allowUnknownStatus: false, submit: true)

        XCTAssertEqual(outcome, .busy)
        XCTAssertTrue(claude.sentTexts.isEmpty)
        XCTAssertEqual(claude.sentReturnKeys, 0)

        claude.simulateUserInput(.submit)
        let afterSubmit = await delivery.paste("指令", intoTask: task, allowUnknownStatus: false, submit: true)
        XCTAssertEqual(afterSubmit, .pasted, "草稿送出後就能投遞")
    }

    /// 審閱意見只貼不送，使用者自己會看到並決定，不因草稿而擋下（行為不變）。
    func testPasteWithoutSubmitIgnoresUnsentInput() async {
        let tab = workspace.selectedTab!
        let claude = session(of: tab.activePaneID, in: tab)
        markIdle(claude, in: tab, pane: tab.activePaneID)
        claude.simulateUserInput(.text)

        let outcome = await delivery.paste("意見", intoTask: task, allowUnknownStatus: false)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(claude.sentTexts, ["意見"])
    }

    func testPasteIntoWorkspaceFindsAgentPane() async {
        let tab = workspace.selectedTab!
        let claude = session(of: tab.activePaneID, in: tab)
        markIdle(claude, in: tab, pane: tab.activePaneID)

        let outcome = await delivery.paste(
            "派工", intoWorkspace: task.workspaceID, agent: .claude, allowUnknownStatus: false, submit: true)

        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(claude.sentTexts, ["派工"])
        XCTAssertEqual(claude.sentReturnKeys, 1)
    }
}

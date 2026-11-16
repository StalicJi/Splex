import AppKit
import XCTest
@testable import Splex

/// 狀態只有一個來源（spec C1）：claude 看過一眼沒回答就切走，Sidebar、Tab、窗格標題列、狀態列、Inspector 都還是 WAIT，
/// 第二行寫出在等什麼；claude 開始忙之後，下一輪 refresh 所有地方同時回到 RUN。
/// claude 的狀態由 `ClaudeHomeFixture` 模擬，終端機與 git 都是假的。
@MainActor
final class StatusConsistencyTests: XCTestCase {
    private static let pid: Int32 = 4242
    private var fixture: ClaudeHomeFixture!
    private var engine = FakeTerminalEngine()
    private var controller: MainWindowController?
    private var workspaces: WorkspaceManager!

    /// 測試的場景：A 有兩個 Tab，Tab 2 跑 claude；B 是一般 Workspace，建好時選取 B。
    private struct Scene {
        let a: WorkspaceID
        let b: WorkspaceID
        let claudeTab: TabID
        let claudePane: PaneID
        let claudeSession: SessionID
        let window: NSWindow
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try ClaudeHomeFixture()
    }

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        NSApp.dockTile.badgeLabel = nil
        fixture.remove()
        try await super.tearDown()
    }

    // MARK: - C1

    func testEverySurfaceShowsSameStatusForWaitingAgent() throws {
        let scene = try makeScene()
        try startWaitingAndSeeIt(scene)
        workspaces.selectWorkspace(scene.b)

        XCTAssertEqual(workspaces.attentionCount, 0, "看過的提示不在佇列裡")
        XCTAssertEqual(try sidebarBadge(of: scene.a).status, .waiting)
        let texts = try sidebarTexts(of: scene.a)
        XCTAssertTrue(texts.contains("claude · 在等你：等你授權"), "A 有兩個窗格，前面帶窗格名稱：\(texts)")

        workspaces.selectWorkspace(scene.a)
        try XCTUnwrap(controller).toggleInspectorPanel(nil)
        waitForLayout(scene.window)
        try assertEverySurface(shows: .waiting, in: scene)

        try register(status: "busy")
        refreshAgents(scene.window)

        try assertEverySurface(shows: .running, in: scene)
        XCTAssertFalse(try sidebarTexts(of: scene.a).contains { $0.contains("在等你") }, "不再等就不寫在等什麼")
    }

    func testSidebarSecondLineKeepsWaitingTextAfterSeen() throws {
        let scene = try makeScene()
        try register(status: "busy")
        refreshAgents(scene.window)
        try register(status: "waiting", waitingFor: "permission prompt")
        refreshAgents(scene.window)
        XCTAssertTrue(try sidebarTexts(of: scene.a).contains("claude · 在等你：等你授權"), "還沒看的提示")

        XCTAssertTrue(workspaces.revealSession(scene.claudeSession))
        workspaces.selectWorkspace(scene.b)
        refreshAgents(scene.window)

        XCTAssertEqual(workspaces.attentionCount, 0)
        let texts = try sidebarTexts(of: scene.a)
        XCTAssertTrue(texts.contains("claude · 在等你：等你授權"), "看過但 claude 還在等：\(texts)")
    }

    func testTaskSecondLineShowsIdleClaude() throws {
        let scene = try makeScene(taskState: .working)
        try register(status: "idle")
        refreshAgents(scene.window)

        XCTAssertEqual(workspaces.attentionCount, 0, "第一次讀到的閒置不算回答完成")
        let idleTexts = try sidebarTexts(of: scene.a)
        XCTAssertTrue(idleTexts.contains("任務 · 進行中 · claude 閒置"), "\(idleTexts)")

        try register(status: "busy")
        refreshAgents(scene.window)

        let busyTexts = try sidebarTexts(of: scene.a)
        XCTAssertTrue(busyTexts.contains("任務 · 進行中"), "\(busyTexts)")
    }

    // MARK: - 看過但仍在等

    func testDockBadgeIgnoresSeenStillWaiting() throws {
        let scene = try makeScene()
        try register(status: "busy")
        refreshAgents(scene.window)
        try register(status: "waiting", waitingFor: "permission prompt")
        refreshAgents(scene.window)
        XCTAssertEqual(NSApp.dockTile.badgeLabel, "1")

        XCTAssertTrue(workspaces.revealSession(scene.claudeSession))
        workspaces.selectWorkspace(scene.b)
        refreshAgents(scene.window)

        XCTAssertEqual(workspaces.status(ofWorkspace: scene.a), .waiting, "claude 還在等")
        XCTAssertNil(NSApp.dockTile.badgeLabel, "Dock 只算還沒看過的提示")
    }

    /// Sidebar 只在「同一個 Workspace 由非 WAIT 變成 WAIT」時閃（`setStatus(_:previous:)`）。
    /// 鎖住交給 Sidebar 的狀態：看過之後每一次重繪都維持 WAIT，沒有掉成 RUN 再回到 WAIT 的轉換，
    /// 所以每輪 refresh 都不會重閃。
    /// 一開始由 RUN 變 WAIT 那次本來就該閃；測試視窗沒有實際繪製，動畫結束後也不會從 layer 移除，
    /// 所以 refresh 前就在閃的狀態欄位不算，只檢查 refresh 後才開始閃的。
    func testSeenStillWaitingDoesNotFlashAgain() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "系統開著減少動態效果，不播放閃爍")
        let scene = try makeScene()
        try startWaitingAndSeeIt(scene)
        workspaces.selectWorkspace(scene.b)
        scene.window.contentView?.layoutSubtreeIfNeeded()
        func flashingBadges() -> Set<ObjectIdentifier> {
            Set(descendants(of: StatusBadge.self, in: scene.window.contentView).filter(\.isFlashing).map(ObjectIdentifier.init))
        }
        let flashingBeforeRefresh = flashingBadges()

        var statusesGivenToSidebar: [SessionStatus?] = []
        let showChange = workspaces.onChange
        workspaces.onChange = { [unowned self] change in
            showChange?(change)
            statusesGivenToSidebar.append(workspaces.status(ofWorkspace: scene.a))
        }
        var startedFlashingOnRefresh: Set<ObjectIdentifier> = []
        for _ in 0..<2 {
            refreshAgents(scene.window) {
                // 在同一輪讀完、還沒回到 RunLoop 時就排版並檢查。
                scene.window.contentView?.layoutSubtreeIfNeeded()
                statusesGivenToSidebar.append(self.workspaces.status(ofWorkspace: scene.a))
                startedFlashingOnRefresh.formUnion(flashingBadges().subtracting(flashingBeforeRefresh))
            }
        }

        XCTAssertFalse(statusesGivenToSidebar.isEmpty)
        XCTAssertTrue(statusesGivenToSidebar.allSatisfy { $0 == .waiting }, "看過之後一直是 WAIT：\(statusesGivenToSidebar)")
        XCTAssertTrue(startedFlashingOnRefresh.isEmpty, "refresh 後沒有狀態欄位開始閃")
        XCTAssertEqual(try sidebarBadge(of: scene.a).status, .waiting)
    }

    // MARK: - 狀態轉換

    func testAgentPaneStatusFromPaneAndActivity() {
        let pane = AgentPane(pane: PaneID(), sessionID: SessionID())
        func activity(_ status: AgentActivity.Status?) -> AgentActivity {
            AgentActivity(sessionId: "s1", status: status, statusChangedAt: nil, lastAnswer: nil, subagents: [])
        }

        XCTAssertEqual(AgentPaneStatus.resolve(pane: nil, activity: activity(.idle)), AgentPaneStatus.none)
        XCTAssertEqual(AgentPaneStatus.resolve(pane: pane, activity: nil), .unknown)
        XCTAssertEqual(AgentPaneStatus.resolve(pane: pane, activity: activity(nil)), .unknown)
        XCTAssertEqual(AgentPaneStatus.resolve(pane: pane, activity: activity(.idle)), .idle)
        XCTAssertEqual(AgentPaneStatus.resolve(pane: pane, activity: activity(.busy)), .busy)
        XCTAssertEqual(AgentPaneStatus.resolve(pane: pane, activity: activity(.waiting("permission prompt"))),
                       .waiting("等你授權"))
    }

    // MARK: - SSH

    func testStatusBarShowsSSHDestinationInsteadOfBranchAndPath() throws {
        let repository = try makeRepository(branch: "feat-x")
        defer { try? FileManager.default.removeItem(at: repository) }
        let scene = try makeScene(directoryA: repository.path)
        let session = try XCTUnwrap(workspaces.liveSession(scene.claudeSession) as? FakeTerminalSession)
        session.codingAgent = nil
        workspaces.selectWorkspace(scene.a)

        // Sidebar 的 Workspace 列也會顯示 branch，而且通常比狀態列先讀到；等兩處都出現再計數，
        // 否則 Sidebar 先到時 branchCountBefore 只有 1，換成 SSH 後的期待值就少算狀態列那一個。
        waitUntil("Sidebar 與狀態列都讀到 branch") {
            visibleTexts(in: scene.window).filter { $0 == "feat-x" }.count >= 2
        }
        XCTAssertFalse(visibleTexts(in: scene.window).contains("SSH u@host"))
        let branchCountBefore = visibleTexts(in: scene.window).filter { $0 == "feat-x" }.count

        session.sshCommand = SSHCommand(arguments: ["u@host"])
        try contentController(of: scene.window).reloadAttentionMarks()
        scene.window.contentView?.layoutSubtreeIfNeeded()

        let texts = visibleTexts(in: scene.window)
        XCTAssertTrue(texts.contains("SSH u@host"), "\(texts)")
        XCTAssertEqual(texts.filter { $0 == "feat-x" }.count, branchCountBefore - 1, "狀態列不顯示本機 Branch：\(texts)")
    }

    /// 遠端不會送 title 更新，只靠 `AgentMonitor` 每輪呼叫的 `refreshStatuses()` 也要更新兩處標示。
    func testSSHChangeUpdatesHeaderAndStatusBarWithoutTitleEvent() throws {
        let scene = try makeScene()
        let session = try XCTUnwrap(workspaces.liveSession(scene.claudeSession) as? FakeTerminalSession)
        session.codingAgent = nil
        workspaces.selectWorkspace(scene.a)
        scene.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(try sshTokenVisible(in: scene.window))

        session.sshCommand = SSHCommand(arguments: ["u@host"])
        workspaces.refreshStatuses()
        scene.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(try sshTokenVisible(in: scene.window))
        XCTAssertTrue(visibleTexts(in: scene.window).contains("SSH u@host"))

        session.sshCommand = nil
        workspaces.refreshStatuses()
        scene.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(try sshTokenVisible(in: scene.window))
        XCTAssertFalse(visibleTexts(in: scene.window).contains("SSH u@host"))
    }

    private func sshTokenVisible(in window: NSWindow) throws -> Bool {
        descendants(of: NSTextField.self, in: window.contentView)
            .contains { $0.identifier?.rawValue == "sshToken" && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func visibleTexts(in window: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: window.contentView)
            .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func makeRepository(branch: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("splex-status-\(UUID().uuidString)")
        let dotGit = root.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: dotGit, withIntermediateDirectories: true)
        try "ref: refs/heads/\(branch)\n".write(to: dotGit.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        return root
    }

    // MARK: - 輔助

    /// `taskState` 不是 nil 時，A 是這個狀態的任務 Workspace。
    private func makeScene(taskState: TaskState? = nil, directoryA: String = "/work/a") throws -> Scene {
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { [directoryA, "/work/b"].contains($0) })
        let a = try workspaces.createWorkspace(name: "A", workingDirectory: directoryA, linkToProject: false)
        workspaces.newTab(in: a)
        let tab = try XCTUnwrap(workspaces.workspace(a)?.selectedTab)
        XCTAssertEqual(workspaces.workspace(a)?.tabs.last?.id, tab.id, "claude 在 Tab 2")
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let session = try XCTUnwrap(workspaces.liveSession(sessionID) as? FakeTerminalSession)
        session.codingAgent = .claude
        session.foregroundProcessID = Self.pid
        session.title = "claude"
        let b = try workspaces.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)

        let taskList = taskState.map { state in
            [TaskModel(
                id: TaskID(), name: "A", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
                baseCommit: String(repeating: "a", count: 40), branch: "task/a", worktreePath: "/work/a",
                workspaceID: a, state: state, createdAt: Date())]
        } ?? []
        let tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(tasks: taskList), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: workspaces, tasks: tasks, agentReader: ClaudeActivityReader(home: fixture.home),
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return Scene(a: a, b: b, claudeTab: tab.id, claudePane: tab.activePaneID, claudeSession: sessionID,
                     window: try XCTUnwrap(controller.window))
    }

    /// claude 從忙變成等授權（背景 Workspace，會提示），再用需要注意清單跳過去看一眼。
    private func startWaitingAndSeeIt(_ scene: Scene) throws {
        try register(status: "busy")
        refreshAgents(scene.window)
        try register(status: "waiting", waitingFor: "permission prompt")
        refreshAgents(scene.window)
        XCTAssertEqual(workspaces.attentionCount, 1)
        XCTAssertTrue(workspaces.revealSession(scene.claudeSession))
    }

    private func register(status: String, waitingFor: String? = nil) throws {
        try fixture.register(pid: Self.pid, sessionId: "s1", status: status, waitingFor: waitingFor)
        try fixture.appendTranscript(sessionId: "s1", [])
    }

    /// 讓主視窗的 `AgentMonitor` 立刻讀一輪；`afterRead` 在讀完、畫面更新後同步呼叫。
    private func refreshAgents(_ window: NSWindow, afterRead: (() -> Void)? = nil) {
        let done = expectation(description: "讀完 claude 狀態")
        controller?.refreshAgents {
            afterRead?()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func assertEverySurface(shows status: SessionStatus, in scene: Scene,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try sidebarBadge(of: scene.a).status, status, "Sidebar 列", file: file, line: line)
        let strip = try XCTUnwrap(try contentController(of: scene.window).tabStripView as? TabStripView)
        XCTAssertEqual(strip.items.first { $0.id == scene.claudeTab }?.status, status, "Tab 2", file: file, line: line)
        let header = try XCTUnwrap(descendants(of: PaneHeaderView.self, in: scene.window.contentView)
            .first { $0.identifier?.rawValue == scene.claudePane.description && !$0.isHiddenOrHasHiddenAncestor })
        XCTAssertEqual(descendants(of: StatusBadge.self, in: header).first?.status, status, "窗格標題列", file: file, line: line)
        XCTAssertEqual(try statusBarBadge(in: scene.window).status, status, "狀態列", file: file, line: line)
        XCTAssertEqual(try agentCardBadge(tabNumber: 2, in: scene.window).status, status, "Inspector 卡片", file: file, line: line)
    }

    private func sidebarTable(in window: NSWindow) throws -> NSTableView {
        try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
    }

    private func sidebarRow(of workspaceID: WorkspaceID) throws -> NSView {
        let window = try XCTUnwrap(controller?.window)
        let row = try XCTUnwrap(workspaces.workspaces.firstIndex { $0.id == workspaceID })
        return try XCTUnwrap(try sidebarTable(in: window).view(atColumn: 0, row: row, makeIfNecessary: true))
    }

    private func sidebarBadge(of workspaceID: WorkspaceID) throws -> StatusBadge {
        try XCTUnwrap(descendants(of: StatusBadge.self, in: try sidebarRow(of: workspaceID)).first)
    }

    private func sidebarTexts(of workspaceID: WorkspaceID) throws -> [String] {
        descendants(of: NSTextField.self, in: try sidebarRow(of: workspaceID)).filter { !$0.isHidden }.map(\.stringValue)
    }

    /// 內容區裡、不在窗格標題列內的狀態欄位就是狀態列那一個。
    private func statusBarBadge(in window: NSWindow) throws -> StatusBadge {
        let content = try contentController(of: window).view
        let headers = descendants(of: PaneHeaderView.self, in: content)
        let badges = descendants(of: StatusBadge.self, in: content).filter { badge in
            !badge.isHiddenOrHasHiddenAncestor && !headers.contains { badge.isDescendant(of: $0) }
        }
        XCTAssertEqual(badges.count, 1, "狀態列只有一個狀態欄位")
        return try XCTUnwrap(badges.first)
    }

    private func agentCardBadge(tabNumber: Int, in window: NSWindow) throws -> StatusBadge {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.lazy.compactMap { $0.viewController as? InspectorViewController }.first)
        let card = try XCTUnwrap(descendants(of: AgentPaneCardView.self, in: inspector.view).first {
            $0.summary?.tabNumber == tabNumber
        })
        return try XCTUnwrap(descendants(of: StatusBadge.self, in: card).first { $0.identifier?.rawValue == "mainConversationStatus" })
    }

    private func contentController(of window: NSWindow) throws -> WorkspaceContentViewController {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems.lazy.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
    }

    /// 展開 Inspector 有動畫，等版面更新完成。
    private func waitForLayout(_ window: NSWindow) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

import AppKit
import XCTest
@testable import Splex

/// 以真實 libghostty 與主視窗驗證 Workspace 情境：切換不中斷程序、UI 只顯示選取的 Workspace、
/// 存檔後重新載入可以還原版面並重新啟動 Session。
@MainActor
final class WorkspaceIntegrationTests: XCTestCase {
    private var directory: URL?
    private var managers: [WorkspaceManager] = []
    private var windowControllers: [MainWindowController] = []

    override func tearDown() async throws {
        windowControllers.forEach { $0.window?.orderOut(nil) }
        windowControllers = []
        managers.forEach { $0.prepareForTermination() }
        managers = []
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        try await super.tearDown()
    }

    // 情境 1~6：兩個 Workspace 各自有終端機，切回 A 後原本的程序仍在執行；改名不影響。
    func testSwitchingWorkspacesKeepsShellRunningAndOnlyShowsSelectedWorkspace() throws {
        let manager = makeManager(autosaver: nil)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        windowControllers.append(controller)

        let a = try manager.createWorkspace(name: "A", workingDirectory: NSHomeDirectory(), linkToProject: false)
        let sessionA = try liveSession(in: a, manager: manager)
        run("echo workspace-a-ready", in: sessionA)
        waitForLine(in: sessionA, timeout: 30, description: "A 的 Shell 就緒") { $0 == "workspace-a-ready" }

        let b = try manager.createWorkspace(name: "B", workingDirectory: "/tmp", linkToProject: false)
        let sessionB = try liveSession(in: b, manager: manager)
        XCTAssertTrue(sessionA.view.isHidden, "切到 B 後，A 的終端機不應顯示")
        XCTAssertFalse(sessionA.isVisible, "切到 B 後，A 的終端機應暫停繪製")
        XCTAssertFalse(sessionB.view.isHidden)

        manager.selectWorkspace(a)
        XCTAssertFalse(sessionA.view.isHidden)
        XCTAssertTrue(sessionB.view.isHidden)
        XCTAssertTrue(manager.liveSession(manager.workspace(a)?.sessions.keys.first ?? SessionID()) === sessionA,
                      "切回 A 應沿用同一個 Session，而不是重新啟動")

        manager.renameWorkspace(a, to: "Renamed")
        run("echo still-alive-after-switch", in: sessionA)
        waitForLine(in: sessionA, description: "切換與改名後 A 的 Shell 仍可執行指令") { $0 == "still-alive-after-switch" }
    }

    func testSplitShowsBothPanesAndClosingPaneRemovesItsView() throws {
        let manager = makeManager(autosaver: nil)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        windowControllers.append(controller)
        let id = try manager.createWorkspace(name: "S", workingDirectory: NSHomeDirectory(), linkToProject: false)
        let first = try liveSession(in: id, manager: manager)
        let firstPane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)

        manager.split(firstPane, placement: .right, in: id)
        let second = try liveSession(in: id, manager: manager)
        XCTAssertFalse(first === second)
        XCTAssertFalse(first.view.isHidden)
        XCTAssertFalse(second.view.isHidden)
        XCTAssertLessThan(second.view.frame.width, controller.window?.frame.width ?? 0, "分割後每個 Pane 應變窄")

        manager.closePane(firstPane, in: id)
        XCTAssertNil(first.view.superview, "關閉的終端機 View 應被移除")
        XCTAssertEqual(manager.runningSessionCount(in: id), 1)
    }

    func testUnfocusedPaneIsDimmedAndZoomShowsOnlyActivePane() throws {
        let manager = makeManager(autosaver: nil)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        windowControllers.append(controller)
        let id = try manager.createWorkspace(name: "Z", workingDirectory: NSHomeDirectory(), linkToProject: false)
        let first = try liveSession(in: id, manager: manager)
        let firstPane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(firstPane, placement: .right, in: id)
        let second = try liveSession(in: id, manager: manager)
        let secondPane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        let terminalArea = try XCTUnwrap(first.view.superview as? TerminalAreaView)

        // 變暗取決於使用者的 Ghostty 設定（unfocused-split-opacity = 1 時不變暗）。
        if let overlay = first.unfocusedPaneOverlay {
            XCTAssertLessThan(overlay.alphaComponent, 1)
            XCTAssertEqual(terminalArea.dimmedPanes, [firstPane], "只有非作用中的窗格變暗")
            manager.setActivePane(firstPane, in: id)
            XCTAssertEqual(terminalArea.dimmedPanes, [secondPane], "切換焦點後變暗的窗格跟著改變")
        }

        manager.toggleZoom(in: id)
        XCTAssertFalse(first.view.isHidden)
        XCTAssertTrue(second.view.isHidden, "放大時其他窗格不顯示")
        let secondSessionID = try XCTUnwrap(manager.workspace(id)?.selectedTab?.paneSessions[secondPane])
        XCTAssertTrue(manager.liveSession(secondSessionID) === second, "放大只是隱藏，終端機仍在執行")
        XCTAssertEqual(
            first.view.frame.size,
            CGSize(
                width: terminalArea.bounds.width - PaneCard.gap * 2,
                height: terminalArea.bounds.height - PaneCard.gap * 2 - PaneHeaderView.height),
            "放大的窗格佔滿終端機區域（扣掉卡片四周間隙與窗格標題列）")
        XCTAssertTrue(terminalArea.dimmedPanes.isEmpty)

        manager.toggleZoom(in: id)
        XCTAssertFalse(second.view.isHidden)
        XCTAssertLessThan(first.view.frame.width, terminalArea.bounds.width)
    }

    // 情境 8~9：存檔、模擬重新開啟 App，版面還原且需使用者同意才重新啟動 Session。
    func testSavedLayoutIsRestoredAndSessionsRestartInLastDirectory() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceIntegrationTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let repository = WorkspaceRepository(fileURL: directory.appendingPathComponent("workspaces.json"))

        let manager = makeManager(autosaver: WorkspaceAutosaver(repository: repository))
        let id = try manager.createWorkspace(name: "Persist", workingDirectory: "/tmp", linkToProject: true)
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(pane, placement: .down, in: id)
        let savedTabs = manager.workspace(id)?.tabs
        manager.prepareForTermination()
        managers.removeAll { $0 === manager }

        guard case .loaded(let document) = repository.load() else { return XCTFail("應能讀回存檔") }
        let restored = makeManager(document: document, autosaver: nil)
        XCTAssertEqual(restored.workspace(id)?.name, "Persist")
        XCTAssertEqual(restored.workspace(id)?.tabs, savedTabs, "Tab 與分割版面應完整還原")
        XCTAssertEqual(restored.runningSessionCount(in: id), 0, "還原時不應自動啟動 Session")

        restored.restartStoppedSessions(in: id)
        XCTAssertEqual(restored.runningSessionCount(in: id), 2)
        let session = try liveSession(in: id, manager: restored)
        run("pwd", in: session)
        waitForLine(in: session, timeout: 30, description: "重新啟動的 Session 在原目錄") { line in
            line == "/tmp" || line == "/private/tmp"
        }
    }

    // 關掉的 Tab 對應的 Tab agent 紀錄不能被存進檔案。
    func testClosedTabAgentIsNotSaved() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceIntegrationTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        let repository = WorkspaceRepository(fileURL: directory.appendingPathComponent("workspaces.json"))
        let manager = makeManager(autosaver: WorkspaceAutosaver(repository: repository, delay: 0))
        let id = try manager.createWorkspace(name: "Persist", workingDirectory: "/tmp", linkToProject: false)
        manager.newTab(in: id)
        let tab = try XCTUnwrap(manager.workspace(id)?.selectedTab)
        manager.addTabAgent(TabAgentModel(
            id: TabAgentID(), paneID: tab.activePaneID, name: "write-tests", agentType: .claude, workingDirectory: "/tmp",
            origin: TaskOrigin(workspaceID: id, paneID: PaneID(), workspaceName: "Persist"), createdAt: Date()))

        manager.closeTab(tab.id, in: id)

        func savedTabAgentCount() -> Int? {
            guard case .loaded(let document) = repository.load() else { return nil }
            return document.tabAgents?.elements.count ?? 0
        }
        let deadline = Date().addingTimeInterval(10)
        while savedTabAgentCount() != 0 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(savedTabAgentCount(), 0, "關閉 Tab 後存檔不應留下 Tab agent 紀錄")
    }

    // MARK: - 輔助

    private func makeManager(
        document: WorkspaceDocument = WorkspaceDocument(), autosaver: WorkspaceAutosaver?
    ) -> WorkspaceManager {
        let manager = WorkspaceManager(
            document: document,
            sessions: TerminalSessionManager(engine: GhosttyTerminalEngine()),
            autosaver: autosaver, locateConversation: { _ in nil })
        managers.append(manager)
        return manager
    }

    /// 取得 Workspace 目前作用中 Pane 的真實終端機 Session。
    private func liveSession(in workspaceID: WorkspaceID, manager: WorkspaceManager) throws -> GhosttyTerminalSession {
        let tab = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab)
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        return try XCTUnwrap(manager.liveSession(sessionID) as? GhosttyTerminalSession)
    }
}

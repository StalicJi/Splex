import XCTest
@testable import Splex

/// 以假引擎驗證 Workspace 與 Session 生命週期規則，不啟動真正的 Shell。
@MainActor
final class WorkspaceManagerTests: XCTestCase {
    private let existingDirectories: Set<String> = ["/work/a", "/work/b", "/work/a/src"]
    private var engine = FakeTerminalEngine()

    private func makeManager(
        document: WorkspaceDocument = WorkspaceDocument(),
        sessionEnvironment: (@MainActor (SessionID, [String: String]) -> [String: String])? = nil
    ) -> WorkspaceManager {
        let directories = existingDirectories
        return WorkspaceManager(
            document: document,
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { directories.contains($0) },
            locateConversation: { _ in nil },
            sessionEnvironment: sessionEnvironment)
    }

    // 情境 1~5：建立兩個 Workspace，切換時原本的 Session 持續執行。
    func testSwitchingWorkspaceKeepsSessionsRunning() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let sessionA = try XCTUnwrap(engine.createdSessions.first)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)

        XCTAssertEqual(manager.selectedWorkspace?.id, b)
        manager.selectWorkspace(a)

        XCTAssertEqual(manager.selectedWorkspace?.id, a)
        XCTAssertFalse(sessionA.isClosed, "切換 Workspace 不應結束 Session")
        XCTAssertEqual(engine.createdSessions.count, 2, "切換 Workspace 不應重新啟動 Session")
        XCTAssertEqual(manager.runningSessionCount(in: a), 1)
        XCTAssertEqual(sessionA.configuration.workingDirectory, "/work/a")
    }

    // 情境 6：重新命名不影響 ID 與 Session。
    func testRenameKeepsIdentityAndSessions() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: true)
        let before = try XCTUnwrap(manager.workspace(id))

        manager.renameWorkspace(id, to: "  Bug Fixing  ")

        let after = try XCTUnwrap(manager.workspace(id))
        XCTAssertEqual(after.name, "Bug Fixing")
        XCTAssertEqual(after.id, before.id)
        XCTAssertEqual(after.projectID, before.projectID)
        XCTAssertEqual(Set(after.sessions.keys), Set(before.sessions.keys))
        XCTAssertFalse(engine.createdSessions[0].isClosed)
    }

    func testRenameToBlankIsIgnored() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        manager.renameWorkspace(id, to: "   ")
        XCTAssertEqual(manager.workspace(id)?.name, "A")
    }

    // 情境 7：刪除前可以得知執行中的 Session 數量，刪除時才結束程序。
    func testDeleteReportsRunningSessionsThenTerminatesThem() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        engine.createdSessions[0].needsCloseConfirmation = true

        XCTAssertEqual(manager.runningSessionCount(in: a), 1)
        XCTAssertTrue(manager.needsConfirmationToTerminateSessions(in: a))
        XCTAssertFalse(engine.createdSessions[0].isClosed, "查詢不應結束程序")

        manager.deleteWorkspace(a)

        XCTAssertNil(manager.workspace(a))
        XCTAssertTrue(engine.createdSessions[0].isClosed)
        XCTAssertFalse(engine.createdSessions[1].isClosed, "不應影響其他 Workspace")
        XCTAssertEqual(manager.selectedWorkspace?.id, b)
    }

    func testTerminateSessionsKeepsWorkspaceAndLayout() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let layoutBefore = manager.workspace(id)?.tabs

        manager.terminateSessions(in: id)

        XCTAssertTrue(engine.createdSessions[0].isClosed)
        XCTAssertEqual(manager.workspace(id)?.tabs, layoutBefore, "版面應保留")
        XCTAssertEqual(manager.workspace(id)?.sessions.values.first?.state, .terminated)
        XCTAssertEqual(manager.runningSessionCount(in: id), 0)
    }

    // 情境 8~9：存檔後重新載入，版面還原，但不會自動啟動 Session。
    func testRestoreFromSavedDocumentRestoresLayoutWithoutStartingSessions() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(pane, placement: .right, in: id)
        let saved = manager.document

        engine = FakeTerminalEngine()
        let restored = makeManager(document: saved)

        XCTAssertEqual(restored.workspace(id)?.tabs, saved.workspaces[0].tabs)
        XCTAssertEqual(restored.selectedWorkspace?.id, id)
        XCTAssertTrue(engine.createdSessions.isEmpty, "還原時不應自動啟動 Session")
        XCTAssertTrue(restored.workspace(id)?.sessions.values.allSatisfy { $0.state == .terminated } ?? false)
    }

    func testRestartSessionUsesLastWorkingDirectoryAndKeepsPane() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        engine.createdSessions[0].simulateWorkingDirectoryChange("/work/a/src")
        manager.terminateSessions(in: id)
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)

        manager.restartSession(in: pane, workspaceID: id)

        XCTAssertEqual(engine.createdSessions.last?.configuration.workingDirectory, "/work/a/src")
        XCTAssertEqual(manager.workspace(id)?.selectedTab?.activePaneID, pane, "Pane 不變")
        XCTAssertEqual(manager.workspace(id)?.sessions.count, 1, "舊的 Session 資料應被取代")
        XCTAssertEqual(manager.runningSessionCount(in: id), 1)
    }

    // 情境 10：原本的工作目錄消失時不會崩潰，改用 Workspace 目錄或家目錄。
    func testRestartFallsBackWhenDirectoriesAreMissing() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        engine.createdSessions[0].simulateWorkingDirectoryChange("/deleted/folder")
        manager.terminateSessions(in: id)
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)

        manager.restartSession(in: pane, workspaceID: id)

        XCTAssertEqual(engine.createdSessions.last?.configuration.workingDirectory, "/work/a")
    }

    func testRestoredWorkspaceWithMissingDirectoryStartsInHome() throws {
        var document = WorkspaceRepositoryTests.sampleDocument()
        document.workspaces[0].workingDirectory = "/no/such/dir"
        let manager = makeManager(document: document)
        let workspace = try XCTUnwrap(manager.workspaces.first)

        manager.restartStoppedSessions(in: workspace.id)

        XCTAssertEqual(engine.createdSessions.last?.configuration.workingDirectory, NSHomeDirectory())
    }

    func testCreateWorkspaceWithMissingDirectoryThrows() {
        let manager = makeManager()
        XCTAssertThrowsError(try manager.createWorkspace(name: "X", workingDirectory: "/missing", linkToProject: false))
        XCTAssertTrue(manager.workspaces.isEmpty)
    }

    func testLinkToProjectReusesProjectForSameDirectory() throws {
        let manager = makeManager()
        let first = try manager.createWorkspace(name: "Dev", workingDirectory: "/work/a", linkToProject: true)
        let second = try manager.createWorkspace(name: "Release", workingDirectory: "/work/a", linkToProject: true)

        XCTAssertEqual(manager.document.projects.count, 1)
        XCTAssertEqual(manager.workspace(first)?.projectID, manager.workspace(second)?.projectID)
    }

    func testProjectEnvironmentIsPassedToSessions() throws {
        var document = WorkspaceRepositoryTests.sampleDocument()
        document.workspaces[0].workingDirectory = "/work/a"
        document.workspaces[0].settings.environment = ["B": "2"]
        let manager = makeManager(document: document)

        manager.restartStoppedSessions(in: document.workspaces[0].id)

        XCTAssertEqual(engine.createdSessions.last?.configuration.environment, ["A": "1", "B": "2"])
    }

    // MARK: - Tab / Pane

    func testSplitInheritsWorkingDirectoryAndBecomesActive() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        engine.createdSessions[0].simulateWorkingDirectoryChange("/work/a/src")
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)

        manager.split(pane, placement: .down, in: id)

        let tab = try XCTUnwrap(manager.workspace(id)?.selectedTab)
        XCTAssertEqual(tab.layout.paneIDs.count, 2)
        XCTAssertNotEqual(tab.activePaneID, pane)
        XCTAssertEqual(engine.createdSessions.last?.configuration.workingDirectory, "/work/a/src")
    }

    func testClosingLastPaneRemovesTabButKeepsWorkspace() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)

        manager.closePane(pane, in: id)

        XCTAssertNotNil(manager.workspace(id), "Workspace 是持續存在的工作情境，不應因終端機關閉而消失")
        XCTAssertTrue(manager.workspace(id)?.tabs.isEmpty ?? false)
        XCTAssertTrue(engine.createdSessions[0].isClosed)
        XCTAssertTrue(manager.workspace(id)?.sessions.isEmpty ?? false)
    }

    func testShellExitClosesOnlyThatPane() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let first = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(first, placement: .right, in: id)

        engine.createdSessions[1].simulateProcessExit()

        let tab = try XCTUnwrap(manager.workspace(id)?.selectedTab)
        XCTAssertEqual(tab.layout.paneIDs, [first])
        XCTAssertEqual(tab.activePaneID, first)
        XCTAssertFalse(engine.createdSessions[0].isClosed)
    }

    func testNewTabAndCloseTabSelectNeighbor() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let firstTab = try XCTUnwrap(manager.workspace(id)?.selectedTabID)
        manager.newTab(in: id)
        let secondTab = try XCTUnwrap(manager.workspace(id)?.selectedTabID)
        XCTAssertNotEqual(firstTab, secondTab)

        manager.selectAdjacentTab(offset: 1, in: id)
        XCTAssertEqual(manager.workspace(id)?.selectedTabID, firstTab, "循環到第一個 Tab")

        manager.closeTab(firstTab, in: id)
        XCTAssertEqual(manager.workspace(id)?.selectedTabID, secondTab)
        XCTAssertTrue(engine.createdSessions[0].isClosed)
        XCTAssertFalse(engine.createdSessions[1].isClosed)
    }

    func testSelectTabByIndex() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let firstTab = try XCTUnwrap(manager.workspace(id)?.selectedTabID)
        manager.newTab(in: id)
        let secondTab = try XCTUnwrap(manager.workspace(id)?.selectedTabID)

        manager.selectTab(atIndex: 0, in: id)
        XCTAssertEqual(manager.workspace(id)?.selectedTabID, firstTab)
        manager.selectTab(atIndex: 1, in: id)
        XCTAssertEqual(manager.workspace(id)?.selectedTabID, secondTab)
        manager.selectTab(atIndex: 5, in: id)
        XCTAssertEqual(manager.workspace(id)?.selectedTabID, secondTab, "超出範圍不應改變")
    }

    func testFailedSessionIsRecordedWithReason() throws {
        let manager = makeManager()
        engine.failNextSession = true
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)

        let metadata = try XCTUnwrap(manager.workspace(id)?.sessions.values.first)
        XCTAssertEqual(metadata.state, .failed)
        XCTAssertNotNil(metadata.failureReason)
    }

    func testTerminalRequestsAreRoutedToLayout() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let session = engine.createdSessions[0]

        XCTAssertTrue(manager.terminalSession(session, didRequest: .newSplit(.right)))
        XCTAssertEqual(manager.workspace(id)?.selectedTab?.layout.paneIDs.count, 2)
        XCTAssertTrue(manager.terminalSession(session, didRequest: .newTab))
        XCTAssertEqual(manager.workspace(id)?.tabs.count, 2)
    }

    func testPrepareForTerminationMarksSessionsTerminatedAndShutsDownEngine() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)

        manager.prepareForTermination()

        XCTAssertEqual(manager.workspace(id)?.sessions.values.first?.state, .terminated)
        XCTAssertTrue(engine.createdSessions[0].isClosed)
        XCTAssertTrue(engine.isShutDown)
    }

    func testSelectWorkspaceByIndexAndAdjacent() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)

        manager.selectWorkspace(atIndex: 0)
        XCTAssertEqual(manager.selectedWorkspace?.id, a)
        manager.selectAdjacentWorkspace(offset: -1)
        XCTAssertEqual(manager.selectedWorkspace?.id, b, "往前循環到最後一個")
        manager.selectWorkspace(atIndex: 5)
        XCTAssertEqual(manager.selectedWorkspace?.id, b, "超出範圍不應改變")
    }

    /// Sidebar 拖曳排序：位置是放開時「插在原清單第幾列之前」；只改順序，選取與 Session 不變。
    func testMoveWorkspaceReordersWithoutChangingSelection() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        let c = try manager.createWorkspace(name: "C", workingDirectory: "/work/a/src", linkToProject: false)
        manager.selectWorkspace(b)
        var changes: [WorkspaceChange] = []
        manager.onChange = { changes.append($0) }

        manager.moveWorkspace(a, to: 3)
        XCTAssertEqual(manager.workspaces.map(\.id), [b, c, a], "往下拖到最後")
        XCTAssertEqual(manager.selectedWorkspace?.id, b, "排序不改變選取")
        XCTAssertEqual(changes, [.list])
        manager.selectWorkspace(atIndex: 0)
        XCTAssertEqual(manager.selectedWorkspace?.id, b, "⌘1 跟著新的順序")

        manager.moveWorkspace(a, to: 0)
        XCTAssertEqual(manager.workspaces.map(\.id), [a, b, c], "往上拖到最前")

        changes.removeAll()
        manager.moveWorkspace(b, to: 1)
        manager.moveWorkspace(b, to: 2)
        manager.moveWorkspace(a, to: 9)
        XCTAssertEqual(manager.workspaces.map(\.id), [a, b, c], "放回原位或超出範圍都不變")
        XCTAssertTrue(changes.isEmpty, "順序沒變時不通知，也不存檔")
        XCTAssertFalse(engine.createdSessions.contains { $0.isClosed }, "排序不影響終端機")
    }

    // MARK: - 第一個終端機的一次性啟動設定

    private static let taskLaunchCommand = #""${SHELL:-/bin/zsh}" -lic 'claude -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#

    /// 任務描述只經環境變數傳給終端機，指令本身不含描述，引號、`$`、反引號與換行都不必跳脫。
    func testFirstLaunchPassesPromptOnlyThroughEnvironment() throws {
        let manager = makeManager()
        let prompt = "第一行 \"引號\" $HOME `ls`\n第二行"

        _ = try manager.createWorkspace(
            name: "任務", workingDirectory: "/work/a", linkToProject: false,
            firstLaunch: SessionLaunch(command: Self.taskLaunchCommand, environment: ["SPLEX_TASK_PROMPT": prompt]))

        let configuration = try XCTUnwrap(engine.createdSessions.last).configuration
        XCTAssertEqual(configuration.command, Self.taskLaunchCommand)
        XCTAssertEqual(configuration.environment["SPLEX_TASK_PROMPT"], prompt)
        XCTAssertFalse(configuration.command?.contains("第一行") ?? true)
    }

    func testInitialInputIsNotPersistedAndSkipsCommand() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(
            name: "a", workingDirectory: "/work/a", linkToProject: false,
            firstLaunch: SessionLaunch(command: nil, environment: [:], initialInput: "ssh host\n"))

        let configuration = try XCTUnwrap(engine.createdSessions.last).configuration
        XCTAssertNil(configuration.command)
        XCTAssertEqual(configuration.initialInput, "ssh host\n")
        XCTAssertNil(manager.workspace(id)?.sessions.values.first?.configuration.initialInput)
    }

    /// 一次性設定不寫進 Session 紀錄：重新啟動時回到一般 shell，不會再帶著描述啟動 claude。
    func testFirstLaunchIsNotPersisted() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(
            name: "任務", workingDirectory: "/work/a", linkToProject: false,
            firstLaunch: SessionLaunch(command: Self.taskLaunchCommand, environment: ["SPLEX_TASK_PROMPT": "做事"]))

        let metadata = try XCTUnwrap(manager.workspace(id)?.sessions.values.first)
        XCTAssertNil(metadata.configuration.command)
        XCTAssertNil(metadata.configuration.environment["SPLEX_TASK_PROMPT"])

        manager.terminateSessions(in: id)
        manager.restartStoppedSessions(in: id)
        let restarted = try XCTUnwrap(engine.createdSessions.last).configuration
        XCTAssertEqual(engine.createdSessions.count, 2, "重新啟動建立了新的終端機")
        XCTAssertNil(restarted.command)
        XCTAssertNil(restarted.environment["SPLEX_TASK_PROMPT"])
    }

    // MARK: - 把終端機搬到別的 Workspace

    /// 單一窗格搬過去變成新的 Tab：Shell 不重新啟動，原本的 Tab 留下其他窗格，畫面切到目標。
    func testTransferPaneMovesRunningSessionIntoNewTab() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let firstPane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        manager.split(firstPane, placement: .right, in: a)
        let movedPane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        let movedSession = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions[movedPane])
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        XCTAssertTrue(manager.canTransfer(.pane(movedPane), to: b))
        XCTAssertFalse(manager.canTransfer(.pane(movedPane), to: a), "放回自己所在的 Workspace 不算搬移")

        XCTAssertTrue(try manager.transfer(.pane(movedPane), to: b))

        let source = try XCTUnwrap(manager.workspace(a))
        XCTAssertEqual(source.tabs.count, 1)
        XCTAssertEqual(source.tabs[0].layout.paneIDs, [firstPane], "原本的 Tab 只剩另一個窗格")
        XCTAssertEqual(source.tabs[0].activePaneID, firstPane)
        XCTAssertNil(source.sessions[movedSession])

        let target = try XCTUnwrap(manager.workspace(b))
        XCTAssertEqual(target.tabs.count, 2, "變成目標 Workspace 的新 Tab")
        let newTab = try XCTUnwrap(target.selectedTab)
        XCTAssertEqual(newTab.layout.paneIDs, [movedPane])
        XCTAssertEqual(newTab.paneSessions[movedPane], movedSession, "同一個 Session，沒有重新啟動")
        XCTAssertEqual(target.sessions[movedSession]?.workspaceID, b)
        XCTAssertEqual(manager.selectedWorkspace?.id, b, "放開後切到目標 Workspace")

        XCTAssertEqual(engine.createdSessions.count, 3, "沒有建立新的終端機")
        XCTAssertFalse(engine.createdSessions.contains { $0.isClosed })
        XCTAssertEqual(manager.runningSessionCount(in: a), 1)
        XCTAssertEqual(manager.runningSessionCount(in: b), 2)
        XCTAssertFalse(manager.canTransfer(.pane(movedPane), to: b), "已經在目標裡")
    }

    /// 整個 Tab 搬過去沿用原本的版面；Tab 裡最後一個窗格被搬走時，原本的 Tab 關閉，Workspace 保留。
    func testTransferTabKeepsLayoutAndLastPaneClosesSourceTab() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let firstTab = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        manager.newTab(in: a)
        let splitTab = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        manager.split(splitTab.activePaneID, placement: .down, in: a)
        let splitLayout = try XCTUnwrap(manager.workspace(a)?.selectedTab?.layout)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)

        XCTAssertTrue(try manager.transfer(.tab(splitTab.id), to: b))
        XCTAssertEqual(manager.workspace(a)?.tabs.map(\.id), [firstTab.id])
        XCTAssertEqual(manager.workspace(a)?.selectedTabID, firstTab.id, "原本選取的 Tab 被搬走時改選旁邊的")
        let moved = try XCTUnwrap(manager.workspace(b)?.selectedTab)
        XCTAssertEqual(moved.id, splitTab.id)
        XCTAssertEqual(moved.layout, splitLayout, "整個 Tab 連同分割版面一起搬")
        XCTAssertEqual(manager.runningSessionCount(in: b), 3)

        XCTAssertTrue(try manager.transfer(.pane(firstTab.activePaneID), to: b))
        XCTAssertEqual(manager.workspace(a)?.tabs.count, 0, "最後一個窗格搬走後 Tab 關閉")
        XCTAssertNotNil(manager.workspace(a), "Workspace 本身保留")
        XCTAssertFalse(engine.createdSessions.contains { $0.isClosed })
        XCTAssertFalse(try manager.transfer(.tab(TabID()), to: a), "找不到來源時不動作")
    }

    // MARK: - 在 Workspace 裡拖曳搬移

    /// 第二個 Tab 的窗格拖到第一個 Tab 窗格的下緣：上下堆疊，空掉的 Tab 關閉，Shell 不重新啟動。
    func testMovingPaneBesideAnotherPaneStacksThem() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let firstTab = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        manager.newTab(in: a)
        let movedPane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        let target = firstTab.activePaneID
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        XCTAssertFalse(manager.canMove(.pane(target), to: .beside(target, .down), in: a), "不能放在自己旁邊")
        XCTAssertFalse(manager.canMove(.pane(movedPane), to: .beside(target, .down), in: b), "只在同一個 Workspace 裡搬")

        XCTAssertTrue(manager.move(.pane(movedPane), to: .beside(target, .down), in: a))

        let workspace = try XCTUnwrap(manager.workspace(a))
        XCTAssertEqual(workspace.tabs.map(\.id), [firstTab.id], "搬空的 Tab 關閉")
        let tab = try XCTUnwrap(workspace.selectedTab)
        XCTAssertEqual(tab.layout.paneIDs, [target, movedPane])
        guard case .split(let axis, _, _, _) = tab.layout.root else { return XCTFail("應該產生分割節點") }
        XCTAssertEqual(axis, .vertical, "放在下緣是上下堆疊")
        XCTAssertEqual(tab.activePaneID, movedPane, "放進去的窗格成為作用中窗格")
        XCTAssertEqual(manager.runningSessionCount(in: a), 2)
        XCTAssertEqual(engine.createdSessions.count, 3, "沒有建立新的終端機")
        XCTAssertFalse(engine.createdSessions.contains { $0.isClosed })
    }

    /// 整個 Tab 拖到另一個 Tab 的窗格旁：保留原本的分割，不能放進自己的窗格旁。
    func testMovingTabBesidePaneKeepsItsSplit() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let firstTab = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        manager.newTab(in: a)
        let splitTab = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        manager.split(splitTab.activePaneID, placement: .right, in: a)
        let draggedTab = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        XCTAssertFalse(manager.canMove(.tab(draggedTab.id), to: .beside(draggedTab.activePaneID, .left), in: a),
                       "不能放進自己的窗格旁")

        XCTAssertTrue(manager.move(.tab(draggedTab.id), to: .beside(firstTab.activePaneID, .right), in: a))

        let workspace = try XCTUnwrap(manager.workspace(a))
        XCTAssertEqual(workspace.tabs.map(\.id), [firstTab.id])
        let tab = try XCTUnwrap(workspace.selectedTab)
        XCTAssertEqual(tab.layout, SplitTree(pane: firstTab.activePaneID)
            .inserting(draggedTab.layout, beside: firstTab.activePaneID, at: .right))
        XCTAssertEqual(tab.activePaneID, draggedTab.activePaneID)
        XCTAssertEqual(tab.paneSessions.count, 3)
        XCTAssertFalse(engine.createdSessions.contains { $0.isClosed })
    }

    /// 拖到 Tab 列：窗格變成插在指定位置的新 Tab；整個 Tab 等於重新排序，位置以拖曳前的順序計算。
    func testMovingToNewTabInsertsAtIndex() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let tab1 = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        manager.split(tab1.activePaneID, placement: .right, in: a)
        let splitPane = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        manager.newTab(in: a)
        let tab2 = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        manager.newTab(in: a)
        let tab3 = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        XCTAssertFalse(manager.canMove(.tab(tab1.id), to: .newTab(at: 4), in: a), "超出 Tab 列的位置不接受")

        XCTAssertTrue(manager.move(.pane(splitPane), to: .newTab(at: 2), in: a))
        let newTab = try XCTUnwrap(manager.workspace(a)?.selectedTab)
        XCTAssertEqual(manager.workspace(a)?.tabs.map(\.id), [tab1.id, tab2.id, newTab.id, tab3.id])
        XCTAssertEqual(newTab.layout.paneIDs, [splitPane])
        XCTAssertEqual(manager.workspace(a)?.tabs[0].layout.paneIDs, [tab1.activePaneID], "原本的 Tab 留下另一個窗格")

        XCTAssertTrue(manager.move(.tab(tab1.id), to: .newTab(at: 3), in: a))
        XCTAssertEqual(manager.workspace(a)?.tabs.map(\.id), [tab2.id, newTab.id, tab1.id, tab3.id],
                       "往後拖時扣掉自己原本的位置")
        XCTAssertEqual(manager.workspace(a)?.selectedTabID, tab1.id)

        XCTAssertTrue(manager.move(.tab(tab3.id), to: .newTab(at: 0), in: a))
        XCTAssertEqual(manager.workspace(a)?.tabs.map(\.id), [tab3.id, tab2.id, newTab.id, tab1.id])
        XCTAssertEqual(engine.createdSessions.count, 4, "沒有建立新的終端機")
        XCTAssertFalse(engine.createdSessions.contains { $0.isClosed })
    }

    // MARK: - 每個終端機的控制用環境變數

    private static let injectToken: @MainActor (SessionID, [String: String]) -> [String: String] = { id, environment in
        environment.merging(["SPLEX_SESSION_TOKEN": "t-\(id)"]) { $1 }
    }

    /// 注入發生在 launch 環境合併之後：Workspace 設定偽造的 token 會被蓋掉，一次性的任務描述仍在。
    func testSessionEnvironmentAppliesAfterLaunchEnvironment() throws {
        var document = WorkspaceRepositoryTests.sampleDocument()
        document.workspaces[0].workingDirectory = "/work/a"
        document.workspaces[0].settings.environment = ["SPLEX_SESSION_TOKEN": "forged"]
        let manager = makeManager(document: document, sessionEnvironment: Self.injectToken)
        let workspaceID = document.workspaces[0].id
        let pane = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.activePaneID)

        manager.restartSession(in: pane, workspaceID: workspaceID)

        let sessionID = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.paneSessions[pane])
        let environment = try XCTUnwrap(engine.createdSessions.last).configuration.environment
        XCTAssertEqual(environment["SPLEX_SESSION_TOKEN"], "t-\(sessionID)")

        let id = try manager.createWorkspace(
            name: "任務", workingDirectory: "/work/a", linkToProject: false,
            firstLaunch: SessionLaunch(command: Self.taskLaunchCommand, environment: ["SPLEX_TASK_PROMPT": "做事"]))
        let launched = try XCTUnwrap(engine.createdSessions.last).configuration.environment
        let launchedID = try XCTUnwrap(manager.workspace(id)?.sessions.keys.first)
        XCTAssertEqual(launched["SPLEX_TASK_PROMPT"], "做事")
        XCTAssertEqual(launched["SPLEX_SESSION_TOKEN"], "t-\(launchedID)")
    }

    /// App 重開後自動恢復的終端機也要拿到新的控制變數。
    func testRestoredSessionsCarryControlEnvironment() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        manager.prepareForTermination()
        let saved = manager.document

        engine = FakeTerminalEngine()
        let restored = makeManager(document: saved, sessionEnvironment: Self.injectToken)
        restored.restoreSessionsFromLastRun()

        let created = try XCTUnwrap(engine.createdSessions.last)
        let newSessionID = try XCTUnwrap(restored.workspace(id)?.sessions.keys.first)
        XCTAssertEqual(created.configuration.environment["SPLEX_SESSION_TOKEN"], "t-\(newSessionID)")
    }

    /// 控制變數只給終端機，不寫進 SessionMetadata，也就不會進 workspaces.json。
    func testControlEnvironmentIsNotPersisted() throws {
        let manager = makeManager(sessionEnvironment: Self.injectToken)
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        XCTAssertNotNil(engine.createdSessions.last?.configuration.environment["SPLEX_SESSION_TOKEN"])

        let encoded = try JSONEncoder().encode(manager.document)

        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("t-"))
    }

    func testAfterStatusRefreshRunsEveryRound() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        var rounds = 0
        manager.afterStatusRefresh = { rounds += 1 }

        manager.refreshStatuses()
        manager.refreshStatuses()

        XCTAssertEqual(rounds, 2)
    }

    /// 同一個 Tab 兩個窗格：作用中的跑 codex、另一格跑 claude；依指定的 agent 找，沒有的 agent 回 nil。
    func testAgentPaneFindsOnlyTheRequestedAgent() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let claudePane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        let claudeSession = try XCTUnwrap(manager.workspace(id)?.selectedTab?.paneSessions[claudePane])
        manager.split(claudePane, placement: .right, in: id)
        let codexPane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        let codexSession = try XCTUnwrap(manager.workspace(id)?.selectedTab?.paneSessions[codexPane])
        XCTAssertNotEqual(claudePane, codexPane)
        try XCTUnwrap(engine.createdSessions.first).codingAgent = .claude
        try XCTUnwrap(engine.createdSessions.last).codingAgent = .codex

        XCTAssertEqual(manager.agentPane(running: .codex, in: id), AgentPane(pane: codexPane, sessionID: codexSession))
        XCTAssertEqual(manager.agentPane(running: .claude, in: id), AgentPane(pane: claudePane, sessionID: claudeSession))
        XCTAssertNil(manager.agentPane(running: .copilot, in: id))
    }

    // MARK: - repository 找 Project

    func testProjectForRepositoryMatchesSymlinkedPath() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceManagerTests-\(UUID().uuidString)")
        let real = base.appendingPathComponent("real")
        let link = base.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let project = ProjectModel(id: ProjectID(), name: "link", rootDirectory: link.path)
        let manager = makeManager(document: WorkspaceDocument(projects: [project]))

        XCTAssertEqual(manager.project(forRepository: real.path)?.id, project.id)
        XCTAssertNil(manager.project(forRepository: base.appendingPathComponent("other").path))
    }

    func testSaveCheckSettingsCreatesProjectOnlyOnSave() {
        let manager = makeManager()
        var settings = ProjectCheckSettings()
        settings.timeoutMinutes = 30

        XCTAssertNil(manager.project(forRepository: "/work/a"))
        XCTAssertEqual(manager.projects.count, 0, "查詢不建立 Project")

        let id = manager.saveCheckSettings(settings, forRepository: "/work/a")

        XCTAssertEqual(manager.projects.count, 1)
        XCTAssertEqual(manager.projects.first?.rootDirectory, "/work/a")
        XCTAssertEqual(manager.projects.first?.id, id)
        XCTAssertEqual(manager.projects.first?.checkSettings, settings)
        XCTAssertEqual(manager.saveCheckSettings(settings, forRepository: "/work/a"), id, "已有 Project 就更新")
        XCTAssertEqual(manager.projects.count, 1)
    }

    func testCheckEnvironmentDropsForgedControlVariables() throws {
        let project = ProjectModel(id: ProjectID(), name: "a", rootDirectory: "/work/a", environment: ["A": "1"])
        var workspace = WorkspaceModel(
            id: WorkspaceID(), name: "A", projectID: project.id, workingDirectory: "/work/a",
            createdAt: Date(), updatedAt: Date())
        workspace.settings.environment = ["A": "2", "SPLEX_SESSION_TOKEN": "x", "SPLEX_SOCKET": "y"]
        let manager = makeManager(document: WorkspaceDocument(projects: [project], workspaces: [workspace]))

        XCTAssertEqual(manager.checkEnvironment(forWorkspace: workspace.id), ["A": "2"])
    }

    // MARK: - Tab agent 紀錄

    private func makeTabAgent(pointingTo pane: PaneID, in workspace: WorkspaceID) -> TabAgentModel {
        TabAgentModel(
            id: TabAgentID(), paneID: pane, name: "write-tests", agentType: .claude, workingDirectory: "/work/a",
            origin: TaskOrigin(workspaceID: workspace, paneID: PaneID(), workspaceName: "A"),
            createdAt: Date(timeIntervalSince1970: 100))
    }

    /// 建一個 Workspace，用 `newTab` 開出第二個 Tab，並登記一筆指向新 Tab 窗格的紀錄。
    private func makeManagerWithTabAgent() throws -> (manager: WorkspaceManager, workspace: WorkspaceID, tab: TabID, pane: PaneID, record: TabAgentModel) {
        let manager = makeManager()
        let workspace = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        manager.newTab(in: workspace)
        let tab = try XCTUnwrap(manager.workspace(workspace)?.selectedTab)
        let record = makeTabAgent(pointingTo: tab.activePaneID, in: workspace)
        manager.addTabAgent(record)
        XCTAssertEqual(manager.tabAgent(record.id), record)
        return (manager, workspace, tab.id, tab.activePaneID, record)
    }

    func testClosingTabDropsTabAgentRecord() throws {
        let fixture = try makeManagerWithTabAgent()
        fixture.manager.closeTab(fixture.tab, in: fixture.workspace)
        XCTAssertTrue(fixture.manager.tabAgents.isEmpty)
    }

    func testClosingPaneDropsTabAgentRecord() throws {
        let fixture = try makeManagerWithTabAgent()
        fixture.manager.closePane(fixture.pane, in: fixture.workspace)
        XCTAssertTrue(fixture.manager.tabAgents.isEmpty)
    }

    func testDeletingWorkspaceDropsTabAgentRecord() throws {
        let fixture = try makeManagerWithTabAgent()
        fixture.manager.deleteWorkspace(fixture.workspace)
        XCTAssertTrue(fixture.manager.tabAgents.isEmpty)
    }

    func testTransferKeepsTabAgentRecord() throws {
        let fixture = try makeManagerWithTabAgent()
        let other = try fixture.manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        XCTAssertTrue(try fixture.manager.transfer(.pane(fixture.pane), to: other))
        XCTAssertEqual(fixture.manager.tabAgents, [fixture.record])
    }

    func testLaunchDropsOrphanTabAgents() throws {
        let source = makeManager()
        let workspace = try source.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let pane = try XCTUnwrap(source.workspace(workspace)?.selectedTab?.activePaneID)
        let valid = makeTabAgent(pointingTo: pane, in: workspace)
        let orphan = makeTabAgent(pointingTo: PaneID(), in: workspace)
        var document = source.document
        document.tabAgents = LossyArray([orphan, valid])

        let relaunched = makeManager(document: document)

        XCTAssertEqual(relaunched.tabAgents, [valid])
    }

    // MARK: - 背景 Tab 與 Tab agent 查詢

    private let backgroundLaunch = SessionLaunch(
        command: "claude", environment: ["SPLEX_TASK_PROMPT": "請寫測試", "SPLEX_TAB_NAME": "write-tests"])

    /// 開背景 Tab 並登記紀錄；回傳新窗格與紀錄。
    private func openTabAgent(
        _ manager: WorkspaceManager, in workspace: WorkspaceID, agent: TaskAgent = .claude
    ) throws -> (pane: AgentPane, record: TabAgentModel) {
        let pane = try manager.openBackgroundTab(
            in: workspace, workingDirectory: "/work/a", launch: backgroundLaunch).get()
        let record = TabAgentModel(
            id: TabAgentID(), paneID: pane.pane, name: "write-tests", agentType: agent, workingDirectory: "/work/a",
            origin: TaskOrigin(workspaceID: workspace, paneID: PaneID(), workspaceName: "A"),
            createdAt: Date(timeIntervalSince1970: 100))
        manager.addTabAgent(record)
        return (pane, record)
    }

    func testBackgroundTabKeepsSelection() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        _ = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        manager.selectWorkspace(a)
        let tabsBefore = try XCTUnwrap(manager.workspace(a)?.tabs)
        let selectedTab = manager.workspace(a)?.selectedTabID

        let pane = try manager.openBackgroundTab(in: a, workingDirectory: "/work/a", launch: backgroundLaunch).get()

        let workspace = try XCTUnwrap(manager.workspace(a))
        XCTAssertEqual(workspace.tabs.count, tabsBefore.count + 1)
        XCTAssertEqual(workspace.tabs.last?.activePaneID, pane.pane)
        XCTAssertEqual(workspace.tabs.last?.paneSessions[pane.pane], pane.sessionID)
        XCTAssertEqual(workspace.selectedTabID, selectedTab)
        XCTAssertEqual(manager.selectedWorkspace?.id, a)
        let configuration = try XCTUnwrap(engine.createdSessions.last?.configuration)
        XCTAssertEqual(configuration.command, backgroundLaunch.command)
        XCTAssertEqual(configuration.environment["SPLEX_TASK_PROMPT"], "請寫測試")
        XCTAssertEqual(configuration.environment["SPLEX_TAB_NAME"], "write-tests")
    }

    func testBackgroundTabCommitsOnce() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        var changes: [WorkspaceChange] = []
        manager.onChange = { changes.append($0) }

        _ = try manager.openBackgroundTab(in: a, workingDirectory: "/work/a", launch: backgroundLaunch).get()
        XCTAssertEqual(changes.filter { $0 == .content(a) }.count, 1, "成功時只通知一次")

        changes.removeAll()
        engine.failNextSession = true
        _ = manager.openBackgroundTab(in: a, workingDirectory: "/work/a", launch: backgroundLaunch)
        XCTAssertEqual(changes.filter { $0 == .content(a) }.count, 1, "失敗回滾時也只通知一次")
    }

    func testBackgroundTabRollsBackWhenSessionFails() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let before = try XCTUnwrap(manager.workspace(a))
        engine.failNextSession = true

        let result = manager.openBackgroundTab(in: a, workingDirectory: "/work/a", launch: backgroundLaunch)

        guard case .failure(.sessionFailed(let reason)) = result else {
            return XCTFail("應該回傳 sessionFailed：\(result)")
        }
        XCTAssertFalse(reason.isEmpty)
        let after = try XCTUnwrap(manager.workspace(a))
        XCTAssertEqual(after.tabs.count, before.tabs.count)
        XCTAssertEqual(after.sessions.count, before.sessions.count)
        XCTAssertEqual(after.selectedTabID, before.selectedTabID)
    }

    func testBackgroundTabFailsWhenWorkspaceMissing() {
        let manager = makeManager()
        let result = manager.openBackgroundTab(in: WorkspaceID(), workingDirectory: "/work/a", launch: backgroundLaunch)
        XCTAssertEqual(result, .failure(.workspaceNotFound))
    }

    func testBackgroundTabSelectsWhenNothingSelected() throws {
        let workspace = WorkspaceModel(
            id: WorkspaceID(), name: "A", projectID: nil, workingDirectory: "/work/a",
            createdAt: Date(), updatedAt: Date())
        let manager = makeManager(document: WorkspaceDocument(workspaces: [workspace]))
        XCTAssertNil(manager.workspace(workspace.id)?.selectedTabID)

        _ = try manager.openBackgroundTab(in: workspace.id, workingDirectory: "/work/a", launch: backgroundLaunch).get()

        let updated = try XCTUnwrap(manager.workspace(workspace.id))
        XCTAssertEqual(updated.selectedTabID, updated.tabs.last?.id)
    }

    func testAgentPaneOfTabAgentNeedsSameAgentInForeground() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let opened = try openTabAgent(manager, in: a)
        let session = try XCTUnwrap(engine.createdSessions.last)

        XCTAssertNil(manager.agentPane(ofTabAgent: opened.record), "前景沒有 agent")
        session.codingAgent = .codex
        XCTAssertNil(manager.agentPane(ofTabAgent: opened.record), "前景是別的 agent")
        session.codingAgent = .claude
        XCTAssertEqual(manager.agentPane(ofTabAgent: opened.record), opened.pane)
    }

    func testTabAgentSurvivesSessionRestart() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let opened = try openTabAgent(manager, in: a)
        let oldSession = try XCTUnwrap(engine.createdSessions.last)
        manager.terminateSessions(in: a)

        manager.restartSession(in: opened.pane.pane, workspaceID: a)

        let newSession = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertFalse(newSession === oldSession)
        newSession.codingAgent = .claude
        let found = try XCTUnwrap(manager.agentPane(ofTabAgent: opened.record))
        XCTAssertEqual(found.pane, opened.pane.pane)
        XCTAssertNotEqual(found.sessionID, opened.pane.sessionID)
    }

    func testRestartingTabAgentPaneDoesNotReplayPrompt() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let opened = try openTabAgent(manager, in: a)
        manager.terminateSessions(in: a)

        manager.restartSession(in: opened.pane.pane, workspaceID: a)

        let restarted = try XCTUnwrap(engine.createdSessions.last?.configuration)
        XCTAssertNil(restarted.command)
        XCTAssertNil(restarted.environment["SPLEX_TASK_PROMPT"])
    }

    func testLocationFollowsTransfer() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        manager.newTab(in: a)
        let opened = try openTabAgent(manager, in: a)

        XCTAssertEqual(
            manager.location(ofTabAgent: opened.record),
            TabAgentLocation(workspaceID: a, workspaceName: "A", tabNumber: 3, sessionID: opened.pane.sessionID))
        let tabID = try XCTUnwrap(manager.workspace(a)?.tabs.last?.id)
        XCTAssertTrue(try manager.transfer(.tab(tabID), to: b))

        XCTAssertEqual(
            manager.location(ofTabAgent: opened.record),
            TabAgentLocation(workspaceID: b, workspaceName: "B", tabNumber: 2, sessionID: opened.pane.sessionID))
    }

    func testAgentPaneRunningSkipsTabAgentPanes() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let ordinary = try XCTUnwrap(manager.workspace(a)?.selectedTab?.activePaneID)
        let ordinarySession = try XCTUnwrap(manager.workspace(a)?.selectedTab?.paneSessions[ordinary])
        let opened = try openTabAgent(manager, in: a)
        engine.createdSessions.first?.codingAgent = .claude
        engine.createdSessions.last?.codingAgent = .claude
        // 讓 Tab agent 窗格成為作用中的窗格：選取它所在的 Tab。
        let tabID = try XCTUnwrap(manager.workspace(a)?.tabs.last?.id)
        manager.selectTab(tabID, in: a)

        XCTAssertEqual(
            manager.agentPane(running: .claude, in: a), AgentPane(pane: ordinary, sessionID: ordinarySession))

        engine.createdSessions.first?.codingAgent = nil
        XCTAssertNil(manager.agentPane(running: .claude, in: a), "只剩 Tab agent 窗格時不回傳")
        XCTAssertEqual(opened.pane.sessionID, manager.workspace(a)?.tabs.last?.paneSessions[opened.pane.pane])
    }

    func testWorkspaceStatusExcludingTabAgents() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        engine.createdSessions.first?.isAtShellPrompt = true
        _ = try openTabAgent(manager, in: a)
        engine.createdSessions.last?.isAtShellPrompt = false

        XCTAssertEqual(manager.status(ofWorkspace: a), .running)
        XCTAssertEqual(manager.status(ofWorkspaceExcludingTabAgents: a), .idle)
        XCTAssertNil(manager.status(ofWorkspaceExcludingTabAgents: WorkspaceID()))
    }

    func testTabAgentsUnderPath() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkspaceManagerTests-\(UUID().uuidString)")
        let real = base.appendingPathComponent("worktree")
        let link = base.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        func register(_ directory: String) throws -> TabAgentModel {
            let pane = try manager.openBackgroundTab(in: a, workingDirectory: "/work/a", launch: backgroundLaunch).get()
            let record = TabAgentModel(
                id: TabAgentID(), paneID: pane.pane, name: directory, agentType: .claude, workingDirectory: directory,
                origin: TaskOrigin(workspaceID: a, paneID: PaneID(), workspaceName: "A"), createdAt: Date())
            manager.addTabAgent(record)
            return record
        }
        let app = try register("/w/app")
        let sub = try register("/w/app/sub")
        _ = try register("/w/app-2")
        let viaLink = try register(link.path)

        XCTAssertEqual(manager.tabAgents(under: "/w/app").map(\.id), [app.id, sub.id])
        XCTAssertEqual(manager.tabAgents(under: real.path).map(\.id), [viaLink.id])
    }

    func testTabAgentsUnderPathIsEmptyWithoutRecords() {
        XCTAssertEqual(makeManager().tabAgents(under: "/w/app"), [])
    }

    func testDirectoryExistsAtPathUsesInjectedCheck() {
        let manager = makeManager()
        XCTAssertTrue(manager.directoryExists(atPath: "/work/a"))
        XCTAssertFalse(manager.directoryExists(atPath: "/work/missing"))
    }
}

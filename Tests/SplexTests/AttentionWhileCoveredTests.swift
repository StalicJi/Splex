import AppKit
import XCTest
@testable import Splex

/// 終端機被 Git 歷史或審閱蓋住時，Manager 不能把它當成「使用者正在看」。
@MainActor
final class AttentionWhileCoveredTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var changes: [WorkspaceChange] = []
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    private func makeManager() -> WorkspaceManager {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/a"].contains($0) },
            isAppActive: { true })
        manager.onChange = { [unowned self] in self.changes.append($0) }
        return manager
    }

    /// 建立一個 Workspace（選取中），回傳它與作用中窗格的 Session。
    private func makeSelectedWorkspace(in manager: WorkspaceManager) throws -> (id: WorkspaceID, active: SessionID) {
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let workspace = try XCTUnwrap(manager.workspace(id))
        let tab = try XCTUnwrap(workspace.selectedTab)
        return (id, try XCTUnwrap(tab.paneSessions[tab.activePaneID]))
    }

    // MARK: - 測試

    func testAgentAlertWhileCoveredIsRaised() throws {
        let manager = makeManager()
        let (_, active) = try makeSelectedWorkspace(in: manager)
        manager.isTerminalCovered = { true }

        XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: active))
        XCTAssertEqual(manager.attentionCount, 1)
    }

    func testUncoveringClearsNoticeOfNowVisibleTerminal() throws {
        let manager = makeManager()
        let (_, active) = try makeSelectedWorkspace(in: manager)
        manager.isTerminalCovered = { true }
        manager.raiseAgentAlert(.waiting("等你授權"), for: active)
        changes.removeAll()

        manager.isTerminalCovered = { false }
        manager.terminalCoverageDidChange()

        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertTrue(changes.contains(.attention))
    }

    func testCoverageChangeWithoutNoticeChangeSendsNothing() throws {
        let manager = makeManager()
        _ = try makeSelectedWorkspace(in: manager)
        changes.removeAll()

        manager.terminalCoverageDidChange()

        XCTAssertFalse(changes.contains(.attention))
    }

    func testClearAnsweredNoticesKeepsOtherKinds() throws {
        let manager = makeManager()
        let (id, first) = try makeSelectedWorkspace(in: manager)
        manager.newTab(in: id)
        let tab = try XCTUnwrap(manager.workspace(id)?.selectedTab)
        let second = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        XCTAssertNotEqual(first, second)
        manager.isTerminalCovered = { true }
        manager.raiseAgentAlert(.answered("好了", at: Date()), for: first)
        manager.raiseAgentAlert(.waiting("等你授權"), for: second)
        changes.removeAll()

        manager.clearAnsweredNotices(in: id)

        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(manager.attentionNotices.first?.sessionID, second)
        XCTAssertTrue(changes.contains(.attention))
    }

    /// 被蓋住的終端機取得焦點（例如點到它、或程式交焦點）仍切換作用中窗格，但使用者看不到它，提示不能清掉。
    func testFocusWhileCoveredSetsActivePaneButKeepsNotice() throws {
        let manager = makeManager()
        let (id, first) = try makeSelectedWorkspace(in: manager)
        let firstPane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(firstPane, placement: .right, in: id)
        XCTAssertNotEqual(manager.workspace(id)?.selectedTab?.activePaneID, firstPane, "前提：分割後新窗格是作用中")
        manager.isTerminalCovered = { true }
        XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: first))

        try XCTUnwrap(manager.liveSession(first) as? FakeTerminalSession).simulateFocus()

        XCTAssertEqual(manager.workspace(id)?.selectedTab?.activePaneID, firstPane, "作用中窗格照常切換")
        XCTAssertEqual(manager.attentionCount, 1, "被蓋住時取得焦點不算看過")
    }

    /// 被蓋住的作用中終端機不算「畫面上」：它有提示時 ⇧⌘U 要能跳過去（離開審閱、關掉 Git 歷史）。
    func testJumpTargetsCoveredActiveTerminalWithNotice() throws {
        let manager = makeManager()
        let (_, active) = try makeSelectedWorkspace(in: manager)
        manager.isTerminalCovered = { true }
        XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: active))

        XCTAssertEqual(manager.nextAttentionTarget(), active)
    }

    // MARK: - 主視窗整合

    /// 唯一的任務審閱中、它的 claude 要授權：⇧⌘U 離開審閱，終端機露出來而且拿到焦點。
    func testJumpFromReviewRevealsCoveredTaskTerminal() throws {
        engine.makeFocusView = { FocusableView() }
        let manager = makeManager()
        let (id, active) = try makeSelectedWorkspace(in: manager)
        let task = TaskModel(
            id: TaskID(), name: "A", prompt: "把登入修好", repositoryRoot: "/work/a", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/a",
            worktreePath: "/work/a", workspaceID: id, state: .working, createdAt: Date())
        let tasks = TaskManager(
            workspaces: manager, git: FakeTaskGit(), document: TaskDocument(tasks: [task]), save: { _ in })
        let controller = MainWindowController(
            manager: manager, tasks: tasks, makeGitRepository: { _ in NotARepository() })
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        let session = try XCTUnwrap(manager.liveSession(active) as? FakeTerminalSession)
        tasks.startReview(task.id)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: active), "審閱蓋住終端機，提示照常記下")

        XCTAssertTrue(NSApp.sendAction(#selector(MainWindowController.jumpToAttention(_:)), to: controller, from: nil))

        XCTAssertEqual(tasks.task(task.id)?.state, .working)
        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertFalse(session.view.isHiddenOrHasHiddenAncestor, "終端機露出來")
        XCTAssertEqual((window.firstResponder as? NSView)?.isDescendant(of: session.view), true,
                       "焦點在終端機，現在是 \(String(describing: window.firstResponder))")
    }

    func testBellWhileGitHistoryOpenIsRaisedAndClearedOnClose() throws {
        let manager = makeManager()
        let (_, active) = try makeSelectedWorkspace(in: manager)
        let controller = MainWindowController(manager: manager, makeGitRepository: { _ in NotARepository() })
        self.controller = controller
        let content = try contentController(of: try XCTUnwrap(controller.window))
        content.setGitHistoryVisible(true)
        XCTAssertTrue(controller.isShowingGitHistory)

        let session = try XCTUnwrap(manager.liveSession(active) as? FakeTerminalSession)
        XCTAssertTrue(session.simulateAttention(.bell), "Git 歷史蓋住作用中終端機，響鈴照常提示")
        XCTAssertEqual(manager.attentionCount, 1)

        content.setGitHistoryVisible(false)
        XCTAssertEqual(manager.attentionCount, 0, "關掉 Git 歷史、終端機露出來就算看過")
    }

    private func contentController(of window: NSWindow) throws -> WorkspaceContentViewController {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems.lazy.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
    }
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

/// 不是 repo 的目錄：Git 歷史只顯示空狀態，不跑真的 git。
private struct NotARepository: GitRepository {
    func refs() async throws -> GitRefs { throw GitError.notARepository }
    func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit] { throw GitError.notARepository }
    func commitDetail(sha: String) async throws -> GitCommitDetail { throw GitError.notARepository }
    func diff(of change: GitFileChange, in commit: GitCommit) async throws -> GitDiff { throw GitError.notARepository }
    func tree(sha: String, directory: String) async throws -> [GitTreeEntry] { throw GitError.notARepository }
    func fileContent(sha: String, path: String) async throws -> GitFileContent { throw GitError.notARepository }
}

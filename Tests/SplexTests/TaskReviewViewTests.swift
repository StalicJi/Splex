import AppKit
import XCTest
@testable import Splex

/// 審閱畫面：摘要列、與 Git 歷史互斥、終端機隱藏但不 resize、⌘R 與 Esc。使用假 git 與假終端機引擎。
@MainActor
final class TaskReviewViewTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private var controller: MainWindowController?
    private var tasks: TaskManager!

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    private func makeController(state: TaskState = .reviewing) throws -> (MainWindowController, NSWindow, TaskModel) {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/app.worktrees/fix-login" })
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: state, createdAt: Date())
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let controller = MainWindowController(manager: workspaces, tasks: tasks)
        self.controller = controller
        return (controller, try XCTUnwrap(controller.window), task)
    }

    private func setReview(files: Int, insertions: Int, deletions: Int, ahead: Int) {
        git.review = TaskReview(
            mergeBase: String(repeating: "a", count: 40),
            changes: (0..<files).map { GitFileChange(status: .modified, path: "f\($0).txt", oldPath: nil) },
            insertions: insertions, deletions: deletions, baseAheadCount: ahead)
    }

    func testSummaryShowsCountsAndBaseAhead() throws {
        setReview(files: 12, insertions: 340, deletions: 58, ahead: 3)
        let (_, window, _) = try makeController()

        waitUntil("摘要列顯示數量") {
            self.texts(in: window).contains("修改 12 個檔案  +340 −58  ·  main 已前進 3 個 commit")
        }

        setReview(files: 1, insertions: 2, deletions: 0, ahead: 0)
        try button("重新整理", in: window).performClick(nil)
        waitUntil("基底沒有前進時不顯示那一段") { self.texts(in: window).contains("修改 1 個檔案  +2 −0") }
    }

    func testReviewHidesTerminalsWithoutResizing() throws {
        let (_, window, task) = try makeController(state: .working)
        window.contentView?.layoutSubtreeIfNeeded()
        let terminalArea = try XCTUnwrap(descendants(of: TerminalAreaView.self, in: window.contentView).first)
        let frame = terminalArea.frame

        let tabStrip = try XCTUnwrap(window.toolbar?.items.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem }?.view)
        XCTAssertFalse(tabStrip.isHidden)

        tasks.startReview(task.id)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(terminalArea.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(terminalArea.frame, frame, "隱藏不改變終端機大小")
        XCTAssertFalse(engine.createdSessions.contains { $0.isClosed }, "claude 繼續在背景執行")
        XCTAssertTrue(tabStrip.isHidden, "審閱時標題列的 Tab 跟著終端機隱藏")

        tasks.resumeWork(task.id)
        XCTAssertFalse(terminalArea.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(tabStrip.isHidden)
    }

    func testReviewAndGitHistoryAreExclusive() throws {
        let (controller, window, task) = try makeController()

        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.isShowingGitHistory)
        XCTAssertEqual(tasks.task(task.id)?.state, .working, "開 Git 歷史時審閱回到進行中")

        let bar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        try button("審閱變更", in: bar).performClick(nil)
        XCTAssertFalse(controller.isShowingGitHistory, "審閱時關掉 Git 歷史")
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
    }

    func testRefreshAndEscape() throws {
        let (_, window, task) = try makeController()
        waitUntil("第一次讀取") { self.git.callNames().filter { $0 == "review" }.count == 1 }
        let review = try XCTUnwrap(descendants(of: NSView.self, in: window.contentView)
            .first { $0.identifier?.rawValue == "TaskReview" })

        let refresh = try button("重新整理", in: window)
        XCTAssertEqual(refresh.keyEquivalent, "r")
        XCTAssertEqual(refresh.keyEquivalentModifierMask, .command)
        refresh.performClick(nil)
        waitUntil("再讀一次") { self.git.callNames().filter { $0 == "review" }.count == 2 }

        review.cancelOperation(nil)
        XCTAssertEqual(tasks.task(task.id)?.state, .working, "Esc 等同繼續修改")
    }

    func testEmptyReviewShowsMessage() throws {
        setReview(files: 0, insertions: 0, deletions: 0, ahead: 0)
        let (_, window, _) = try makeController()

        waitUntil("沒有修改時顯示說明") { self.texts(in: window).contains("這個任務還沒有修改。") }
    }

    // MARK: - 輔助

    private func texts(in window: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: window.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in root: Any) throws -> NSButton {
        let view = (root as? NSWindow)?.contentView ?? root as? NSView
        return try XCTUnwrap(descendants(of: NSButton.self, in: view)
            .first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }, "找不到按鈕「\(title)」")
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

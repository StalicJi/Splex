import AppKit
import XCTest
@testable import Splex

/// 「任務」選單的動作與啟用條件。使用假 git 與假終端機引擎。
/// 按鍵本身（⌥⌘R、⇧⌘M）無法在 XCTest 驗證，列入實機驗收；這裡用 `sendAction` 與 `validateMenuItem`。
@MainActor
final class TaskMenuTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private let book = ReviewCommentBook()
    private var controller: MainWindowController?
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var appWorkspaceID: WorkspaceID!

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        try await super.tearDown()
    }

    /// 建立「App」與任務「Fix Login」兩個 Workspace，選取任務那個。
    private func makeController(taskState: TaskState = .working) throws -> (MainWindowController, NSWindow, TaskModel) {
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/app", "/work/app.worktrees/fix-login"].contains($0) })
        appWorkspaceID = try workspaces.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: taskState, createdAt: Date())
        tasks = TaskManager(workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, tasks: tasks, reviewComments: book,
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return (controller, try XCTUnwrap(controller.window), task)
    }

    /// 依 selector 驗證一個臨時選單項目，回傳啟用與否與驗證後的標題。
    private func validate(_ action: Selector, title: String = "") -> (isEnabled: Bool, title: String) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        let isEnabled = controller?.validateMenuItem(item) ?? false
        return (isEnabled, item.title)
    }

    private func send(_ action: Selector) {
        XCTAssertTrue(NSApp.sendAction(action, to: controller, from: nil), "\(action) 沒有被處理")
    }

    // MARK: - 審閱

    func testReviewMenuTogglesAndValidates() throws {
        let (_, _, task) = try makeController()
        let toggle = #selector(MainWindowController.toggleReview(_:))
        XCTAssertEqual(validate(toggle).title, "審閱變更")
        XCTAssertTrue(validate(toggle).isEnabled)

        send(toggle)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertEqual(validate(toggle).title, "回到終端機")
        XCTAssertTrue(validate(toggle).isEnabled)

        send(toggle)
        XCTAssertEqual(tasks.task(task.id)?.state, .working)
        XCTAssertEqual(validate(toggle).title, "審閱變更")
    }

    func testTaskItemsDisabledOutsideTaskWorkspace() throws {
        let (_, _, _) = try makeController(taskState: .reviewing)
        workspaces.selectWorkspace(appWorkspaceID)
        for action in [
            #selector(MainWindowController.toggleReview(_:)), #selector(MainWindowController.pasteReviewFeedback(_:)),
            #selector(MainWindowController.mergeSelectedTask(_:)),
            #selector(MainWindowController.retrySelectedTaskCleanup(_:)),
            #selector(MainWindowController.discardSelectedTask(_:)),
            #selector(MainWindowController.forgetSelectedTask(_:)),
        ] {
            XCTAssertFalse(validate(action).isEnabled, "\(action)")
        }
        XCTAssertTrue(validate(#selector(MainWindowController.newTask(_:))).isEnabled)
    }

    func testReviewMenuDisabledForCleanupFailedAndMissing() throws {
        for state in [TaskState.missing, .cleanupFailed(step: .removeWorktree, message: "locked")] {
            let (_, window, _) = try makeController(taskState: state)
            defer { closeWindow(window) }
            XCTAssertFalse(validate(#selector(MainWindowController.toggleReview(_:))).isEnabled, "\(state)")
            XCTAssertFalse(validate(#selector(MainWindowController.mergeSelectedTask(_:))).isEnabled)
            XCTAssertTrue(validate(#selector(MainWindowController.discardSelectedTask(_:))).isEnabled)
            XCTAssertTrue(validate(#selector(MainWindowController.forgetSelectedTask(_:))).isEnabled)
        }
    }

    func testReviewMenuDisabledWhileAwaitingMerge() throws {
        let (_, window, _) = try makeController(taskState: .awaitingMerge)
        defer { closeWindow(window) }
        XCTAssertFalse(validate(#selector(MainWindowController.toggleReview(_:))).isEnabled)
        XCTAssertFalse(validate(#selector(MainWindowController.mergeSelectedTask(_:))).isEnabled)
        XCTAssertFalse(validate(#selector(MainWindowController.forgetSelectedTask(_:))).isEnabled)
        XCTAssertTrue(validate(#selector(MainWindowController.discardSelectedTask(_:))).isEnabled)
    }

    func testRetryCleanupOnlyWhenCleanupFailed() throws {
        let (_, failedWindow, _) = try makeController(
            taskState: .cleanupFailed(step: .removeWorktree, message: "locked"))
        XCTAssertTrue(validate(#selector(MainWindowController.retrySelectedTaskCleanup(_:))).isEnabled)
        closeWindow(failedWindow)
        _ = try makeController(taskState: .missing)
        XCTAssertFalse(validate(#selector(MainWindowController.retrySelectedTaskCleanup(_:))).isEnabled)
    }

    // MARK: - 合併

    func testMergeMenuOnlyEnabledWhileReviewing() throws {
        let (_, window, task) = try makeController()
        let merge = #selector(MainWindowController.mergeSelectedTask(_:))
        XCTAssertFalse(validate(merge).isEnabled, "進行中不能合併")
        XCTAssertFalse(validate(#selector(MainWindowController.forgetSelectedTask(_:))).isEnabled)

        tasks.startReview(task.id)
        XCTAssertTrue(validate(merge).isEnabled)
        send(merge)
        waitUntil("開始合併檢查") { self.git.callNames().contains("branchExists") }
        // 合併檢查結束後會留下 sheet 或結果；等它出現並關閉，避免 tearDown 時才冒出來。
        waitUntil("合併流程停下來（出現 sheet）") { window.attachedSheet != nil }
        window.attachedSheet.map(window.endSheet)
    }

    // MARK: - 貼上審閱意見

    func testPasteFeedbackMenuEnabledOnlyWithComments() throws {
        let (_, _, task) = try makeController(taskState: .reviewing)
        let paste = #selector(MainWindowController.pasteReviewFeedback(_:))
        XCTAssertFalse(validate(paste).isEnabled, "沒有意見")

        let diff = GitOutputParser.diff(from: "@@ -10,3 +10,4 @@ f\n a\n b\n+c\n d\n", isTruncated: false)
        let rows = GitDiffLayout.unified(diff)
        let row = try XCTUnwrap(rows.firstIndex { $0.new?.number == 12 })
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: rows, selection: IndexSet(integer: row), clickedSide: nil))
        book.save(ReviewComment(
            change: GitFileChange(status: .modified, path: "f0.txt", oldPath: nil), anchor: anchor, body: "要處理"),
            for: task.id)
        XCTAssertTrue(validate(paste).isEnabled)

        tasks.resumeWork(task.id)
        XCTAssertFalse(validate(paste).isEnabled, "不在審閱中")
    }

    // MARK: - 丟棄

    func testDiscardMenuShowsSameConfirmationAsTaskBar() throws {
        let (_, window, _) = try makeController()
        send(#selector(MainWindowController.discardSelectedTask(_:)))
        waitUntil("顯示丟棄任務的確認") { window.attachedSheet != nil }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertTrue(texts(in: sheet.contentView).contains { $0.contains("要丟棄任務「Fix Login」嗎？") })
    }

    private func closeWindow(_ window: NSWindow) {
        window.attachedSheet.map(window.endSheet)
        window.orderOut(nil)
    }

    private func texts(in root: NSView?) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    // MARK: - 執行／停止檢查、顯示／隱藏簡報

    func testToggleCheckTitleAndEnablement() throws {
        let (controller, _, task) = try makeController()
        let toggle = #selector(MainWindowController.toggleTaskCheck(_:))
        XCTAssertEqual(validate(toggle, title: "x").title, "執行檢查")
        XCTAssertFalse(validate(toggle).isEnabled, "沒有設定檢查時停用")

        workspaces.saveTestCheck(forRepository: "/work/app")
        XCTAssertTrue(validate(toggle).isEnabled)

        send(toggle)
        XCTAssertTrue(controller.taskChecks.isRunningOrQueued(task.id), "選單排入檢查")
        XCTAssertEqual(validate(toggle).title, "停止檢查")
        XCTAssertTrue(validate(toggle).isEnabled, "執行中可以停止")

        send(toggle)
        // 假的 worktree 不存在，這次檢查會記成無法開始；停止或結束後標題都回到「執行檢查」。
        waitUntil("停止後回到執行檢查") { !controller.taskChecks.isRunningOrQueued(task.id) }
        XCTAssertEqual(validate(toggle).title, "執行檢查")

        workspaces.selectWorkspace(appWorkspaceID)
        XCTAssertFalse(validate(toggle).isEnabled, "不是任務 Workspace 時停用")

        let taskMenu = try XCTUnwrap(MainMenu.make().items.compactMap(\.submenu).first { $0.title == "任務" })
        let titles = taskMenu.items.map(\.title)
        let checkIndex = try XCTUnwrap(taskMenu.items.firstIndex { $0.action == toggle })
        XCTAssertLessThan(checkIndex, try XCTUnwrap(titles.firstIndex(of: "合併…")), "在「合併…」之前")
    }

    func testToggleBriefOnlyWhileReviewing() throws {
        let (_, _, task) = try makeController()
        let toggle = #selector(MainWindowController.toggleTaskBrief(_:))
        XCTAssertFalse(validate(toggle).isEnabled, "進行中停用")

        tasks.startReview(task.id)
        XCTAssertTrue(validate(toggle).isEnabled, "審閱中啟用")

        workspaces.selectWorkspace(appWorkspaceID)
        XCTAssertFalse(validate(toggle).isEnabled, "不是任務 Workspace 時停用")

        let viewMenu = try XCTUnwrap(MainMenu.make().items.compactMap(\.submenu).first { $0.title == "顯示方式" })
        XCTAssertTrue(viewMenu.items.contains { $0.action == toggle && $0.title == "顯示／隱藏簡報" })
    }

    // MARK: - 編輯檢查

    func testEditChecksEnabledForTaskAndLinkedWorkspace() throws {
        let (_, window, _) = try makeController()
        let editChecks = #selector(MainWindowController.editTaskChecks(_:))
        XCTAssertTrue(validate(editChecks).isEnabled, "任務 Workspace 編輯該任務 repository 的檢查")

        workspaces.selectWorkspace(appWorkspaceID)
        XCTAssertFalse(validate(editChecks).isEnabled, "沒有關聯 Project 的一般 Workspace 停用")

        let projectID = workspaces.saveCheckSettings(ProjectCheckSettings(), forRepository: "/work/app")
        workspaces.linkWorkspace(appWorkspaceID, toProject: projectID)
        XCTAssertTrue(validate(editChecks).isEnabled, "已關聯 Project 的一般 Workspace 編輯那個 Project")

        send(editChecks)
        XCTAssertNotNil(window.attachedSheet)
        let taskMenu = try XCTUnwrap(MainMenu.make().items.compactMap(\.submenu).first { $0.title == "任務" })
        XCTAssertTrue(taskMenu.items.contains { $0.action == editChecks && $0.title == "編輯檢查…" })
    }

    // MARK: - 主管

    func testSupervisorMenuTitleDependsOnBinding() throws {
        let (controller, _, _) = try makeController()
        let edit = #selector(MainWindowController.editSupervisor(_:))
        let remove = #selector(MainWindowController.removeSupervisor(_:))
        workspaces.selectWorkspace(appWorkspaceID)
        XCTAssertFalse(validate(edit).isEnabled, "沒有關聯 Project 的 Workspace 停用")

        let projectID = workspaces.saveCheckSettings(ProjectCheckSettings(), forRepository: "/work/app")
        workspaces.linkWorkspace(appWorkspaceID, toProject: projectID)
        XCTAssertTrue(validate(edit).isEnabled)
        XCTAssertEqual(validate(edit).title, "設定主管…")
        let hidden = NSMenuItem(title: "移除主管…", action: remove, keyEquivalent: "")
        XCTAssertFalse(controller.validateMenuItem(hidden), "沒有主管時不能移除")
        XCTAssertTrue(hidden.isHidden)

        workspaces.saveSupervisorBinding(SupervisorBinding(directory: "/tmp/sup"), forRepository: "/work/app")
        XCTAssertEqual(validate(edit).title, "編輯主管…")
        let shown = NSMenuItem(title: "移除主管…", action: remove, keyEquivalent: "")
        XCTAssertTrue(controller.validateMenuItem(shown))
        XCTAssertFalse(shown.isHidden)

        let taskMenu = try XCTUnwrap(MainMenu.make().items.compactMap(\.submenu).first { $0.title == "任務" })
        XCTAssertTrue(taskMenu.items.contains { $0.action == edit })
        XCTAssertTrue(taskMenu.items.contains { $0.action == remove })
    }
}

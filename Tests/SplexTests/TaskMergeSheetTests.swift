import AppKit
import XCTest
@testable import Splex

/// 從審閱畫面合併：檢查擋下、commit 訊息 sheet、取消、衝突、基底 branch 不見與 commit 失敗。使用假 git。
@MainActor
final class TaskMergeSheetTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private var controller: MainWindowController?
    private var tasks: TaskManager!
    private var task: TaskModel!

    override func tearDown() async throws {
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        try await super.tearDown()
    }

    private func makeController(worktreeExists: Bool = false) throws -> (MainWindowController, NSWindow) {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { $0 == "/work/app.worktrees/fix-login" }, locateConversation: { _ in nil })
        let workspaceID = try workspaces.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: workspaceID, state: .reviewing, createdAt: Date())
        git.headBranches[task.worktreePath] = task.branch
        git.existingBranches = ["main", "task/fix-login"]
        tasks = TaskManager(
            workspaces: workspaces, git: git, document: TaskDocument(tasks: [task]), save: { _ in },
            directoryExists: { _ in worktreeExists })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return (controller, try XCTUnwrap(controller.window))
    }

    private func sheet(in window: NSWindow, _ description: String) throws -> NSWindow {
        waitUntil(description) { window.attachedSheet != nil }
        return try XCTUnwrap(window.attachedSheet)
    }

    func testHiddenEditsAndInspectionFailureShowMergeError() throws {
        let (controller, window) = try makeController(worktreeExists: true)
        let messages = [
            "還沒有合併，主工作目錄沒有變動。任務有 1 個檔案的修改被 Git 標記隱藏，不會收進合併，之後會隨任務資料夾一起刪除：config/local.json\n"
                + "請在任務的終端機對每個檔案分兩次執行：\n"
                + "git update-index --no-assume-unchanged -- <檔案>\n"
                + "git update-index --no-skip-worktree -- <檔案>\n"
                + "要收進合併就接著 git add、commit；不要就還原檔案。處理完再合併一次。",
            "還沒有合併，主工作目錄沒有變動。無法檢查任務有沒有被 Git 標記隱藏的修改。原因：fatal: filter failed",
        ]
        for (index, expected) in messages.enumerated() {
            git.hiddenChangesValue = index == 0 ? ["config/local.json"] : []
            if index == 1 {
                git.fail("hiddenWorktreeChanges", with: GitError.commandFailed(stderr: "fatal: filter failed"))
            }
            controller.mergeTask(task.id)
            let alert = try sheet(in: window, "顯示無法合併的原因")
            func text(in view: NSView) -> [String] {
                (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap(text)
            }
            let detail = text(in: try XCTUnwrap(alert.contentView)).joined(separator: "\n")
            XCTAssertTrue(detail.contains("無法合併「Fix Login」"), detail)
            XCTAssertTrue(detail.contains(expected), detail)
            XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
            XCTAssertFalse(tasks.isBusy(task.id))
            XCTAssertFalse(git.callNames().contains("commitAll"))
            window.endSheet(alert)
            waitUntil("錯誤視窗已關閉") { window.attachedSheet == nil }
        }
    }

    func testBlockedMergeShowsReasonWithoutWriting() throws {
        let (controller, window) = try makeController()
        git.review = TaskReview(mergeBase: "a", changes: [GitFileChange(status: .modified, path: "a.txt", oldPath: nil)],
                                insertions: 1, deletions: 0, baseAheadCount: 0)
        git.mainStatus = MainTreeStatus(branch: "main", stagedPaths: [], unstagedOrUntrackedPaths: ["a.txt"])

        controller.mergeTask(task.id)

        let alert = try sheet(in: window, "顯示擋下的原因")
        XCTAssertTrue(texts(in: alert).contains { $0.contains("a.txt") }, "\(texts(in: alert))")
        XCTAssertFalse(git.callNames().contains("commitAll") || git.callNames().contains("squashMerge"), "檢查沒過不寫入")
    }

    func testMergeSheetPrefillsMessageAndCommits() throws {
        let (controller, window) = try makeController()

        controller.mergeTask(task.id)
        let mergeSheet = try sheet(in: window, "顯示 commit 訊息 sheet")
        let editor = try messageEditor(in: mergeSheet)
        waitUntil("預填訊息") { editor.string == "Fix Login\n\n把登入修好" }

        editor.string = "修登入（調整）"
        try button("合併", in: mergeSheet).performClick(nil)

        waitUntil("合併並清理完成") { self.tasks.tasks.isEmpty }
        XCTAssertTrue(git.calls.contains("commit 修登入（調整）"))
        // sheet 在 onMerge 回來後的下一輪才關閉，等它關掉而不是馬上檢查。
        waitUntil("合併後關閉 sheet") { window.attachedSheet == nil }
    }


    private func failedStatus(modifiedPaths: [String] = []) -> TaskCheckStatus {
        let step = TaskCheckStep(checkID: CheckID(), name: "測試", command: "make test", state: .failed(exitCode: 1), duration: 3)
        return TaskCheckStatus(
            phase: .failed(step: 0), isStale: true, modifiedPaths: modifiedPaths, steps: [step],
            startedAt: Date(timeIntervalSince1970: 1_792_000_000), finishedAt: Date(timeIntervalSince1970: 1_792_000_003),
            queuedBehind: nil)
    }

    func testTabAgentWarningText() {
        XCTAssertNil(TaskMergeSheet.tabAgentWarning(count: 0))
        XCTAssertEqual(
            TaskMergeSheet.tabAgentWarning(count: 2),
            "這個 worktree 還有 2 個 Tab agent 開著；合併後 worktree 會被刪除，它們還沒存到合併內容裡的改動會遺失。")
    }

    func testTabAgentWarningShowsWarningIconAndColor() throws {
        let (_, window) = try makeController()
        let warning = try XCTUnwrap(TaskMergeSheet.tabAgentWarning(count: 1))

        TaskMergeSheet.present(
            task: task, message: "m", checkLine: "檢查：✓ 通過", tabAgentWarning: warning, on: window,
            onMerge: { _ in }, onCancel: {})

        let mergeSheet = try sheet(in: window, "顯示 commit 訊息 sheet")
        let labels = descendants(of: NSTextField.self, in: mergeSheet.contentView)
        let warningLabel = try XCTUnwrap(labels.first { $0.stringValue == warning })
        XCTAssertEqual(warningLabel.textColor, TaskMergeSheet.warningColor)
        let icon = try XCTUnwrap(descendants(of: NSImageView.self, in: warningLabel.superview).first, "警告前面有圖示")
        XCTAssertEqual(icon.contentTintColor, TaskMergeSheet.warningColor)
        let checkLabel = try XCTUnwrap(labels.first { $0.stringValue == "檢查：✓ 通過" })
        XCTAssertEqual(checkLabel.textColor, .secondaryLabelColor, "檢查結果那行維持次要灰字")
    }

    func testWarningColorIsLegibleInBothAppearances() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                let ratio = TaskMergeSheet.warningColor.resolvedSRGB
                    .contrastRatio(with: NSColor.windowBackgroundColor.resolvedSRGB)
                XCTAssertGreaterThanOrEqual(ratio, StatusColors.minimumTextContrast, "\(name)")
            }
        }
    }

    func testCheckLine() throws {
        let (controller, window) = try makeController()
        let status = failedStatus()
        controller.checkStatusProvider = { _ in status }

        controller.mergeTask(task.id)

        let mergeSheet = try sheet(in: window, "顯示 commit 訊息 sheet")
        XCTAssertTrue(texts(in: mergeSheet).contains("檢查：✕ 測試失敗（過期）"), "\(texts(in: mergeSheet))")
        XCTAssertFalse(texts(in: mergeSheet).contains { $0.contains("會一起合併") }, "沒有改檔案就不接這句")
    }

    func testNoCheckLineWithoutChecks() throws {
        let (controller, window) = try makeController()

        controller.mergeTask(task.id)

        let mergeSheet = try sheet(in: window, "顯示 commit 訊息 sheet")
        XCTAssertFalse(texts(in: mergeSheet).contains { $0.hasPrefix("檢查：") }, "\(texts(in: mergeSheet))")
    }

    func testModifiedFilesLine() throws {
        let (controller, window) = try makeController()
        let status = failedStatus(modifiedPaths: ["a.txt", "b.txt"])
        controller.checkStatusProvider = { _ in status }

        controller.mergeTask(task.id)

        let mergeSheet = try sheet(in: window, "顯示 commit 訊息 sheet")
        XCTAssertTrue(texts(in: mergeSheet).contains("檢查：✕ 測試失敗（過期）。檢查改了 2 個檔案，會一起合併"), "\(texts(in: mergeSheet))")
    }

    func testMergeWarnsThatTaskTerminalsWillClose() throws {
        let (controller, window) = try makeController()

        controller.mergeTask(task.id)

        let mergeSheet = try sheet(in: window, "顯示 commit 訊息 sheet")
        XCTAssertTrue(texts(in: mergeSheet).contains { $0.contains("會結束這個任務的終端機") }, "\(texts(in: mergeSheet))")
        XCTAssertTrue(texts(in: mergeSheet).contains { $0.contains("main") })
    }

    func testCancellingMergeSheetResetsMerge() throws {
        let (controller, window) = try makeController()
        controller.mergeTask(task.id)
        let mergeSheet = try sheet(in: window, "顯示 commit 訊息 sheet")
        _ = try messageEditor(in: mergeSheet)
        waitUntil("squash 完成") { self.git.callNames().contains("squashMerge") }

        try button("取消", in: mergeSheet).performClick(nil)

        waitUntil("還原 squash") { self.git.callNames().last == "resetMerge" }
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        waitUntil("取消後關閉 sheet") { window.attachedSheet == nil }
    }

    func testConflictAlertListsFilesAndSuggestsRebase() throws {
        let (controller, window) = try makeController()
        git.fail("squashMerge", with: TaskGitError.conflicts(["a.txt", "b.txt"]))

        controller.mergeTask(task.id)

        let alert = try sheet(in: window, "顯示衝突")
        let text = texts(in: alert).joined(separator: "\n")
        XCTAssertTrue(text.contains("a.txt") && text.contains("b.txt"), text)
        XCTAssertTrue(text.contains("請 claude 在任務終端機 rebase 到最新的基底"), text)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
    }

    func testMissingBaseBranchLetsUserPickTarget() throws {
        let (controller, window) = try makeController()
        git.existingBranches = ["dev", "task/fix-login"]
        git.branches = ["dev", "task/fix-login"]

        controller.mergeTask(task.id)
        let alert = try sheet(in: window, "請使用者改選 branch")
        let popup = try XCTUnwrap(descendants(of: NSPopUpButton.self, in: alert.contentView).first)
        XCTAssertEqual(popup.itemTitles, ["dev"])

        git.mainStatus = MainTreeStatus(branch: "dev", stagedPaths: [], unstagedOrUntrackedPaths: [])
        try button("改用這個 branch", in: alert).performClick(nil)

        waitUntil("改選後繼續合併") { self.git.callNames().contains("squashMerge") }
        XCTAssertEqual(tasks.task(task.id)?.baseBranch, "dev")
    }

    func testCommitFailureShowsGitOutputAndKeepsReviewing() throws {
        let (controller, window) = try makeController()
        git.fail("commit", with: GitError.commandFailed(stderr: "pre-commit hook rejected"))
        controller.mergeTask(task.id)
        let mergeSheet = try sheet(in: window, "顯示 commit 訊息 sheet")
        _ = try messageEditor(in: mergeSheet)

        try button("合併", in: mergeSheet).performClick(nil)

        waitUntil("顯示 commit 失敗的原因") {
            window.attachedSheet.map { self.texts(in: $0).contains { $0.contains("pre-commit hook rejected") } } ?? false
        }
        XCTAssertEqual(git.callNames().last, "resetMerge")
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
    }

    /// 取消時還原 squash 失敗：要明確警告主工作目錄還留著 squash 的內容，不能默默關掉。
    func testCancelFailureWarnsThatSquashIsStillStaged() throws {
        let (controller, window) = try makeController()
        git.fail("resetMerge", with: GitError.commandFailed(stderr: "error: Entry 'a.txt' not uptodate"))
        controller.mergeTask(task.id)
        let mergeSheet = try sheet(in: window, "顯示 commit 訊息 sheet")
        _ = try messageEditor(in: mergeSheet)
        waitUntil("squash 完成") { self.git.callNames().contains("squashMerge") }

        try button("取消", in: mergeSheet).performClick(nil)

        waitUntil("警告 squash 仍在") {
            window.attachedSheet.map { self.texts(in: $0).contains { $0.contains("仍留著 squash") } } ?? false
        }
        XCTAssertTrue(texts(in: try XCTUnwrap(window.attachedSheet)).contains { $0.contains("not uptodate") })
    }

    // MARK: - 輔助

    private func messageEditor(in sheet: NSWindow) throws -> NSTextView {
        waitUntil("出現訊息編輯區") {
            self.descendants(of: NSTextView.self, in: sheet.contentView).contains { !$0.isFieldEditor }
        }
        return try XCTUnwrap(descendants(of: NSTextView.self, in: sheet.contentView).first { !$0.isFieldEditor })
    }

    private func texts(in sheet: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: sheet.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func button(_ title: String, in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: sheet.contentView)
            .first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }, "找不到按鈕「\(title)」")
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

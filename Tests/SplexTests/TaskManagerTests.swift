import XCTest
@testable import Splex

/// 以假 git 與假終端機引擎驗證任務的建立、狀態轉換、合併與清理規則。
@MainActor
final class TaskManagerTests: XCTestCase {
    static let repositoryRoot = "/w/splex"
    static let worktreePath = TaskSlug.worktreePath(for: "fix-login", repositoryRoot: repositoryRoot)

    private var engine = FakeTerminalEngine()
    private var git = FakeTaskGit()
    /// 假的檔案系統：這些資料夾加上假 git 建立的 worktree 視為存在。
    private var directories: Set<String> = [repositoryRoot]
    private var saved: [TaskDocument] = []
    private var workspaces: WorkspaceManager!

    private func exists(_ path: String) -> Bool {
        directories.contains(path) || git.worktrees.contains(path)
    }

    private func makeManager(
        document: TaskDocument = TaskDocument(), workspaceDocument: WorkspaceDocument = WorkspaceDocument()
    ) -> TaskManager {
        workspaces = WorkspaceManager(
            document: workspaceDocument, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { [unowned self] in exists($0) })
        return TaskManager(
            workspaces: workspaces, git: git, document: document, save: { [unowned self] in saved.append($0) },
            directoryExists: { [unowned self] in exists($0) })
    }

    private var draft: TaskManager.Draft {
        TaskManager.Draft(repositoryRoot: Self.repositoryRoot, baseBranch: "main", name: "Fix Login", prompt: "把登入修好")
    }

    // MARK: - 建立

    func testCreateAddsWorktreeWorkspaceAndRecord() async throws {
        let manager = makeManager()
        var changeCount = 0
        manager.onChange = { changeCount += 1 }

        let id = try await manager.create(draft)

        XCTAssertTrue(git.calls.contains("addWorktree task/fix-login \(String(repeating: "a", count: 40)) \(Self.worktreePath)"),
                      "從基底 branch 目前的 commit 開出 task/fix-login：\(git.calls)")
        let task = try XCTUnwrap(manager.tasks.first)
        XCTAssertEqual(task.id, id)
        XCTAssertEqual(task.state, .working)
        XCTAssertEqual(task.branch, "task/fix-login")
        XCTAssertEqual(task.baseBranch, "main")
        XCTAssertEqual(task.baseCommit, String(repeating: "a", count: 40))
        let workspace = try XCTUnwrap(workspaces.workspace(task.workspaceID))
        XCTAssertEqual(workspace.workingDirectory, Self.worktreePath)
        XCTAssertEqual(workspace.name, "Fix Login")
        XCTAssertNil(workspace.projectID, "不關聯 Project，避免共用主 repo 的環境變數")
        XCTAssertEqual(workspaces.selectedWorkspace?.id, task.workspaceID)
        let session = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertEqual(session.configuration.environment["SPLEX_TASK_PROMPT"], "把登入修好")
        XCTAssertEqual(session.configuration.command, TaskManager.launchCommand)
        XCTAssertEqual(saved.last?.tasks, [task])
        XCTAssertEqual(manager.task(forWorkspace: task.workspaceID), task)
        XCTAssertGreaterThan(changeCount, 0)
    }

    func testPreviewReportsExistingBranchOrFolderAndBlankFields() async throws {
        let manager = makeManager()
        let clean = await manager.preview(draft)
        XCTAssertEqual(clean.branch, "task/fix-login")
        XCTAssertEqual(clean.worktreePath, Self.worktreePath)
        XCTAssertNil(clean.problem)

        directories.insert(Self.worktreePath)
        let folderTaken = await manager.preview(draft)
        XCTAssertTrue(folderTaken.problem?.contains(Self.worktreePath) ?? false, "\(String(describing: folderTaken.problem))")
        directories.remove(Self.worktreePath)

        git.existingBranches.insert("task/fix-login")
        let branchTaken = await manager.preview(draft)
        XCTAssertTrue(branchTaken.problem?.contains("task/fix-login") ?? false, "\(String(describing: branchTaken.problem))")
        git.existingBranches.remove("task/fix-login")

        for blank in [Draft(name: " "), Draft(prompt: "  \n"), Draft(repositoryRoot: ""), Draft(baseBranch: "")] {
            let preview = await manager.preview(blank)
            XCTAssertNotNil(preview.problem, "\(blank)")
        }
    }

    func testCreateRejectsDraftWithProblem() async throws {
        let manager = makeManager()
        directories.insert(Self.worktreePath)

        do {
            _ = try await manager.create(draft)
            XCTFail("worktree 資料夾已存在時不應建立")
        } catch TaskManagerError.invalidDraft {}

        XCTAssertFalse(git.callNames().contains("addWorktree"))
        XCTAssertTrue(manager.tasks.isEmpty)
    }

    /// Workspace 建不起來時，已建的 worktree 與 branch 倒序移除，不留下紀錄。
    func testCreateRollsBackWhenWorkspaceCannotBeCreated() async throws {
        let manager = makeManager()
        git.addWorktreeCreatesFolder = false

        do {
            _ = try await manager.create(draft)
            XCTFail("Workspace 的資料夾不存在，應該失敗")
        } catch {}

        XCTAssertEqual(Array(git.calls.suffix(2)), ["removeWorktree \(Self.worktreePath)", "deleteBranch task/fix-login"])
        XCTAssertTrue(manager.tasks.isEmpty)
        XCTAssertTrue(saved.isEmpty)
        XCTAssertTrue(workspaces.workspaces.isEmpty)
    }

    // MARK: - 狀態

    func testReviewAndResumeToggleState() async throws {
        let manager = makeManager()
        let id = try await manager.create(draft)
        var changeCount = 0
        manager.onChange = { changeCount += 1 }

        manager.startReview(id)
        XCTAssertEqual(manager.tasks.first?.state, .reviewing)
        manager.resumeWork(id)
        XCTAssertEqual(manager.tasks.first?.state, .working)
        XCTAssertEqual(changeCount, 2)
        XCTAssertEqual(saved.last?.tasks.first?.state, .working)
    }

    /// 重開 App：Workspace、worktree 資料夾或任務 branch 不見的標成遺失；審閱中回到進行中；清理未完成的不檢查。
    func testReconcileMarksMissingAndResetsReviewing() async throws {
        let workspaceGone = Self.task(state: .working, path: "/w/a")
        let folderGone = Self.task(state: .working, path: "/w/gone")
        let reviewing = Self.task(state: .reviewing, path: "/w/ok")
        let branchGone = Self.task(state: .working, path: "/w/nobranch")
        let failed = Self.task(state: .cleanupFailed(step: .removeWorktree, message: "x"), path: "/w/gone2")
        directories.formUnion(["/w/a", "/w/ok", "/w/nobranch"])
        git.existingBranches.formUnion([workspaceGone.branch, folderGone.branch, reviewing.branch])
        var workspaceDocument = WorkspaceDocument()
        for task in [folderGone, reviewing, branchGone] {
            workspaceDocument.workspaces.append(WorkspaceModel(
                id: task.workspaceID, name: task.name, projectID: nil, workingDirectory: task.worktreePath,
                createdAt: Date(), updatedAt: Date()))
        }
        let manager = makeManager(
            document: TaskDocument(tasks: [workspaceGone, folderGone, reviewing, branchGone, failed]),
            workspaceDocument: workspaceDocument)

        await manager.reconcileOnLaunch()

        XCTAssertEqual(manager.tasks.map(\.state), [
            .missing, .missing, .working, .missing, .cleanupFailed(step: .removeWorktree, message: "x"),
        ])
        XCTAssertEqual(saved.last?.tasks.map(\.state), manager.tasks.map(\.state))
    }

    // MARK: - 輔助

    private func Draft(
        repositoryRoot: String = repositoryRoot, baseBranch: String = "main", name: String = "Fix Login",
        prompt: String = "把登入修好"
    ) -> TaskManager.Draft {
        TaskManager.Draft(repositoryRoot: repositoryRoot, baseBranch: baseBranch, name: name, prompt: prompt)
    }

    static func task(state: TaskState, path: String, workspaceID: WorkspaceID = WorkspaceID()) -> TaskModel {
        let slug = (path as NSString).lastPathComponent
        return TaskModel(
            id: TaskID(), name: slug, prompt: "做事", repositoryRoot: repositoryRoot, baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/\(slug)", worktreePath: path,
            workspaceID: workspaceID, state: state, createdAt: Date(timeIntervalSince1970: 1_760_000_000))
    }
}

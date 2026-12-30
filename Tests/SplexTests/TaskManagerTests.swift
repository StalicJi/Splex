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
        document: TaskDocument = TaskDocument(), workspaceDocument: WorkspaceDocument = WorkspaceDocument(),
        flush: @escaping () -> Void = {}
    ) -> TaskManager {
        workspaces = WorkspaceManager(
            document: workspaceDocument, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { [unowned self] in exists($0) }, locateConversation: { _ in nil })
        return TaskManager(
            workspaces: workspaces, git: git, document: document, save: { [unowned self] in saved.append($0) },
            directoryExists: { [unowned self] in exists($0) }, now: { Self.now }, flush: flush)
    }

    /// 固定的「現在」，日期編號的 slug 才不會在午夜前後變動。
    static let now = Date(timeIntervalSince1970: 1_792_670_400)

    /// `now` 當天的日期編號前綴（`yyyyMMdd`）。
    static var day: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: now)
    }

    private let origin = TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "主控")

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
        XCTAssertEqual(session.configuration.command, TaskManager.launchCommand(for: .claude))
        XCTAssertEqual(saved.last?.tasks, [task])
        XCTAssertEqual(manager.task(forWorkspace: task.workspaceID), task)
        XCTAssertGreaterThan(changeCount, 0)
    }

    func testLaunchPromptIncludesCriteriaAndChecks() async throws {
        let check = ProjectCheck(id: CheckID(), name: "建置", command: "make")
        let manager = makeManager()
        workspaces.saveCheckSettings(ProjectCheckSettings(checks: [check]), forRepository: Self.repositoryRoot)
        var criteriaDraft = draft
        criteriaDraft.acceptanceCriteria = ["能登入", "有測試"]

        _ = try await manager.create(criteriaDraft)

        let expected = TaskBrief.launchPrompt(description: "把登入修好", criteria: ["能登入", "有測試"], checks: [check])
        XCTAssertEqual(engine.createdSessions.first?.configuration.environment["SPLEX_TASK_PROMPT"], expected)
        let task = try XCTUnwrap(manager.tasks.first)
        XCTAssertEqual(task.prompt, "把登入修好")
        XCTAssertEqual(task.acceptanceCriteria, ["能登入", "有測試"])
    }

    func testRunningCheckBecomesInterruptedAtInit() async throws {
        let seed = makeManager()
        let firstID = try await seed.create(draft)
        var second = draft
        second.name = "Other"
        let secondID = try await seed.create(second)
        func run(_ outcome: TaskCheckOutcome) -> TaskCheckRun {
            TaskCheckRun(startFingerprint: nil, endFingerprint: nil, startedAt: Self.now, finishedAt: nil, steps: [], outcome: outcome)
        }
        var tasks = seed.tasks
        tasks[tasks.firstIndex { $0.id == firstID }!].lastCheck = run(.running)
        tasks[tasks.firstIndex { $0.id == secondID }!].lastCheck = run(.passed)
        saved = []

        let manager = makeManager(document: TaskDocument(tasks: tasks))

        XCTAssertEqual(manager.task(firstID)?.lastCheck?.outcome, .interrupted)
        XCTAssertEqual(manager.task(secondID)?.lastCheck?.outcome, .passed)
        XCTAssertEqual(saved.count, 1)
    }

    /// 與 `TaskCheckCoordinator.stopAll` 一致：被中斷的步驟沒有結果，從 running 改回 pending。
    func testInterruptedCheckStepsReturnToPendingAtInit() async throws {
        let seed = makeManager()
        let id = try await seed.create(draft)
        let steps = [
            TaskCheckStep(checkID: CheckID(), name: "建置", command: "make", state: .passed, duration: 3),
            TaskCheckStep(checkID: CheckID(), name: "測試", command: "make test", state: .running),
            TaskCheckStep(checkID: CheckID(), name: "Lint", command: "make lint", state: .pending),
        ]
        var tasks = seed.tasks
        tasks[0].lastCheck = TaskCheckRun(
            startFingerprint: nil, endFingerprint: nil, startedAt: Self.now, finishedAt: nil, steps: steps, outcome: .running)

        let manager = makeManager(document: TaskDocument(tasks: tasks))

        XCTAssertEqual(manager.task(id)?.lastCheck?.steps.map(\.state), [.passed, .pending, .pending])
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

    func testEmptyPromptProblemNamesAgent() async throws {
        let manager = makeManager()
        var codexDraft = draft
        codexDraft.agentType = .codex
        codexDraft.prompt = "  "

        let preview = await manager.preview(codexDraft)

        XCTAssertEqual(preview.problem, "請輸入任務描述，它會成為 codex 的第一個 prompt。")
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

    /// 表單與 CLI 同時建立：第二個等第一個建完才開始，看得到第一個用掉的日期編號。
    func testFormAndCLICreationsAreSerialized() async throws {
        let manager = makeManager()
        let gate = git.holdAddWorktree()

        let first = Task { try await manager.create(Draft(name: "修登入")) }
        let second = Task { try await manager.create(Draft(name: "修登入", prompt: "另一件事"), origin: origin) }
        while !git.callNames().contains("addWorktree") { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(git.callNames().filter { $0 == "addWorktree" }.count, 1, "第一個建完前第二個不開始：\(git.calls)")
        gate.release()
        let firstID = try await first.value
        let secondID = try await second.value

        XCTAssertEqual(manager.task(firstID)?.branch, "task/\(Self.day)-1")
        XCTAssertEqual(manager.task(secondID)?.branch, "task/\(Self.day)-2")
        let worktreeCalls = git.calls.filter { $0.hasPrefix("addWorktree") }
        XCTAssertEqual(worktreeCalls.count, 2)
        XCTAssertTrue(worktreeCalls.first?.hasPrefix("addWorktree task/\(Self.day)-1 ") ?? false, "\(worktreeCalls)")
        XCTAssertTrue(worktreeCalls.last?.hasPrefix("addWorktree task/\(Self.day)-2 ") ?? false, "\(worktreeCalls)")
    }

    /// CLI 開的任務最多 5 個；手動建立的不計入，也不受上限限制。
    func testCLICreationRespectsLimitAndIgnoresManualTasks() async throws {
        let manager = makeManager()
        for index in 1...2 { try await manager.create(Draft(name: "manual \(index)")) }
        for index in 1...TaskManager.cliTaskLimit { try await manager.create(Draft(name: "cli \(index)"), origin: origin) }
        XCTAssertEqual(TaskManager.cliTaskLimit, 5)

        do {
            try await manager.create(Draft(name: "cli 6"), origin: origin)
            XCTFail("第 6 個 CLI 任務應被拒")
        } catch TaskManagerError.limitReached(let counted) {
            XCTAssertEqual(counted.count, 5)
            XCTAssertTrue(counted.allSatisfy { $0.origin != nil })
            XCTAssertEqual(counted.map(\.name), (1...5).map { "cli \($0)" })
        }
        XCTAssertFalse(git.calls.contains { $0.hasPrefix("addWorktree task/cli-6") }, "被拒時不碰 git")

        try await manager.create(Draft(name: "manual 3"))
        XCTAssertEqual(manager.tasks.count, 8)
        XCTAssertEqual(manager.tasks.last?.origin, nil)
        XCTAssertEqual(manager.tasks.filter { $0.origin == origin }.count, 5, "建立時記下開啟者")
    }

    /// CLI 開任務不搶走使用者正在看的 Workspace；表單建立照舊切到新 Workspace。
    func testCLICreationKeepsSelectedWorkspace() async throws {
        let manager = makeManager()
        let current = try workspaces.createWorkspace(name: "目前", workingDirectory: Self.repositoryRoot, linkToProject: false)

        let cliTask = try await manager.create(Draft(name: "from cli"), origin: origin)
        XCTAssertEqual(workspaces.selectedWorkspace?.id, current)
        XCTAssertNotNil(manager.task(cliTask).flatMap { workspaces.workspace($0.workspaceID) })

        let formTask = try await manager.create(Draft(name: "from form"))
        XCTAssertEqual(workspaces.selectedWorkspace?.id, manager.task(formTask)?.workspaceID)
    }

    /// branch 或資料夾在預覽之後被外部程序搶先建立：Splex 什麼都沒建，不回滾（不能刪掉別人的 branch）。
    func testExternallyTakenBranchIsNotRolledBack() async throws {
        let manager = makeManager()
        git.fail("addWorktree", with: TaskGitError.alreadyExists("fatal: a branch named 'task/fix-login' already exists"))

        do {
            try await manager.create(draft)
            XCTFail("應拋出 invalidDraft")
        } catch let error as TaskManagerError {
            XCTAssertEqual(error, .invalidDraft("branch 或資料夾已經被其他程式建立，請換一個名稱。"))
        }

        XCTAssertFalse(git.callNames().contains("removeWorktree"), "\(git.calls)")
        XCTAssertFalse(git.callNames().contains("deleteBranch"), "\(git.calls)")
        XCTAssertTrue(manager.tasks.isEmpty)
    }

    /// git worktree add 的其他錯誤可能已建了一半，倒序移除。
    func testOtherAddWorktreeFailureRollsBack() async throws {
        let manager = makeManager()
        git.fail("addWorktree")

        do {
            try await manager.create(draft)
            XCTFail("應拋出 git 的錯誤")
        } catch is FakeTaskGit.Failure {}

        XCTAssertEqual(Array(git.calls.suffix(2)), ["removeWorktree \(Self.worktreePath)", "deleteBranch task/fix-login"])
        XCTAssertTrue(manager.tasks.isEmpty)
    }

    /// 日期編號跳過已存在的 `task/` branch（紀錄裡沒有的，例如上次留下的）與已存在的資料夾。
    func testDateSlugSkipsExistingTaskBranches() async throws {
        let manager = makeManager()
        git.branches = ["main", "task/\(Self.day)-1"]

        let preview = await manager.preview(Draft(name: "修登入"))
        XCTAssertEqual(preview.branch, "task/\(Self.day)-2")
        XCTAssertNil(preview.problem)

        directories.insert(TaskSlug.worktreePath(for: "\(Self.day)-2", repositoryRoot: Self.repositoryRoot))
        let folderTaken = await manager.preview(Draft(name: "修登入"))
        XCTAssertEqual(folderTaken.branch, "task/\(Self.day)-3")
    }

    func testFlushRunsInjectedFlush() {
        var flushCount = 0
        let manager = makeManager(flush: { flushCount += 1 })

        manager.flush()

        XCTAssertEqual(flushCount, 1)
    }

    func testFormDefaultsUseMainWorktreeAndItsCurrentBranch() async throws {
        let manager = makeManager()
        git.mainWorktreeRoots["/w/splex.worktrees/other/src"] = Self.repositoryRoot
        git.branches = ["dev", "main"]
        git.currentBranch = "dev"

        let defaults = await manager.formDefaults(forDirectory: "/w/splex.worktrees/other/src")
        XCTAssertEqual(defaults, TaskFormDefaults(repositoryRoot: Self.repositoryRoot, branches: ["dev", "main"], baseBranch: "dev"))

        let outside = await manager.formDefaults(forDirectory: "/tmp/plain")
        XCTAssertNil(outside, "不在 repo 裡時沒有預設值")

        git.currentBranch = nil
        let detached = await manager.formDefaults(forDirectory: "/w/splex.worktrees/other/src")
        XCTAssertEqual(detached?.baseBranch, "dev", "detached HEAD 時預設第一個 branch")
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

    func testReconcileKeepsOtherTaskWhenCheckedTaskIsRemoved() async throws {
        let manager = makeManager()
        let first = try await manager.create(draft)
        var otherDraft = draft
        otherDraft.name = "Other"
        let second = try await manager.create(otherDraft)
        let gate = git.holdBranchExists()
        let reconciliation = Task { await manager.reconcileOnLaunch() }
        defer { gate.release() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !gate.isWaiting && ContinuousClock.now < deadline { await Task.yield() }
        guard gate.isWaiting else { return XCTFail("對帳應停在 Git 查詢") }

        await manager.discard(first)
        gate.release()
        await reconciliation.value

        XCTAssertNil(manager.task(first))
        XCTAssertEqual(manager.task(second)?.state, .working)
        XCTAssertEqual(saved.last?.tasks.map(\.id), [second])
    }

    func testReconcileKeepsTaskWhenBranchQueryFails() async throws {
        let manager = makeManager()
        let id = try await manager.create(draft)
        git.fail("branchExists", with: GitError.commandFailed(stderr: "fatal: cannot read refs"))
        saved.removeAll()

        await manager.reconcileOnLaunch()

        XCTAssertEqual(manager.task(id)?.state, .working)
        XCTAssertTrue(saved.isEmpty)
    }

    func testReviewChangesUseTaskWorktreeAndBaseBranch() async throws {
        let (manager, id) = try await makeReviewingTask()

        let changes = try await manager.reviewChanges(id)

        XCTAssertEqual(changes.review, git.review)
        XCTAssertEqual(changes.worktree, Self.worktreePath)
        XCTAssertEqual(git.calls.last, "review main")
    }

    // MARK: - 合併

    /// 建好一個審閱中的任務；worktree 停在任務 branch 上，任務改了 a.txt。
    private func makeReviewingTask() async throws -> (TaskManager, TaskID) {
        let manager = makeManager()
        let id = try await manager.create(draft)
        manager.startReview(id)
        git.headBranches[Self.worktreePath] = "task/fix-login"
        git.existingBranches.insert("task/fix-login")
        git.review = TaskReview(
            mergeBase: String(repeating: "a", count: 40),
            changes: [GitFileChange(status: .modified, path: "a.txt", oldPath: nil)],
            insertions: 1, deletions: 0, baseAheadCount: 0)
        return (manager, id)
    }

    func testCheckMergeBlocksWrongBranchStagedAndOverlap() async throws {
        let (manager, id) = try await makeReviewingTask()
        let ready = try await manager.checkMerge(id)
        XCTAssertEqual(ready, .ready)

        git.mainStatus = MainTreeStatus(branch: "dev", stagedPaths: [], unstagedOrUntrackedPaths: [])
        guard case .blocked(let wrongBranch) = try await manager.checkMerge(id) else { return XCTFail("應擋下") }
        XCTAssertTrue(wrongBranch.contains("main") && wrongBranch.contains("dev"), wrongBranch)

        git.mainStatus = MainTreeStatus(branch: "main", stagedPaths: ["x"], unstagedOrUntrackedPaths: [])
        guard case .blocked(let staged) = try await manager.checkMerge(id) else { return XCTFail("應擋下") }
        XCTAssertTrue(staged.contains("x"), staged)

        git.mainStatus = MainTreeStatus(branch: "main", stagedPaths: [], unstagedOrUntrackedPaths: ["z.txt", "a.txt"])
        guard case .blocked(let overlap) = try await manager.checkMerge(id) else { return XCTFail("應擋下") }
        XCTAssertTrue(overlap.contains("a.txt") && !overlap.contains("z.txt"), "只列和任務重疊的檔案：\(overlap)")

        git.mainStatus = MainTreeStatus(branch: "main", stagedPaths: [], unstagedOrUntrackedPaths: ["z.txt"])
        let unrelated = try await manager.checkMerge(id)
        XCTAssertEqual(unrelated, .ready, "和任務無關的未暫存修改不擋")
    }

    func testCheckMergeBlocksWhenWorktreeLeftTaskBranch() async throws {
        let (manager, id) = try await makeReviewingTask()
        git.headBranches[Self.worktreePath] = "other"

        guard case .blocked(let reason) = try await manager.checkMerge(id) else { return XCTFail("應擋下") }
        XCTAssertTrue(reason.contains("task/fix-login"), reason)
    }

    func testMissingBaseBranchOffersCandidates() async throws {
        let (manager, id) = try await makeReviewingTask()
        git.existingBranches.remove("main")
        git.branches = ["dev", "task/fix-login"]

        let check = try await manager.checkMerge(id)
        XCTAssertEqual(check, .baseBranchMissing(candidates: ["dev"]))

        manager.changeBaseBranch(id, to: "dev")
        XCTAssertEqual(manager.task(id)?.baseBranch, "dev")
        XCTAssertEqual(saved.last?.tasks.first?.baseBranch, "dev")
        git.existingBranches.insert("dev")
        git.mainStatus = MainTreeStatus(branch: "dev", stagedPaths: [], unstagedOrUntrackedPaths: [])
        let recheck = try await manager.checkMerge(id)
        XCTAssertEqual(recheck, .ready, "改選後以 dev 為基底檢查")
    }

    func testBeginMergeCommitsLeftoversThenSquashes() async throws {
        let (manager, id) = try await makeReviewingTask()
        let before = git.calls.count

        let message = try await manager.beginMerge(id)

        XCTAssertEqual(Array(git.calls.dropFirst(before)),
                       ["commitAll Splex: 合併前收齊 Fix Login 的修改", "squashMerge task/fix-login"])
        XCTAssertEqual(message, "Fix Login\n\n把登入修好")
    }

    /// spec 5.3：開始合併時先停掉檢查（等 hook 返回），再執行 commitAll；hook 被呼叫時任務已標成進行中。
    func testBeginMergeCallsHookBeforeCommitAll() async throws {
        let (manager, id) = try await makeReviewingTask()
        var callsAtHook: [String]?
        var busyAtHook = false
        manager.onWillReleaseWorktree = { [unowned self, unowned manager] hookID in
            XCTAssertEqual(hookID, id)
            callsAtHook = git.callNames()
            busyAtHook = manager.isBusy(id)
        }

        _ = try await manager.beginMerge(id)

        XCTAssertEqual(callsAtHook?.contains("commitAll"), false)
        XCTAssertTrue(busyAtHook)
        XCTAssertTrue(git.callNames().contains("commitAll"))
    }

    func testRecordCheckSavesLastCheck() async throws {
        let (manager, id) = try await makeReviewingTask()
        let run = TaskCheckRun(
            startFingerprint: "f1", endFingerprint: nil, startedAt: Self.now, finishedAt: nil, steps: [], outcome: .running)
        saved = []

        manager.recordCheck(run, for: id)
        manager.recordCheck(run, for: id)

        XCTAssertEqual(manager.task(id)?.lastCheck, run)
        XCTAssertEqual(saved.count, 1, "內容沒變不重複存檔")
    }

    func testConflictKeepsTaskInReview() async throws {
        let (manager, id) = try await makeReviewingTask()
        git.fail("squashMerge", with: TaskGitError.conflicts(["a.txt"]))

        do {
            _ = try await manager.beginMerge(id)
            XCTFail("應回報衝突")
        } catch let error as TaskGitError {
            XCTAssertEqual(error, .conflicts(["a.txt"]))
        }
        XCTAssertEqual(manager.task(id)?.state, .reviewing)
    }

    func testCancelMergeResetsAndKeepsReviewing() async throws {
        let (manager, id) = try await makeReviewingTask()
        _ = try await manager.beginMerge(id)

        try await manager.cancelMerge(id)

        XCTAssertEqual(git.callNames().last, "resetMerge")
        XCTAssertEqual(manager.task(id)?.state, .reviewing)
    }

    func testFinishMergeCommitsAndCleansUp() async throws {
        let (manager, id) = try await makeReviewingTask()
        let workspaceID = try XCTUnwrap(manager.task(id)?.workspaceID)
        _ = try await manager.beginMerge(id)
        let before = git.calls.count

        try await manager.finishMerge(id, message: "修登入（調整）")

        XCTAssertEqual(writes(after: before), [
            "commit 修登入（調整）", "commitAll \(TaskManager.lateChangesCommitMessage)",
            "commitAll \(TaskManager.lateChangesCommitMessage)",
            "removeWorktree \(Self.worktreePath)", "deleteBranch task/fix-login",
        ])
        XCTAssertNil(workspaces.workspace(workspaceID))
        XCTAssertTrue(manager.tasks.isEmpty)
        XCTAssertEqual(saved.last?.tasks, [])
        XCTAssertTrue(engine.createdSessions.allSatisfy(\.isClosed), "任務的終端機都結束")
    }

    /// commit 訊息 sheet 開著時 agent 又寫了檔案：這些修改沒進合併，不能被 `worktree remove --force` 刪掉。
    /// 先另存成任務 branch 上的 commit，資料夾與 branch 都保留，停在清理未完成；使用者確認後按重試才刪。
    func testChangesWrittenAfterMergeAreSavedInsteadOfDeleted() async throws {
        let (manager, id) = try await makeReviewingTask()
        let workspaceID = try XCTUnwrap(manager.task(id)?.workspaceID)
        _ = try await manager.beginMerge(id)
        git.hasLeftovers = true  // commit 訊息 sheet 開著時 agent 又寫了檔案
        let before = git.calls.count

        try await manager.finishMerge(id, message: "m")

        XCTAssertEqual(writes(after: before), ["commit m", "commitAll \(TaskManager.lateChangesCommitMessage)"])
        guard case .cleanupFailed(.removeWorktree, let message) = manager.task(id)?.state else {
            return XCTFail("應停在移除 worktree 之前")
        }
        XCTAssertTrue(message.contains("task/fix-login"), "說明另存在哪個 branch：\(message)")
        XCTAssertNil(workspaces.workspace(workspaceID), "終端機已結束，之後不會再有新修改")

        let beforeRetry = git.calls.count
        await manager.retryCleanup(id)

        XCTAssertEqual(writes(after: beforeRetry), [
            "commitAll \(TaskManager.lateChangesCommitMessage)", "commitAll \(TaskManager.lateChangesCommitMessage)",
            "removeWorktree \(Self.worktreePath)",
            "deleteBranch task/fix-login",
        ])
        XCTAssertTrue(manager.tasks.isEmpty)
    }

    /// 另存失敗時停在移除 worktree；重試仍要先另存（合併過的記號要存進紀錄，重開 App 後也一樣）。
    func testRetryAfterFailedSaveStillSavesLateChanges() async throws {
        let (manager, id) = try await makeReviewingTask()
        _ = try await manager.beginMerge(id)
        git.hasLeftovers = true
        git.fail("commitAll", with: GitError.commandFailed(stderr: "fatal: index.lock"))

        try await manager.finishMerge(id, message: "m")

        XCTAssertEqual(manager.task(id)?.state, .cleanupFailed(step: .removeWorktree, message: "fatal: index.lock"))
        XCTAssertEqual(saved.last?.tasks.first?.mergeCommitted, true)
        XCTAssertFalse(git.callNames().contains("removeWorktree"))

        await manager.retryCleanup(id)

        guard case .cleanupFailed(.removeWorktree, let message) = manager.task(id)?.state else {
            return XCTFail("重試時另存成功，仍停下來讓使用者確認")
        }
        XCTAssertTrue(message.contains("task/fix-login"))
        XCTAssertFalse(git.callNames().contains("removeWorktree"))
    }

    /// 舊版存下的合併紀錄不知道合併到哪個 commit：沒有殘留的檔案就照舊清理，不能永遠停在「有新的修改」。
    func testOldMergedRecordWithoutSettledCommitsStillCleansUp() async throws {
        var task = Self.task(state: .cleanupFailed(step: .removeWorktree, message: "x"), path: Self.worktreePath)
        task.mergeCommitted = true
        git.hasLeftovers = false
        git.existingBranches.insert(task.branch)
        let manager = makeManager(document: TaskDocument(tasks: [task]))

        await manager.retryCleanup(task.id)

        XCTAssertTrue(manager.tasks.isEmpty)
    }

    func testDiscardDoesNotSaveUncommittedChanges() async throws {
        let (manager, id) = try await makeReviewingTask()

        await manager.discard(id)

        XCTAssertFalse(git.callNames().contains("commitAll"), "丟棄就是不要這些修改")
        XCTAssertTrue(manager.tasks.isEmpty)
    }

    func testMergeCommittedFlagDecodesFromOldRecordsAsFalse() throws {
        var task = Self.task(state: .reviewing, path: "/w/a")
        task.mergeCommitted = true
        let data = try JSONEncoder().encode(task)
        XCTAssertEqual(try JSONDecoder().decode(TaskModel.self, from: data).mergeCommitted, true)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "mergeCommitted")
        let old = try JSONSerialization.data(withJSONObject: json)
        XCTAssertEqual(try JSONDecoder().decode(TaskModel.self, from: old).mergeCommitted, false)
    }

    /// `before` 之後會改動 repo 的 git 呼叫；唯讀查詢的次數與順序不重要。
    private func writes(after before: Int) -> [String] {
        git.calls.dropFirst(before).filter { !$0.hasPrefix("commitOf ") && !$0.hasPrefix("branchExists ") }
    }

    func testCommitFailureResetsMerge() async throws {
        let (manager, id) = try await makeReviewingTask()
        _ = try await manager.beginMerge(id)
        git.fail("commit")

        do {
            try await manager.finishMerge(id, message: "m")
            XCTFail("commit 失敗應拋錯")
        } catch {}

        XCTAssertEqual(git.callNames().last, "resetMerge")
        XCTAssertEqual(manager.task(id)?.state, .reviewing)
        XCTAssertNotNil(workspaces.workspace(try XCTUnwrap(manager.task(id)?.workspaceID)), "沒有清理")
    }

    /// 清理在移除 worktree 時失敗：已刪的 Workspace 不回復；重試從失敗的那一步繼續。
    func testCleanupFailureIsRetryableFromFailedStep() async throws {
        let (manager, id) = try await makeReviewingTask()
        let workspaceID = try XCTUnwrap(manager.task(id)?.workspaceID)
        git.fail("removeWorktree", with: GitError.commandFailed(stderr: "fatal: locked"))

        await manager.discard(id)

        XCTAssertEqual(manager.task(id)?.state, .cleanupFailed(step: .removeWorktree, message: "fatal: locked"))
        XCTAssertNil(workspaces.workspace(workspaceID))
        XCTAssertFalse(git.callNames().contains("deleteBranch"))

        let before = git.calls.count
        await manager.retryCleanup(id)

        XCTAssertEqual(Array(git.callNames().dropFirst(before)), ["removeWorktree", "deleteBranch"])
        XCTAssertTrue(manager.tasks.isEmpty)
    }

    func testDiscardSkipsMergeAndCleansUp() async throws {
        let (manager, id) = try await makeReviewingTask()
        git.commitCountValue = 3
        git.uncommittedCountValue = 2

        let summary = try await manager.discardSummary(id)
        XCTAssertEqual(summary, DiscardSummary(commitCount: 3, uncommittedCount: 2, worktreePath: Self.worktreePath))
        await manager.discard(id)

        XCTAssertFalse(git.callNames().contains("squashMerge"))
        XCTAssertFalse(git.callNames().contains("commit"))
        XCTAssertTrue(git.callNames().contains("removeWorktree") && git.callNames().contains("deleteBranch"))
        XCTAssertTrue(manager.tasks.isEmpty)
    }

    /// spec 5.3：丟棄時先停掉檢查（等 hook 返回），才刪 Workspace、worktree 與紀錄。
    func testDiscardCallsHookBeforeRemovingWorktree() async throws {
        let (manager, id) = try await makeReviewingTask()
        var callsAtHook: [String]?
        var busyAtHook = false
        var taskExistsAtHook = false
        manager.onWillReleaseWorktree = { [unowned self, unowned manager] hookID in
            XCTAssertEqual(hookID, id)
            callsAtHook = git.callNames()
            busyAtHook = manager.isBusy(id)
            taskExistsAtHook = manager.task(id) != nil
        }

        await manager.discard(id)

        XCTAssertEqual(callsAtHook?.contains("removeWorktree"), false)
        XCTAssertTrue(busyAtHook)
        XCTAssertTrue(taskExistsAtHook)
        XCTAssertTrue(git.callNames().contains("removeWorktree"))
    }

    func testRetryCleanupCallsHookBeforeRemovingWorktree() async throws {
        let (manager, id) = try await makeReviewingTask()
        git.fail("removeWorktree")
        await manager.discard(id)
        guard case .cleanupFailed(.removeWorktree, _) = manager.task(id)?.state else {
            return XCTFail("前提：清理停在移除 worktree")
        }
        let removalsBefore = git.callNames().filter { $0 == "removeWorktree" }.count
        var removalsAtHook: Int?
        manager.onWillReleaseWorktree = { [unowned self] _ in
            removalsAtHook = git.callNames().filter { $0 == "removeWorktree" }.count
        }

        await manager.retryCleanup(id)

        XCTAssertEqual(removalsAtHook, removalsBefore)
        XCTAssertNil(manager.task(id))
    }

    /// `splex task discard` 的檢查：未 commit 的檔案數，以及 task branch 與 worktree HEAD 既沒進基底 branch、也沒 push 的 commit。
    func testUnsettledWorkComparesBranchAndWorktreeHeadWithBaseBranch() async throws {
        let (manager, id) = try await makeReviewingTask()
        git.uncommittedCountValue = 2
        git.unsettledCommitCountValue = 3

        let work = try await manager.unsettledWork(id)

        XCTAssertEqual(work, UnsettledWork(uncommittedCount: 2, unsettledCommitCount: 3))
        let counted = git.calls.filter { $0.hasPrefix("unsettledCommitCount ") }
        XCTAssertEqual(counted, [
            "unsettledCommitCount refs/heads/main \(String(repeating: "f", count: 40))",
            "unsettledCommitCount refs/heads/main refs/heads/task/fix-login",
        ])
    }

    /// task branch 被刪掉時只看 worktree 目前的 commit。
    func testUnsettledWorkWithoutBranchChecksWorktreeHeadOnly() async throws {
        let (manager, id) = try await makeReviewingTask()
        git.existingBranches.remove("task/fix-login")

        let work = try await manager.unsettledWork(id)

        XCTAssertEqual(work, UnsettledWork(uncommittedCount: 0, unsettledCommitCount: 0))
        XCTAssertEqual(git.calls.filter { $0.hasPrefix("unsettledCommitCount ") }.count, 1)
    }

    func testDiscardSummaryOfMissingWorktreeCountsNothingUncommitted() async throws {
        let (manager, id) = try await makeReviewingTask()
        git.fail("uncommittedCount", with: GitError.notARepository)

        let summary = try await manager.discardSummary(id)

        XCTAssertEqual(summary.uncommittedCount, 0)
    }

    // MARK: - 整體審查後的修正

    /// 描述以 `-` 開頭（例如 Markdown 清單）時不能被 agent 當成選項。
    func testLaunchCommandsPassPromptAfterDoubleDash() {
        for agent in TaskAgent.allCases {
            let command = TaskManager.launchCommand(for: agent)
            XCTAssertTrue(command.contains(#"\#(agent.rawValue) -- "$SPLEX_TASK_PROMPT""#), command)
            XCTAssertTrue(command.contains(#"exec "${SHELL:-/bin/zsh}" -l"#), command)
            XCTAssertFalse(command.hasPrefix("exec"), command)
        }
        XCTAssertEqual(
            TaskManager.launchCommand(for: .claude),
            #""${SHELL:-/bin/zsh}" -lic 'claude -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#)
    }

    func testCodexDraftLaunchesCodex() async throws {
        let manager = makeManager()
        var codexDraft = draft
        codexDraft.agentType = .codex

        _ = try await manager.create(codexDraft)

        let session = try XCTUnwrap(engine.createdSessions.first)
        XCTAssertEqual(session.configuration.command, TaskManager.launchCommand(for: .codex))
        XCTAssertEqual(
            TaskManager.launchCommand(for: .codex),
            #""${SHELL:-/bin/zsh}" -lic 'codex -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#)
        XCTAssertEqual(manager.tasks.first?.agentType, .codex)
    }

    /// CLI 開的 codex 任務直接信任 worktree，不會卡在「Trust this folder?」；手動建立的照舊（見上一個測試）。
    func testCLICodexTaskTrustsWorktree() async throws {
        let manager = makeManager()
        var codexDraft = draft
        codexDraft.agentType = .codex

        let id = try await manager.create(codexDraft, origin: origin)

        let worktree = try XCTUnwrap(manager.task(id)?.worktreePath)
        let configuration = try XCTUnwrap(engine.createdSessions.first?.configuration)
        XCTAssertEqual(configuration.command, CodexFolderTrust.launchCommand)
        XCTAssertEqual(
            configuration.environment[CodexFolderTrust.environmentKey], CodexFolderTrust.override(for: worktree))
        XCTAssertTrue(
            configuration.environment[TaskManager.promptEnvironmentKey]?.contains(codexDraft.prompt) == true)
    }

    /// `splex task new --full-access`：codex 不經授權、沒有沙箱，信任 worktree 的設定照舊。
    func testCLICodexTaskWithFullAccessBypassesApprovalsAndSandbox() async throws {
        let manager = makeManager()
        var codexDraft = draft
        codexDraft.agentType = .codex
        codexDraft.fullAccess = true

        let id = try await manager.create(codexDraft, origin: origin)

        let worktree = try XCTUnwrap(manager.task(id)?.worktreePath)
        let configuration = try XCTUnwrap(engine.createdSessions.first?.configuration)
        XCTAssertEqual(configuration.command, CodexFolderTrust.fullAccessLaunchCommand)
        XCTAssertEqual(
            CodexFolderTrust.fullAccessLaunchCommand,
            #""${SHELL:-/bin/zsh}" -lic 'codex --dangerously-bypass-approvals-and-sandbox -c "$SPLEX_CODEX_TRUST" -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#)
        XCTAssertEqual(
            configuration.environment[CodexFolderTrust.environmentKey], CodexFolderTrust.override(for: worktree))
    }

    /// CLI 開的 claude 任務不帶信任設定。
    func testCLIClaudeTaskHasNoCodexTrust() async throws {
        let manager = makeManager()

        _ = try await manager.create(draft, origin: origin)

        let configuration = try XCTUnwrap(engine.createdSessions.first?.configuration)
        XCTAssertEqual(configuration.command, ClaudeBackgroundSession.launchCommand)
        XCTAssertNil(configuration.environment[CodexFolderTrust.environmentKey])
    }

    func testCLIClaudeTaskStartsBackgroundAndAttachesWithOriginalPrompt() async throws {
        let (configuration, prompt) = try await createClaudeTaskForShellTest()
        let fixture = try ClaudeCommandFixture()
        defer { fixture.remove() }

        let calls = try await fixture.execute(configuration)

        XCTAssertEqual(calls, ["--bg", "-n", "fix-login", "--", prompt, "attach", "abc12345", "shell"])
    }

    func testCLIClaudeTaskFallsBackWhenBackgroundLaunchReturnsFailure() async throws {
        let (configuration, prompt) = try await createClaudeTaskForShellTest()
        let fixture = try ClaudeCommandFixture()
        defer { fixture.remove() }

        let calls = try await fixture.execute(configuration, backgroundStatus: "1")

        XCTAssertEqual(calls, ["--bg", "-n", "fix-login", "--", prompt, "--", prompt, "shell"])
    }

    func testCLIClaudeTaskFallsBackWhenFirstLineHasNoValidJobID() async throws {
        let (configuration, prompt) = try await createClaudeTaskForShellTest()
        let fixture = try ClaudeCommandFixture()
        defer { fixture.remove() }

        for output in ["backgrounded · ABC12345 · 名稱", "info\nbackgrounded · abc12345 · 名稱",
                       "backgrounded · abc123456", "unexpected · abc12345"] {
            let calls = try await fixture.execute(configuration, backgroundOutput: output)
            XCTAssertEqual(calls, ["--bg", "-n", "fix-login", "--", prompt, "--", prompt, "shell"], output)
        }
    }

    private func createClaudeTaskForShellTest() async throws -> (TerminalSessionConfiguration, String) {
        let manager = makeManager()
        var task = draft
        task.prompt = ClaudeCommandFixture.prompt
        _ = try await manager.create(task, origin: origin)
        return (try XCTUnwrap(engine.createdSessions.first?.configuration), task.prompt)
    }

    /// 照 Ghostty 在 macOS 的包法（`bash -c "exec -l <指令>"`）實際執行，開頭多寫 `exec` 會變成 exit 127。
    func testLaunchCommandRunsInGhosttyShell() throws {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("TaskManagerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: bin) }
        let fakeClaude = bin.appendingPathComponent("claude")
        try "#!/bin/sh\nprintf 'ARGS:%s|%s\\n' \"$1\" \"$2\"\nexit 0\n".write(to: fakeClaude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeClaude.path)
        // 最後的 exec 會開互動 Shell，測試裡把 Shell 換成只印出標記就結束的腳本。
        let fakeShell = bin.appendingPathComponent("fakeshell")
        try """
            #!/bin/sh
            if [ "$1" = "-lic" ]; then PATH="\(bin.path):$PATH"; export PATH; exec /bin/sh -c "$2"; fi
            printf 'BACK_TO_SHELL\\n'
            """.write(to: fakeShell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeShell.path)

        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/bash")
        shell.arguments = ["--noprofile", "--norc", "-c", "exec -l \(TaskManager.launchCommand(for: .claude))"]
        shell.environment = [
            "SHELL": fakeShell.path, "PATH": "/usr/bin:/bin", TaskManager.promptEnvironmentKey: "- 把登入修好",
        ]
        let output = Pipe()
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(shell.terminationStatus, 0, text)
        XCTAssertTrue(text.contains("ARGS:--|- 把登入修好"), text)
        XCTAssertTrue(text.contains("BACK_TO_SHELL"), "claude 結束後要回到 Shell：\(text)")
    }

    /// commit 失敗後還原也失敗：不能說「已還原」，要讓使用者知道主工作目錄還留著 squash 的內容。
    func testFinishMergeReportsWhenResetAlsoFails() async throws {
        let (manager, id) = try await makeReviewingTask()
        _ = try await manager.beginMerge(id)
        git.fail("commit", with: GitError.commandFailed(stderr: "hook rejected"))
        git.fail("resetMerge", with: GitError.commandFailed(stderr: "error: Entry 'a.txt' not uptodate"))

        do {
            try await manager.finishMerge(id, message: "m")
            XCTFail("應拋錯")
        } catch TaskManagerError.mergeNotReverted(let detail) {
            XCTAssertTrue(detail.contains("hook rejected") && detail.contains("not uptodate"), detail)
        }
        XCTAssertEqual(manager.task(id)?.state, .reviewing)
    }

    /// 清理一直失敗（例如主 repo 已被搬走）時，可以只移除紀錄。
    func testForgetRemovesStuckRecordOnly() async throws {
        let (manager, id) = try await makeReviewingTask()
        git.fail("removeWorktree")
        await manager.discard(id)
        let before = git.calls.count

        manager.forget(id)

        XCTAssertTrue(manager.tasks.isEmpty)
        XCTAssertEqual(git.calls.count, before, "只移除紀錄，不再執行 git")
        XCTAssertEqual(saved.last?.tasks, [])
    }

    func testForgetIgnoresTasksThatAreNotStuck() async throws {
        let (manager, id) = try await makeReviewingTask()
        manager.forget(id)
        XCTAssertNotNil(manager.task(id), "審閱中的任務不能只移除紀錄")
    }

    /// 合併進行中（squash 已放進暫存區）拒絕丟棄，避免清掉任務後留下沒人處理的 squash。
    func testDiscardIsRefusedWhileMergeIsInProgress() async throws {
        let (manager, id) = try await makeReviewingTask()
        _ = try await manager.beginMerge(id)
        XCTAssertTrue(manager.isBusy(id))

        await manager.discard(id)
        XCTAssertNotNil(manager.task(id), "合併進行中不丟棄")
        XCTAssertFalse(git.callNames().contains("removeWorktree"))

        try await manager.cancelMerge(id)
        XCTAssertFalse(manager.isBusy(id))
        await manager.discard(id)
        XCTAssertNil(manager.task(id))
    }

    func testSecondMergeIsRefusedWhileFirstIsInProgress() async throws {
        let (manager, id) = try await makeReviewingTask()
        _ = try await manager.beginMerge(id)

        do {
            _ = try await manager.beginMerge(id)
            XCTFail("應拒絕")
        } catch TaskManagerError.busy {}
        XCTAssertEqual(git.callNames().filter { $0 == "squashMerge" }.count, 1)
    }

    /// 建立途中取消（git worktree add 被中止）：這次建出的 worktree 與 branch 倒序移除。
    func testCancelledCreateRollsBackWorktreeAndBranch() async throws {
        let manager = makeManager()
        git.fail("addWorktree", with: CancellationError())

        do {
            _ = try await manager.create(draft)
            XCTFail("應拋出取消")
        } catch is CancellationError {}

        XCTAssertEqual(Array(git.calls.suffix(2)), ["removeWorktree \(Self.worktreePath)", "deleteBranch task/fix-login"])
        XCTAssertTrue(manager.tasks.isEmpty)
    }

    /// 呼叫端在 git 卡住時取消：回滾不繼承取消，真的 git 才會執行，建了一半的 worktree 與 branch 確實移除後才拋出取消。
    func testCancelledCreateRollsBackOutsideTheCancelledTask() async throws {
        let manager = makeManager()
        git.addWorktreeHangs = true
        git.cleanupHonorsCancellation = true

        let creation = Task { try await manager.create(draft) }
        while !git.callNames().contains("addWorktree") { await Task.yield() }
        while !git.worktrees.contains(Self.worktreePath) { await Task.yield() }
        creation.cancel()
        do {
            _ = try await creation.value
            XCTFail("應拋出取消")
        } catch is CancellationError {}

        XCTAssertEqual(Array(git.calls.suffix(2)), ["removeWorktree \(Self.worktreePath)", "deleteBranch task/fix-login"])
        XCTAssertFalse(git.worktrees.contains(Self.worktreePath), "worktree 已移除")
        XCTAssertFalse(git.existingBranches.contains("task/fix-login"), "branch 已刪除")
        XCTAssertTrue(manager.tasks.isEmpty)
    }

    // MARK: - Project 環境變數

    func testTaskWorkspaceLinksRepositoryProject() async throws {
        let project = ProjectModel(
            id: ProjectID(), name: "splex", rootDirectory: Self.repositoryRoot, environment: ["P": "1"])
        let manager = makeManager(workspaceDocument: WorkspaceDocument(projects: [project]))

        let id = try await manager.create(draft)

        let task = try XCTUnwrap(manager.task(id))
        XCTAssertEqual(workspaces.workspace(task.workspaceID)?.projectID, project.id)
        XCTAssertEqual(engine.createdSessions.first?.configuration.environment["P"], "1")
    }

    func testTaskWorkspaceWithoutProjectStaysUnlinked() async throws {
        let manager = makeManager()

        let id = try await manager.create(draft)

        let task = try XCTUnwrap(manager.task(id))
        XCTAssertNil(workspaces.workspace(task.workspaceID)?.projectID)
        XCTAssertTrue(workspaces.projects.isEmpty, "建立任務不會自己建 Project")
    }

    func testLinkTaskWorkspacesOfRepository() {
        let first = Self.task(state: .working, path: "/w/splex-tasks/a")
        let second = Self.task(state: .working, path: "/w/splex-tasks/b")
        let otherWorkspaceID = WorkspaceID()
        let other = TaskModel(
            id: TaskID(), name: "c", prompt: "做事", repositoryRoot: "/w/other", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/c", worktreePath: "/w/other-tasks/c",
            workspaceID: otherWorkspaceID, state: .working, createdAt: Date(timeIntervalSince1970: 1_760_000_000))
        var workspaceDocument = WorkspaceDocument()
        for task in [first, second, other] {
            workspaceDocument.workspaces.append(WorkspaceModel(
                id: task.workspaceID, name: task.name, projectID: nil, workingDirectory: task.worktreePath,
                createdAt: Date(), updatedAt: Date()))
        }
        let manager = makeManager(
            document: TaskDocument(tasks: [first, second, other]), workspaceDocument: workspaceDocument)
        let projectID = workspaces.saveCheckSettings(ProjectCheckSettings(), forRepository: Self.repositoryRoot)

        manager.linkTaskWorkspaces(ofRepository: Self.repositoryRoot, toProject: projectID)

        XCTAssertEqual(workspaces.workspace(first.workspaceID)?.projectID, projectID)
        XCTAssertEqual(workspaces.workspace(second.workspaceID)?.projectID, projectID)
        XCTAssertNil(workspaces.workspace(other.workspaceID)?.projectID)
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

extension TaskManagerTests {
    func testReleasingBusyNotifiesOnceAfterMergeOrCleanupEnds() async throws {
        enum Operation { case begin, cancel, finish, discard, retry }
        enum Event: Equatable { case release, change(busy: Bool), removed(TaskRemovalReason) }
        struct Scenario {
            let name: String
            let operation: Operation
            var failures: [(String, any Error)] = []
            var error: (any Error)?
            var state: TaskState? = .reviewing
            var removal: TaskRemovalReason?
            var merged = false
        }

        let commitError = GitError.commandFailed(stderr: "hook rejected")
        let resetError = GitError.commandFailed(stderr: "reset rejected")
        let conflict = TaskGitError.conflicts(["a.txt"])
        let staged = TaskGitError.stagedChanges(["別人.txt"])
        let cleanupError = GitError.commandFailed(stderr: "locked")
        let cleanupFailed = TaskState.cleanupFailed(step: .removeWorktree, message: "locked")
        let scenarios = [
            Scenario(name: "取消", operation: .cancel),
            Scenario(name: "取消時還原失敗", operation: .cancel, failures: [("resetMerge", resetError)], error: resetError),
            Scenario(name: "收齊失敗", operation: .begin, failures: [("commitAll", commitError)], error: commitError),
            Scenario(name: "衝突", operation: .begin, failures: [("squashMerge", conflict)], error: conflict),
            Scenario(name: "暫存區有修改", operation: .begin, failures: [("squashMerge", staged)], error: staged),
            Scenario(name: "提交失敗後還原", operation: .finish, failures: [("commit", commitError)], error: commitError),
            Scenario(name: "提交失敗且無法還原", operation: .finish,
                     failures: [("commit", commitError), ("resetMerge", resetError)],
                     error: TaskManagerError.mergeNotReverted("hook rejected\nreset rejected")),
            Scenario(name: "提交後清理失敗", operation: .finish, failures: [("removeWorktree", cleanupError)],
                     state: cleanupFailed, merged: true),
            Scenario(name: "合併成功", operation: .finish, state: nil, removal: .merged, merged: true),
            Scenario(name: "丟棄成功", operation: .discard, state: nil, removal: .discarded),
            Scenario(name: "丟棄時清理失敗", operation: .discard, failures: [("removeWorktree", cleanupError)],
                     state: cleanupFailed),
            Scenario(name: "重試清理成功", operation: .retry, state: nil, removal: .discarded),
            Scenario(name: "重試清理再失敗", operation: .retry, failures: [("removeWorktree", cleanupError)],
                     state: cleanupFailed),
        ]
        for scenario in scenarios {
            git = FakeTaskGit()
            let (manager, id) = try await makeReviewingTask()
            if scenario.operation == .retry {
                git.fail("removeWorktree", with: cleanupError)
                await manager.discard(id)
                XCTAssertEqual(manager.task(id)?.state, cleanupFailed)
            }

            var events: [Event] = []
            var lastGitCallAtRelease: String?
            manager.onWillReleaseWorktree = { _ in
                XCTAssertTrue(manager.isBusy(id), scenario.name)
                events.append(.release)
            }
            manager.onChange = {
                let busy = manager.isBusy(id)
                events.append(.change(busy: busy))
                if !busy { lastGitCallAtRelease = self.git.callNames().last }
            }
            manager.onTaskRemoved = { removedID, reason in
                XCTAssertEqual(removedID, id, scenario.name)
                XCTAssertNil(manager.task(id), scenario.name)
                events.append(.removed(reason))
            }
            defer {
                manager.onChange = nil
                manager.onTaskRemoved = nil
                manager.onWillReleaseWorktree = nil
            }

            if scenario.operation == .cancel || scenario.operation == .finish {
                _ = try await manager.beginMerge(id)
                XCTAssertTrue(manager.isBusy(id), scenario.name)
                XCTAssertEqual(events, [.release], scenario.name)
                events.removeAll()
            }
            for (method, error) in scenario.failures { git.fail(method, with: error) }
            let saveCount = saved.count
            do {
                switch scenario.operation {
                case .begin: _ = try await manager.beginMerge(id)
                case .cancel:
                    try await manager.cancelMerge(id)
                    try await manager.cancelMerge(id)
                case .finish: try await manager.finishMerge(id, message: "合併")
                case .discard: await manager.discard(id)
                case .retry: await manager.retryCleanup(id)
                }
                XCTAssertNil(scenario.error, scenario.name)
            } catch {
                switch scenario.error {
                case let expected as GitError: XCTAssertEqual(error as? GitError, expected, scenario.name)
                case let expected as TaskGitError: XCTAssertEqual(error as? TaskGitError, expected, scenario.name)
                case let expected as TaskManagerError: XCTAssertEqual(error as? TaskManagerError, expected, scenario.name)
                default: XCTFail("\(scenario.name)：\(error)")
                }
            }

            let idle = Event.change(busy: false)
            XCTAssertEqual(events.filter { $0 == idle }, [idle], scenario.name)
            XCTAssertEqual(events.last, idle, scenario.name)
            if let removal = scenario.removal {
                XCTAssertEqual(Array(events.suffix(2)), [.removed(removal), idle], scenario.name)
            }
            if scenario.operation == .begin || scenario.operation == .discard || scenario.operation == .retry {
                XCTAssertEqual(events.first, .release, scenario.name)
            }
            if scenario.operation == .cancel {
                XCTAssertEqual(saved.count, saveCount, scenario.name)
            }
            if scenario.operation == .cancel || (scenario.operation == .finish && scenario.error != nil) {
                XCTAssertEqual(lastGitCallAtRelease, "resetMerge", scenario.name)
            }
            XCTAssertFalse(manager.isBusy(id), scenario.name)
            XCTAssertEqual(manager.task(id)?.state, scenario.state, scenario.name)
            XCTAssertEqual(manager.task(id)?.mergeCommitted, scenario.state == nil ? nil : scenario.merged, scenario.name)
        }
    }
}

extension TaskManagerTests {
    func testMergeWithoutIssueURLKeepsManualAndGroupMessages() async throws {
        let manager = makeManager()
        git.mainWorktreeRoots[Self.repositoryRoot] = Self.repositoryRoot
        var draft = draft
        draft.name = "Closes #8"
        draft.prompt = "舊版存檔後的描述"
        let manual = try await manager.create(draft)
        let group = try await manager.createBotTask(
            repository: Self.repositoryRoot, name: draft.name, prompt: draft.prompt, botName: "小組")
        for id in [manual, group] {
            let message = try await manager.beginMerge(id)
            XCTAssertEqual(message, "Closes #8\n\n舊版存檔後的描述")
            XCTAssertEqual(git.calls.last(where: { $0.hasPrefix("commitAll ") }),
                           "commitAll Splex: 合併前收齊 Closes #8 的修改")
            try await manager.cancelMerge(id)
        }
    }

    func testBothAgentCommandsReceiveOneUnchangedIssuePromptArgument() throws {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("IssueTaskCLI-\(UUID())")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: bin) }
        let fakeShell = bin.appendingPathComponent("shell")
        let output = bin.appendingPathComponent("args")
        let marker = bin.appendingPathComponent("executed")
        let seed = "單據描述\n`touch \"\(marker.path)\"` $(touch \"\(marker.path)\") ' \" \\ 中文\n"
        let prompt = seed + String(repeating: "測", count: 16_000 - seed.unicodeScalars.count)
        let expected = Data(("2\u{0}--\u{0}" + prompt + "\u{0}").utf8)
        let cli = #"""
            #!/bin/sh
            printf '%s\0' "$#" "$@" > "$ARGS_PATH"
            """#
        try #"""
            #!/bin/sh
            if [ "$1" = "-lic" ]; then exec /bin/sh -c "$2"; fi
            exit 0
            """#.write(to: fakeShell, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeShell.path)
        for agent in TaskAgent.allCases {
            let executable = bin.appendingPathComponent(agent.rawValue)
            try cli.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            if FileManager.default.fileExists(atPath: output.path) { try FileManager.default.removeItem(at: output) }
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/bash")
            shell.arguments = ["--noprofile", "--norc", "-c", "exec -l \(TaskManager.launchCommand(for: agent))"]
            shell.environment = ["SHELL": fakeShell.path, "PATH": "\(bin.path):/usr/bin:/bin", "ARGS_PATH": output.path,
                                 TaskManager.promptEnvironmentKey: prompt]
            try shell.run()
            shell.waitUntilExit()
            XCTAssertEqual(shell.terminationStatus, 0)
            XCTAssertEqual(try Data(contentsOf: output), expected, agent.rawValue)
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        }
    }
}

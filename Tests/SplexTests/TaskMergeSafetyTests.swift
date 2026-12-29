import AppKit
import XCTest
@testable import Splex

/// 合併期間（commit 訊息 sheet 開著時）agent 或別的 session 仍在動 git，合併、取消與清理都不能弄丟它們的內容。
/// 用真的 git repo 走 `TaskManager`，因為弄丟內容的是 git 指令本身的行為。
@MainActor
final class TaskMergeSafetyTests: XCTestCase {
    private var parent: URL!
    private var repository: URL!
    private var worktree: URL!
    private var saved = TaskDocument()
    private var workspaces: WorkspaceManager!
    private var manager: TaskManager!
    private var id: TaskID!

    override func setUp() async throws {
        parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexTaskMergeSafetyTests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        repository = parent.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try run("init", "-q", "-b", "main")
        try run("config", "user.name", "Test")
        try run("config", "user.email", "test@example.com")
        try run("config", "commit.gpgsign", "false")
        for name in ["a.txt", "b.txt", "[b].txt"] { try write(name, "base\n") }
        try run("add", "-A")
        try run("commit", "-qm", "first")

        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil,
            locateConversation: { _ in nil })
        manager = makeManager(document: TaskDocument())
        id = try await manager.create(TaskManager.Draft(
            repositoryRoot: repository.path, baseBranch: "main", name: "Fix Login", prompt: "把登入修好"))
        worktree = URL(fileURLWithPath: try XCTUnwrap(manager.task(id)).worktreePath)
        // 任務改一個檔、新增一個檔、刪一個檔名當成 pathspec 會比對到 b.txt 的檔。
        try write("a.txt", "task\n", in: worktree)
        try write("new.txt", "task\n", in: worktree)
        try run("rm", "-q", ":(literal)[b].txt", in: worktree)
        manager.startReview(id)
    }

    override func tearDown() async throws {
        manager = nil
        workspaces = nil
        try? FileManager.default.removeItem(at: parent)
    }

    private func makeManager(document: TaskDocument, git: TaskGitCLI = TaskGitCLI()) -> TaskManager {
        TaskManager(
            workspaces: workspaces, git: git, document: document,
            save: { [unowned self] in saved = $0 },
            directoryExists: { FileManager.default.fileExists(atPath: $0) }, now: { Date() }, flush: {})
    }

    func testHiddenEditDuringReleaseBlocksMergeUntilSettled() async throws {
        let before = try output("rev-parse", "HEAD")
        let taskHead = try output("rev-parse", "HEAD", in: worktree)
        let indexPath = try output("rev-parse", "--path-format=absolute", "--git-path", "index", in: worktree)
            .trimmingCharacters(in: .newlines)
        try run("update-index", "--skip-worktree", "--", "b.txt", in: worktree)
        let index = try Data(contentsOf: URL(fileURLWithPath: indexPath))
        manager.onWillReleaseWorktree = { _ in try? self.write("b.txt", "hidden\n", in: self.worktree) }

        do {
            _ = try await manager.beginMerge(id)
            try await manager.finishMerge(id, message: "unexpected merge")
            XCTFail("合併應在收齊修改之前擋下。worktree 是否保留：\(exists(worktree))，主線 b.txt：\(try read("b.txt"))")
            return
        } catch {
            let detail = TaskManager.describe(error)
            XCTAssertTrue(detail.contains("還沒有合併，主工作目錄沒有變動。"), detail)
            XCTAssertTrue(detail.contains("git update-index --no-skip-worktree -- <檔案>"), detail)
            XCTAssertTrue(detail.contains("b.txt"), detail)
        }
        XCTAssertFalse(manager.isBusy(id))
        XCTAssertEqual(manager.task(id)?.state, .reviewing)
        XCTAssertEqual(try output("rev-parse", "HEAD"), before)
        XCTAssertEqual(try output("status", "--porcelain"), "")
        XCTAssertEqual(try output("rev-parse", "HEAD", in: worktree), taskHead)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: indexPath)), index)
        guard !manager.isBusy(id) else { return }

        manager.onWillReleaseWorktree = nil
        try run("update-index", "--no-skip-worktree", "--", "b.txt", in: worktree)
        try run("add", "-A", in: worktree)
        try run("commit", "-qm", "settle edits", in: worktree)
        _ = try await manager.beginMerge(id)
        try await manager.finishMerge(id, message: "merge")
        XCTAssertEqual(try read("b.txt"), "hidden\n")
        XCTAssertEqual(try read("a.txt"), "task\n")
    }

    func testCLIDiscardPreservesRealHiddenEditsAtEitherGate() async throws {
        try run("reset", "--hard", "HEAD", in: worktree)
        try run("clean", "-fd", in: worktree)
        try run("update-index", "--assume-unchanged", "--", "b.txt", in: worktree)
        let pane = PaneID()
        var task = try XCTUnwrap(manager.task(id))
        task.origin = TaskOrigin(workspaceID: WorkspaceID(), paneID: pane, workspaceName: "Requester")
        manager = makeManager(document: TaskDocument(tasks: [task]))
        let discarder = TaskDiscarder(
            tasks: manager, workspaces: workspaces,
            agentState: AgentStopState(agentPaneStatus: { _ in .none }, workspaceStatus: { _ in nil }))

        manager.onWillReleaseWorktree = { _ in try? self.write("b.txt", "hidden\n", in: self.worktree) }
        await assertThrows { try await discarder.discard(task, by: pane) }
        XCTAssertEqual(manager.task(id)?.state, .reviewing)
        XCTAssertFalse(manager.isBusy(id))
        XCTAssertNotNil(workspaces.workspace(task.workspaceID))
        XCTAssertTrue(exists(worktree))
        guard exists(worktree) else { return }
        XCTAssertEqual(try output("branch", "--show-current", in: worktree), "\(task.branch)\n")
        try run("update-index", "--no-assume-unchanged", "--", "b.txt", in: worktree)
        try run("commit", "-qam", "settle after refusal", in: worktree)
        try run("merge", "--ff-only", task.branch)
        try run("update-index", "--assume-unchanged", "--", "b.txt", in: worktree)

        manager.onWillReleaseWorktree = nil
        workspaces.onChange = { [unowned self] _ in
            if workspaces.workspace(task.workspaceID) == nil {
                try? write("b.txt", "closed\n", in: worktree)
            }
        }
        defer { workspaces.onChange = nil }
        do {
            try await discarder.discard(task, by: pane)
            XCTFail("應回報 Workspace 已關閉、清理未完成")
        } catch TaskDiscardError.cleanupFailed(let step, let message) {
            XCTAssertEqual(step, .removeWorktree)
            XCTAssertTrue(message.contains("b.txt"), message)
        }
        XCTAssertFalse(manager.isBusy(id))
        XCTAssertNil(workspaces.workspace(task.workspaceID))
        XCTAssertEqual(try String(contentsOf: worktree.appendingPathComponent("b.txt"), encoding: .utf8), "closed\n")
        XCTAssertEqual(try output("branch", "--show-current", in: worktree), "\(task.branch)\n")
    }

    func testCLIDiscardSucceedsAfterUnhidingAndMerging() async throws {
        try run("reset", "--hard", "HEAD", in: worktree)
        try run("clean", "-fd", in: worktree)
        try run("update-index", "--skip-worktree", "--", "b.txt", in: worktree)
        try write("b.txt", "keep this edit\n", in: worktree)
        let pane = PaneID()
        var task = try XCTUnwrap(manager.task(id))
        task.origin = TaskOrigin(workspaceID: WorkspaceID(), paneID: pane, workspaceName: "Requester")
        manager = makeManager(document: TaskDocument(tasks: [task]))
        let discarder = TaskDiscarder(
            tasks: manager, workspaces: workspaces,
            agentState: AgentStopState(agentPaneStatus: { _ in .none }, workspaceStatus: { _ in nil }))

        do {
            try await discarder.discard(task, by: pane)
            return XCTFail("CLI 應擋下還沒被保留的修改")
        } catch TaskDiscardError.hiddenChanges(.paths(let paths)) {
            XCTAssertEqual(paths, ["b.txt"])
        }

        try run("update-index", "--no-assume-unchanged", "--", "b.txt", in: worktree)
        try run("update-index", "--no-skip-worktree", "--", "b.txt", in: worktree)
        try run("add", "--", "b.txt", in: worktree)
        try run("commit", "-qm", "preserve hidden edit", in: worktree)
        try run("merge", "--ff-only", task.branch)
        try await discarder.discard(task, by: pane)
        XCTAssertNil(manager.task(id))
        XCTAssertFalse(exists(worktree))
        XCTAssertEqual(try read("b.txt"), "keep this edit\n")
    }

    func testFinishMergeAndRetryKeepHiddenEdits() async throws {
        _ = try await manager.beginMerge(id)
        let task = try XCTUnwrap(manager.task(id))
        try run("update-index", "--skip-worktree", "--", "b.txt", in: worktree)
        try write("b.txt", "late hidden\n", in: worktree)
        try await manager.finishMerge(id, message: "merge")

        guard case .cleanupFailed(.deleteWorkspace, let message) = manager.task(id)?.state else {
            return XCTFail("應保留合併後才出現隱藏修改的任務")
        }
        XCTAssertTrue(message.contains("已合併到 main，只剩清理還沒完成。"), message)
        XCTAssertTrue(message.contains("b.txt"), message)
        XCTAssertNotNil(workspaces.workspace(task.workspaceID))
        XCTAssertEqual(try read("b.txt"), "base\n")
        XCTAssertEqual(try output("rev-list", "--count", "main"), "2\n")
        await manager.retryCleanup(id)
        XCTAssertFalse(manager.isBusy(id))
        XCTAssertEqual(manager.task(id)?.state, .cleanupFailed(step: .deleteWorkspace, message: message))
        XCTAssertEqual(try String(contentsOf: worktree.appendingPathComponent("b.txt"), encoding: .utf8), "late hidden\n")
        XCTAssertEqual(try output("ls-files", "-v", "b.txt", in: worktree), "S b.txt\n")
    }

    func testDiscardConfirmationListsRealHiddenEdit() async throws {
        try run("update-index", "--skip-worktree", "--", "b.txt", in: worktree)
        try write("b.txt", "hidden\n", in: worktree)
        let issues = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources, tasks: manager,
            logRoot: TestCheckLogs.root, gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver)
        let window = try XCTUnwrap(controller.window)
        defer {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller.discardTask(id)
        for _ in 0..<200 where window.attachedSheet == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let sheet = try XCTUnwrap(window.attachedSheet)
        func text(in view: NSView) -> [String] {
            (view as? NSTextField).map { [$0.stringValue] } ?? view.subviews.flatMap(text)
        }
        let detail = text(in: try XCTUnwrap(sheet.contentView)).joined(separator: "\n")
        XCTAssertTrue(detail.contains("被 Git 標記隱藏、git status 看不到的修改（1 個檔案）：b.txt"), detail)
        window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
        XCTAssertTrue(exists(worktree))
    }

    func testConfirmedHiddenPathsDoNotBypassSavingLateChanges() async throws {
        _ = try await manager.beginMerge(id)
        let task = try XCTUnwrap(manager.task(id))
        try run("update-index", "--skip-worktree", "--", "b.txt", in: worktree)
        try write("b.txt", "late hidden\n", in: worktree)
        try write("late.txt", "late visible\n", in: worktree)
        try await manager.finishMerge(id, message: "merge")
        XCTAssertEqual(try output("status", "--porcelain", in: worktree), "?? late.txt\n")
        XCTAssertNotNil(workspaces.workspace(task.workspaceID))
        let retry = await manager.retryCleanup(id)
        XCTAssertEqual(retry, .paths(["b.txt"]))

        let blocked = await manager.discard(id, acknowledged: .paths(["b.txt"]))
        XCTAssertNil(blocked)
        guard case .cleanupFailed(.removeWorktree, let message) = manager.task(id)?.state else {
            return XCTFail("一般修改應照舊存入任務 branch 並停下")
        }
        XCTAssertTrue(message.contains("任務又有新的修改"), message)
        XCTAssertEqual(try output("show", "HEAD:late.txt", in: worktree), "late visible\n")
        XCTAssertEqual(try output("show", "HEAD:b.txt", in: worktree), "base\n")
        XCTAssertEqual(try output("ls-files", "-v", "b.txt", in: worktree), "S b.txt\n")
        let retryAfterCommit = await manager.retryCleanup(id)
        XCTAssertEqual(retryAfterCommit, .paths(["b.txt"]))
        await manager.discard(id, acknowledged: .paths(["b.txt"]))
        XCTAssertNil(manager.task(id))
        XCTAssertFalse(exists(worktree))
    }

    func testReloadedLockedWorktreeRetryRequiresAcknowledgingHiddenEdits() async throws {
        let task = try XCTUnwrap(manager.task(id))
        try run("worktree", "lock", worktree.path)
        await manager.discard(id)
        guard case .cleanupFailed(.removeWorktree, _) = manager.task(id)?.state else {
            return XCTFail("鎖住的 worktree 應在移除步驟失敗")
        }
        manager = makeManager(document: saved)
        try run("worktree", "unlock", worktree.path)
        try run("update-index", "--assume-unchanged", "--", "b.txt", in: worktree)
        try write("b.txt", "protected\n", in: worktree)
        let blocked = await manager.retryCleanup(id)
        XCTAssertEqual(blocked, .paths(["b.txt"]))
        guard case .cleanupFailed(.removeWorktree, let message) = manager.task(id)?.state else {
            return XCTFail("重試應保留原步驟")
        }
        XCTAssertTrue(message.contains("先保留下來：b.txt"), message)
        XCTAssertEqual(try String(contentsOf: worktree.appendingPathComponent("b.txt"), encoding: .utf8), "protected\n")
        XCTAssertEqual(try output("ls-files", "-v", "b.txt", in: worktree), "h b.txt\n")
        XCTAssertEqual(try output("branch", "--show-current", in: worktree), "\(task.branch)\n")
        await manager.discard(id, acknowledged: try XCTUnwrap(blocked))
        XCTAssertNil(manager.task(id))
        XCTAssertFalse(exists(worktree))
        XCTAssertEqual(try output("branch", "--list", task.branch), "")
    }

    func testUnacknowledgedHiddenEditsBlockRetriedWorktreeRemoval() async throws {
        let task = try XCTUnwrap(manager.task(id))
        try run("worktree", "lock", worktree.path)
        await manager.discard(id)
        guard case .cleanupFailed(.removeWorktree, _) = manager.task(id)?.state else {
            return XCTFail("前提：工作目錄鎖住而停在移除步驟")
        }
        manager = makeManager(document: saved)
        try run("worktree", "unlock", worktree.path)
        try run("update-index", "--assume-unchanged", "--", "b.txt", in: worktree)
        try write("b.txt", "protected by retry\n", in: worktree)

        await manager.retryCleanup(id)

        XCTAssertFalse(manager.isBusy(id))
        XCTAssertNotNil(manager.task(id))
        XCTAssertTrue(exists(worktree))
        XCTAssertTrue(try output("branch", "--list", task.branch).contains(task.branch))
    }

    func testDeleteBranchCleanupNeverTouchesReusedWorktreePath() async throws {
        var task = try XCTUnwrap(manager.task(id))
        try run("worktree", "remove", "--force", worktree.path)
        try run("worktree", "add", "-qb", "reused", worktree.path, "main")
        try run("update-index", "--skip-worktree", "--", "b.txt", in: worktree)
        try write("b.txt", "another task\n", in: worktree)
        task.state = .cleanupFailed(step: .deleteBranch, message: "delete branch interrupted")
        workspaces.deleteWorkspace(task.workspaceID)
        for confirmedDiscard in [false, true] {
            if confirmedDiscard { try run("branch", task.branch) }
            manager = makeManager(document: TaskDocument(tasks: [task]))
            if confirmedDiscard {
                let summary = try await manager.discardSummary(id)
                XCTAssertEqual(summary.hiddenChanges, .paths([]))
                await manager.discard(id, acknowledged: summary.hiddenChanges)
            } else {
                await manager.retryCleanup(id)
            }
            XCTAssertNil(manager.task(id))
            XCTAssertEqual(try output("branch", "--list", task.branch), "")
            XCTAssertEqual(try output("branch", "--show-current", in: worktree), "reused\n")
            XCTAssertEqual(try output("ls-files", "-v", "b.txt", in: worktree), "S b.txt\n")
            XCTAssertEqual(try String(contentsOf: worktree.appendingPathComponent("b.txt"), encoding: .utf8),
                           "another task\n")
        }
    }

    // MARK: - 合併期間 agent 的 commit

    func testMergeWithoutLateChangesCleansUpCompletely() async throws {
        _ = try await manager.beginMerge(id)

        try await manager.finishMerge(id, message: "m")

        XCTAssertNil(manager.task(id))
        XCTAssertFalse(exists(worktree))
        XCTAssertEqual(try output("branch", "--list", "task/*"), "")
        XCTAssertEqual(try output("show", "main:new.txt"), "task\n")
    }

    func testEditDuringSecondHiddenChangesQueryIsCommittedBeforeCleanup() async throws {
        let script = parent.appendingPathComponent("git-write-during-query")
        // 只在合併後的第二次隱藏修改查詢寫檔，第一次一般修改檢查此時已完成。
        try #"""
            #!/bin/sh
            fixture="$(dirname "$0")"
            case " $* " in
                *" ls-files -v -z "*)
                    if [ -f "$fixture/armed" ]; then
                        if [ -f "$fixture/queried" ]; then
                            printf 'written during hidden query\n' > "$2/late-during-query.txt" || exit 1
                        else
                            touch "$fixture/queried" || exit 1
                        fi
                    fi
                    ;;
            esac
            exec /usr/bin/git "$@"
            """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        manager = makeManager(document: saved, git: TaskGitCLI(runner: GitCommandRunner(executable: script)))
        let task = try XCTUnwrap(manager.task(id))
        _ = try await manager.beginMerge(id)
        try Data().write(to: parent.appendingPathComponent("armed"))

        try await manager.finishMerge(id, message: "m")

        XCTAssertFalse(manager.isBusy(id))
        XCTAssertFalse(try output("branch", "--list", task.branch).isEmpty)
        XCTAssertTrue(exists(worktree))
        guard case .cleanupFailed(.removeWorktree, let message)? = manager.task(id)?.state else {
            return XCTFail("應保留清理未完成的紀錄")
        }
        XCTAssertTrue(message.contains("合併之後任務又有新的修改"), message)
        XCTAssertEqual(try output("show", "\(task.branch):late-during-query.txt"), "written during hidden query\n")
        XCTAssertEqual(try output("status", "--porcelain", in: worktree), "")
    }

    func testCommitMadeByAgentDuringMergeIsKept() async throws {
        _ = try await manager.beginMerge(id)
        try commitInWorktree("late.txt")

        try await manager.finishMerge(id, message: "m")

        guard case .cleanupFailed(.removeWorktree, let message)? = manager.task(id)?.state else {
            return XCTFail("要停在移除 worktree 之前，現在是 \(String(describing: manager.task(id)?.state))")
        }
        XCTAssertTrue(message.contains("task/fix-login"), message)
        XCTAssertEqual(try output("show", "task/fix-login:late.txt"), "late\n")
        XCTAssertTrue(exists(worktree))
    }

    /// 說明過一次之後，使用者按重試代表確認不需要，這時才清理。
    func testRetryAfterLateCommitNoticeCleansUp() async throws {
        _ = try await manager.beginMerge(id)
        try commitInWorktree("late.txt")
        try await manager.finishMerge(id, message: "m")
        XCTAssertNotNil(manager.task(id), "前提：先停下來說明")

        await manager.retryCleanup(id)

        XCTAssertNil(manager.task(id))
        XCTAssertFalse(exists(worktree))
        XCTAssertEqual(try output("branch", "--list", "task/*"), "")
    }

    /// 沒有 branch 指著的 commit，移除 worktree 之後就找不回來。
    func testCommitOnDetachedHeadDuringMergeIsKept() async throws {
        _ = try await manager.beginMerge(id)
        try run("checkout", "-q", "--detach", in: worktree)
        try commitInWorktree("late.txt")

        try await manager.finishMerge(id, message: "m")

        guard case .cleanupFailed(.removeWorktree, _)? = manager.task(id)?.state else {
            return XCTFail("要停在移除 worktree 之前，現在是 \(String(describing: manager.task(id)?.state))")
        }
        XCTAssertEqual(try output("show", "HEAD:late.txt", in: worktree), "late\n")
    }

    /// 清理先因別的原因停下、App 重開過，這之間的 commit 一樣要保住（合併到哪個 commit 要存進紀錄）。
    func testLateCommitIsKeptAfterRelaunch() async throws {
        _ = try await manager.beginMerge(id)
        try run("worktree", "lock", worktree.path)  // 鎖住的 worktree 用一個 --force 移不掉
        try await manager.finishMerge(id, message: "m")
        guard case .cleanupFailed(.removeWorktree, _)? = manager.task(id)?.state else {
            return XCTFail("前提：清理停在移除 worktree")
        }
        try run("worktree", "unlock", worktree.path)
        try commitInWorktree("late.txt")

        let encoded = try JSONEncoder().encode(saved)
        manager = makeManager(document: try JSONDecoder().decode(TaskDocument.self, from: encoded))
        await manager.retryCleanup(id)

        XCTAssertNotNil(manager.task(id), "還沒收好的 commit 要先讓使用者知道")
        XCTAssertEqual(try output("branch", "--list", "--format=%(refname:short)", "task/*"), "task/fix-login\n")
        XCTAssertEqual(try output("show", "task/fix-login:late.txt"), "late\n")
    }

    // MARK: - 合併期間別的 session 暫存的修改

    func testCancelMergeKeepsChangesStagedByOthers() async throws {
        _ = try await manager.beginMerge(id)
        try stageOthersChanges()

        try await manager.cancelMerge(id)

        try assertOnlyOthersChangesRemain()
    }

    func testCommitFailureKeepsChangesStagedByOthers() async throws {
        let hook = repository.appendingPathComponent(".git/hooks/pre-commit")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho rejected >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        _ = try await manager.beginMerge(id)
        try stageOthersChanges()

        await assertThrows { try await self.manager.finishMerge(self.id, message: "m") }

        try assertOnlyOthersChangesRemain()
        XCTAssertEqual(manager.task(id)?.state, .reviewing)
    }

    /// 沒有別人的修改時，取消要完整回到合併前，也不留下 git 的 squash 訊息檔（會變成下一次 commit 的預設訊息）。
    func testCancelMergeRestoresEverythingTheSquashTouched() async throws {
        _ = try await manager.beginMerge(id)

        try await manager.cancelMerge(id)

        XCTAssertEqual(try output("status", "--porcelain"), "")
        XCTAssertEqual(try read("a.txt"), "base\n")
        XCTAssertEqual(try read("[b].txt"), "base\n")
        XCTAssertFalse(exists(repository.appendingPathComponent(".git/SQUASH_MSG")))
    }

    /// 別人在合併放進來的同一個檔案上又改了：分不出哪些是誰的，整個不動並回報。
    func testCancelMergeRefusesWhenOthersStagedOnTopOfSquash() async throws {
        _ = try await manager.beginMerge(id)
        try write("a.txt", "task\nothers\n")
        try run("add", "a.txt")
        let before = try output("status", "--porcelain")

        await assertThrows { try await self.manager.cancelMerge(self.id) }

        XCTAssertEqual(try read("a.txt"), "task\nothers\n")
        XCTAssertEqual(try output("status", "--porcelain"), before, "不能只還原一半")
    }

    func testCancelMergeRefusesWhenOthersEditedOnTopOfSquash() async throws {
        _ = try await manager.beginMerge(id)
        try write("new.txt", "task\nothers\n")
        let before = try output("status", "--porcelain")

        await assertThrows { try await self.manager.cancelMerge(self.id) }

        XCTAssertEqual(try read("new.txt"), "task\nothers\n")
        XCTAssertEqual(try output("status", "--porcelain"), before, "不能只還原一半")
    }

    /// 檢查通過之後、squash 之前別人暫存了修改：快轉的 squash 不會擋，會混在一起，所以要先停下來。
    func testBeginMergeRefusesWhenOthersStagedJustBefore() async throws {
        try stageOthersChanges()

        await assertThrows { _ = try await self.manager.beginMerge(self.id) }

        try assertOnlyOthersChangesRemain()
        XCTAssertFalse(manager.isBusy(id))
    }

    // MARK: - 輔助

    private func commitInWorktree(_ name: String) throws {
        try write(name, "late\n", in: worktree)
        try run("add", name, in: worktree)
        try run("commit", "-qm", "late commit by agent", in: worktree)
    }

    private func stageOthersChanges() throws {
        try write("b.txt", "others\n")
        try write("c.txt", "others\n")
        try run("add", "b.txt", "c.txt")
    }

    private func assertOnlyOthersChangesRemain(line: UInt = #line) throws {
        XCTAssertEqual(try output("status", "--porcelain"), "M  b.txt\nA  c.txt\n", line: line)
        XCTAssertEqual(try? read("b.txt"), "others\n", line: line)
        XCTAssertEqual(try? read("c.txt"), "others\n", line: line)
        XCTAssertEqual(try? read("a.txt"), "base\n", line: line)
    }

    private func assertThrows(line: UInt = #line, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("應拋錯", line: line)
        } catch {}
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: repository.appendingPathComponent(name), encoding: .utf8)
    }

    private func write(_ name: String, _ content: String, in directory: URL? = nil) throws {
        try content.write(to: (directory ?? repository).appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func run(_ arguments: String..., in directory: URL? = nil) throws {
        _ = try execute(arguments, in: directory ?? repository)
    }

    private func output(_ arguments: String..., in directory: URL? = nil) throws -> String {
        try execute(arguments, in: directory ?? repository)
    }

    private func execute(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "git", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "git \(arguments.joined(separator: " "))：\(text)"])
        }
        return text
    }
}

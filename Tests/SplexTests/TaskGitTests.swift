import XCTest
@testable import Splex

/// 在暫存資料夾建立真的 git repo，實際執行任務需要的 git 操作。
final class TaskGitTests: XCTestCase {
    /// 放 repo 與它旁邊 `.worktrees` 資料夾的上層資料夾。
    private var parent: URL!
    private var repository: URL!
    private let git = TaskGitCLI()

    override func setUpWithError() throws {
        parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexTaskGitTests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        repository = parent.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try run("init", "-q", "-b", "main")
        // TaskGitCLI 自己 commit 時用的身分與設定，寫在測試 repo 裡（worktree 共用），不依賴這台電腦的全域設定。
        // 不用 setenv：測試程序改過環境變數後，之後的整合測試在 libghostty 讀設定檔（ghostty_config_load_default_files）時會當掉。
        try run("config", "user.name", "Test")
        try run("config", "user.email", "test@example.com")
        try run("config", "commit.gpgsign", "false")
        try write("a.txt", "a\n")
        try write("b.txt", "b\n")
        try run("add", "-A")
        try run("commit", "-qm", "first")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: parent)
    }

    private var worktreePath: String { TaskSlug.worktreePath(for: "a", repositoryRoot: repository.path) }

    func testAddWorktreeCreatesBranchAtBaseCommit() async throws {
        let first = try await git.commit(of: "main", repository: repository.path)
        try write("a.txt", "a2\n")
        try run("commit", "-qam", "second")

        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: first)

        let headBranch = try await git.headBranch(worktree: worktreePath)
        XCTAssertEqual(headBranch, "task/a")
        let head = try await git.commit(of: "HEAD", repository: worktreePath)
        XCTAssertEqual(head, first, "從基底 commit 開出，不是 main 最新的 commit")
    }

    /// repo 上一層還沒有 `<repo>.worktrees` 資料夾時也能建立。
    func testAddWorktreeCreatesMissingParentFolder() async throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.appendingPathComponent("repo.worktrees").path))
        let base = try await git.commit(of: "main", repository: repository.path)

        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: base)

        XCTAssertTrue(FileManager.default.fileExists(atPath: worktreePath + "/a.txt"))
    }

    func testRemoveWorktreeAndDeleteBranch() async throws {
        let base = try await git.commit(of: "main", repository: repository.path)
        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: base)
        try "dirty\n".write(toFile: worktreePath + "/a.txt", atomically: true, encoding: .utf8)

        try await git.removeWorktree(repository: repository.path, path: worktreePath)
        try await git.deleteBranch("task/a", repository: repository.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: worktreePath), "有未 commit 的修改也照樣移除")
        XCTAssertFalse(try output("worktree", "list").contains(worktreePath))
        let exists = try await git.branchExists("task/a", repository: repository.path)
        XCTAssertFalse(exists)
        // 已經不存在時再呼叫一次不報錯（重試清理會遇到）。
        try await git.removeWorktree(repository: repository.path, path: worktreePath)
        try await git.deleteBranch("task/a", repository: repository.path)
    }

    func testRemoveWorktreePrunesWhenFolderIsGone() async throws {
        let base = try await git.commit(of: "main", repository: repository.path)
        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: base)
        try FileManager.default.removeItem(atPath: worktreePath)

        try await git.removeWorktree(repository: repository.path, path: worktreePath)

        XCTAssertFalse(try output("worktree", "list").contains(worktreePath))
    }

    /// git 回報 branch 或路徑已存在（被外部程序搶先）時改拋 `alreadyExists`，任務流程據此不回滾；其他錯誤維持原樣。
    func testAddWorktreeAlreadyExistsIsClassified() async throws {
        let git = TaskGitCLI(runner: try fakeGitRunner(stderr: "fatal: a branch named 'x' already exists"))
        do {
            try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "x", baseCommit: "HEAD")
            XCTFail("應該拋出錯誤")
        } catch let error as TaskGitError {
            XCTAssertEqual(error, .alreadyExists("fatal: a branch named 'x' already exists"))
        }

        let other = TaskGitCLI(runner: try fakeGitRunner(stderr: "fatal: invalid reference: x"))
        do {
            try await other.addWorktree(repository: repository.path, path: worktreePath, branch: "x", baseCommit: "HEAD")
            XCTFail("應該拋出錯誤")
        } catch let error as GitError {
            XCTAssertEqual(error, .commandFailed(stderr: "fatal: invalid reference: x"))
        }
    }

    /// 真的 git 遇到 branch 或資料夾已存在時，訊息（LC_ALL=C）也被認成 `alreadyExists`，而且不留下這次建的 branch。
    func testAddWorktreeCollisionsWithRealGitAreClassified() async throws {
        let base = try await git.commit(of: "main", repository: repository.path)
        try run("branch", "task/a")
        do {
            try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: base)
            XCTFail("branch 已存在，應該失敗")
        } catch TaskGitError.alreadyExists {}
        let kept = try await git.branchExists("task/a", repository: repository.path)
        XCTAssertTrue(kept, "別人的 branch 不刪")

        try FileManager.default.createDirectory(atPath: worktreePath + "/sub", withIntermediateDirectories: true)
        do {
            try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/b", baseCommit: base)
            XCTFail("資料夾已存在，應該失敗")
        } catch TaskGitError.alreadyExists {}
        let leftover = try await git.branchExists("task/b", repository: repository.path)
        XCTAssertFalse(leftover, "路徑衝突時 git 已先建好 branch，要刪掉，不留下這次建的東西")
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktreePath + "/sub"), "別人的資料夾不動")
    }

    func testBranchQueries() async throws {
        try run("branch", "dev")
        let current = try await git.currentBranch(repository: repository.path)
        XCTAssertEqual(current, "main")
        let branches = try await git.localBranches(repository: repository.path)
        XCTAssertEqual(branches, ["dev", "main"])
        let commit = try await git.commit(of: "main", repository: repository.path)
        XCTAssertEqual(commit.count, 40)
        let devExists = try await git.branchExists("dev", repository: repository.path)
        XCTAssertTrue(devExists)

        try run("checkout", "-q", "--detach")
        let detached = try await git.currentBranch(repository: repository.path)
        XCTAssertNil(detached)
    }

    /// 從任務 worktree 或 repo 的子資料夾都找回主工作目錄，新任務一律從主 repo 開出。
    func testMainWorktreeRootFromWorktreeAndSubfolder() async throws {
        let base = try await git.commit(of: "main", repository: repository.path)
        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: base)
        try FileManager.default.createDirectory(at: repository.appendingPathComponent("sub"), withIntermediateDirectories: true)

        let fromWorktree = try await git.mainWorktreeRoot(containing: worktreePath)
        let fromSubfolder = try await git.mainWorktreeRoot(containing: repository.appendingPathComponent("sub").path)

        XCTAssertEqual(fromWorktree, repository.path)
        XCTAssertEqual(fromSubfolder, repository.path)
    }

    // MARK: - 審閱與合併

    /// 從 main 開 worktree：commit 修改 a、未 commit 修改 b、新增未追蹤的 c；之後 main 再多一個只改 z 的 commit。
    private func makeTaskInProgress() async throws -> URL {
        try write("z.txt", "z\n")
        try run("add", "-A")
        try run("commit", "-qm", "add z")
        let base = try await git.commit(of: "main", repository: repository.path)
        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: base)
        let worktree = URL(fileURLWithPath: worktreePath)
        try write("a.txt", "a\ntask\n", in: worktree)
        try run("commit", "-qam", "task a", in: worktree)
        try write("b.txt", "b\ntask\n", in: worktree)
        try write("c.txt", "new\nfile\n", in: worktree)
        try write("z.txt", "z\nmain\n")
        try run("commit", "-qam", "main moves on")
        return worktree
    }

    func testReviewIncludesCommittedUncommittedAndUntrackedChanges() async throws {
        _ = try await makeTaskInProgress()

        let review = try await git.review(worktree: worktreePath, baseBranch: "main")

        XCTAssertEqual(review.changes.map(\.path), ["a.txt", "b.txt", "c.txt"], "main 後來改的 z.txt 不算")
        XCTAssertEqual(review.changes.last?.status, .added)
        XCTAssertEqual(review.insertions, 4, "a、b 各一行，c 兩行")
        XCTAssertEqual(review.deletions, 0)
        XCTAssertEqual(review.baseAheadCount, 1)
    }

    func testReviewDiffShowsUntrackedFileAsAdded() async throws {
        _ = try await makeTaskInProgress()
        let review = try await git.review(worktree: worktreePath, baseBranch: "main")
        let untracked = try XCTUnwrap(review.changes.last)

        let diff = try await git.reviewDiff(of: untracked, worktree: worktreePath, mergeBase: review.mergeBase)
        let body = diff.lines.filter { $0.kind == .addition || $0.kind == .deletion || $0.kind == .context }
        XCTAssertEqual(body.map(\.text), ["+new", "+file"])

        let tracked = try await git.reviewDiff(of: review.changes[1], worktree: worktreePath, mergeBase: review.mergeBase)
        XCTAssertTrue(tracked.lines.contains(GitDiffLine(kind: .addition, text: "+task")), "未 commit 的修改也比較")
    }

    func testPreflightReportsOverlappingUnstagedAndUntrackedPaths() async throws {
        _ = try await makeTaskInProgress()
        try write("a.txt", "a\nmine\n")
        try write("c.txt", "mine\n")
        try write("z2.txt", "staged\n")
        try run("add", "z2.txt")

        let status = try await git.mainTreeStatus(repository: repository.path)

        XCTAssertEqual(status.branch, "main")
        XCTAssertEqual(status.stagedPaths, ["z2.txt"])
        XCTAssertEqual(status.unstagedOrUntrackedPaths.sorted(), ["a.txt", "c.txt"])
    }

    /// 使用者留在 main 上、和任務無關的未暫存修改，在 squash 合併後原封不動。
    func testSquashMergeKeepsUnrelatedUnstagedChanges() async throws {
        let worktree = try await makeTaskInProgress()
        try write("z.txt", "z\nmain\nmine\n")

        let committed = try await git.commitAll(worktree: worktree.path, message: "收齊")
        XCTAssertTrue(committed)
        try await git.squashMerge(branch: "task/a", repository: repository.path)
        try await git.commit(repository: repository.path, message: "任務\n\n說明")

        XCTAssertEqual(try output("log", "-1", "--format=%B").trimmingCharacters(in: .whitespacesAndNewlines), "任務\n\n說明")
        XCTAssertEqual(try output("show", "--name-only", "--format=", "HEAD").split(separator: "\n"),
                       ["a.txt", "b.txt", "c.txt"])
        XCTAssertEqual(try output("status", "--porcelain"), " M z.txt\n", "使用者的修改還在、仍未暫存")
        XCTAssertEqual(try String(contentsOf: repository.appendingPathComponent("z.txt"), encoding: .utf8),
                       "z\nmain\nmine\n")
    }

    func testConflictingSquashRestoresMainWorkingTree() async throws {
        let worktree = try await makeTaskInProgress()
        try write("a.txt", "a\nconflict\n")
        try run("commit", "-qam", "main edits a")
        try write("z.txt", "z\nmain\nmine\n")
        _ = try await git.commitAll(worktree: worktree.path, message: "收齊")

        do {
            try await git.squashMerge(branch: "task/a", repository: repository.path)
            XCTFail("應該回報衝突")
        } catch let error as TaskGitError {
            XCTAssertEqual(error, .conflicts(["a.txt"]))
        }
        XCTAssertEqual(try output("status", "--porcelain"), " M z.txt\n", "還原到合併前，使用者的修改仍在")
    }

    func testResetMergeUndoesStagedSquash() async throws {
        let worktree = try await makeTaskInProgress()
        _ = try await git.commitAll(worktree: worktree.path, message: "收齊")
        try await git.squashMerge(branch: "task/a", repository: repository.path)

        try await git.resetMerge(repository: repository.path)

        XCTAssertEqual(try output("status", "--porcelain"), "")
    }

    func testCommitAllReturnsFalseWhenClean() async throws {
        let base = try await git.commit(of: "main", repository: repository.path)
        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: base)

        let committed = try await git.commitAll(worktree: worktreePath, message: "收齊")

        XCTAssertFalse(committed)
    }

    func testCommitCountAndUncommittedCount() async throws {
        _ = try await makeTaskInProgress()
        let base = try await git.commit(of: "main~1", repository: repository.path)

        let commits = try await git.commitCount(from: base, to: "task/a", repository: repository.path)
        let uncommitted = try await git.uncommittedCount(worktree: worktreePath)

        XCTAssertEqual(commits, 1)
        XCTAssertEqual(uncommitted, 2, "未 commit 的 b 與未追蹤的 c")
    }

    // MARK: - worktree 指紋

    /// 從 main 開出任務 worktree（git 會替它建立自己的 index）。
    private func makeCleanWorktree() async throws -> URL {
        let base = try await git.commit(of: "main", repository: repository.path)
        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: base)
        return URL(fileURLWithPath: worktreePath)
    }

    func testFingerprintChangesWithTrackedAndUntrackedFiles() async throws {
        let worktree = try await makeCleanWorktree()
        let clean = try await git.worktreeFingerprint(worktree: worktree.path)

        try write("a.txt", "a\nchanged\n", in: worktree)
        let afterTrackedEdit = try await git.worktreeFingerprint(worktree: worktree.path)
        try write("new.txt", "new\n", in: worktree)
        let afterUntrackedAdd = try await git.worktreeFingerprint(worktree: worktree.path)

        XCTAssertNotEqual(clean, afterTrackedEdit)
        XCTAssertNotEqual(afterTrackedEdit, afterUntrackedAdd)
        let unchanged = try await git.worktreeFingerprint(worktree: worktree.path)
        XCTAssertEqual(unchanged, afterUntrackedAdd, "內容不變指紋就不變")
    }

    func testFingerprintEqualsHeadTreeAfterCommitAll() async throws {
        let worktree = try await makeCleanWorktree()
        try write("a.txt", "a\nchanged\n", in: worktree)
        try write("new.txt", "new\n", in: worktree)
        let fingerprint = try await git.worktreeFingerprint(worktree: worktree.path)
        _ = try await git.commitAll(worktree: worktree.path, message: "收齊")
        let headTree = try await git.headTree(worktree: worktree.path)
        XCTAssertEqual(fingerprint, headTree)
        let cleanFingerprint = try await git.worktreeFingerprint(worktree: worktree.path)
        XCTAssertEqual(cleanFingerprint, headTree, "沒有變更時 commitAll 不產生 commit，指紋仍等於 HEAD tree")
    }

    func testFingerprintIgnoresGitignoredFiles() async throws {
        try write(".gitignore", "ignored.log\n")
        try run("add", "-A")
        try run("commit", "-qm", "ignore")
        let worktree = try await makeCleanWorktree()
        let before = try await git.worktreeFingerprint(worktree: worktree.path)

        try write("ignored.log", "noise\n", in: worktree)

        let after = try await git.worktreeFingerprint(worktree: worktree.path)
        XCTAssertEqual(after, before)
    }

    func testFingerprintSeesSameSecondSameSizeEdit() async throws {
        let worktree = try await makeCleanWorktree()
        try write("a.txt", "aaaa", in: worktree)
        let first = try await git.worktreeFingerprint(worktree: worktree.path)

        try write("a.txt", "bbbb", in: worktree)
        let second = try await git.worktreeFingerprint(worktree: worktree.path)

        XCTAssertNotEqual(first, second)
    }

    func testFingerprintLeavesTaskIndexUntouched() async throws {
        let worktree = try await makeCleanWorktree()
        try write("a.txt", "a\nstaged\n", in: worktree)
        try run("add", "a.txt", in: worktree)
        try write("untracked.txt", "u\n", in: worktree)
        let indexPath = try output("rev-parse", "--path-format=absolute", "--git-path", "index", in: worktree)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stagedBefore = try output("diff", "--cached", "--name-only", in: worktree)
        let statusBefore = try output("status", "--porcelain", in: worktree)
        // git status 會順手更新 index，所以先跑完再記錄快照。
        let indexBefore = try Data(contentsOf: URL(fileURLWithPath: indexPath))
        let modifiedBefore = try FileManager.default.attributesOfItem(atPath: indexPath)[.modificationDate] as? Date

        _ = try await git.worktreeFingerprint(worktree: worktree.path)

        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: indexPath)), indexBefore)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: indexPath)[.modificationDate] as? Date, modifiedBefore)
        XCTAssertEqual(try output("diff", "--cached", "--name-only", in: worktree), stagedBefore)
        XCTAssertEqual(try output("status", "--porcelain", in: worktree), statusBefore, "worktree 內不會多出檔案")
    }

    func testChangedPathsBetweenTrees() async throws {
        let worktree = try await makeCleanWorktree()
        let before = try await git.worktreeFingerprint(worktree: worktree.path)

        try write("b.txt", "b\nchanged\n", in: worktree)
        try write("new/c.txt", "x\n", in: worktree)
        let after = try await git.worktreeFingerprint(worktree: worktree.path)

        let paths = try await git.changedPaths(from: before, to: after, worktree: worktree.path)

        XCTAssertEqual(paths, ["b.txt", "new/c.txt"])
    }

    func testPushSetsUpstreamToTaskBranch() async throws {
        // 只推到測試自己建的本機 bare repo，不碰任何真的遠端。
        let bare = parent.appendingPathComponent("origin.git", isDirectory: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        try run("init", "-q", "--bare", in: bare)
        try run("remote", "add", "origin", bare.path)
        let base = try await git.commit(of: "main", repository: repository.path)
        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/x", baseCommit: base)
        let worktree = URL(fileURLWithPath: worktreePath)
        try write("c.txt", "c\n", in: worktree)
        try run("add", "-A", in: worktree)
        try run("commit", "-qm", "task work", in: worktree)

        try await git.push(branch: "task/x", worktree: worktreePath)

        let pushed = try output("rev-parse", "refs/heads/task/x", in: bare).trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try await git.commit(of: "HEAD", repository: worktreePath)
        XCTAssertEqual(pushed, head)
        let upstream = try output("rev-parse", "--abbrev-ref", "@{u}", in: worktree)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(upstream, "origin/task/x")
    }

    /// pre-push hook 或網路卡住時 push 不能一直等：超過上限就結束 git、丟 GitError（submit 才回 git_failed、釋放 busy）。
    func testPushTimesOutWhenGitHangs() async throws {
        let script = parent.appendingPathComponent("hanging-git")
        try "#!/bin/sh\nexec sleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        var runner = GitCommandRunner()
        runner.executable = script
        let hanging = TaskGitCLI(runner: runner, pushTimeout: 0.3)
        XCTAssertEqual(TaskGitCLI().pushTimeout, 120, "正式上限 120 秒")

        let started = Date()
        do {
            try await hanging.push(branch: "task/x", worktree: repository.path)
            XCTFail("應該逾時")
        } catch GitError.commandFailed(let message) {
            XCTAssertTrue(message.contains("git push 超過"), message)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "逾時後立刻返回，不等卡住的 git")
    }

    // MARK: - 輔助

    /// 假的 git：把 `stderr` 印到標準錯誤並以 128 結束。
    private func fakeGitRunner(stderr: String) throws -> GitCommandRunner {
        let script = parent.appendingPathComponent("fake-git-\(UUID().uuidString)")
        try "#!/bin/sh\necho \"\(stderr)\" >&2\nexit 128\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        var runner = GitCommandRunner()
        runner.executable = script
        return runner
    }

    private func write(_ path: String, _ content: String, in directory: URL? = nil) throws {
        let url = (directory ?? repository).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private func run(_ arguments: String..., in directory: URL? = nil) throws {
        _ = try execute(arguments, in: directory ?? repository)
    }

    private func output(_ arguments: String..., in directory: URL? = nil) throws -> String {
        try execute(arguments, in: directory ?? repository)
    }

    @discardableResult
    private func execute(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path, "-c", "user.name=Test", "-c", "user.email=test@example.com",
                             "-c", "commit.gpgsign=false"] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " ")) 失敗")
        return String(decoding: data, as: UTF8.self)
    }
}

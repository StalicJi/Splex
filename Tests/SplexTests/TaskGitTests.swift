import Darwin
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

    func testBranchExistsDistinguishesMissingRefFromBrokenRef() async throws {
        let missing = try await git.branchExists("absent", repository: repository.path)
        XCTAssertFalse(missing)

        let brokenRef = repository.appendingPathComponent(".git/refs/heads/broken")
        try Data((String(repeating: "f", count: 40) + "\n").utf8).write(to: brokenRef)
        do {
            _ = try await git.branchExists("broken", repository: repository.path)
            XCTFail("指到不存在物件的 ref 應回報 Git 查詢失敗")
        } catch GitError.commandFailed(let stderr) {
            XCTAssertTrue(stderr.contains("refs/heads/broken"))
        }
    }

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

    /// `splex task discard` 靠 `unsettledCommitCount` 判斷任務的 commit 是否收好：
    /// merge、fast-forward 與 push（遠端追蹤分支有它）之後是 0；squash 合併產生新的 commit，任務的 commit 仍算沒收好。
    func testUnsettledCommitCountCountsCommitsNeitherMergedNorPushed() async throws {
        let base = try await git.commit(of: "main", repository: repository.path)
        try await git.addWorktree(repository: repository.path, path: worktreePath, branch: "task/a", baseCommit: base)
        let worktree = URL(fileURLWithPath: worktreePath)
        let repo = repository.path
        func unsettled(_ tip: String = "refs/heads/task/a") async throws -> Int {
            try await git.unsettledCommitCount(from: "refs/heads/main", to: tip, repository: repo)
        }

        try run("commit", "-q", "--allow-empty", "-m", "task work", in: worktree)
        let before = try await unsettled()
        XCTAssertEqual(before, 1)

        try run("merge", "-q", "--ff-only", "task/a")
        let afterFastForward = try await unsettled()
        XCTAssertEqual(afterFastForward, 0)

        try run("commit", "-q", "--allow-empty", "-m", "more work", in: worktree)
        try run("merge", "-q", "--squash", "task/a")
        try run("commit", "-q", "--allow-empty", "-m", "squash")
        let afterSquash = try await unsettled()
        XCTAssertEqual(afterSquash, 1, "squash 合併看不出已合併")

        try run("merge", "-q", "--no-ff", "-m", "Merge branch 'task/a'", "task/a")
        let head = try await git.commit(of: "HEAD", repository: worktreePath)
        let afterMerge = try await unsettled(head)
        XCTAssertEqual(afterMerge, 0)

        // l1-ems 的做法：任務分支只 push、不合併。
        let remote = parent.appendingPathComponent("remote.git")
        try run("init", "-q", "--bare", remote.path)
        try run("remote", "add", "origin", remote.path)
        try run("commit", "-q", "--allow-empty", "-m", "pushed work", in: worktree)
        let beforePush = try await unsettled()
        XCTAssertEqual(beforePush, 1)
        try run("push", "-q", "origin", "task/a:Feat/a")
        let afterPush = try await unsettled()
        XCTAssertEqual(afterPush, 0, "已在遠端追蹤分支 origin/Feat/a")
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
        _ = try await git.squashMerge(branch: "task/a", repository: repository.path)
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
            _ = try await git.squashMerge(branch: "task/a", repository: repository.path)
            XCTFail("應該回報衝突")
        } catch let error as TaskGitError {
            XCTAssertEqual(error, .conflicts(["a.txt"]))
        }
        XCTAssertEqual(try output("status", "--porcelain"), " M z.txt\n", "還原到合併前，使用者的修改仍在")
    }

    func testResetMergeUndoesStagedSquash() async throws {
        let worktree = try await makeTaskInProgress()
        _ = try await git.commitAll(worktree: worktree.path, message: "收齊")
        let squash = try await git.squashMerge(branch: "task/a", repository: repository.path)

        try await git.resetMerge(squash, repository: repository.path)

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

    func testHiddenWorktreeChangesCompareAgainstIndex() async throws {
        let edits = ["-開頭", "含\n換行", "字面*星號", "staged", "mode", "ordinary"]
        for name in edits { try write(name, "old\n") }
        try FileManager.default.createSymbolicLink(atPath: repository.appendingPathComponent("link").path,
                                                   withDestinationPath: "a.txt")
        try run("add", "-A")
        try run("commit", "-qm", "tracked cases")
        let worktree = try await makeCleanWorktree()
        try run("update-index", "--assume-unchanged", "--", "-開頭", "字面*星號", "a.txt", in: worktree)
        try run("update-index", "--skip-worktree", "--", "含\n換行", "字面*星號", "link", "mode", in: worktree)
        try write("staged", "staged version\n", in: worktree)
        try run("add", "staged", in: worktree)
        try write("intent", "new\n", in: worktree)
        try run("add", "-N", "intent", in: worktree)
        try run("update-index", "--assume-unchanged", "--", "staged", "intent", in: worktree)
        for name in edits where name != "mode" {
            try write(name, "new\n", in: worktree)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: worktree.appendingPathComponent("mode").path)
        try FileManager.default.removeItem(at: worktree.appendingPathComponent("a.txt"))
        let link = worktree.appendingPathComponent("link")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "b.txt")

        let actual = try await git.hiddenWorktreeChanges(worktree: worktree.path)
        XCTAssertEqual(Set(actual), Set(["-開頭", "含\n換行", "字面*星號", "staged", "mode", "a.txt", "link", "intent"]))
    }

    func testHiddenWorktreeChangesFindsInPlaceSameSecondSameSizeEdit() async throws {
        let worktree = try await makeCleanWorktree()
        let file = worktree.appendingPathComponent("racy")
        let indexPath = try output("rev-parse", "--path-format=absolute", "--git-path", "index", in: worktree)
            .trimmingCharacters(in: .newlines)

        func fileInfo(_ path: String) throws -> stat {
            var info = stat()
            guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return info
        }

        for attempt in 0..<20 {
            // 從整秒開始，在同一秒內記錄 index stat 並就地改寫。機器忙碌時重新取樣。
            let now = Date().timeIntervalSince1970
            try await Task.sleep(for: .seconds(now.rounded(.up) - now + 0.01))
            try "old\(attempt)\n".write(to: file, atomically: false, encoding: .utf8)
            try run("add", "--", "racy", in: worktree)
            try run("update-index", "--assume-unchanged", "--", "racy", in: worktree)
            let before = try fileInfo(file.path)
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data("new\(attempt)\n".utf8))
            try handle.close()
            let after = try fileInfo(file.path)
            let index = try fileInfo(indexPath)
            guard before.st_ino == after.st_ino, before.st_size == after.st_size,
                  before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                  index.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec else {
                try run("update-index", "--no-assume-unchanged", "--", "racy", in: worktree)
                continue
            }

            // 查詢時已跨秒，暫存 index 要沿用 mtime 才會觸發 Git 的內容比對。
            try await Task.sleep(for: .milliseconds(1500))
            let changes = try await git.hiddenWorktreeChanges(worktree: worktree.path)
            XCTAssertEqual(changes, ["racy"])
            return
        }
        XCTFail("無法讓 index 和就地改寫後的檔案落在同一秒")
    }

    func testHiddenWorktreeChangesIgnoresIdenticalAndMissingSkipEntries() async throws {
        try write(".gitattributes", "b.txt text eol=crlf\n")
        try run("add", ".gitattributes")
        try run("commit", "-qm", "attributes")
        let worktree = try await makeCleanWorktree()
        try run("update-index", "--assume-unchanged", "--", "a.txt", "b.txt", in: worktree)
        try run("update-index", "--skip-worktree", "--", "a.txt", in: worktree)
        XCTAssertEqual(try output("show", ":b.txt", in: worktree), "b\n")
        XCTAssertEqual(try Data(contentsOf: worktree.appendingPathComponent("b.txt")), Data("b\r\n".utf8))
        try write("b.txt", "b\r\n", in: worktree)
        try FileManager.default.removeItem(at: worktree.appendingPathComponent("a.txt"))
        let actual = try await git.hiddenWorktreeChanges(worktree: worktree.path)
        XCTAssertEqual(actual, [])
    }

    func testHiddenWorktreeChangesSeesAllThreeKindsOfSubmoduleDirt() async throws {
        let source = parent.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try run("init", "-q", "-b", "main", in: source)
        try write("content", "initial\n", in: source)
        try run("add", "content", in: source)
        try run("-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
                "commit", "-qm", "base", in: source)
        let names = ["new-commit", "tracked-dirty", "untracked-dirty"]
        for name in names {
            try run("-c", "protocol.file.allow=always", "submodule", "add", "-q", source.path, name)
        }
        try run("commit", "-qm", "submodules")
        let worktree = try await makeCleanWorktree()
        try run("-c", "protocol.file.allow=always", "submodule", "update", "--init", in: worktree)
        try run("update-index", "--assume-unchanged", "--", "new-commit", "tracked-dirty", "untracked-dirty", in: worktree)
        let first = worktree.appendingPathComponent("new-commit")
        try write("content", "edit\n", in: first)
        try run("-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
                "commit", "-qam", "change", in: first)
        try write("content", "edit\n", in: worktree.appendingPathComponent("tracked-dirty"))
        try write("new", "edit\n", in: worktree.appendingPathComponent("untracked-dirty"))

        let actual = try await git.hiddenWorktreeChanges(worktree: worktree.path)
        XCTAssertEqual(Set(actual), Set(names))
    }

    func testHiddenWorktreeChangesLeavesSparsePathsOutsideCheckout() async throws {
        try write("included/a", "inside\n")
        try write("excluded/b", "outside\n")
        try run("add", "-A")
        try run("commit", "-qm", "sparse directories")
        let worktree = try await makeCleanWorktree()
        try run("sparse-checkout", "set", "--cone", "included", in: worktree)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.appendingPathComponent("excluded/b").path))
        XCTAssertEqual(try output("ls-files", "-v", "excluded/b", in: worktree), "S excluded/b\n")
        let actual = try await git.hiddenWorktreeChanges(worktree: worktree.path)
        XCTAssertEqual(actual, [])
    }

    func testHiddenWorktreeChangesReportsEditWhileAnotherPathIsUnmerged() async throws {
        let worktree = try await makeCleanWorktree()
        try write("a.txt", "main edit\n")
        try run("commit", "-qam", "main edit")
        try write("a.txt", "task edit\n", in: worktree)
        try run("commit", "-qam", "task edit", in: worktree)
        _ = try await GitCommandRunner().run(
            ["merge", "--no-edit", "main"], in: worktree.path, isReadOnly: false, acceptedExitCodes: [1])
        XCTAssertFalse(try output("ls-files", "-u", in: worktree).isEmpty)
        try run("update-index", "--assume-unchanged", "--", "b.txt", in: worktree)
        try write("b.txt", "hidden\n", in: worktree)
        let actual = try await git.hiddenWorktreeChanges(worktree: worktree.path)
        XCTAssertEqual(actual, ["b.txt"])
    }

    func testHiddenWorktreeChangesPropagatesRequiredCleanFilterFailure() async throws {
        try write(".gitattributes", "a.txt filter=splex-test\n")
        try run("add", ".gitattributes")
        try run("commit", "-qm", "required filter setup")
        let worktree = try await makeCleanWorktree()
        try run("update-index", "--assume-unchanged", "--", "a.txt", in: worktree)
        try run("config", "filter.splex-test.clean", "/usr/bin/false")
        try run("config", "filter.splex-test.required", "true")
        try write("a.txt", "z\n", in: worktree)
        // 維持檔案大小並改 mtime，讓 Git 進一步讀取內容、執行 clean filter。
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: worktree.appendingPathComponent("a.txt").path)
        do {
            _ = try await git.hiddenWorktreeChanges(worktree: worktree.path)
            XCTFail("clean filter 失敗時應回報 Git 查詢錯誤")
        } catch GitError.commandFailed(let stderr) {
            XCTAssertTrue(stderr.contains("a.txt") && stderr.contains("filter"), stderr)
        }
    }

    func testHiddenWorktreeChangesLeavesLockedSplitIndexIntact() async throws {
        let worktree = try await makeCleanWorktree()
        try run("config", "core.splitIndex", "true", in: worktree)
        try run("update-index", "--split-index", in: worktree)
        try write("b.txt", "staged\n", in: worktree)
        try run("add", "b.txt", in: worktree)
        try write("untracked", "untracked\n", in: worktree)
        try run("update-index", "--assume-unchanged", "--", "a.txt", in: worktree)
        try write("a.txt", "hidden\n", in: worktree)
        let indexPath = try output("rev-parse", "--path-format=absolute", "--git-path", "index", in: worktree)
            .trimmingCharacters(in: .newlines)
        let index = URL(fileURLWithPath: indexPath)
        let sharedIndexPath = try output("rev-parse", "--path-format=absolute", "--shared-index-path", in: worktree)
            .trimmingCharacters(in: .newlines)
        let sharedIndex = URL(fileURLWithPath: sharedIndexPath, relativeTo: worktree)
        let bytes = try Data(contentsOf: index)
        let sharedBytes = try Data(contentsOf: sharedIndex)
        let date = try FileManager.default.attributesOfItem(atPath: indexPath)[.modificationDate] as? Date
        let flags = try output("ls-files", "-v", "-z", in: worktree)
        let lock = index.appendingPathExtension("lock")
        try Data().write(to: lock)
        defer { try? FileManager.default.removeItem(at: lock) }

        let temporaryRoot = FileManager.default.temporaryDirectory
        func temporaryIndexes() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: temporaryRoot.path)
                .filter { $0.hasPrefix("splex-hidden-index-") })
        }
        let before = try temporaryIndexes()
        let actual = try await git.hiddenWorktreeChanges(worktree: worktree.path)
        XCTAssertEqual(actual, ["a.txt"])
        XCTAssertEqual(try temporaryIndexes(), before)
        XCTAssertEqual(try Data(contentsOf: index), bytes)
        XCTAssertEqual(try Data(contentsOf: sharedIndex), sharedBytes)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: indexPath)[.modificationDate] as? Date, date)
        XCTAssertEqual(try output("ls-files", "-v", "-z", in: worktree), flags)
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

import XCTest
@testable import Splex

/// 在暫存資料夾建立真的 git repo，實際執行任務需要的 git 操作。
final class TaskGitTests: XCTestCase {
    /// 放 repo 與它旁邊 `.worktrees` 資料夾的上層資料夾。
    private var parent: URL!
    private var repository: URL!
    private let git = TaskGitCLI()

    /// `TaskGitCLI` 自己 commit 時用的身分與設定；不依賴這台電腦的 git 全域設定（例如 commit 簽章）。
    private static let gitEnvironment = [
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.com",
        "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "commit.gpgsign", "GIT_CONFIG_VALUE_0": "false",
    ]

    override func setUpWithError() throws {
        Self.gitEnvironment.forEach { setenv($0.key, $0.value, 1) }
        parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexTaskGitTests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        repository = parent.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try run("init", "-q", "-b", "main")
        try write("a.txt", "a\n")
        try write("b.txt", "b\n")
        try run("add", "-A")
        try run("commit", "-qm", "first")
    }

    override func tearDownWithError() throws {
        Self.gitEnvironment.keys.forEach { unsetenv($0) }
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

    // MARK: - 輔助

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

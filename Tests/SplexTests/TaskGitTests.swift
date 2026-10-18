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

import Foundation

/// 任務流程需要的 git 查詢與寫入。所有方法都會執行子程序，請在背景呼叫。
protocol TaskGit: Sendable {
    /// detached HEAD 時回傳 nil。
    func currentBranch(repository: String) async throws -> String?
    func localBranches(repository: String) async throws -> [String]
    func commit(of ref: String, repository: String) async throws -> String
    func branchExists(_ branch: String, repository: String) async throws -> Bool
    func addWorktree(repository: String, path: String, branch: String, baseCommit: String) async throws
    func headBranch(worktree: String) async throws -> String?
    /// 目錄已不存在時改做 `git worktree prune`。
    func removeWorktree(repository: String, path: String) async throws
    /// branch 不存在時不報錯。
    func deleteBranch(_ branch: String, repository: String) async throws
}

/// 以 `git` 指令實作的 `TaskGit`。
struct TaskGitCLI: TaskGit {
    var runner = GitCommandRunner()

    func currentBranch(repository: String) async throws -> String? {
        // detached HEAD 時 symbolic-ref 回傳 1 且沒有輸出。
        let name = try await text(["symbolic-ref", "--quiet", "--short", "HEAD"], in: repository, acceptedExitCodes: [0, 1])
        return name.isEmpty ? nil : name
    }

    func localBranches(repository: String) async throws -> [String] {
        try await text(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: repository)
            .split(separator: "\n").map(String.init).sorted()
    }

    func commit(of ref: String, repository: String) async throws -> String {
        try await text(["rev-parse", "--verify", "\(ref)^{commit}"], in: repository)
    }

    func branchExists(_ branch: String, repository: String) async throws -> Bool {
        do {
            _ = try await runner.run(["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"], in: repository)
            return true
        } catch GitError.commandFailed {
            return false
        }
    }

    func addWorktree(repository: String, path: String, branch: String, baseCommit: String) async throws {
        _ = try await runner.run(["worktree", "add", "-b", branch, path, baseCommit], in: repository, isReadOnly: false)
    }

    func headBranch(worktree: String) async throws -> String? {
        try await currentBranch(repository: worktree)
    }

    func removeWorktree(repository: String, path: String) async throws {
        guard FileManager.default.fileExists(atPath: path) else {
            _ = try await runner.run(["worktree", "prune"], in: repository, isReadOnly: false)
            return
        }
        _ = try await runner.run(["worktree", "remove", "--force", path], in: repository, isReadOnly: false)
    }

    func deleteBranch(_ branch: String, repository: String) async throws {
        guard try await branchExists(branch, repository: repository) else { return }
        _ = try await runner.run(["branch", "-D", branch], in: repository, isReadOnly: false)
    }

    private func text(
        _ arguments: [String], in directory: String, acceptedExitCodes: Set<Int32> = [0]
    ) async throws -> String {
        try await runner.run(arguments, in: directory, acceptedExitCodes: acceptedExitCodes).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

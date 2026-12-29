import Foundation
@testable import Splex

/// 不執行 git 的 `TaskGit`：回傳預先設定的結果，記錄呼叫順序，可以指定某個方法拋錯。
///
/// `TaskManager` 從 MainActor 呼叫非隔離的 async 方法，狀態以鎖保護。
final class FakeTaskGit: TaskGit, @unchecked Sendable {
    struct Failure: Error, Equatable { let message: String }

    private let lock = NSLock()
    private var _calls: [String] = []
    private var _failures: [String: [Error]] = [:]
    private var _worktrees: Set<String> = []
    private var _existingBranches: Set<String> = ["main"]
    private var _heldAddWorktree: Gate?
    private var _heldBranchExists: Gate?
    private var _heldWorktreeFingerprint: Gate?
    private var _heldHiddenChanges: Gate?
    private var _fingerprints: [String] = ["fingerprint-0"]
    private var _fingerprintCallCount = 0
    private var _completedFingerprintCount = 0
    private var _changedPathsValue: [String] = []
    private var _hiddenChangesValue: [String] = []
    private var _hiddenChangesCallCount = 0

    var currentBranch: String? = "main"
    var branches = ["main"]
    /// `branchExists` 視為存在的 branch；`addWorktree` 成功時會加入新的任務 branch。
    var existingBranches: Set<String> {
        get { lock.withLock { _existingBranches } }
        set { lock.withLock { _existingBranches = newValue } }
    }
    var commits: [String: String] = ["main": String(repeating: "a", count: 40)]
    var headBranches: [String: String] = [:]
    var review = TaskReview(mergeBase: String(repeating: "a", count: 40), changes: [], insertions: 0, deletions: 0,
                            baseAheadCount: 0)
    var mainStatus = MainTreeStatus(branch: "main", stagedPaths: [], unstagedOrUntrackedPaths: [])
    var commitCountValue = 0
    var unsettledCommitCountValue = 0
    var uncommittedCountValue = 0
    var hasLeftovers = true
    var diff = GitDiff(lines: [], isBinary: false, isTruncated: false)
    /// 目錄 → 主工作目錄；沒列出的目錄視為不在 repo 裡。
    var mainWorktreeRoots: [String: String] = [:]

    /// `worktreeFingerprint` 依序回傳的值，用完後一直回傳最後一個。
    var fingerprints: [String] {
        get { lock.withLock { _fingerprints } }
        set { lock.withLock { _fingerprints = newValue; _fingerprintCallCount = 0 } }
    }
    /// 已回傳（含停在閘門後放行）的 `worktreeFingerprint` 次數。
    var completedFingerprintCount: Int { lock.withLock { _completedFingerprintCount } }
    var changedPathsValue: [String] {
        get { lock.withLock { _changedPathsValue } }
        set { lock.withLock { _changedPathsValue = newValue } }
    }

    var hiddenChangesValue: [String] {
        get { lock.withLock { _hiddenChangesValue } }
        set { lock.withLock { _hiddenChangesValue = newValue } }
    }

    var hiddenChangesCallCount: Int { lock.withLock { _hiddenChangesCallCount } }

    /// 依序記錄的呼叫，格式為「方法名稱 參數」。
    var calls: [String] { lock.withLock { _calls } }
    /// `addWorktree` 建立、尚未被 `removeWorktree` 移除的資料夾；測試的假檔案系統把它們當成存在。
    var worktrees: Set<String> { lock.withLock { _worktrees } }
    /// 設為 false 時 `addWorktree` 不產生資料夾（模擬 worktree 建了但資料夾不見）。
    var addWorktreeCreatesFolder = true

    /// 讓 `method` 下一次被呼叫時拋出 `error`；可以排好幾次。
    func fail(_ method: String, with error: Error = Failure(message: "fatal: 測試指定的錯誤")) {
        lock.withLock { _failures[method, default: []].append(error) }
    }

    /// 讓下一次 `addWorktree` 停在 git 執行途中，直到 `Gate.release()`（模擬建立途中另一個建立請求進來）。
    func holdAddWorktree() -> Gate {
        let gate = Gate()
        lock.withLock { _heldAddWorktree = gate }
        return gate
    }

    func holdBranchExists() -> Gate {
        let gate = Gate()
        lock.withLock { _heldBranchExists = gate }
        return gate
    }

    /// 讓下一次 `worktreeFingerprint` 停在 git 執行途中，直到 `Gate.release()`（測試算指紋期間發生的事）。
    func holdWorktreeFingerprint() -> Gate {
        let gate = Gate()
        lock.withLock { _heldWorktreeFingerprint = gate }
        return gate
    }

    func holdHiddenWorktreeChanges() -> Gate {
        let gate = Gate()
        lock.withLock { _heldHiddenChanges = gate }
        return gate
    }

    /// 先 release 再被等待時直接通過。
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isReleased = false
        private var waiter: CheckedContinuation<Void, Never>?

        /// 已有呼叫停在閘門前。
        var isWaiting: Bool { lock.withLock { waiter != nil } }

        func release() {
            let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
                isReleased = true
                defer { waiter = nil }
                return waiter
            }
            waiting?.resume()
        }

        fileprivate func wait() async {
            await withCheckedContinuation { continuation in
                let passes: Bool = lock.withLock {
                    if isReleased { return true }
                    waiter = continuation
                    return false
                }
                if passes { continuation.resume() }
            }
        }
    }

    func callNames() -> [String] {
        calls.map { String($0.split(separator: " ").first ?? "") }
    }

    private func record(_ method: String, _ detail: String = "") throws {
        try lock.withLock {
            _calls.append(detail.isEmpty ? method : "\(method) \(detail)")
            if var queued = _failures[method], !queued.isEmpty {
                let error = queued.removeFirst()
                _failures[method] = queued
                throw error
            }
        }
    }

    func currentBranch(repository: String) async throws -> String? {
        try record("currentBranch")
        return currentBranch
    }

    func localBranches(repository: String) async throws -> [String] {
        try record("localBranches")
        return branches
    }

    func commit(of ref: String, repository: String) async throws -> String {
        try record("commitOf", ref)
        return commits[ref] ?? String(repeating: "f", count: 40)
    }

    func branchExists(_ branch: String, repository: String) async throws -> Bool {
        try record("branchExists", branch)
        let held: Gate? = lock.withLock {
            defer { _heldBranchExists = nil }
            return _heldBranchExists
        }
        await held?.wait()
        return existingBranches.contains(branch)
    }

    /// 設為 true 時 `addWorktree` 建了一半後一直等到被取消（模擬卡住的 git）。
    var addWorktreeHangs = false
    /// 設為 true 時 `removeWorktree`／`deleteBranch` 在已取消的 Task 裡拋出取消（模擬 `GitCommandRunner` 不啟動子程序）。
    var cleanupHonorsCancellation = false

    func addWorktree(repository: String, path: String, branch: String, baseCommit: String) async throws {
        try record("addWorktree", "\(branch) \(baseCommit) \(path)")
        let held: Gate? = lock.withLock {
            defer { _heldAddWorktree = nil }
            return _heldAddWorktree
        }
        await held?.wait()
        lock.withLock {
            _ = _existingBranches.insert(branch)
            if addWorktreeCreatesFolder { _ = _worktrees.insert(path) }
        }
        if addWorktreeHangs {
            try await Task.sleep(for: .seconds(60))
        }
    }

    func mainWorktreeRoot(containing directory: String) async throws -> String {
        try record("mainWorktreeRoot", directory)
        guard let root = mainWorktreeRoots[directory] else { throw GitError.notARepository }
        return root
    }

    func headBranch(worktree: String) async throws -> String? {
        try record("headBranch")
        return headBranches[worktree]
    }

    func removeWorktree(repository: String, path: String) async throws {
        try record("removeWorktree", path)
        try checkCleanupCancellation()
        lock.withLock { _ = _worktrees.remove(path) }
    }

    func deleteBranch(_ branch: String, repository: String) async throws {
        try record("deleteBranch", branch)
        try checkCleanupCancellation()
        lock.withLock { _ = _existingBranches.remove(branch) }
    }

    private func checkCleanupCancellation() throws {
        if cleanupHonorsCancellation, Task.isCancelled { throw CancellationError() }
    }

    func review(worktree: String, baseBranch: String) async throws -> TaskReview {
        try record("review", baseBranch)
        return review
    }

    func reviewDiff(of change: GitFileChange, worktree: String, mergeBase: String) async throws -> GitDiff {
        try record("reviewDiff", change.path)
        return diff
    }

    func mainTreeStatus(repository: String) async throws -> MainTreeStatus {
        try record("mainTreeStatus")
        return mainStatus
    }

    func commitCount(from base: String, to branch: String, repository: String) async throws -> Int {
        try record("commitCount", "\(base) \(branch)")
        return commitCountValue
    }

    func unsettledCommitCount(from base: String, to tip: String, repository: String) async throws -> Int {
        try record("unsettledCommitCount", "\(base) \(tip)")
        return unsettledCommitCountValue
    }

    func uncommittedCount(worktree: String) async throws -> Int {
        try record("uncommittedCount")
        return uncommittedCountValue
    }

    func hiddenWorktreeChanges(worktree: String) async throws -> [String] {
        let gate = lock.withLock {
            defer { _heldHiddenChanges = nil }
            return _heldHiddenChanges
        }
        await gate?.wait()
        return try lock.withLock {
            _hiddenChangesCallCount += 1
            let method = "hiddenWorktreeChanges"
            if let error = _failures[method]?.first {
                _failures[method]?.removeFirst()
                throw error
            }
            return _hiddenChangesValue
        }
    }

    /// 跟真的 git 一樣：commit 之後就沒有殘留，下一次回傳 false，直到測試再設 `hasLeftovers = true`。
    func commitAll(worktree: String, message: String) async throws -> Bool {
        try record("commitAll", message)
        defer { hasLeftovers = false }
        return hasLeftovers
    }

    func squashMerge(branch: String, repository: String) async throws -> StagedSquash {
        try record("squashMerge", branch)
        return StagedSquash(
            commit: commits["refs/heads/\(branch)"] ?? String(repeating: "f", count: 40),
            tree: String(repeating: "e", count: 40), paths: ["a.txt"])
    }

    func resetMerge(_ squash: StagedSquash, repository: String) async throws {
        try record("resetMerge")
    }

    func commit(repository: String, message: String) async throws {
        try record("commit", message)
    }

    func worktreeFingerprint(worktree: String) async throws -> String {
        try record("worktreeFingerprint", worktree)
        let held: Gate? = lock.withLock {
            defer { _heldWorktreeFingerprint = nil }
            return _heldWorktreeFingerprint
        }
        await held?.wait()
        return lock.withLock {
            let index = min(_fingerprintCallCount, _fingerprints.count - 1)
            _fingerprintCallCount += 1
            _completedFingerprintCount += 1
            return _fingerprints[index]
        }
    }

    func changedPaths(from: String, to: String, worktree: String) async throws -> [String] {
        try record("changedPaths", "\(from) \(to)")
        return changedPathsValue
    }
}

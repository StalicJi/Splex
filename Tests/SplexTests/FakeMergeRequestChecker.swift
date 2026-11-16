import Foundation
@testable import Splex

/// 測試用：回傳設定好的結果或錯誤，並記下查詢。
final class FakeMergeRequestChecker: MergeRequestChecking, @unchecked Sendable {
    struct Request: Equatable { let branch: String; let commit: String }
    private let lock = NSLock()
    private var _outcome: MergeRequestOutcome = .merged
    private var _error: Error?
    private var _requests: [Request] = []
    private var _gate: FakeTaskGit.Gate?

    /// 讓下一次 `check` 停住，直到 `Gate.release()`。
    func holdCheck() -> FakeTaskGit.Gate {
        let gate = FakeTaskGit.Gate()
        lock.withLock { _gate = gate }
        return gate
    }

    var outcome: MergeRequestOutcome {
        get { lock.withLock { _outcome } }
        set { lock.withLock { _outcome = newValue; _error = nil } }
    }
    var error: Error? {
        get { lock.withLock { _error } }
        set { lock.withLock { _error = newValue } }
    }
    var requests: [Request] { lock.withLock { _requests } }

    func check(branch: String, commit: String, repositoryRoot: String) async throws -> MergeRequestOutcome {
        let gate: FakeTaskGit.Gate? = lock.withLock {
            defer { _gate = nil }
            return _gate
        }
        await gate?.wait()
        return try lock.withLock {
            _requests.append(Request(branch: branch, commit: commit))
            if let _error { throw _error }
            return _outcome
        }
    }
}

import Foundation
@testable import Splex

/// 假的初始化執行器：記錄每次呼叫、回傳可設定的結果，並可在呼叫當下執行掛鉤檢查狀態。
final class FakeWorktreeSetupRunner: WorktreeSetupRunning, @unchecked Sendable {
    struct Call: Equatable {
        let setup: WorktreeSetup
        let worktree: String
        let environment: [String: String]
    }

    private let lock = NSLock()
    private var recordedCalls: [Call] = []
    private var storedOutcome: WorktreeSetupOutcome = .succeeded
    private var storedOnRun: (@Sendable () async -> Void)?

    var calls: [Call] { lock.withLock { recordedCalls } }
    var outcome: WorktreeSetupOutcome {
        get { lock.withLock { storedOutcome } }
        set { lock.withLock { storedOutcome = newValue } }
    }
    /// 每次 `run` 被呼叫時（回傳結果前）執行。
    var onRun: (@Sendable () async -> Void)? {
        get { lock.withLock { storedOnRun } }
        set { lock.withLock { storedOnRun = newValue } }
    }

    func run(_ setup: WorktreeSetup, worktree: String, environment: [String: String]) async -> WorktreeSetupOutcome {
        lock.withLock { recordedCalls.append(Call(setup: setup, worktree: worktree, environment: environment)) }
        await onRun?()
        return outcome
    }
}

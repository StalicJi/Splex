import Foundation

enum TaskDiscardError: Error, Equatable {
    /// 不是發出請求的終端機用 `task.new` 開的（含使用者手動建立的任務）。
    case notOpener
    /// 狀態不是進行中或審閱中（清理失敗、遺失），或正在合併、清理。
    case notActive(state: String)
    case agentNotStopped(agent: String, reason: String?)
    /// worktree 裡還有 Tab agent；刪掉 worktree 會讓它們失去工作目錄。
    case tabAgentsInWorktree([TabAgentModel])
    case uncommittedChanges(count: Int)
    case hiddenChanges(HiddenWorktreeChanges)
    /// 有 commit 既沒合併進基底 branch、也還沒 push。
    case unsettledCommits(count: Int)
    /// Workspace 已刪，但後面的清理失敗；任務停在 `cleanupFailed`。
    case cleanupFailed(step: CleanupStep, message: String)
}

/// `task.discard` 的商業規則：只能丟自己用 `task.new` 開的、agent 已停下來、而且已經收好（沒有未 commit 的檔案、
/// commit 都已進基底 branch 或已 push、worktree 裡沒有 Tab agent 或被 Git 標記隱藏的修改）的任務；通過後走和畫面上丟棄相同的清理。
///
/// 給「在 Splex 外用 git 合併或 push 後收尾」用，所以比畫面上的丟棄嚴格：畫面會先列出會丟掉什麼讓使用者確認，CLI 沒有這一步，
/// 也沒有強制選項（允許清單的規則只看前綴，`--force` 會一起被放行）。
@MainActor
final class TaskDiscarder {
    private let tasks: TaskManager
    private let workspaces: WorkspaceManager
    private let agentState: AgentStopState

    init(tasks: TaskManager, workspaces: WorkspaceManager, agentState: AgentStopState) {
        self.tasks = tasks
        self.workspaces = workspaces
        self.agentState = agentState
    }

    /// 先查不用 git 的規則，再查 git；git 的錯誤原樣拋出。git 查完後重新取任務，期間被使用者處理掉就是 `notFound`。
    func discard(_ task: TaskModel, by requesterPane: PaneID) async throws {
        try checkWithoutGit(task, by: requesterPane)
        let work = try await tasks.unsettledWork(task.id)
        if work.uncommittedCount > 0 { throw TaskDiscardError.uncommittedChanges(count: work.uncommittedCount) }
        if work.unsettledCommitCount > 0 { throw TaskDiscardError.unsettledCommits(count: work.unsettledCommitCount) }

        // 前置查詢與清理內的隱藏修改查詢都會暫停，兩次都要重新核對條件。
        guard let current = tasks.task(task.id) else { throw TaskManagerError.notFound }
        try checkWithoutGit(current, by: requesterPane)
        let blocked = try await tasks.discard(current.id) { latest in
            try checkWithoutGit(latest, by: requesterPane, ownsCleanup: true)
        }
        if case .cleanupFailed(let step, let message) = tasks.task(current.id)?.state {
            throw TaskDiscardError.cleanupFailed(step: step, message: message)
        }
        if let blocked { throw TaskDiscardError.hiddenChanges(blocked) }
    }

    private func checkWithoutGit(
        _ task: TaskModel, by requesterPane: PaneID, ownsCleanup: Bool = false
    ) throws(TaskDiscardError) {
        guard task.origin?.paneID == requesterPane else { throw .notOpener }
        switch task.state {
        case .working, .reviewing:
            guard ownsCleanup || !tasks.isBusy(task.id) else { throw .notActive(state: "合併或清理中") }
        case .missing, .cleanupFailed:
            throw .notActive(state: AgentSummaries.stateName(task.state))
        }
        let evaluation = agentState.evaluate(task)
        switch evaluation.agent {
        case "idle":
            // 和 `tab close` 相同：剛啟動就寫出的 idle 可能還沒開始工作。
            guard evaluation.hasStopped else {
                throw .agentNotStopped(agent: "idle", reason: "剛啟動，可能還沒開始工作")
            }
        case "exited":
            break
        default:
            throw .agentNotStopped(agent: evaluation.agent ?? "unknown", reason: evaluation.reason)
        }
        let tabs = workspaces.tabAgents(under: task.worktreePath)
        guard tabs.isEmpty else { throw .tabAgentsInWorktree(tabs.sorted { $0.createdAt < $1.createdAt }) }
    }
}

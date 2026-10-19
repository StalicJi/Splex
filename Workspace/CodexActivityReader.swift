import Foundation

/// 用 Codex 程序的啟動時間與目錄找出它的對話，讀 Codex 自己寫的檔案組成 `AgentActivity`。
///
/// Codex 沒有像 Claude Code 那樣以 pid 命名的狀態檔，只能從 `~/.codex/state_N.sqlite`（`CodexStateDatabase`）
/// 找同目錄、程序啟動後有更新的對話；剛好一筆才算對上，好幾筆時分不出來就不回傳，避免顯示別人的狀態。
/// Codex 的紀錄沒有「等授權」事件，所以 `AgentActivity.status` 只會是 busy、idle 或 nil。
actor CodexActivityReader {
    private let database: CodexStateDatabase
    /// 對話紀錄路徑 → 累積下來的內容。這一輪沒用到的會被移除。
    private var rollouts: [String: CodexRollout] = [:]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        database = CodexStateDatabase(home: home)
    }

    /// 只回傳對得上唯一一段對話的程序。
    func activities(for processes: [AgentProcess]) -> [Int32: AgentActivity] {
        var activities: [Int32: AgentActivity] = [:]
        var usedPaths: Set<String> = []
        for process in processes {
            let candidates = database.candidateThreads(for: process)
            guard candidates.count == 1, let thread = candidates.first else { continue }
            let main = updatedRollout(at: thread.rolloutPath)
            usedPaths.insert(thread.rolloutPath)
            let subagents = database.childThreads(of: thread.id).map { child in
                usedPaths.insert(child.rolloutPath)
                return subagent(child, rollout: updatedRollout(at: child.rolloutPath))
            }
            activities[process.pid] = AgentActivity(
                sessionId: thread.id, status: main.status, statusChangedAt: main.statusChangedAt,
                lastAnswer: main.lastAnswer, subagents: subagents)
        }
        rollouts = rollouts.filter { usedPaths.contains($0.key) }
        return activities
    }

    // MARK: - 私有輔助

    private func updatedRollout(at path: String) -> CodexRollout {
        var rollout = rollouts[path] ?? CodexRollout(url: URL(fileURLWithPath: path))
        rollout.readNewLines()
        rollouts[path] = rollout
        return rollout
    }

    /// Codex 子代理關係表的 status 一律是 open，不可靠；完成與否看子代理自己的紀錄有沒有做完一輪。
    /// 紀錄裡沒有失敗訊號，所以只有執行中與完成。
    private func subagent(_ thread: CodexThread, rollout: CodexRollout) -> Subagent {
        Subagent(
            id: thread.id, name: thread.displayName, state: rollout.isFinished ? .completed : .running,
            activity: rollout.activity ?? "思考中", startedAt: rollout.startedAt, lastActivityAt: rollout.lastActivityAt)
    }
}

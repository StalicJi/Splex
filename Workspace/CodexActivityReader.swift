import Foundation

/// 用 Codex 程序的啟動時間與目錄找出它的對話，讀 Codex 自己寫的檔案組成 `AgentActivity`。
///
/// Codex 沒有像 Claude Code 那樣以 pid 命名的狀態檔，只能從 `~/.codex/state_N.sqlite`（`CodexStateDatabase`）
/// 找同目錄、程序啟動後有更新的主對話，採用最近更新的那一筆；同目錄有好幾個 Codex 程序時不回傳。
/// Codex 的紀錄沒有「等授權」事件，所以 `AgentActivity.status` 只會是 busy、idle 或 nil。
actor CodexActivityReader {
    struct Reading: Sendable {
        var activities: [Int32: AgentActivity] = [:]
        var failures: [Int32: CodexStateDatabase.ReadFailure] = [:]
    }

    private struct ProcessIdentity: Hashable {
        let pid: Int32
        let startedAt: Date

        init(_ process: AgentProcess) {
            pid = process.pid
            startedAt = process.startedAt
        }
    }

    private struct Conversation {
        let thread: CodexThread
        let children: [CodexThread]
    }

    private let database: CodexStateDatabase
    private var conversations: [ProcessIdentity: Conversation] = [:]
    /// 對話紀錄路徑 → 累積下來的內容。這一輪沒用到的會被移除。
    private var rollouts: [String: CodexRollout] = [:]

    private let now: @Sendable () -> Date

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, now: @escaping @Sendable () -> Date = { Date() }) {
        database = CodexStateDatabase(home: home)
        self.now = now
    }

    /// 回傳同目錄唯一 Codex 程序最近更新的主對話。同一個目錄有好幾個 Codex 程序時全部不回傳：
    /// 後開的那個還沒寫出自己的對話前，候選只剩先開的那個的，會顯示別人的狀態。
    func activities(for processes: [AgentProcess]) -> Reading {
        let identities = Set(processes.map(ProcessIdentity.init))
        conversations = conversations.filter { identities.contains($0.key) }
        var reading = Reading()
        var usedPaths: Set<String> = []
        let processesPerDirectory = Dictionary(grouping: processes, by: \.workingDirectory)
        for process in processes where processesPerDirectory[process.workingDirectory]?.count == 1 {
            let identity = ProcessIdentity(process)
            let previous = conversations[identity]
            // 同一個程序裡 /new、/resume 會留下好幾段對話，最近更新的是正在用的；
            // Claude 外掛、旁聊、子代理與 exec 已在查詢時排除。
            // Splex 以外的終端機若在同目錄另開 Codex TUI，仍可能顯示到那邊的狀態。
            let thread: CodexThread
            switch database.candidateThreads(for: process) {
            case .success(let candidates):
                guard let candidate = candidates.first else {
                    conversations[identity] = nil
                    continue
                }
                thread = candidate
            case .failure(let failure):
                guard let previous else {
                    reading.failures[process.pid] = failure
                    continue
                }
                thread = previous.thread
            }
            let previousChildren = previous?.thread.id == thread.id ? previous?.children : nil
            let children = (try? database.childThreads(of: thread.id).get()) ?? previousChildren ?? []
            conversations[identity] = Conversation(thread: thread, children: children)
            let main = updatedRollout(at: thread.rolloutPath)
            usedPaths.insert(thread.rolloutPath)
            let subagents = children.map { child in
                usedPaths.insert(child.rolloutPath)
                return subagent(child, rollout: updatedRollout(at: child.rolloutPath), processStartedAt: process.startedAt)
            }
            reading.activities[process.pid] = AgentActivity(
                sessionId: thread.id, status: status(of: main, processStartedAt: process.startedAt),
                statusChangedAt: main.statusChangedAt, lastAnswer: main.lastAnswer, subagents: subagents,
                lastReply: main.lastReply)
        }
        rollouts = rollouts.filter { usedPaths.contains($0.key) }
        return reading
    }

    // MARK: - 私有輔助

    private func updatedRollout(at path: String) -> CodexRollout {
        var rollout = rollouts[path] ?? CodexRollout(url: URL(fileURLWithPath: path))
        rollout.readNewLines()
        rollouts[path] = rollout
        return rollout
    }

    /// Codex 子代理關係表的 status 一律是 open，不可靠；狀態看子代理自己的紀錄。紀錄裡沒有失敗訊號。
    private func subagent(_ thread: CodexThread, rollout: CodexRollout, processStartedAt: Date) -> Subagent {
        Subagent(
            id: thread.id, name: thread.displayName, state: state(of: rollout, processStartedAt: processStartedAt),
            activity: rollout.activity ?? "思考中", startedAt: rollout.startedAt, lastActivityAt: rollout.lastActivityAt)
    }

    /// 被中斷的算停止；做完一輪算完成；`codex resume` 前留下、沒做完、已經中斷的，也算停止；其餘在執行。
    private func state(of rollout: CodexRollout, processStartedAt: Date) -> Subagent.State {
        if rollout.wasAborted { return .stopped }
        if rollout.isFinished { return .completed }
        return wasInterruptedBeforeResume(rollout, processStartedAt: processStartedAt) ? .stopped : .running
    }

    /// codex 的對話跑在 app-server daemon 裡，結束 app 後那一輪會繼續，`codex resume` 接回時可能仍在進行，
    /// 但下一筆進度要等工具呼叫回來（最多將近一分鐘）才寫。超過這段時間都沒有進度，才當成那一輪已經中斷。
    static let resumedTurnGrace: TimeInterval = 90

    /// 最後的狀態事件早於這次程序啟動、仍是忙碌的，是 `codex resume` 前留下的；那一輪已經中斷才算閒置。
    private func status(of rollout: CodexRollout, processStartedAt: Date) -> AgentActivity.Status? {
        guard rollout.status == .busy, let changedAt = rollout.statusChangedAt, changedAt < processStartedAt else {
            return rollout.status
        }
        return wasInterruptedBeforeResume(rollout, processStartedAt: processStartedAt) ? .idle : .busy
    }

    /// 最後的進度早於這次程序啟動，而且啟動後超過寬限期都沒有新進度：那一輪沒有在 daemon 裡繼續（例如 daemon 也結束了）。
    /// 啟動後有進度，或還在寬限期內，都可能仍在跑。
    private func wasInterruptedBeforeResume(_ rollout: CodexRollout, processStartedAt: Date) -> Bool {
        guard let progress = rollout.lastProgressAt, progress < processStartedAt else { return false }
        return now().timeIntervalSince(processStartedAt) >= Self.resumedTurnGrace
    }
}

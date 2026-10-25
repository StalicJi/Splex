import Foundation

/// 算出任務的 claude 現在在做什麼，以及 `splex task wait` 要不要把它當成「停下來」（spec 4.3）。
///
/// 只看 `AgentPaneStatus`，不用 `WorkspaceManager.status(of:)`，所以響鈴、終端機通知與子代理失敗不影響結果。
/// `workspaceStatus` 只用來分辨 `.none` 是「啟動指令還在跑」還是「claude 已結束」。
@MainActor
final class TaskAgentState {
    struct Evaluation: Equatable {
        let agent: String?
        let reason: String?
        let hasStopped: Bool
    }

    private static let unknownGracePeriod: TimeInterval = 30
    private static let startingGracePeriod: TimeInterval = 60
    private static let earlyIdleGracePeriod: TimeInterval = 15

    private let agentPaneStatus: (TaskModel) -> AgentPaneStatus
    private let workspaceStatus: (WorkspaceID) -> SessionStatus?
    private let now: () -> Date

    /// 這次 App 執行期間看過 running 或 waiting 的任務；只在記憶體裡。
    private var tasksSeenActive: Set<TaskID> = []
    /// 每個任務第一次連續看到 `.unknown` 的時間；看到別的狀態就清掉。
    private var unknownSince: [TaskID: Date] = [:]
    /// 每個任務第一次連續看到 `starting` 的時間；看到別的狀態就清掉。
    /// 不用 `createdAt`：App 重啟後還原的舊任務若立刻算停下來，`wait` 會馬上誤回。
    private var startingSince: [TaskID: Date] = [:]

    init(
        agentPaneStatus: @escaping (TaskModel) -> AgentPaneStatus,
        workspaceStatus: @escaping (WorkspaceID) -> SessionStatus?,
        now: @escaping () -> Date = Date.init
    ) {
        self.agentPaneStatus = agentPaneStatus
        self.workspaceStatus = workspaceStatus
        self.now = now
    }

    func evaluate(_ task: TaskModel) -> Evaluation {
        let current = now()
        let claude = agentPaneStatus(task)
        if claude != .unknown { unknownSince[task.id] = nil }
        if claude != .none { startingSince[task.id] = nil }

        let agent: String
        var reason: String?
        let claudeHasStopped: Bool
        switch claude {
        case .busy:
            tasksSeenActive.insert(task.id)
            agent = "running"
            claudeHasStopped = false
        case .waiting(let text):
            tasksSeenActive.insert(task.id)
            agent = "waiting"
            reason = text
            claudeHasStopped = true
        case .idle:
            agent = "idle"
            // claude 剛啟動時可能短暫寫出 idle，沒看過它忙過就再等一下。
            claudeHasStopped = tasksSeenActive.contains(task.id)
                || current.timeIntervalSince(task.createdAt) >= Self.earlyIdleGracePeriod
        case .unknown:
            agent = "unknown"
            reason = "讀不到 claude 的狀態，可能在等你確認（例如信任資料夾），請到 Splex 查看"
            let since = unknownSince[task.id] ?? current
            unknownSince[task.id] = since
            claudeHasStopped = current.timeIntervalSince(since) >= Self.unknownGracePeriod
        case .none:
            if workspaceStatus(task.workspaceID) == .running {
                agent = "starting"
                reason = "claude 尚未啟動"
                let since = startingSince[task.id] ?? current
                startingSince[task.id] = since
                claudeHasStopped = current.timeIntervalSince(since) >= Self.startingGracePeriod
            } else {
                startingSince[task.id] = nil
                agent = "exited"
                reason = "claude 已結束，終端機回到 shell"
                claudeHasStopped = true
            }
        }

        return Evaluation(agent: agent, reason: reason, hasStopped: claudeHasStopped || task.state != .working)
    }
}

import Foundation

/// 算出任務的 agent 現在在做什麼，以及 `splex task wait` 要不要把它當成「停下來」（spec 4.3）。
///
/// 只看 `AgentPaneStatus`，不用 `WorkspaceManager.status(of:)`，所以響鈴、終端機通知與子代理失敗不影響結果。
/// `workspaceStatus` 只用來分辨 `.none` 是「啟動指令還在跑」還是「agent 已結束」。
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
        let paneStatus = agentPaneStatus(task)
        if paneStatus != .unknown { unknownSince[task.id] = nil }
        if paneStatus != .none { startingSince[task.id] = nil }

        let stateName: String
        var reason: String?
        let agentHasStopped: Bool
        switch paneStatus {
        case .busy:
            tasksSeenActive.insert(task.id)
            stateName = "running"
            agentHasStopped = false
        case .waiting(let text):
            tasksSeenActive.insert(task.id)
            stateName = "waiting"
            reason = text
            agentHasStopped = true
        case .idle:
            stateName = "idle"
            // agent 剛啟動時可能短暫寫出 idle，沒看過它忙過就再等一下。
            agentHasStopped = tasksSeenActive.contains(task.id)
                || current.timeIntervalSince(task.createdAt) >= Self.earlyIdleGracePeriod
        case .unknown:
            stateName = "unknown"
            reason = Self.unknownReason(for: task.agentType)
            let since = unknownSince[task.id] ?? current
            unknownSince[task.id] = since
            agentHasStopped = current.timeIntervalSince(since) >= Self.unknownGracePeriod
        case .none:
            if workspaceStatus(task.workspaceID) == .running {
                stateName = "starting"
                reason = "\(task.agentType.rawValue) 尚未啟動"
                let since = startingSince[task.id] ?? current
                startingSince[task.id] = since
                agentHasStopped = current.timeIntervalSince(since) >= Self.startingGracePeriod
            } else {
                startingSince[task.id] = nil
                stateName = "exited"
                reason = "沒有執行中的 \(task.agentType.rawValue)，終端機回到 shell（可能沒有安裝、啟動失敗或已結束）"
                agentHasStopped = true
            }
        }

        return Evaluation(agent: stateName, reason: reason, hasStopped: agentHasStopped || task.state != .working)
    }

    /// 讀不到狀態時，能回報「在等授權」的 agent 就提示可能在等確認；否則提示可能是剛啟動或多段對話。
    private static func unknownReason(for agentType: TaskAgent) -> String {
        let name = agentType.rawValue
        if agentType.reportsWaitingForApproval {
            return "讀不到 \(name) 的狀態，可能在等你確認（例如信任資料夾），請到 Splex 查看"
        }
        return "讀不到 \(name) 的狀態（剛啟動、在等你確認，或同一個目錄有多段 \(name) 對話），請到 Splex 查看"
    }
}

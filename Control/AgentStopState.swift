import Foundation

/// 算出任務或 Tab agent 現在在做什麼，以及 `splex task wait`／`tab wait` 要不要把它當成「停下來」（spec 4.3）。
///
/// 只看 `AgentPaneStatus`，不用 `WorkspaceManager.status(of:)`，所以響鈴、終端機通知與子代理失敗不影響結果。
/// `workspaceStatus`（任務）與 `tabSessionStatus`（Tab agent）只用來分辨 `.none` 是「啟動指令還在跑」還是「agent 已結束」。
@MainActor
final class AgentStopState {
    struct Evaluation: Equatable {
        let agent: String?
        let reason: String?
        let hasStopped: Bool
    }

    private static let unknownGracePeriod: TimeInterval = 30
    private static let startingGracePeriod: TimeInterval = 60
    private static let earlyIdleGracePeriod: TimeInterval = 30

    private let agentPaneStatus: (TaskModel) -> AgentPaneStatus
    private let workspaceStatus: (WorkspaceID) -> SessionStatus?
    private let tabPaneStatus: (TabAgentModel) -> AgentPaneStatus
    private let tabSessionStatus: (TabAgentModel) -> SessionStatus?
    private let now: () -> Date

    /// 任務與 Tab agent 各自的記憶；用不同的 case 區分，即使 UUID 相同也不會互相影響。
    private enum Key: Hashable {
        case task(TaskID)
        case tab(TabAgentID)
    }

    /// 這次 App 執行期間看過 running 或 waiting 的 agent；只在記憶體裡。
    private var seenActive: Set<Key> = []
    /// 每個 agent 第一次連續看到 `.unknown` 的時間；看到別的狀態就清掉。
    private var unknownSince: [Key: Date] = [:]
    /// 每個 agent 第一次連續看到 `starting` 的時間；看到別的狀態就清掉。
    /// 不用 `createdAt`：App 重啟後還原的舊 agent 若立刻算停下來，`wait` 會馬上誤回。
    private var startingSince: [Key: Date] = [:]
    /// 每個 agent 最後一次看到 `starting` 的時間（agent 出現後也保留）。剛啟動的 idle 寬限從這時與建立時間較晚者起算：
    /// 登入 shell 初始化可能就超過寬限，claude 出現後、送出描述前寫出的 idle 不能當成做完。
    private var lastSeenStarting: [Key: Date] = [:]

    init(
        agentPaneStatus: @escaping (TaskModel) -> AgentPaneStatus,
        workspaceStatus: @escaping (WorkspaceID) -> SessionStatus?,
        tabPaneStatus: @escaping (TabAgentModel) -> AgentPaneStatus = { _ in .none },
        tabSessionStatus: @escaping (TabAgentModel) -> SessionStatus? = { _ in nil },
        now: @escaping () -> Date = Date.init
    ) {
        self.agentPaneStatus = agentPaneStatus
        self.workspaceStatus = workspaceStatus
        self.tabPaneStatus = tabPaneStatus
        self.tabSessionStatus = tabSessionStatus
        self.now = now
    }

    func evaluate(_ task: TaskModel) -> Evaluation {
        let evaluation = evaluate(
            key: .task(task.id), paneStatus: agentPaneStatus(task), agentType: task.agentType,
            createdAt: task.createdAt, launchCommandStillRunning: workspaceStatus(task.workspaceID) == .running,
            startingReason: "\(task.agentType.rawValue) 尚未啟動")
        return Evaluation(
            agent: evaluation.agent, reason: evaluation.reason,
            hasStopped: evaluation.hasStopped || task.state != .working)
    }

    func evaluate(_ tab: TabAgentModel) -> Evaluation {
        evaluate(
            key: .tab(tab.id), paneStatus: tabPaneStatus(tab), agentType: tab.agentType,
            createdAt: tab.createdAt, launchCommandStillRunning: tabSessionStatus(tab) == .running,
            startingReason: "前景不是 \(tab.agentType.rawValue)（還在啟動，或已改跑別的程式）")
    }

    /// 任務與 Tab agent 共用的時間規則；`hasStopped` 只看 agent 本身。
    private func evaluate(
        key: Key, paneStatus: AgentPaneStatus, agentType: TaskAgent, createdAt: Date,
        launchCommandStillRunning: Bool, startingReason: String
    ) -> Evaluation {
        let current = now()
        if !paneStatus.isUnknown { unknownSince[key] = nil }
        if paneStatus != .none { startingSince[key] = nil }

        let stateName: String
        var reason: String?
        let agentHasStopped: Bool
        switch paneStatus {
        case .busy:
            seenActive.insert(key)
            stateName = "running"
            agentHasStopped = false
        case .waiting(let text):
            seenActive.insert(key)
            stateName = "waiting"
            reason = text
            agentHasStopped = true
        case .idle:
            stateName = "idle"
            // agent 剛啟動時可能短暫寫出 idle，沒看過它忙過就再等一下。
            let graceStart = max(createdAt, lastSeenStarting[key] ?? createdAt)
            agentHasStopped = seenActive.contains(key)
                || current.timeIntervalSince(graceStart) >= Self.earlyIdleGracePeriod
        case .unknown(let detail):
            stateName = "unknown"
            reason = Self.unknownReason(for: agentType, detail: detail)
            let since = unknownSince[key] ?? current
            unknownSince[key] = since
            agentHasStopped = current.timeIntervalSince(since) >= Self.unknownGracePeriod
        case .none:
            if launchCommandStillRunning {
                stateName = "starting"
                reason = startingReason
                let since = startingSince[key] ?? current
                startingSince[key] = since
                lastSeenStarting[key] = current
                agentHasStopped = current.timeIntervalSince(since) >= Self.startingGracePeriod
            } else {
                startingSince[key] = nil
                stateName = "exited"
                reason = "沒有執行中的 \(agentType.rawValue)，終端機回到 shell（可能沒有安裝、啟動失敗或已結束）"
                agentHasStopped = true
            }
        }
        return Evaluation(agent: stateName, reason: reason, hasStopped: agentHasStopped)
    }

    /// Codex 狀態資料庫讀取失敗時回報實際原因。沒有詳細原因時，依 agent 提示可能在等確認、剛啟動或同目錄有好幾個程序。
    private static func unknownReason(for agentType: TaskAgent, detail: CodexStateDatabase.ReadFailure?) -> String {
        let name = agentType.rawValue
        if let detail {
            let explanation = switch detail {
            case .sqlite(let databaseName, let code):
                "Codex 狀態資料庫（~/.codex/\(databaseName)）無法讀取（SQLite 錯誤 \(code)）"
            case .directory(let message):
                "無法列出 Codex 狀態目錄（~/.codex）：\(message)"
            }
            return "讀不到 \(name) 的狀態：\(explanation)，請到 Splex 查看"
        }
        if agentType.reportsWaitingForApproval {
            return "讀不到 \(name) 的狀態，可能在等你確認（例如信任資料夾），請到 Splex 查看"
        }
        return "讀不到 \(name) 的狀態（剛啟動、在等你確認，或同一個目錄有好幾個 \(name) 程序），請到 Splex 查看"
    }
}

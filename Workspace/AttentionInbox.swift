/// 跨 Workspace 整理需要使用者查看的任務與 agent 窗格。呼叫端提供目前的狀態。
struct AttentionInbox {
    struct TaskInput {
        let task: TaskModel
        let check: TaskCheckStatus
        let agentStatus: AgentPaneStatus
        let hasOpenWorktreeTabAgents: Bool
    }

    struct PaneInput {
        let workspaceID: WorkspaceID
        let sessionID: SessionID
        let agent: CodingAgent
        let status: AgentPaneStatus
    }

    struct TaskItem: Equatable {
        enum Reason: Equatable {
            case failedCheck(String)
            case awaitingReview
        }

        let workspaceID: WorkspaceID
        let taskID: TaskID
        let name: String
        let reason: Reason
    }

    struct UnreadablePane: Equatable {
        let workspaceID: WorkspaceID
        let sessionID: SessionID
        let reason: String
    }

    let tasks: [TaskItem]
    let unreadablePanes: [UnreadablePane]

    var isEmpty: Bool { tasks.isEmpty && unreadablePanes.isEmpty }

    init(tasks: [TaskInput] = [], panes: [PaneInput] = []) {
        self.tasks = tasks.compactMap { input in
            guard let reason = Self.taskReason(input) else { return nil }
            return TaskItem(
                workspaceID: input.task.workspaceID, taskID: input.task.id, name: input.task.name, reason: reason)
        }
        unreadablePanes = panes.compactMap { pane in
            guard case .unknown(let detail) = pane.status else { return nil }
            let reason = switch detail {
            case .sqlite(let name, let code): "無法讀取 \(name)（SQLite 錯誤 \(code)）"
            case .directory: "無法讀取 \(pane.agent.displayName) 的狀態目錄"
            case nil: "未取得 \(pane.agent.displayName) 的狀態資料"
            }
            return UnreadablePane(workspaceID: pane.workspaceID, sessionID: pane.sessionID, reason: reason)
        }
    }

    private static func taskReason(_ input: TaskInput) -> TaskItem.Reason? {
        guard input.task.state == .working || input.task.state == .reviewing else { return nil }
        switch input.agentStatus {
        case .busy, .waiting: return nil
        case .none, .idle, .unknown: break
        }
        if !input.check.isStale {
            switch input.check.phase {
            case .failed(let step):
                let steps = input.check.steps
                return .failedCheck(steps.indices.contains(step) ? steps[step].name : "無法取得檢查名稱")
            case .couldNotStart:
                return .failedCheck("無法開始檢查")
            default: break
            }
        }
        // 對應任務列的審閱提示。worktree 裡另有 Tab agent 時，任務列會顯示它的狀態。
        if input.task.state == .working, !input.hasOpenWorktreeTabAgents,
           input.agentStatus == .idle || input.agentStatus == .none {
            return .awaitingReview
        }
        return nil
    }
}

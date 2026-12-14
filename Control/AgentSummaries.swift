import Foundation

/// 回給 CLI 的任務與 Tab agent 摘要（spec 4.3–4.6、6.4、6.7）。
///
/// handler 的 `list`／`status` 與兩個 `AgentWaitCoordinator` 的 `poll` 共用，所以每條路徑看到的 `agent`、`reason` 一致。
@MainActor
final class AgentSummaries {
    private let workspaces: WorkspaceManager
    private let agentState: AgentStopState
    /// 只用來判斷 Tab agent 的前景還是不是 agent（6.7 的提示）；`agent` 欄位由 `agentState` 評估。
    private let tabPaneStatus: (TabAgentModel) -> AgentPaneStatus
    /// 停下來時最後的回覆（`AgentMonitor.lastReply(ofTabAgent:)`／`lastReply(of:)`）。
    private let tabLastReply: (TabAgentModel) -> String?
    private let taskLastReply: (TaskModel) -> String?

    /// 回覆最多附這麼多字，32 個 Tab agent 一起 wait 時輸出也不會太大；更長的結果請 agent 寫進結果檔。
    static let maxReplyLength = 4000
    static let clippedReplyNotice = "\n…（後面已截斷；完整內容在它自己的 Tab，或請它寫進結果檔）"

    init(
        workspaces: WorkspaceManager, agentState: AgentStopState,
        tabPaneStatus: @escaping (TabAgentModel) -> AgentPaneStatus,
        tabLastReply: @escaping (TabAgentModel) -> String? = { _ in nil },
        taskLastReply: @escaping (TaskModel) -> String? = { _ in nil }
    ) {
        self.workspaces = workspaces
        self.agentState = agentState
        self.tabPaneStatus = tabPaneStatus
        self.tabLastReply = tabLastReply
        self.taskLastReply = taskLastReply
    }

    /// `evaluation` 為 nil 時 `agent`、`reason` 留空。
    nonisolated static func taskSummary(of task: TaskModel, evaluation: AgentStopState.Evaluation?) -> ControlTaskSummary {
        ControlTaskSummary(
            id: task.id.description, name: task.name, agentType: task.agentType, branch: task.branch, worktreePath: task.worktreePath,
            state: stateName(task.state), agent: evaluation?.agent, reason: evaluation?.reason,
            openedBy: task.origin.map { OpenedBy(workspaceName: $0.workspaceName) }, createdAt: task.createdAt)
    }

    nonisolated static func stateName(_ state: TaskState) -> String {
        switch state {
        case .working: "working"
        case .reviewing: "reviewing"
        case .missing: "missing"
        case .cleanupFailed: "cleanupFailed"
        }
    }

    /// worktree 裡還有 Tab agent 時只在 `reason` 提醒，`hasStopped` 仍只看任務自己的 agent（Ruling 3）：
    /// 否則 `task status` 顯示 idle 但 `task wait` 不返回。
    func task(_ task: TaskModel) -> (summary: ControlTaskSummary, hasStopped: Bool) {
        let evaluation = agentState.evaluate(task)
        var summary = Self.taskSummary(of: task, evaluation: evaluation)
        summary.lastReply = taskLastReply(task).map(Self.clipped)
        if let notice = worktreeTabAgentsNotice(under: task.worktreePath) {
            summary.reason = [summary.reason, notice].compactMap { $0 }.joined(separator: "；")
        }
        return (summary, evaluation.hasStopped)
    }

    /// 窗格已不在任何 Workspace（對帳之前的瞬間）時為 nil，呼叫端當成已不在。
    func tab(_ tab: TabAgentModel) -> (summary: ControlTabAgentSummary, hasStopped: Bool)? {
        guard let location = workspaces.location(ofTabAgent: tab) else { return nil }
        let evaluation = agentState.evaluate(tab)
        let summary = ControlTabAgentSummary(
            id: tab.id.description, name: tab.name, agentType: tab.agentType, workingDirectory: tab.workingDirectory,
            workspaceName: location.workspaceName, tabNumber: location.tabNumber, agent: evaluation.agent,
            reason: evaluation.reason, openedBy: OpenedBy(workspaceName: tab.origin.workspaceName), createdAt: tab.createdAt,
            lastReply: tabLastReply(tab).map(Self.clipped))
        return (summary, evaluation.hasStopped)
    }

    private static func clipped(_ reply: String) -> String {
        reply.count <= maxReplyLength ? reply : reply.prefix(maxReplyLength) + clippedReplyNotice
    }

    /// `limit_reached` 訊息裡的一行，讓使用者知道該關哪個 Tab。
    func limitLine(_ tab: TabAgentModel) -> String {
        guard let place = place(of: tab) else { return tab.name }
        return "\(tab.name)：\(place)"
    }

    /// 6.7：worktree 裡前景還是 agent 的 Tab agent；沒有時為 nil。
    private func worktreeTabAgentsNotice(under worktreePath: String) -> String? {
        let places = workspaces.tabAgents(under: worktreePath)
            .filter { tabPaneStatus($0) != .none }
            .compactMap(place(of:))
        guard !places.isEmpty else { return nil }
        return "這個 worktree 還有 \(places.count) 個 Tab agent：" + places.joined(separator: "、")
    }

    /// 例如「主控 第 2 個 Tab（running）」；窗格已不在時為 nil。
    private func place(of tab: TabAgentModel) -> String? {
        guard let location = workspaces.location(ofTabAgent: tab) else { return nil }
        let agent = agentState.evaluate(tab).agent ?? ""
        return "\(location.workspaceName) 第 \(location.tabNumber) 個 Tab（\(agent)）"
    }
}

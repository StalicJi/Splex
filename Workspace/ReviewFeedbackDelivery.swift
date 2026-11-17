import Foundation

/// 把審閱意見貼進任務自己的 agent 窗格：找窗格、確認 agent 閒置、貼上（只貼不送 Return）。
@MainActor
struct ReviewFeedbackDelivery {
    enum Outcome: Equatable {
        case pasted
        case noAgent
        case busy
        /// 帶 agent 寫的 waitingFor 原文。
        case waiting(String)
        case statusUnknown
    }

    let workspaces: WorkspaceManager
    /// 貼上前即時讀取窗格狀態（正式環境接 `AgentMonitor.refreshedActivity`）。
    let activity: @MainActor (SessionID) async -> AgentActivity?

    init(workspaces: WorkspaceManager, activity: @escaping @MainActor (SessionID) async -> AgentActivity?) {
        self.workspaces = workspaces
        self.activity = activity
    }

    /// 狀態未知時回 `.statusUnknown`，由呼叫端確認後以 `allowUnknownStatus: true` 再呼叫一次。
    /// 貼上成功後該窗格成為作用中窗格（連同它所在的 Tab）。
    func paste(_ prompt: String, intoTask task: TaskModel, allowUnknownStatus: Bool) async -> Outcome {
        guard let target = workspaces.agentPane(running: task.agentType.codingAgent, in: task.workspaceID) else { return .noAgent }
        switch await activity(target.sessionID)?.status {
        case .idle:
            break
        case .busy:
            return .busy
        case .waiting(let reason):
            return .waiting(reason)
        case nil:
            guard allowUnknownStatus else { return .statusUnknown }
        }
        // 讀狀態期間 session 可能已結束，貼上前再確認一次。
        guard let session = workspaces.liveSession(target.sessionID) else { return .noAgent }
        session.sendText(prompt)
        workspaces.setActivePane(target.pane, in: task.workspaceID)
        return .pasted
    }
}

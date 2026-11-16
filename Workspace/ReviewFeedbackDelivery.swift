import Foundation

/// 把審閱意見貼進任務自己的 agent 窗格：找窗格、確認 agent 閒置、貼上（預設只貼不送 Return）。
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
    func paste(_ prompt: String, intoTask task: TaskModel, allowUnknownStatus: Bool, submit: Bool = false) async -> Outcome {
        await paste(prompt, intoWorkspace: task.workspaceID, agent: task.agentType.codingAgent,
                    allowUnknownStatus: allowUnknownStatus, submit: submit)
    }

    /// 貼進 workspace 裡執行 `agent` 的窗格；`submit` 為 true 時貼完接著送出 Return。
    /// 要送出時，窗格裡有使用者還沒送出的輸入就回 `.busy`、不貼：Return 會把草稿連同訊息一起送出。
    func paste(_ text: String, intoWorkspace workspaceID: WorkspaceID, agent: CodingAgent,
               allowUnknownStatus: Bool, submit: Bool) async -> Outcome {
        guard let target = workspaces.agentPane(running: agent, in: workspaceID) else { return .noAgent }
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
        // 讀狀態期間 session 可能已結束、使用者可能開始打字，貼上前再確認一次。
        guard let session = workspaces.liveSession(target.sessionID) else { return .noAgent }
        if submit, workspaces.hasUnsentInput(target.sessionID) { return .busy }
        session.sendText(text)
        if submit { session.sendReturnKey() }
        workspaces.setActivePane(target.pane, in: workspaceID)
        return .pasted
    }
}

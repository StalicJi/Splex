import Foundation

/// 把審閱意見貼進任務的 claude 窗格：找窗格、確認 claude 閒置、貼上（只貼不送 Return）。
@MainActor
struct ReviewFeedbackDelivery {
    enum Outcome: Equatable {
        case pasted
        case noClaude
        case busy
        /// 帶 Claude Code 寫的 waitingFor 原文。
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
        guard let target = claudePane(in: task.workspaceID) else { return .noClaude }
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
        guard let session = workspaces.liveSession(target.sessionID) else { return .noClaude }
        session.sendText(prompt)
        workspaces.setActivePane(target.pane, in: task.workspaceID)
        return .pasted
    }

    // MARK: - 私有輔助

    private struct Target {
        let pane: PaneID
        let sessionID: SessionID
    }

    /// 搜尋順序：目前 Tab 的作用中窗格、同 Tab 其他窗格、其他 Tab（依 Tab 順序）。
    private func claudePane(in workspaceID: WorkspaceID) -> Target? {
        guard let workspace = workspaces.workspace(workspaceID) else { return nil }
        let currentTab = workspace.selectedTab
        let otherTabs = workspace.tabs.filter { $0.id != currentTab?.id }
        let orderedTabs = (currentTab.map { [$0] } ?? []) + otherTabs
        for tab in orderedTabs {
            let panes = tab.id == currentTab?.id
                ? [tab.activePaneID] + tab.layout.paneIDs.filter { $0 != tab.activePaneID }
                : tab.layout.paneIDs
            for pane in panes {
                guard let sessionID = tab.paneSessions[pane],
                      workspaces.liveSession(sessionID)?.codingAgent == .claude else { continue }
                return Target(pane: pane, sessionID: sessionID)
            }
        }
        return nil
    }
}

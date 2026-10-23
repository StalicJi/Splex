import Foundation

/// Inspector「AI 窗格」裡一張卡片需要的資料：一個執行 Claude Code 或 Codex 的窗格。
struct AgentPaneSummary: Equatable {
    /// 第二行「Tab N」後面的說明，顏色由呼叫端依種類決定。
    enum Detail: Equatable {
        /// 需要使用者注意的事（labelColor）。
        case notice(String)
        /// 多久沒有動作（secondaryLabelColor）。
        case lastAction(String)
    }

    let sessionID: SessionID
    let tabNumber: Int
    /// 已拿掉 AI CLI 加在前面的狀態符號。
    let title: String
    let codingAgent: CodingAgent
    let status: SessionStatus
    /// 提示優先於「仍在等你」；兩者都沒有時為 nil。
    let notice: String?
    let activity: AgentActivity?
    let isActive: Bool

    /// 幾秒內才動過就寫「剛剛有動作」，不顯示跳動的 0～2 秒。
    static let recentActionInterval: TimeInterval = 3

    /// 有提示時寫提示；否則寫多久沒有動作；讀不到狀態時為 nil，第二行只有「Tab N」。
    func detail(now: Date) -> Detail? {
        if let notice { return .notice(notice) }
        guard let activity, let lastAction = activity.lastActionDate else { return nil }
        return .lastAction(Self.lastActionText(since: lastAction, now: now, isIdle: activity.isIdle))
    }

    /// 閒置時寫「閒置 N」；在忙或在等你時不算閒置，寫「N 前有動作」。
    static func lastActionText(since lastAction: Date, now: Date, isIdle: Bool) -> String {
        guard now.timeIntervalSince(lastAction) >= recentActionInterval else { return "剛剛有動作" }
        let elapsed = elapsed(from: lastAction, to: now)
        return isIdle ? "閒置 \(elapsed)" : "\(elapsed)前有動作"
    }

    static func elapsed(from start: Date, to end: Date) -> String {
        let seconds = max(Int(end.timeIntervalSince(start)), 0)
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3_600 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds / 3_600) 小時 \(seconds % 3_600 / 60) 分"
    }
}

extension AgentActivity {
    /// 最後一次有動作的時間：主對話狀態改變與子代理的活動中最新的。
    var lastActionDate: Date? {
        ([statusChangedAt] + subagents.map(\.lastActivityAt)).compactMap { $0 }.max()
    }
}

extension WorkspaceManager {
    /// Workspace 裡執行 AI CLI 的窗格，依 Tab、窗格順序排列；狀態一律取 `status(of:in:)`。
    func agentPaneSummaries(in workspaceID: WorkspaceID,
                            activity: (SessionID) -> AgentActivity?) -> [AgentPaneSummary] {
        guard let workspace = workspace(workspaceID) else { return [] }
        let selectedTabID = workspace.selectedTab?.id
        return workspace.tabs.enumerated().flatMap { index, tab in
            tab.layout.paneIDs.compactMap { pane -> AgentPaneSummary? in
                guard let sessionID = tab.paneSessions[pane], let live = liveSession(sessionID),
                      let agent = live.codingAgent, AgentMonitor.monitoredAgents.contains(agent) else { return nil }
                let title = live.title ?? workspace.sessions[sessionID]?.lastTitle ?? "終端機"
                return AgentPaneSummary(
                    sessionID: sessionID, tabNumber: index + 1,
                    title: agent.headerTitle(from: title), codingAgent: agent,
                    status: status(of: sessionID, in: workspaceID),
                    notice: noticeText(for: sessionID),
                    activity: activity(sessionID),
                    isActive: tab.id == selectedTabID && pane == tab.activePaneID)
            }
        }
    }

    private func noticeText(for sessionID: SessionID) -> String? {
        if let reason = attention(for: sessionID)?.reason {
            if case .agent(.answered) = reason { return "回答完成" }
            return reason.summary
        }
        return agentWaiting(for: sessionID).map { AgentAlert.waiting($0.text).summary }
    }
}

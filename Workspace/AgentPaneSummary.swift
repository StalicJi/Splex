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

    /// 區段標題右側的「某狀態有幾個窗格」。
    struct StatusCount: Equatable {
        let status: SessionStatus
        let count: Int
    }

    /// 標題上數量的顯示順序：先要使用者處理的（WAIT、FAIL），再 RUN、IDLE。
    private static let countedStatuses: [SessionStatus] = [.waiting, .failed, .running, .idle]

    /// 依 `countedStatuses` 的順序數各狀態的窗格數；數量為 0 的狀態不列，已結束（沒有卡片）不算。
    static func statusCounts(of summaries: [AgentPaneSummary]) -> [StatusCount] {
        countedStatuses.compactMap { status in
            let count = summaries.filter { $0.status == status }.count
            return count > 0 ? StatusCount(status: status, count: count) : nil
        }
    }

    /// 標題數量的 tooltip 與語音：「3 個 AI 窗格：1 個在等你、1 個執行中、1 個閒置」。
    static func statusCountsDescription(_ counts: [StatusCount]) -> String {
        let total = counts.reduce(0) { $0 + $1.count }
        let parts = counts.map { "\($0.count) 個\(countWording(for: $0.status))" }
        return "\(total) 個 AI 窗格：" + parts.joined(separator: "、")
    }

    /// 接在「N 個」後面念起來自然的狀態說法；WAIT 的 `spokenName` 是「輪到你」，不適合接在量詞後。
    private static func countWording(for status: SessionStatus) -> String {
        switch status {
        case .waiting: "在等你"
        case .failed: "失敗"
        case .running: "執行中"
        case .idle: "閒置"
        case .exited: "已結束"
        }
    }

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
                let title = Self.cardTitle(live.title, agent: agent)
                    ?? Self.cardTitle(workspace.sessions[sessionID]?.lastTitle, agent: agent) ?? "終端機"
                return AgentPaneSummary(
                    sessionID: sessionID, tabNumber: index + 1,
                    title: title, codingAgent: agent,
                    status: status(of: sessionID, in: workspaceID),
                    notice: noticeText(for: sessionID),
                    activity: activity(sessionID),
                    isActive: tab.id == selectedTabID && pane == tab.activePaneID)
            }
        }
    }

    /// 拿掉狀態符號後的標題；空白或只剩狀態符號時為 nil，讓呼叫端改用下一個來源。
    /// Claude Code 剛啟動時標題可能是空字串或「✳ 」，`headerTitle` 在符號後沒有文字時會原樣保留，這裡也當成沒有標題。
    private static func cardTitle(_ title: String?, agent: CodingAgent) -> String? {
        guard let title else { return nil }
        let cleaned = agent.headerTitle(from: title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !isStatusGlyph(cleaned) else { return nil }
        return cleaned
    }

    /// 和 `CodingAgent.headerTitle` 認定的狀態符號同一個條件：單一個非 ASCII、不是文字也不是數字的字元。
    private static func isStatusGlyph(_ text: String) -> Bool {
        guard text.count == 1, let glyph = text.first else { return false }
        return glyph.unicodeScalars.allSatisfy {
            !$0.isASCII && !$0.properties.isAlphabetic && $0.properties.numericType == nil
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

import Foundation

/// Workspace 裡跑著任務 agent（claude 或 codex）的窗格（貼審閱意見、任務第二行與任務列的下一步都用它）。
struct AgentPane: Equatable {
    let pane: PaneID
    let sessionID: SessionID
}

/// 任務的 agent 窗格現在在做什麼：Sidebar 第二行的「閒置」與任務列的下一步依它判斷。
enum AgentPaneStatus: Equatable {
    /// 任務 Workspace 裡沒有執行中該任務 agent 的窗格。
    case none
    /// 有 agent 窗格，但讀不到它的狀態（登記檔還沒寫出來，或舊版 Claude Code 沒有 status）。
    case unknown
    case idle
    case busy
    /// 在等使用者；是 `AgentActivity.waitingText(_:)` 轉換後的文字（例如「等你授權」）。
    case waiting(String)

    static func resolve(pane: AgentPane?, activity: AgentActivity?) -> AgentPaneStatus {
        guard pane != nil else { return .none }
        switch activity?.status {
        case .idle: return .idle
        case .busy: return .busy
        case .waiting(let waitingFor): return .waiting(AgentActivity.waitingText(waitingFor))
        case nil: return .unknown
        }
    }
}

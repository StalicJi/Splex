import Foundation

/// Workspace 裡跑 claude 的窗格（貼審閱意見、任務第二行與任務列的下一步都用它）。
struct ClaudePane: Equatable {
    let pane: PaneID
    let sessionID: SessionID
}

/// 任務的 claude 現在在做什麼：Sidebar 第二行的「claude 閒置」與任務列的下一步依它判斷。
enum TaskClaudeState: Equatable {
    /// 任務 Workspace 裡沒有執行中的 claude。
    case none
    /// 有 claude，但讀不到它的狀態（登記檔還沒寫出來，或舊版 Claude Code 沒有 status）。
    case unknown
    case idle
    case busy
    /// 在等使用者；是 `AgentActivity.waitingText(_:)` 轉換後的文字（例如「等你授權」）。
    case waiting(String)

    static func resolve(pane: ClaudePane?, activity: AgentActivity?) -> TaskClaudeState {
        guard pane != nil else { return .none }
        switch activity?.status {
        case .idle: return .idle
        case .busy: return .busy
        case .waiting(let waitingFor): return .waiting(AgentActivity.waitingText(waitingFor))
        case nil: return .unknown
        }
    }
}

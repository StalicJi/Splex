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
    /// 有 agent 窗格，但讀不到它的狀態。Codex 狀態資料庫讀取失敗時，`detail` 會帶上原因。
    case unknown(detail: CodexStateDatabase.ReadFailure?)
    case idle
    case busy
    /// 在等使用者；是 `AgentActivity.waitingText(_:)` 轉換後的文字（例如「等你授權」）。
    case waiting(String)

    /// 建立沒有詳細原因的狀態。相等比較也會比對 `detail`，判斷是否為 unknown 請用 `isUnknown`。
    static var unknown: Self { .unknown(detail: nil) }

    var isUnknown: Bool {
        if case .unknown = self { return true }
        return false
    }

    static func resolve(
        pane: AgentPane?, activity: AgentActivity?, unknownDetail: CodexStateDatabase.ReadFailure? = nil
    ) -> AgentPaneStatus {
        guard pane != nil else { return .none }
        switch activity?.status {
        case .idle: return .idle
        case .busy: return .busy
        case .waiting(let waitingFor): return .waiting(AgentActivity.waitingText(waitingFor))
        case nil: return .unknown(detail: unknownDetail)
        }
    }
}

import Foundation

/// 為什麼需要注意：終端機自己發出的（響鈴、桌面通知）、`AgentMonitor` 從 Claude Code 的狀態讀到的，或背景窗格的長指令結束。
enum AttentionReason: Equatable {
    case terminal(TerminalAttention)
    case agent(AgentAlert)
    case command(CommandCompletion)

    /// Sidebar 第二行與 Inspector 卡片第二行的說明文字。
    var summary: String {
        switch self {
        case .terminal(let attention): attention.summary
        case .agent(let alert): alert.summary
        case .command(let completion): completion.summary
        }
    }

    var isAgent: Bool {
        if case .agent = self { return true }
        return false
    }

    /// 使用者看到就清掉（The Answered Rule）。回答完成是「輪到你」，要等使用者在那個窗格輸入、
    /// 或 AI CLI 開始新的一輪才清，所以看到不算。
    var clearsWhenSeen: Bool {
        if case .agent(.answered) = self { return false }
        return true
    }

    /// 子代理失敗、指令失敗顯示 FAIL，其餘顯示 WAIT。
    var status: SessionStatus {
        switch self {
        case .agent(.failed): .failed
        case .command(let completion): completion.status
        default: .waiting
        }
    }
}

/// 一筆「需要注意」紀錄：某個終端機在使用者沒看著它時響鈴、送出通知、長指令結束，或 Claude Code 在等你、子代理失敗、回答完成。
struct AttentionNotice: Equatable {
    let sessionID: SessionID
    let workspaceID: WorkspaceID
    let reason: AttentionReason
    let receivedAt: Date
}

/// 依到達順序保存「需要注意」紀錄，同一個 Session 只保留最新一筆。
///
/// 只存在 App 執行期間，不寫入 `workspaces.json`：重新開啟 App 時終端機都已結束，保存提示沒有意義。
struct AttentionQueue {
    /// 由舊到新排列。
    private(set) var notices: [AttentionNotice] = []

    var count: Int { notices.count }

    var newest: AttentionNotice? { notices.last }

    func newest(in workspaceID: WorkspaceID) -> AttentionNotice? {
        notices.last { $0.workspaceID == workspaceID }
    }

    func contains(_ sessionID: SessionID) -> Bool {
        notices.contains { $0.sessionID == sessionID }
    }

    func notice(for sessionID: SessionID) -> AttentionNotice? {
        notices.last { $0.sessionID == sessionID }
    }

    /// 新增紀錄；同一個 Session 已有紀錄時改為最新的內容，並移到最新的位置。
    mutating func raise(_ notice: AttentionNotice) {
        notices.removeAll { $0.sessionID == notice.sessionID }
        notices.append(notice)
    }

    /// 回傳是否有紀錄被移除。
    @discardableResult
    mutating func removeAll(where shouldRemove: (AttentionNotice) -> Bool) -> Bool {
        let previousCount = notices.count
        notices.removeAll(where: shouldRemove)
        return notices.count != previousCount
    }

    @discardableResult
    mutating func remove(_ sessionID: SessionID) -> Bool {
        removeAll { $0.sessionID == sessionID }
    }

    /// 使用者看到這個終端機：清掉看到就算處理過的提示，回答完成留著。回傳是否有紀錄被移除。
    @discardableResult
    mutating func removeSeen(_ sessionID: SessionID) -> Bool {
        removeAll { $0.sessionID == sessionID && $0.reason.clearsWhenSeen }
    }

    /// 終端機搬到別的 Workspace 時，提示跟著改歸屬；到達順序不變。
    mutating func reassign(_ sessionIDs: Set<SessionID>, to workspaceID: WorkspaceID) {
        notices = notices.map { notice in
            guard sessionIDs.contains(notice.sessionID) else { return notice }
            return AttentionNotice(
                sessionID: notice.sessionID, workspaceID: workspaceID, reason: notice.reason, receivedAt: notice.receivedAt)
        }
    }
}

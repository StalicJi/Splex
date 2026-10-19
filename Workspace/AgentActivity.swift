import Foundation

/// 一個 Claude Code 窗格目前的狀態，全部來自 Claude Code 自己寫的檔案（見 `ClaudeActivityReader`），
/// 不需要 mod、hook 或改使用者的設定。
struct AgentActivity: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case busy
        case idle
        /// 在等使用者；附上 Claude Code 寫的 waitingFor 原文（例如 `permission prompt`）。
        case waiting(String)
    }

    static let answerPreviewLength = 200

    let sessionId: String
    /// 舊版 Claude Code 沒有 status 欄位時為 nil。
    let status: Status?
    let statusChangedAt: Date?
    /// 主對話最後一則有文字的 assistant 訊息，已整理成預覽（`preview(_:)`）。
    let lastAnswer: String?
    let subagents: [Subagent]

    /// 通知用的預覽：連續空白（含換行）合併成一個空格、去掉控制字元，太長時截斷加「…」。空字串回傳 nil。
    static func preview(_ text: String) -> String? {
        let collapsed = text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[\x00-\x1f\x7f]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count <= answerPreviewLength ? collapsed : collapsed.prefix(answerPreviewLength) + "…"
    }
}

/// Claude Code 派出的子代理。
struct Subagent: Equatable, Sendable {}

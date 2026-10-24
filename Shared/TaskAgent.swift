import Foundation

/// 任務由哪個 AI CLI 執行。App 與 `splex` CLI 共用，CLI 才能在本機檢查 `--agent`。
/// UI 與訊息裡的名稱直接用 `rawValue`（`claude`、`codex`），與既有文字的寫法一致。
enum TaskAgent: String, CaseIterable, Sendable {
    case claude, codex

    /// Splex 讀得到這個 agent「在等你授權」的狀態嗎？讀不到時，忙碌可能其實是在等授權，
    /// 任務列、貼上提示與 `task new` 的輸出要換成提醒使用者的說法。
    var reportsWaitingForApproval: Bool {
        switch self {
        case .claude: true
        case .codex: false
        }
    }
}

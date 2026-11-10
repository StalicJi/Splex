import Foundation

/// 畫面上顯示的終端機狀態，依重要程度由高到低排列。
///
/// 只表達確實知道的事：「需要注意」來自響鈴、桌面通知、長指令結束或 Claude Code 自己寫的狀態，其餘來自程序事件。
/// 還沒有 Agent 偵測，所以沒有「完成」這種狀態。
enum SessionStatus: Int, Comparable, CaseIterable, Sendable {
    /// 終端機開著但沒在做事：Shell 停在提示字元，或 AI CLI 的主對話閒置。
    case idle
    /// 前景有指令在跑，或 AI CLI 在忙。
    case running
    /// Shell 已結束，或被 Splex 結束。
    case exited
    /// 啟動失敗、Claude Code 的子代理失敗，或背景長指令失敗。
    case failed
    /// 在使用者沒看著時響鈴、送出通知、長指令完成，或 Claude Code 在等使用者（授權、回覆）、回答完成。
    case waiting

    static func < (lhs: SessionStatus, rhs: SessionStatus) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// 多個終端機合併成一個狀態：WAIT、FAIL 需要使用者處理，優先顯示；
    /// 其次只要有終端機在跑就是 RUN，再來是還開著的 IDLE，全部結束才是 EXIT
    /// （結束一個 Shell 不需要處理，不該蓋過還開著的終端機）。
    static func summary(of statuses: some Sequence<SessionStatus>) -> SessionStatus? {
        let statuses = Set(statuses)
        if let needsUser = statuses.filter({ $0 == .waiting || $0 == .failed }).max() {
            return needsUser
        }
        return [.running, .idle].first(where: statuses.contains) ?? statuses.max()
    }

    /// 終端機開著（RUN 或 IDLE）時是常態，Tab 列與窗格標題列不另外標示。
    var isAlive: Bool { self == .running || self == .idle }
}

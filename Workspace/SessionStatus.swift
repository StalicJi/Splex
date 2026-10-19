import Foundation

/// 畫面上顯示的終端機狀態，依重要程度由高到低排列。
///
/// 只表達確實知道的事：「需要注意」來自響鈴、桌面通知或 Claude Code 自己寫的狀態，其餘來自程序事件。
/// 還沒有 Agent 偵測，所以沒有「完成」這種狀態。
enum SessionStatus: Int, Comparable, CaseIterable, Sendable {
    /// 程序執行中。
    case running
    /// Shell 已結束，或被 Splex 結束。
    case exited
    /// 啟動失敗，或 Claude Code 的子代理失敗。
    case failed
    /// 在使用者沒看著時響鈴、送出通知，或 Claude Code 在等使用者（授權、回覆）、回答完成。
    case waiting

    static func < (lhs: SessionStatus, rhs: SessionStatus) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// 多個終端機合併成一個狀態：WAIT、FAIL 需要使用者處理，優先顯示；
    /// 其次只要還有終端機在跑就是 RUN，全部結束才是 EXIT（結束一個 Shell 不需要處理，不該蓋過執行中）。
    static func summary(of statuses: some Sequence<SessionStatus>) -> SessionStatus? {
        let statuses = Set(statuses)
        if let needsUser = statuses.filter({ $0 == .waiting || $0 == .failed }).max() {
            return needsUser
        }
        return statuses.contains(.running) ? .running : statuses.max()
    }
}

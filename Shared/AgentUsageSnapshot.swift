import Foundation

// App 與 `splex` CLI 共用：CLI 只編譯 `Shared/` 與 `Tools/SplexCLI/`，
// 所以用量區間的合併規則與 Claude 快照格式放在這裡，不能引用 App 端型別。

/// 一個限制區間的用量。
struct AgentUsageWindow: Equatable, Sendable {
    /// 0～100。
    let usedPercent: Double
    let resetsAt: Date?

    /// 過了重設時間、但還沒有新的數字時，實際用量已經歸零。
    func isReset(at now: Date) -> Bool {
        resetsAt.map { $0 <= now } ?? false
    }

    /// 重設時間相差不到這麼久就算同一個區間，容許來源換算重設時間時的誤差。
    static let sameWindowTolerance: TimeInterval = 10 * 60

    /// 新讀到的和手上的比，留下比較新的那份：重設時間較晚的是較新的區間（剛重設時百分比低是正常的）；
    /// 同一個區間裡用量只增不減，取百分比較高的。任一邊沒有重設時間就無從比較，用新讀到的。
    static func fresher(_ incoming: Self?, than kept: Self?) -> Self? {
        guard let incoming else { return kept }
        guard let kept, let incomingReset = incoming.resetsAt, let keptReset = kept.resetsAt else { return incoming }
        if abs(incomingReset.timeIntervalSince(keptReset)) < sameWindowTolerance {
            return incoming.usedPercent >= kept.usedPercent ? incoming : kept
        }
        return incomingReset > keptReset ? incoming : kept
    }
}

/// 5 小時與每週兩個區間，加上數字最後一次更新的時間。
struct AgentUsageWindows: Equatable, Sendable {
    var fiveHour: AgentUsageWindow?
    var weekly: AgentUsageWindow?
    var updatedAt: Date

    /// 跟手上已有的數字合併，避免退回比較舊的數字：5 小時與每週各自用 `AgentUsageWindow.fresher` 比；
    /// 傳入的數字至少有一個區間被採用才算有更新（`updatedAt` 取兩者較晚的），否則沿用 `kept.updatedAt`。
    func keepingFresher(than kept: AgentUsageWindows?) -> AgentUsageWindows {
        guard let kept else { return self }
        let fiveHour = AgentUsageWindow.fresher(self.fiveHour, than: kept.fiveHour)
        let weekly = AgentUsageWindow.fresher(self.weekly, than: kept.weekly)
        let isAccepted = (self.fiveHour != nil && fiveHour == self.fiveHour) || (self.weekly != nil && weekly == self.weekly)
        return AgentUsageWindows(fiveHour: fiveHour, weekly: weekly,
                                 updatedAt: isAccepted ? max(updatedAt, kept.updatedAt) : kept.updatedAt)
    }
}

/// Claude Code 的用量快照格式：statusline 傳入的 `rate_limits` 加上寫入時間。
/// 快照檔與 statusline 的 stdin 都用 `decode` 解析（stdin 沒有 `updated_at`，改用 `fileDate`）。
enum ClaudeUsageSnapshot {
    static func decode(_ data: Data, fileDate: Date) -> AgentUsageWindows? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = object["rate_limits"] as? [String: Any]
        else { return nil }
        let windows = AgentUsageWindows(
            fiveHour: window(limits["five_hour"]),
            weekly: window(limits["seven_day"]),
            updatedAt: (object["updated_at"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? fileDate)
        return windows.fiveHour == nil && windows.weekly == nil ? nil : windows
    }

    static func encode(_ windows: AgentUsageWindows) -> Data {
        var limits: [String: Any] = [:]
        if let fiveHour = windows.fiveHour { limits["five_hour"] = object(fiveHour) }
        if let weekly = windows.weekly { limits["seven_day"] = object(weekly) }
        let root: [String: Any] = ["rate_limits": limits, "updated_at": Int(windows.updatedAt.timeIntervalSince1970)]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])) ?? Data()
    }

    private static func window(_ raw: Any?) -> AgentUsageWindow? {
        guard let raw = raw as? [String: Any], let percent = raw["used_percentage"] as? Double else { return nil }
        let resetsAt = (raw["resets_at"] as? Double).map(Date.init(timeIntervalSince1970:))
        return AgentUsageWindow(usedPercent: percent, resetsAt: resetsAt)
    }

    private static func object(_ window: AgentUsageWindow) -> [String: Any] {
        var result: [String: Any] = ["used_percentage": window.usedPercent]
        if let resetsAt = window.resetsAt { result["resets_at"] = Int(resetsAt.timeIntervalSince1970) }
        return result
    }
}

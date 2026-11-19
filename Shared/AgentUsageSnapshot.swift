import Foundation

// App 與 `splex` CLI 共用：CLI 只編譯 `Shared/` 與 `Tools/SplexCLI/`，
// 所以用量區間的合併規則與 Claude 快照格式放在這裡，不能引用 App 端型別。

/// 一個限制區間的用量。
struct AgentUsageWindow: Equatable, Sendable {
    /// 0～100。
    let usedPercent: Double
    let resetsAt: Date?
    /// 這個數字是什麼時候收到的（Claude Code 是該 session transcript 的修改時間，Codex 是用量事件的時間）；
    /// 舊格式快照沒有時是 nil。合併時靠它分辨新舊，見 `fresher`。
    let observedAt: Date?

    init(usedPercent: Double, resetsAt: Date?, observedAt: Date? = nil) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.observedAt = observedAt
    }

    /// 過了重設時間、但還沒有新的數字時，實際用量已經歸零。
    func isReset(at now: Date) -> Bool {
        resetsAt.map { $0 <= now } ?? false
    }

    /// 重設時間相差不到這麼久就算同一個區間，容許來源換算重設時間時的誤差。
    static let sameWindowTolerance: TimeInterval = 10 * 60

    /// 新讀到的和手上的比，留下比較新的那份：
    /// - 兩邊都知道收到時間（`observedAt`）時，較晚收到的就是現況，不比重設時間也不比百分比。
    ///   用量被手動提前重設時，重設時間可能不變、甚至提早，新的低百分比才不會被舊 session 帶來的高百分比擋住。
    /// - 只有一邊知道時用那一邊：舊格式快照換成新數字；不知道何時收到的數字也蓋不掉已知時間的。
    /// - 都不知道時沿用舊規則：重設時間較晚的是較新的區間（剛重設時百分比低是正常的）；
    ///   同一個區間取百分比較高的；任一邊沒有重設時間就無從比較，用新讀到的。
    static func fresher(_ incoming: Self?, than kept: Self?) -> Self? {
        guard let incoming else { return kept }
        guard let kept else { return incoming }
        switch (incoming.observedAt, kept.observedAt) {
        case let (incomingSeen?, keptSeen?) where incomingSeen != keptSeen:
            return incomingSeen > keptSeen ? incoming : kept
        case (.some, nil):
            return incoming
        case (nil, .some):
            return kept
        default:
            break
        }
        guard let incomingReset = incoming.resetsAt, let keptReset = kept.resetsAt else { return incoming }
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

    /// 每個區間都標上收到時間；`date` 是 nil 時原樣回傳。
    func observed(at date: Date?) -> AgentUsageWindows {
        guard let date else { return self }
        func stamp(_ window: AgentUsageWindow?) -> AgentUsageWindow? {
            window.map { AgentUsageWindow(usedPercent: $0.usedPercent, resetsAt: $0.resetsAt, observedAt: date) }
        }
        return AgentUsageWindows(fiveHour: stamp(fiveHour), weekly: stamp(weekly), updatedAt: updatedAt)
    }
}

/// Claude Code 的用量快照格式：statusline 傳入的 `rate_limits` 加上寫入時間。
/// 快照檔用 `decode` 解析；statusline 的 stdin 用 `decodeStatusLineInput`（沒有 `updated_at`，改用當下時間，並標上收到時間）。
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

    /// statusline 的 stdin：每個 session 都帶著自己最後一次收到回應時的數字，收到時間取該 session transcript 的修改時間，
    /// 很久沒對話的 session 帶來的舊數字才比得出來。取到整秒，和 statusline 腳本寫的一致；找不到 transcript 時不標。
    static func decodeStatusLineInput(_ data: Data, now: Date) -> AgentUsageWindows? {
        decode(data, fileDate: now)?.observed(at: transcriptModificationDate(in: data))
    }

    private static func transcriptModificationDate(in data: Data) -> Date? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = object["transcript_path"] as? String, !path.isEmpty,
              let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        else { return nil }
        return Date(timeIntervalSince1970: modified.timeIntervalSince1970.rounded(.down))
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
        let observedAt = (raw["observed_at"] as? Double).map(Date.init(timeIntervalSince1970:))
        return AgentUsageWindow(usedPercent: percent, resetsAt: resetsAt, observedAt: observedAt)
    }

    private static func object(_ window: AgentUsageWindow) -> [String: Any] {
        var result: [String: Any] = ["used_percentage": window.usedPercent]
        if let resetsAt = window.resetsAt { result["resets_at"] = Int(resetsAt.timeIntervalSince1970) }
        if let observedAt = window.observedAt { result["observed_at"] = Int(observedAt.timeIntervalSince1970) }
        return result
    }
}

import Foundation

/// 長指令提示的使用者設定（設定視窗「長指令」那一組）：開關與門檻秒數。
/// 讀寫 UserDefaults 只在這一層做，Workspace 層透過注入的 `rule` 取用；沒有變更通知，每次判斷時重新讀取。
enum CommandFinishPreferences {
    private static let isEnabledKey = "SplexCommandFinishNotices"
    private static let minimumSecondsKey = "SplexCommandFinishMinimumSeconds"
    private static let defaultSeconds = Int(CommandFinishRule.default.minimumDuration)

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: isEnabledKey) as? Bool ?? CommandFinishRule.default.isEnabled }
        set { UserDefaults.standard.set(newValue, forKey: isEnabledKey) }
    }

    /// 讀到範圍外的值時夾回 `CommandFinishRule.secondsRange`；沒有值或型別不對時用預設的 10 秒。
    static var minimumSeconds: Int {
        get {
            guard let stored = UserDefaults.standard.object(forKey: minimumSecondsKey) as? Int else { return defaultSeconds }
            return min(max(stored, CommandFinishRule.secondsRange.lowerBound), CommandFinishRule.secondsRange.upperBound)
        }
        set { UserDefaults.standard.set(newValue, forKey: minimumSecondsKey) }
    }

    static var rule: CommandFinishRule {
        CommandFinishRule(isEnabled: isEnabled, minimumDuration: TimeInterval(minimumSeconds))
    }
}

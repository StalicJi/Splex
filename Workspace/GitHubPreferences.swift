import Foundation

struct GitHubPreferences {
    static let didChange = Notification.Name("SplexGitHubPreferencesDidChange")
    private static let enabledKey = "SplexGitHubEnabled"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }

    /// 值真的改變才寫入並通知，避免設定視窗重複存檔造成清單重抓。
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        defaults.set(enabled, forKey: Self.enabledKey)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

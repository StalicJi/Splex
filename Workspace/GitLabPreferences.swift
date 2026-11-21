import Foundation

enum GitLabURLError: Error, Equatable {
    case unsupportedScheme
    case missingHost
}

struct GitLabPreferences {
    static let didChange = Notification.Name("SplexGitLabPreferencesDidChange")
    private static let urlKey = "SplexGitLabURL"
    private static let enabledKey = "SplexGitLabEnabled"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 設定裡填的網址；不論有沒有勾選都保留。
    var baseURL: URL? {
        defaults.string(forKey: Self.urlKey).flatMap { URL(string: $0) }
    }

    /// 「使用 GitLab」勾選框。勾選框是後來才加的：沒存過勾選時跟著網址走，
    /// 新使用者沒有網址所以不勾，更新前已經填過網址的人照常啟用。
    var isEnabled: Bool {
        defaults.object(forKey: Self.enabledKey) as? Bool ?? (baseURL != nil)
    }

    /// 有勾選又有網址時才是實際要連的 GitLab。
    var activeBaseURL: URL? {
        isEnabled ? baseURL : nil
    }

    /// 勾選只改開關、不動網址；值真的改變才通知。
    func setEnabled(_ enabled: Bool) {
        let wasEnabled = isEnabled
        defaults.set(enabled, forKey: Self.enabledKey)
        guard enabled != wasEnabled else { return }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// 值真的改變才寫入並通知，避免設定視窗重複存檔造成清單重抓。
    func save(_ url: URL?) {
        guard url?.absoluteString != defaults.string(forKey: Self.urlKey) else { return }
        if let url {
            defaults.set(url.absoluteString, forKey: Self.urlKey)
        } else {
            defaults.removeObject(forKey: Self.urlKey)
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// 空字串代表停用；其餘會 trim、scheme 轉小寫並去掉結尾的 `/`。
    static func validate(_ text: String) -> Result<URL?, GitLabURLError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .success(nil) }

        guard let separator = trimmed.range(of: "://") else { return .failure(.unsupportedScheme) }
        let scheme = trimmed[..<separator.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else { return .failure(.unsupportedScheme) }

        var rest = String(trimmed[separator.upperBound...])
        while rest.hasSuffix("/") { rest.removeLast() }
        guard let components = URLComponents(string: "\(scheme)://\(rest)"),
              let host = components.host, !host.isEmpty,
              let url = components.url
        else { return .failure(.missingHost) }
        return .success(url)
    }

    /// App Transport Security 只放行區域網路（IP 位址、`.local`、不含點的主機名稱）的明文 http，
    /// 其他 http 網址會被系統擋下，設定時要先提醒。
    static func needsATSWarning(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http", let host = url.host else { return false }
        if host.contains(":") { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.count == 4, labels.allSatisfy({ UInt8($0) != nil }) { return false }
        if labels.count == 1 { return false }
        return host.lowercased().hasSuffix(".local") == false
    }
}

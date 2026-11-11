import Foundation

enum GitLabError: Error, Equatable, Sendable {
    case notConfigured
    case cancelled
    case tokenNotFound
    case keychainUnavailable
    case unreachable(host: String)
    case insecureHTTPBlocked
    case unauthorized
    case forbidden
    case redirectedToOtherHost
    case http(status: Int, path: String)
    case network(code: Int)
    case badFormat

    /// 顯示給使用者的說明。刻意不含 token，HTTP 錯誤只帶狀態碼。
    var message: String {
        switch self {
        case .notConfigured: return "尚未設定 GitLab 網址。"
        case .cancelled: return "已取消。"
        case .tokenNotFound: return "Keychain 裡找不到 gitlab-token。"
        case .keychainUnavailable: return "無法讀取 Keychain（鑰匙圈可能已鎖定）。"
        case .unreachable(let host):
            return "連不上 GitLab（\(host)）。可能不在公司網路或 VPN 沒開，或 macOS 沒有允許 Splex 使用區域網路；剛允許的話請再按一次重新整理。"
        case .insecureHTTPBlocked:
            return "App 的設定不允許這個網址的明文 http 連線。請改用 https，或使用區域網路的 IP 位址。"
        case .unauthorized: return "GitLab token 無效或已過期（HTTP 401）。"
        case .forbidden: return "GitLab token 權限不足，需要 read_api（HTTP 403）。"
        case .redirectedToOtherHost: return "GitLab 要求轉址到其他主機，已拒絕（不會把 token 送過去）。"
        case .http(let status, _): return "GitLab 回應 HTTP \(status)。"
        case .network(let code): return "連線 GitLab 時發生錯誤（錯誤碼 \(code)）。"
        case .badFormat: return "GitLab 回應的格式看不懂。"
        }
    }

    var offersPrivacySettings: Bool {
        if case .unreachable = self { return true }
        return false
    }

    var tokenHint: (command: String, note: String)? {
        guard self == .tokenNotFound else { return nil }
        return (
            command: #"security add-generic-password -a "$USER" -s gitlab-token -w"#,
            note: "最後的 -w 不帶值，執行後會提示輸入 token。"
        )
    }
}

extension GitLabError: CustomStringConvertible {
    var description: String { message }
}

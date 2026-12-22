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
    case ghNotFound
    case ghNotLoggedIn
    case rateLimited(resetAt: Date?)
    case ssoRequired
    /// POST 送出後沒收到回應（逾時、斷線）：伺服器可能已經收下，不能當成失敗重試。
    case postOutcomeUnknown
    case replyDraftOutdated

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
        case .ghNotFound, .ghNotLoggedIn, .rateLimited, .ssoRequired:
            return presentation(for: .gitHub).message
        case .postOutcomeUnknown: return "不確定有沒有送出，請先確認上面的留言再決定要不要重試。"
        case .replyDraftOutdated: return "草稿產生後，討論、指派或登入帳號已有變動。請看過單據的最新內容，再將要送出的文字寫成新留言。"
        }
    }

    /// 留言寫入失敗時顯示的文字，依來源說明該補哪個權限。
    func postFailureMessage(for source: IssueSource) -> String {
        switch self {
        case .unauthorized: return "token 無效或已過期，留言沒有送出。"
        case .forbidden:
            switch source {
            case .gitLab: return "這個 token 沒有寫入權限（需要 api scope），或你不能在這張單留言。"
            case .gitHub: return "gh 的登入沒有寫入權限（需要 repo scope），或你不能在這張單留言。"
            }
        case .http(let status, _) where status == 404: return "找不到這張單或這個討論串，可能已被刪除或移動。"
        case .postOutcomeUnknown, .replyDraftOutdated: return message
        default: return "留言沒有送出：" + presentation(for: source).message
        }
    }

    var offersPrivacySettings: Bool { presentation(for: .gitLab).offersPrivacySettings }

    var tokenHint: CommandHint? { presentation(for: .gitLab).hint }

    /// 畫面一律依目前清單的來源取呈現；GitLab 的文字與改版前完全相同。
    func presentation(for source: IssueSource) -> GitLabErrorPresentation {
        switch source {
        case .gitLab: return gitLabPresentation
        case .gitHub: return gitHubPresentation
        }
    }

    private var gitLabPresentation: GitLabErrorPresentation {
        switch self {
        case .unreachable:
            return GitLabErrorPresentation(message: message, hint: nil, offersPrivacySettings: true)
        case .tokenNotFound:
            let hint = CommandHint(
                command: #"security add-generic-password -a "$USER" -s gitlab-token -w"#,
                note: "最後的 -w 不帶值，執行後會提示輸入 token。")
            return GitLabErrorPresentation(message: message, hint: hint, offersPrivacySettings: false)
        default:
            return GitLabErrorPresentation(message: message, hint: nil, offersPrivacySettings: false)
        }
    }

    private var gitHubPresentation: GitLabErrorPresentation {
        func plain(_ text: String) -> GitLabErrorPresentation {
            GitLabErrorPresentation(message: text, hint: nil, offersPrivacySettings: false)
        }
        func withCommand(_ text: String, _ command: String) -> GitLabErrorPresentation {
            GitLabErrorPresentation(message: text, hint: CommandHint(command: command, note: nil), offersPrivacySettings: false)
        }
        switch self {
        case .ghNotFound: return withCommand("找不到 gh。請先安裝 GitHub CLI：", "brew install gh")
        case .ghNotLoggedIn: return withCommand("gh 尚未登入。請在終端機執行：", "gh auth login")
        case .keychainUnavailable: return plain("無法從 gh 取得登入（鑰匙圈鎖定、逾時或無法執行）。")
        case .unauthorized: return withCommand("GitHub token 無效或已過期（HTTP 401）。請在終端機執行：", "gh auth refresh")
        case .rateLimited(let resetAt):
            guard let resetAt else { return plain("GitHub API 次數用完，稍後再試。") }
            return plain("GitHub API 次數用完，\(Self.clockFormatter.string(from: resetAt)) 後再試。")
        case .ssoRequired: return withCommand("這個組織要求 SSO 授權。請在終端機執行：", "gh auth refresh")
        case .forbidden: return plain("GitHub token 權限不足（HTTP 403）。")
        case .unreachable: return plain("連不上 GitHub（api.github.com）。")
        case .redirectedToOtherHost: return plain("GitHub 要求轉址到其他主機，已拒絕（不會把 token 送過去）。")
        case .notConfigured: return plain("GitHub 尚未開啟。")
        case .http, .network, .badFormat, .cancelled, .postOutcomeUnknown, .replyDraftOutdated:
            return plain(message.replacingOccurrences(of: "GitLab", with: "GitHub"))
        case .tokenNotFound, .insecureHTTPBlocked:
            return GitLabErrorPresentation(message: message, hint: nil, offersPrivacySettings: false)
        }
    }

    private static var clockFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "HH:mm"
        return formatter
    }
}

struct CommandHint: Equatable {
    let command: String
    let note: String?
}

struct GitLabErrorPresentation: Equatable {
    let message: String
    let hint: CommandHint?
    let offersPrivacySettings: Bool
}

extension GitLabError: CustomStringConvertible {
    var description: String { message }
}

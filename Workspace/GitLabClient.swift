import Foundation

struct GitLabResponse: Sendable {
    let status: Int
    /// header 名稱一律小寫。
    let headers: [String: String]
    let body: Data
}

protocol GitLabTransport: Sendable {
    func get(_ url: URL, headers: [String: String]) async throws -> GitLabResponse
}

/// 以 ephemeral session 送出請求。header 由各 client 決定（token 只放在 header），
/// 轉址到不同主機時拒絕跟隨，避免 token 被送到別處。
final class URLSessionGitLabTransport: NSObject, GitLabTransport, URLSessionTaskDelegate {
    // 建構時一次指定（delegate 需要 self），之後不再改動。
    private nonisolated(unsafe) var session: URLSession!

    override init() {
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// URLSession 會強參照 delegate，不呼叫就永遠不會釋放。
    func invalidate() {
        session.invalidateAndCancel()
    }

    func get(_ url: URL, headers: [String: String]) async throws -> GitLabResponse {
        var request = URLRequest(url: url)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        // 轉址被拒絕時，URLSession 會把 3xx 回應原樣交回來。
        if (300..<400).contains(http.statusCode), http.value(forHTTPHeaderField: "Location") != nil {
            throw GitLabError.redirectedToOtherHost
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key).lowercased()] = String(describing: value)
        }
        return GitLabResponse(status: http.statusCode, headers: headers, body: data)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(Self.isSameOrigin(task.originalRequest?.url, request.url) ? request : nil)
    }

    /// token 在標頭裡，所以 scheme、host、port 都要一致；https 不能被導到 http，預設埠視為相同。
    private static func isSameOrigin(_ original: URL?, _ redirected: URL?) -> Bool {
        guard let original, let redirected,
              let originalScheme = original.scheme?.lowercased(), let redirectedScheme = redirected.scheme?.lowercased(),
              originalScheme == redirectedScheme,
              original.host?.lowercased() == redirected.host?.lowercased() else { return false }
        func effectivePort(_ url: URL, _ scheme: String) -> Int? { url.port ?? (scheme == "https" ? 443 : 80) }
        return effectivePort(original, originalScheme) == effectivePort(redirected, redirectedScheme)
    }
}

struct GitLabClient: IssueProvider {
    private static let notesShown = 5

    let baseURL: URL
    let token: String
    let transport: any GitLabTransport
    private let now: @Sendable () -> Date

    init(
        baseURL: URL, token: String, transport: any GitLabTransport,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport
        self.now = now
    }

    func currentUser() async throws(GitLabError) -> GitLabUser {
        let response = try await fetch(path: "user", query: [])
        return try GitLabDecoding.user(from: response.body)
    }

    func openItems() async throws(GitLabError) -> GitLabItemList {
        var seenIDs = Set<Int>()
        var items: [GitLabItem] = []
        var isTruncated = false
        let closedSince = now().addingTimeInterval(-IssueListWindow.recentlyClosed)
        for scope in ["assigned_to_me", "created_by_me"] {
            let queries = [
                Self.listQuery(scope: scope, state: "opened", updatedAfter: nil),
                Self.listQuery(scope: scope, state: "closed", updatedAfter: closedSince),
            ]
            for query in queries {
                let response = try await fetch(path: "issues", query: query)
                for item in try GitLabDecoding.items(from: response.body, baseURL: baseURL)
                where IssueListWindow.isKept(item, since: closedSince) && seenIDs.insert(item.id).inserted {
                    items.append(item)
                }
                isTruncated = isTruncated || Self.hasNextPage(response)
            }
        }
        return GitLabItemList(items: items, isTruncated: isTruncated)
    }

    /// 只留人寫的留言，顯示最新 5 則並由舊排到新；系統留言不算。
    func recentNotes(for item: GitLabItem) async throws(GitLabError) -> GitLabNotes {
        let response = try await fetch(path: "projects/\(item.projectID)/issues/\(item.iid)/notes", query: [
            URLQueryItem(name: "sort", value: "desc"),
            URLQueryItem(name: "order_by", value: "created_at"),
            URLQueryItem(name: "per_page", value: "100"),
        ])
        let humanNotes = try GitLabDecoding.notes(from: response.body).filter { !$0.isSystem }
        let newest = Array(humanNotes.prefix(Self.notesShown).reversed())
        return GitLabNotes(
            notes: newest,
            hasMore: humanNotes.count > Self.notesShown || Self.hasNextPage(response))
    }

    /// 只查第一頁（100 筆）：一條分支很少有超過 100 個 MR。
    func mergeRequests(projectPath: String, sourceBranch: String) async throws(GitLabError) -> [GitLabMergeRequestState] {
        let response = try await fetch(encodedProjectPath: projectPath, suffix: "merge_requests", query: [
            URLQueryItem(name: "source_branch", value: sourceBranch),
            URLQueryItem(name: "state", value: "all"),
            URLQueryItem(name: "per_page", value: "100"),
        ])
        return try GitLabDecoding.mergeRequests(from: response.body)
    }

    private static func listQuery(scope: String, state: String, updatedAfter: Date?) -> [URLQueryItem] {
        var query = [
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "state", value: state),
        ]
        if let updatedAfter {
            query.append(URLQueryItem(name: "updated_after", value: IssueListWindow.timestamp(updatedAfter)))
        }
        return query + [
            URLQueryItem(name: "per_page", value: "100"),
            URLQueryItem(name: "order_by", value: "updated_at"),
            URLQueryItem(name: "sort", value: "desc"),
        ]
    }

    static func mapError(_ error: any Error, host: String) -> GitLabError {
        if let gitLabError = error as? GitLabError { return gitLabError }
        if error is CancellationError { return .cancelled }
        guard let urlError = error as? URLError else { return .network(code: (error as NSError).code) }
        switch urlError.code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet,
             .networkConnectionLost, .dnsLookupFailed:
            return .unreachable(host: host)
        case .appTransportSecurityRequiresSecureConnection:
            return .insecureHTTPBlocked
        case .cancelled:
            return .cancelled
        default:
            return .network(code: urlError.errorCode)
        }
    }

    private func fetch(path: String, query: [URLQueryItem]) async throws(GitLabError) -> GitLabResponse {
        // 逐段附加路徑，才能保留網址本身的前綴（例如 /gitlab）。
        var url = baseURL
        for component in ("api/v4/" + path).split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        return try await send(to: url, query: query)
    }

    /// 專案路徑（`group/sub/project`）整段編碼成 `group%2Fsub%2Fproject`，
    /// 用 `percentEncodedPath` 組網址，避免 `appendPathComponent` 把 `%` 再編一次。
    private func fetch(
        encodedProjectPath: String, suffix: String, query: [URLQueryItem]
    ) async throws(GitLabError) -> GitLabResponse {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encodedProject = encodedProjectPath.addingPercentEncoding(withAllowedCharacters: allowed),
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        else { throw .badFormat }
        let prefix = components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = "\(prefix)/api/v4/projects/\(encodedProject)/\(suffix)"
        guard let url = components.url else { throw .badFormat }
        return try await send(to: url, query: query)
    }

    /// 兩種 fetch 共用：加上查詢、送出請求，並統一狀態碼與傳輸錯誤的對應。
    private func send(to requestURL: URL, query: [URLQueryItem]) async throws(GitLabError) -> GitLabResponse {
        var url = requestURL
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = query
            url = components.url ?? url
        }

        let response: GitLabResponse
        do {
            response = try await transport.get(url, headers: ["PRIVATE-TOKEN": token])
        } catch {
            throw Self.mapError(error, host: baseURL.host ?? "")
        }
        switch response.status {
        case 200..<300: return response
        case 401: throw .unauthorized
        case 403: throw .forbidden
        default: throw .http(status: response.status, path: url.path)
        }
    }

    /// `X-Next-Page` 只有解析得出整數才算還有下一頁（沒有時 GitLab 會回空字串）。
    private static func hasNextPage(_ response: GitLabResponse) -> Bool {
        guard let value = response.headers["x-next-page"] else { return false }
        return Int(value.trimmingCharacters(in: .whitespaces)) != nil
    }
}

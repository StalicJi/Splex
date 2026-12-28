import Foundation

struct GitLabResponse: Sendable {
    let status: Int
    /// header 名稱一律小寫。
    let headers: [String: String]
    let body: Data
}

protocol GitLabTransport: Sendable {
    func get(_ url: URL, headers: [String: String]) async throws -> GitLabResponse
    func post(_ url: URL, headers: [String: String], json: Data) async throws -> GitLabResponse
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
        try await send(URLRequest(url: url), headers: headers)
    }

    func post(_ url: URL, headers: [String: String], json: Data) async throws -> GitLabResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = json
        var headers = headers
        headers["Content-Type"] = "application/json"
        return try await send(request, headers: headers)
    }

    private func send(_ request: URLRequest, headers: [String: String]) async throws -> GitLabResponse {
        var request = request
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
        guard let original = task.originalRequest, Self.isSameOrigin(original.url, request.url) else {
            completionHandler(nil)
            return
        }
        guard original.httpMethod == "GET" else {
            completionHandler(request)
            return
        }

        var redirected = request
        // URLSession 可能移除登入標頭，轉址的 Location 也可能省略原本的查詢字串。
        if let authorization = original.value(forHTTPHeaderField: "Authorization") {
            redirected.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        if let target = request.url,
           var components = URLComponents(url: target, resolvingAgainstBaseURL: false),
           components.percentEncodedQuery == nil,
           let source = original.url,
           let originalQuery = URLComponents(url: source, resolvingAgainstBaseURL: false)?.percentEncodedQuery {
            components.percentEncodedQuery = originalQuery
            redirected.url = components.url ?? target
        }
        completionHandler(redirected)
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
    static let threadsShown = 5
    static let repliesShown = 5
    static let discussionPageLimit = 5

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

    func projectItems(projectPath: String) async throws(GitLabError) -> GitLabItemList {
        try ProjectIssueList.validatePath(projectPath)
        // GitLab 把整個專案路徑當成單一路徑段，斜線與原本的百分號都要編碼。
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard let encodedPath = projectPath.addingPercentEncoding(withAllowedCharacters: unreserved),
              var endpoint = URLComponents(url: apiURL(path: "projects", query: []), resolvingAgainstBaseURL: false)
        else { throw .badFormat }
        endpoint.percentEncodedPath += "/\(encodedPath)/issues"

        return try await ProjectIssueList.load(now: now()) { (page, closedSince) async throws(GitLabError) in
            var query = Self.listQuery(scope: "all", state: closedSince == nil ? "opened" : "closed", updatedAfter: closedSince)
            query.append(URLQueryItem(name: "page", value: String(page)))
            var components = endpoint
            components.queryItems = query
            guard let url = components.url else { throw .badFormat }
            let response = try await fetch(url: url)
            let items = try GitLabDecoding.items(from: response.body, baseURL: baseURL)
            return (items, Self.hasNextPage(response) || ProjectIssueList.hasNextLink(response.headers["link"]))
        }
    }

    /// 讀 `/discussions`（每頁 100、最多 5 頁），去掉系統留言後依最後一則人類留言的時間
    /// 取最近有動態的 5 串（新到舊）；每串只留開頭和最後 5 則回覆。
    func recentNotes(for item: GitLabItem) async throws(GitLabError) -> GitLabNotes {
        let path = "projects/\(item.projectID)/issues/\(item.iid)/discussions"
        var discussions: [GitLabDecoding.Discussion] = []
        var hasMorePages = false
        for page in 1...Self.discussionPageLimit {
            var query = [URLQueryItem(name: "per_page", value: "100")]
            if page > 1 { query.append(URLQueryItem(name: "page", value: String(page))) }
            let response = try await fetch(path: path, query: query)
            discussions += try GitLabDecoding.discussions(from: response.body)
            hasMorePages = Self.hasNextPage(response)
            if !hasMorePages { break }
        }
        let human: [(id: String, notes: [GitLabNote])] = discussions.compactMap { discussion in
            let notes = discussion.notes.filter { !$0.isSystem }
            return notes.isEmpty ? nil : (discussion.id, notes)
        }
        let recent = human
            .sorted { ($0.notes.last?.createdAt ?? .distantPast) > ($1.notes.last?.createdAt ?? .distantPast) }
        let threads = recent.prefix(Self.threadsShown).map { entry -> IssueThread in
            let replies = Array(entry.notes.dropFirst())
            let shown = replies.suffix(Self.repliesShown)
            return IssueThread(
                id: entry.id,
                notes: [entry.notes[0]] + shown,
                hiddenReplyCount: replies.count - shown.count)
        }
        return GitLabNotes(threads: Array(threads), hasMore: recent.count > Self.threadsShown || hasMorePages)
    }

    func postComment(_ body: String, on item: GitLabItem, to target: IssueReplyTarget) async throws(GitLabError) {
        guard let json = try? JSONSerialization.data(withJSONObject: ["body": body]) else { throw .badFormat }
        let base = "projects/\(item.projectID)/issues/\(item.iid)"
        switch target {
        case .newComment:
            try await send(path: base + "/notes", json: json)
        case .thread(let id):
            try await send(path: base + "/discussions/\(id)/notes", json: json)
        }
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

    /// 寫入專用：逾時或斷線時請求可能已經送達，不能當成單純失敗讓使用者重送。
    static func mapPostError(_ error: any Error, host: String) -> GitLabError {
        if let urlError = error as? URLError, urlError.code == .timedOut || urlError.code == .networkConnectionLost {
            return .postOutcomeUnknown
        }
        return mapError(error, host: host)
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

    /// 逐段附加路徑，才能保留網址本身的前綴（例如 /gitlab）。
    private func apiURL(path: String, query: [URLQueryItem]) -> URL {
        var url = baseURL
        for component in ("api/v4/" + path).split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        if !query.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.queryItems = query
            url = components.url ?? url
        }
        return url
    }

    /// POST 成功只認 201；錯誤對應與 GitHub 共用 `mapPostError`。
    private func send(path: String, json: Data) async throws(GitLabError) {
        let url = apiURL(path: path, query: [])
        let response: GitLabResponse
        do {
            response = try await transport.post(url, headers: ["PRIVATE-TOKEN": token], json: json)
        } catch {
            throw Self.mapPostError(error, host: baseURL.host ?? "")
        }
        switch response.status {
        case 201: return
        case 401: throw .unauthorized
        case 403: throw .forbidden
        default: throw .http(status: response.status, path: url.path)
        }
    }

    private func fetch(path: String, query: [URLQueryItem]) async throws(GitLabError) -> GitLabResponse {
        try await fetch(url: apiURL(path: path, query: query))
    }

    private func fetch(url: URL) async throws(GitLabError) -> GitLabResponse {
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

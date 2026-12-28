import Foundation

struct GitHubClient: IssueProvider {
    static let apiBaseURL = URL(string: "https://api.github.com")!
    static let webBaseURL = URL(string: "https://github.com")!
    private static let notesShown = 5
    private static let apiHost = "api.github.com"

    let token: String
    let transport: any GitLabTransport
    private let now: @Sendable () -> Date

    init(token: String, transport: any GitLabTransport, now: @escaping @Sendable () -> Date = { Date() }) {
        self.token = token
        self.transport = transport
        self.now = now
    }

    func currentUser() async throws(GitLabError) -> GitLabUser {
        let response = try await fetch(path: "/user", query: [])
        return try GitHubDecoding.user(from: response.body)
    }

    func openItems() async throws(GitLabError) -> GitLabItemList {
        var seenIDs = Set<Int>()
        var items: [GitLabItem] = []
        var isTruncated = false
        let closedSince = now().addingTimeInterval(-IssueListWindow.recentlyClosed)
        // subscribed：留過言的單 GitHub 會自動訂閱，別人開、指派給別人的單也因此列得出來；
        // 不用搜尋 API 的 `commenter:`，它的流量限制太緊，不適合每 5 分鐘更新一次的清單。
        for filter in ["assigned", "created", "subscribed"] {
            let queries = [
                Self.listQuery(filter: filter, state: "open", since: nil),
                Self.listQuery(filter: filter, state: "closed", since: closedSince),
            ]
            for query in queries {
                let response = try await fetch(path: "/issues", query: query)
                for item in try GitHubDecoding.items(from: response.body)
                where IssueListWindow.isKept(item, since: closedSince) && seenIDs.insert(item.id).inserted {
                    items.append(item)
                }
                isTruncated = isTruncated || GitHubDecoding.linkRelations(response.headers["link"])["next"] != nil
            }
        }
        return GitLabItemList(items: items, isTruncated: isTruncated)
    }

    func projectItems(projectPath: String) async throws(GitLabError) -> GitLabItemList {
        try ProjectIssueList.validatePath(projectPath, segmentCount: 2)
        let path = "/repos/\(projectPath)/issues"
        return try await ProjectIssueList.load(now: now()) { (page, closedSince) async throws(GitLabError) in
            var query = Self.listQuery(filter: nil, state: closedSince == nil ? "open" : "closed", since: closedSince)
            query.append(URLQueryItem(name: "page", value: String(page)))
            let response = try await fetch(path: path, query: query)
            let items = try GitHubDecoding.items(from: response.body)
            return (items, ProjectIssueList.hasNextLink(response.headers["link"]))
        }
    }

    /// GitHub 的留言只能由舊到新，所以先看第一頁的 `rel="last"` 再自己組最後一頁的網址抓；
    /// 最後一頁的人寫留言不到 5 則時往前補一頁。不直接用 `Link` 給的網址，避免被導去別的主機。
    func recentNotes(for item: GitLabItem) async throws(GitLabError) -> GitLabNotes {
        let path = "/repos/\(item.projectPath)/issues/\(item.iid)/comments"
        let firstResponse = try await fetch(path: path, query: Self.commentQuery(page: nil))
        let firstPage = try Self.humanComments(firstResponse)
        let lastPageNumber = GitHubDecoding.linkRelations(firstResponse.headers["link"])["last"] ?? 1
        guard lastPageNumber > 1 else { return Self.notes(from: firstPage, hasEarlierPages: false) }

        var collected = try Self.humanComments(
            try await fetch(path: path, query: Self.commentQuery(page: lastPageNumber)))
        var earliestPage = lastPageNumber
        if collected.count < Self.notesShown {
            let previousPage = lastPageNumber - 1
            let previous = previousPage == 1
                ? firstPage
                : try Self.humanComments(try await fetch(path: path, query: Self.commentQuery(page: previousPage)))
            collected = previous + collected
            earliestPage = previousPage
        }
        return Self.notes(from: collected, hasEarlierPages: earliestPage > 1)
    }

    func postComment(_ body: String, on item: GitLabItem, to target: IssueReplyTarget) async throws(GitLabError) {
        if case .thread = target { assertionFailure("GitHub 沒有討論串回覆") }
        guard let json = try? JSONSerialization.data(withJSONObject: ["body": body]) else { throw .badFormat }
        let url = try Self.url(path: "/repos/\(item.projectPath)/issues/\(item.iid)/comments", query: [])
        let response: GitLabResponse
        do {
            response = try await transport.post(url, headers: headers, json: json)
        } catch {
            throw GitLabClient.mapPostError(error, host: Self.apiHost)
        }
        if response.status == 201 { return }
        throw GitHubDecoding.error(status: response.status, headers: response.headers, now: Date())
            ?? .http(status: response.status, path: url.path)
    }

    /// 送出前一律檢查：只對 https 的 `api.github.com` 送 token。
    static func validate(_ url: URL) throws(GitLabError) {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == apiHost,
              url.port == nil || url.port == 443
        else { throw .redirectedToOtherHost }
    }

    private static func listQuery(filter: String?, state: String, since: Date?) -> [URLQueryItem] {
        var query: [URLQueryItem] = []
        if let filter { query.append(URLQueryItem(name: "filter", value: filter)) }
        query.append(URLQueryItem(name: "state", value: state))
        if let since { query.append(URLQueryItem(name: "since", value: IssueListWindow.timestamp(since))) }
        query += [
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "direction", value: "desc"),
            URLQueryItem(name: "per_page", value: "100"),
        ]
        return query
    }

    private static func commentQuery(page: Int?) -> [URLQueryItem] {
        var query = [URLQueryItem(name: "per_page", value: "100")]
        if let page { query.append(URLQueryItem(name: "page", value: String(page))) }
        return query
    }

    private static func humanComments(_ response: GitLabResponse) throws(GitLabError) -> [GitLabNote] {
        try GitHubDecoding.comments(from: response.body).filter { !$0.isSystem }
    }

    /// 較早的頁面沒抓到時也視為還有更多（那些頁面的留言幾乎都是人寫的）。
    private static func notes(from humanNotes: [GitLabNote], hasEarlierPages: Bool) -> GitLabNotes {
        GitLabNotes(
            notes: Array(humanNotes.suffix(notesShown)),
            hasMore: humanNotes.count > notesShown || hasEarlierPages)
    }

    private var headers: [String: String] {
        [
            "Authorization": "Bearer \(token)",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
        ]
    }

    private static func url(path: String, query: [URLQueryItem]) throws(GitLabError) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = apiHost
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw .badFormat }
        try validate(url)
        return url
    }

    private func fetch(path: String, query: [URLQueryItem]) async throws(GitLabError) -> GitLabResponse {
        let url = try Self.url(path: path, query: query)

        let response: GitLabResponse
        do {
            response = try await transport.get(url, headers: headers)
        } catch {
            throw GitLabClient.mapError(error, host: Self.apiHost)
        }
        if (200..<300).contains(response.status) { return response }
        throw GitHubDecoding.error(status: response.status, headers: response.headers, now: Date())
            ?? .http(status: response.status, path: url.path)
    }
}

/// 逐欄位寬鬆解析 GitHub 回應，規則照 spec 5.7：必要欄位缺漏的單筆略過，其餘欄位怪異時當作沒有。
enum GitHubDecoding {
    private static let deletedUser = GitLabUser(id: 0, username: "", name: "已刪除的使用者")

    static func items(from data: Data) throws(GitLabError) -> [GitLabItem] {
        try objects(from: data).compactMap(item(from:))
    }

    static func comments(from data: Data) throws(GitLabError) -> [GitLabNote] {
        try objects(from: data).compactMap(comment(from:))
    }

    static func user(from data: Data) throws(GitLabError) -> GitLabUser {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = user(from: object)
        else { throw .badFormat }
        return user
    }

    /// `Link` header 的 rel → page 編號；沒有 `page` 參數的項目略過。
    static func linkRelations(_ header: String?) -> [String: Int] {
        guard let header,
              let pattern = try? NSRegularExpression(pattern: #"<([^>]*)>\s*;\s*rel="([^"]*)""#)
        else { return [:] }
        var relations: [String: Int] = [:]
        let range = NSRange(header.startIndex..., in: header)
        for match in pattern.matches(in: header, range: range) {
            guard let urlRange = Range(match.range(at: 1), in: header),
                  let relRange = Range(match.range(at: 2), in: header),
                  let page = URLComponents(string: String(header[urlRange]))?
                      .queryItems?.first(where: { $0.name == "page" })?.value.flatMap(Int.init)
            else { continue }
            relations[String(header[relRange])] = page
        }
        return relations
    }

    /// 非 2xx 回應對應的錯誤；2xx 與沒有特別對應的狀態回 nil（由呼叫端決定）。
    static func error(status: Int, headers: [String: String], now: Date) -> GitLabError? {
        switch status {
        case 401: return .unauthorized
        case 429: return .rateLimited(resetAt: resetDate(headers, now: now))
        case 403:
            if headers["x-ratelimit-remaining"] == "0" || headers["retry-after"] != nil {
                return .rateLimited(resetAt: resetDate(headers, now: now))
            }
            return headers["x-github-sso"] != nil ? .ssoRequired : .forbidden
        default: return nil
        }
    }

    /// 有 `retry-after` 時是現在加秒數，否則用 `x-ratelimit-reset`（epoch 秒）。
    private static func resetDate(_ headers: [String: String], now: Date) -> Date? {
        if let seconds = headers["retry-after"].flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }) {
            return now.addingTimeInterval(seconds)
        }
        return headers["x-ratelimit-reset"]
            .flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            .map { Date(timeIntervalSince1970: $0) }
    }

    private static func objects(from data: Data) throws(GitLabError) -> [[String: Any]] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else { throw .badFormat }
        return array.compactMap { $0 as? [String: Any] }
    }

    private static func item(from object: [String: Any]) -> GitLabItem? {
        guard object["pull_request"] == nil,
              let id = object["id"] as? Int,
              let number = object["number"] as? Int,
              let updatedAt = (object["updated_at"] as? String).flatMap(date(from:)),
              let webURL = object["html_url"] as? String,
              let projectPath = projectPath(from: object)
        else { return nil }

        let repositoryName = projectPath.split(separator: "/").last.map(String.init) ?? projectPath
        return GitLabItem(
            id: id,
            source: .gitHub,
            iid: number,
            projectID: (object["repository"] as? [String: Any])?["id"] as? Int ?? 0,
            projectPath: projectPath,
            projectURL: URL(string: GitHubClient.webBaseURL.absoluteString + "/" + projectPath),
            ref: "\(repositoryName)#\(number)",
            kind: .issue,
            title: object["title"] as? String ?? "",
            description: object["body"] as? String,
            webURL: webURL,
            author: (object["user"] as? [String: Any]).flatMap(user(from:)) ?? deletedUser,
            assignees: (object["assignees"] as? [Any])?
                .compactMap { ($0 as? [String: Any]).flatMap(user(from:)) } ?? [],
            labels: (object["labels"] as? [Any])?.compactMap(labelName(from:)) ?? [],
            milestone: (object["milestone"] as? [String: Any])?["title"] as? String,
            dueDate: nil,
            updatedAt: updatedAt,
            isClosed: object["state"] as? String == "closed",
            closedAt: (object["closed_at"] as? String).flatMap(date(from:)),
            commentCount: object["comments"] as? Int ?? 0)
    }

    /// `repository.full_name` 優先；沒有時從 `repository_url`（`.../repos/owner/name`）取。
    private static func projectPath(from object: [String: Any]) -> String? {
        if let fullName = (object["repository"] as? [String: Any])?["full_name"] as? String, !fullName.isEmpty {
            return fullName
        }
        guard let repositoryURL = object["repository_url"] as? String,
              let marker = repositoryURL.range(of: "/repos/", options: .backwards)
        else { return nil }
        let path = String(repositoryURL[marker.upperBound...])
        return path.isEmpty ? nil : path
    }

    private static func labelName(from label: Any) -> String? {
        if let name = label as? String { return name }
        return (label as? [String: Any])?["name"] as? String
    }

    /// 機器人（`type == "Bot"`）的留言標成 `isSystem`，和 GitLab 的系統留言一樣不算「人寫的」。
    private static func comment(from object: [String: Any]) -> GitLabNote? {
        guard let id = object["id"] as? Int,
              let createdAt = (object["created_at"] as? String).flatMap(date(from:))
        else { return nil }
        let userObject = object["user"] as? [String: Any]
        return GitLabNote(
            id: id,
            author: userObject.flatMap(user(from:)) ?? deletedUser,
            body: object["body"] as? String ?? "",
            createdAt: createdAt,
            isSystem: userObject?["type"] as? String == "Bot")
    }

    private static func user(from object: [String: Any]) -> GitLabUser? {
        guard let id = object["id"] as? Int, let login = object["login"] as? String else { return nil }
        return GitLabUser(id: id, username: login, name: object["name"] as? String)
    }

    private static func date(from text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }
}

extension GitLabEnvironment {
    /// GitHub 來源：API 與網頁網址固定，token 來自 gh，每次重新整理都重抓目前使用者（可能 `gh auth switch`）。
    static var liveGitHub: GitLabEnvironment {
        GitLabEnvironment(
            source: .gitHub,
            isEnabled: { GitHubPreferences().isEnabled },
            apiBaseURL: { GitHubClient.apiBaseURL },
            webBaseURL: { GitHubClient.webBaseURL },
            tokenReader: GitHubTokenReader(),
            makeTransport: { URLSessionGitLabTransport() },
            makeProvider: { _, token, transport in GitHubClient(token: token, transport: transport) },
            seenStore: GitLabSeenStore(keys: .gitHub),
            refetchesUserEachRefresh: true,
            now: { Date() })
    }
}

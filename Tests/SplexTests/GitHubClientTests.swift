import XCTest
@testable import Splex

/// 依網址回應、並記下所有請求的假傳輸層（GitHub 的留言要依 page 回不同內容）。
final class GitHubFakeTransport: GitLabTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URL) throws -> GitLabResponse

    private let lock = NSLock()
    private var recordedURLs: [URL] = []
    private var recordedHeaders: [[String: String]] = []
    private var recordedPost: (url: URL, headers: [String: String], json: Data)?
    private let handler: Handler
    /// 測試指定 POST 的回應；沒指定就回 201 空物件。
    var postResponse = GitLabResponse(status: 201, headers: [:], body: Data("{}".utf8))
    /// 測試指定 POST 要丟的錯（例如 URLError）；有設就優先於 postResponse。
    var postError: (any Error)?

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var urls: [URL] { lock.withLock { recordedURLs } }
    var headers: [[String: String]] { lock.withLock { recordedHeaders } }

    var lastPost: (url: URL, headers: [String: String], json: Data)? { lock.withLock { recordedPost } }

    func post(_ url: URL, headers: [String: String], json: Data) async throws -> GitLabResponse {
        lock.withLock { recordedPost = (url, headers, json) }
        if let postError { throw postError }
        return postResponse
    }

    func get(_ url: URL, headers: [String: String]) async throws -> GitLabResponse {
        lock.withLock {
            recordedURLs.append(url)
            recordedHeaders.append(headers)
        }
        return try handler(url)
    }
}

private func response(_ json: String, status: Int = 200, headers: [String: String] = [:]) -> GitLabResponse {
    GitLabResponse(status: status, headers: headers, body: Data(json.utf8))
}

private func query(_ url: URL, _ name: String) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

enum GitHubJSON {
    static func issue(
        id: Int, number: Int = 12, repo: String = "octo/demo", pullRequest: Bool = false, user: String = "alice",
        body: String = "內文", assignees: String = #"[{"id":2,"login":"bob"}]"#
    ) -> String {
        """
        {"id":\(id),"number":\(number),"title":"t\(id)","body":"\(body)","state":"open",
        "html_url":"https://github.com/\(repo)/issues/\(number)",
        "updated_at":"2026-01-02T03:04:05Z",
        "repository":{"id":77,"full_name":"\(repo)"},
        "user":{"id":1,"login":"\(user)","name":"小明"},
        "assignees":\(assignees),
        "labels":[{"name":"bug"}],
        "milestone":{"title":"M1"}\(pullRequest ? #","pull_request":{"url":"x"}"# : "")}
        """
    }

    static func comment(id: Int, user: String? = "alice", body: String = "留言") -> String {
        let author = user.map { #"{"id":1,"login":"\#($0)","type":"User"}"# } ?? "null"
        return #"{"id":\#(id),"body":"\#(body)\#(id)","created_at":"2026-01-01T00:00:00Z","user":\#(author)}"#
    }

    static func bot(id: Int) -> String {
        #"{"id":\#(id),"body":"bot","created_at":"2026-01-01T00:00:00Z","user":{"id":9,"login":"ci[bot]","type":"Bot"}}"#
    }

    static func list(_ items: [String]) -> String { "[" + items.joined(separator: ",") + "]" }
}

final class GitHubClientTests: XCTestCase {
    private let token = "test-token-not-real"

    private func client(_ transport: GitHubFakeTransport) -> GitHubClient {
        GitHubClient(token: token, transport: transport)
    }

    private func issuesTransport(
        assigned: String, created: String, subscribed: String = "[]", headers: [String: String] = [:]
    ) -> GitHubFakeTransport {
        GitHubFakeTransport { url in
            switch query(url, "filter") {
            case "assigned": response(assigned, headers: headers)
            case "subscribed": response(subscribed, headers: headers)
            default: response(created, headers: headers)
            }
        }
    }

    func testListMergesFiltersAndDropsPullRequests() async throws {
        let transport = issuesTransport(
            assigned: GitHubJSON.list([GitHubJSON.issue(id: 1), GitHubJSON.issue(id: 2, pullRequest: true)]),
            created: GitHubJSON.list([GitHubJSON.issue(id: 1), GitHubJSON.issue(id: 3)]))

        let list = try await client(transport).openItems()

        XCTAssertEqual(list.items.map(\.id), [1, 3])
        XCTAssertEqual(transport.urls.count, 6)
        XCTAssertEqual(
            transport.urls.compactMap { query($0, "filter") },
            ["assigned", "assigned", "created", "created", "subscribed", "subscribed"])
        for url in transport.urls where query(url, "state") == "open" {
            XCTAssertEqual(url.host, "api.github.com")
            XCTAssertEqual(url.path, "/issues")
            XCTAssertEqual(query(url, "state"), "open")
            XCTAssertEqual(query(url, "sort"), "updated")
            XCTAssertEqual(query(url, "direction"), "desc")
            XCTAssertEqual(query(url, "per_page"), "100")
        }
    }

    /// 留過言的單 GitHub 會自動訂閱：別人開、指派給別人的單，只要有訂閱也要列出來。
    func testListIncludesSubscribedIssuesOnce() async throws {
        let transport = issuesTransport(
            assigned: GitHubJSON.list([GitHubJSON.issue(id: 1)]),
            created: GitHubJSON.list([]),
            subscribed: GitHubJSON.list([
                GitHubJSON.issue(id: 1), GitHubJSON.issue(id: 30), GitHubJSON.issue(id: 31, pullRequest: true),
            ]))

        let list = try await client(transport).openItems()

        XCTAssertEqual(list.items.map(\.id), [1, 30])
    }

    func testFetchesRecentlyClosedIssues() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-13T00:00:00Z"))
        @Sendable func closed(id: Int, closedAt: String?, comments: Int = 0, pullRequest: Bool = false) -> String {
            let closedField = closedAt.map { #""closed_at":"\#($0)","# } ?? ""
            return """
            {"id":\(id),"number":\(id),"title":"t","state":"closed",\(closedField)"comments":\(comments),
            "html_url":"https://github.com/octo/demo/issues/\(id)","updated_at":"2026-11-02T00:00:00Z",
            "repository":{"id":77,"full_name":"octo/demo"},"user":{"id":1,"login":"alice"}\(
                pullRequest ? #","pull_request":{"url":"x"}"# : "")}
            """
        }
        let transport = GitHubFakeTransport { url in
            guard query(url, "state") == "closed" else { return response(GitHubJSON.list([GitHubJSON.issue(id: 1)])) }
            return response(GitHubJSON.list([
                closed(id: 2, closedAt: "2026-11-01T08:00:00Z", comments: 3),
                closed(id: 3, closedAt: "2026-10-01T08:00:00Z"),
                closed(id: 4, closedAt: nil),
                closed(id: 5, closedAt: "2026-11-01T08:00:00Z", pullRequest: true),
            ]))
        }

        let list = try await GitHubClient(token: token, transport: transport, now: { now }).openItems()

        XCTAssertEqual(
            transport.urls.compactMap { query($0, "filter") },
            ["assigned", "assigned", "created", "created", "subscribed", "subscribed"])
        XCTAssertEqual(
            transport.urls.compactMap { query($0, "state") }, ["open", "closed", "open", "closed", "open", "closed"])
        for url in transport.urls where query(url, "state") == "closed" {
            XCTAssertEqual(url.path, "/issues")
            XCTAssertEqual(query(url, "since"), "2026-10-14T00:00:00Z")
            XCTAssertEqual(query(url, "sort"), "updated")
            XCTAssertEqual(query(url, "direction"), "desc")
            XCTAssertEqual(query(url, "per_page"), "100")
        }
        XCTAssertEqual(list.items.map(\.id), [1, 2], "超過 30 天、沒有 closed_at 與 PR 都被丟掉，依 id 去重")
        XCTAssertEqual(list.items.map(\.isClosed), [false, true])
        XCTAssertEqual(list.items[1].closedAt, ISO8601DateFormatter().date(from: "2026-11-01T08:00:00Z"))
        XCTAssertEqual(list.items[1].commentCount, 3)
        XCTAssertEqual(list.items[0].commentCount, 0, "缺 comments 當 0")
    }

    func testProjectIssuesUsesRepositoryEndpointAndEncodesPath() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-13T00:00:00Z"))
        let transport = GitHubFakeTransport { _ in response("[]") }
        let provider: any IssueProvider = GitHubClient(token: token, transport: transport, now: { now })

        _ = try await provider.projectItems(projectPath: "a?b#/c %2F")

        XCTAssertEqual(transport.urls.count, 2)
        for (url, state) in zip(transport.urls, ["open", "closed"]) {
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(parts.scheme, "https")
            XCTAssertEqual(parts.host, "api.github.com")
            XCTAssertEqual(parts.percentEncodedPath, "/repos/a%3Fb%23/c%20%252F/issues")
            XCTAssertNil(parts.fragment)
            var expected = ["state": state, "sort": "updated", "direction": "desc", "per_page": "100", "page": "1"]
            if state == "closed" { expected["since"] = "2026-10-14T00:00:00Z" }
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }),
                           expected)
        }
    }

    func testProjectIssuesRejectsInvalidPathBeforeSendingRequests() async throws {
        let transport = GitHubFakeTransport { _ in response("[]") }

        for path in ["", "octo", "octo/demo/extra", "/demo", "octo/", "octo//demo", "./demo", "octo/.."] {
            do {
                _ = try await client(transport).projectItems(projectPath: path)
                XCTFail("應拒絕專案路徑 \(path)")
            } catch {
                XCTAssertEqual(error, .badFormat, path)
            }
        }
        XCTAssertTrue(transport.urls.isEmpty)
    }

    func testProjectIssuesKeepsNewestVersionAndFiltersOldClosedIssuesAndPullRequests() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-13T00:00:00Z"))
        @Sendable func closed(_ id: Int, at date: String) -> String {
            """
            {"id":\(id),"number":\(id),"title":"t","state":"closed",
            "closed_at":"\(date)","updated_at":"2026-11-02T00:00:00Z",
            "html_url":"https://github.com/octo/demo/issues/\(id)",
            "repository_url":"https://api.github.com/repos/octo/demo"}
            """
        }
        let transport = GitHubFakeTransport { url in
            switch (query(url, "state"), query(url, "page")) {
            case ("open", "1"):
                return response(GitHubJSON.list([GitHubJSON.issue(id: 1), GitHubJSON.issue(id: 2, pullRequest: true)]),
                                headers: ["link": #"<https://other.example/wrong?page=20>; rel="next""#])
            case ("open", "2"):
                return response(GitHubJSON.list([GitHubJSON.issue(id: 3)]))
            case ("closed", "1"):
                return response(GitHubJSON.list([closed(1, at: "2026-10-14T00:00:00Z"),
                                                closed(4, at: "2026-10-13T23:59:59Z")]))
            default:
                XCTFail("未預期的清單頁 \(url)")
                return response("[]")
            }
        }

        let list = try await GitHubClient(token: token, transport: transport, now: { now })
            .projectItems(projectPath: "octo/demo")

        XCTAssertEqual(Set(list.items.map(\.id)), [1, 3])
        XCTAssertEqual(list.items.count, 2)
        XCTAssertEqual(list.items.first { $0.id == 1 }?.isClosed, true)
        XCTAssertFalse(list.isTruncated)
        XCTAssertEqual(transport.urls.compactMap { query($0, "page") }, ["1", "2", "1"])
        XCTAssertTrue(transport.urls.allSatisfy { $0.host == "api.github.com" && $0.path == "/repos/octo/demo/issues" })
    }

    func testProjectIssuesTruncatesWhenFirstFivePagesContainOnlyPullRequests() async throws {
        let transport = GitHubFakeTransport { url in
            let page = try XCTUnwrap(query(url, "page").flatMap(Int.init))
            let headers = page < 6 ? ["link": #"<https://api.github.com/repositories/77/issues?page=\#(page + 1)>; rel="next""#] : [:]
            return response(GitHubJSON.list([GitHubJSON.issue(id: page, pullRequest: true)]), headers: headers)
        }

        let list = try await client(transport).projectItems(projectPath: "octo/demo")

        XCTAssertTrue(list.items.isEmpty)
        XCTAssertTrue(list.isTruncated)
        XCTAssertEqual(transport.urls.compactMap { query($0, "page") }, ["1", "2", "3", "4", "5", "1", "2", "3", "4", "5"])
    }

    func testHeaders() async throws {
        let transport = issuesTransport(assigned: "[]", created: "[]")
        _ = try await client(transport).openItems()

        let headers = try XCTUnwrap(transport.headers.first)
        XCTAssertEqual(headers["Authorization"], "Bearer test-token-not-real")
        XCTAssertEqual(headers["Accept"], "application/vnd.github+json")
        XCTAssertEqual(headers["X-GitHub-Api-Version"], "2022-11-28")
        XCTAssertNil(headers["PRIVATE-TOKEN"])
    }

    func testTruncatedByNextLink() async throws {
        let link = #"<https://api.github.com/issues?page=2>; rel="next", <https://api.github.com/issues?page=3>; rel="last""#
        let truncated = try await client(issuesTransport(assigned: "[]", created: "[]", headers: ["link": link])).openItems()
        XCTAssertTrue(truncated.isTruncated)

        let complete = try await client(issuesTransport(assigned: "[]", created: "[]")).openItems()
        XCTAssertFalse(complete.isTruncated)
    }

    func testFieldMapping() async throws {
        let list = try await client(issuesTransport(
            assigned: GitHubJSON.list([GitHubJSON.issue(id: 1)]), created: "[]")).openItems()

        let item = try XCTUnwrap(list.items.first)
        XCTAssertEqual(item.iid, 12)
        XCTAssertEqual(item.ref, "demo#12")
        XCTAssertEqual(item.projectPath, "octo/demo")
        XCTAssertEqual(item.projectURL, URL(string: "https://github.com/octo/demo"))
        XCTAssertEqual(item.projectID, 77)
        XCTAssertEqual(item.source, .gitHub)
        XCTAssertEqual(item.kind, .issue)
        XCTAssertNil(item.dueDate)
        XCTAssertEqual(item.webURL, "https://github.com/octo/demo/issues/12")
        XCTAssertEqual(item.author, GitLabUser(id: 1, username: "alice", name: "小明"))
        XCTAssertEqual(item.assignees.map(\.username), ["bob"])
        XCTAssertEqual(item.milestone, "M1")
        XCTAssertEqual(item.description, "內文")
    }

    func testLenientFields() throws {
        let json = """
        [{"id":5,"number":7,"updated_at":"2026-01-02T03:04:05Z",
          "html_url":"https://github.com/octo/demo/issues/7",
          "repository_url":"https://api.github.com/repos/octo/demo",
          "labels":["bug",{"name":"ui"}],"user":null,"body":null},
         {"id":6,"updated_at":"2026-01-02T03:04:05Z","html_url":"https://github.com/octo/demo/issues/8",
          "repository_url":"https://api.github.com/repos/octo/demo"}]
        """
        let items = try GitHubDecoding.items(from: Data(json.utf8))

        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.projectPath, "octo/demo")
        XCTAssertEqual(item.labels, ["bug", "ui"])
        XCTAssertEqual(item.author, GitLabUser(id: 0, username: "", name: "已刪除的使用者"))
        XCTAssertNil(item.description)
        XCTAssertEqual(item.title, "")
        XCTAssertEqual(item.projectID, 0)
    }

    func testUserMapping() throws {
        let user = try GitHubDecoding.user(from: Data(#"{"id":4,"login":"alice","name":"小明"}"#.utf8))
        XCTAssertEqual(user, GitLabUser(id: 4, username: "alice", name: "小明"))
    }

    func testLinkRelations() {
        let header = #"<https://api.github.com/x?per_page=100&page=2>; rel="next", <https://api.github.com/x?page=3&per_page=100>; rel="last""#
        XCTAssertEqual(GitHubDecoding.linkRelations(header), ["next": 2, "last": 3])
        XCTAssertEqual(GitHubDecoding.linkRelations(nil), [:])
    }

    private func commentsItem() -> GitLabItem {
        GitLabTestFixtures.item(
            iid: 12, source: .gitHub, projectPath: "octo/demo", ref: "demo#12")
    }

    func testCommentsUseLastPageAndBackfill() async throws {
        let lastLink = #"<https://evil.example/repos/octo/demo/issues/12/comments?page=3>; rel="last""#
        let transport = GitHubFakeTransport { url in
            switch query(url, "page") {
            case "3": return response(GitHubJSON.list([
                GitHubJSON.comment(id: 9), GitHubJSON.bot(id: 10), GitHubJSON.comment(id: 11)]))
            case "2": return response(GitHubJSON.list((5...8).map { GitHubJSON.comment(id: $0) }))
            default: return response(GitHubJSON.list([GitHubJSON.comment(id: 1)]), headers: ["link": lastLink])
            }
        }

        let notes = try await client(transport).recentNotes(for: commentsItem())

        XCTAssertEqual(notes.notes.map(\.id), [6, 7, 8, 9, 11])
        XCTAssertTrue(notes.hasMore)
        XCTAssertEqual(transport.urls.count, 3)
        for url in transport.urls {
            XCTAssertEqual(url.host, "api.github.com")
            XCTAssertEqual(url.path, "/repos/octo/demo/issues/12/comments")
            XCTAssertEqual(query(url, "per_page"), "100")
        }
        XCTAssertEqual(transport.urls.compactMap { query($0, "page") }, ["3", "2"])
    }

    func testPostCommentSendsBodyToIssueComments() async throws {
        let transport = GitHubFakeTransport { _ in response("[]") }

        try await client(transport).postComment("第一行\n第二行", on: commentsItem(), to: .newComment)

        let post = try XCTUnwrap(transport.lastPost)
        XCTAssertEqual(post.url.host, "api.github.com")
        XCTAssertTrue(post.url.path.hasSuffix("/repos/octo/demo/issues/12/comments"))
        XCTAssertEqual(post.headers["Authorization"], "Bearer \(token)")
        let json = try JSONSerialization.jsonObject(with: post.json) as? [String: String]
        XCTAssertEqual(json, ["body": "第一行\n第二行"])
    }

    func testPostCommentMapsStatuses() async throws {
        func outcome(status: Int = 201, error: (any Error)? = nil) async -> GitLabError? {
            let transport = GitHubFakeTransport { _ in response("[]") }
            transport.postResponse = response("{}", status: status)
            transport.postError = error
            do {
                try await client(transport).postComment("hi", on: commentsItem(), to: .newComment)
                return nil
            } catch { return error }
        }

        let ok = await outcome()
        let unauthorized = await outcome(status: 401)
        let forbidden = await outcome(status: 403)
        let notFound = await outcome(status: 404)
        let timedOut = await outcome(error: URLError(.timedOut))
        let lost = await outcome(error: URLError(.networkConnectionLost))
        let refused = await outcome(error: URLError(.cannotConnectToHost))
        XCTAssertNil(ok)
        XCTAssertEqual(unauthorized, .unauthorized)
        XCTAssertEqual(forbidden, .forbidden)
        guard case .http(let status, _) = notFound else { return XCTFail("應為 .http") }
        XCTAssertEqual(status, 404)
        XCTAssertEqual(timedOut, .postOutcomeUnknown)
        XCTAssertEqual(lost, .postOutcomeUnknown)
        XCTAssertEqual(refused, .unreachable(host: "api.github.com"))
    }

    func testGitHubNotesAreSingleNoteThreads() async throws {
        let transport = GitHubFakeTransport { _ in
            response(GitHubJSON.list([GitHubJSON.comment(id: 1), GitHubJSON.comment(id: 2)]))
        }

        let notes = try await client(transport).recentNotes(for: commentsItem())

        XCTAssertEqual(notes.threads.count, 2)
        for thread in notes.threads {
            XCTAssertNil(thread.id)
            XCTAssertEqual(thread.notes.count, 1)
            XCTAssertEqual(thread.hiddenReplyCount, 0)
        }
    }

    func testCommentsWithNullUser() async throws {
        let transport = GitHubFakeTransport { _ in
            response(GitHubJSON.list([GitHubJSON.comment(id: 1, user: nil)]))
        }

        let notes = try await client(transport).recentNotes(for: commentsItem())

        XCTAssertEqual(notes.notes.count, 1)
        XCTAssertEqual(notes.notes.first?.author.displayName, "已刪除的使用者")
        XCTAssertFalse(notes.hasMore)
    }

    /// 兩層防護：留言分頁網址一律自己組（`Link` 指向別的 host 也不跟）；
    /// 送出前的檢查函式也直接測。
    func testRefusesNonGitHubHost() async throws {
        let evilLink = #"<https://evil.example/repos/octo/demo/issues/12/comments?page=2>; rel="last""#
        let transport = GitHubFakeTransport { _ in
            response(GitHubJSON.list([GitHubJSON.comment(id: 1)]), headers: ["link": evilLink])
        }
        _ = try await client(transport).recentNotes(for: commentsItem())
        XCTAssertTrue(transport.urls.allSatisfy { $0.host == "api.github.com" })

        for text in ["https://evil.example/user", "http://api.github.com/user", "https://api.github.com.evil.example/user"] {
            XCTAssertThrowsError(try GitHubClient.validate(URL(string: text)!)) {
                XCTAssertEqual($0 as? GitLabError, .redirectedToOtherHost)
            }
        }
        XCTAssertNoThrow(try GitHubClient.validate(URL(string: "https://api.github.com/user")!))
    }

    func testErrorMapping() async {
        let now = Date(timeIntervalSince1970: 1_000)
        func map(_ status: Int, _ headers: [String: String] = [:]) -> GitLabError? {
            GitHubDecoding.error(status: status, headers: headers, now: now)
        }
        XCTAssertEqual(map(401), .unauthorized)
        XCTAssertEqual(
            map(403, ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "5000"]),
            .rateLimited(resetAt: Date(timeIntervalSince1970: 5_000)))
        XCTAssertEqual(map(403, ["retry-after": "60"]), .rateLimited(resetAt: now.addingTimeInterval(60)))
        XCTAssertEqual(map(429), .rateLimited(resetAt: nil))
        XCTAssertEqual(map(403, ["x-github-sso": "required; url=https://github.com/x"]), .ssoRequired)
        XCTAssertEqual(map(403), .forbidden)
        XCTAssertNil(map(500))
        XCTAssertNil(map(200))

        let transport = GitHubFakeTransport { _ in throw URLError(.cannotConnectToHost) }
        do {
            _ = try await client(transport).currentUser()
            XCTFail("應該丟錯")
        } catch {
            XCTAssertEqual(error, .unreachable(host: "api.github.com"))
        }
    }

    func testErrorsDoNotLeakToken() {
        let errors: [GitLabError] = [
            .unauthorized, .forbidden, .ssoRequired, .rateLimited(resetAt: nil),
            .rateLimited(resetAt: Date(timeIntervalSince1970: 5_000)),
            .unreachable(host: "api.github.com"), .redirectedToOtherHost,
            .http(status: 500, path: "/user"), .badFormat, .network(code: 1),
        ]
        for error in errors {
            XCTAssertFalse(error.presentation(for: .gitHub).message.contains(token), "\(error)")
        }
    }

    func testLiveEnvironmentIsGitHub() {
        let environment = GitLabEnvironment.liveGitHub
        XCTAssertEqual(environment.source, .gitHub)
        XCTAssertEqual(environment.apiBaseURL(), GitHubClient.apiBaseURL)
        XCTAssertEqual(environment.webBaseURL(), GitHubClient.webBaseURL)
        XCTAssertTrue(environment.refetchesUserEachRefresh)
    }
}

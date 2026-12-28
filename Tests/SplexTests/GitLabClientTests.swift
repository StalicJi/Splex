import XCTest
@testable import Splex

private final class FakeTransport: GitLabTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URL) throws -> GitLabResponse

    private let handler: Handler
    private let lock = NSLock()
    private var recorded: [(url: URL, token: String)] = []
    private var recordedPost: (url: URL, headers: [String: String], json: Data)?
    /// 測試指定 POST 的回應；沒指定就回 201 空物件。
    var postResponse = GitLabResponse(status: 201, headers: [:], body: Data("{}".utf8))

    init(_ handler: @escaping Handler) { self.handler = handler }

    var requests: [(url: URL, token: String)] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func get(_ url: URL, headers: [String: String]) async throws -> GitLabResponse {
        record(url, headers["PRIVATE-TOKEN"] ?? "")
        return try handler(url)
    }

    var lastPost: (url: URL, headers: [String: String], json: Data)? { lock.withLock { recordedPost } }

    func post(_ url: URL, headers: [String: String], json: Data) async throws -> GitLabResponse {
        lock.withLock { recordedPost = (url, headers, json) }
        return postResponse
    }

    private func record(_ url: URL, _ token: String) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append((url, token))
    }
}

private struct ThrowingPostTransport: GitLabTransport {
    func get(_ url: URL, headers: [String: String]) async throws -> GitLabResponse { throw URLError(.badServerResponse) }
    func post(_ url: URL, headers: [String: String], json: Data) async throws -> GitLabResponse { throw URLError(.timedOut) }
}

private enum Fixture {
    static func ok(_ json: String, headers: [String: String] = [:]) -> GitLabResponse {
        GitLabResponse(status: 200, headers: headers, body: Data(json.utf8))
    }

    static func issueJSON(id: Int, iid: Int = 1) -> String {
        """
        {"id":\(id),"iid":\(iid),"project_id":42,"title":"t","web_url":"http://gitlab.internal/g/p/-/issues/\(iid)",
        "updated_at":"2026-01-01T00:00:00Z","author":{"id":1,"username":"alice"},"assignees":[],"labels":[]}
        """
    }

    static func noteJSON(id: Int, system: Bool, day: Int) -> String {
        """
        {"id":\(id),"body":"n\(id)","system":\(system),"created_at":"2026-01-\(String(format: "%02d", day))T00:00:00Z",
        "author":{"id":1,"username":"alice"}}
        """
    }
}

private func projectQuery(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
}

final class GitLabClientTests: XCTestCase {
    private let token = "test-token-not-real"
    private let base = URL(string: "http://gitlab.internal")!

    private func client(base: URL? = nil, _ handler: @escaping FakeTransport.Handler) -> (GitLabClient, FakeTransport) {
        let transport = FakeTransport(handler)
        return (GitLabClient(baseURL: base ?? self.base, token: token, transport: transport), transport)
    }

    func testTokenOnlyInHeader() async throws {
        let (client, transport) = client { _ in Fixture.ok(#"{"id":1,"username":"alice"}"#) }
        _ = try await client.currentUser()
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertFalse(request.url.absoluteString.contains(token))
        XCTAssertEqual(request.token, token)
        XCTAssertEqual(request.url.absoluteString, "http://gitlab.internal/api/v4/user")
    }

    func testOpenItemsQueriesBothScopesAndDeduplicates() async throws {
        let (client, transport) = client { url in
            let query = url.query ?? ""
            let json = query.contains("assigned_to_me") ? "[\(Fixture.issueJSON(id: 1)),\(Fixture.issueJSON(id: 2))]"
                : "[\(Fixture.issueJSON(id: 2)),\(Fixture.issueJSON(id: 3))]"
            return Fixture.ok(json)
        }
        let list = try await client.openItems()
        XCTAssertEqual(list.items.map(\.id), [1, 2, 3])
        let openQueries = transport.requests.map { $0.url.query }.filter { $0?.contains("state=opened") == true }
        XCTAssertEqual(openQueries, [
            "scope=assigned_to_me&state=opened&per_page=100&order_by=updated_at&sort=desc",
            "scope=created_by_me&state=opened&per_page=100&order_by=updated_at&sort=desc",
        ])
    }

    func testFetchesRecentlyClosedItems() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-13T00:00:00Z"))
        @Sendable func closed(id: Int, closedAt: String?, comments: Int = 0) -> String {
            let closedField = closedAt.map { #""closed_at":"\#($0)","# } ?? ""
            return """
            {"id":\(id),"iid":\(id),"project_id":42,"title":"t","state":"closed",\(closedField)"user_notes_count":\(comments),
            "web_url":"http://gitlab.internal/g/p/-/issues/\(id)","updated_at":"2026-01-01T00:00:00Z",
            "author":{"id":1,"username":"alice"},"assignees":[],"labels":[]}
            """
        }
        let transport = FakeTransport { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let state = query.first { $0.name == "state" }?.value
            guard state == "closed" else { return Fixture.ok("[\(Fixture.issueJSON(id: 1))]") }
            return Fixture.ok("[\(closed(id: 2, closedAt: "2026-11-01T08:00:00Z", comments: 4)),"
                + "\(closed(id: 3, closedAt: "2026-10-01T08:00:00Z")),\(closed(id: 4, closedAt: nil))]")
        }
        let client = GitLabClient(baseURL: base, token: token, transport: transport, now: { now })

        let list = try await client.openItems()

        let queries = transport.requests.map { request in
            Dictionary(
                uniqueKeysWithValues: (URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                    .map { ($0.name, $0.value ?? "") })
        }
        XCTAssertEqual(queries.map { $0["scope"] }, ["assigned_to_me", "assigned_to_me", "created_by_me", "created_by_me"])
        XCTAssertEqual(queries.map { $0["state"] }, ["opened", "closed", "opened", "closed"])
        for closedQuery in queries.filter({ $0["state"] == "closed" }) {
            XCTAssertEqual(closedQuery["updated_after"], "2026-10-14T00:00:00Z")
            XCTAssertEqual(closedQuery["order_by"], "updated_at")
            XCTAssertEqual(closedQuery["sort"], "desc")
            XCTAssertEqual(closedQuery["per_page"], "100")
        }
        XCTAssertEqual(list.items.map(\.id), [1, 2], "超過 30 天與沒有 closed_at 的已關閉單被丟掉，依 id 去重")
        XCTAssertEqual(list.items.map(\.isClosed), [false, true])
        XCTAssertEqual(list.items[1].closedAt, ISO8601DateFormatter().date(from: "2026-11-01T08:00:00Z"))
        XCTAssertEqual(list.items[1].commentCount, 4)
        XCTAssertNil(list.items[0].closedAt)
        XCTAssertEqual(list.items[0].commentCount, 0, "缺 user_notes_count 當 0")
    }

    func testTruncationNeedsIntegerNextPage() async throws {
        for (header, expected) in [("2", true), ("", false), (" 3 ", true), ("abc", false)] {
            let (client, _) = client { _ in Fixture.ok("[]", headers: ["x-next-page": header]) }
            let truncated = try await client.openItems().isTruncated
            XCTAssertEqual(truncated, expected, "header: \(header)")
        }
        let (missing, _) = client { _ in Fixture.ok("[]") }
        let truncated = try await missing.openItems().isTruncated
        XCTAssertFalse(truncated)
    }

    func testListRequestsSortByUpdatedAt() async throws {
        let (client, transport) = client { _ in Fixture.ok("[]") }
        _ = try await client.openItems()
        XCTAssertEqual(transport.requests.count, 4)
        for request in transport.requests {
            let query = request.url.query ?? ""
            XCTAssertTrue(query.contains("order_by=updated_at"), query)
            XCTAssertTrue(query.contains("sort=desc"), query)
        }
    }

    func testSendsOnlyPrivateTokenHeader() async throws {
        let fake = GitLabFakeTransport()
        fake.set("issues", .respond("[]"))
        let client = GitLabClient(baseURL: base, token: token, transport: fake)
        _ = try await client.openItems()
        XCTAssertEqual(fake.lastHeaders("issues"), ["PRIVATE-TOKEN": "test-token-not-real"])
        XCTAssertNotNil(fake.lastURL("issues"))
    }

    func testPathPrefixIsKept() async throws {
        let (client, transport) = client(base: URL(string: "http://10.0.0.5/gitlab")!) { _ in Fixture.ok("[]") }
        _ = try await client.openItems()
        XCTAssertEqual(
            transport.requests.first?.url.absoluteString,
            "http://10.0.0.5/gitlab/api/v4/issues?scope=assigned_to_me&state=opened&per_page=100&order_by=updated_at&sort=desc")
    }

    func testProjectIssuesEncodesProjectAsOneSegmentAndKeepsBasePrefix() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-13T00:00:00Z"))
        let baseURL = try XCTUnwrap(URL(string: "https://gitlab.internal/gitlab"))
        let transport = FakeTransport { _ in Fixture.ok("[]") }
        let provider: any IssueProvider = GitLabClient(baseURL: baseURL, token: token, transport: transport, now: { now })

        _ = try await provider.projectItems(projectPath: "group/sub?group/repo # %2F")

        XCTAssertEqual(transport.requests.count, 2)
        for (request, state) in zip(transport.requests, ["opened", "closed"]) {
            let parts = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(parts.scheme, "https")
            XCTAssertEqual(parts.host, "gitlab.internal")
            XCTAssertEqual(parts.percentEncodedPath, "/gitlab/api/v4/projects/group%2Fsub%3Fgroup%2Frepo%20%23%20%252F/issues")
            XCTAssertNil(parts.fragment)
            var expected = ["scope": "all", "state": state, "order_by": "updated_at", "sort": "desc",
                            "per_page": "100", "page": "1"]
            if state == "closed" { expected["updated_after"] = "2026-10-14T00:00:00Z" }
            XCTAssertEqual(projectQuery(request.url), expected)
        }
    }

    func testProjectIssuesRejectsInvalidPathBeforeSendingRequests() async throws {
        let (client, transport) = client { _ in Fixture.ok("[]") }

        for path in ["", "/group/project", "group/project/", "group//project", "group/./project", "group/../project"] {
            do {
                _ = try await client.projectItems(projectPath: path)
                XCTFail("應拒絕專案路徑 \(path)")
            } catch {
                XCTAssertEqual(error, .badFormat, path)
            }
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testProjectIssuesFollowsEitherPaginationHeaderAndStopsAtExactLastPage() async throws {
        let (client, transport) = client { url in
            let parameters = projectQuery(url)
            let page = try XCTUnwrap(parameters["page"].flatMap(Int.init))
            let headers: [String: String]
            if page >= 5 {
                headers = ["x-next-page": "", "link": #"<https://gitlab.internal/issues?page=1>; rel="first""#]
            } else if parameters["state"] == "opened" {
                headers = ["x-next-page": " \(page + 10) "]
            } else {
                headers = ["link": #"<https://other.example/issues?cursor=second>; rel="next""#]
            }
            return Fixture.ok("[\(Fixture.issueJSON(id: page))]", headers: headers)
        }

        let list = try await client.projectItems(projectPath: "group/subgroup/project")

        XCTAssertEqual(Set(list.items.map(\.id)), [1, 2, 3, 4, 5])
        XCTAssertEqual(list.items.count, 5)
        XCTAssertFalse(list.isTruncated)
        let urls = transport.requests.map(\.url)
        XCTAssertEqual(urls.compactMap { projectQuery($0)["page"] }, ["1", "2", "3", "4", "5", "1", "2", "3", "4", "5"])
        XCTAssertTrue(urls.allSatisfy {
            $0.host == "gitlab.internal"
                && URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedPath
                    == "/api/v4/projects/group%2Fsubgroup%2Fproject/issues"
        })
    }

    func testProjectIssuesStopsOnSecondPageErrorWithoutReturningPartialList() async throws {
        let errors: [GitLabError] = [.forbidden, .unreachable(host: "gitlab.internal")]
        for expected in errors {
            let (client, transport) = client { url in
                if projectQuery(url)["page"] == "1" {
                    return Fixture.ok("[\(Fixture.issueJSON(id: 1))]", headers: ["x-next-page": "2"])
                }
                if expected == .forbidden {
                    return GitLabResponse(status: 403, headers: [:], body: Data())
                }
                throw URLError(.timedOut)
            }

            do {
                _ = try await client.projectItems(projectPath: "group/project")
                XCTFail("第 2 頁失敗應回報錯誤")
            } catch {
                XCTAssertEqual(error, expected)
            }
            XCTAssertEqual(transport.requests.map { projectQuery($0.url)["page"] }, ["1", "2"])
            XCTAssertEqual(transport.requests.map { projectQuery($0.url)["state"] }, ["opened", "opened"])
        }
    }

    func testProjectIssuesCancellationAfterFirstPagePreventsFurtherRequests() async throws {
        let (client, transport) = client { url in
            let page = projectQuery(url)["page"]
            if page == "1" { withUnsafeCurrentTask { $0?.cancel() } }
            return Fixture.ok("[\(Fixture.issueJSON(id: 1))]", headers: ["x-next-page": page == "1" ? "2" : ""])
        }
        let task = Task { try await client.projectItems(projectPath: "group/project") }

        do {
            _ = try await task.value
            XCTFail("取消後應回報錯誤")
        } catch {
            XCTAssertEqual(error as? GitLabError, .cancelled)
        }
        XCTAssertEqual(transport.requests.map { projectQuery($0.url)["page"] }, ["1"])
    }

    private func sampleItem() throws -> GitLabItem {
        try XCTUnwrap(GitLabDecoding.items(from: Data("[\(Fixture.issueJSON(id: 9, iid: 7))]".utf8), baseURL: base).first)
    }

    private static func discussionsPage(_ threads: [String]) -> String { "[" + threads.joined(separator: ",") + "]" }

    private static func humanThread(_ id: String, day: Int) -> String {
        GitLabJSON.thread(id: id, notes: [GitLabJSON.note(id: day, body: "n\(day)", created: "2026-01-\(String(format: "%02d", day))T00:00:00Z")])
    }

    func testDiscussionsFollowNextPageUpToFivePages() async throws {
        let (client, transport) = client { url in
            let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "page" }?.value.flatMap(Int.init) ?? 1
            return Fixture.ok(
                Self.discussionsPage([Self.humanThread("t\(page)", day: page)]),
                headers: ["x-next-page": String(page + 1)])
        }
        let result = try await client.recentNotes(for: try sampleItem())
        XCTAssertEqual(transport.requests.count, 5)
        XCTAssertTrue(transport.requests.allSatisfy { $0.url.query?.contains("per_page=100") == true })
        XCTAssertFalse(transport.requests.contains { $0.url.query?.contains("page=6") == true })
        XCTAssertEqual(result.threads.count, 5)
        XCTAssertTrue(result.hasMore)
        XCTAssertEqual(
            transport.requests.first?.url.absoluteString,
            "http://gitlab.internal/api/v4/projects/42/issues/7/discussions?per_page=100")
    }

    func testDiscussionsStopWhenNoNextPage() async throws {
        let (client, transport) = client { _ in
            Fixture.ok(Self.discussionsPage([Self.humanThread("a", day: 1)]), headers: ["x-next-page": ""])
        }
        let result = try await client.recentNotes(for: try sampleItem())
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertFalse(result.hasMore)
    }

    func testSystemNotesAndSystemOnlyThreadsAreDropped() async throws {
        let mixed = GitLabJSON.thread(id: "mixed", notes: [
            GitLabJSON.note(id: 1, body: "人", created: "2026-01-01T00:00:00Z"),
            GitLabJSON.note(id: 2, body: "系統", system: true, created: "2026-01-02T00:00:00Z"),
        ])
        let systemOnly = GitLabJSON.thread(id: "sys", notes: [GitLabJSON.note(id: 3, body: "改標籤", system: true)])
        let (client, _) = client { _ in Fixture.ok(Self.discussionsPage([mixed, systemOnly])) }
        let result = try await client.recentNotes(for: try sampleItem())
        XCTAssertEqual(result.threads.map(\.id), ["mixed"])
        XCTAssertEqual(result.notes.map(\.id), [1])
        XCTAssertFalse(result.hasMore)
    }

    func testPicksFiveMostRecentlyActiveThreads() async throws {
        func at(_ day: Int) -> String { "2026-01-\(String(format: "%02d", day))T00:00:00Z" }
        // 刻意打亂 API 順序：舊討論串有新回覆要排第一；最後一則是系統留言的不能因此往前。
        let revived = GitLabJSON.thread(id: "revived", notes: [
            GitLabJSON.note(id: 1, body: "開頭", created: at(1)),
            GitLabJSON.note(id: 2, body: "新回覆", created: at(20)),
        ])
        let systemLast = GitLabJSON.thread(id: "systemLast", notes: [
            GitLabJSON.note(id: 3, body: "人", created: at(2)),
            GitLabJSON.note(id: 4, body: "改標籤", system: true, created: at(30)),
        ])
        let threads = [
            Self.humanThread("t10", day: 10), systemLast, Self.humanThread("t6", day: 6), revived,
            Self.humanThread("t12", day: 12), Self.humanThread("t8", day: 8), Self.humanThread("t9", day: 9),
        ]
        let (client, _) = client { _ in Fixture.ok(Self.discussionsPage(threads)) }
        let result = try await client.recentNotes(for: try sampleItem())
        XCTAssertEqual(result.threads.map(\.id), ["revived", "t12", "t10", "t9", "t8"])
        XCTAssertTrue(result.hasMore)
    }

    func testLongThreadShowsOpeningNoteAndLastFiveReplies() async throws {
        let notes = (1...9).map {
            GitLabJSON.note(id: $0, body: "n\($0)", created: "2026-01-\(String(format: "%02d", $0))T00:00:00Z")
        }
        let (client, _) = client { _ in Fixture.ok(Self.discussionsPage([GitLabJSON.thread(id: "abc", notes: notes)])) }
        let result = try await client.recentNotes(for: try sampleItem())
        let thread = try XCTUnwrap(result.threads.first)
        XCTAssertEqual(thread.id, "abc")
        XCTAssertEqual(thread.notes.map(\.id), [1, 5, 6, 7, 8, 9])
        XCTAssertEqual(thread.hiddenReplyCount, 3)
    }

    func testPostNewCommentAndReply() async throws {
        let (client, transport) = client { _ in Fixture.ok("[]") }
        try await client.postComment("嗨", on: try sampleItem(), to: .newComment)
        XCTAssertEqual(transport.lastPost?.url.absoluteString, "http://gitlab.internal/api/v4/projects/42/issues/7/notes")
        XCTAssertEqual(transport.lastPost?.headers["PRIVATE-TOKEN"], token)
        try await client.postComment("嗨", on: try sampleItem(), to: .thread("abc"))
        XCTAssertEqual(
            transport.lastPost?.url.absoluteString,
            "http://gitlab.internal/api/v4/projects/42/issues/7/discussions/abc/notes")
    }

    func testPostErrorMapping() async throws {
        for (status, expected) in [
            (401, GitLabError.unauthorized), (403, .forbidden),
            (404, .http(status: 404, path: "/api/v4/projects/42/issues/7/notes")),
        ] {
            let (client, transport) = client { _ in Fixture.ok("[]") }
            transport.postResponse = GitLabResponse(status: status, headers: [:], body: Data())
            do {
                try await client.postComment("x", on: try sampleItem(), to: .newComment)
                XCTFail("應該丟錯")
            } catch let error as GitLabError { XCTAssertEqual(error, expected) }
        }
    }

    func testPostTimeoutIsOutcomeUnknown() async throws {
        let failing = GitLabClient(baseURL: base, token: token, transport: ThrowingPostTransport())
        do {
            try await failing.postComment("x", on: try sampleItem(), to: .newComment)
            XCTFail("應該丟錯")
        } catch let error as GitLabError { XCTAssertEqual(error, .postOutcomeUnknown) }
    }

    func testPostBodyIsExactJSON() async throws {
        let text = "他說 \"好\"\\n下一行 😀\n第三行"
        let (client, transport) = client { _ in Fixture.ok("[]") }
        try await client.postComment(text, on: try sampleItem(), to: .newComment)
        let json = try XCTUnwrap(transport.lastPost?.json)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: String])
        XCTAssertEqual(decoded["body"], text)
    }

    func testStatusMapping() async {
        for (status, expected) in [
            (401, GitLabError.unauthorized),
            (403, .forbidden),
            (503, .http(status: 503, path: "/api/v4/issues")),
        ] {
            let (client, _) = client { _ in GitLabResponse(status: status, headers: [:], body: Data()) }
            do {
                _ = try await client.openItems()
                XCTFail("應該丟錯")
            } catch {
                XCTAssertEqual(error, expected)
                XCTAssertFalse(error.message.contains(token))
            }
        }
    }

    func testURLErrorMapping() {
        let host = "gitlab.internal"
        let unreachable: [URLError.Code] = [
            .timedOut, .cannotConnectToHost, .cannotFindHost,
            .notConnectedToInternet, .networkConnectionLost, .dnsLookupFailed,
        ]
        for code in unreachable {
            XCTAssertEqual(GitLabClient.mapError(URLError(code), host: host), .unreachable(host: host))
        }
        XCTAssertEqual(
            GitLabClient.mapError(URLError(.appTransportSecurityRequiresSecureConnection), host: host),
            .insecureHTTPBlocked)
        XCTAssertEqual(GitLabClient.mapError(URLError(.cancelled), host: host), .cancelled)
        XCTAssertEqual(GitLabClient.mapError(CancellationError(), host: host), .cancelled)
        XCTAssertEqual(GitLabClient.mapError(URLError(.badServerResponse), host: host), .network(code: -1011))
        XCTAssertEqual(
            GitLabClient.mapError(GitLabError.redirectedToOtherHost, host: host), .redirectedToOtherHost)
    }

    func testTransportErrorsAreMappedByClient() async {
        let (client, _) = client { _ in throw URLError(.cannotConnectToHost) }
        do {
            _ = try await client.currentUser()
            XCTFail("應該丟錯")
        } catch {
            XCTAssertEqual(error, .unreachable(host: "gitlab.internal"))
        }
    }

    func testBadJSONIsBadFormat() async {
        let (client, _) = client { _ in Fixture.ok("not json") }
        do {
            _ = try await client.openItems()
            XCTFail("應該丟錯")
        } catch {
            XCTAssertEqual(error, .badFormat)
        }
    }

    func testRedirectToOtherHostIsRefused() throws {
        let transport = URLSessionGitLabTransport()
        let original = URLRequest(url: URL(string: "http://gitlab.internal/api/v4/user")!)
        let task = URLSession(configuration: .ephemeral).dataTask(with: original)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: original.url!, statusCode: 302, httpVersion: nil, headerFields: nil))

        var refused: URLRequest?? = .none
        transport.urlSession(.shared, task: task, willPerformHTTPRedirection: response,
                             newRequest: URLRequest(url: URL(string: "http://other.example/x")!)) { refused = .some($0) }
        XCTAssertEqual(refused, .some(nil))

        let sameHost = URLRequest(url: URL(string: "http://gitlab.internal/login")!)
        var followed: URLRequest?? = .none
        transport.urlSession(.shared, task: task, willPerformHTTPRedirection: response,
                             newRequest: sameHost) { followed = .some($0) }
        XCTAssertEqual(followed, .some(sameHost))
    }

    private func redirectResult(from original: String, to target: String) throws -> URLRequest? {
        let transport = URLSessionGitLabTransport()
        let originalRequest = URLRequest(url: URL(string: original)!)
        let task = URLSession(configuration: .ephemeral).dataTask(with: originalRequest)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: originalRequest.url!, statusCode: 302, httpVersion: nil, headerFields: nil))
        var result: URLRequest?? = .none
        transport.urlSession(.shared, task: task, willPerformHTTPRedirection: response,
                             newRequest: URLRequest(url: URL(string: target)!)) { result = .some($0) }
        return try XCTUnwrap(result)
    }

    func testRedirectRefusesSchemeAndPortChanges() throws {
        XCTAssertNil(try redirectResult(from: "https://gitlab.internal/a", to: "http://gitlab.internal/a"), "https 不能降到 http")
        XCTAssertNil(try redirectResult(from: "http://gitlab.internal/a", to: "https://gitlab.internal/a"), "scheme 不同")
        XCTAssertNil(try redirectResult(from: "https://gitlab.internal/a", to: "https://gitlab.internal:8443/a"), "埠不同")
    }

    func testRedirectAllowsSameOriginIgnoringHostCaseAndDefaultPort() throws {
        XCTAssertNotNil(try redirectResult(from: "https://gitlab.internal/a", to: "https://GitLab.Internal/login"), "主機大小寫不同")
        XCTAssertNotNil(try redirectResult(from: "https://gitlab.internal/a", to: "https://gitlab.internal:443/login"), "預設埠視為相同")
        XCTAssertNotNil(try redirectResult(from: "http://gitlab.internal:80/a", to: "http://gitlab.internal/b"))
    }

    func testGETRedirectRestoresAuthorizationAndMissingQuery() throws {
        let original = projectListRedirectRequest()
        let target = URLRequest(url: URL(string: "https://api.github.com/repositories/77/issues")!)

        let result = try XCTUnwrap(projectRedirectResult(from: original, to: target))

        XCTAssertEqual(result.value(forHTTPHeaderField: "Authorization"), original.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(result.url?.absoluteString,
                       "https://api.github.com/repositories/77/issues?state=closed&sort=updated&page=3&since=2026-10-14T00%3A00%3A00Z")
    }

    func testGETRedirectPreservesExplicitQuery() throws {
        let original = projectListRedirectRequest()
        let target = URLRequest(url: URL(string: "https://api.github.com/repositories/77/issues?page=4&cursor=a%2Fb")!)

        let result = try XCTUnwrap(projectRedirectResult(from: original, to: target))

        XCTAssertEqual(result.value(forHTTPHeaderField: "Authorization"), original.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(result.url, target.url)
    }

    func testPOSTRedirectLeavesProposedRequestUntouched() throws {
        var original = projectListRedirectRequest()
        original.httpMethod = "POST"
        let target = URLRequest(url: URL(string: "https://api.github.com/repositories/77/issues/12/comments")!)

        XCTAssertEqual(try projectRedirectResult(from: original, to: target), target)
    }

    private func projectListRedirectRequest() -> URLRequest {
        var request = URLRequest(url: URL(
            string: "https://api.github.com/repos/octo/demo/issues?state=closed&sort=updated&page=3&since=2026-10-14T00%3A00%3A00Z")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func projectRedirectResult(from original: URLRequest, to proposed: URLRequest) throws -> URLRequest? {
        let transport = URLSessionGitLabTransport()
        let session = URLSession(configuration: .ephemeral)
        defer {
            transport.invalidate()
            session.invalidateAndCancel()
        }
        let task = session.dataTask(with: original)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(original.url), statusCode: 302, httpVersion: nil, headerFields: nil))
        var result: URLRequest?? = .none
        transport.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: proposed) {
            result = .some($0)
        }
        return try XCTUnwrap(result)
    }
}

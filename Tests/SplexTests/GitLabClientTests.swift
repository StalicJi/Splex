import XCTest
@testable import Splex

private final class FakeTransport: GitLabTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URL) throws -> GitLabResponse

    private let handler: Handler
    private let lock = NSLock()
    private var recorded: [(url: URL, token: String)] = []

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

    private func record(_ url: URL, _ token: String) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append((url, token))
    }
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

final class GitLabClientTests: XCTestCase {
    private let token = "test-token-not-real"
    private let base = URL(string: "http://gitlab.internal")!

    private func client(base: URL? = nil, _ handler: @escaping FakeTransport.Handler) -> (GitLabClient, FakeTransport) {
        let transport = FakeTransport(handler)
        return (GitLabClient(baseURL: base ?? self.base, token: token, transport: transport), transport)
    }

    func testMergeRequestsEncodesSubgroupPathOnce() async throws {
        let (client, transport) = client { _ in Fixture.ok("[]") }
        _ = try await client.mergeRequests(projectPath: "group/sub/project", sourceBranch: "splex/task-1")
        let url = try XCTUnwrap(transport.requests.first?.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertTrue(components.percentEncodedPath.contains("projects/group%2Fsub%2Fproject/merge_requests"))
        XCTAssertFalse(url.absoluteString.contains("%252F"))
        let query = try XCTUnwrap(components.queryItems)
        XCTAssertEqual(query.first { $0.name == "source_branch" }?.value, "splex/task-1")
        XCTAssertEqual(query.first { $0.name == "state" }?.value, "all")
        XCTAssertEqual(transport.requests.first?.token, token)
    }

    func testMergeRequestsKeepsBaseURLPrefix() async throws {
        let (client, transport) = client(base: URL(string: "http://gitlab.internal/gitlab")!) { _ in Fixture.ok("[]") }
        _ = try await client.mergeRequests(projectPath: "g/p", sourceBranch: "b")
        let url = try XCTUnwrap(transport.requests.first?.url)
        XCTAssertTrue(url.absoluteString.hasPrefix("http://gitlab.internal/gitlab/api/v4/projects/g%2Fp/merge_requests"))
    }

    func testMergeRequestsDecodesSha() async throws {
        let json = #"[{"iid":3,"state":"merged","sha":"abc123"},{"iid":4,"state":"opened","sha":null}]"#
        let (client, _) = client { _ in Fixture.ok(json) }
        let result = try await client.mergeRequests(projectPath: "g/p", sourceBranch: "b")
        XCTAssertEqual(result, [
            GitLabMergeRequestState(iid: 3, state: "merged", sha: "abc123"),
            GitLabMergeRequestState(iid: 4, state: "opened", sha: nil),
        ])
    }

    func testMergeRequestsMapsHTTPError() async {
        let (client, _) = client { _ in GitLabResponse(status: 404, headers: [:], body: Data()) }
        do {
            _ = try await client.mergeRequests(projectPath: "g/p", sourceBranch: "b")
            XCTFail("應該丟錯")
        } catch {
            guard case .http(let status, _) = error else { return XCTFail("錯誤種類不對：\(error)") }
            XCTAssertEqual(status, 404)
        }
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

    private func sampleItem() throws -> GitLabItem {
        try XCTUnwrap(GitLabDecoding.items(from: Data("[\(Fixture.issueJSON(id: 9, iid: 7))]".utf8), baseURL: base).first)
    }

    func testRecentNotesFiltersSystemAndKeepsFiveOldestFirst() async throws {
        // desc：最新在前。8 則人寫（day 20...13）穿插 3 則系統。
        var notes: [String] = []
        for index in 0..<8 {
            notes.append(Fixture.noteJSON(id: 100 + index, system: false, day: 20 - index))
            if index < 3 { notes.append(Fixture.noteJSON(id: 200 + index, system: true, day: 20 - index)) }
        }
        let body = "[\(notes.joined(separator: ","))]"
        let (client, transport) = client { _ in Fixture.ok(body) }
        let result = try await client.recentNotes(for: try sampleItem())
        XCTAssertEqual(result.notes.map(\.id), [104, 103, 102, 101, 100])
        XCTAssertTrue(result.hasMore)
        XCTAssertEqual(
            transport.requests.first?.url.absoluteString,
            "http://gitlab.internal/api/v4/projects/42/issues/7/notes?sort=desc&order_by=created_at&per_page=100")
    }

    func testNotesHasMoreWhenAllSystem() async throws {
        let (client, _) = client { _ in
            Fixture.ok("[\(Fixture.noteJSON(id: 1, system: true, day: 1))]", headers: ["x-next-page": "2"])
        }
        let result = try await client.recentNotes(for: try sampleItem())
        XCTAssertEqual(result.notes, [])
        XCTAssertTrue(result.hasMore)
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
}

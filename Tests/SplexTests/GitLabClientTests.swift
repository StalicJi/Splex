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
        XCTAssertEqual(transport.requests.map { $0.url.query }, [
            "scope=assigned_to_me&state=opened&per_page=100&order_by=updated_at&sort=desc",
            "scope=created_by_me&state=opened&per_page=100&order_by=updated_at&sort=desc",
        ])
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
        XCTAssertEqual(transport.requests.count, 2)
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

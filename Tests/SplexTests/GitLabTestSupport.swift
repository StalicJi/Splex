import Foundation
@testable import Splex

enum GitLabTestFixtures {
    static let alice = GitLabUser(id: 1, username: "alice", name: "小明")
    static let bob = GitLabUser(id: 2, username: "bob", name: "小華")

    static func item(
        id: Int = 1,
        iid: Int = 65,
        projectID: Int = 42,
        source: IssueSource = .gitLab,
        projectPath: String = "group/web",
        ref: String = "web#65",
        kind: GitLabItemKind = .task,
        title: String = "標題",
        description: String? = nil,
        author: GitLabUser = alice,
        assignees: [GitLabUser] = [],
        updatedAt: Date = Date(timeIntervalSince1970: 1_000),
        isClosed: Bool = false,
        closedAt: Date? = nil,
        commentCount: Int = 0,
        labels: [String] = []
    ) -> GitLabItem {
        GitLabItem(
            id: id, source: source, iid: iid, projectID: projectID, projectPath: projectPath,
            projectURL: URL(string: "http://gitlab.internal/group/web"), ref: ref, kind: kind, title: title,
            description: description,
            webURL: "http://gitlab.internal/group/web/-/work_items/\(iid)",
            author: author, assignees: assignees, labels: labels, milestone: nil,
            dueDate: nil, updatedAt: updatedAt,
            isClosed: isClosed, closedAt: closedAt, commentCount: commentCount
        )
    }
}

struct GitLabFakeTokenReader: GitLabTokenReading {
    let counter: GitLabCallCounter
    func read() async throws(GitLabError) -> String {
        counter.increment()
        return "test-token-not-real"
    }
}

/// 記下 `makeProvider` 收到的 API 網址，確認 board 用的是環境給的 provider。
final class GitLabURLRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URL] = []
    func record(_ url: URL) { lock.lock(); recorded.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return recorded }
}

final class GitLabCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

/// 依路徑分流的假傳輸層；設成 hold 的路徑會停住，直到測試呼叫 `release`。
final class GitLabFakeTransport: GitLabTransport, @unchecked Sendable {
    enum Rule {
        case respond(String)
        case respondWithHeaders(String, [String: String])
        case status(Int)
        case fail(any Error)
        case hold
    }

    private let lock = NSLock()
    private var rules: [String: Rule] = [:]
    private var held: [(key: String, continuation: CheckedContinuation<GitLabResponse, any Error>)] = []
    private var counts: [String: Int] = [:]
    private var headersByKey: [String: [String: String]] = [:]
    private var urlsByKey: [String: URL] = [:]
    private var postsByKey: [String: (url: URL, headers: [String: String], json: Data)] = [:]
    private var postCounts: [String: Int] = [:]

    func lastPost(_ key: String) -> (url: URL, headers: [String: String], json: Data)? {
        lock.lock(); defer { lock.unlock() }
        return postsByKey[key]
    }

    func postCount(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return postCounts[key, default: 0]
    }

    func lastHeaders(_ key: String) -> [String: String]? {
        lock.lock(); defer { lock.unlock() }
        return headersByKey[key]
    }

    func lastURL(_ key: String) -> URL? {
        lock.lock(); defer { lock.unlock() }
        return urlsByKey[key]
    }

    func set(_ key: String, _ rule: Rule) {
        lock.lock(); rules[key] = rule; lock.unlock()
    }

    func requestCount(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return counts[key, default: 0]
    }

    func heldCount(_ key: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return held.filter { $0.key == key }.count
    }

    func release(_ key: String, json: String, status: Int = 200, headers: [String: String] = [:]) {
        lock.lock()
        // 清單的兩個 scope 是接連送出的：放行第一個後，第二個直接照同樣內容回應。
        rules[key] = status == 200 ? .respond(json) : .status(status)
        let released = held.filter { $0.key == key }
        held.removeAll { $0.key == key }
        lock.unlock()
        for entry in released {
            entry.continuation.resume(returning: GitLabResponse(status: status, headers: headers, body: Data(json.utf8)))
        }
    }

    static func key(for url: URL) -> String {
        let path = url.path
        if path.hasSuffix("/user") { return "user" }
        if path.hasSuffix("/issues") {
            let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? path
            for prefix in ["/projects/", "/repos/"] {
                if let start = encoded.range(of: prefix)?.upperBound {
                    let project = String(encoded[start...].dropLast("/issues".count))
                    return "project-issues/\(project.removingPercentEncoding ?? project)"
                }
            }
            return "issues"
        }
        if path.hasSuffix("/discussions") {
            let parts = path.split(separator: "/")
            return "discussions/\(parts[parts.count - 2])"
        }
        if path.hasSuffix("/notes"), path.contains("/discussions/") {
            let parts = path.split(separator: "/")
            return "discussions/\(parts[parts.count - 4])/\(parts[parts.count - 2])/notes"
        }
        if path.hasSuffix("/notes") {
            let parts = path.split(separator: "/")
            return "notes/\(parts[parts.count - 2])"
        }
        return path
    }

    static func response(_ json: String, status: Int = 200) -> GitLabResponse {
        GitLabResponse(status: status, headers: [:], body: Data(json.utf8))
    }

    private func registerRequest(_ key: String, url: URL, headers: [String: String]) -> Rule? {
        lock.lock(); defer { lock.unlock() }
        counts[key, default: 0] += 1
        headersByKey[key] = headers
        urlsByKey[key] = url
        return rules[key]
    }

    private func hold(_ key: String, _ continuation: CheckedContinuation<GitLabResponse, any Error>) {
        lock.lock(); defer { lock.unlock() }
        held.append((key, continuation))
    }

    func get(_ url: URL, headers: [String: String]) async throws -> GitLabResponse {
        let key = Self.key(for: url)
        return try await answer(key, rule: registerRequest(key, url: url, headers: headers))
    }

    /// POST 與 GET 共用同一張規則表與 key 規則。
    func post(_ url: URL, headers: [String: String], json: Data) async throws -> GitLabResponse {
        let key = Self.key(for: url)
        return try await answer(key, rule: registerPost(key, url: url, headers: headers, json: json))
    }

    private func registerPost(_ key: String, url: URL, headers: [String: String], json: Data) -> Rule? {
        lock.lock(); defer { lock.unlock() }
        postCounts[key, default: 0] += 1
        postsByKey[key] = (url, headers, json)
        return rules[key]
    }

    private func answer(_ key: String, rule: Rule?) async throws -> GitLabResponse {
        switch rule {
        case .respond(let json): return Self.response(json)
        case .respondWithHeaders(let json, let headers):
            return GitLabResponse(status: 200, headers: headers, body: Data(json.utf8))
        case .status(let code): return Self.response("{}", status: code)
        case .fail(let error): throw error
        case .hold:
            return try await withCheckedThrowingContinuation { continuation in
                hold(key, continuation)
            }
        case nil: throw URLError(.badServerResponse)
        }
    }
}

enum GitLabJSON {
    static let user = #"{"id":9,"username":"me","name":"我"}"#

    static func user(id: Int) -> String {
        #"{"id":\#(id),"username":"u\#(id)","name":"使用者\#(id)"}"#
    }

    static func issue(
        id: Int, kind: String = "task", updated: Int = 1, project: String = "g/p",
        closedAt: String? = nil, comments: Int = 0, title: String? = nil, description: String = ""
    ) -> String {
        let closedFields = closedAt.map { #""state":"closed","closed_at":"\#($0)","# } ?? #""state":"opened","#
        return """
        {"id":\(id),"iid":\(id),"project_id":42,"title":"\(title ?? "t\(id)")","issue_type":"\(kind)",\(closedFields)"user_notes_count":\(comments),
        "web_url":"http://gitlab.internal/\(project)/-/issues/\(id)","description":"\(description)",
        "updated_at":"2026-01-\(String(format: "%02d", updated))T00:00:00Z",
        "author":{"id":1,"username":"alice"},"assignees":[],"labels":[]}
        """
    }

    static func list(_ issues: [String]) -> String { "[" + issues.joined(separator: ",") + "]" }

    /// 單則留言的討論串清單。
    static func discussions(_ body: String) -> String {
        discussion(id: "d1", notes: [note(id: 1, body: body)])
    }

    static func note(
        id: Int, body: String, system: Bool = false, created: String = "2026-01-01T00:00:00Z", authorID: Int = 1
    ) -> String {
        #"{"id":\#(id),"body":"\#(body)","system":\#(system),"created_at":"\#(created)","author":{"id":\#(authorID),"username":"alice"}}"#
    }

    static func thread(id: String, notes: [String]) -> String {
        #"{"id":"\#(id)","individual_note":\#(notes.count == 1),"notes":[\#(notes.joined(separator: ","))]}"#
    }

    /// 只含一個討論串的清單。
    static func discussion(id: String, notes: [String]) -> String { "[" + thread(id: id, notes: notes) + "]" }
}

/// 範圍判斷用的假探測器：依目錄回應 origin，可設延遲；不執行 git 或 ssh。
final class ScopeFakeProbe: IssueLocationProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var origins: [String: OriginLookup] = [:]
    private var delays: [String: Duration] = [:]
    private var started: [String: Int] = [:]
    private var finished: [String: Int] = [:]

    func set(_ directory: String, _ lookup: OriginLookup, delay: Duration? = nil) {
        lock.withLock {
            origins[directory] = lookup
            delays[directory] = delay
        }
    }

    func startedCount(_ directory: String) -> Int { lock.withLock { started[directory, default: 0] } }

    func finishedCount(_ directory: String) -> Int { lock.withLock { finished[directory, default: 0] } }

    func origin(of directory: String) async -> OriginLookup {
        let (lookup, delay) = lock.withLock { () -> (OriginLookup, Duration?) in
            started[directory, default: 0] += 1
            return (origins[directory] ?? .notRepository, delays[directory])
        }
        if let delay { try? await Task.sleep(for: delay) }
        lock.withLock { finished[directory, default: 0] += 1 }
        return lookup
    }

    func sshHostname(for host: String) async -> String? { nil }
}

enum GitHubTestJSON {
    static let user = #"{"id":9,"login":"me","name":"我"}"#
}

extension GitLabEnvironment {
    /// 測試用 GitHub 來源：勾選與否由 `isEnabled` 決定，token 是假字串，不執行 gh、不連網路。
    static func fakeGitHub(
        isEnabled: @escaping () -> Bool = { true },
        tokenReader: any GitLabTokenReading = GitLabFakeTokenReader(counter: GitLabCallCounter()),
        transport: GitLabFakeTransport,
        defaults: UserDefaults,
        now: @escaping () -> Date = { Date() }
    ) -> GitLabEnvironment {
        GitLabEnvironment(
            source: .gitHub,
            isEnabled: isEnabled,
            apiBaseURL: { GitHubClient.apiBaseURL },
            webBaseURL: { GitHubClient.webBaseURL },
            tokenReader: tokenReader,
            makeTransport: { transport },
            makeProvider: { _, token, transport in GitHubClient(token: token, transport: transport) },
            seenStore: GitLabSeenStore(defaults: defaults, keys: .gitHub),
            refetchesUserEachRefresh: true,
            now: now)
    }
}

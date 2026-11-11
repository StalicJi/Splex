import XCTest
@testable import Splex

private struct FakeTokenReader: GitLabTokenReading {
    let counter: Counter
    func read() async throws(GitLabError) -> String {
        counter.increment()
        return "test-token-not-real"
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

/// 依路徑分流的假傳輸層；設成 hold 的路徑會停住，直到測試呼叫 `release`。
private final class FakeTransport: GitLabTransport, @unchecked Sendable {
    enum Rule {
        case respond(String)
        case status(Int)
        case fail(any Error)
        case hold
    }

    private let lock = NSLock()
    private var rules: [String: Rule] = [:]
    private var held: [(key: String, continuation: CheckedContinuation<GitLabResponse, any Error>)] = []
    private var counts: [String: Int] = [:]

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

    func release(_ key: String, json: String) {
        lock.lock()
        // 清單的兩個 scope 是接連送出的：放行第一個後，第二個直接照同樣內容回應。
        rules[key] = .respond(json)
        let released = held.filter { $0.key == key }
        held.removeAll { $0.key == key }
        lock.unlock()
        for entry in released {
            entry.continuation.resume(returning: Self.response(json))
        }
    }

    static func key(for url: URL) -> String {
        let path = url.path
        if path.hasSuffix("/user") { return "user" }
        if path.hasSuffix("/issues") { return "issues" }
        if path.hasSuffix("/notes") {
            let parts = path.split(separator: "/")
            return "notes/\(parts[parts.count - 2])"
        }
        return path
    }

    static func response(_ json: String, status: Int = 200) -> GitLabResponse {
        GitLabResponse(status: status, headers: [:], body: Data(json.utf8))
    }

    private func registerRequest(_ key: String) -> Rule? {
        lock.lock(); defer { lock.unlock() }
        counts[key, default: 0] += 1
        return rules[key]
    }

    private func hold(_ key: String, _ continuation: CheckedContinuation<GitLabResponse, any Error>) {
        lock.lock(); defer { lock.unlock() }
        held.append((key, continuation))
    }

    func get(_ url: URL, token: String) async throws -> GitLabResponse {
        let key = Self.key(for: url)
        let rule = registerRequest(key)
        switch rule {
        case .respond(let json): return Self.response(json)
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

private enum JSON {
    static let user = #"{"id":9,"username":"me","name":"我"}"#

    static func issue(id: Int, kind: String = "task", updated: Int = 1) -> String {
        """
        {"id":\(id),"iid":\(id),"project_id":42,"title":"t\(id)","issue_type":"\(kind)",
        "web_url":"http://gitlab.internal/g/p/-/issues/\(id)",
        "updated_at":"2026-01-\(String(format: "%02d", updated))T00:00:00Z",
        "author":{"id":1,"username":"alice"},"assignees":[],"labels":[]}
        """
    }

    static func list(_ issues: [String]) -> String { "[" + issues.joined(separator: ",") + "]" }

    static func notes(_ body: String) -> String {
        """
        [{"id":1,"body":"\(body)","system":false,"created_at":"2026-01-01T00:00:00Z",
        "author":{"id":1,"username":"alice"}}]
        """
    }
}

@MainActor
final class GitLabBoardTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var transport: FakeTransport!
    private var tokenCounter: Counter!
    private var transportMade: Counter!
    private var board: GitLabBoard!
    private var changeCount = 0

    override func setUp() async throws {
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
        transport = FakeTransport()
        tokenCounter = Counter()
        transportMade = Counter()
        changeCount = 0
        transport.set("user", .respond(JSON.user))
        makeBoard(baseURL: URL(string: "http://gitlab.internal"))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeBoard(baseURL: URL?) {
        let preferences = GitLabPreferences(defaults: defaults)
        preferences.save(baseURL)
        let fake = transport!
        let made = transportMade!
        board = GitLabBoard(environment: GitLabEnvironment(
            preferences: preferences,
            tokenReader: FakeTokenReader(counter: tokenCounter),
            makeTransport: { made.increment(); return fake },
            seenStore: GitLabSeenStore(defaults: defaults),
            now: { Date(timeIntervalSince1970: 5_000) }))
        board.onChange = { [unowned self] in changeCount += 1 }
    }

    /// 讓還沒完成的 Task 有機會跑完（含不該生效的晚到結果）。
    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), line: line)
    }

    private func loadedSnapshot(line: UInt = #line) -> GitLabBoard.Snapshot? {
        guard case .loaded(let snapshot) = board.state else {
            XCTFail("state 不是 loaded：\(board.state)", line: line)
            return nil
        }
        return snapshot
    }

    private func refreshAndWait() async {
        board.refresh()
        await waitUntil { !self.board.isLoading }
    }

    func testRefreshLoadsSectionsAndBaselines() async {
        transport.set("issues", .hold)
        XCTAssertEqual(board.state, .idle)
        board.refresh()
        XCTAssertEqual(board.state, .loading(previous: nil))
        await waitUntil { self.transport.heldCount("issues") == 1 }
        transport.release("issues", json: JSON.list([JSON.issue(id: 1), JSON.issue(id: 2, kind: "issue")]))
        await waitUntil { !self.board.isLoading }

        let snapshot = loadedSnapshot()
        XCTAssertEqual(snapshot?.sections.map(\.kind), [.task, .issue])
        XCTAssertEqual(snapshot?.fetchedAt, Date(timeIntervalSince1970: 5_000))
        XCTAssertEqual(board.me?.username, "me")
        XCTAssertTrue(snapshot?.items.allSatisfy { !board.isFresh($0) } ?? false)
    }

    func testRefreshWhileLoadingDoesNothing() async {
        transport.set("issues", .hold)
        board.refresh()
        await waitUntil { self.transport.heldCount("issues") == 1 }
        board.refresh()
        await settle()
        XCTAssertEqual(transport.requestCount("issues"), 1)
        XCTAssertEqual(tokenCounter.count, 1)
        transport.release("issues", json: "[]")
        await waitUntil { !self.board.isLoading }
    }

    func testFailureKeepsPreviousSnapshot() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        await refreshAndWait()
        let previous = loadedSnapshot()
        transport.set("issues", .fail(URLError(.cannotConnectToHost)))
        await refreshAndWait()
        XCTAssertEqual(board.state, .failed(.unreachable(host: "gitlab.internal"), previous: previous))
    }

    func testUserFailureDoesNotFailList() async {
        transport.set("user", .status(500))
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        await refreshAndWait()
        XCTAssertNotNil(loadedSnapshot())
        XCTAssertNil(board.me)
    }

    func testCancelledDoesNotChangeState() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        await refreshAndWait()
        let before = loadedSnapshot()
        transport.set("issues", .fail(CancellationError()))
        await refreshAndWait()
        XCTAssertEqual(board.state, .loaded(before!))
    }

    func testSelectionRules() async {
        let first = JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 2, updated: 8), JSON.issue(id: 3, updated: 7),
                               JSON.issue(id: 4, kind: "issue")])
        transport.set("issues", .respond(first))
        transport.set("notes/1", .respond("[]"))
        transport.set("notes/2", .respond("[]"))
        transport.set("notes/3", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1)

        board.select(2, byUser: true)
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 2, "原選取還在就保留")

        // 2 消失：同一段（task）裡它後面的 3
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 3, updated: 7),
                                                    JSON.issue(id: 4, kind: "issue")])))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 3)

        // 3 消失且它後面沒有了：選第一張
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 4, kind: "issue")])))
        await refreshAndWait()
        XCTAssertEqual(board.selectedID, 1)
    }

    func testOnlyUserSelectionMarksSeen() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 1), JSON.issue(id: 2, updated: 2)])))
        transport.set("notes/1", .respond("[]"))
        transport.set("notes/2", .respond("[]"))
        await refreshAndWait()
        // 建立基準後，單有新動態才會亮點
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 11), JSON.issue(id: 2, updated: 12)])))
        await refreshAndWait()
        let items = loadedSnapshot()?.items ?? []
        XCTAssertEqual(board.selectedID, 2, "自動選取")
        XCTAssertTrue(items.allSatisfy { board.isFresh($0) }, "自動選取與保留都不算已讀")

        board.select(2, byUser: true)
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        XCTAssertFalse(board.isFresh(byID[2]!))
        XCTAssertTrue(board.isFresh(byID[1]!))
    }

    func testNotesFetchedOnceAndClearedOnRefresh() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 2, updated: 8)])))
        transport.set("notes/1", .respond(JSON.notes("a")))
        transport.set("notes/2", .respond(JSON.notes("b")))
        await refreshAndWait()
        await waitUntil { self.transport.requestCount("notes/1") == 1 }
        board.select(2, byUser: true)
        await waitUntil { self.transport.requestCount("notes/2") == 1 }
        board.select(2, byUser: true)
        await settle()
        XCTAssertEqual(transport.requestCount("notes/2"), 1)
        await waitUntil { if case .loaded = self.board.notesState(for: 2) { return true } else { return false } }

        await refreshAndWait()
        XCTAssertNil(board.notesState(for: 1), "重新整理清掉留言快取")
        board.select(2, byUser: true)
        await waitUntil { self.transport.requestCount("notes/2") == 2 }
    }

    func testLateNotesForPreviousSelectionAreDropped() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 9), JSON.issue(id: 2, updated: 8)])))
        transport.set("notes/1", .hold)
        transport.set("notes/2", .respond(JSON.notes("b")))
        await refreshAndWait()
        await waitUntil { self.transport.heldCount("notes/1") == 1 }
        board.select(2, byUser: true)
        await waitUntil { if case .loaded = self.board.notesState(for: 2) { return true } else { return false } }
        let changesBefore = changeCount
        transport.release("notes/1", json: JSON.notes("a"))
        await settle()
        XCTAssertNil(board.notesState(for: 1))
        XCTAssertEqual(changeCount, changesBefore)
    }

    func testCloseCancelsAndIgnoresLateResults() async {
        transport.set("issues", .hold)
        board.refresh()
        await waitUntil { self.transport.heldCount("issues") == 1 }
        board.cancelAll()
        XCTAssertEqual(board.state, .idle)
        let changesBefore = changeCount
        transport.release("issues", json: JSON.list([JSON.issue(id: 1)]))
        await settle()
        XCTAssertEqual(board.state, .idle)
        XCTAssertNil(board.selectedID)
        XCTAssertEqual(changeCount, changesBefore)
    }

    func testResetCancelsAndClears() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 1)])))
        transport.set("notes/1", .respond("[]"))
        await refreshAndWait()
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1, updated: 2)])))
        await refreshAndWait()
        XCTAssertTrue(board.isFresh(loadedSnapshot()!.items[0]))

        transport.set("issues", .hold)
        board.refresh()
        await waitUntil { self.transport.heldCount("issues") == 1 }
        board.reset()
        XCTAssertEqual(board.state, .idle)
        XCTAssertNil(board.selectedID)
        XCTAssertNil(board.me)
        transport.release("issues", json: JSON.list([JSON.issue(id: 7)]))
        await settle()
        XCTAssertEqual(board.state, .idle, "舊主機的晚到結果被丟棄")
        XCTAssertNil(board.selectedID)
        XCTAssertFalse(board.isFresh(JSON_item(updated: 100)), "已讀紀錄已重設，沒有基準就不算新動態")
    }

    func testNotConfiguredRefreshDoesNothing() async {
        makeBoard(baseURL: nil)
        XCTAssertFalse(board.isConfigured)
        board.refresh()
        await settle()
        XCTAssertEqual(board.state, .idle)
        XCTAssertEqual(tokenCounter.count, 0)
        XCTAssertEqual(transport.requestCount("issues"), 0)
        XCTAssertEqual(transportMade.count, 0)
    }

    func testTwoRefreshesUseOneTransport() async {
        transport.set("issues", .respond(JSON.list([JSON.issue(id: 1)])))
        transport.set("notes/1", .respond("[]"))
        await refreshAndWait()
        await refreshAndWait()
        XCTAssertEqual(transportMade.count, 1)
        board.reset()
        transport.set("issues", .respond("[]"))
        await refreshAndWait()
        XCTAssertEqual(transportMade.count, 2, "reset 後丟掉舊的，重新建立")
    }

    private func JSON_item(updated: Int) -> GitLabItem {
        GitLabTestFixtures.item(id: 1, updatedAt: Date(timeIntervalSince1970: TimeInterval(updated)))
    }
}

import XCTest
@testable import Splex

/// 假的睡眠：記下每次要睡多久，前 `freeSleeps` 次立刻返回，之後一直睡到被取消。測試不會真的等。
private final class FakeSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var durations: [Duration] = []
    private let freeSleeps: Int

    init(freeSleeps: Int) { self.freeSleeps = freeSleeps }

    var recorded: [Duration] { lock.withLock { durations } }

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        let shouldReturn = lock.withLock { () -> Bool in
            durations.append(duration)
            return durations.count <= freeSleeps
        }
        if shouldReturn { return }
        try await Task.sleep(nanoseconds: UInt64.max / 4)
    }
}

@MainActor
final class IssueAutoRefresherTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var enabledTransport = GitLabFakeTransport()
    private var disabledTransport = GitLabFakeTransport()
    private var heldTransport = GitLabFakeTransport()

    override func setUp() async throws {
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
        for transport in [enabledTransport, disabledTransport, heldTransport] {
            transport.set("user", .respond(GitLabJSON.user))
            transport.set("issues", .respond("[]"))
        }
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeBoard(isEnabled: Bool, transport: GitLabFakeTransport) -> GitLabBoard {
        GitLabBoard(environment: .fakeGitHub(isEnabled: { isEnabled }, transport: transport, defaults: defaults))
    }

    private func settle() async {
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    func testRefreshesOnlyEnabledBoardsThatAreNotLoading() async {
        let enabled = makeBoard(isEnabled: true, transport: enabledTransport)
        let disabled = makeBoard(isEnabled: false, transport: disabledTransport)
        let loading = makeBoard(isEnabled: true, transport: heldTransport)
        heldTransport.set("issues", .hold)
        loading.refresh()
        await settle()
        XCTAssertTrue(loading.isLoading)
        let held = heldTransport.requestCount("user")

        let sleeper = FakeSleeper(freeSleeps: 1)
        let refresher = IssueAutoRefresher(boards: [enabled, disabled, loading], sleep: sleeper.sleep)
        refresher.start()
        await settle()
        refresher.stop()
        loading.cancelAll()

        XCTAssertEqual(enabledTransport.requestCount("user"), 1)
        XCTAssertEqual(disabledTransport.requestCount("user"), 0)
        XCTAssertEqual(heldTransport.requestCount("user"), held, "讀取中的 board 這一輪跳過")
    }

    func testStopPreventsFurtherRefreshes() async {
        let board = makeBoard(isEnabled: true, transport: enabledTransport)
        let sleeper = FakeSleeper(freeSleeps: 1)
        let refresher = IssueAutoRefresher(boards: [board], sleep: sleeper.sleep)
        refresher.start()
        await settle()
        XCTAssertEqual(enabledTransport.requestCount("user"), 1, "前提：初次延遲後跑過一輪")
        let sleepsBeforeStop = sleeper.recorded.count
        refresher.stop()
        await settle()
        XCTAssertEqual(enabledTransport.requestCount("user"), 1, "stop 後不再 refresh")
        XCTAssertEqual(sleeper.recorded.count, sleepsBeforeStop, "stop 後迴圈結束，不再排下一次睡眠")
    }

    func testWaitsInitialDelayThenInterval() async {
        let board = makeBoard(isEnabled: true, transport: enabledTransport)
        let sleeper = FakeSleeper(freeSleeps: 2)
        let refresher = IssueAutoRefresher(boards: [board], sleep: sleeper.sleep)
        XCTAssertTrue(sleeper.recorded.isEmpty, "建立時不啟動")
        refresher.start()
        await settle()
        refresher.stop()
        XCTAssertEqual(Array(sleeper.recorded.prefix(3)), [.seconds(5), .seconds(300), .seconds(300)])
        XCTAssertGreaterThanOrEqual(enabledTransport.requestCount("user"), 1)
    }

    func testStartTwiceDoesNotDoubleUp() async {
        let board = makeBoard(isEnabled: true, transport: enabledTransport)
        let sleeper = FakeSleeper(freeSleeps: 0)
        let refresher = IssueAutoRefresher(boards: [board], sleep: sleeper.sleep)
        refresher.start()
        refresher.start()
        await settle()
        refresher.stop()
        XCTAssertEqual(sleeper.recorded.filter { $0 == .seconds(5) }.count, 1, "兩次 start 只能有一個迴圈在睡初次延遲")
    }
}

extension IssueAutoRefresherTests {
    func testBackgroundRefreshRunsWhileProjectListIsLoading() async {
        let board = makeBoard(isEnabled: true, transport: enabledTransport)
        let projectKey = "project-issues/octo/demo"
        enabledTransport.set(projectKey, .hold)
        board.setVisibility(.project("octo/demo"), projectListIsActive: true)
        await settle()
        XCTAssertTrue(board.isProjectLoading)
        XCTAssertFalse(board.isLoading)

        let sleeper = FakeSleeper(freeSleeps: 1)
        let refresher = IssueAutoRefresher(boards: [board], sleep: sleeper.sleep)
        refresher.start()
        await settle()
        refresher.stop()
        XCTAssertEqual(enabledTransport.requestCount("user"), 1)
        XCTAssertGreaterThan(enabledTransport.requestCount("issues"), 0)
        XCTAssertEqual(enabledTransport.requestCount(projectKey), 1)
        XCTAssertTrue(board.isProjectLoading)

        board.cancelAll()
        enabledTransport.release(projectKey, json: "[]")
    }
}

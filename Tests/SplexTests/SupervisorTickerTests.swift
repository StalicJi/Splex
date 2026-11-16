import XCTest
@testable import Splex

private struct StubGitLabLookup: SupervisorGitLabLookup {
    func baseURL() -> URL? { URL(string: "https://gitlab.example.com") }
    func projectPath(forRepository root: String) async -> String? { "group/app" }
    func currentUsername() async -> String? { "alice" }
}

/// 驗證排程敲門：用假的狀態、遞送與時間，直接呼叫 `tick()`，不真的等待。
@MainActor
final class SupervisorTickerTests: XCTestCase {
    private let repositoryRoot = "/work/app"
    private var manager: SupervisorManager!
    private var workspaceID: WorkspaceID!
    private var ticker: SupervisorTicker!
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var state = SupervisorPaneState(agent: .idle, hasUnsentInput: false)
    private var watching = false
    private var outcome = ReviewFeedbackDelivery.Outcome.pasted
    private var delivered: [(String, WorkspaceID)] = []
    /// 設了就讓 deliver 卡住，直到測試放行。
    private var deliverGate: (() async -> Void)?

    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var folderRoot: URL!

    override func setUp() async throws {
        let folderRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SupervisorTickerTests-\(UUID())")
        try FileManager.default.createDirectory(at: folderRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folderRoot) }
        self.folderRoot = folderRoot
        let project = ProjectModel(id: ProjectID(), name: "app", rootDirectory: repositoryRoot)
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(projects: [project]),
            sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil, directoryExists: { _ in true })
        tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        manager = SupervisorManager(workspaces: workspaces, tasks: tasks, gitLab: StubGitLabLookup(), folderRoot: folderRoot)
        let draft = try await manager.makeDraft(forRepository: repositoryRoot)
        workspaceID = try manager.create(draft, forRepository: repositoryRoot)
        ticker = makeTicker(supervisors: manager)
    }

    private func makeTicker(supervisors: SupervisorManager) -> SupervisorTicker {
        SupervisorTicker(
            supervisors: supervisors, paneState: { [unowned self] _ in state },
            deliver: { [unowned self] text, id in
                delivered.append((text, id))
                await deliverGate?()
                return outcome
            },
            isUserWatching: { [unowned self] _ in watching }, now: { [unowned self] in clock })
    }

    /// 重開後 supervisor.json 讀不懂：主管照樣在排程裡，但不敲門（主管這輪也讀不到設定），記成資料夾問題。
    func testUnreadableConfigSkipsKnockAsFolderProblem() async throws {
        let reopened = SupervisorManager(workspaces: workspaces, tasks: tasks, gitLab: StubGitLabLookup(), folderRoot: folderRoot)
        try Data("壞掉".utf8).write(to: folderRoot.appendingPathComponent("app/supervisor.json"))
        ticker = makeTicker(supervisors: reopened)
        passFirstKnockDelay()

        let decision = await ticker.runNow(workspaceID)

        XCTAssertEqual(decision, .skip(.folderMissing))
        XCTAssertEqual(ticker.lastSkip(workspaceID), .folderMissing)
        XCTAssertTrue(delivered.isEmpty)
    }

    /// 第一次敲門的等待過去之後。
    private func passFirstKnockDelay() { clock = clock.addingTimeInterval(SupervisorTicker.firstKnockDelay + 1) }

    func testTickKnocksWhenIdleAndDue() async {
        passFirstKnockDelay()
        await ticker.tick()
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.1, workspaceID)
        XCTAssertEqual(delivered.first?.0, SupervisorKnock.message(at: clock))
        XCTAssertNil(ticker.lastSkip(workspaceID))
    }

    func testTickSkipsWhenNotDue() async {
        await ticker.tick()
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(ticker.lastSkip(workspaceID), .notDue)
    }

    func testSecondTickWaitsForPollInterval() async {
        passFirstKnockDelay()
        await ticker.tick()
        await ticker.tick()
        XCTAssertEqual(delivered.count, 1)
        let poll = manager.supervisor(forWorkspace: workspaceID)!.config!.pollMinutes
        clock = clock.addingTimeInterval(TimeInterval(poll * 60))
        await ticker.tick()
        XCTAssertEqual(delivered.count, 2)
    }

    func testFailedDeliveryDoesNotAdvanceSchedule() async {
        passFirstKnockDelay()
        outcome = .busy
        await ticker.tick()
        XCTAssertEqual(ticker.lastSkip(workspaceID), .busy)
        outcome = .pasted
        await ticker.tick()
        XCTAssertEqual(delivered.count, 2)
    }

    func testSkipsWhenUserHasUnsentInputOrIsWatching() async {
        passFirstKnockDelay()
        state.hasUnsentInput = true
        await ticker.tick()
        XCTAssertEqual(ticker.lastSkip(workspaceID), .unsentInput)
        state.hasUnsentInput = false
        watching = true
        await ticker.tick()
        XCTAssertEqual(ticker.lastSkip(workspaceID), .userWatching)
        XCTAssertTrue(delivered.isEmpty)
    }

    func testRunNowKnocksImmediately() async {
        state.hasUnsentInput = true
        watching = true
        let decision = await ticker.runNow(workspaceID)
        XCTAssertEqual(decision, .knock)
        XCTAssertEqual(delivered.count, 1)
    }

    func testPausedSupervisorIsSkipped() async {
        manager.setPaused(true, forRepository: repositoryRoot)
        passFirstKnockDelay()
        await ticker.tick()
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(ticker.lastSkip(workspaceID), .paused)
        let manual = await ticker.runNow(workspaceID)
        XCTAssertEqual(manual, .skip(.paused))
    }

    func testNextRunAtIsFirstKnockDelayThenPollInterval() async {
        let start = clock
        XCTAssertEqual(ticker.nextRunAt(workspaceID), start.addingTimeInterval(SupervisorTicker.firstKnockDelay))
        XCTAssertNil(ticker.nextRunAt(WorkspaceID()))
        passFirstKnockDelay()
        await ticker.tick()
        let poll = manager.supervisor(forWorkspace: workspaceID)!.config!.pollMinutes
        XCTAssertEqual(ticker.nextRunAt(workspaceID), clock.addingTimeInterval(TimeInterval(poll * 60)))
    }

    func testRunNowDuringTickDeliveryDoesNotKnockTwice() async {
        passFirstKnockDelay()
        var release: CheckedContinuation<Void, Never>?
        deliverGate = { await withCheckedContinuation { release = $0 } }
        let tick = Task { await ticker.tick() }
        while release == nil { await Task.yield() }

        let manual = await ticker.runNow(workspaceID)
        XCTAssertEqual(manual, .skip(.busy))
        XCTAssertEqual(delivered.count, 1)

        let knockTime = clock
        release?.resume()
        await tick.value
        XCTAssertEqual(delivered.count, 1)
        let poll = manager.supervisor(forWorkspace: workspaceID)!.config!.pollMinutes
        XCTAssertEqual(ticker.nextRunAt(workspaceID), knockTime.addingTimeInterval(TimeInterval(poll * 60)))
        XCTAssertNil(ticker.lastSkip(workspaceID))
    }

    /// 手動執行不先看草稿，但貼上時遇到未送出的輸入會回 busy：略過原因要記成草稿，不是主管在忙。
    func testManualRunBlockedByUnsentInputIsRecordedAsUnsentInput() async {
        state = SupervisorPaneState(agent: .idle, hasUnsentInput: true)
        outcome = .busy

        let decision = await ticker.runNow(workspaceID)

        XCTAssertEqual(decision, .skip(.unsentInput))
        XCTAssertEqual(ticker.lastSkip(workspaceID), .unsentInput)
    }

    func testTickNotifiesOnChange() async {
        var count = 0
        ticker.onChange = { count += 1 }
        await ticker.tick()
        XCTAssertEqual(count, 1)
    }
}

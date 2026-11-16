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

    override func setUp() async throws {
        let folderRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SupervisorTickerTests-\(UUID())")
        try FileManager.default.createDirectory(at: folderRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folderRoot) }
        let project = ProjectModel(id: ProjectID(), name: "app", rootDirectory: repositoryRoot)
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(projects: [project]),
            sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil, directoryExists: { _ in true })
        let tasks = TaskManager(workspaces: workspaces, git: FakeTaskGit(), document: TaskDocument(), save: { _ in })
        manager = SupervisorManager(workspaces: workspaces, tasks: tasks, gitLab: StubGitLabLookup(), folderRoot: folderRoot)
        let draft = try await manager.makeDraft(forRepository: repositoryRoot)
        workspaceID = try manager.create(draft, forRepository: repositoryRoot)
        ticker = SupervisorTicker(
            supervisors: manager, paneState: { [unowned self] _ in state },
            deliver: { [unowned self] text, id in
                delivered.append((text, id))
                return outcome
            },
            isUserWatching: { [unowned self] _ in watching }, now: { [unowned self] in clock })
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
        let poll = manager.supervisor(forWorkspace: workspaceID)!.config.pollMinutes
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
        let poll = manager.supervisor(forWorkspace: workspaceID)!.config.pollMinutes
        XCTAssertEqual(ticker.nextRunAt(workspaceID), clock.addingTimeInterval(TimeInterval(poll * 60)))
    }

    func testTickNotifiesOnChange() async {
        var count = 0
        ticker.onChange = { count += 1 }
        await ticker.tick()
        XCTAssertEqual(count, 1)
    }
}

import XCTest
@testable import Splex

/// 由測試決定何時、以什麼結果完成的假 runner；記下收到的計畫與停止要求。
/// 停止時（不論 force）直接以 cancelled 結束，與真的 runner 一樣。
final class FakeTaskCheckRunner: TaskCheckRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _plan: TaskCheckPlan?
    private var _startFingerprint: String?
    private var _progress: (@MainActor @Sendable (TaskCheckRun) -> Void)?
    private var _continuation: CheckedContinuation<TaskCheckRun, Never>?
    private var _cancelRequests: [Bool] = []
    private var _finishesOnCancel = true

    /// false 時停止只記下要求，由測試呼叫 `finish` 決定何時結束（模擬 SIGTERM 之後的寬限期）。
    var finishesOnCancel: Bool {
        get { lock.withLock { _finishesOnCancel } }
        set { lock.withLock { _finishesOnCancel = newValue } }
    }
    var plan: TaskCheckPlan? { lock.withLock { _plan } }
    var startFingerprint: String? { lock.withLock { _startFingerprint } }
    /// 每次 `cancel` 的 `force` 參數。
    var cancelRequests: [Bool] { lock.withLock { _cancelRequests } }
    /// `run` 已被呼叫且還沒結束。
    var isRunning: Bool { lock.withLock { _continuation != nil } }

    func run(
        _ plan: TaskCheckPlan, startFingerprint: String?,
        onProgress: @escaping @MainActor @Sendable (TaskCheckRun) -> Void
    ) async -> TaskCheckRun {
        await withCheckedContinuation { continuation in
            let cancelledEarly: TaskCheckRun? = lock.withLock {
                _plan = plan
                _startFingerprint = startFingerprint
                _progress = onProgress
                if !_cancelRequests.isEmpty { return makeRun(.cancelled, steps: nil) }
                _continuation = continuation
                return nil
            }
            if let cancelledEarly { continuation.resume(returning: cancelledEarly) }
        }
    }

    func cancel(force: Bool) {
        let waiting: (CheckedContinuation<TaskCheckRun, Never>, TaskCheckRun)? = lock.withLock {
            _cancelRequests.append(force)
            guard _finishesOnCancel else { return nil }
            defer { _continuation = nil }
            return _continuation.map { ($0, makeRun(.cancelled, steps: nil)) }
        }
        waiting?.0.resume(returning: waiting!.1)
    }

    /// 以 `outcome` 結束；沒給 `steps` 時依結果推出每個步驟的狀態。
    func finish(_ outcome: TaskCheckOutcome, steps: [TaskCheckStep]? = nil) {
        let waiting: (CheckedContinuation<TaskCheckRun, Never>, TaskCheckRun)? = lock.withLock {
            defer { _continuation = nil }
            return _continuation.map { ($0, makeRun(outcome, steps: steps)) }
        }
        waiting?.0.resume(returning: waiting!.1)
    }

    /// 模擬步驟邊界的進度回報。
    @MainActor
    func report(_ states: [TaskCheckStep.StepState]) {
        let (progress, run): ((@MainActor @Sendable (TaskCheckRun) -> Void)?, TaskCheckRun) = lock.withLock {
            var run = makeRun(.running, steps: nil)
            for index in run.steps.indices where states.indices.contains(index) { run.steps[index].state = states[index] }
            return (_progress, run)
        }
        progress?(run)
    }

    /// 呼叫端已持有 `lock`。
    private func makeRun(_ outcome: TaskCheckOutcome, steps: [TaskCheckStep]?) -> TaskCheckRun {
        let planned = (_plan?.steps ?? []).enumerated().map { index, step in
            TaskCheckStep(checkID: step.checkID, name: step.name, command: step.command,
                          state: Self.state(of: index, for: outcome))
        }
        return TaskCheckRun(
            startFingerprint: _startFingerprint, endFingerprint: nil, startedAt: Date(),
            finishedAt: outcome == .running ? nil : Date(),
            steps: steps ?? planned, outcome: outcome)
    }

    private static func state(of index: Int, for outcome: TaskCheckOutcome) -> TaskCheckStep.StepState {
        switch outcome {
        case .passed: .passed
        case .failed(let failedStep): index < failedStep ? .passed : index == failedStep ? .failed(exitCode: 1) : .skipped
        default: .pending
        }
    }
}

/// 以假 runner、假 git、假終端機引擎與注入的時鐘驗證檢查的觸發、佇列、停止與過期規則（spec 5.2–5.5）。
@MainActor
final class TaskCheckCoordinatorTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("TaskCheckCoordinatorTests-\(UUID().uuidString)")
    private let engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var coordinator: TaskCheckCoordinator!
    private var runners: [FakeTaskCheckRunner] = []
    private var saved: [TaskDocument] = []
    private var clock = Date(timeIntervalSince1970: 1_000)
    /// 套到之後建立的 runner。
    private var runnersFinishOnCancel = true
    /// 注入給 coordinator 的窗格狀態；沒設的視為 `.none`。
    private var taskPaneStatuses: [TaskID: AgentPaneStatus] = [:]
    private var tabAgentPaneStatuses: [TabAgentID: AgentPaneStatus] = [:]

    private let build = ProjectCheck(id: CheckID(), name: "建置", command: "make")
    private let unitTest = ProjectCheck(id: CheckID(), name: "測試", command: "make test")
    private var twoChecks: ProjectCheckSettings { ProjectCheckSettings(checks: [build, unitTest]) }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - 輔助

    private var logRoot: URL { root.appendingPathComponent("check-logs") }

    private func repository(_ name: String) -> String {
        root.appendingPathComponent(name).path
    }

    /// 建好 WorkspaceManager、TaskManager 與 coordinator；`settings` 為 nil 時不建 Project。
    private func makeCoordinator(settings: ProjectCheckSettings? = nil, repositories: [String] = ["splex"]) throws {
        for name in repositories {
            try FileManager.default.createDirectory(atPath: repository(name), withIntermediateDirectories: true)
        }
        let exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
        // 假 git 不會真的建資料夾；Workspace 建立時先把它的 worktree 當成存在，coordinator 與 TaskManager 看真的檔案系統。
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { [git] in exists($0) || git.worktrees.contains($0) }, locateConversation: { _ in nil })
        tasks = TaskManager(
            workspaces: workspaces, git: git, document: TaskDocument(), save: { [unowned self] in saved.append($0) },
            directoryExists: exists, now: { [unowned self] in clock })
        if let settings {
            for name in repositories { workspaces.saveCheckSettings(settings, forRepository: repository(name)) }
        }
        coordinator = TaskCheckCoordinator(
            tasks: tasks, workspaces: workspaces, git: git, logRoot: logRoot,
            makeRunner: { [unowned self] in
                let runner = FakeTaskCheckRunner()
                runner.finishesOnCancel = runnersFinishOnCancel
                runners.append(runner)
                return runner
            },
            agentPaneStatus: { [unowned self] in taskPaneStatuses[$0.id] ?? .none },
            tabAgentPaneStatus: { [unowned self] in tabAgentPaneStatuses[$0.id] ?? .none },
            now: { [unowned self] in clock })
        // 與 MainWindowController 相同的接線：合併、丟棄、重試清理放開 worktree 前先停檢查。
        tasks.onWillReleaseWorktree = { [weak coordinator] id in await coordinator?.stopAndWait(id) }
    }

    /// 建立任務、讓它的窗格跑 claude；`createWorktree` 為 false 時模擬 worktree 資料夾不見。
    private func makeTask(_ name: String, in repositoryName: String = "splex", createWorktree: Bool = true) async throws -> TaskID {
        let draft = TaskManager.Draft(repositoryRoot: repository(repositoryName), baseBranch: "main", name: name, prompt: "做事")
        let id = try await tasks.create(draft)
        try XCTUnwrap(engine.createdSessions.last).codingAgent = .claude
        if createWorktree {
            try FileManager.default.createDirectory(atPath: try XCTUnwrap(tasks.task(id)).worktreePath, withIntermediateDirectories: true)
        }
        return id
    }

    private func task(_ id: TaskID) -> TaskModel { tasks.task(id)! }

    private func session(of id: TaskID) -> SessionID {
        workspaces.agentPane(running: .claude, in: task(id).workspaceID)!.sessionID
    }

    private func answer(_ id: TaskID) {
        coordinator.agentAnswered(session: session(of: id), agent: .claude, workspace: task(id).workspaceID)
    }

    private func turn(_ id: TaskID) {
        coordinator.agentStartedTurn(session: session(of: id), agent: .claude, workspace: task(id).workspaceID)
    }

    /// 在任務的 Workspace 開一個新 Tab、登記成 `directory` 的 Tab agent，並讓它的窗格跑 claude。
    private func addTabAgent(in id: TaskID, directory: String, status: AgentPaneStatus = .idle) throws -> (record: TabAgentModel, session: SessionID) {
        workspaces.newTab(in: task(id).workspaceID)
        try XCTUnwrap(engine.createdSessions.last).codingAgent = .claude
        let paneID = try XCTUnwrap(workspaces.workspace(task(id).workspaceID)?.selectedTab?.activePaneID)
        let record = TabAgentModel(
            id: TabAgentID(), paneID: paneID, name: "write-tests", agentType: .claude, workingDirectory: directory,
            origin: TaskOrigin(workspaceID: task(id).workspaceID, paneID: PaneID(), workspaceName: "A"), createdAt: clock)
        workspaces.addTabAgent(record)
        tabAgentPaneStatuses[record.id] = status
        let session = try XCTUnwrap(workspaces.agentPane(ofTabAgent: record)?.sessionID)
        return (record, session)
    }

    private func advanceClock() {
        clock += 10
    }

    /// 讓出主執行緒直到條件成立（coordinator 的工作跑在主執行緒與假 git 的背景呼叫上）；5 秒內沒成立就失敗。
    private func waitUntil(
        _ description: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            if Date() > deadline {
                XCTFail("等不到：\(description)", file: file, line: line)
                return
            }
            await Task.yield()
        }
    }

    /// 等第 `number` 個 runner 開始執行（從 1 起算）；等不到時已在這裡記下失敗。
    @discardableResult
    private func runner(_ number: Int, file: StaticString = #filePath, line: UInt = #line) async -> FakeTaskCheckRunner? {
        await waitUntil("第 \(number) 個 runner 開始執行", file: file, line: line) {
            runners.count >= number && runners[number - 1].isRunning
        }
        return runners.count >= number ? runners[number - 1] : nil
    }

    /// 等這個任務的檢查告一段落（不在執行也不在排隊）。
    private func settle(_ id: TaskID, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("檢查告一段落", file: file, line: line) { !coordinator.isRunningOrQueued(id) }
    }

    private func finish(_ runner: FakeTaskCheckRunner?, _ outcome: TaskCheckOutcome, _ id: TaskID, steps: [TaskCheckStep]? = nil) async {
        advanceClock()
        runner?.finish(outcome, steps: steps)
        await waitUntil("結果寫回") { task(id).lastCheck?.outcome != .running }
    }

    /// 以一次完整的檢查留下 `outcome` 的結果。
    private func runOnce(_ id: TaskID, _ outcome: TaskCheckOutcome, runnerNumber: Int = 1) async {
        advanceClock()
        answer(id)
        await finish(await runner(runnerNumber), outcome, id)
        await settle(id)
    }

    private func seed(_ id: TaskID, endFingerprint: String?, outcome: TaskCheckOutcome) {
        tasks.recordCheck(
            TaskCheckRun(startFingerprint: "x", endFingerprint: endFingerprint, startedAt: clock, finishedAt: clock,
                         steps: [], outcome: outcome),
            for: id)
    }

    // MARK: - 觸發

    func testAnsweredRunsChecks() async throws {
        try makeCoordinator(settings: twoChecks)
        workspaces.saveCheckSettings(
            ProjectCheckSettings(checks: [build, unitTest], timeoutMinutes: 3), forRepository: repository("splex"))
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1"]

        answer(id)

        let started = await runner(1)
        let plan = try XCTUnwrap(started?.plan)
        XCTAssertEqual(plan.worktree, task(id).worktreePath)
        XCTAssertEqual(plan.steps, [
            TaskCheckPlan.Step(checkID: build.id, name: "建置", command: "make"),
            TaskCheckPlan.Step(checkID: unitTest.id, name: "測試", command: "make test"),
        ])
        XCTAssertEqual(plan.timeout, 180)
        XCTAssertEqual(plan.environment, workspaces.checkEnvironment(forWorkspace: task(id).workspaceID))
        XCTAssertEqual(plan.logDirectory.path, logRoot.appendingPathComponent(id.rawValue.uuidString).path)
        XCTAssertEqual(runners.first?.startFingerprint, "f1")
        XCTAssertEqual(task(id).lastCheck?.outcome, .running)
        XCTAssertTrue(coordinator.isRunningOrQueued(id))
    }

    func testMissingWorktreeIsCouldNotStart() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login", createWorktree: false)

        answer(id)
        await waitUntil("記下無法開始") { task(id).lastCheck != nil }
        await settle(id)

        XCTAssertTrue(runners.allSatisfy { !$0.isRunning && $0.plan == nil }, "不呼叫 runner")
        XCTAssertEqual(task(id).lastCheck?.outcome, .couldNotStart(reason: "找不到 worktree：\(task(id).worktreePath)"))
        XCTAssertEqual(coordinator.status(of: id).phase, .couldNotStart("找不到 worktree：\(task(id).worktreePath)"))
    }

    func testIgnoresOtherPanesAndAgents() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        let agentPane = try XCTUnwrap(workspaces.agentPane(running: .claude, in: task(id).workspaceID))
        workspaces.split(agentPane.pane, placement: .right, in: task(id).workspaceID)
        try XCTUnwrap(engine.createdSessions.last).codingAgent = .claude
        let taskAgentSession = session(of: id)
        let otherSession = try XCTUnwrap(
            workspaces.workspace(task(id).workspaceID)?.tabs.flatMap { $0.paneSessions.values }
                .first { $0 != taskAgentSession })
        let plainWorkspace = try workspaces.createWorkspace(name: "一般", workingDirectory: repository("splex"), linkToProject: false)
        try XCTUnwrap(engine.createdSessions.last).codingAgent = .claude
        let plainSession = try XCTUnwrap(workspaces.agentPane(running: .claude, in: plainWorkspace)?.sessionID)

        coordinator.agentAnswered(session: otherSession, agent: .claude, workspace: task(id).workspaceID)
        coordinator.agentAnswered(session: taskAgentSession, agent: .codex, workspace: task(id).workspaceID)
        coordinator.agentAnswered(session: plainSession, agent: .claude, workspace: plainWorkspace)

        XCTAssertFalse(coordinator.isRunningOrQueued(id))
        XCTAssertTrue(runners.isEmpty)
    }

    func testReviewingTriggersMissingDoesNot() async throws {
        try makeCoordinator(settings: twoChecks)
        let reviewing = try await makeTask("Fix Login")
        let missing = try await makeTask("Other", createWorktree: false)
        await tasks.reconcileOnLaunch()
        tasks.startReview(reviewing)
        XCTAssertEqual(task(missing).state, .missing)
        XCTAssertEqual(task(reviewing).state, .reviewing)

        answer(reviewing)
        answer(missing)

        await runner(1)
        XCTAssertFalse(coordinator.isRunningOrQueued(missing))
        XCTAssertEqual(runners.count, 1)
    }

    func testBusyTaskDoesNotStart() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        _ = try await tasks.beginMerge(id)
        XCTAssertTrue(tasks.isBusy(id))

        answer(id)

        XCTAssertFalse(coordinator.isRunningOrQueued(id))
        XCTAssertFalse(coordinator.canToggleRun(id))
        XCTAssertTrue(runners.isEmpty)
    }

    func testAutoRunOffDoesNotTrigger() async throws {
        var settings = twoChecks
        settings.runsAutomatically = false
        try makeCoordinator(settings: settings)
        let id = try await makeTask("Fix Login")

        answer(id)

        XCTAssertFalse(coordinator.isRunningOrQueued(id))
        XCTAssertTrue(runners.isEmpty)
        XCTAssertTrue(coordinator.canToggleRun(id), "仍可手動執行")
        XCTAssertEqual(coordinator.status(of: id).phase, .neverRun)
    }

    func testNoChecksStatusIsNone() async throws {
        try makeCoordinator(settings: nil)
        let id = try await makeTask("Fix Login")

        answer(id)

        XCTAssertEqual(coordinator.status(of: id).phase, .none)
        XCTAssertFalse(coordinator.canToggleRun(id))
        XCTAssertTrue(runners.isEmpty)
        workspaces.saveCheckSettings(ProjectCheckSettings(), forRepository: repository("splex"))
        XCTAssertEqual(coordinator.status(of: id).phase, .none, "Project 存在但沒有檢查")
    }

    // MARK: - 略過

    func testSameEndFingerprintIsSkipped() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1"]
        await runOnce(id, .passed)
        let first = task(id).lastCheck
        XCTAssertEqual(first?.endFingerprint, "f1")

        advanceClock()
        answer(id)
        await settle(id)

        XCTAssertEqual(runners.count, 1, "指紋沒變就不跑")
        XCTAssertEqual(task(id).lastCheck, first)
    }

    func testCancelledOrInterruptedIsRerun() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1"]

        for (number, outcome) in [TaskCheckOutcome.cancelled, .interrupted, .couldNotStart(reason: "x")].enumerated() {
            seed(id, endFingerprint: "f1", outcome: outcome)
            advanceClock()
            answer(id)
            await runner(number + 1)
            await finish(runners.last, .passed, id)
            await settle(id)
        }
    }

    func testNilFingerprintIsRerun() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1"]
        await runOnce(id, .passed)

        git.fail("worktreeFingerprint")
        advanceClock()
        answer(id)

        let rerun = await runner(2)
        XCTAssertNotNil(rerun, "算不出指紋時照常執行")
        XCTAssertNil(rerun?.startFingerprint)
        await finish(rerun, .passed, id)
        await settle(id)
        XCTAssertEqual(task(id).lastCheck?.endFingerprint, "f1")
        seed(id, endFingerprint: nil, outcome: .passed)

        advanceClock()
        answer(id)
        await runner(3)
    }

    // MARK: - 佇列

    func testOneTaskPerProject() async throws {
        try makeCoordinator(settings: twoChecks)
        let first = try await makeTask("Fix Login")
        let second = try await makeTask("Other")

        answer(first)
        let firstRunner = await runner(1)
        answer(second)

        XCTAssertEqual(coordinator.status(of: second).phase, .queued)
        XCTAssertEqual(coordinator.status(of: second).queuedBehind, first)
        XCTAssertNil(coordinator.status(of: first).queuedBehind)
        XCTAssertEqual(runners.count, 1)

        await finish(firstRunner, .passed, first)

        await runner(2)
        XCTAssertEqual(runners[1].plan?.worktree, task(second).worktreePath)
    }

    func testDifferentProjectsRunTogether() async throws {
        try makeCoordinator(settings: twoChecks, repositories: ["splex", "other"])
        let first = try await makeTask("Fix Login", in: "splex")
        let second = try await makeTask("Other", in: "other")

        answer(first)
        answer(second)

        await runner(1)
        await runner(2)
    }

    func testQueueDeduplicates() async throws {
        try makeCoordinator(settings: twoChecks)
        let first = try await makeTask("Fix Login")
        let second = try await makeTask("Other")
        git.fingerprints = ["f1", "f2", "f3", "f4", "f5", "f6"]

        answer(first)
        let firstRunner = await runner(1)
        answer(second)
        answer(second)
        await finish(firstRunner, .passed, first)
        let secondRunner = await runner(2)
        await finish(secondRunner, .passed, second)
        await settle(second)

        XCTAssertEqual(runners.count, 2, "排隊中的任務只留一筆")
    }

    func testAnsweredWhileRunningQueuesOnceAfter() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1", "f2", "f3", "f4", "f5", "f6"]

        answer(id)
        let firstRunner = await runner(1)
        answer(id)
        answer(id)
        XCTAssertEqual(firstRunner?.cancelRequests, [], "不中斷")
        firstRunner?.finish(.passed)

        let secondRunner = await runner(2)
        XCTAssertNotNil(secondRunner, "結束後再排一次")
        await finish(secondRunner, .passed, id)
        await settle(id)
        XCTAssertEqual(runners.count, 2)
    }

    func testAutoRunTurnedOffWhileQueuedIsDropped() async throws {
        try makeCoordinator(settings: twoChecks)
        let first = try await makeTask("Fix Login")
        let second = try await makeTask("Other")
        answer(first)
        let firstRunner = await runner(1)
        answer(second)

        var settings = twoChecks
        settings.runsAutomatically = false
        workspaces.saveCheckSettings(settings, forRepository: repository("splex"))
        await finish(firstRunner, .passed, first)
        await settle(second)

        XCTAssertEqual(runners.count, 1, "輪到時重新判斷，不成立就移出")
        XCTAssertEqual(coordinator.status(of: second).phase, .neverRun)
    }

    func testManualRunIgnoresFingerprintAndAutoRun() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1"]
        await runOnce(id, .passed)
        var settings = twoChecks
        settings.runsAutomatically = false
        workspaces.saveCheckSettings(settings, forRepository: repository("splex"))

        coordinator.toggleRun(id)

        await runner(2)
    }

    // MARK: - 停止

    func testToggleRunStopsRunningAndDequeues() async throws {
        try makeCoordinator(settings: twoChecks)
        let first = try await makeTask("Fix Login")
        let second = try await makeTask("Other")
        answer(first)
        let firstRunner = await runner(1)
        answer(second)

        coordinator.toggleRun(second)
        XCTAssertFalse(coordinator.isRunningOrQueued(second), "排隊中時移出佇列")
        coordinator.toggleRun(first)
        await waitUntil("停止後寫回") { task(first).lastCheck?.outcome != .running }
        await settle(first)

        XCTAssertEqual(firstRunner?.cancelRequests, [false])
        XCTAssertEqual(task(first).lastCheck?.outcome, .cancelled)
        XCTAssertEqual(coordinator.status(of: first).phase, .incomplete)
        XCTAssertEqual(runners.count, 1, "移出佇列的任務不會開始")
        XCTAssertNil(task(second).lastCheck)
    }

    func testStopAllMarksInterrupted() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        answer(id)
        let running = await runner(1)
        running?.report([.running])

        coordinator.stopAll()

        XCTAssertEqual(running?.cancelRequests, [true])
        XCTAssertEqual(task(id).lastCheck?.outcome, .interrupted, "同步寫回，App 才能接著 flush")
        XCTAssertEqual(task(id).lastCheck?.steps.map(\.state), [.pending, .pending], "被打斷的步驟沒有結果")
        XCTAssertFalse(coordinator.isRunningOrQueued(id))
    }

    /// spec 8.2：未完成要分得出使用者停止與 App 結束時中斷（App 當掉留下的 running 也算中斷）。
    func testIncompleteReasonFollowsOutcome() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        let expected: [(TaskCheckOutcome, TaskCheckStatus.IncompleteReason?)] = [
            (.cancelled, .stopped), (.interrupted, .interrupted), (.running, .interrupted), (.passed, nil),
        ]
        for (outcome, reason) in expected {
            seed(id, endFingerprint: "f", outcome: outcome)
            XCTAssertEqual(coordinator.status(of: id).incompleteReason, reason, "\(outcome)")
        }
    }

    /// spec 5.3：開始合併要等檢查真的結束（含寬限期）才 commitAll。
    func testWillBeginMergeStopsChecks() async throws {
        runnersFinishOnCancel = false
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        answer(id)
        let running = await runner(1)
        answer(id)

        let merge = Task { try await tasks.beginMerge(id) }
        await waitUntil("送出停止") { running?.cancelRequests == [false] }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(git.callNames().contains("commitAll"), "runner 還在寬限期，不能先 commitAll")

        running?.finish(.cancelled)
        _ = try await merge.value

        XCTAssertTrue(git.callNames().contains("commitAll"))
        XCTAssertEqual(task(id).lastCheck?.outcome, .cancelled)
        XCTAssertFalse(coordinator.isRunningOrQueued(id))
        XCTAssertEqual(runners.count, 1, "回答完成排的重跑也一起移除")
    }

    /// spec 5.3：丟棄時檢查正在執行就先停止，等 runner 真的結束才移除 worktree。
    func testDiscardStopsChecksBeforeRemovingWorktree() async throws {
        runnersFinishOnCancel = false
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        answer(id)
        let running = await runner(1)

        let discard = Task { await tasks.discard(id) }
        await waitUntil("送出停止") { running?.cancelRequests == [false] }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(git.callNames().contains("removeWorktree"), "runner 還在寬限期，不能先移除 worktree")
        XCTAssertNotNil(tasks.task(id))

        running?.finish(.cancelled)
        await discard.value

        XCTAssertTrue(git.callNames().contains("removeWorktree"))
        XCTAssertNil(tasks.task(id))
    }

    /// spec 5.4：停止後等下一次回答完成才再跑；runner 還在寬限期內收到的回答完成就是下一次。
    func testAnsweredDuringStopGraceRunsAgain() async throws {
        runnersFinishOnCancel = false
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        answer(id)
        let running = await runner(1)

        coordinator.stop(id)
        answer(id)
        running?.finish(.cancelled)

        await runner(2)
        XCTAssertEqual(running?.cancelRequests, [false])
    }

    func testStopWithoutAnswerDoesNotRunAgain() async throws {
        runnersFinishOnCancel = false
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        answer(id)
        let running = await runner(1)
        answer(id)

        coordinator.stop(id)
        running?.finish(.cancelled)
        await settle(id)

        XCTAssertEqual(runners.count, 1, "停止前排的重跑一起取消")
        XCTAssertEqual(task(id).lastCheck?.outcome, .cancelled)
    }

    // MARK: - 算指紋期間的重入

    func testStopWhileComputingStartFingerprint() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        let gate = git.holdWorktreeFingerprint()
        answer(id)
        await waitUntil("開始指紋停在閘門") { gate.isWaiting }

        coordinator.stop(id)
        XCTAssertTrue(coordinator.isRunningOrQueued(id), "指紋還沒回來，這次還沒結束")
        gate.release()
        await settle(id)

        XCTAssertTrue(runners.isEmpty, "停止後不建 runner")
        XCTAssertNil(task(id).lastCheck, "沒開始就停止，不留紀錄")
    }

    func testStopAllWhileComputingEndFingerprint() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        answer(id)
        let running = await runner(1)
        let gate = git.holdWorktreeFingerprint()
        running?.finish(.passed)
        await waitUntil("結束指紋停在閘門") { gate.isWaiting }

        coordinator.stopAll()
        XCTAssertEqual(task(id).lastCheck?.outcome, .interrupted)
        let completed = git.completedFingerprintCount
        gate.release()
        await waitUntil("結束指紋回傳") { git.completedFingerprintCount > completed }
        for _ in 0..<50 { await Task.yield() }

        XCTAssertEqual(task(id).lastCheck?.outcome, .interrupted, "App 結束後晚到的結果不寫回")
        XCTAssertFalse(coordinator.isRunningOrQueued(id))
    }

    func testTurnWhileComputingEndFingerprintMarksStale() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        advanceClock()
        answer(id)
        let running = await runner(1)
        let gate = git.holdWorktreeFingerprint()
        running?.finish(.passed)
        await waitUntil("結束指紋停在閘門") { gate.isWaiting }

        advanceClock()
        turn(id)
        XCTAssertFalse(coordinator.status(of: id).isStale, "結果還沒寫回")
        gate.release()
        await waitUntil("結果寫回") { task(id).lastCheck?.outcome == .passed }

        XCTAssertTrue(coordinator.status(of: id).isStale)
    }

    // MARK: - Tab agent 的 worktree 保護

    func testTabAgentTurnInWorktreeMarksResultStale() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        await runOnce(id, .passed)
        XCTAssertFalse(coordinator.status(of: id).isStale)

        let tab = try addTabAgent(in: id, directory: task(id).worktreePath + "/Sources", status: .busy)
        advanceClock()
        coordinator.agentStartedTurn(session: tab.session, agent: .claude, workspace: task(id).workspaceID)

        XCTAssertTrue(coordinator.status(of: id).isStale)
    }

    func testTaskAnswerWaitsForBusyTabAgent() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        _ = try addTabAgent(in: id, directory: task(id).worktreePath, status: .busy)

        advanceClock()
        answer(id)

        XCTAssertFalse(coordinator.isRunningOrQueued(id))
        XCTAssertTrue(runners.isEmpty)
    }

    func testLastTabAgentAnswerStartsCheck() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        let tab = try addTabAgent(in: id, directory: task(id).worktreePath, status: .busy)
        advanceClock()
        answer(id)
        XCTAssertFalse(coordinator.isRunningOrQueued(id))

        tabAgentPaneStatuses[tab.record.id] = .idle
        coordinator.agentAnswered(session: tab.session, agent: .claude, workspace: task(id).workspaceID)

        await runner(1)
        XCTAssertTrue(coordinator.isRunningOrQueued(id))
    }

    func testTabAgentInOtherWorkspaceStillMarksResultStaleByWorkingDirectory() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        await runOnce(id, .passed)
        XCTAssertFalse(coordinator.status(of: id).isStale)
        let otherWorkspace = try workspaces.createWorkspace(
            name: "其他", workingDirectory: repository("splex"), linkToProject: false)
        try XCTUnwrap(engine.createdSessions.last).codingAgent = .claude
        let paneID = try XCTUnwrap(workspaces.workspace(otherWorkspace)?.selectedTab?.activePaneID)
        let record = TabAgentModel(
            id: TabAgentID(), paneID: paneID, name: "write-tests", agentType: .claude,
            workingDirectory: task(id).worktreePath + "/Sources",
            origin: TaskOrigin(workspaceID: otherWorkspace, paneID: PaneID(), workspaceName: "其他"), createdAt: clock)
        workspaces.addTabAgent(record)
        tabAgentPaneStatuses[record.id] = .busy
        let session = try XCTUnwrap(workspaces.agentPane(ofTabAgent: record)?.sessionID)

        advanceClock()
        coordinator.agentStartedTurn(session: session, agent: .claude, workspace: otherWorkspace)

        XCTAssertTrue(coordinator.status(of: id).isStale, "依工作目錄判斷，不看窗格在哪個 Workspace")
    }

    func testTabAgentOutsideWorktreeIsIgnored() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        seed(id, endFingerprint: nil, outcome: .passed)
        let tab = try addTabAgent(in: id, directory: root.appendingPathComponent("elsewhere").path, status: .busy)

        advanceClock()
        coordinator.agentStartedTurn(session: tab.session, agent: .claude, workspace: task(id).workspaceID)
        XCTAssertFalse(coordinator.status(of: id).isStale)

        coordinator.agentAnswered(session: tab.session, agent: .claude, workspace: task(id).workspaceID)
        XCTAssertFalse(coordinator.isRunningOrQueued(id), "Tab agent 的訊號與任務無關")
        answer(id)
        await runner(1)
        XCTAssertTrue(coordinator.isRunningOrQueued(id), "忙碌的 Tab agent 在 worktree 外，不擋任務自己的回答完成")
    }

    // MARK: - 過期

    func testTurnStartedDuringRunMarksStale() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1", "f2"]
        git.changedPathsValue = ["a.txt"]
        advanceClock()
        answer(id)
        let running = await runner(1)
        advanceClock()
        turn(id)

        await finish(running, .passed, id)

        let status = coordinator.status(of: id)
        XCTAssertEqual(status.phase, .passed)
        XCTAssertTrue(status.isStale, "檢查期間 agent 又開始工作，結果不代表最後的內容")
        XCTAssertEqual(status.modifiedPaths, [], "是 agent 改的，不是檢查改的")
    }

    func testTurnAfterFinishMarksStale() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        turn(id)
        await runOnce(id, .passed)
        XCTAssertFalse(coordinator.status(of: id).isStale, "回答完成之前的工作不算")

        advanceClock()
        turn(id)

        XCTAssertTrue(coordinator.status(of: id).isStale)
    }

    func testRefreshStalenessComparesEndFingerprint() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1"]
        await runOnce(id, .passed)

        await coordinator.refreshStaleness(of: id)
        XCTAssertFalse(coordinator.status(of: id).isStale)

        git.fingerprints = ["f9"]
        await coordinator.refreshStaleness(of: id)
        XCTAssertTrue(coordinator.status(of: id).isStale)
    }

    func testNewRunClearsStale() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        await runOnce(id, .passed)
        advanceClock()
        turn(id)
        XCTAssertTrue(coordinator.status(of: id).isStale)

        advanceClock()
        coordinator.toggleRun(id)
        let running = await runner(2)

        XCTAssertFalse(coordinator.status(of: id).isStale)
        await finish(running, .passed, id)
        XCTAssertFalse(coordinator.status(of: id).isStale)
    }

    /// Ruling 8、11：指紋沒變而略過時，結果仍然有效，清掉過期；但「附上檢查失敗」不自動恢復。
    func testSkipClearsStale() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1"]
        await runOnce(id, .failed(step: 0))
        advanceClock()
        turn(id)
        XCTAssertTrue(coordinator.status(of: id).isStale)
        XCTAssertFalse(coordinator.attachesFailure(id))

        advanceClock()
        answer(id)
        await settle(id)

        XCTAssertEqual(runners.count, 1, "指紋沒變，略過")
        XCTAssertFalse(coordinator.status(of: id).isStale)
        XCTAssertFalse(coordinator.attachesFailure(id))
    }

    /// 算指紋期間 agent 又工作，剛算的指紋已不代表現在的內容，略過時不清過期。
    func testTurnWhileComputingSkipFingerprintKeepsStale() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["f1"]
        await runOnce(id, .passed)
        advanceClock()
        turn(id)
        let gate = git.holdWorktreeFingerprint()

        advanceClock()
        answer(id)
        await waitUntil("開始指紋停在閘門") { gate.isWaiting }
        advanceClock()
        turn(id)
        gate.release()
        await settle(id)

        XCTAssertEqual(runners.count, 1)
        XCTAssertTrue(coordinator.status(of: id).isStale)
    }

    // MARK: - 檢查改了檔案

    func testCheckThatWritesFilesRecordsModifiedPathsAndIsNotRerun() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        git.fingerprints = ["t1", "t2"]
        git.changedPathsValue = ["package-lock.json"]
        turn(id)

        await runOnce(id, .passed)

        XCTAssertTrue(git.calls.contains("changedPaths t1 t2"), "\(git.calls)")
        let status = coordinator.status(of: id)
        XCTAssertEqual(status.modifiedPaths, ["package-lock.json"])
        XCTAssertFalse(status.isStale, "期間 agent 沒工作，是檢查自己改的檔案")
        XCTAssertEqual(task(id).lastCheck?.startFingerprint, "t1")
        XCTAssertEqual(task(id).lastCheck?.endFingerprint, "t2")

        advanceClock()
        answer(id)
        await settle(id)
        XCTAssertEqual(runners.count, 1, "下一次回答完成時指紋是 t2，略過")
    }

    // MARK: - 寫入

    func testLastCheckWrittenOnlyAtStepBoundaries() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        let savesBefore = saved.count

        answer(id)
        let running = await runner(1)
        running?.report([.running, .pending])
        running?.report([.passed, .pending])
        running?.report([.passed, .running])
        running?.report([.passed, .passed])
        await finish(running, .passed, id)

        XCTAssertEqual(saved.count - savesBefore, 6, "開始 1 次＋步驟邊界 4 次＋結束 1 次")
        XCTAssertEqual(saved.last?.tasks.first?.lastCheck?.outcome, .passed)
    }

    func testStatusCarriesStepsWhileRunning() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        answer(id)
        let running = await runner(1)

        running?.report([.passed, .running])

        let status = coordinator.status(of: id)
        XCTAssertEqual(status.phase, .running(step: 1, of: 2))
        XCTAssertEqual(status.steps.map(\.state), [.passed, .running])
        XCTAssertEqual(status.steps.map(\.name), ["建置", "測試"])
        XCTAssertNotNil(status.startedAt)
        XCTAssertNil(status.finishedAt)
    }

    // MARK: - 失敗附上旗標

    func testFailureAttachedByDefault() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")

        await runOnce(id, .failed(step: 1))

        XCTAssertEqual(coordinator.status(of: id).phase, .failed(step: 1))
        XCTAssertTrue(coordinator.attachesFailure(id))
        XCTAssertEqual(coordinator.failureFeedback(for: id)?.name, "測試")
        coordinator.setAttachesFailure(false, for: id)
        XCTAssertNil(coordinator.failureFeedback(for: id))
        coordinator.setAttachesFailure(true, for: id)
        XCTAssertNotNil(coordinator.failureFeedback(for: id))
    }

    func testPassedHasNoFailureFeedback() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")

        await runOnce(id, .passed)

        XCTAssertFalse(coordinator.attachesFailure(id))
        XCTAssertNil(coordinator.failureFeedback(for: id))
    }

    func testStaleDetachesFailure() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        await runOnce(id, .failed(step: 0))

        advanceClock()
        turn(id)

        XCTAssertFalse(coordinator.attachesFailure(id), "避免貼出舊的失敗")
        XCTAssertNil(coordinator.failureFeedback(for: id))
    }

    func testPasteResetsAttach() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        await runOnce(id, .failed(step: 0))

        coordinator.didPasteFeedback(for: id)
        XCTAssertFalse(coordinator.attachesFailure(id))

        coordinator.setAttachesFailure(true, for: id)
        coordinator.toggleRun(id)
        await runner(2)
        XCTAssertFalse(coordinator.attachesFailure(id), "新的檢查開始時重設")
    }

    func testFailureFeedbackUsesStepTail() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        func step(_ check: ProjectCheck, _ state: TaskCheckStep.StepState, tail: String = "") -> TaskCheckStep {
            TaskCheckStep(checkID: check.id, name: check.name, command: check.command, state: state, outputTail: tail)
        }

        answer(id)
        await finish(await runner(1), .failed(step: 0), id,
                     steps: [step(build, .failed(exitCode: 2), tail: "error: x"), step(unitTest, .skipped)])
        await settle(id)
        XCTAssertEqual(coordinator.failureFeedback(for: id), CheckFailureFeedback(
            name: "建置", command: "make", exitCode: 2, timeoutMinutes: nil, outputTail: "error: x"))

        coordinator.toggleRun(id)
        await finish(await runner(2), .failed(step: 1), id,
                     steps: [step(build, .passed), step(unitTest, .timedOut, tail: "still running")])
        await settle(id)
        XCTAssertEqual(coordinator.failureFeedback(for: id), CheckFailureFeedback(
            name: "測試", command: "make test", exitCode: nil, timeoutMinutes: 15, outputTail: "still running"))
    }

    // MARK: - 清理

    func testRemovedTaskCancelsAndDeletesLogs() async throws {
        try makeCoordinator(settings: twoChecks)
        let id = try await makeTask("Fix Login")
        answer(id)
        let running = await runner(1)
        let logDirectory = logRoot.appendingPathComponent(id.rawValue.uuidString)
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let logFile = logDirectory.appendingPathComponent(TaskCheckPlan.logFileName(step: 0, checkID: build.id))
        try Data("輸出".utf8).write(to: logFile)
        XCTAssertEqual(coordinator.logURL(for: id, step: 0), logFile)
        XCTAssertNil(coordinator.logURL(for: id, step: 1), "檔案不存在時回傳 nil")

        await tasks.discard(id)
        coordinator.tasksDidChange()

        XCTAssertEqual(running?.cancelRequests, [false])
        XCTAssertFalse(coordinator.isRunningOrQueued(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: logDirectory.path))
    }
}

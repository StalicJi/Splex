import XCTest
@testable import Splex

/// socket 請求轉成任務操作：token 驗證、名稱與基底規則、上限、摘要與稽核（spec 4.2、4.6、6.3、6.4）。
@MainActor
final class ControlCommandHandlerTests: XCTestCase {
    private final class RecordingAuditLog: ControlAuditLog {
        var entries: [ControlAuditEntry] = []
        func record(_ entry: ControlAuditEntry) { entries.append(entry) }
    }

    private final class FakeActivity: ActivityHolding {
        var begins = 0
        var ends = 0
        func begin() { begins += 1 }
        func end() { ends += 1 }
    }

    private struct UnexpectedResponse: Error {}

    static let repositoryRoot = "/w/splex"
    static let requesterDirectory = "/w/splex/app"
    static let now = Date(timeIntervalSince1970: 1_792_670_400)

    private var engine = FakeTerminalEngine()
    private var git = FakeTaskGit()
    private var directories: Set<String> = [repositoryRoot, requesterDirectory]
    private var taskAgentStatus = AgentPaneStatus.busy
    private var refreshCount = 0
    private let audit = RecordingAuditLog()
    private let activity = FakeActivity()
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var registry: SessionTokenRegistry!
    private var handler: ControlCommandHandler!
    private var requesterWorkspace: WorkspaceID!
    private var requesterPane: PaneID!
    private var token: String!

    private func exists(_ path: String) -> Bool {
        directories.contains(path) || git.worktrees.contains(path)
    }

    override func setUp() async throws {
        git.mainWorktreeRoots = [Self.repositoryRoot: Self.repositoryRoot, Self.requesterDirectory: Self.repositoryRoot]
        workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { [unowned self] in exists($0) })
        tasks = TaskManager(
            workspaces: workspaces, git: git, document: TaskDocument(), save: { _ in },
            directoryExists: { [unowned self] in exists($0) }, now: { Self.now })
        registry = SessionTokenRegistry(isLive: { [unowned self] in workspaces.liveSession($0) != nil })

        // 請求者：一個分成左右兩格的 Workspace，token 屬於右邊那格（不是建立時的作用中窗格）。
        requesterWorkspace = try workspaces.createWorkspace(
            name: "主控", workingDirectory: Self.requesterDirectory, linkToProject: false)
        let firstPane = try XCTUnwrap(workspaces.workspace(requesterWorkspace)?.tabs.first?.activePaneID)
        workspaces.split(firstPane, placement: .right, in: requesterWorkspace)
        let tab = try XCTUnwrap(workspaces.workspace(requesterWorkspace)?.tabs.first)
        requesterPane = try XCTUnwrap(tab.paneSessions.keys.first { $0 != firstPane })
        token = try XCTUnwrap(registry.issue(for: try XCTUnwrap(tab.paneSessions[requesterPane])))

        let agentState = AgentStopState(
            agentPaneStatus: { [unowned self] _ in taskAgentStatus },
            workspaceStatus: { [unowned self] in workspaces.status(ofWorkspace: $0) },
            now: { Self.now })
        let taskWaits = AgentWaitCoordinator<TaskID, ControlTaskSummary>(
            poll: { [unowned self] id in
                tasks.task(id).map { task in
                    let evaluation = agentState.evaluate(task)
                    return (ControlCommandHandler.summary(of: task, evaluation: evaluation), evaluation.hasStopped)
                }
            },
            now: { Self.now },
            scheduleDeadline: { _, _ in },
            activity: activity)
        handler = ControlCommandHandler(
            registry: registry, workspaces: workspaces, tasks: tasks, agentState: agentState, taskWaits: taskWaits,
            refreshAgents: { [unowned self] completion in
                refreshCount += 1
                completion()
            },
            log: audit, activity: activity)
    }

    private func request(_ command: ControlCommand, token: String? = nil, cwd: String = requesterDirectory) -> ControlRequest {
        ControlRequest(version: ControlProtocol.version, token: token ?? self.token, cwd: cwd, command: command)
    }

    private func newTask(
        name: String = "fix-login", prompt: String = "把登入修好", base: String? = nil, repo: String? = nil,
        agentType: TaskAgent = .claude, cwd: String = requesterDirectory
    ) -> ControlRequest {
        request(
            .taskNew(TaskNewArguments(name: name, prompt: prompt, base: base, repo: repo, agentType: agentType)), cwd: cwd)
    }

    private func createdSummary(_ response: ControlResponse, file: StaticString = #filePath, line: UInt = #line) throws
        -> ControlTaskSummary {
        guard case .task(let summary) = response else {
            XCTFail("預期建立成功：\(response)", file: file, line: line)
            throw UnexpectedResponse()
        }
        return summary
    }

    private func assertFailure(
        _ response: ControlResponse, _ code: ControlErrorCode, containing text: String? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .failure(let actualCode, let message) = response else {
            return XCTFail("預期 \(code.rawValue)：\(response)", file: file, line: line)
        }
        XCTAssertEqual(actualCode, code, message, file: file, line: line)
        if let text { XCTAssertTrue(message.contains(text), "「\(message)」應包含「\(text)」", file: file, line: line) }
    }

    // MARK: - 授權與版本

    func testUnknownTokenIsUnauthorized() async {
        let response = await handler.handle(request(.taskList, token: String(repeating: "0", count: 64)))
        assertFailure(response, .unauthorized, containing: "這個終端機沒有 Splex 的授權，請在 Splex 開啟的終端機裡執行。")
    }

    func testTokenOfClosedTerminalIsUnauthorized() async {
        workspaces.terminateSessions(in: requesterWorkspace)

        let response = await handler.handle(newTask())

        assertFailure(response, .unauthorized)
        XCTAssertTrue(tasks.tasks.isEmpty)
    }

    func testUnsupportedVersion() async {
        var unsupported = request(.taskList, token: "不檢查")
        unsupported.version = ControlProtocol.version + 1

        let response = await handler.handle(unsupported)

        assertFailure(
            response, .unsupported,
            containing: "App 支援協定 \(ControlProtocol.version)，請求是 \(ControlProtocol.version + 1)；請重開 Splex")
    }

    // MARK: - task.new

    func testTaskNewRecordsOriginAndKeepsSelection() async throws {
        let selected = workspaces.selectedWorkspace?.id

        let summary = try createdSummary(await handler.handle(newTask()))

        let task = try XCTUnwrap(tasks.tasks.first)
        XCTAssertEqual(summary.id, task.id.description)
        XCTAssertEqual(summary.branch, "task/fix-login")
        XCTAssertEqual(summary.state, "working")
        XCTAssertEqual(summary.openedBy, OpenedBy(workspaceName: "主控"))
        XCTAssertEqual(task.origin, TaskOrigin(workspaceID: requesterWorkspace, paneID: requesterPane, workspaceName: "主控"))
        XCTAssertEqual(task.repositoryRoot, Self.repositoryRoot)
        XCTAssertEqual(task.baseBranch, "main", "沒給 --base 時用主工作目錄目前的 branch")
        XCTAssertEqual(task.prompt, "把登入修好")
        XCTAssertEqual(workspaces.selectedWorkspace?.id, selected, "CLI 開任務不切換畫面")
        XCTAssertEqual(activity.begins, 1, "建立期間持有 App Nap 的 activity")
        XCTAssertEqual(activity.ends, 1)
    }

    func testTaskNewIgnoresCallerCancellation() async throws {
        let caller = Task { await handler.handle(newTask()) }
        caller.cancel()

        let response = await caller.value

        _ = try createdSummary(response)
        XCTAssertEqual(tasks.tasks.count, 1, "斷線不會讓建到一半的任務被回滾")
    }

    func testWorktreeCwdResolvesToMainRepository() async throws {
        let worktree = "/w/splex.worktrees/other"
        git.mainWorktreeRoots[worktree] = Self.repositoryRoot

        _ = try createdSummary(await handler.handle(newTask(cwd: worktree)))

        XCTAssertEqual(tasks.tasks.first?.repositoryRoot, Self.repositoryRoot)
    }

    func testRepoArgumentOverridesCwd() async throws {
        let other = "/w/other"
        git.mainWorktreeRoots[other] = other
        directories.insert(other)

        _ = try createdSummary(await handler.handle(newTask(repo: other, cwd: "/tmp")))

        XCTAssertEqual(tasks.tasks.first?.repositoryRoot, other)
    }

    func testBaseMustBeLocalNonTaskBranch() async throws {
        git.branches = ["main", "develop", "task/x"]
        let message = "基底必須是主工作目錄的本機 branch，不能用任務 branch；子任務一律從主工作目錄的 branch 分出。"

        for base in ["v1.0", "origin/main", "task/x", "nope", "-main"] {
            assertFailure(await handler.handle(newTask(base: base)), .invalidDraft, containing: message)
        }
        XCTAssertFalse(git.callNames().contains("addWorktree"))

        _ = try createdSummary(await handler.handle(newTask(base: "develop")))
        XCTAssertEqual(tasks.tasks.first?.baseBranch, "develop")
    }

    func testNameWithNewlineOrTooLongIsInvalid() async throws {
        for name in ["fix\nlogin", "fix\tlogin", "   ", String(repeating: "x", count: 101)] {
            assertFailure(await handler.handle(newTask(name: name)), .invalidDraft)
        }
        XCTAssertFalse(git.callNames().contains("addWorktree"))

        let longest = try createdSummary(await handler.handle(newTask(name: "  " + String(repeating: "字", count: 100) + "  ")))
        XCTAssertEqual(longest.name.count, 100, "去掉前後空白後以字元計算")
    }

    func testPromptOver64KiBIsTooLarge() async {
        let prompt = String(repeating: "a", count: ControlProtocol.maxPromptBytes + 1)

        assertFailure(await handler.handle(newTask(prompt: prompt)), .tooLarge)
        XCTAssertTrue(tasks.tasks.isEmpty)
    }

    func testNotARepository() async {
        let response = await handler.handle(newTask(cwd: "/tmp/plain"))

        assertFailure(response, .notARepository, containing: "/tmp/plain")
        XCTAssertTrue(tasks.tasks.isEmpty)
    }

    func testGitFailureIsReported() async {
        git.fail("addWorktree", with: GitError.commandFailed(stderr: "fatal: 磁碟已滿"))

        assertFailure(await handler.handle(newTask()), .gitFailed, containing: "磁碟已滿")
    }

    func testLimitReachedListsTasks() async throws {
        for index in 1...TaskManager.cliTaskLimit {
            _ = try createdSummary(await handler.handle(newTask(name: "cli \(index)")))
        }
        tasks.startReview(try XCTUnwrap(tasks.tasks.first).id)

        let response = await handler.handle(newTask(name: "cli 6"))

        assertFailure(response, .limitReached, containing: "已有 5 個由 CLI 開啟的任務：")
        assertFailure(response, .limitReached, containing: "cli 1（reviewing）")
        assertFailure(response, .limitReached, containing: "cli 5（working）")
        XCTAssertEqual(tasks.tasks.count, TaskManager.cliTaskLimit)
    }

    func testTaskNewAuditCarriesPeerPID() async throws {
        var sent = newTask()
        sent.peerPID = 4242

        _ = try createdSummary(await handler.handle(sent))

        XCTAssertEqual(audit.entries.first?.peerPID, 4242)
    }

    func testTaskNewRecordsAudit() async throws {
        let sessionID = try XCTUnwrap(workspaces.workspace(requesterWorkspace)?.tabs.first?.paneSessions[requesterPane])

        _ = try createdSummary(await handler.handle(newTask()))
        _ = await handler.handle(newTask(name: "second", base: "nope"))

        XCTAssertEqual(audit.entries.count, 2)
        let created = try XCTUnwrap(audit.entries.first)
        XCTAssertEqual(created.requester, sessionID)
        XCTAssertEqual(created.openerWorkspaceName, "主控")
        XCTAssertNil(created.peerPID)
        XCTAssertEqual(created.name, "fix-login")
        XCTAssertEqual(created.prompt, "把登入修好")
        XCTAssertEqual(created.branch, "task/fix-login")
        XCTAssertEqual(created.agentType, .claude)
        XCTAssertTrue(created.outcome.contains(try XCTUnwrap(tasks.tasks.first).id.description), created.outcome)
        let rejected = try XCTUnwrap(audit.entries.last)
        XCTAssertEqual(rejected.name, "second")
        XCTAssertNil(rejected.branch)
        XCTAssertTrue(rejected.outcome.contains("invalid_draft"), rejected.outcome)
    }

    func testTaskNewCreatesCodexTask() async throws {
        let summary = try createdSummary(await handler.handle(newTask(agentType: .codex)))

        XCTAssertEqual(summary.agentType, .codex)
        XCTAssertEqual(try XCTUnwrap(tasks.tasks.first).agentType, .codex)
    }

    // MARK: - list／status

    func testListAndStatusSummaries() async throws {
        let cli = try createdSummary(await handler.handle(newTask()))
        let manualID = try await tasks.create(TaskManager.Draft(
            repositoryRoot: Self.repositoryRoot, baseBranch: "main", name: "manual", prompt: "手動"))
        taskAgentStatus = .waiting("等你授權")

        guard case .tasks(let list) = await handler.handle(request(.taskList)) else { return XCTFail("預期任務清單") }

        XCTAssertEqual(list.map(\.id), [cli.id, manualID.description])
        XCTAssertEqual(list.map(\.openedBy), [OpenedBy(workspaceName: "主控"), nil])
        XCTAssertEqual(list.map(\.agent), ["waiting", "waiting"])
        XCTAssertEqual(list.map(\.reason), ["等你授權", "等你授權"])

        tasks.startReview(manualID)
        guard case .task(let status) = await handler.handle(request(.taskStatus(id: manualID.description))) else {
            return XCTFail("預期單一任務")
        }
        XCTAssertEqual(status.name, "manual")
        XCTAssertEqual(status.state, "reviewing")
        XCTAssertEqual(status.agent, "waiting")
        XCTAssertNil(status.openedBy)
        XCTAssertEqual(status.createdAt, Self.now)
    }

    func testListAndStatusReportAgentType() async throws {
        let claudeID = try createdSummary(await handler.handle(newTask(name: "a"))).id
        let codexID = try createdSummary(await handler.handle(newTask(name: "b", agentType: .codex))).id

        guard case .tasks(let list) = await handler.handle(request(.taskList)) else { return XCTFail("預期任務清單") }
        XCTAssertEqual(list.map(\.agentType), [.claude, .codex])

        guard case .task(let claudeStatus) = await handler.handle(request(.taskStatus(id: claudeID))),
              case .task(let codexStatus) = await handler.handle(request(.taskStatus(id: codexID)))
        else { return XCTFail("預期單一任務") }
        XCTAssertEqual(claudeStatus.agentType, .claude)
        XCTAssertEqual(codexStatus.agentType, .codex)
    }

    func testStatusUnknownIDIsNotFound() async {
        let id = TaskID().description

        assertFailure(await handler.handle(request(.taskStatus(id: id))), .notFound, containing: id)
        assertFailure(await handler.handle(request(.taskStatus(id: "not-a-uuid"))), .badRequest)
    }

    // MARK: - wait

    func testWaitRefreshesAgentsBeforeAnswering() async throws {
        let created = try createdSummary(await handler.handle(newTask()))
        taskAgentStatus = .waiting("等你授權")
        let gone = TaskID().description

        let (waiterID, result) = await handler.startWait(request(.taskWait(ids: [created.id, gone], timeout: 1800)))

        XCTAssertNotNil(waiterID)
        XCTAssertEqual(refreshCount, 1, "登記前先讓 AgentMonitor 讀一次")
        guard case .wait(let wait) = await result.value else { return XCTFail("預期等待結果") }
        XCTAssertEqual(wait.tasks.map(\.id), [created.id])
        XCTAssertEqual(wait.tasks.first?.agent, "waiting")
        XCTAssertEqual(wait.gone, [gone])
        XCTAssertFalse(wait.timedOut)
    }

    func testWaitGoneEchoesIDsAsSent() async throws {
        let lowercase = TaskID().description.lowercased()
        let mixed = TaskID().description.lowercased()
        let (_, result) = await handler.startWait(request(.taskWait(ids: [lowercase, mixed, lowercase.uppercased()], timeout: 10)))

        guard case .wait(let wait) = await result.value else { return XCTFail("預期等待結果") }
        XCTAssertEqual(wait.gone, [lowercase, mixed], "gone 照呼叫端送的拼法回，重複的 ID 保留第一次的拼法")
    }

    func testWaitThroughHandleAndBadIDs() async throws {
        let created = try createdSummary(await handler.handle(newTask()))
        taskAgentStatus = .busy

        guard case .wait(let wait) = await handler.handle(request(.taskWait(ids: [created.id], timeout: 0))) else {
            return XCTFail("預期等待結果")
        }
        XCTAssertTrue(wait.timedOut, "timeout 0 只檢查一次")

        let (waiterID, result) = await handler.startWait(request(.taskWait(ids: ["bad"], timeout: 10)))
        XCTAssertNil(waiterID)
        assertFailure(await result.value, .badRequest)
        let tooMany = (0...ControlProtocol.maxWaitIDs).map { _ in TaskID().description }
        assertFailure(await handler.handle(request(.taskWait(ids: tooMany, timeout: 10))), .badRequest)
        assertFailure(await handler.handle(request(.taskWait(ids: [], timeout: 10))), .badRequest)
        assertFailure(await handler.handle(request(.taskWait(ids: [created.id], timeout: -1))), .badRequest)
        let (_, unauthorized) = await handler.startWait(request(.taskWait(ids: [created.id], timeout: 10), token: "x"))
        assertFailure(await unauthorized.value, .unauthorized)
    }
}

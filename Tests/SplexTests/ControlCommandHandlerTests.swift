import XCTest
@testable import Splex

/// socket 請求轉成任務與 Tab agent 操作：token 驗證、名稱與基底規則、上限、摘要、ID 種類、等待路由與稽核
/// （Agent CLI spec 4.2、4.6、6.3、6.4；Tab agent CLI spec 4.4–4.6、5、6.3–6.5、6.7）。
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
    private var monitor: AgentMonitor?
    private let claudeStop = ClaudeStopFixture()
    private var taskAgentStatus = AgentPaneStatus.busy
    /// 所有 Tab agent 窗格的狀態；預設前景不是 agent（假 Session 前景有程式，所以評估成 starting）。
    private var tabAgentStatus = AgentPaneStatus.none
    /// 所有 Tab agent 最後一輪的完整回覆（`AgentMonitor.lastReply(ofTabAgent:)`）。
    private var tabAgentReply: String?
    /// 所有任務 agent 最後一輪的完整回覆（`AgentMonitor.lastReply(of:)`）。
    private var taskAgentReply: String?
    /// `TabAgentLauncher` 建立紀錄時用的時間。
    private var launchTime = now
    private var refreshCount = 0
    /// `AgentMonitor` 重讀狀態時發生的事。
    private var onRefresh: (() -> Void)?
    private let audit = RecordingAuditLog()
    private let activity = FakeActivity()
    private var workspaces: WorkspaceManager!
    private var tasks: TaskManager!
    private var registry: SessionTokenRegistry!
    private var taskWaits: AgentWaitCoordinator<TaskID, ControlTaskSummary>!
    private var tabWaits: AgentWaitCoordinator<TabAgentID, ControlTabAgentSummary>!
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
            claudeStopRunner: claudeStop, directoryExists: { [unowned self] in exists($0) },
            locateConversation: { _ in nil })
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

        // 和 ControlServiceAssembly 相同的接法，只是窗格狀態改成測試可控的屬性。
        let agentState = AgentStopState(
            agentPaneStatus: { [unowned self] task in monitor?.paneStatus(of: task) ?? taskAgentStatus },
            workspaceStatus: { [unowned self] in workspaces.status(ofWorkspaceExcludingTabAgents: $0) },
            tabPaneStatus: { [unowned self] tab in monitor?.paneStatus(ofTabAgent: tab) ?? tabAgentStatus },
            tabSessionStatus: { [unowned self] tab in
                workspaces.location(ofTabAgent: tab).map { workspaces.status(of: $0.sessionID, in: $0.workspaceID) }
            },
            now: { Self.now })
        let summaries = AgentSummaries(
            workspaces: workspaces, agentState: agentState, tabPaneStatus: { [unowned self] tab in monitor?.paneStatus(ofTabAgent: tab) ?? tabAgentStatus },
            tabLastReply: { [unowned self] tab in monitor?.lastReply(ofTabAgent: tab) ?? tabAgentReply },
            taskLastReply: { [unowned self] task in monitor?.lastReply(of: task) ?? taskAgentReply })
        taskWaits = AgentWaitCoordinator<TaskID, ControlTaskSummary>(
            poll: { [unowned self] in tasks.task($0).map(summaries.task) },
            now: { Self.now },
            scheduleDeadline: { _, _ in },
            activity: activity)
        tabWaits = AgentWaitCoordinator<TabAgentID, ControlTabAgentSummary>(
            poll: { [unowned self] in workspaces.tabAgent($0).flatMap(summaries.tab) },
            now: { Self.now },
            scheduleDeadline: { _, _ in },
            activity: activity)
        let launcher = TabAgentLauncher(
            workspaces: workspaces, inspectProcess: { _ in nil }, now: { [unowned self] in launchTime })
        handler = ControlCommandHandler(
            registry: registry, workspaces: workspaces, tasks: tasks, summaries: summaries, taskWaits: taskWaits,
            tabWaits: tabWaits, launcher: launcher, closer: TabAgentCloser(workspaces: workspaces, agentState: agentState),
            discarder: TaskDiscarder(tasks: tasks, workspaces: workspaces, agentState: agentState),
            refreshAgents: { [unowned self] completion in
                refreshCount += 1
                onRefresh?()
                if let monitor { monitor.refresh(completion: completion) } else { completion() }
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

    private func failureMessage(_ response: ControlResponse) -> String? {
        guard case .failure(_, let message) = response else { return nil }
        return message
    }

    private func newTab(
        name: String = "write-tests", prompt: String = "幫 LoginViewModel 補單元測試", agentType: TaskAgent = .claude,
        cwd: String = requesterDirectory
    ) -> ControlRequest {
        request(.tabNew(TabNewArguments(name: name, prompt: prompt, agentType: agentType)), cwd: cwd)
    }

    private func createdTab(_ response: ControlResponse, file: StaticString = #filePath, line: UInt = #line) throws
        -> ControlTabCreated {
        guard case .tabCreated(let created) = response else {
            XCTFail("預期開啟成功：\(response)", file: file, line: line)
            throw UnexpectedResponse()
        }
        return created
    }

    /// 使用者在畫面上關掉 Tab agent 所在的 Tab。
    private func closeTab(of tabAgentID: String) throws {
        let record = try XCTUnwrap(workspaces.tabAgents.first { $0.id.description == tabAgentID })
        let location = try XCTUnwrap(workspaces.location(ofTabAgent: record))
        let tab = try XCTUnwrap(workspaces.workspace(location.workspaceID)?.tabs[location.tabNumber - 1])
        workspaces.closeTab(tab.id, in: location.workspaceID)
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

    func testWorktreeSetupFailureReturnsStepAndReasonToCLI() async {
        workspaces.saveWorktreeSetup(WorktreeSetup(links: ["../outside"]), forRepository: Self.repositoryRoot)

        let response = await handler.handle(newTask())

        assertFailure(response, .internal, containing: "連結「../outside」失敗")
        assertFailure(response, .internal, containing: "相對路徑")
        XCTAssertEqual(audit.entries.last?.outcome, "rejected internal: Worktree 初始化失敗")
        XCTAssertTrue(tasks.tasks.isEmpty)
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

    /// agent 停下來時 task status 與 task wait 附上最後的回覆，太長時截斷。
    func testTaskReplyIsReturnedByStatusAndWait() async throws {
        let created = try createdSummary(await handler.handle(newTask(agentType: .codex)))
        XCTAssertNil(created.lastReply)

        taskAgentStatus = .idle
        taskAgentReply = "完成：\n- 修好登入"
        guard case .task(let status) = await handler.handle(request(.taskStatus(id: created.id))) else {
            return XCTFail("預期單一任務")
        }
        XCTAssertEqual(status.lastReply, "完成：\n- 修好登入")
        let (_, waiting) = await handler.startWait(request(.taskWait(ids: [created.id], timeout: 10)))
        guard case .wait(let result) = await waiting.value else { return XCTFail("預期 task wait 結果") }
        XCTAssertEqual(result.tasks.map(\.lastReply), ["完成：\n- 修好登入"])

        taskAgentReply = String(repeating: "長", count: AgentSummaries.maxReplyLength + 1)
        guard case .task(let long) = await handler.handle(request(.taskStatus(id: created.id))) else {
            return XCTFail("預期單一任務")
        }
        XCTAssertTrue(try XCTUnwrap(long.lastReply).hasSuffix(AgentSummaries.clippedReplyNotice))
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

    // MARK: - tab.new

    func testTabNewOpensTabInRequesterWorkspace() async throws {
        let selectedWorkspace = workspaces.selectedWorkspace?.id
        let selectedTab = workspaces.workspace(requesterWorkspace)?.selectedTab?.id
        let sessionID = try XCTUnwrap(workspaces.workspace(requesterWorkspace)?.tabs.first?.paneSessions[requesterPane])

        let created = try createdTab(await handler.handle(newTab()))

        let record = try XCTUnwrap(workspaces.tabAgents.first)
        XCTAssertEqual(created.tab.id, record.id.description)
        XCTAssertEqual(created.tab.name, "write-tests")
        XCTAssertEqual(created.tab.agentType, .claude)
        XCTAssertEqual(created.tab.workingDirectory, WorkspaceManager.canonicalPath(Self.requesterDirectory))
        XCTAssertEqual(created.tab.workspaceName, "主控")
        XCTAssertEqual(created.tab.tabNumber, 2)
        XCTAssertEqual(created.tab.agent, "starting")
        XCTAssertEqual(created.tab.openedBy, OpenedBy(workspaceName: "主控"))
        XCTAssertEqual(created.next, "splex tab wait \(record.id) --timeout 540")
        XCTAssertEqual(
            created.note,
            ControlCommandLine.tabAgentHints(id: created.tab.id, agentType: .claude, workspaceName: "主控", tabNumber: 2).note)
        XCTAssertEqual(record.origin, TaskOrigin(workspaceID: requesterWorkspace, paneID: requesterPane, workspaceName: "主控"))
        XCTAssertEqual(workspaces.selectedWorkspace?.id, selectedWorkspace, "CLI 開 Tab 不切換 Workspace")
        XCTAssertEqual(workspaces.workspace(requesterWorkspace)?.selectedTab?.id, selectedTab, "背景開 Tab，不搶走使用者正在看的 Tab")

        XCTAssertEqual(audit.entries.count, 1)
        let entry = try XCTUnwrap(audit.entries.first)
        XCTAssertEqual(entry.kind, .tab)
        XCTAssertEqual(entry.requester, sessionID)
        XCTAssertEqual(entry.openerWorkspaceName, "主控")
        XCTAssertEqual(entry.name, "write-tests")
        XCTAssertEqual(entry.agentType, .claude)
        XCTAssertEqual(entry.paneID, record.paneID)
        XCTAssertNil(entry.branch)
        XCTAssertTrue(entry.outcome.contains(record.id.description), entry.outcome)
    }

    func testTabNewValidationCodes() async {
        let blankName = await handler.handle(newTab(name: "   "))
        let tooLarge = await handler.handle(newTab(prompt: String(repeating: "a", count: ControlProtocol.maxPromptBytes + 1)))
        let missingDirectory = await handler.handle(newTab(cwd: "/w/missing"))

        assertFailure(blankName, .invalidDraft)
        assertFailure(tooLarge, .tooLarge)
        XCTAssertEqual(failureMessage(tooLarge), "描述超過 64 KiB。")
        assertFailure(missingDirectory, .badRequest)
        XCTAssertEqual(failureMessage(missingDirectory), "工作目錄不存在或不是資料夾：/w/missing")
        XCTAssertTrue(workspaces.tabAgents.isEmpty)
        XCTAssertEqual(workspaces.workspace(requesterWorkspace)?.tabs.count, 1, "沒有開出任何 Tab")
        XCTAssertEqual(audit.entries.map(\.kind), [.tab, .tab, .tab], "被拒的請求也記稽核")
        XCTAssertEqual(audit.entries.map(\.paneID), [nil, nil, nil])
        XCTAssertEqual(
            audit.entries.map { $0.outcome.components(separatedBy: ":").first },
            ["rejected invalid_draft", "rejected too_large", "rejected bad_request"])
    }

    func testPromptOfExactly64KiBIsAccepted() async throws {
        let prompt = String(repeating: "a", count: ControlProtocol.maxPromptBytes)

        _ = try createdTab(await handler.handle(newTab(prompt: prompt)))

        let environment = try XCTUnwrap(engine.createdSessions.last?.configuration.environment)
        XCTAssertEqual(
            environment[TaskManager.promptEnvironmentKey], TabAgentBrief.launchPrompt(description: prompt, name: "write-tests"),
            "描述剛好 64 KiB 也接受，後面接上說明段落")
    }

    func testTabLimitMessageListsLocations() async throws {
        for index in 1...TabAgentLauncher.limit {
            launchTime = Self.now.addingTimeInterval(TimeInterval(index))
            _ = try createdTab(await handler.handle(newTab(name: "tab-\(index)")))
        }

        let response = await handler.handle(newTab(name: "tab-6"))

        let lines = (1...TabAgentLauncher.limit).map { "tab-\($0)：主控 第 \($0 + 1) 個 Tab（starting）" }
        assertFailure(response, .limitReached)
        XCTAssertEqual(
            failureMessage(response),
            (["已有 5 個由 CLI 開啟的 Tab agent："] + lines + ["請先用 splex tab close <ID> 關掉你開的、已經用完的 Tab，其他的請使用者關掉後再開"]).joined(separator: "\n"))
        XCTAssertEqual(workspaces.tabAgents.count, TabAgentLauncher.limit)
    }

    func testCodexSameDirectoryMessage() async throws {
        _ = try createdTab(await handler.handle(newTab(name: "first", agentType: .codex)))

        let response = await handler.handle(newTab(name: "second", agentType: .codex))

        assertFailure(response, .invalidDraft)
        let directory = WorkspaceManager.canonicalPath(Self.requesterDirectory)
        XCTAssertEqual(
            failureMessage(response),
            "這個目錄已經有 codex 在跑（\(directory)），Splex 分不出同一個目錄裡兩個 codex 的狀態；請改用 splex task new（另開 worktree）或 --agent claude。")
        XCTAssertEqual(workspaces.tabAgents.count, 1)
    }

    func testLaunchFailureIsInternal() async {
        engine.failNextSession = true

        let response = await handler.handle(newTab())

        assertFailure(response, .internal, containing: "新 Tab 的終端機啟動失敗，已關閉這個 Tab：")
        XCTAssertTrue(workspaces.tabAgents.isEmpty)
        XCTAssertEqual(workspaces.workspace(requesterWorkspace)?.tabs.count, 1)
    }

    // MARK: - tab.list／tab.status

    func testTabStatusAndList() async throws {
        let first = try createdTab(await handler.handle(newTab(name: "a"))).tab
        launchTime = Self.now.addingTimeInterval(-60)
        let second = try createdTab(await handler.handle(newTab(name: "b"))).tab

        guard case .tabAgent(let status) = await handler.handle(request(.tabStatus(id: first.id))) else {
            return XCTFail("預期單一 Tab agent")
        }
        XCTAssertEqual(status, first)
        guard case .tabAgents(let list) = await handler.handle(request(.tabList)) else { return XCTFail("預期 Tab agent 清單") }
        XCTAssertEqual(list.map(\.id), [second.id, first.id], "依建立時間排序")
        XCTAssertEqual(list.map(\.tabNumber), [3, 2])

        try closeTab(of: first.id)

        assertFailure(
            await handler.handle(request(.tabStatus(id: first.id))), .notFound,
            containing: "找不到 Tab agent \(first.id)（窗格可能已關閉）；用 splex tab list 查")
        guard case .tabAgents(let remaining) = await handler.handle(request(.tabList)) else {
            return XCTFail("預期 Tab agent 清單")
        }
        XCTAssertEqual(remaining.map(\.id), [second.id])
        XCTAssertEqual(remaining.first?.tabNumber, 2, "Tab 編號是查詢當下的位置")
        assertFailure(
            await handler.handle(request(.tabStatus(id: "not-a-uuid"))), .badRequest,
            containing: "Tab agent ID 必須是完整的 UUID：not-a-uuid")
    }

    /// codex 做完時 status 與 wait 附上最後的回覆，太長時截斷。
    func testCodexTabReplyIsReturnedByStatusAndWait() async throws {
        let created = try createdTab(await handler.handle(newTab(name: "review", agentType: .codex)))
        XCTAssertEqual(created.next, "splex tab wait \(created.tab.id) --timeout 540", "codex 也引導去背景 wait")
        XCTAssertNil(created.tab.lastReply)
        tabAgentStatus = .busy
        _ = await handler.handle(request(.tabStatus(id: created.tab.id)))

        tabAgentStatus = .idle
        tabAgentReply = "完成：\n- 改了 A"
        guard case .tabAgent(let status) = await handler.handle(request(.tabStatus(id: created.tab.id))) else {
            return XCTFail("預期單一 Tab agent")
        }
        XCTAssertEqual(status.lastReply, "完成：\n- 改了 A")
        let (_, waiting) = await handler.startWait(request(.tabWait(ids: [created.tab.id], timeout: 10)))
        guard case .tabWait(let result) = await waiting.value else {
            return XCTFail("預期 tab wait 結果")
        }
        XCTAssertEqual(result.tabs.map(\.lastReply), ["完成：\n- 改了 A"])

        tabAgentReply = String(repeating: "長", count: AgentSummaries.maxReplyLength + 1)
        guard case .tabAgent(let long) = await handler.handle(request(.tabStatus(id: created.tab.id))) else {
            return XCTFail("預期單一 Tab agent")
        }
        let clipped = try XCTUnwrap(long.lastReply)
        XCTAssertTrue(clipped.hasPrefix(String(repeating: "長", count: AgentSummaries.maxReplyLength)))
        XCTAssertTrue(clipped.hasSuffix(AgentSummaries.clippedReplyNotice))
    }

    func testClaudeBackgroundWorkerSuppliesTaskAndTabStatusAfterPIDChanges() async throws {
        let fixture = try ClaudeHomeFixture()
        defer { fixture.remove() }
        let monitor = AgentMonitor(manager: workspaces, activitySource: AgentActivitySource(home: fixture.home))
        self.monitor = monitor
        let task = try createdSummary(await handler.handle(newTask()))
        let tab = try createdTab(await handler.handle(newTab())).tab
        let taskWorkspace = try XCTUnwrap(tasks.tasks.first?.workspaceID)
        let taskSession = try XCTUnwrap(workspaces.workspace(taskWorkspace)?.sessions.keys.first)
        let tabRecord = try XCTUnwrap(workspaces.tabAgents.first)
        let tabSession = try XCTUnwrap(workspaces.location(ofTabAgent: tabRecord)?.sessionID)

        for (sessionID, clientPID, jobID) in [(taskSession, Int32(8101), "abc12345"), (tabSession, 8102, "def67890")] {
            let client = try XCTUnwrap(workspaces.liveSession(sessionID) as? FakeTerminalSession)
            client.codingAgent = .claude
            client.foregroundProcessID = clientPID
            client.foregroundArguments = ["/test/bin/claude", "attach", jobID]
        }

        try fixture.register(pid: 8201, sessionId: "task-reply", status: "busy", jobId: "abc12345")
        try fixture.register(pid: 8202, sessionId: "tab-reply", status: "busy", jobId: "def67890")
        let busy = await monitor.refreshedActivity(for: taskSession)
        XCTAssertEqual(busy?.status, .busy)
        XCTAssertEqual(workspaces.workspace(taskWorkspace)?.sessions[taskSession]?.claudeBackgroundJobID, "abc12345")
        XCTAssertEqual(workspaces.workspace(taskWorkspace)?.sessions[taskSession]?.agentConversation,
                       AgentConversation(agent: .claude, id: "task-reply"))
        try await assertBackgroundStatuses(task: task, tab: tab, agent: "running", paneStatus: .running)

        try fixture.register(pid: 8201, sessionId: "task-reply", status: "busy",
                             waitingFor: "permission prompt", jobId: "abc12345")
        try fixture.register(pid: 8202, sessionId: "tab-reply", status: "waiting",
                             waitingFor: "permission prompt", jobId: "def67890")
        let waiting = await monitor.refreshedActivity(for: taskSession)
        XCTAssertEqual(waiting?.status, .waiting("permission prompt"))
        try await assertBackgroundStatuses(task: task, tab: tab, agent: "waiting", paneStatus: .waiting)

        try fixture.unregister(pid: 8201)
        try fixture.unregister(pid: 8202)
        try fixture.register(pid: 8203, sessionId: "task-reply", status: "idle", jobId: "abc12345")
        try fixture.register(pid: 8204, sessionId: "tab-reply", status: "idle", jobId: "def67890")
        for sessionID in ["task-reply", "tab-reply"] {
            try fixture.appendTranscript(sessionId: sessionID, [
                ClaudeHomeFixture.assistantText("舊回覆"), ClaudeHomeFixture.userPrompt("最新問題"),
                ClaudeHomeFixture.assistantText("完成 \(sessionID)"),
            ])
        }
        let idle = await monitor.refreshedActivity(for: taskSession)
        XCTAssertEqual(idle?.status, .idle)
        // 回答完成提示沿用既有的 WAIT 顯示，使用者輸入後回到實際的 IDLE。
        for sessionID in [taskSession, tabSession] {
            guard case .agent(.answered) = workspaces.attention(for: sessionID)?.reason else {
                XCTFail("背景工作完成應有回答完成提示")
                continue
            }
            let client = try XCTUnwrap(workspaces.liveSession(sessionID))
            workspaces.terminalSessionDidReceiveUserInput(client)
        }
        try await assertBackgroundStatuses(task: task, tab: tab, agent: "idle", paneStatus: .idle,
                                           taskReply: "完成 task-reply", tabReply: "完成 tab-reply")

        // 紅燈時讓狀態斷言直接失敗，避免假的排程器一直等不會停止的 agent。
        guard monitor.activity(for: tabSession)?.isIdle == true else { return XCTFail("背景 Tab 應為 IDLE") }
        let (_, wait) = await handler.startWait(request(.tabWait(ids: [tab.id], timeout: 10)))
        guard case .tabWait(let result) = await wait.value else { return XCTFail("預期 tab wait 結果") }
        XCTAssertEqual(result.tabs.map(\.agent), ["idle"])
        XCTAssertEqual(result.tabs.map(\.lastReply), ["完成 tab-reply"])
    }

    private func assertBackgroundStatuses(
        task: ControlTaskSummary, tab: ControlTabAgentSummary, agent: String, paneStatus: SessionStatus,
        taskReply: String? = nil, tabReply: String? = nil
    ) async throws {
        guard case .task(let taskStatus) = await handler.handle(request(.taskStatus(id: task.id))),
              case .tabAgent(let tabStatus) = await handler.handle(request(.tabStatus(id: tab.id))) else {
            return XCTFail("預期 task status 與 tab status 結果")
        }
        XCTAssertEqual(taskStatus.agent, agent)
        XCTAssertEqual(tabStatus.agent, agent)
        XCTAssertEqual(taskStatus.lastReply, taskReply)
        XCTAssertEqual(tabStatus.lastReply, tabReply)
        let taskWorkspace = try XCTUnwrap(tasks.tasks.first?.workspaceID)
        XCTAssertEqual(workspaces.status(ofWorkspace: taskWorkspace), paneStatus)
        let tabRecord = try XCTUnwrap(workspaces.tabAgents.first)
        let location = try XCTUnwrap(workspaces.location(ofTabAgent: tabRecord))
        let workspace = try XCTUnwrap(workspaces.workspace(location.workspaceID))
        let agentTab = try XCTUnwrap(workspace.tabs.first { $0.paneSessions.values.contains(location.sessionID) })
        XCTAssertEqual(workspaces.status(of: agentTab, in: workspace.id), paneStatus)
        let cards = workspaces.agentPaneSummaries(in: workspace.id) { monitor?.activity(for: $0) }
        XCTAssertEqual(cards.first { $0.sessionID == location.sessionID }?.status, paneStatus)
    }

    // MARK: - tab.close（spec 4.8）

    /// 開一個 Tab agent，讓它忙過再停下來（剛啟動就 idle 的不算停下來）。
    private func finishedTab() async throws -> ControlTabAgentSummary {
        let tab = try createdTab(await handler.handle(newTab())).tab
        tabAgentStatus = .busy
        _ = await handler.handle(request(.tabStatus(id: tab.id)))
        tabAgentStatus = .idle
        return tab
    }

    func testTabCloseClosesOwnIdleTab() async throws {
        let tab = try await finishedTab()
        let record = try XCTUnwrap(workspaces.tabAgents.first)
        let location = try XCTUnwrap(workspaces.location(ofTabAgent: record))
        try simulateBackgroundAttach(location.sessionID)

        let response = await handler.handle(request(.tabClose(id: tab.id.lowercased())))

        XCTAssertEqual(response, .tabClosed(ControlTabClosed(id: tab.id, name: "write-tests", workspaceName: "主控")))
        XCTAssertEqual(refreshCount, 1, "關之前先讓 AgentMonitor 讀一次，不用舊狀態")
        XCTAssertTrue(workspaces.tabAgents.isEmpty)
        XCTAssertEqual(workspaces.workspace(requesterWorkspace)?.tabs.count, 1)
        let entry = try XCTUnwrap(audit.entries.last)
        XCTAssertEqual(entry.kind, .tabClose)
        XCTAssertEqual(entry.name, "write-tests")
        XCTAssertEqual(entry.outcome, "closed \(tab.id)")
        XCTAssertNotNil(entry.paneID)
        await assertClaudeStopped()
    }

    func testTabCloseRejectsBusyTab() async throws {
        let tab = try createdTab(await handler.handle(newTab())).tab
        tabAgentStatus = .waiting("等你授權")

        let response = await handler.handle(request(.tabClose(id: tab.id)))

        assertFailure(response, .agentNotStopped)
        XCTAssertEqual(
            failureMessage(response),
            "沒有關閉「write-tests」（主控 第 2 個 Tab）：agent 是 waiting（等你授權），確定停下來（idle 或 exited）才能關。還在工作就用 splex tab wait \(tab.id) 等它停下來；在等使用者或讀不到狀態時，請使用者到 Splex 查看。")
        XCTAssertEqual(workspaces.tabAgents.count, 1)
        XCTAssertEqual(audit.entries.last?.kind, .tabClose)
        XCTAssertEqual(audit.entries.last?.outcome.hasPrefix("rejected agent_not_stopped"), true, "被拒也記稽核")
    }

    /// 重讀狀態期間 agent 又開始工作：以重讀後的狀態為準。
    func testTabCloseUsesStatusReadByRefresh() async throws {
        let tab = try await finishedTab()
        onRefresh = { [unowned self] in tabAgentStatus = .busy }

        assertFailure(await handler.handle(request(.tabClose(id: tab.id))), .agentNotStopped, containing: "agent 是 running")
        XCTAssertEqual(workspaces.tabAgents.count, 1)
    }

    /// 重讀狀態期間使用者自己關掉了。
    func testTabCloseReportsTabClosedDuringRefresh() async throws {
        let tab = try createdTab(await handler.handle(newTab())).tab
        onRefresh = { [unowned self] in try? closeTab(of: tab.id) }

        assertFailure(await handler.handle(request(.tabClose(id: tab.id))), .notFound, containing: "找不到 Tab agent \(tab.id)")
    }

    func testTabCloseRejectsTabOpenedByAnotherTerminal() async throws {
        let tab = try await finishedTab()
        let sessions = try XCTUnwrap(workspaces.workspace(requesterWorkspace)?.tabs.first?.paneSessions)
        let otherSession = try XCTUnwrap(sessions.first { $0.key != requesterPane }?.value)
        let otherToken = try XCTUnwrap(registry.issue(for: otherSession))

        let response = await handler.handle(request(.tabClose(id: tab.id), token: otherToken))

        assertFailure(response, .forbidden)
        XCTAssertEqual(
            failureMessage(response),
            "「write-tests」（主控 第 2 個 Tab）不是這個終端機開的，不能關；請開它的 agent 關，或請使用者在畫面上關。")
        XCTAssertEqual(workspaces.tabAgents.count, 1)
    }

    func testTabCloseRejectsBadIDs() async throws {
        let task = try createdSummary(await handler.handle(newTask())).id

        assertFailure(await handler.handle(request(.tabClose(id: "bad"))), .badRequest, containing: "必須是完整的 UUID：bad")
        assertFailure(await handler.handle(request(.tabClose(id: task))), .badRequest, containing: "是任務 ID")
        assertFailure(await handler.handle(request(.tabClose(id: TabAgentID().description))), .notFound)
        XCTAssertEqual(tasks.tasks.count, 1)
    }

    // MARK: - task.discard

    /// CLI 開的任務，agent 做完一輪後閒置（看過它忙過，不受剛啟動的寬限影響）。
    private func finishedTask() async throws -> ControlTaskSummary {
        let task = try createdSummary(await handler.handle(newTask()))
        taskAgentStatus = .busy
        _ = await handler.handle(request(.taskStatus(id: task.id)))
        taskAgentStatus = .idle
        return task
    }

    func testTaskDiscardRemovesOwnSettledTask() async throws {
        let task = try await finishedTask()
        let workspaceID = try XCTUnwrap(tasks.tasks.first?.workspaceID)
        let sessionID = try XCTUnwrap(workspaces.workspace(workspaceID)?.sessions.keys.first)
        try simulateBackgroundAttach(sessionID)

        let response = await handler.handle(request(.taskDiscard(id: task.id.lowercased())))

        XCTAssertEqual(
            response, .taskDiscarded(ControlTaskDiscarded(id: task.id, name: "fix-login", branch: task.branch)))
        XCTAssertEqual(refreshCount, 1, "丟棄之前先讓 AgentMonitor 讀一次，不用舊狀態")
        XCTAssertTrue(tasks.tasks.isEmpty)
        XCTAssertTrue(git.callNames().contains("removeWorktree") && git.callNames().contains("deleteBranch"))
        XCTAssertEqual(activity.begins, activity.ends)
        let entry = try XCTUnwrap(audit.entries.last)
        XCTAssertEqual(entry.kind, .taskDiscard)
        XCTAssertEqual(entry.name, "fix-login")
        XCTAssertEqual(entry.branch, task.branch)
        XCTAssertEqual(entry.outcome, "discarded \(task.id)")
        await assertClaudeStopped()
    }

    func testTaskDiscardReportsHiddenEditAndInspectionFailure() async throws {
        let task = try await finishedTask()
        let current = try XCTUnwrap(tasks.tasks.first)
        let command = request(.taskDiscard(id: task.id))
        git.hiddenChangesValue = ["config/local.json"]
        let hidden = await handler.handle(command)
        assertFailure(hidden, .notDiscardable, containing: "worktree 有 1 個檔案的修改被 Git 標記隱藏，git status 看不到：config/local.json")
        XCTAssertTrue(failureMessage(hidden)?.contains("git update-index --no-assume-unchanged -- <檔案>") == true)
        XCTAssertTrue(failureMessage(hidden)?.contains("git update-index --no-skip-worktree -- <檔案>") == true)
        XCTAssertTrue(audit.entries.last?.outcome.hasPrefix("rejected not_discardable:") == true)

        git.hiddenChangesValue = []
        git.fail("hiddenWorktreeChanges", with: GitError.commandFailed(stderr: "fatal: cannot read index"))
        let failed = await handler.handle(command)
        assertFailure(failed, .gitFailed, containing: "原因：fatal: cannot read index。請排除後再試")
        XCTAssertTrue(audit.entries.last?.outcome.hasPrefix("rejected git_failed:") == true)
        XCTAssertEqual(tasks.task(current.id)?.state, current.state)
        XCTAssertNotNil(workspaces.workspace(current.workspaceID))
        XCTAssertTrue(git.worktrees.contains(current.worktreePath))
        XCTAssertTrue(git.existingBranches.contains(current.branch))
        XCTAssertFalse(tasks.isBusy(current.id))

        let success = await handler.handle(command)
        XCTAssertEqual(success, .taskDiscarded(ControlTaskDiscarded(id: task.id, name: current.name, branch: task.branch)))
    }

    func testTaskDiscardRechecksAgentAfterHiddenChangesQuery() async throws {
        try await assertDiscardRejectedAfterHiddenChangesQuery(.agentNotStopped, containing: "agent 是 running") { _ in
            taskAgentStatus = .busy
        }
    }

    func testTaskDiscardRechecksTabAgentsAfterHiddenChangesQuery() async throws {
        try await assertDiscardRejectedAfterHiddenChangesQuery(
            .notDiscardable, containing: "worktree 裡還有 1 個 Tab agent"
        ) { task in
            _ = try createdTab(await handler.handle(newTab(agentType: .codex, cwd: task.worktreePath)))
        }
    }

    private func assertDiscardRejectedAfterHiddenChangesQuery(
        _ code: ControlErrorCode, containing text: String, change: (TaskModel) async throws -> Void
    ) async throws {
        let task = try await finishedTask()
        let current = try XCTUnwrap(tasks.tasks.first)
        let gate = git.holdHiddenWorktreeChanges()
        let command = request(.taskDiscard(id: task.id))
        let discard = Task { await handler.handle(command) }
        defer { gate.release() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !gate.isWaiting && ContinuousClock.now < deadline { await Task.yield() }
        guard gate.isWaiting else { return XCTFail("丟棄應停在第一次隱藏修改查詢") }
        XCTAssertTrue(tasks.isBusy(current.id))

        try await change(current)
        gate.release()
        assertFailure(await discard.value, code, containing: text)
        XCTAssertFalse(tasks.isBusy(current.id))
        XCTAssertEqual(tasks.task(current.id), current)
        XCTAssertNotNil(workspaces.workspace(current.workspaceID))
        XCTAssertTrue(git.worktrees.contains(current.worktreePath))
        XCTAssertTrue(git.existingBranches.contains(current.branch))
    }

    private func simulateBackgroundAttach(_ sessionID: SessionID) throws {
        let client = try XCTUnwrap(workspaces.liveSession(sessionID) as? FakeTerminalSession)
        client.codingAgent = .claude
        client.foregroundArguments = ["claude", "attach", "abc12345"]
    }

    private func assertClaudeStopped() async {
        await fulfillment(of: [claudeStop.called], timeout: 2)
        let calls = await claudeStop.calls
        XCTAssertEqual(calls.map(\.arguments), [ClaudeStopFixture.expectedArguments])
    }

    func testTaskDiscardRejectsTaskOpenedByAnotherTerminal() async throws {
        let task = try await finishedTask()
        let sessions = try XCTUnwrap(workspaces.workspace(requesterWorkspace)?.tabs.first?.paneSessions)
        let otherSession = try XCTUnwrap(sessions.first { $0.key != requesterPane }?.value)
        let otherToken = try XCTUnwrap(registry.issue(for: otherSession))

        let response = await handler.handle(request(.taskDiscard(id: task.id), token: otherToken))

        assertFailure(response, .forbidden)
        XCTAssertEqual(
            failureMessage(response),
            "「fix-login」不是這個終端機用 splex task new 開的，不能丟棄；請開它的 agent 丟棄，或請使用者在 Splex 畫面上丟棄。")
        XCTAssertEqual(tasks.tasks.count, 1)
        XCTAssertEqual(audit.entries.last?.kind, .taskDiscard)
        XCTAssertEqual(audit.entries.last?.outcome.hasPrefix("rejected forbidden"), true, "被拒也記稽核")
    }

    func testTaskDiscardRejectsWorkingAgent() async throws {
        let task = try createdSummary(await handler.handle(newTask()))
        taskAgentStatus = .busy

        let response = await handler.handle(request(.taskDiscard(id: task.id)))

        assertFailure(response, .agentNotStopped)
        XCTAssertEqual(
            failureMessage(response),
            "沒有丟棄「fix-login」：agent 是 running，確定停下來（idle 或 exited）才能丟棄。還在工作就用 splex task wait \(task.id) 等它停下來；在等使用者或讀不到狀態時，請使用者到 Splex 查看。")
        XCTAssertEqual(tasks.tasks.count, 1)
        XCTAssertFalse(git.callNames().contains("uncommittedCount"), "agent 沒停就不必查 git")
    }

    /// 重讀狀態期間 agent 又開始工作：以重讀後的狀態為準。
    func testTaskDiscardUsesStatusReadByRefresh() async throws {
        let task = try await finishedTask()
        onRefresh = { [unowned self] in taskAgentStatus = .waiting("等你授權") }

        assertFailure(
            await handler.handle(request(.taskDiscard(id: task.id))), .agentNotStopped, containing: "agent 是 waiting（等你授權）")
        XCTAssertEqual(tasks.tasks.count, 1)
    }

    func testTaskDiscardRejectsUncommittedChanges() async throws {
        let task = try await finishedTask()
        git.uncommittedCountValue = 2

        let response = await handler.handle(request(.taskDiscard(id: task.id)))

        assertFailure(response, .notDiscardable)
        XCTAssertEqual(
            failureMessage(response),
            "沒有丟棄「fix-login」：worktree 有 2 個檔案還沒 commit（\(task.worktreePath)）。請先 commit 並合併；要放棄這些修改時，請使用者到 Splex 畫面上丟棄。")
        XCTAssertEqual(tasks.tasks.count, 1)
        XCTAssertFalse(git.callNames().contains("removeWorktree"))
    }

    func testTaskDiscardRejectsUnsettledCommits() async throws {
        let task = try await finishedTask()
        git.unsettledCommitCountValue = 3

        let response = await handler.handle(request(.taskDiscard(id: task.id)))

        assertFailure(response, .notDiscardable)
        XCTAssertEqual(
            failureMessage(response),
            "沒有丟棄「fix-login」：\(task.branch) 有 3 個 commit 既沒合併進 main、也還沒 push。用 merge 或 fast-forward 合併，或 push 到遠端（本機的 origin/… 追蹤分支要跟著更新）後再丟棄；squash 合併看不出已合併。要放棄這些修改時，請使用者到 Splex 畫面上丟棄。")
        XCTAssertEqual(tasks.tasks.count, 1)
    }

    /// 退回重做時在任務 worktree 開的 Tab agent：刪掉 worktree 會讓它失去工作目錄。
    func testTaskDiscardRejectsTabAgentInWorktree() async throws {
        let task = try await finishedTask()
        let tab = try createdTab(await handler.handle(newTab(agentType: .codex, cwd: task.worktreePath))).tab

        let response = await handler.handle(request(.taskDiscard(id: task.id)))

        assertFailure(response, .notDiscardable, containing: "worktree 裡還有 1 個 Tab agent，請先用 splex tab close <ID> 關掉")
        XCTAssertEqual(failureMessage(response)?.contains("\(tab.id)\twrite-tests：主控 第 2 個 Tab"), true)
        XCTAssertEqual(tasks.tasks.count, 1)
    }

    /// 清理中途失敗：任務停在 cleanupFailed，回報給 CLI；之後 CLI 不能再丟，要使用者到畫面上重試。
    func testTaskDiscardReportsCleanupFailure() async throws {
        let task = try await finishedTask()
        git.fail("removeWorktree")

        let response = await handler.handle(request(.taskDiscard(id: task.id)))

        assertFailure(response, .gitFailed, containing: "「fix-login」的 Workspace 已關閉，但清理停在 removeWorktree：")
        XCTAssertEqual(failureMessage(response)?.hasSuffix("任務還佔著名額，請使用者到 Splex 畫面上重試清理。"), true)
        guard case .cleanupFailed = tasks.tasks.first?.state else { return XCTFail("應停在 cleanupFailed") }

        assertFailure(
            await handler.handle(request(.taskDiscard(id: task.id))), .notDiscardable,
            containing: "任務目前是 cleanupFailed，不能用 CLI 丟棄")
    }

    func testTaskDiscardRejectsBadIDs() async throws {
        let tab = try createdTab(await handler.handle(newTab())).tab.id

        assertFailure(await handler.handle(request(.taskDiscard(id: "bad"))), .badRequest, containing: "必須是完整的 UUID：bad")
        assertFailure(await handler.handle(request(.taskDiscard(id: tab))), .badRequest, containing: "是 Tab agent ID")
        assertFailure(await handler.handle(request(.taskDiscard(id: TaskID().description))), .notFound)
        XCTAssertEqual(workspaces.tabAgents.count, 1)
    }

    // MARK: - --full-access

    func testFullAccessCodexTaskAndTabBypassApprovalsAndSandbox() async throws {
        _ = try createdSummary(await handler.handle(request(.taskNew(TaskNewArguments(
            name: "fix-login", prompt: "把登入修好", agentType: .codex, fullAccess: true)))))
        XCTAssertEqual(engine.createdSessions.last?.configuration.command, CodexFolderTrust.fullAccessLaunchCommand)
        XCTAssertEqual(audit.entries.last?.fullAccess, true)

        _ = try createdTab(await handler.handle(request(.tabNew(TabNewArguments(
            name: "write-tests", prompt: "補測試", agentType: .codex, fullAccess: true)))))
        XCTAssertEqual(engine.createdSessions.last?.configuration.command, CodexFolderTrust.fullAccessLaunchCommand)
        XCTAssertEqual(audit.entries.last?.fullAccess, true)

        _ = try createdSummary(await handler.handle(newTask(name: "plain", agentType: .codex)))
        XCTAssertEqual(engine.createdSessions.last?.configuration.command, CodexFolderTrust.launchCommand)
        XCTAssertEqual(audit.entries.last?.fullAccess, false)
    }

    /// 不信任 CLI 已經擋過：claude 沒有對應的啟動方式。
    func testFullAccessIsRejectedForClaude() async throws {
        let task = await handler.handle(request(.taskNew(TaskNewArguments(
            name: "fix-login", prompt: "把登入修好", agentType: .claude, fullAccess: true))))
        let tab = await handler.handle(request(.tabNew(TabNewArguments(
            name: "write-tests", prompt: "補測試", agentType: .claude, fullAccess: true))))

        assertFailure(task, .badRequest, containing: "--full-access 只能搭配 --agent codex")
        assertFailure(tab, .badRequest, containing: "--full-access 只能搭配 --agent codex")
        XCTAssertTrue(tasks.tasks.isEmpty)
        XCTAssertTrue(workspaces.tabAgents.isEmpty)
    }

    // MARK: - ID 種類（spec 4.6）

    func testIDKindIsCheckedBothWays() async throws {
        let taskA = try createdSummary(await handler.handle(newTask(name: "a"))).id
        let taskB = try createdSummary(await handler.handle(newTask(name: "b"))).id
        let tab = try createdTab(await handler.handle(newTab())).tab.id
        let taskHint = "是任務 ID，請用 splex task status／wait"
        let tabHint = "是 Tab agent ID，請用 splex tab status／wait"

        let tabStatus = await handler.handle(request(.tabStatus(id: taskA)))
        assertFailure(tabStatus, .badRequest)
        XCTAssertEqual(failureMessage(tabStatus), "\(taskA) \(taskHint)")
        let taskStatus = await handler.handle(request(.taskStatus(id: tab)))
        assertFailure(taskStatus, .badRequest)
        XCTAssertEqual(failureMessage(taskStatus), "\(tab) \(tabHint)")

        let (tabWaiter, tabWait) = await handler.startWait(
            request(.tabWait(ids: [tab, taskA, taskB.lowercased()], timeout: 10)))
        XCTAssertNil(tabWaiter, "有一個用錯就整批拒絕")
        let tabWaitResponse = await tabWait.value
        assertFailure(tabWaitResponse, .badRequest)
        XCTAssertEqual(failureMessage(tabWaitResponse), "\(taskA)、\(taskB.lowercased()) \(taskHint)", "列出全部用錯的 ID，照呼叫端的拼法")
        let taskWait = await handler.handle(request(.taskWait(ids: [taskA, tab], timeout: 10)))
        assertFailure(taskWait, .badRequest)
        XCTAssertEqual(failureMessage(taskWait), "\(tab) \(tabHint)")
        XCTAssertEqual(refreshCount, 0, "被拒的 wait 不讀狀態也不登記")
    }

    // MARK: - tab.wait

    func testTabWaitRoutesToTabCoordinator() async throws {
        let tab = try createdTab(await handler.handle(newTab())).tab
        tabAgentStatus = .waiting("等你授權")

        let (waiterID, result) = await handler.startWait(request(.tabWait(ids: [tab.id], timeout: 1800)))

        XCTAssertNotNil(waiterID)
        XCTAssertEqual(refreshCount, 1, "登記前先讓 AgentMonitor 讀一次")
        guard case .tabWait(let wait) = await result.value else { return XCTFail("預期 Tab agent 的等待結果") }
        XCTAssertEqual(wait.tabs.map(\.id), [tab.id])
        XCTAssertEqual(wait.tabs.first?.agent, "waiting")
        XCTAssertEqual(wait.tabs.first?.reason, "等你授權")
        XCTAssertEqual(wait.gone, [])
        XCTAssertFalse(wait.timedOut)
    }

    func testTabWaitRejectsBadArguments() async {
        let empty = await handler.handle(request(.tabWait(ids: [], timeout: 10)))
        assertFailure(empty, .badRequest)
        XCTAssertEqual(failureMessage(empty), "tab.wait 需要 1–32 個 Tab agent ID。")
        assertFailure(
            await handler.handle(request(.tabWait(ids: ["bad"], timeout: 10))), .badRequest,
            containing: "Tab agent ID 必須是完整的 UUID：bad")
        assertFailure(await handler.handle(request(.tabWait(ids: [TabAgentID().description], timeout: -1))), .badRequest)
        XCTAssertEqual(refreshCount, 0)
    }

    func testCancelWaitReachesTabCoordinator() async throws {
        let tab = try createdTab(await handler.handle(newTab())).tab
        tabAgentStatus = .busy
        let (waiterID, result) = await handler.startWait(request(.tabWait(ids: [tab.id], timeout: 1800)))

        handler.cancelWait(try XCTUnwrap(waiterID))

        guard case .tabWait(let wait) = await result.value else { return XCTFail("預期 Tab agent 的等待結果") }
        XCTAssertTrue(wait.timedOut, "取消時以當下狀態結束")
        XCTAssertEqual(wait.tabs.first?.agent, "running")
    }

    func testClosingTabDuringWaitReportsGone() async throws {
        let tab = try createdTab(await handler.handle(newTab())).tab
        tabAgentStatus = .busy
        let (_, result) = await handler.startWait(request(.tabWait(ids: [tab.id], timeout: 1800)))

        try closeTab(of: tab.id)
        tabWaits.check(now: Self.now)

        guard case .tabWait(let wait) = await result.value else { return XCTFail("預期 Tab agent 的等待結果") }
        XCTAssertEqual(wait.gone, [tab.id])
        XCTAssertEqual(wait.tabs, [])
        XCTAssertFalse(wait.timedOut, "Tab 關掉算停下來，不是逾時")
    }

    func testTabWaitKeepsCallerSpellingForGone() async throws {
        let id = try createdTab(await handler.handle(newTab())).tab.id
        try closeTab(of: id)

        let (_, result) = await handler.startWait(request(.tabWait(ids: [id.lowercased(), id.uppercased()], timeout: 10)))

        guard case .tabWait(let wait) = await result.value else { return XCTFail("預期 Tab agent 的等待結果") }
        XCTAssertEqual(wait.gone, [id.lowercased()], "gone 照呼叫端送的拼法回，重複的 ID 保留第一次的拼法")
        XCTAssertFalse(wait.timedOut)
    }

    // MARK: - 任務 worktree 裡的 Tab agent（spec 6.7）

    func testTaskReasonMentionsWorktreeTabAgents() async throws {
        let task = try createdSummary(await handler.handle(newTask()))
        _ = try createdTab(await handler.handle(newTab(name: "in-worktree", cwd: task.worktreePath)))
        _ = try createdTab(await handler.handle(newTab(name: "elsewhere")))
        taskAgentStatus = .waiting("等你授權")
        tabAgentStatus = .busy
        let notice = "這個 worktree 還有 1 個 Tab agent：主控 第 2 個 Tab（running）"

        guard case .task(let waiting) = await handler.handle(request(.taskStatus(id: task.id))) else {
            return XCTFail("預期單一任務")
        }
        XCTAssertEqual(waiting.agent, "waiting", "agent 仍是任務自己的 agent")
        XCTAssertEqual(waiting.reason, "等你授權；" + notice)
        guard case .wait(let wait) = await handler.handle(request(.taskWait(ids: [task.id], timeout: 0))) else {
            return XCTFail("預期等待結果")
        }
        XCTAssertFalse(wait.timedOut, "worktree 裡的 Tab agent 還在忙，不影響任務的 wait 是否停下")
        XCTAssertEqual(wait.tasks.first?.reason, "等你授權；" + notice)

        taskAgentStatus = .busy
        guard case .task(let busy) = await handler.handle(request(.taskStatus(id: task.id))) else {
            return XCTFail("預期單一任務")
        }
        XCTAssertEqual(busy.reason, notice, "原本沒有 reason 時只有提示")

        tabAgentStatus = .none
        guard case .task(let quiet) = await handler.handle(request(.taskStatus(id: task.id))) else {
            return XCTFail("預期單一任務")
        }
        XCTAssertNil(quiet.reason, "前景已不是 agent 的 Tab agent 不提示")
    }
}

extension ControlCommandHandlerTests {
    func testSocketHidesBotTasksAndRejectsMixedWaitBeforeRegistration() async throws {
        let bot = try await tasks.createBotTask(repository: Self.repositoryRoot, name: "Bot work", prompt: "測試", botName: "主程")
        let regular = try createdSummary(await handler.handle(newTask()))
        let root = try ControlSocketTestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let directory = URL(fileURLWithPath: root + "/control")
        guard case .ready(let socket) = ControlEndpoint.prepare(directory: directory) else {
            return XCTFail("測試 socket 未備妥。")
        }
        let server = ControlServer(socket: socket, handler: handler)
        defer { server.stop(); socket.close() }
        XCTAssertTrue(server.start())
        let rejected = "這是 Bot 的任務，請在 Splex 的 Bot 畫面查看"

        func exchange(_ command: ControlCommand) async throws -> ControlResponse {
            let request = request(command)
            return try await Task.detached {
                let client = try ControlTestClient(path: socket.path)
                try client.send(request)
                return try client.readResponse(for: command)
            }.value
        }

        guard case .tasks(let list) = try await exchange(.taskList) else { return XCTFail("應列出一般任務。") }
        XCTAssertEqual(list.map(\.id), [regular.id])
        let status = try await exchange(.taskStatus(id: regular.id))
        XCTAssertEqual(status, .task(try XCTUnwrap(list.first)))
        let begins = activity.begins
        let botCommands: [ControlCommand] = [
            .taskStatus(id: bot.description), .taskDiscard(id: bot.description),
            .taskWait(ids: [bot.description], timeout: 10), .taskWait(ids: [regular.id, bot.description], timeout: 10),
        ]
        for command in botCommands {
            let response = try await exchange(command)
            XCTAssertEqual(response, .failure(.forbidden, rejected))
        }
        XCTAssertEqual(activity.begins, begins)
        XCTAssertNotNil(tasks.task(bot))

        guard case .wait(let wait) = try await exchange(.taskWait(ids: [regular.id], timeout: 0)) else {
            return XCTFail("一般任務的 wait 應回傳等待結果。")
        }
        XCTAssertTrue(wait.timedOut)
        let discard = try await exchange(.taskDiscard(id: regular.id))
        assertFailure(discard, .agentNotStopped)

        tasks.clearOrphanedBotNames(keeping: [])
        guard case .tasks(let updated) = try await exchange(.taskList) else { return XCTFail("應列出已解除 Bot 標記的任務。") }
        XCTAssertEqual(Set(updated.map(\.id)), Set([bot.description, regular.id]))
    }
}

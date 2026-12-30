import XCTest
@testable import Splex

actor ClaudeStopFixture: ProcessRunning {
    struct Call: Equatable {
        let arguments: [String]
        let timeout: Duration
    }

    static let expectedArguments = ["-lic", "exec claude stop abc12345"]
    let called: XCTestExpectation
    private let result: Result<ProcessResult, ProcessRunnerError>
    private(set) var calls: [Call] = []

    init(expectCall: Bool = true, exitCode: Int32 = 0, timesOut: Bool = false) {
        called = XCTestExpectation(description: "停止背景 Claude Code")
        called.isInverted = !expectCall
        called.assertForOverFulfill = true
        result = timesOut ? .failure(.timedOut) : .success(
            ProcessResult(exitCode: exitCode, standardOutput: "", standardError: ""))
    }

    func run(
        _ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: Duration
    ) async throws -> ProcessResult {
        calls.append(Call(arguments: arguments, timeout: timeout))
        called.fulfill()
        return try result.get()
    }
}

@MainActor
final class ClaudeBackgroundSessionTests: XCTestCase {
    private let directory = "/work/a"
    private var engine = FakeTerminalEngine()

    private func makeManager(
        runner: ClaudeStopFixture, document: WorkspaceDocument = WorkspaceDocument(),
        repository: WorkspaceRepository? = nil, additionalDirectories: Set<String> = []
    ) -> WorkspaceManager {
        WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine),
            autosaver: repository.map { WorkspaceAutosaver(repository: $0) }, claudeStopRunner: runner,
            directoryExists: { [directory] in $0 == directory || additionalDirectories.contains($0) },
            locateConversation: { _ in nil })
    }

    private func launch(in workspaces: WorkspaceManager, jobID: String = "abc12345") throws -> (WorkspaceID, TabAgentModel) {
        let workspace = try workspaces.createWorkspace(name: "A", workingDirectory: directory, linkToProject: false)
        let originPane = try XCTUnwrap(workspaces.workspace(workspace)?.selectedTab?.activePaneID)
        let origin = TaskOrigin(workspaceID: workspace, paneID: originPane, workspaceName: "A")
        let tab = try TabAgentLauncher(workspaces: workspaces).launch(
            TabAgentRequest(name: "測試背景", prompt: "OK", agentType: .claude, workingDirectory: directory), by: origin)
        let client = try XCTUnwrap(engine.createdSessions.last)
        client.codingAgent = .claude
        client.foregroundArguments = ["claude", "attach", jobID]
        client.foregroundProcessID = 8001
        return (workspace, tab)
    }

    private func checkStop(_ runner: ClaudeStopFixture) async {
        await fulfillment(of: [runner.called], timeout: 2)
        let calls = await runner.calls
        XCTAssertEqual(calls.map(\.arguments), [ClaudeStopFixture.expectedArguments])
        XCTAssertTrue(calls.allSatisfy { $0.timeout > .zero && $0.timeout <= .seconds(10) })
    }

    func testClosePaneStopsImmediatelyAndStillClosesWhenStopReturnsFailure() async throws {
        let runner = ClaudeStopFixture(exitCode: 1)
        let workspaces = makeManager(runner: runner)
        let (workspace, tab) = try launch(in: workspaces)
        let client = try XCTUnwrap(engine.createdSessions.last)
        workspaces.split(tab.paneID, placement: .right, in: workspace)

        workspaces.closePane(tab.paneID, in: workspace)

        XCTAssertEqual(client.closeCount, 1)
        XCTAssertEqual(workspaces.workspace(workspace)?.tabs.last?.paneSessions.count, 1)
        await checkStop(runner)
    }

    func testCloseTabStopsAndClosesWhenStopTimesOut() async throws {
        let runner = ClaudeStopFixture(timesOut: true)
        let workspaces = makeManager(runner: runner)
        let (workspace, _) = try launch(in: workspaces)
        let agentTab = try XCTUnwrap(workspaces.workspace(workspace)?.tabs.last)
        let client = try XCTUnwrap(engine.createdSessions.last)

        workspaces.closeTab(agentTab.id, in: workspace)

        XCTAssertEqual(client.closeCount, 1)
        XCTAssertEqual(workspaces.workspace(workspace)?.tabs.count, 1)
        await checkStop(runner)
    }

    func testDeleteWorkspaceStopsOnlyBackgroundClaude() async throws {
        let runner = ClaudeStopFixture()
        let workspaces = makeManager(runner: runner)
        let (workspace, _) = try launch(in: workspaces)
        workspaces.newTab(in: workspace)
        engine.createdSessions.last?.codingAgent = .claude
        engine.createdSessions.last?.foregroundArguments = ["claude", "attach", "def67890"]

        workspaces.deleteWorkspace(workspace)

        XCTAssertNil(workspaces.workspace(workspace))
        XCTAssertEqual(engine.createdSessions.map(\.closeCount), [1, 1, 1])
        await checkStop(runner)
    }

    func testTerminateWorkspaceStopsEachJobOnceAndKeepsLayout() async throws {
        let runner = ClaudeStopFixture()
        let workspaces = makeManager(runner: runner)
        let (workspace, tab) = try launch(in: workspaces)
        let origin = TaskOrigin(workspaceID: workspace, paneID: tab.paneID, workspaceName: "A")
        _ = try TabAgentLauncher(workspaces: workspaces).launch(
            TabAgentRequest(name: "另一個窗格", prompt: "OK", agentType: .claude, workingDirectory: directory), by: origin)
        engine.createdSessions.last?.codingAgent = .claude
        engine.createdSessions.last?.foregroundArguments = ["claude", "attach", "abc12345"]

        workspaces.terminateSessions(in: workspace)
        workspaces.terminateSessions(in: workspace)

        XCTAssertEqual(workspaces.workspace(workspace)?.tabs.count, 3)
        XCTAssertEqual(engine.createdSessions.map(\.closeCount), [1, 1, 1])
        await checkStop(runner)
    }

    func testQuitSavesBackgroundIDAndDoesNotStop() async throws {
        let runner = ClaudeStopFixture(expectCall: false)
        let home = try ClaudeHomeFixture()
        defer { home.remove() }
        let repository = WorkspaceRepository(fileURL: home.home.appendingPathComponent("workspaces.json"))
        let workspaces = makeManager(runner: runner, repository: repository)
        let (workspace, tab) = try launch(in: workspaces)
        let sessionID = try XCTUnwrap(workspaces.sessionID(for: tab.paneID, in: workspace))

        workspaces.prepareForTermination()

        await fulfillment(of: [runner.called], timeout: 0.2)
        let calls = await runner.calls
        XCTAssertTrue(calls.isEmpty)
        guard case .loaded(let saved) = repository.load() else { return XCTFail("應存下 workspaces.json") }
        let metadata = saved.workspaces.first?.sessions[sessionID]
        XCTAssertEqual(metadata?.claudeBackgroundJobID, "abc12345")
        XCTAssertEqual(metadata?.restartsOnLaunch, true)
        XCTAssertTrue(engine.isShutDown)
    }

    func testInvalidForegroundIDIsNotRecordedOrStopped() async throws {
        let runner = ClaudeStopFixture(expectCall: false)
        let workspaces = makeManager(runner: runner)
        let (workspace, tab) = try launch(in: workspaces, jobID: "ABC12345")
        let client = try XCTUnwrap(engine.createdSessions.last)
        let home = try ClaudeHomeFixture()
        defer { home.remove() }
        let monitor = AgentMonitor(manager: workspaces, activitySource: AgentActivitySource(home: home.home))
        let sessionID = try XCTUnwrap(workspaces.sessionID(for: tab.paneID, in: workspace))

        let activity = await monitor.refreshedActivity(for: sessionID)

        XCTAssertNil(activity)
        XCTAssertNil(workspaces.workspace(workspace)?.sessions[sessionID]?.claudeBackgroundJobID)
        workspaces.closePane(tab.paneID, in: workspace)
        XCTAssertEqual(client.closeCount, 1)
        await fulfillment(of: [runner.called], timeout: 0.2)
    }

    func testLegacyWorkspaceRestoresClaudeWithoutBackgroundJob() throws {
        let runner = ClaudeStopFixture(expectCall: false)
        let workspaces = makeManager(runner: runner)
        let workspace = try workspaces.createWorkspace(name: "A", workingDirectory: directory, linkToProject: false)
        let originalID = try XCTUnwrap(workspaces.workspace(workspace)?.sessions.keys.first)
        var saved = workspaces.document
        saved.workspaces[0].sessions[originalID]?.agentConversation = AgentConversation(agent: .claude, id: "legacy")
        let oldFile = try WorkspaceRepository.encode(saved)
        let json = String(decoding: oldFile, as: UTF8.self)
        XCTAssertFalse(json.contains("claudeBackgroundJobID"))
        let decoded = try WorkspaceRepository.decode(oldFile)
        XCTAssertEqual(try WorkspaceRepository.encode(decoded), oldFile)

        engine = FakeTerminalEngine()
        let restored = makeManager(runner: runner, document: decoded)
        restored.restoreSessionsFromLastRun()

        let configuration = try XCTUnwrap(engine.createdSessions.first?.configuration)
        XCTAssertEqual(configuration.command,
                       #""${SHELL:-/bin/zsh}" -lic 'claude --resume "$SPLEX_RESUME_CONVERSATION"; unset SPLEX_RESUME_CONVERSATION; exec "${SHELL:-/bin/zsh}" -l'"#)
        XCTAssertEqual(configuration.environment[AgentConversation.resumeEnvironmentKey], "legacy")
        XCTAssertNil(restored.workspace(workspace)?.sessions.values.first?.claudeBackgroundJobID)
    }

    func testLeavingAttachStopsMonitoringButUserCloseStillStopsBackgroundJob() async throws {
        let runner = ClaudeStopFixture()
        let workspaces = makeManager(runner: runner)
        let (workspace, tab) = try launch(in: workspaces)
        let sessionID = try XCTUnwrap(workspaces.sessionID(for: tab.paneID, in: workspace))
        let client = try XCTUnwrap(engine.createdSessions.last)
        let home = try ClaudeHomeFixture()
        defer { home.remove() }
        let monitor = AgentMonitor(manager: workspaces, activitySource: AgentActivitySource(home: home.home))
        try home.register(pid: 8002, sessionId: "s1", status: "busy", jobId: "abc12345")
        _ = await monitor.refreshedActivity(for: sessionID)
        try home.register(pid: 8002, sessionId: "s1", status: "waiting", jobId: "abc12345")
        _ = await monitor.refreshedActivity(for: sessionID)
        XCTAssertEqual(workspaces.status(of: sessionID, in: workspace), .waiting)

        client.foregroundArguments = ["zsh", "-l"]
        client.codingAgent = nil
        client.isAtShellPrompt = true
        let detached = await monitor.refreshedActivity(for: sessionID)

        XCTAssertNil(detached)
        XCTAssertEqual(workspaces.status(of: sessionID, in: workspace), .idle)
        workspaces.closePane(tab.paneID, in: workspace)
        await checkStop(runner)
    }

    func testRestoreNewSessionAttachesAndOnlyResumesOnFailure() async throws {
        let runner = ClaudeStopFixture(expectCall: false)
        let workspaces = makeManager(runner: runner)
        let (workspace, tab) = try launch(in: workspaces)
        let originalID = try XCTUnwrap(workspaces.sessionID(for: tab.paneID, in: workspace))
        var saved = workspaces.document
        saved.workspaces[0].sessions[originalID]?.claudeBackgroundJobID = "abc12345"
        saved.workspaces[0].sessions[originalID]?.agentConversation = AgentConversation(agent: .claude, id: "dialogue-123")
        engine = FakeTerminalEngine()
        let restored = makeManager(runner: runner, document: saved)
        let fixture = try ClaudeCommandFixture()
        defer { fixture.remove() }

        restored.restoreSessionsFromLastRun()

        let newID = try XCTUnwrap(restored.sessionID(for: tab.paneID, in: workspace))
        XCTAssertNotEqual(newID, originalID)
        XCTAssertEqual(restored.workspace(workspace)?.sessions[newID]?.claudeBackgroundJobID, "abc12345")
        let restoredClient = try XCTUnwrap(restored.liveSession(newID) as? FakeTerminalSession)
        let attaches = try await fixture.execute(restoredClient.configuration)
        XCTAssertEqual(attaches, ["attach", "abc12345", "shell"])
        let resumes = try await fixture.execute(restoredClient.configuration, attachStatus: "1")
        XCTAssertEqual(resumes, ["attach", "abc12345", "--resume", "dialogue-123", "shell"])
    }

    func testBackgroundRestoreIgnoresDirectoryInSavedConversation() async throws {
        let conversationDirectory = "/work/b"
        let runner = ClaudeStopFixture(expectCall: false)
        let workspaces = makeManager(runner: runner)
        let (workspace, tab) = try launch(in: workspaces)
        let originalID = try XCTUnwrap(workspaces.sessionID(for: tab.paneID, in: workspace))
        var saved = workspaces.document
        saved.workspaces[0].sessions[originalID]?.claudeBackgroundJobID = "abc12345"
        saved.workspaces[0].sessions[originalID]?.agentConversation = AgentConversation(agent: .claude, id: "dialogue-123")

        let home = try ClaudeHomeFixture()
        defer { home.remove() }
        let repository = WorkspaceRepository(fileURL: home.home.appendingPathComponent("workspaces.json"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: WorkspaceRepository.encode(saved)) as? [String: Any])
        var rows = try XCTUnwrap(json["workspaces"] as? [[String: Any]])
        var sessions = try XCTUnwrap(rows[0]["sessions"] as? [String: [String: Any]])
        let key = try XCTUnwrap(sessions.first { $0.value["agentConversation"] != nil }?.key)
        var conversation = try XCTUnwrap(sessions[key]?["agentConversation"] as? [String: Any])
        conversation["directory"] = conversationDirectory
        sessions[key]?["agentConversation"] = conversation
        rows[0]["sessions"] = sessions
        json["workspaces"] = rows
        try repository.write(JSONSerialization.data(withJSONObject: json))
        guard case .loaded(let document) = repository.load() else { return XCTFail("應載入存檔") }

        engine = FakeTerminalEngine()
        let restored = makeManager(runner: runner, document: document, additionalDirectories: [conversationDirectory])
        restored.restoreSessionsFromLastRun()

        let configuration = try XCTUnwrap(engine.createdSessions.last?.configuration)
        XCTAssertEqual(configuration.workingDirectory, directory)
        let legacy = ClaudeBackgroundSession.restore(jobID: "abc12345", conversation: AgentConversation(agent: .claude, id: "dialogue-123"))
        XCTAssertEqual(configuration.command, legacy.command)
        XCTAssertEqual(configuration.environment, legacy.environment)
        let fixture = try ClaudeCommandFixture()
        defer { fixture.remove() }
        let attaches = try await fixture.execute(configuration)
        XCTAssertEqual(attaches, ["attach", "abc12345", "shell"])
        let resumes = try await fixture.execute(configuration, attachStatus: "1")
        XCTAssertEqual(resumes, ["attach", "abc12345", "--resume", "dialogue-123", "shell"])
    }
}

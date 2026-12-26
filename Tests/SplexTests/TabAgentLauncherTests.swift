import XCTest
@testable import Splex

@MainActor
final class TabAgentLauncherTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var processes: [Int32: AgentProcess] = [:]
    private var manager: WorkspaceManager!
    private var launcher: TabAgentLauncher!
    private var workspaceA = WorkspaceID()
    private var origin = TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "A")

    override func setUp() async throws {
        engine = FakeTerminalEngine()
        processes = [:]
        let directories: Set<String> = ["/work/a", "/work/b"]
        manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { directories.contains($0) || WorkspaceManager.isExistingDirectory($0) },
            locateConversation: { _ in nil })
        workspaceA = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(workspaceA)?.selectedTab?.activePaneID)
        origin = TaskOrigin(workspaceID: workspaceA, paneID: pane, workspaceName: "A")
        launcher = TabAgentLauncher(
            workspaces: manager, inspectProcess: { [unowned self] in processes[$0] },
            now: { Date(timeIntervalSince1970: 1_000) })
    }

    private func request(
        _ name: String = "write-tests", agent: TaskAgent = .claude, directory: String = "/work/a"
    ) -> TabAgentRequest {
        TabAgentRequest(name: name, prompt: "請寫測試", agentType: agent, workingDirectory: directory)
    }

    private func fakeSession(of record: TabAgentModel) throws -> FakeTerminalSession {
        let location = try XCTUnwrap(manager.location(ofTabAgent: record))
        return try XCTUnwrap(manager.liveSession(location.sessionID) as? FakeTerminalSession)
    }

    func testLaunchOpensTabWithPromptAndRecords() throws {
        let tabsBefore = try XCTUnwrap(manager.workspace(workspaceA)?.tabs.count)

        let record = try launcher.launch(request(), by: origin)

        let workspace = try XCTUnwrap(manager.workspace(workspaceA))
        XCTAssertEqual(workspace.tabs.count, tabsBefore + 1)
        XCTAssertEqual(workspace.tabs.last?.activePaneID, record.paneID)
        let configuration = try XCTUnwrap(engine.createdSessions.last?.configuration)
        XCTAssertEqual(configuration.command, ClaudeBackgroundSession.launchCommand)
        XCTAssertEqual(
            configuration.environment[TaskManager.promptEnvironmentKey],
            TabAgentBrief.launchPrompt(description: "請寫測試", name: "write-tests"))
        XCTAssertEqual(manager.tabAgents, [record])
        XCTAssertEqual(record.name, "write-tests")
        XCTAssertEqual(record.origin, origin)
        XCTAssertEqual(record.createdAt, Date(timeIntervalSince1970: 1_000))
    }

    func testClaudeTabStartsBackgroundAndAttachesWithOriginalNameAndPrompt() async throws {
        let name = "測試 ' \" $HOME `echo bad`"
        let request = TabAgentRequest(
            name: name, prompt: ClaudeCommandFixture.prompt, agentType: .claude, workingDirectory: "/work/a")
        let record = try launcher.launch(request, by: origin)
        let configuration = try fakeSession(of: record).configuration
        let fixture = try ClaudeCommandFixture()
        defer { fixture.remove() }

        let calls = try await fixture.execute(configuration)

        let prompt = TabAgentBrief.launchPrompt(description: request.prompt, name: name)
        XCTAssertEqual(calls, ["--bg", "-n", name, "--", prompt, "attach", "abc12345", "shell"])
    }

    /// codex Tab agent 啟動時直接信任工作目錄，不會卡在「Trust this folder?」；claude 不帶這個設定。
    func testCodexLaunchTrustsWorkingDirectory() throws {
        _ = try launcher.launch(request("codex-tab", agent: .codex, directory: "/work/b"), by: origin)

        let configuration = try XCTUnwrap(engine.createdSessions.last?.configuration)
        XCTAssertEqual(configuration.command, CodexFolderTrust.launchCommand)
        XCTAssertEqual(
            configuration.environment[CodexFolderTrust.environmentKey],
            #"projects={"/work/b"={trust_level="trusted"}}"#)
        XCTAssertEqual(
            configuration.environment[TaskManager.promptEnvironmentKey],
            TabAgentBrief.launchPrompt(description: "請寫測試", name: "codex-tab"))

        _ = try launcher.launch(request("claude-tab"), by: origin)
        let claude = try XCTUnwrap(engine.createdSessions.last?.configuration)
        XCTAssertNil(claude.environment[CodexFolderTrust.environmentKey])
    }

    /// `splex tab new --agent codex --full-access`：不經授權、沒有沙箱；信任設定照舊。
    func testCodexLaunchWithFullAccessBypassesApprovalsAndSandbox() throws {
        var fullAccess = request("codex-tab", agent: .codex, directory: "/work/b")
        fullAccess.fullAccess = true

        _ = try launcher.launch(fullAccess, by: origin)

        let configuration = try XCTUnwrap(engine.createdSessions.last?.configuration)
        XCTAssertEqual(configuration.command, CodexFolderTrust.fullAccessLaunchCommand)
        XCTAssertEqual(
            configuration.environment[CodexFolderTrust.environmentKey],
            #"projects={"/work/b"={trust_level="trusted"}}"#)
    }

    func testSixthLaunchIsRejected() throws {
        manager.newTab(in: workspaceA)
        var records: [TabAgentModel] = []
        for index in 1...5 {
            records.append(try launcher.launch(request("tab-\(index)"), by: origin))
        }

        XCTAssertThrowsError(try launcher.launch(request("tab-6"), by: origin)) { error in
            guard case TabAgentLaunchError.limitReached(let existing) = error else {
                return XCTFail("應該是 limitReached：\(error)")
            }
            XCTAssertEqual(existing.count, 5)
        }

        let closing = try XCTUnwrap(manager.workspace(workspaceA)?.tabIndex(containing: records[0].paneID))
        let tabID = try XCTUnwrap(manager.workspace(workspaceA)?.tabs[closing].id)
        manager.closeTab(tabID, in: workspaceA)
        XCTAssertNoThrow(try launcher.launch(request("tab-6"), by: origin))
    }

    func testNestedLaunchCountsTowardLimit() throws {
        let first = try launcher.launch(request("first"), by: origin)
        let nestedOrigin = TaskOrigin(workspaceID: workspaceA, paneID: first.paneID, workspaceName: "A")

        _ = try launcher.launch(request("nested"), by: nestedOrigin)

        XCTAssertEqual(manager.tabAgents.count, 2)
    }

    func testCodexRejectedWhenCodexRunsInSameDirectory() throws {
        _ = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        let otherSession = try XCTUnwrap(engine.createdSessions.last)
        otherSession.codingAgent = .codex
        otherSession.foregroundProcessID = 42
        processes[42] = AgentProcess(pid: 42, startedAt: Date(), workingDirectory: "/work/a")

        XCTAssertThrowsError(try launcher.launch(request(agent: .codex), by: origin)) { error in
            XCTAssertEqual(error as? TabAgentLaunchError, .codexAlreadyRunning(directory: "/work/a"))
        }
        XCTAssertNoThrow(try launcher.launch(request("other-dir", agent: .codex, directory: "/work/b"), by: origin))
        XCTAssertNoThrow(try launcher.launch(request("claude-ok", agent: .claude), by: origin))
    }

    func testCodexRejectedWhileEarlierCodexTabStillStarting() throws {
        let first = try launcher.launch(request("first", agent: .codex), by: origin)

        XCTAssertThrowsError(try launcher.launch(request("second", agent: .codex), by: origin)) { error in
            XCTAssertEqual(error as? TabAgentLaunchError, .codexAlreadyRunning(directory: "/work/a"))
        }

        let session = try fakeSession(of: first)
        session.isAtShellPrompt = true
        session.codingAgent = nil
        XCTAssertNoThrow(try launcher.launch(request("second", agent: .codex), by: origin))
    }

    func testFailedLaunchLeavesNoRecord() throws {
        let tabsBefore = try XCTUnwrap(manager.workspace(workspaceA)?.tabs.count)
        engine.failNextSession = true

        XCTAssertThrowsError(try launcher.launch(request(), by: origin)) { error in
            guard case TabAgentLaunchError.launchFailed = error else {
                return XCTFail("應該是 launchFailed：\(error)")
            }
        }

        XCTAssertTrue(manager.tabAgents.isEmpty)
        XCTAssertEqual(manager.workspace(workspaceA)?.tabs.count, tabsBefore)
        for index in 1...5 {
            XCTAssertNoThrow(try launcher.launch(request("tab-\(index)"), by: origin))
        }
    }

    func testMissingRequesterWorkspaceIsReported() {
        let ghost = TaskOrigin(workspaceID: WorkspaceID(), paneID: PaneID(), workspaceName: "X")
        XCTAssertThrowsError(try launcher.launch(request(), by: ghost)) { error in
            XCTAssertEqual(error as? TabAgentLaunchError, .requesterWorkspaceMissing)
        }
    }

    func testDirectoryWithSpacesAndCJKIsTrackedCanonically() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tab-agent-launcher-\(UUID().uuidString)")
        let directory = root.appendingPathComponent("我的 app").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let record = try launcher.launch(request(directory: directory), by: origin)

        XCTAssertEqual(engine.createdSessions.last?.configuration.workingDirectory, directory)
        XCTAssertEqual(record.workingDirectory, WorkspaceManager.canonicalPath(directory))
        XCTAssertEqual(manager.tabAgents(under: directory), [record])

        _ = try launcher.launch(request("codex-1", agent: .codex, directory: directory), by: origin)
        XCTAssertThrowsError(try launcher.launch(request("codex-2", agent: .codex, directory: directory), by: origin)) {
            XCTAssertEqual(
                $0 as? TabAgentLaunchError,
                .codexAlreadyRunning(directory: WorkspaceManager.canonicalPath(directory)))
        }
    }
}

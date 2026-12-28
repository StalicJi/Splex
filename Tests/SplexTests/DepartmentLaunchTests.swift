import XCTest
@testable import Splex

@MainActor
final class DepartmentLaunchTests: XCTestCase {
    func testNewDepartmentInvokesBothAgentExecutablesWithDepartmentPermissions() throws {
        let store = try DepartmentTestScene()
        let directory = store.repository.fileURL.deletingLastPathComponent().appendingPathComponent("repo 有空白")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let socket = directory.appendingPathComponent("control \"quoted\".sock").path
        let engine = FakeTerminalEngine()
        let manager = makeManager(engine: engine, center: store.center, socket: socket)
        let claudeWorkspace = try manager.createWorkspace(name: "EMS", workingDirectory: directory.path, linkToProject: false)
        let codexWorkspace = try manager.createWorkspace(name: "SITE", workingDirectory: directory.path, linkToProject: false)
        let ems = try store.add("EMS", duty: "修正 '$HOME' 欄位", workspaceID: claudeWorkspace, agent: .claude)
        let site = try store.add("SITE", duty: "維護網站", workspaceID: codexWorkspace, agent: .codex)
        let channel = DepartmentChannel(center: store.center, workspaces: manager) { _ in nil }
        let selection = manager.workspaces.map { $0.selectedTab?.id }

        try channel.openTab(for: ems.id)
        try channel.openTab(for: site.id)
        let configurations = engine.createdSessions.suffix(2).map(\.configuration)
        let claude = try runStub(configuration: configurations[0], at: directory)
        let codex = try runStub(configuration: configurations[1], at: directory)

        XCTAssertEqual(Array(claude.prefix(3)), ["--allowedTools", "Bash(splex dept:*)", "--"])
        XCTAssertEqual(claude.count, 4)
        XCTAssertTrue(claude[3].contains("你是 Splex 的 EMS 部門"))
        XCTAssertTrue(claude[3].contains("修正 '$HOME' 欄位"))
        XCTAssertTrue(claude[3].contains("SITE（維護網站）"))
        XCTAssertTrue(claude[3].contains("--to user"))
        XCTAssertTrue(claude[3].contains("先等待指示"))
        XCTAssertFalse(claude.contains("--bg"))
        let permissions = [
            "-c", "features.network_proxy=true",
            "-c", #"default_permissions="splex""#,
            "-c", #"permissions.splex.extends=":workspace""#,
            "-c", "permissions.splex.network.enabled=true",
            "-c", #"permissions.splex.network.unix_sockets={"\#(directory.path)/control \"quoted\".sock"="allow"}"#,
        ]
        XCTAssertEqual(Array(codex.prefix(permissions.count)), permissions)
        let remaining = codex.dropFirst(permissions.count)
        XCTAssertEqual(remaining.count, 4)
        XCTAssertEqual(remaining.first, "-c")
        let trust = try XCTUnwrap(remaining.dropFirst().first)
        XCTAssertTrue(trust.hasPrefix("projects={"))
        XCTAssertTrue(trust.contains("repo 有空白"))
        XCTAssertTrue(trust.contains(#"trust_level="trusted""#))
        XCTAssertEqual(remaining.dropFirst(2).first, "--")
        XCTAssertTrue(remaining.last?.contains("你是 Splex 的 SITE 部門") == true)
        XCTAssertFalse(codex.contains("--dangerously-bypass-approvals-and-sandbox"))
        XCTAssertEqual(manager.workspaces.map { $0.selectedTab?.id }, selection)
        XCTAssertEqual(manager.workspace(claudeWorkspace)?.tabs.last?.customName, "EMS")
        XCTAssertEqual(manager.workspace(codexWorkspace)?.tabs.last?.customName, "SITE")
    }

    func testAdoptionRejectsCodexAndBackgroundClaudeAndSendsBriefToIdleInteractiveClaude() async throws {
        let store = try DepartmentTestScene()
        let engine = FakeTerminalEngine()
        let manager = makeManager(engine: engine, center: store.center)
        let workspace = try manager.createWorkspace(name: "EMS", workingDirectory: "/ems", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(workspace)?.selectedTab?.activePaneID)
        let terminal = try XCTUnwrap(engine.createdSessions.first)
        let department = try store.add("EMS", workspaceID: workspace, agent: .claude)
        let channel = DepartmentChannel(center: store.center, workspaces: manager) { _ in
            AgentActivity(sessionId: "claude", status: .idle, statusChangedAt: nil, lastAnswer: nil, subagents: [])
        }

        terminal.codingAgent = .codex
        do {
            try await channel.adoptPane(pane, for: department.id)
            XCTFail("Codex 需要在啟動時取得 socket 權限")
        } catch DepartmentLaunchError.codexPane {}
        terminal.codingAgent = .claude
        terminal.foregroundArguments = ["claude", "attach", "0012abcd"]
        do {
            try await channel.adoptPane(pane, for: department.id)
            XCTFail("背景 Claude 帶的是舊憑證")
        } catch DepartmentLaunchError.backgroundClaude {}
        XCTAssertTrue(terminal.sentTexts.isEmpty)
        terminal.foregroundArguments = ["claude"]

        try await channel.adoptPane(pane, for: department.id)

        XCTAssertEqual(manager.department(at: pane, in: workspace)?.id, department.id)
        XCTAssertEqual(manager.department(at: pane, in: workspace)?.openedBySplex, false)
        XCTAssertEqual(terminal.sentReturnKeys, 1)
        XCTAssertEqual(terminal.sentTexts.count, 1)
        XCTAssertTrue(terminal.sentTexts.first?.contains("你是 Splex 的 EMS 部門") == true)
    }

    func testRejectsAdoptionWhenPaneIsBusyOrUserHasADraft() async throws {
        enum Blocker: CaseIterable { case busy, existingDraft, typingDuringReread, typingThenFinishingDuringReread }
        for blocker in Blocker.allCases {
            let store = try DepartmentTestScene()
            let engine = FakeTerminalEngine()
            let manager = makeManager(engine: engine, center: store.center)
            let workspace = try manager.createWorkspace(name: "EMS", workingDirectory: "/ems", linkToProject: false)
            let pane = try XCTUnwrap(manager.workspace(workspace)?.selectedTab?.activePaneID)
            let session = try XCTUnwrap(manager.sessionID(for: pane, in: workspace))
            let terminal = try XCTUnwrap(engine.createdSessions.first)
            terminal.codingAgent = .claude
            let department = try store.add("EMS", workspaceID: workspace, agent: .claude)
            if blocker == .existingDraft { terminal.simulateUserInput() }
            let channel = DepartmentChannel(center: store.center, workspaces: manager) { _ in
                if blocker == .typingDuringReread { terminal.simulateUserInput() }
                if blocker == .typingThenFinishingDuringReread {
                    terminal.simulateUserInput(submitted: true)
                    manager.observeDepartmentDrafts([session: AgentActivity(
                        sessionId: "claude", status: .idle, statusChangedAt: Date().addingTimeInterval(1),
                        lastAnswer: "完成", subagents: [])])
                    XCTAssertFalse(manager.departmentHasDraft(in: session), "讀取期間已看到草稿送出的證據")
                }
                return AgentActivity(sessionId: "claude", status: blocker == .busy ? .busy : .idle,
                                     statusChangedAt: nil, lastAnswer: nil, subagents: [])
            }

            do {
                try await channel.adoptPane(pane, for: department.id)
                XCTFail("應拒絕沿用：\(blocker)")
            } catch DepartmentLaunchError.notIdle {}
            XCTAssertNil(manager.department(at: pane, in: workspace))
            XCTAssertTrue(terminal.sentTexts.isEmpty)
            XCTAssertEqual(terminal.sentReturnKeys, 0)
        }
    }

    func testStartingCodexDepartmentBlocksAnotherCodexTabUntilShellReturns() throws {
        let store = try DepartmentTestScene()
        let engine = FakeTerminalEngine()
        let manager = makeManager(engine: engine, center: store.center)
        let workspace = try manager.createWorkspace(name: "SITE", workingDirectory: "/site", linkToProject: false)
        let pane = try XCTUnwrap(manager.workspace(workspace)?.selectedTab?.activePaneID)
        let department = try store.add("SITE", workspaceID: workspace, agent: .codex)
        let channel = DepartmentChannel(center: store.center, workspaces: manager) { _ in nil }
        try channel.openTab(for: department.id)
        let terminal = try XCTUnwrap(engine.createdSessions.last)
        let launcher = TabAgentLauncher(workspaces: manager)
        let origin = TaskOrigin(workspaceID: workspace, paneID: pane, workspaceName: "SITE")
        let request = TabAgentRequest(name: "另一個", prompt: "測試", agentType: .codex, workingDirectory: "/site")

        XCTAssertThrowsError(try launcher.launch(request, by: origin)) {
            guard case TabAgentLaunchError.codexAlreadyRunning = $0 else { return XCTFail("應拒絕同目錄的 Codex") }
        }
        XCTAssertEqual(engine.createdSessions.count, 2)
        terminal.isAtShellPrompt = true
        XCTAssertNoThrow(try launcher.launch(request, by: origin))
    }

    func testCodexDepartmentReleasesDirectoryWhenAgentAppearsOrShellReturns() throws {
        for restored in [false, true] {
            for reachedAgent in [false, true] {
                let store = try DepartmentTestScene()
                var engine = FakeTerminalEngine()
                var manager = makeManager(engine: engine, center: store.center)
                let workspace = try manager.createWorkspace(name: "SITE", workingDirectory: "/site", linkToProject: false)
                let pane = try XCTUnwrap(manager.workspace(workspace)?.selectedTab?.activePaneID)
                let department = try store.add("SITE", workspaceID: workspace, agent: .codex)
                try DepartmentChannel(center: store.center, workspaces: manager) { _ in nil }.openTab(for: department.id)
                if restored {
                    let previous = try XCTUnwrap(engine.createdSessions.last)
                    previous.codingAgent = .codex
                    manager.prepareForTermination()
                    let saved = manager.document
                    engine = FakeTerminalEngine()
                    manager = makeManager(saved, engine: engine, center: try store.reload())
                    manager.restoreSessionsFromLastRun()
                }

                let bound = try XCTUnwrap(manager.departments?.departments.first?.paneID)
                let id = try XCTUnwrap(manager.sessionID(for: bound, in: workspace))
                let terminal = try XCTUnwrap(manager.liveSession(id) as? FakeTerminalSession)
                let launcher = TabAgentLauncher(workspaces: manager, inspectProcess: { pid in
                    AgentProcess(pid: pid, startedAt: Date(), workingDirectory: "/site")
                })
                let origin = TaskOrigin(workspaceID: workspace, paneID: pane, workspaceName: "SITE")
                let request = TabAgentRequest(name: "另一個", prompt: "測試", agentType: .codex, workingDirectory: "/site")
                XCTAssertThrowsError(try launcher.launch(request, by: origin)) {
                    guard case TabAgentLaunchError.codexAlreadyRunning = $0 else { return XCTFail("啟動中仍要占用目錄") }
                }
                if reachedAgent {
                    terminal.codingAgent = .codex
                    terminal.foregroundProcessID = 909
                    XCTAssertTrue(launcher.isCodexActive(in: "/site"), "正在前景執行的 Codex 仍要占用目錄")
                } else {
                    terminal.isAtShellPrompt = true
                    manager.refreshStatuses()
                }

                terminal.codingAgent = nil
                terminal.isAtShellPrompt = false
                terminal.foregroundArguments = ["/usr/bin/make", "serve"]
                XCTAssertNoThrow(try launcher.launch(request, by: origin), "重開=\(restored)，agent 曾上線=\(reachedAgent)")
            }
        }
    }

    func testUnassignedClaudeCanBeAdoptedAfterItsDraftIsSubmitted() async throws {
        let store = try DepartmentTestScene()
        let engine = FakeTerminalEngine()
        let manager = makeManager(engine: engine, center: store.center)
        let workspace = try manager.createWorkspace(name: "EMS", workingDirectory: "/ems", linkToProject: false)
        let tab = try XCTUnwrap(manager.workspace(workspace)?.selectedTab)
        let session = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let terminal = try XCTUnwrap(engine.createdSessions.first)
        terminal.codingAgent = .claude
        let department = try store.add("EMS", workspaceID: workspace, agent: .claude)
        let beforeInput = Date()
        let idle = AgentActivity(sessionId: "claude", status: .idle, statusChangedAt: beforeInput.addingTimeInterval(2),
                                 lastAnswer: "完成", subagents: [])
        let channel = DepartmentChannel(center: store.center, workspaces: manager) { _ in idle }
        _ = channel.observe([session: AgentActivity(sessionId: "claude", status: .idle, statusChangedAt: beforeInput,
                                                     lastAnswer: nil, subagents: [])])
        terminal.simulateUserInput()
        terminal.simulateUserInput(submitted: true)
        _ = channel.observe([session: idle])

        try await channel.adoptPane(tab.activePaneID, for: department.id)

        XCTAssertEqual(manager.department(at: tab.activePaneID, in: workspace)?.id, department.id)
        XCTAssertEqual(terminal.sentReturnKeys, 1)
    }

    func testCannotOpenCodexDepartmentInDirectoryWithRunningCodex() throws {
        let store = try DepartmentTestScene()
        let engine = FakeTerminalEngine()
        let manager = makeManager(engine: engine, center: store.center)
        let workspace = try manager.createWorkspace(name: "SITE", workingDirectory: "/site", linkToProject: false)
        let terminal = try XCTUnwrap(engine.createdSessions.first)
        terminal.codingAgent = .codex
        terminal.foregroundProcessID = 987
        let department = try store.add("SITE", workspaceID: workspace, agent: .codex)
        let channel = DepartmentChannel(center: store.center, workspaces: manager, inspectProcess: { pid in
            AgentProcess(pid: pid, startedAt: Date(), workingDirectory: "/site")
        }) { _ in nil }

        XCTAssertThrowsError(try channel.openTab(for: department.id)) {
            guard case DepartmentLaunchError.codexAlreadyRunning = $0 else { return XCTFail("應拒絕同目錄的 Codex") }
        }
        XCTAssertEqual(engine.createdSessions.count, 1)
    }

    func testRestoredDepartmentsUseNewSessionTokensAndOriginalConversations() throws {
        let store = try DepartmentTestScene()
        let oldEngine = FakeTerminalEngine()
        let previous = makeManager(engine: oldEngine, center: store.center, environment: { id, env in
            env.merging(["SPLEX_SESSION_TOKEN": "fixture-old-\(id)"]) { _, value in value }
        })
        let values: [(name: String, coding: CodingAgent, department: TaskAgent?)] = [
            ("EMS", .claude, .claude), ("SITE", .codex, .codex), ("user", .claude, nil),
        ]
        var panes: [(WorkspaceID, PaneID, DepartmentID?)] = []
        for value in values {
            let workspace = try previous.createWorkspace(name: value.name, workingDirectory: "/\(value.name)", linkToProject: false)
            let pane = try XCTUnwrap(previous.workspace(workspace)?.selectedTab?.activePaneID)
            let terminal = try XCTUnwrap(oldEngine.createdSessions.last)
            terminal.codingAgent = value.coding
            terminal.simulateTitleChange(value.name)
            var linked: DepartmentID?
            if let agent = value.department {
                let department = try store.center.createDepartment(DepartmentDraft(
                    name: value.name, duty: "實作", workspaceID: workspace, agentType: agent, paneID: pane, openedBySplex: true))
                try store.center.setPane(pane, for: department.id)
                linked = department.id
            }
            panes.append((workspace, pane, linked))
        }
        previous.prepareForTermination()
        let engine = FakeTerminalEngine()
        let restoredCenter = try store.reload()
        var fixtureByte: UInt8 = 0
        let registry = SessionTokenRegistry(isLive: { _ in true }, randomBytes: { count in
            fixtureByte += 1
            return Array(repeating: fixtureByte, count: count)
        })
        let manager = makeManager(previous.document, engine: engine, center: restoredCenter, socket: "/tmp/空 白.sock",
                                  environment: { id, env in
            var environment = env
            environment["SPLEX_SESSION_TOKEN"] = registry.issue(for: id)
            return environment
        })

        manager.restoreSessionsFromLastRun()

        for (index, item) in panes.enumerated() {
            let id = try XCTUnwrap(manager.sessionID(for: item.1, in: item.0))
            let terminal = try XCTUnwrap(manager.liveSession(id) as? FakeTerminalSession)
            let environment = terminal.configuration.environment
            let token = try XCTUnwrap(environment["SPLEX_SESSION_TOKEN"])
            XCTAssertTrue(token != oldEngine.createdSessions[index].configuration.environment["SPLEX_SESSION_TOKEN"])
            XCTAssertEqual(registry.sessionID(for: token), id)
            XCTAssertEqual(manager.department(at: item.1, in: item.0)?.id, item.2)
            let conversation = AgentConversation(agent: values[index].coding, id: "fixture-\(values[index].name)")
            XCTAssertEqual(environment[AgentConversation.resumeEnvironmentKey], conversation.id)
            let command = try XCTUnwrap(terminal.configuration.command)
            switch values[index].department {
            case .claude:
                XCTAssertTrue(command.contains("Bash(splex dept:*)"))
                XCTAssertTrue(command.contains("--resume"))
            case .codex:
                XCTAssertTrue(command.contains(#"codex -c "features.network_proxy=true""#))
                XCTAssertTrue(command.contains("permissions.splex.network.enabled=true"))
                XCTAssertTrue(command.contains("codex -c"))
                XCTAssertTrue(command.contains(" resume "))
                XCTAssertEqual(environment["SPLEX_DEPARTMENT_SOCKET_POLICY"],
                               #"permissions.splex.network.unix_sockets={"/tmp/空 白.sock"="allow"}"#)
            case nil:
                XCTAssertEqual(command, conversation.resumeLaunch.command)
                XCTAssertNil(environment["SPLEX_DEPARTMENT_SOCKET_POLICY"])
            }
        }
    }

    func testStartupRepairsStaleDepartmentBeforeResumingConversation() throws {
        let store = try DepartmentTestScene()
        let oldEngine = FakeTerminalEngine()
        let previous = makeManager(engine: oldEngine, center: store.center)
        let oldWorkspace = try previous.createWorkspace(name: "原位置", workingDirectory: "/old", linkToProject: false)
        let current = try previous.createWorkspace(name: "現位置", workingDirectory: "/new", linkToProject: false)
        let pane = try XCTUnwrap(previous.workspace(current)?.selectedTab?.activePaneID)
        let terminal = try XCTUnwrap(oldEngine.createdSessions.last)
        terminal.codingAgent = .claude
        terminal.simulateTitleChange("repair")
        func workspace(_ name: String) throws -> WorkspaceID {
            try previous.createWorkspace(name: name, workingDirectory: "/fixture", linkToProject: false)
        }
        let occupied = try workspace("已有部門")
        let occupiedPane = try XCTUnwrap(previous.workspace(occupied)?.selectedTab?.activePaneID)
        let originalForBlocked = try workspace("部門乙原位置")
        let blocked = try store.center.createDepartment(DepartmentDraft(
            name: "部門乙", duty: "測試", workspaceID: originalForBlocked, agentType: .claude, paneID: occupiedPane))
        let occupant = try store.add("目標部門", workspaceID: occupied)
        let task = try workspace("任務")
        let taskPane = try XCTUnwrap(previous.workspace(task)?.selectedTab?.activePaneID)
        let taskBlocked = try store.center.createDepartment(DepartmentDraft(
            name: "部門丙", duty: "測試", workspaceID: try workspace("部門丙原位置"),
            agentType: .claude, paneID: taskPane))
        let closed = try store.center.createDepartment(DepartmentDraft(
            name: "部門丁", duty: "測試", workspaceID: try workspace("已關閉"),
            agentType: .claude, paneID: PaneID()))
        let normal = try workspace("正常")
        let normalPane = try XCTUnwrap(previous.workspace(normal)?.selectedTab?.activePaneID)
        let unchanged = try store.center.createDepartment(DepartmentDraft(
            name: "部門戊", duty: "測試", workspaceID: normal, agentType: .claude, paneID: normalPane))
        let department = try store.center.createDepartment(DepartmentDraft(
            name: "部門甲", duty: "測試", workspaceID: oldWorkspace, agentType: .claude, paneID: pane, openedBySplex: true))
        previous.prepareForTermination()
        let workspaceRepository = WorkspaceRepository(
            fileURL: store.repository.fileURL.deletingLastPathComponent().appendingPathComponent("workspaces.json"))
        try workspaceRepository.save(previous.document)
        guard case .loaded(let savedWorkspaces) = workspaceRepository.load() else {
            XCTFail("預先存好的 Workspace 應可載入")
            return
        }
        let engine = FakeTerminalEngine()
        let center = try store.reload()
        let manager = makeManager(savedWorkspaces, engine: engine, center: center)
        manager.isTaskWorkspace = { $0 == task }

        manager.restoreSessionsFromLastRun()

        XCTAssertEqual(manager.department(at: pane, in: current)?.id, department.id,
                       "啟動時應修正部門實際所在的 Workspace")
        let persisted = try store.reload()
        XCTAssertEqual(persisted.departments.first { $0.id == department.id }?.workspaceID, current)
        for fixture in [blocked, occupant, taskBlocked, closed, unchanged] {
            XCTAssertEqual(persisted.departments.first { $0.id == fixture.id }, fixture)
        }
        let session = try XCTUnwrap(manager.sessionID(for: pane, in: current))
        let restored = try XCTUnwrap(manager.liveSession(session) as? FakeTerminalSession)
        XCTAssertTrue(restored.configuration.command?.contains("Bash(splex dept:*)") == true,
                      "修復應該在接回對話前完成")
        XCTAssertEqual(restored.configuration.environment[AgentConversation.resumeEnvironmentKey], "fixture-repair")

        let reloadedManager = makeManager(savedWorkspaces, engine: FakeTerminalEngine(), center: persisted)
        reloadedManager.isTaskWorkspace = { $0 == task }
        var changes = 0
        persisted.onChange = { changes += 1 }
        reloadedManager.restoreSessionsFromLastRun()
        XCTAssertEqual(changes, 0, "第二次啟動不應再次寫入部門")
    }

    func testStartupRepairsDepartmentChainInEitherRegistrationOrder() throws {
        for reversed in [false, true] {
            try verifyDepartmentRepairs([(0, 1, 1), (1, 2, 2)], reversed: reversed)
        }
    }

    func testStartupRepairsDepartmentsThatSwappedWorkspacesTogether() throws {
        try verifyDepartmentRepairs([(0, 1, 1), (1, 0, 0)])
    }

    func testStartupKeepsDepartmentChainWhenLastWorkspaceRemainsOccupied() throws {
        for occupantHasPane in [false, true] {
            try verifyDepartmentRepairs([(0, 1, 0), (1, 2, 1), (2, occupantHasPane ? 2 : nil, 2)])
        }
    }

    private func verifyDepartmentRepairs(
        _ placements: [(registered: Int, pane: Int?, expected: Int)], reversed: Bool = false
    ) throws {
        let store = try DepartmentTestScene()
        let previous = makeManager(engine: FakeTerminalEngine(), center: store.center)
        let workspaces = try ["A", "B", "C"].map {
            try previous.createWorkspace(name: $0, workingDirectory: "/fixture", linkToProject: false)
        }
        let panes = try workspaces.map { try XCTUnwrap(previous.workspace($0)?.selectedTab?.activePaneID) }
        let registrationOrder = reversed ? Array(placements.reversed()) : placements
        let expected = try registrationOrder.map { placement in
            let department = try store.center.createDepartment(DepartmentDraft(
                name: "部門 \(placement.registered + 1)", duty: "測試", workspaceID: workspaces[placement.registered],
                agentType: .claude, paneID: placement.pane.map { panes[$0] } ?? PaneID()))
            return (department.id, workspaces[placement.expected])
        }
        previous.prepareForTermination()
        let center = try store.reload()
        let manager = makeManager(previous.document, engine: FakeTerminalEngine(), center: center)
        manager.restoreSessionsFromLastRun()

        let persisted = try store.reload()
        for (id, target) in expected {
            XCTAssertEqual(persisted.departments.first { $0.id == id }?.workspaceID, target,
                           "第一次啟動就應保存可修復的部門位置")
        }
        var changes = 0
        persisted.onChange = { changes += 1 }
        let second = makeManager(previous.document, engine: FakeTerminalEngine(), center: persisted)
        second.restoreSessionsFromLastRun()
        XCTAssertEqual(changes, 0, "第二次啟動不應再更新部門")
    }

    private func makeManager(
        _ document: WorkspaceDocument = WorkspaceDocument(), engine: FakeTerminalEngine, center: DepartmentCenter,
        socket: String = "/tmp/fixture.sock", environment: (@MainActor (SessionID, [String: String]) -> [String: String])? = nil
    ) -> WorkspaceManager {
        WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { terminal in
                terminal.codingAgent.map { AgentConversation(agent: $0, id: "fixture-\(terminal.title)") }
            }, sessionEnvironment: environment, departments: center, departmentSocketPath: socket)
    }

    private func runStub(configuration: TerminalSessionConfiguration, at directory: URL) throws -> [String] {
        let shell = directory.appendingPathComponent("test-shell")
        try executable("#!/bin/sh\n[ \"$1\" = -lic ] || exit 0\nexec /bin/sh -c \"$2\"\n", at: shell)
        let script = #"""
            #!/bin/sh
            printf '%s\0' "$@"
            """#
        for name in ["claude", "codex"] { try executable(script, at: directory.appendingPathComponent(name)) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", try XCTUnwrap(configuration.command)]
        process.currentDirectoryURL = directory
        process.environment = configuration.environment.merging([
            "SHELL": shell.path, "HOME": directory.path, "PATH": directory.path + ":/usr/bin:/bin",
        ]) { _, value in value }
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    private func executable(_ script: String, at url: URL) throws {
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}

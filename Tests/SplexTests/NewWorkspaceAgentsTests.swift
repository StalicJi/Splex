import AppKit
import XCTest
@testable import Splex

@MainActor
final class NewWorkspaceAgentsTests: XCTestCase {
    func testModelsAndSelectionsUseAnIsolatedHome() throws {
        let fixture = try TrustFolderFixture()
        let (agents, defaults) = makeAgents(fixture)
        let models = try fixture.directory(".codex").appendingPathComponent("models_cache.json")
        XCTAssertEqual(agents.models(for: .claude), ["fable", "opus", "sonnet", "haiku"])
        XCTAssertEqual(agents.models(for: .terminal), [])
        XCTAssertEqual(agents.models(for: .codex), [])

        for invalid in ["{bad", "{}", #"{"models":42}"#] {
            try invalid.write(to: models, atomically: true, encoding: .utf8)
            XCTAssertEqual(agents.models(for: .codex), [])
        }
        try #"""
        {"models":[
          {"slug":"second","visibility":"list"}, {"slug":"hidden","visibility":"hide"},
          {"slug":12,"visibility":"list"}, {"slug":"bad-type","visibility":true},
          {"slug":"a\"; touch x; \"","visibility":"list"}, {"slug":"--oss","visibility":"list"},
          {"slug":"","visibility":"list"}, {"slug":"custom/provider:model-1.0","visibility":"list"}
        ]}
        """#.write(to: models, atomically: true, encoding: .utf8)
        XCTAssertEqual(agents.models(for: .codex), ["second", "custom/provider:model-1.0"])
        XCTAssertEqual(agents.lastSelection, .init(agent: .terminal, model: nil))
        agents.remember(.init(agent: .codex, model: "second"))
        XCTAssertEqual(agents.lastSelection, .init(agent: .codex, model: "second"))
        try #"{"models":[]}"#.write(to: models, atomically: true, encoding: .utf8)
        XCTAssertEqual(agents.lastSelection, .init(agent: .codex, model: nil))
        defaults.set("unknown", forKey: NewWorkspaceAgents.agentKey)
        XCTAssertEqual(agents.lastSelection, .init(agent: .terminal, model: nil))
    }

    func testShellPassesModelAndTrustAsLiteralArgumentsAndReturnsToLoginShell() throws {
        let fixture = try TrustFolderFixture()
        let directory = try fixture.directory("專案 '雙\" 引號")
        let cli = try fixture.directory("bin")
        let (agents, _) = makeAgents(fixture)
        let model = "模型 ' 和 \" $(touch x)"
        for mock in ["claude", "codex"] {
            let executable = cli.appendingPathComponent(mock)
            try #"""
            #!/bin/sh
            printf '%s\n' "$#" "$@" > "$SPLEX_FIXTURE_ARGUMENTS"
            exit "$SPLEX_FIXTURE_EXIT"
            """#.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        let argumentFile = fixture.root.appendingPathComponent("arguments")
        for shell in ["/bin/zsh", "/bin/bash"] {
            for agent in [NewWorkspaceAgents.Agent.claude, .codex] {
                for (model, exit) in [(model, "0"), (nil, "3")] {
                    let selection = NewWorkspaceAgents.Selection(agent: agent, model: model)
                    let launch = try XCTUnwrap(agents.launch(selection, directory: directory.path))
                    XCTAssertFalse(try XCTUnwrap(launch.command).contains("touch x"))
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/bash")
                    process.currentDirectoryURL = directory
                    process.arguments = ["--noprofile", "--norc", "-c", "exec -l " + (try XCTUnwrap(launch.command))]
                    process.environment = launch.environment.merging([
                        "HOME": fixture.root.path, "ZDOTDIR": fixture.root.path, "SHELL": shell,
                        "PATH": cli.path + ":/usr/bin:/bin", "SPLEX_FIXTURE_ARGUMENTS": argumentFile.path,
                        "SPLEX_FIXTURE_EXIT": exit,
                    ]) { _, fixtureValue in fixtureValue }
                    // macOS 的系統 login 設定會重排 PATH，fixture 也透過登入設定補上自己的假 CLI。
                    try #"export PATH="$HOME/bin:/usr/bin:/bin""#.write(
                        to: fixture.root.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
                    try #"export PATH="$HOME/bin:/usr/bin:/bin""#.write(
                        to: fixture.root.appendingPathComponent(".bash_profile"), atomically: true, encoding: .utf8)
                    let input = Pipe()
                    let output = Pipe()
                    process.standardInput = input
                    process.standardOutput = output
                    process.standardError = output
                    try process.run()
                    let probe = #"printf 'SPLEX_fixture_after:%s:%s\n' "${SPLEX_AGENT_MODEL-unset}" "${SPLEX_CODEX_TRUST-unset}"; exit 0"#
                    try input.fileHandleForWriting.write(contentsOf: Data((probe + "\n").utf8))
                    try input.fileHandleForWriting.close()
                    let captured = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    process.waitUntilExit()
                    XCTAssertEqual(process.terminationStatus, 0)
                    XCTAssertTrue(captured.contains("SPLEX_fixture_after:unset:unset"), captured)
                    var expected: [String] = []
                    if agent == .codex { expected += ["-c", CodexFolderTrust.override(for: directory.path)] }
                    if let model { expected.append("--model=" + model) }
                    XCTAssertEqual(try String(contentsOf: argumentFile, encoding: .utf8),
                                   ([String(expected.count)] + expected).joined(separator: "\n") + "\n")
                    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("x").path))
                }
            }
        }
    }

    func testFormUpdatesTrustScopeAndUsesDisplayedSnapshot() throws {
        let fixture = try TrustFolderFixture()
        let (agents, _) = makeAgents(fixture)
        let plain = try fixture.directory("plain")
        let first = try fixture.directory("first")
        let second = try fixture.directory("second")
        try fixture.git(["init", "-q", first.path])
        try fixture.git(["init", "-q", second.path])
        let firstChild = try fixture.directory("first/child")
        let secondChild = try fixture.directory("second/child")
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: firstChild)

        let form = CreateWorkspaceForm(defaultDirectory: plain.path, agents: agents)
        XCTAssertEqual(form.selection.agent, .terminal)
        XCTAssertFalse(form.modelMenu.isEnabled)
        form.agentMenu.selectItem(at: 1)
        form.changeAgent()
        XCTAssertEqual(form.modelMenu.itemTitles, ["沿用 CLI 設定", "fable", "opus", "sonnet", "haiku"])
        XCTAssertNil(form.trustNote.toolTip)
        for (directory, note) in [(first, nil), (firstChild, first.path), (fixture.root.appendingPathComponent("missing"), nil)] {
            form.directoryField.stringValue = directory.path
            form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: form.directoryField))
            XCTAssertEqual(form.trustNote.toolTip, note)
        }
        form.directoryField.stringValue = alias.path
        form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: form.directoryField))
        XCTAssertEqual(form.trustNote.toolTip, first.path)
        form.agentMenu.selectItem(at: 2)
        form.changeAgent()
        XCTAssertEqual(form.modelMenu.itemTitles, ["沿用 CLI 設定"])
        XCTAssertNil(form.trustNote.toolTip)
        form.agentMenu.selectItem(at: 1)
        form.changeAgent()
        XCTAssertEqual(form.trustNote.toolTip, first.path)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: secondChild)

        let engine = FakeTerminalEngine()
        let manager = makeManager(engine)
        let id = try form.createWorkspace(in: manager)
        XCTAssertEqual(manager.workspace(id)?.workingDirectory, (alias.path as NSString).standardizingPath)
        let original = try XCTUnwrap(form.trustTarget)
        XCTAssertEqual(original.folderPath, firstChild.path)
        XCTAssertFalse(original.isStillCurrent())
    }

    func testSheetSavesOnlyAfterCreateEvenWhenTerminalLaunchFails() throws {
        let fixture = try TrustFolderFixture()
        let (agents, defaults) = makeAgents(fixture)
        let cache = try fixture.directory(".codex").appendingPathComponent("models_cache.json")
        try #"{"models":[{"slug":"model-1","visibility":"list"}]}"#.write(to: cache, atomically: true, encoding: .utf8)
        let old = WorkspaceActions.newWorkspaceAgents
        defer { WorkspaceActions.newWorkspaceAgents = old }
        WorkspaceActions.newWorkspaceAgents = agents
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let engine = FakeTerminalEngine()
        let manager = makeManager(engine)
        var created = 0

        for (agentIndex, modelIndex, directory, confirm, expectedAgent, expectedModel) in [
            (2, 1, fixture.root.path, false, NewWorkspaceAgents.Agent.terminal, nil as String?),
            (2, 1, fixture.root.appendingPathComponent("missing").path, true, .terminal, nil),
            (2, 1, fixture.root.path, true, .codex, "model-1"),
            (1, 1, fixture.root.path, false, .codex, "model-1"),
            (1, 1, fixture.root.path, true, .claude, "fable"),
        ] {
            WorkspaceActions.createWorkspace(manager: manager, window: window) { created += 1 }
            let sheet = try XCTUnwrap(window.attachedSheet)
            let views = descendants(try XCTUnwrap(sheet.contentView))
            let agent = try XCTUnwrap(views.compactMap { $0 as? NSPopUpButton }
                .first { $0.accessibilityLabel() == "Agent" })
            let model = try XCTUnwrap(views.compactMap { $0 as? NSPopUpButton }
                .first { $0.accessibilityLabel() == "模型" })
            XCTAssertEqual(agent.selectedItem?.title, agents.lastSelection.agent.title)
            XCTAssertEqual(model.selectedItem?.title, agents.lastSelection.model ?? "沿用 CLI 設定")
            agent.selectItem(at: agentIndex)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(agent.action), to: agent.target, from: agent))
            model.selectItem(at: modelIndex)
            let field = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.isEditable && $0.placeholderString == nil })
            field.stringValue = directory
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            if agentIndex == 1, confirm { engine.failNextSession = true }
            window.endSheet(sheet, returnCode: confirm ? .alertFirstButtonReturn : .alertSecondButtonReturn)
            if let error = window.attachedSheet { window.endSheet(error) }
            XCTAssertEqual(agents.lastSelection, .init(agent: expectedAgent, model: expectedModel))
        }
        XCTAssertEqual(created, 2)
        XCTAssertEqual(manager.workspaces.count, 2)
        XCTAssertEqual(engine.createdSessions.count, 1)
        XCTAssertEqual(engine.createdSessions.first?.configuration.environment[NewWorkspaceAgents.modelEnvironmentKey], "model-1")
        XCTAssertEqual(defaults.string(forKey: NewWorkspaceAgents.agentKey), "claude")
    }

    func testFormLayoutAndScreenshots() throws {
        let fixture = try TrustFolderFixture()
        let (agents, _) = makeAgents(fixture)
        let cache = try fixture.directory(".codex").appendingPathComponent("models_cache.json")
        let longModel = "provider/" + String(repeating: "long-model-name-", count: 10) + "end"
        try "{\"models\":[{\"slug\":\"\(longModel)\",\"visibility\":\"list\"}]}"
            .write(to: cache, atomically: true, encoding: .utf8)
        let repo = try fixture.directory(String(repeating: "長路徑-", count: 20) + "/repo")
        try fixture.git(["init", "-q", repo.path])
        let child = try fixture.directory(repo.path.replacingOccurrences(of: fixture.root.path + "/", with: "") + "/child")
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        var sizes: [NSSize] = []
        var rows: [[CGFloat]] = []
        for (scene, appearance, agent, model) in [
            ("dark", NSAppearance.Name.darkAqua, NewWorkspaceAgents.Agent.codex, longModel as String?),
            ("light", .aqua, .codex, longModel),
            ("terminal", .aqua, .terminal, nil),
            ("repo", .aqua, .claude, nil),
        ] {
            agents.remember(.init(agent: agent, model: model))
            let form = CreateWorkspaceForm(defaultDirectory: child.path, agents: agents)
            XCTAssertEqual(form.view.frame.height, 168)
            let alert = form.makeAlert()
            parent.appearance = NSAppearance(named: appearance)
            alert.beginSheetModal(for: parent)
            let window = try XCTUnwrap(parent.attachedSheet)
            defer { parent.endSheet(window) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let view = try XCTUnwrap(window.contentView)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.wantsLayer = true
                view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            view.layoutSubtreeIfNeeded()
            sizes.append(view.bounds.size)
            rows.append([form.nameField, form.directoryField, form.agentMenu, form.modelMenu, form.trustNote]
                .map { $0.convert($0.bounds, to: view).midY })
            XCTAssertEqual(form.agentMenu.frame.width, form.modelMenu.frame.width, accuracy: 0.5)
            XCTAssertEqual(form.modelMenu.isEnabled, agent != .terminal)
            XCTAssertTrue(view.bounds.contains(form.modelMenu.convert(form.modelMenu.bounds, to: view)))
            XCTAssertTrue(form.view.isDescendant(of: view))
            XCTAssertTrue(view.bounds.contains(form.trustNote.convert(form.trustNote.bounds, to: view)))
            XCTAssertEqual(form.trustNote.lineBreakMode, .byTruncatingMiddle)
            try capturePaletteScreenshot(of: view, named: "new-workspace-agent-\(scene)", in: self)
        }
        XCTAssertTrue(sizes.allSatisfy { $0 == sizes.first })
        let firstRows = try XCTUnwrap(rows.first)
        for positions in rows.dropFirst() {
            for (actual, expected) in zip(positions, firstRows) {
                XCTAssertEqual(actual, expected, accuracy: 0.5)
            }
        }
    }

    private func makeAgents(_ fixture: TrustFolderFixture) -> (NewWorkspaceAgents, UserDefaults) {
        let defaults = UserDefaults(suiteName: "SplexTests.\(fixture.root.lastPathComponent)")!
        addTeardownBlock { defaults.removePersistentDomain(forName: "SplexTests.\(fixture.root.lastPathComponent)") }
        return (NewWorkspaceAgents(home: fixture.root, defaults: defaults), defaults)
    }

    private func makeManager(_ engine: FakeTerminalEngine) -> WorkspaceManager {
        WorkspaceManager(document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
                         autosaver: nil, locateConversation: { _ in nil })
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}

extension NewWorkspaceAgentsTests {
    func testOverlappingAttemptsStayWithTheirOriginalSessionAfterMoveAndRestart() throws {
        let fixture = try TrustFolderFixture()
        let first = try fixture.directory("first")
        let second = try fixture.directory("second")
        var time = 0.0
        let automation = ClaudeTrustAutomation(
            clock: { time }, startDate: { _ in Date(timeIntervalSince1970: 1) },
            workingDirectory: { $0 == 1 ? first.path : second.path })
        defer { automation.stop() }
        let agents = NewWorkspaceAgents(home: fixture.root, defaults: nil, trustAutomation: automation)
        let engine = FakeTerminalEngine()
        let manager = makeManager(engine)
        let firstForm = CreateWorkspaceForm(defaultDirectory: first.path, agents: agents)
        firstForm.agentMenu.selectItem(at: 1)
        firstForm.changeAgent()
        let source = try firstForm.createWorkspace(in: manager)
        let pane = try XCTUnwrap(manager.workspace(source)?.selectedTab?.activePaneID)
        let secondForm = CreateWorkspaceForm(defaultDirectory: second.path, agents: agents)
        secondForm.agentMenu.selectItem(at: 1)
        secondForm.changeAgent()
        let secondID = try secondForm.createWorkspace(in: manager)
        let destination = try manager.createWorkspace(name: "目的地", workingDirectory: fixture.root.path, linkToProject: false)
        let original = engine.createdSessions[0]
        let unrelated = engine.createdSessions[1]
        for (session, path, pid) in [(original, first.path, 1), (unrelated, second.path, 2)] {
            session.codingAgent = .claude
            session.foregroundProcessID = Int32(pid)
            session.trustScreenText = trustScreen(path: path, selection: .yes)
        }
        for _ in 0..<3 {
            time += 0.25
            automation.checkAttempts()
        }
        unrelated.hasUserInteraction = true
        XCTAssertTrue(manager.transfer(.pane(pane), to: destination))
        manager.selectWorkspace(secondID)
        for _ in 0..<4 {
            time += 0.25
            automation.checkAttempts()
        }
        XCTAssertEqual(original.trustKeys, [.return])
        XCTAssertEqual(unrelated.trustKeys, [])

        manager.terminateSessions(in: destination)
        manager.restartSession(in: pane, workspaceID: destination)
        let restarted = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertFalse(restarted === original)
        restarted.codingAgent = .claude
        restarted.foregroundProcessID = 1
        restarted.trustScreenText = original.trustScreenText
        for _ in 0..<6 {
            time += 0.25
            automation.checkAttempts()
        }
        XCTAssertEqual(restarted.trustKeys, [])
        XCTAssertNil(restarted.configuration.command)
    }

    func testSwitchingTheFormSymlinkCannotApproveAnotherWorktree() throws {
        let fixture = try TrustFolderFixture()
        let first = try fixture.committedRepository("repo-a")
        let second = try fixture.committedRepository("repo-b")
        let worktreeA = fixture.root.appendingPathComponent("worktree-a")
        let worktreeB = fixture.root.appendingPathComponent("worktree-b")
        try fixture.git(["-C", first.path, "worktree", "add", "-q", "--detach", worktreeA.path])
        try fixture.git(["-C", second.path, "worktree", "add", "-q", "--detach", worktreeB.path])
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: worktreeA)

        var time = 0.0
        let automation = ClaudeTrustAutomation(
            clock: { time }, startDate: { _ in Date(timeIntervalSince1970: 1) }, workingDirectory: { _ in worktreeB.path })
        defer { automation.stop() }
        let agents = NewWorkspaceAgents(home: fixture.root, defaults: nil, trustAutomation: automation)
        let form = CreateWorkspaceForm(defaultDirectory: alias.path, agents: agents)
        form.agentMenu.selectItem(at: 1)
        form.changeAgent()
        XCTAssertEqual(form.trustNote.toolTip, first.path)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: worktreeB)

        let engine = FakeTerminalEngine()
        let manager = makeManager(engine)
        let id = try form.createWorkspace(in: manager)
        XCTAssertNotNil(manager.workspace(id))
        let session = try XCTUnwrap(engine.createdSessions.first)
        session.codingAgent = .claude
        session.foregroundProcessID = 91
        session.trustScreenText = trustScreen(path: second.path, repository: true, openedFrom: worktreeB.path, selection: .yes)
        for _ in 0..<8 {
            time += 0.25
            automation.checkAttempts()
        }
        XCTAssertEqual(session.trustKeys, [])
    }
}

extension NewWorkspaceAgentsTests {
    func testMenuAndEmptyWorkspaceEntriesLaunchTheSelectedAgentInOneFocusedTerminal() throws {
        let fixture = try TrustFolderFixture()
        let folder = try fixture.directory("工作區 '含\"引號")
        let cache = try fixture.directory(".codex").appendingPathComponent("models_cache.json")
        try #"{"models":[{"slug":"model-1","visibility":"list"}]}"#.write(to: cache, atomically: true, encoding: .utf8)
        let (agents, _) = makeAgents(fixture)
        let previous = WorkspaceActions.newWorkspaceAgents
        defer { WorkspaceActions.newWorkspaceAgents = previous }
        WorkspaceActions.newWorkspaceAgents = agents

        for fromEmpty in [false, true] {
            for agent in NewWorkspaceAgents.Agent.allCases {
                let engine = FakeTerminalEngine()
                engine.makeFocusView = { WorkspaceAgentFocusView() }
                let manager = makeManager(engine)
                let issues = makeIssueListDoubles()
                let controller = MainWindowController(
                    manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
                    gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
                    issueListDefaults: issues.defaults)
                let window = try XCTUnwrap(controller.window)
                window.setFrameAutosaveName("")
                window.orderFront(nil)
                defer {
                    if let sheet = window.attachedSheet { window.endSheet(sheet) }
                    window.orderOut(nil)
                }
                agents.remember(.init(agent: .terminal, model: nil))
                if fromEmpty {
                    let empty = descendants(try XCTUnwrap(window.contentView)).compactMap { $0 as? NSButton }
                        .first { $0.title == "新增 Workspace…" }
                    try XCTUnwrap(empty).performClick(nil)
                } else {
                    controller.newWorkspace(nil)
                }

                let sheet = try XCTUnwrap(window.attachedSheet)
                let views = descendants(try XCTUnwrap(sheet.contentView))
                let nameField = try XCTUnwrap(sheet.initialFirstResponder as? NSTextField)
                XCTAssertEqual(nameField.placeholderString, "預設為資料夾名稱")
                let agentMenu = try XCTUnwrap(views.compactMap { $0 as? NSPopUpButton }
                    .first { $0.accessibilityLabel() == "Agent" })
                let modelMenu = try XCTUnwrap(views.compactMap { $0 as? NSPopUpButton }
                    .first { $0.accessibilityLabel() == "模型" })
                XCTAssertEqual(agentMenu.titleOfSelectedItem, "只開終端機")
                XCTAssertFalse(modelMenu.isEnabled)
                agentMenu.selectItem(withTitle: agent.title)
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(agentMenu.action), to: agentMenu.target, from: agentMenu))
                if agent != .terminal, fromEmpty { modelMenu.selectItem(at: 1) }
                let field = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.isEditable && $0 !== nameField })
                field.stringValue = folder.path
                field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
                let create = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == "建立" })
                create.performClick(nil)
                let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
                XCTAssertEqual(tab.paneSessions.count, 1)
                XCTAssertEqual(engine.createdSessions.count, 1)
                let session = try XCTUnwrap(engine.createdSessions.first)
                XCTAssertTrue(window.firstResponder === session.focusView)
                let expected = agents.launch(.init(agent: agent, model: modelMenu.indexOfSelectedItem > 0
                    ? modelMenu.titleOfSelectedItem : nil), directory: folder.path)
                XCTAssertEqual(session.configuration.command, expected?.command)
                XCTAssertEqual(session.configuration.environment[NewWorkspaceAgents.modelEnvironmentKey],
                               expected?.environment[NewWorkspaceAgents.modelEnvironmentKey])
                XCTAssertEqual(session.configuration.environment[CodexFolderTrust.environmentKey],
                               expected?.environment[CodexFolderTrust.environmentKey])
                if agent == .codex {
                    XCTAssertNotNil(session.configuration.environment[CodexFolderTrust.environmentKey])
                }
            }
        }
    }
}

private final class WorkspaceAgentFocusView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

extension NewWorkspaceAgentsTests {
    func testClosingDeletingAndEndingTheAppStopAnAttemptBeforeReturn() throws {
        let fixture = try TrustFolderFixture()
        let folder = try fixture.directory("workspace")
        for action in ["close", "delete", "quit"] {
            var time = 0.0
            let automation = ClaudeTrustAutomation(
                clock: { time }, startDate: { _ in Date(timeIntervalSince1970: 1) }, workingDirectory: { _ in folder.path })
            defer { automation.stop() }
            let agents = NewWorkspaceAgents(home: fixture.root, defaults: nil, trustAutomation: automation)
            let engine = FakeTerminalEngine()
            let manager = makeManager(engine)
            let form = CreateWorkspaceForm(defaultDirectory: folder.path, agents: agents)
            form.agentMenu.selectItem(at: 1)
            form.changeAgent()
            let workspace = try form.createWorkspace(in: manager)
            let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
            let session = try XCTUnwrap(engine.createdSessions.first)
            session.codingAgent = .claude
            session.foregroundProcessID = 42
            session.trustScreenText = trustScreen(path: folder.path, selection: .yes)
            for _ in 0..<4 {
                time += 0.25
                automation.checkAttempts()
            }
            switch action {
            case "close":
                manager.terminateSessions(in: workspace)
                manager.restartSession(in: tab.activePaneID, workspaceID: workspace)
                let restarted = try XCTUnwrap(engine.createdSessions.last)
                XCTAssertFalse(restarted === session)
                restarted.codingAgent = .claude
                restarted.foregroundProcessID = 42
                restarted.trustScreenText = session.trustScreenText
            case "delete":
                manager.deleteWorkspace(workspace)
            default:
                let previous = WorkspaceActions.newWorkspaceAgents
                WorkspaceActions.newWorkspaceAgents = agents
                defer { WorkspaceActions.newWorkspaceAgents = previous }
                let delegate = AppDelegate(terminalEngine: engine)
                delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
                XCTAssertTrue(engine.isShutDown)
            }
            for _ in 0..<6 {
                time += 0.25
                automation.checkAttempts()
            }
            XCTAssertTrue(engine.createdSessions.allSatisfy { $0.trustKeys.isEmpty }, action)
        }
    }
}

extension NewWorkspaceAgentsTests {
    func testSelectedHomeInsideRepositoryDisclosesTheParentRepository() throws {
        let fixture = try TrustFolderFixture()
        try fixture.git(["init", "-q", fixture.root.path])
        let home = try fixture.directory("home")
        let form = CreateWorkspaceForm(
            defaultDirectory: home.path, agents: NewWorkspaceAgents(home: home, defaults: nil))
        form.agentMenu.selectItem(withTitle: "claude")
        form.changeAgent()

        XCTAssertEqual(form.trustNote.stringValue, "claude 會信任整個 repo：\(fixture.root.path)")
        XCTAssertEqual(form.trustNote.toolTip, fixture.root.path)
    }
}

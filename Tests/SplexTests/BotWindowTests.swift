import AppKit
import XCTest
@testable import Splex

@MainActor
final class BotWindowTests: XCTestCase {
    func testBotMenuPreservesOriginalActionsWithoutShortcuts() throws {
        let menu = try XCTUnwrap(MainMenu.make().items.first { $0.submenu?.title == "Bot" }?.submenu)
        XCTAssertEqual(Array(menu.items.prefix(6)).map(\.title), [
            "顯示或隱藏 Bot", "新增 Bot…", "編輯 Bot…", "修改記憶…", "停止", "刪除 Bot…",
        ])
        XCTAssertTrue(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
    }
}

@MainActor
private final class BotTerminalFocusView: NSView {
    private(set) var receivedKeys: [String] = []
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { receivedKeys.append(event.characters ?? "") }
}

@MainActor
extension XCTestCase {
    func botTestWindow(center: BotCenter?, projects: [ProjectModel] = [], workspaceCount: Int = 1,
                       issuesEnabled: Bool = false, isActive: Bool = false) throws ->
        (controller: MainWindowController, window: NSWindow, manager: WorkspaceManager, engine: FakeTerminalEngine) {
        let engine = FakeTerminalEngine()
        engine.makeView = { BotTerminalFocusView() }
        let manager = WorkspaceManager(
            document: WorkspaceDocument(projects: projects), sessions: TerminalSessionManager(engine: engine),
            autosaver: nil, directoryExists: { _ in true }, isAppActive: { isActive }, locateConversation: { _ in nil })
        for index in 0..<workspaceCount {
            try manager.createWorkspace(name: "模擬專案 \(index + 1)", workingDirectory: "/work/\(index)", linkToProject: false)
        }
        let issues = makeIssueListDoubles(isGitHubEnabled: issuesEnabled)
        let controller = MainWindowController(manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
                                              botCenter: center, git: FakeTaskGit(), logRoot: TestCheckLogs.root, gitLab: issues.gitLab,
                                              gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
                                              issueListDefaults: issues.defaults)
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1180, height: 720))
        window.contentView?.layoutSubtreeIfNeeded()
        addTeardownBlock { @MainActor [controller] in
            if let window = controller.window {
                if let sheet = window.attachedSheet { window.endSheet(sheet) }
                for child in window.childWindows ?? [] { child.orderOut(nil) }
                window.orderOut(nil)
            }
        }
        return (controller, window, manager, engine)
    }

    func botViews<T: NSView>(_ type: T.Type, in root: NSView?) -> [T] {
        guard let root else { return [] }
        return (root as? T).map { [$0] } ?? root.subviews.flatMap { botViews(type, in: $0) }
    }

    func botButton(_ title: String, in view: NSView?) throws -> NSButton {
        try XCTUnwrap(botViews(NSButton.self, in: view).first { $0.title == title }, "缺少 \(title) 按鈕")
    }

    func botContent(_ window: NSWindow) throws -> WorkspaceContentViewController {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems[1].viewController as? WorkspaceContentViewController)
    }
}

extension BotWindowTests {
    func testCoverProtectsTerminalAndSelectedWorkspaceRowRestoresFocusAndInspector() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center, isActive: true)
        let split = try XCTUnwrap(host.window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems[0].viewController as? WorkspaceSidebarViewController)
        let table = try XCTUnwrap(botViews(NSTableView.self, in: sidebar.view).first)
        let session = try XCTUnwrap(host.engine.createdSessions.first)
        let terminal = try XCTUnwrap(session.view as? BotTerminalFocusView)
        XCTAssertTrue(host.window.makeFirstResponder(terminal))
        let size = terminal.frame.size
        XCTAssertGreaterThan(size.width, 0)
        XCTAssertFalse(host.controller.isInspectorVisible)
        host.controller.showBot(bot.id)
        host.window.contentView?.layoutSubtreeIfNeeded()

        let chat = try XCTUnwrap(host.controller.botChat)
        let content = try botContent(host.window)
        XCTAssertTrue(content.isTerminalCovered)
        XCTAssertTrue(host.controller.isInspectorVisible)
        XCTAssertTrue(host.window.firstResponder === chat.composer)
        XCTAssertEqual(terminal.frame.size, size)
        host.window.setContentSize(NSSize(width: 760, height: 590))
        host.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(host.controller.isInspectorVisible)
        XCTAssertEqual(terminal.frame.size, size, "縮放視窗時，被蓋住的終端機仍保留原尺寸")
        host.window.setContentSize(NSSize(width: 1180, height: 720))
        host.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(host.controller.isInspectorVisible)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: host.window.windowNumber, context: nil,
                                                  characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        host.window.firstResponder?.keyDown(with: event)
        XCTAssertEqual(chat.composer.string, "a")
        XCTAssertTrue(terminal.receivedKeys.isEmpty)
        XCTAssertTrue(session.simulateAttention(.bell))
        XCTAssertEqual(host.manager.attentionCount, 1)
        XCTAssertTrue(MainWindowController.terminalActions.allSatisfy { action in
            !host.controller.validateMenuItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
        })
        XCTAssertGreaterThanOrEqual(table.selectedRow, 0)
        sidebar.activateRow(table.selectedRow)

        XCTAssertFalse(content.isTerminalCovered)
        XCTAssertFalse(host.controller.isInspectorVisible)
        XCTAssertTrue(host.window.firstResponder === session.focusView)
        XCTAssertEqual(host.manager.attentionCount, 0)
    }

    func testCoverExitsRestoreVisibleInspectorAndKeepIssueListMutuallyExclusive() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center, issuesEnabled: true)
        let content = try botContent(host.window)
        let session = try XCTUnwrap(host.engine.createdSessions.first)
        let id = try XCTUnwrap(host.manager.selectedWorkspace?.selectedTab?.paneSessions.values.first)
        host.controller.toggleInspectorPanel(nil)
        XCTAssertTrue(host.controller.isInspectorVisible)

        host.controller.showBot(bot.id)
        host.controller.toggleGitLab(nil)
        XCTAssertFalse(content.isShowingBotChat)
        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertTrue(host.window.firstResponder === content.gitLab.listView.table)
        host.controller.showBot(bot.id)
        XCTAssertFalse(content.isShowingGitLab)

        for exit in [
            { host.controller.cancelOperation(nil) },
            { host.controller.toggleBot(nil) },
            { host.controller.reveal(id) },
        ] {
            host.controller.showBot(bot.id)
            exit()
            XCTAssertFalse(content.isTerminalCovered)
            XCTAssertTrue(host.controller.isInspectorVisible)
            XCTAssertTrue(host.window.firstResponder === session.focusView)
        }
        host.controller.showBot(bot.id)
        host.controller.toggleGitHistory(nil)
        XCTAssertTrue(content.isShowingGitHistory)
        XCTAssertFalse(content.isShowingBotChat)
        XCTAssertFalse(host.window.firstResponder === session.focusView)
    }

    func testQuickJumpSSHAndNewSheetsLeaveTheConversation() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center, workspaceCount: 2)
        let content = try botContent(host.window)
        let workspace = try XCTUnwrap(host.manager.workspaces.first)
        host.controller.showBot(bot.id)
        host.controller.presentQuickJump(nil)
        let quickJump = try XCTUnwrap(host.window.childWindows?.compactMap { $0 as? QuickJumpPanel }.first)
        quickJump.dismiss(with: .workspace(workspace.id))
        XCTAssertFalse(content.isShowingBotChat)
        XCTAssertEqual(host.manager.selectedWorkspace?.id, workspace.id)
        let sessionID = try XCTUnwrap(workspace.selectedTab?.paneSessions.values.first)
        XCTAssertTrue(host.window.firstResponder === host.manager.liveSession(sessionID)?.focusView)

        let connection = try host.manager.addSSHConnection(name: "模擬遠端",
            command: SSHCommand(arguments: ["builder@example.invalid"]), to: workspace.id)
        let split = try XCTUnwrap(host.window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems[0].viewController as? WorkspaceSidebarViewController)
        let table = try XCTUnwrap(botViews(NSTableView.self, in: sidebar.view).first)
        host.controller.showBot(bot.id)
        sidebar.activateRow(table.selectedRow + 1)
        XCTAssertFalse(content.isShowingBotChat)
        XCTAssertEqual(host.engine.createdSessions.last?.configuration.initialInput,
                       SSHCommand(arguments: ["builder@example.invalid"]).launchInput)
        XCTAssertTrue(host.window.firstResponder === host.engine.createdSessions.last?.focusView)
        XCTAssertEqual(host.manager.sshEntries(in: workspace.id).first?.id, .saved(connection))

        for open in [{ host.controller.newWorkspace(nil) }, { host.controller.newTask(nil) }] {
            host.controller.showBot(bot.id)
            open()
            XCTAssertFalse(content.isShowingBotChat)
            let sheet = try XCTUnwrap(host.window.attachedSheet)
            host.window.endSheet(sheet)
        }
    }

    func testQuitStopsFakeRunnerAndReopensStoppedAndInterruptedMessages() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let conversation = bot.directConversationID
        let center = fixture.center
        try center.send("先記住", to: bot.id)
        try await fixture.runner(0).reply("記住了", remember: "模擬記憶")
        let remembered = await botEventually { center.bots.first?.memory == "模擬記憶" }
        XCTAssertTrue(remembered)
        try center.send("執行中", to: bot.id)
        let active = try await fixture.runner(1)
        defer { active.finish(.stopped) }
        try center.send("等待中", to: bot.id)
        let delegate = AppDelegate(terminalEngine: FakeTerminalEngine(), botCenter: center)
        XCTAssertTrue(delegate.hasUnfinishedBotMessages)
        let confirmation = AppDelegate.makeQuitConfirmation(hasTerminals: false, hasBots: delegate.hasUnfinishedBotMessages)
        XCTAssertTrue(confirmation.informativeText.contains("Bot"))
        guard case .loaded(let crashSnapshot) = fixture.repository.load() else { return XCTFail("缺少模擬當機存檔") }

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(active.stops, [true])
        XCTAssertFalse(delegate.hasUnfinishedBotMessages)
        let clean = fixture.makeCenter()
        XCTAssertEqual(clean.bots.first?.memory, "模擬記憶")
        XCTAssertEqual(clean.messages(in: conversation).map(\.state), [.completed, .stopped, .stopped])
        try fixture.repository.save(crashSnapshot)
        let recovered = fixture.makeCenter()
        XCTAssertEqual(recovered.messages(in: conversation).map(\.state), [.completed, .interrupted, .interrupted])
        XCTAssertEqual(fixture.runners.count, 2)

        for (restored, status) in [(clean, "已停止"), (recovered, "中斷")] {
            let host = try botTestWindow(center: restored)
            host.controller.showBot(bot.id)
            let chat = try XCTUnwrap(host.controller.botChat)
            XCTAssertTrue(botViews(NSTextField.self, in: chat.history.documentView).contains { $0.stringValue == status })
            try botButton("再試一次", in: chat).performClick(nil)
            let retried = try await fixture.runner(fixture.runners.count - 1)
            XCTAssertTrue(retried.request?.prompt.contains("執行中") == true)
            retried.finish(.stopped)
        }
    }

    func testCorruptBotFileReportsBackupAndWorkspaceStillWorks() throws {
        let fixture = try BotCenterFixture()
        try Data("損毀的模擬資料".utf8).write(to: fixture.repository.fileURL)
        let center = fixture.center
        let notice = try XCTUnwrap(AppDelegate.botLoadProblem(center, file: fixture.repository.fileURL))
        let filenames = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.url.path)
        let backup = try XCTUnwrap(filenames.first { $0 != "bots.json" })
        XCTAssertTrue(notice.contains(backup))
        XCTAssertTrue(notice.contains(fixture.directory.url.path))
        let host = try botTestWindow(center: center)
        XCTAssertEqual(host.manager.workspaces.count, 1)
        XCTAssertFalse(try botContent(host.window).isTerminalCovered)
    }
}

extension BotWindowTests {
    func testSidebarArrowLeavesBotAndKeepsFocusUntilReturn() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center, workspaceCount: 2)
        let sidebar = try XCTUnwrap(botViews(SidebarTableView.self, in: host.window.contentView).first)
        let content = try botContent(host.window)
        let first = try XCTUnwrap(host.manager.workspaces.first)
        let second = try XCTUnwrap(host.manager.workspaces.last)
        host.manager.selectWorkspace(second.id)
        host.controller.showBot(bot.id)
        host.controller.focusWorkspaceList(nil)
        XCTAssertTrue(host.window.firstResponder === sidebar)

        let up = String(try XCTUnwrap(UnicodeScalar(NSUpArrowFunctionKey)))
        let arrow = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                                                  timestamp: 0, windowNumber: host.window.windowNumber, context: nil,
                                                  characters: up, charactersIgnoringModifiers: up,
                                                  isARepeat: false, keyCode: 126))
        sidebar.keyDown(with: arrow)
        XCTAssertEqual(host.manager.selectedWorkspace?.id, first.id)
        XCTAssertFalse(content.isShowingBotChat)
        XCTAssertTrue(host.window.firstResponder === sidebar)

        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: host.window.windowNumber, context: nil,
                                                  characters: "\r", charactersIgnoringModifiers: "\r",
                                                  isARepeat: false, keyCode: 36))
        sidebar.keyDown(with: enter)
        let terminalID = try XCTUnwrap(first.selectedTab?.paneSessions.values.first)
        XCTAssertTrue(host.window.firstResponder === host.manager.liveSession(terminalID)?.focusView)
    }
}

extension BotWindowTests {
    func testNewBackgroundSaveFailureUsesWarningOnce() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center)
        host.controller.showBot(bot.id)
        try fixture.center.send("模擬背景回合", to: bot.id)
        let runner = try await fixture.runner(0)
        host.controller.toggleBot(nil)
        let path = fixture.repository.fileURL
        try FileManager.default.moveItem(at: path, to: path.appendingPathExtension("original"))
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        try runner.reply("模擬回覆")
        let shown = await botEventually {
            self.botViews(NSTextField.self, in: host.window.attachedSheet?.contentView).contains {
                $0.stringValue.contains("無法儲存 bots.json")
            }
        }
        XCTAssertTrue(shown)
        let warning = try XCTUnwrap(host.window.attachedSheet)
        host.window.endSheet(warning)
        try fixture.center.rewriteMemory(bot.id, memory: "同次存檔錯誤")
        // 讓延後到下一輪主執行緒才開啟的提示有機會送達。
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(host.window.attachedSheet)
        XCTAssertNil(host.controller.botChat?.botID)
    }

    func testManuallyExpandedInspectorKeepsOriginalContentAndVisibilityAfterBot() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center, workspaceCount: 2)
        let session = try XCTUnwrap(host.engine.createdSessions.last)
        session.codingAgent = .codex
        session.simulateTitleChange("原本 Workspace 的窗格")
        host.window.setContentSize(NSSize(width: 880, height: 720))
        host.window.contentView?.layoutSubtreeIfNeeded()
        let split = try XCTUnwrap(host.window.contentViewController as? NSSplitViewController)
        let item = try XCTUnwrap(split.splitViewItems.last)
        let workspaceInspector = try XCTUnwrap(item.viewController as? InspectorViewController)
        // 固定外窗尺寸，模擬 AppKit 以內部分割欄吸收手動展開的空間。
        item.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        let size = host.window.frame.size
        workspaceInspector.view.setFrameSize(NSSize(width: item.minimumThickness, height: workspaceInspector.view.frame.height))
        item.isCollapsed = false
        host.window.contentView?.layoutSubtreeIfNeeded()
        workspaceInspector.reload()
        _ = try XCTUnwrap(host.controller.isInspectorVisible ? item : nil, "重現手動展開後的分割欄狀態")
        XCTAssertEqual(host.window.frame.size, size)
        let inspector = workspaceInspector.view
        func visibleTexts() -> [String] {
            botViews(NSTextField.self, in: inspector).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
        }
        XCTAssertTrue(visibleTexts().contains("原本 Workspace 的窗格"))
        host.controller.showBot(bot.id)
        XCTAssertFalse(host.controller.isInspectorVisible)
        XCTAssertEqual(host.window.frame.size, size)
        host.controller.toggleBot(nil)
        host.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(host.controller.isInspectorVisible)
        XCTAssertTrue(visibleTexts().contains("原本 Workspace 的窗格"))
        XCTAssertFalse(visibleTexts().contains("權限"))
    }

    func testCommandNumberClosesBotOnlyForExistingWorkspaceIncludingCurrent() throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let host = try botTestWindow(center: fixture.center, workspaceCount: 2)
        let content = try botContent(host.window)
        host.manager.selectWorkspace(atIndex: 0)
        let savedMenu = NSApp.mainMenu
        NSApp.mainMenu = nil
        defer { NSApp.mainMenu = savedMenu }
        func press(_ digit: String, key: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: host.window.windowNumber, context: nil, characters: digit,
                charactersIgnoringModifiers: digit, isARepeat: false, keyCode: key))
            NSApp.sendEvent(event)
        }
        host.controller.showBot(bot.id)
        try press("9", key: 25)
        XCTAssertTrue(content.isShowingBotChat)
        try press("1", key: 18)
        XCTAssertFalse(content.isShowingBotChat)
        host.controller.showBot(bot.id)
        try press("2", key: 19)
        XCTAssertFalse(content.isShowingBotChat)
        XCTAssertEqual(host.manager.selectedWorkspace?.id, host.manager.workspaces[1].id)
    }
}

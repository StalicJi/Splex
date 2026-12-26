import AppKit
import XCTest
@testable import Splex

@MainActor
final class QuickJumpTests: XCTestCase {
    private final class TerminalFocusView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    private struct NotARepository: GitRepository {
        func refs() async throws -> GitRefs { throw GitError.notARepository }
        func fetch() async throws { throw GitError.notARepository }
        func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit] { throw GitError.notARepository }
        func commits(matching abbreviatedSHA: String) async throws -> [GitCommitMatch] { throw GitError.notARepository }
        func commitDetail(sha: String) async throws -> GitCommitDetail { throw GitError.notARepository }
        func diff(of change: GitFileChange, in commit: GitCommit) async throws -> GitDiff { throw GitError.notARepository }
        func tree(sha: String, directory: String) async throws -> [GitTreeEntry] { throw GitError.notARepository }
        func fileContent(sha: String, path: String) async throws -> GitFileContent { throw GitError.notARepository }
    }

    private let engine = FakeTerminalEngine()
    private lazy var manager = WorkspaceManager(
        document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
        directoryExists: { _ in true }, locateConversation: { _ in nil })

    @discardableResult
    private func workspace(_ name: String) throws -> WorkspaceID {
        try manager.createWorkspace(name: name, workingDirectory: "/work/\(name)", linkToProject: false)
    }

    private func makeWindowController() -> MainWindowController {
        _ = NSApplication.shared
        let issueList = makeIssueListDoubles()
        engine.makeFocusView = { TerminalFocusView() }
        let controller = MainWindowController(manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            makeGitRepository: { _ in NotARepository() },
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        addTeardownBlock { @MainActor in
            for case let panel as QuickJumpPanel in controller.window?.childWindows ?? [] { panel.dismiss() }
            controller.window?.orderOut(nil)
        }
        controller.window?.setFrameAutosaveName("")
        // 先顯示父視窗，避免 AppKit 在顯示子面板時才把焦點交給初次顯示的父視窗。
        controller.window?.orderFront(nil)
        return controller
    }

    private func menuItem() throws -> NSMenuItem {
        let workspaceMenu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "Workspace" }?.submenu)
        return try XCTUnwrap(workspaceMenu.items.first { $0.title == "快速跳轉…" })
    }

    private func open(_ controller: MainWindowController) throws -> (QuickJumpPanel, QuickJumpView) {
        let item = try menuItem()
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(controller.validateMenuItem(item))
        XCTAssertTrue(NSApp.sendAction(action, to: controller, from: item))
        let panel = try XCTUnwrap(controller.window?.childWindows?.first { $0 is QuickJumpPanel } as? QuickJumpPanel)
        return (panel, try XCTUnwrap(panel.contentView as? QuickJumpView))
    }

    private func search(_ query: String, in view: QuickJumpView) {
        view.searchField.stringValue = query
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.searchField))
        view.layoutSubtreeIfNeeded()
    }

    private func command(_ selector: Selector, in view: QuickJumpView) throws {
        let editor = try XCTUnwrap(view.searchField.currentEditor() as? NSTextView)
        XCTAssertTrue(view.control(view.searchField, textView: editor, doCommandBy: selector))
    }

    private func resultTable(in view: QuickJumpView) throws -> NSTableView {
        let scroll = try XCTUnwrap(view.subviews.first { $0 is NSScrollView } as? NSScrollView)
        return try XCTUnwrap(scroll.documentView as? NSTableView)
    }

    func testWorkspaceMenuOffersQuickJumpWithCommandP() throws {
        let item = try menuItem()
        XCTAssertEqual(item.keyEquivalent, "p")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(item.action, #selector(MainWindowController.presentQuickJump(_:)))
    }

    func testSearchMatchesNamesAcrossKindsAndRanksPrefixesFirst() throws {
        let older = try workspace("整合 Build")
        let current = try workspace("開發工具")
        let tab = try XCTUnwrap(manager.workspace(current)?.selectedTab)
        manager.renameTab(tab.id, in: current, to: "Build Mac")
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .claude
        session.simulateTitleChange("✳ 版面建置")
        let ssh = try manager.addSSHConnection(
            name: "Build Server", command: SSHCommand(arguments: ["builder@example.invalid"]), to: older)

        let catalog = QuickJumpCatalog(manager: manager)
        let all = catalog.results(matching: "")
        XCTAssertEqual(all.map(\.target.kind), [.workspace, .workspace, .tab, .tab, .pane, .pane, .ssh])
        XCTAssertEqual(all.first?.target, .workspace(current))
        XCTAssertEqual(catalog.results(matching: "bUiLd").map(\.target), [
            .tab(current, tab.id), .ssh(older, .saved(ssh)), .workspace(older),
        ])
        XCTAssertEqual(catalog.results(matching: "bmc").map(\.name), ["Build Mac"])
        XCTAssertEqual(catalog.results(matching: "合 build").map(\.name), ["整合 Build"])
        XCTAssertEqual(catalog.results(matching: "面建").map(\.name), ["版面建置"])
        XCTAssertEqual(catalog.results(matching: "版置").first?.workspaceName, "開發工具")
        XCTAssertTrue(catalog.results(matching: "不存在").isEmpty)
        XCTAssertEqual(all.first { $0.target == .tab(current, tab.id) }?.status, .running)
        XCTAssertNil(all.first { $0.target == .ssh(older, .saved(ssh)) }?.status)
    }

    func testEmptyResultsShowMessageAndReturnKeepsPanelOpen() throws {
        let controller = makeWindowController()
        _ = try workspace("開發")
        let (panel, view) = try open(controller)
        search("不存在", in: view)
        let message = view.subviews.compactMap { $0 as? NSTextField }
            .first { $0.stringValue == "沒有符合的項目" }
        XCTAssertEqual(message?.isHidden, false)
        try command(#selector(NSResponder.insertNewline(_:)), in: view)
        XCTAssertTrue(panel.parent === controller.window)
    }

    func testArrowsSkipGroupHeadingsAndStopAtBothEnds() throws {
        let controller = makeWindowController()
        _ = try workspace("開發")
        let (panel, view) = try open(controller)
        XCTAssertTrue(panel.firstResponder === view.searchField.currentEditor())
        let table = try resultTable(in: view)
        XCTAssertEqual(table.selectedRow, 1)
        try command(#selector(NSResponder.moveUp(_:)), in: view)
        XCTAssertEqual(table.selectedRow, 1)
        try command(#selector(NSResponder.moveDown(_:)), in: view)
        XCTAssertEqual(table.selectedRow, 3)
        try command(#selector(NSResponder.moveDown(_:)), in: view)
        XCTAssertEqual(table.selectedRow, 5)
        try command(#selector(NSResponder.moveDown(_:)), in: view)
        XCTAssertEqual(table.selectedRow, 5)
        try command(#selector(NSResponder.moveUp(_:)), in: view)
        XCTAssertEqual(table.selectedRow, 3)
    }

    func testEscapeAndOutsideClickReturnFocusToOriginalPane() throws {
        let controller = makeWindowController()
        let workspaceID = try workspace("開發")
        let window = try XCTUnwrap(controller.window)
        let original = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertTrue(window.makeFirstResponder(original.focusView))

        let (firstPanel, view) = try open(controller)
        try command(#selector(NSResponder.cancelOperation(_:)), in: view)
        XCTAssertNil(firstPanel.parent)
        XCTAssertTrue(window.firstResponder === original.focusView)

        let (secondPanel, _) = try open(controller)
        XCTAssertFalse(secondPanel.dismissIfOutside(windowNumber: secondPanel.windowNumber))
        XCTAssertTrue(secondPanel.parent === window)
        XCTAssertTrue(secondPanel.dismissIfOutside(windowNumber: window.windowNumber))
        XCTAssertNil(secondPanel.parent)
        XCTAssertTrue(window.firstResponder === original.focusView)
        XCTAssertEqual(manager.selectedWorkspace?.id, workspaceID)
    }

    func testMenuOpensCenteredPanelWithSidebarCollapsedAndInFocusMode() throws {
        let controller = makeWindowController()
        _ = try workspace("開發")
        let window = try XCTUnwrap(controller.window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems.first?.isCollapsed = true
        XCTAssertFalse(controller.isSidebarVisible)
        let (normalPanel, _) = try open(controller)
        let content = try XCTUnwrap(window.contentView)
        let contentFrame = window.convertToScreen(content.convert(content.bounds, to: nil))
        XCTAssertEqual(normalPanel.frame.midX, contentFrame.midX, accuracy: 1)
        XCTAssertEqual(normalPanel.frame.midY, contentFrame.midY, accuracy: 1)
        XCTAssertTrue(normalPanel.hasShadow)
        normalPanel.dismiss()

        controller.toggleFocusMode(nil)
        XCTAssertTrue(controller.isFocusModeOn)
        let (focusPanel, _) = try open(controller)
        XCTAssertTrue(focusPanel.parent === window)
        XCTAssertTrue(controller.isFocusModeOn)
    }

    func testReturnJumpsToWorkspaceAndTabAndDismissesPanel() throws {
        let controller = makeWindowController()
        let destination = try workspace("目的地")
        let tab = try XCTUnwrap(manager.workspace(destination)?.selectedTab)
        manager.renameTab(tab.id, in: destination, to: "部署")
        manager.newTab(in: destination)
        let origin = try workspace("起點")

        let (workspacePanel, workspaceView) = try open(controller)
        search("目的地", in: workspaceView)
        try command(#selector(NSResponder.insertNewline(_:)), in: workspaceView)
        XCTAssertNil(workspacePanel.parent)
        XCTAssertEqual(manager.selectedWorkspace?.id, destination)

        manager.selectWorkspace(origin)
        let (tabPanel, tabView) = try open(controller)
        search("部署", in: tabView)
        try command(#selector(NSResponder.insertNewline(_:)), in: tabView)
        XCTAssertNil(tabPanel.parent)
        XCTAssertEqual(manager.selectedWorkspace?.id, destination)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTabID, tab.id)
    }

    func testJumpToTabClosesGitHistoryAndFocusesTargetPane() throws {
        let controller = makeWindowController()
        let window = try XCTUnwrap(controller.window)
        let workspaceID = try workspace("開發")
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        let target = try XCTUnwrap(engine.createdSessions.last)
        manager.renameTab(tab.id, in: workspaceID, to: "部署")
        manager.newTab(in: workspaceID)
        XCTAssertNotEqual(manager.selectedWorkspace?.selectedTabID, tab.id)
        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.isGitHistoryVisible)

        let (panel, view) = try open(controller)
        search("部署", in: view)
        try command(#selector(NSResponder.insertNewline(_:)), in: view)

        XCTAssertNil(panel.parent)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTabID, tab.id)
        XCTAssertFalse(controller.isGitHistoryVisible)
        XCTAssertFalse(target.view.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(window.firstResponder === target.focusView)
    }

    func testJumpToWorkspaceClosesItsGitHistoryAndFocusesTargetPane() throws {
        let controller = makeWindowController()
        let window = try XCTUnwrap(controller.window)
        let destination = try workspace("目的地")
        let target = try XCTUnwrap(engine.createdSessions.last)
        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.isGitHistoryVisible)
        XCTAssertTrue(target.view.isHiddenOrHasHiddenAncestor)
        _ = try workspace("起點")
        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.isGitHistoryVisible)

        let (panel, view) = try open(controller)
        search("目的地", in: view)
        try command(#selector(NSResponder.insertNewline(_:)), in: view)

        XCTAssertNil(panel.parent)
        XCTAssertEqual(manager.selectedWorkspace?.id, destination)
        XCTAssertFalse(controller.isGitHistoryVisible)
        XCTAssertFalse(target.view.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(window.firstResponder === target.focusView)
    }

    func testSingleClickJumpsToResultAndDismissesPanel() throws {
        let controller = makeWindowController()
        let destination = try workspace("目的地")
        _ = try workspace("起點")
        let (panel, view) = try open(controller)
        let table = try resultTable(in: view)
        XCTAssertEqual(table.selectedRow, 1, "起點是目前 Workspace，預設選在第一筆")
        let row = table.rect(ofRow: 2)
        let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        let time = ProcessInfo.processInfo.systemUptime
        let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: time, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

        table.mouseDown(with: down)

        XCTAssertNil(panel.parent)
        XCTAssertEqual(manager.selectedWorkspace?.id, destination)
    }

    func testReturnFocusesHiddenPaneInUnselectedTabAndWorkspace() throws {
        let controller = makeWindowController()
        let destination = try workspace("目的地")
        let tab = try XCTUnwrap(manager.workspace(destination)?.selectedTab)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.simulateTitleChange("伺服器窗格")
        _ = try XCTUnwrap(manager.split(tab.activePaneID, placement: .right, in: destination))
        manager.toggleZoom(in: destination)
        manager.newTab(in: destination)
        _ = try workspace("起點")
        let window = try XCTUnwrap(controller.window)

        let (panel, view) = try open(controller)
        search("伺服器窗格", in: view)
        try command(#selector(NSResponder.insertNewline(_:)), in: view)

        XCTAssertNil(panel.parent)
        XCTAssertEqual(manager.selectedWorkspace?.id, destination)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTabID, tab.id)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.activePaneID, tab.activePaneID)
        XCTAssertNil(manager.selectedWorkspace?.selectedTab?.zoomedPaneID)
        XCTAssertTrue(window.firstResponder === session.focusView)
        XCTAssertFalse(session.view.isHiddenOrHasHiddenAncestor)
    }

    func testSSHUsesMenuBehaviorForNewAndExistingConnection() throws {
        let controller = makeWindowController()
        let destination = try workspace("目的地")
        let command = SSHCommand(arguments: ["builder@example.invalid"])
        _ = try manager.addSSHConnection(name: "遠端建置", command: command, to: destination)
        let origin = try workspace("起點")

        let (panel, view) = try open(controller)
        search("遠端建置", in: view)
        try self.command(#selector(NSResponder.insertNewline(_:)), in: view)

        let session = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertNil(panel.parent)
        XCTAssertEqual(session.configuration.initialInput, command.launchInput)
        XCTAssertEqual(manager.selectedWorkspace?.id, destination)
        XCTAssertTrue(controller.window?.firstResponder === session.focusView)

        let count = engine.createdSessions.count
        manager.selectWorkspace(origin)
        let (secondPanel, secondView) = try open(controller)
        search("遠端建置", in: secondView)
        try self.command(#selector(NSResponder.insertNewline(_:)), in: secondView)
        XCTAssertNil(secondPanel.parent)
        XCTAssertEqual(engine.createdSessions.count, count)
        XCTAssertEqual(manager.selectedWorkspace?.id, destination)
        XCTAssertTrue(controller.window?.firstResponder === session.focusView)
    }

    func testRenderQuickJumpInLightAndDarkAppearance() throws {
        _ = NSApplication.shared
        for index in 1...15 {
            let name = index <= 5 ? "開發工作區" : "專案工作區"
            _ = try workspace(String(format: "%@ %02d", name, index))
            if index == 3 { engine.createdSessions.last?.isAtShellPrompt = true }
        }
        let current = try XCTUnwrap(manager.workspaces.first { $0.name == "開發工作區 05" })
        manager.selectWorkspace(current.id)
        let tab = try XCTUnwrap(current.selectedTab)
        manager.renameTab(tab.id, in: current.id, to: "開發服務")
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let session = try XCTUnwrap(manager.liveSession(sessionID) as? FakeTerminalSession)
        session.simulateTitleChange("開發腳本")
        session.simulateAttention(.bell)
        _ = try manager.addSSHConnection(
            name: "開發伺服器", command: SSHCommand(arguments: ["builder@example.invalid"]), to: current.id)

        let outputFolder = ProcessInfo.processInfo.environment["SPLEX_QUICK_JUMP_SCREENSHOTS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let outputFolder {
            try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        }
        for (name, mode) in [("quick-jump-light", NSAppearance.Name.aqua), ("quick-jump-dark", .darkAqua)] {
            let panel = QuickJumpPanel(catalog: QuickJumpCatalog(manager: manager), onClose: { _ in })
            panel.setContentSize(NSSize(width: 480, height: 384))
            let view = try XCTUnwrap(panel.contentView as? QuickJumpView)
            let appearance = try XCTUnwrap(NSAppearance(named: mode))
            view.appearance = appearance
            search("開發", in: view)
            XCTAssertEqual(try resultTable(in: view).numberOfRows, 12)

            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            appearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            if let outputFolder {
                let url = outputFolder.appendingPathComponent(name).appendingPathExtension("png")
                try data.write(to: url, options: .atomic)
            }
        }
    }
}

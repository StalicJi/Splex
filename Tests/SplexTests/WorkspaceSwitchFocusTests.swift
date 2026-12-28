import AppKit
import XCTest
@testable import Splex

@MainActor
final class WorkspaceSwitchFocusTests: XCTestCase {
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

    func testAdjacentShortcutsFocusTerminalFromTerminal() throws {
        let (controller, window) = try makeWindow(workspaceCount: 3)
        let initial = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertTrue(window.makeFirstResponder(initial.focusView))
        XCTAssertTrue(window.firstResponder === initial.focusView)

        try assertAdjacentShortcutsFocusTerminal(controller, in: window)
    }

    func testAdjacentShortcutsFocusTerminalFromSidebar() throws {
        let (controller, window) = try makeWindow(workspaceCount: 3)
        try focusSidebar(controller, in: window)

        try assertAdjacentShortcutsFocusTerminal(controller, in: window)

        try focusSidebar(controller, in: window)
        controller.selectPreviousWorkspace(nil)
        try assertSelectionAndFocus(manager.workspaces[1].id, in: window, action: "從 Sidebar 切到上一個")
    }

    func testNewWorkspaceMenuActionFocusesTerminalAfterSheetCloses() throws {
        let (controller, window) = try makeWindow(workspaceCount: 1)
        try focusSidebar(controller, in: window)

        controller.newWorkspace(nil)
        try confirmCreation(in: window, previousCount: 1)
    }

    func testSidebarAddButtonFocusesTerminalAfterSheetCloses() throws {
        let (controller, window) = try makeWindow(workspaceCount: 1)
        try focusSidebar(controller, in: window)
        let addButton = try XCTUnwrap(descendants(of: NSButton.self, in: window.contentView)
            .first { $0.toolTip == "新增 Workspace（⌘N）" })
        let action = try XCTUnwrap(addButton.action)
        // 測試宿主沒有前景 key window，從目前的 responder 送出 Sidebar 按鈕的動作。
        XCTAssertTrue(try XCTUnwrap(window.firstResponder).tryToPerform(action, with: addButton))

        try confirmCreation(in: window, previousCount: 1)
    }

    func testEmptyStateButtonFocusesFirstTerminalAfterSheetCloses() throws {
        let (controller, window) = try makeWindow(workspaceCount: 0)
        try focusSidebar(controller, in: window)

        try button("新增 Workspace…", in: window).performClick(nil)
        try confirmCreation(in: window, previousCount: 0)
    }

    func testCancelCreationKeepsWorkspaceSelection() throws {
        let (controller, window) = try makeWindow(workspaceCount: 1)
        let selection = try XCTUnwrap(manager.selectedWorkspace?.id)

        controller.newWorkspace(nil)
        try dismissCreationSheet(in: window, pressing: "取消")

        XCTAssertEqual(manager.workspaces.map(\.id), [selection])
        XCTAssertEqual(manager.selectedWorkspace?.id, selection)
        XCTAssertEqual(engine.createdSessions.count, 1)
    }

    func testCancelCreationFromEmptyStateKeepsItEmpty() throws {
        let (controller, window) = try makeWindow(workspaceCount: 0)
        try focusSidebar(controller, in: window)

        try button("新增 Workspace…", in: window).performClick(nil)
        try dismissCreationSheet(in: window, pressing: "取消")

        XCTAssertTrue(manager.workspaces.isEmpty)
        XCTAssertNil(manager.selectedWorkspace)
        XCTAssertTrue(engine.createdSessions.isEmpty)
    }

    func testAdjacentShortcutKeepsMyIssuesOpenAndFocused() throws {
        let (controller, window) = try makeWindow(workspaceCount: 2)
        let destination = manager.workspaces[0].id
        let content = try workspaceContent(in: window)
        controller.toggleGitLab(nil)
        XCTAssertTrue(content.isShowingGitLab)
        let issueList = content.gitLab.listView.table
        XCTAssertTrue(window.firstResponder === issueList)

        controller.selectNextWorkspace(nil)

        XCTAssertEqual(manager.selectedWorkspace?.id, destination)
        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertTrue(window.firstResponder === issueList)
    }

    func testAdjacentShortcutDoesNotFocusTerminalCoveredByGitHistory() throws {
        let (controller, window) = try makeWindow(workspaceCount: 2)
        let destination = manager.workspaces[0].id
        let initial = manager.workspaces[1].id
        let content = try workspaceContent(in: window)
        manager.selectWorkspace(destination)
        controller.toggleGitHistory(nil)
        XCTAssertTrue(content.isShowingGitHistory)
        manager.selectWorkspace(initial)
        XCTAssertFalse(content.isShowingGitHistory)
        try focusSidebar(controller, in: window)

        controller.selectNextWorkspace(nil)

        XCTAssertEqual(manager.selectedWorkspace?.id, destination)
        XCTAssertTrue(content.isShowingGitHistory)
        let terminal = try activeSession(in: destination)
        XCTAssertFalse((window.firstResponder as? NSView)?.isDescendant(of: terminal.view) == true)
    }

    func testSidebarSelectionKeepsSidebarFocus() throws {
        let (controller, window) = try makeWindow(workspaceCount: 3)
        let destination = manager.workspaces[1].id
        let sidebar = try focusSidebar(controller, in: window)
        XCTAssertEqual(sidebar.selectedRow, 2)

        let up = String(try XCTUnwrap(UnicodeScalar(NSUpArrowFunctionKey)))
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: up,
            charactersIgnoringModifiers: up, isARepeat: false, keyCode: 126))
        sidebar.keyDown(with: event)

        XCTAssertEqual(manager.selectedWorkspace?.id, destination)
        XCTAssertTrue(window.firstResponder === sidebar)
    }

    private func makeWindow(workspaceCount: Int) throws -> (MainWindowController, NSWindow) {
        _ = NSApplication.shared
        engine.makeFocusView = { TerminalFocusView() }
        for index in 0..<workspaceCount {
            try manager.createWorkspace(name: "工作區 \(index + 1)", workingDirectory: "/work/app", linkToProject: false)
        }
        let issueList = makeIssueListDoubles(isGitHubEnabled: true)
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            makeGitRepository: { _ in NotARepository() }, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver,
            issueListDefaults: issueList.defaults)
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        addTeardownBlock { @MainActor in
            guard let window = controller.window else { return }
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        window.orderFront(nil)
        return (controller, window)
    }

    @discardableResult
    private func focusSidebar(_ controller: MainWindowController, in window: NSWindow) throws -> SidebarTableView {
        controller.focusWorkspaceList(nil)
        return try XCTUnwrap(window.firstResponder as? SidebarTableView, "前提：焦點在 Sidebar 清單")
    }

    private func assertAdjacentShortcutsFocusTerminal(_ controller: MainWindowController, in window: NSWindow) throws {
        let workspaceIDs = manager.workspaces.map(\.id)
        XCTAssertEqual(manager.selectedWorkspace?.id, workspaceIDs[2])
        for index in [0, 1, 2] {
            controller.selectNextWorkspace(nil)
            try assertSelectionAndFocus(workspaceIDs[index], in: window, action: "下一個")
        }
        for index in [1, 0, 2] {
            controller.selectPreviousWorkspace(nil)
            try assertSelectionAndFocus(workspaceIDs[index], in: window, action: "上一個")
        }
    }

    private func assertSelectionAndFocus(_ id: WorkspaceID, in window: NSWindow, action: String) throws {
        XCTAssertEqual(manager.selectedWorkspace?.id, id, "\(action)：選取預期的 Workspace")
        let session = try activeSession(in: id)
        XCTAssertFalse(session.view.isHiddenOrHasHiddenAncestor, "\(action)：顯示新選取的終端機")
        XCTAssertTrue(window.firstResponder === session.focusView,
                      "\(action)：焦點應在作用中終端機，實際為 \(String(describing: window.firstResponder))")
    }

    private func confirmCreation(in window: NSWindow, previousCount: Int) throws {
        try dismissCreationSheet(in: window, pressing: "建立")
        XCTAssertEqual(manager.workspaces.count, previousCount + 1)
        let created = try XCTUnwrap(manager.workspaces.last)
        try assertSelectionAndFocus(created.id, in: window, action: "建立 Workspace")
    }

    private func dismissCreationSheet(in window: NSWindow, pressing title: String) throws {
        let sheet = try XCTUnwrap(window.attachedSheet, "新增 Workspace 的 sheet 已開啟")
        try button(title, in: sheet).performClick(nil)
        waitUntil("按「\(title)」後 sheet 已關閉", timeout: 2) { window.attachedSheet == nil }
    }

    private func activeSession(in id: WorkspaceID) throws -> FakeTerminalSession {
        let tab = try XCTUnwrap(manager.workspace(id)?.selectedTab)
        let session = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        return try XCTUnwrap(manager.liveSession(session) as? FakeTerminalSession)
    }

    private func workspaceContent(in window: NSWindow) throws -> WorkspaceContentViewController {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
    }

    private func button(_ title: String, in window: NSWindow) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: window.contentView).first { $0.title == title })
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

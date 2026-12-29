import AppKit
import XCTest
@testable import Splex

/// 「顯示方式 › 我的單 › 顯示已關閉的單」與清單開著時的 ⌘F：選單驗證走主視窗，狀態存在隔離的 UserDefaults。
@MainActor
final class IssueListMenuTests: XCTestCase {
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    private func makeController() -> (MainWindowController, IssueListTestDoubles) {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil })
        let doubles = makeIssueListDoubles(isGitHubEnabled: true)
        let controller = MainWindowController(
            manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: doubles.gitLab, gitHub: doubles.gitHub, scopeResolver: doubles.scopeResolver,
            issueListDefaults: doubles.defaults, issueRefresher: IssueAutoRefresher(boards: []))
        self.controller = controller
        return (controller, doubles)
    }

    private func contentController(of controller: MainWindowController) throws -> WorkspaceContentViewController {
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems.lazy.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
    }

    func testShowClosedIssuesMenuItem() throws {
        let viewMenu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "顯示方式" }?.submenu)
        let issueMenu = try XCTUnwrap(viewMenu.items.first { $0.title == "我的單" }?.submenu)
        let menuItem = try XCTUnwrap(issueMenu.items.first { $0.title == "顯示已關閉的單" })
        XCTAssertEqual(menuItem.action, #selector(MainWindowController.toggleClosedIssues(_:)))
        XCTAssertEqual(menuItem.keyEquivalent, "", "無快捷鍵")

        let (controller, doubles) = makeController()
        XCTAssertFalse(controller.validateMenuItem(menuItem), "清單關著時不能按")

        let content = try contentController(of: controller)
        controller.toggleGitLab(nil)
        XCTAssertTrue(content.isShowingGitLab, "前提：清單開著")
        XCTAssertTrue(controller.validateMenuItem(menuItem))
        XCTAssertEqual(menuItem.state, .off, "預設收合：沒勾選")

        controller.toggleClosedIssues(nil)
        controller.toggleClosedIssues(nil)
        XCTAssertEqual(menuItem.state, .off, "沒有已關閉的單時沒有東西可展開，不打勾")
        XCTAssertNil(doubles.defaults.object(forKey: "SplexIssueClosedCollapsedByKind"), "沒有段可切換就不寫")
    }

    func testShowClosedIssuesDisabledWhileSearching() throws {
        let menuItem = NSMenuItem(title: "", action: #selector(MainWindowController.toggleClosedIssues(_:)), keyEquivalent: "")
        let (controller, doubles) = makeController()
        let content = try contentController(of: controller)
        controller.toggleGitLab(nil)
        let field = content.gitLab.listView.searchField
        field.stringValue = "登入"
        XCTAssertTrue(field.sendAction(field.action, to: field.target))

        XCTAssertFalse(controller.validateMenuItem(menuItem), "搜尋中已關閉一律展開，選單停用")
        controller.toggleClosedIssues(nil)
        XCTAssertTrue(content.gitLab.isClosedCollapsed(for: .task), "搜尋中不翻轉存的狀態")
        XCTAssertNil(doubles.defaults.object(forKey: "SplexIssueClosedCollapsedByKind"))

        field.stringValue = "  "
        XCTAssertTrue(field.sendAction(field.action, to: field.target))
        XCTAssertTrue(controller.validateMenuItem(menuItem), "只有空白不算搜尋")
    }

    func testCommandFIsHandledByListOnlyWhenOpen() throws {
        let editMenu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "編輯" }?.submenu)
        let findMenu = try XCTUnwrap(editMenu.items.first { $0.title == "尋找" }?.submenu)
        let findItem = try XCTUnwrap(findMenu.items.first { $0.keyEquivalent == "f" })

        let (controller, _) = makeController()
        XCTAssertFalse(controller.validateMenuItem(findItem), "清單關著時主視窗不接 ⌘F，照舊交給終端機")

        controller.toggleGitLab(nil)
        XCTAssertTrue(controller.validateMenuItem(findItem), "清單開著時 ⌘F 由清單處理")
    }

    func testAddCommentMenuItemSitsAfterCopyPromptWithoutShortcut() throws {
        let viewMenu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "顯示方式" }?.submenu)
        let issueMenu = try XCTUnwrap(viewMenu.items.first { $0.title == "我的單" }?.submenu)
        let titles = issueMenu.items.map(\.title)
        let promptIndex = try XCTUnwrap(titles.firstIndex(of: "拷貝成 prompt"))
        XCTAssertEqual(titles[promptIndex + 1], "新增留言…")
        let menuItem = issueMenu.items[promptIndex + 1]
        XCTAssertEqual(menuItem.action, #selector(MainWindowController.addIssueComment(_:)))
        XCTAssertEqual(menuItem.keyEquivalent, "", "無快捷鍵：⌘↩ 在輸入框裡是送出")

        let (controller, _) = makeController()
        XCTAssertFalse(controller.validateMenuItem(menuItem), "清單關著時不能按")
        controller.toggleGitLab(nil)
        XCTAssertFalse(controller.validateMenuItem(menuItem), "沒有選取的單時不能按")
    }
}

extension IssueListMenuTests {
    func testIssueFilterMenuChecksAndSegmentedControlStayInSync() throws {
        let viewMenu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "顯示方式" }?.submenu)
        let issueMenu = try XCTUnwrap(viewMenu.items.first { $0.title == "我的單" }?.submenu)
        let filters = issueMenu.items.filter { $0.action == #selector(MainWindowController.selectIssueListFilter(_:)) }
        XCTAssertEqual(filters.map(\.title), ["全部", "指派給我", "與我有關"])

        let (controller, doubles) = makeController()
        let content = try contentController(of: controller)
        for item in filters { XCTAssertFalse(controller.validateMenuItem(item)) }
        XCTAssertEqual(filters.map(\.state), [.on, .off, .off])

        controller.toggleGitLab(nil)
        for item in filters { XCTAssertTrue(controller.validateMenuItem(item)) }
        controller.selectIssueListFilter(try XCTUnwrap(filters.first { $0.title == "指派給我" }))
        for item in filters { XCTAssertTrue(controller.validateMenuItem(item)) }
        XCTAssertEqual(filters.map(\.state), [.off, .on, .off])
        XCTAssertEqual(content.gitLab.listView.filterControl.selectedSegment, IssueListFilter.assignedToMe.rawValue)
        XCTAssertEqual(IssueListFilter(defaults: doubles.defaults), .assignedToMe)

        let control = content.gitLab.listView.filterControl
        control.selectedSegment = IssueListFilter.related.rawValue
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
        for item in filters { XCTAssertTrue(controller.validateMenuItem(item)) }
        XCTAssertEqual(filters.map(\.state), [.off, .off, .on])
        XCTAssertEqual(IssueListFilter(defaults: doubles.defaults), .related)
    }
}

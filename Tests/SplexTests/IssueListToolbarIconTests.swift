import AppKit
import XCTest
@testable import Splex

/// 標題列「我的單」按鈕右上角的未讀紅圈：圖示本身與主視窗合計兩個來源的未讀。
@MainActor
final class IssueListToolbarIconTests: XCTestCase {
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    // MARK: 圖示

    func testZeroUnreadShowsNoBadge() {
        XCTAssertNil(IssueListToolbarIcon.badgeText(unreadTotal: 0))
        XCTAssertEqual(IssueListToolbarIcon.description(isOn: false, unreadTotal: 0), "我的單")
        XCTAssertEqual(IssueListToolbarIcon.description(isOn: true, unreadTotal: 0), "我的單（開啟中）")
        let image = IssueListToolbarIcon.image(isOn: false, unreadTotal: 0)
        XCTAssertEqual(image?.accessibilityDescription, "我的單")
        XCTAssertEqual(image?.isTemplate, true, "沒有紅圈時維持和其他工具列圖示一樣的 template")
    }

    func testFourUnreadShowsCountAndSpokenDescription() {
        XCTAssertEqual(IssueListToolbarIcon.badgeText(unreadTotal: 4), "4")
        XCTAssertTrue(IssueListToolbarIcon.description(isOn: false, unreadTotal: 4).contains("4 則未讀"))
        let image = IssueListToolbarIcon.image(isOn: false, unreadTotal: 4)
        XCTAssertEqual(image?.accessibilityDescription, "我的單，4 則未讀")
    }

    func testMoreThanNinetyNineShowsCappedText() {
        XCTAssertEqual(IssueListToolbarIcon.badgeText(unreadTotal: 99), "99")
        XCTAssertEqual(IssueListToolbarIcon.badgeText(unreadTotal: 100), "99+")
        XCTAssertEqual(IssueListToolbarIcon.badgeText(unreadTotal: 250), "99+")
    }

    // MARK: 主視窗

    private func makeLoadableBoard(url: String, transport: GitLabFakeTransport) -> GitLabBoard {
        let suiteName = "SplexTests-\(UUID())"
        let defaults: UserDefaults! = UserDefaults(suiteName: suiteName)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let preferences = GitLabPreferences(defaults: defaults)
        preferences.save(URL(string: url))
        transport.set("user", .respond(GitLabJSON.user))
        return GitLabBoard(environment: .gitLab(
            preferences: preferences,
            tokenReader: GitLabFakeTokenReader(counter: GitLabCallCounter()),
            makeTransport: { transport },
            seenStore: GitLabSeenStore(defaults: defaults),
            now: { Date() }))
    }

    private func refreshAndWait(_ board: GitLabBoard) async {
        board.refresh()
        for _ in 0..<400 where board.isLoading { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(board.isLoading)
    }

    /// 第一次抓取建立基準（全部當已讀），第二次抓取同一張單多出 `comments` 則留言，未讀就是 `comments`。
    private func loadUnread(_ comments: Int, into board: GitLabBoard, transport: GitLabFakeTransport) async {
        transport.set("issues", .respond(GitLabJSON.list([GitLabJSON.issue(id: 1)])))
        transport.set("discussions/1", .respond("[]"))
        await refreshAndWait(board)
        transport.set("issues", .respond(GitLabJSON.list([GitLabJSON.issue(id: 1, comments: comments)])))
        await refreshAndWait(board)
    }

    private func makeController(gitLab: GitLabBoard, gitHub: GitLabBoard) throws -> NSToolbarItem {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil })
        let doubles = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: gitLab, gitHub: gitHub, scopeResolver: doubles.scopeResolver,
            issueRefresher: IssueAutoRefresher(boards: []))
        self.controller = controller
        return try XCTUnwrap(controller.gitLabItem)
    }

    func testWindowButtonSumsBothSources() async throws {
        let gitLabTransport = GitLabFakeTransport()
        let gitHubTransport = GitLabFakeTransport()
        let gitLab = makeLoadableBoard(url: "http://gitlab.internal", transport: gitLabTransport)
        let gitHub = makeLoadableBoard(url: "http://gitlab.internal", transport: gitHubTransport)
        let item = try makeController(gitLab: gitLab, gitHub: gitHub)
        XCTAssertEqual(item.image?.accessibilityDescription, "我的單", "一開始沒有未讀")

        await loadUnread(3, into: gitLab, transport: gitLabTransport)
        XCTAssertEqual(item.image?.accessibilityDescription, "我的單，3 則未讀")
        await loadUnread(1, into: gitHub, transport: gitHubTransport)
        XCTAssertEqual(item.image?.accessibilityDescription, "我的單，4 則未讀", "兩個來源相加")
        // 兩個假 board 都是 GitLab 的 g/p，撞名所以寫完整路徑；最近動態相同時照來源順序。
        XCTAssertEqual(item.toolTip, "我的單（⌃⌘G）：g/p 3、g/p 1", "tooltip 分 repo 寫")
    }

    func testWindowButtonCapsLargeTotals() async throws {
        let transport = GitLabFakeTransport()
        let gitLab = makeLoadableBoard(url: "http://gitlab.internal", transport: transport)
        let gitHub = makeLoadableBoard(url: "http://gitlab.internal", transport: GitLabFakeTransport())
        let item = try makeController(gitLab: gitLab, gitHub: gitHub)
        await loadUnread(120, into: gitLab, transport: transport)
        XCTAssertEqual(item.image?.accessibilityDescription, "我的單，120 則未讀", "語音描述照實說出數字")
        XCTAssertEqual(IssueListToolbarIcon.badgeText(unreadTotal: gitLab.unreadTotal), "99+")
    }

    // MARK: 分 repo 的未讀選單（使用者 2026-11-16 選方案 A）

    private struct MenuScene {
        let controller: MainWindowController
        let content: WorkspaceContentViewController
        let item: NSToolbarItem
        let workspaceA: WorkspaceID
        let workspaceB: WorkspaceID
        let manager: WorkspaceManager
    }

    private var presentedMenus: [NSMenu] = []
    private var openedURLs: [URL] = []

    /// Workspace A（/work/a）與 B（/work/b，選取中）；origin 由假探測器決定，不執行 git。
    private func makeMenuScene(gitLab: GitLabBoard, origins: [String: OriginLookup]) throws -> MenuScene {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil })
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        let probe = ScopeFakeProbe()
        for (directory, lookup) in origins { probe.set(directory, lookup) }
        let gitHub = makeLoadableBoard(url: "http://gitlab.internal", transport: GitLabFakeTransport())
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: gitLab, gitHub: gitHub, scopeResolver: IssueScopeResolver(probe: probe),
            issueRefresher: IssueAutoRefresher(boards: []))
        self.controller = controller
        controller.presentIssueProjectsMenu = { [unowned self] menu, _, _ in presentedMenus.append(menu) }
        let split = try XCTUnwrap(controller.window?.contentViewController as? NSSplitViewController)
        let content = try XCTUnwrap(
            split.splitViewItems.lazy.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
        content.openGitLabURL = { [unowned self] in openedURLs.append($0) }
        return MenuScene(controller: controller, content: content, item: try XCTUnwrap(controller.gitLabItem),
                         workspaceA: a, workspaceB: b, manager: manager)
    }

    private func openMenu(_ scene: MenuScene) throws -> NSMenu {
        scene.controller.showIssueProjectsMenu(scene.item)
        return try XCTUnwrap(presentedMenus.last)
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), line: line)
    }

    func testToolbarButtonPopsMenuEvenWithoutUnread() throws {
        let scene = try makeMenuScene(
            gitLab: makeLoadableBoard(url: "http://gitlab.internal", transport: GitLabFakeTransport()), origins: [:])
        XCTAssertEqual(scene.item.action, #selector(MainWindowController.showIssueProjectsMenu(_:)))

        let menu = try openMenu(scene)

        let titles = menu.items.map(\.title)
        XCTAssertEqual(titles.first, "打開我的單")
        XCTAssertTrue(titles.contains("沒有未讀"))
        XCTAssertEqual(titles.last, "全部標為已讀")
        XCTAssertFalse(try XCTUnwrap(menu.items.last).isEnabled, "沒有未讀時停用")
    }

    func testProjectEntrySwitchesToItsWorkspaceAndOpensList() async throws {
        let transport = GitLabFakeTransport()
        let gitLab = makeLoadableBoard(url: "http://gitlab.internal", transport: transport)
        let scene = try makeMenuScene(gitLab: gitLab, origins: [
            "/work/a": .url("http://gitlab.internal/g/p.git"), "/work/b": .url("http://gitlab.internal/g/other.git")])
        await loadUnread(2, into: gitLab, transport: transport)
        XCTAssertEqual(scene.manager.selectedWorkspace?.id, scene.workspaceB, "前提：選取的是對不上的 B")

        let menu = try openMenu(scene)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title.hasPrefix("p  ") }, "\(menu.items.map(\.title))")
        XCTAssertTrue(menu.items[index].title.contains("未讀留言 2"))
        menu.performActionForItem(at: index)

        await waitUntil { scene.manager.selectedWorkspace?.id == scene.workspaceA && scene.content.isShowingGitLab }
        XCTAssertTrue(openedURLs.isEmpty)
        XCTAssertEqual(gitLab.unreadTotal, 2, "切過去不算已讀，要在清單裡選了才算")

        let reopened = try openMenu(scene)
        let subtitle = reopened.items.first { $0.title.hasPrefix("p  ") }?.title ?? ""
        XCTAssertTrue(subtitle.contains("GitLab · A"), "判斷過的 Workspace 會寫在第二行：\(subtitle)")
    }

    func testProjectWithoutWorkspaceOpensBrowserAndMarksItSeen() async throws {
        let transport = GitLabFakeTransport()
        let gitLab = makeLoadableBoard(url: "http://gitlab.internal", transport: transport)
        let scene = try makeMenuScene(gitLab: gitLab, origins: ["/work/a": .notRepository, "/work/b": .notRepository])
        await loadUnread(2, into: gitLab, transport: transport)

        let menu = try openMenu(scene)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title.hasPrefix("p  ") })
        menu.performActionForItem(at: index)

        await waitUntil { !self.openedURLs.isEmpty }
        XCTAssertEqual(openedURLs, [URL(string: "http://gitlab.internal/g/p")!])
        XCTAssertEqual(gitLab.unreadTotal, 0, "在瀏覽器開啟後標已讀")
        XCTAssertEqual(scene.manager.selectedWorkspace?.id, scene.workspaceB, "不切 Workspace")
        XCTAssertFalse(scene.content.isShowingGitLab)
    }

    func testFirstMenuItemTogglesList() throws {
        let scene = try makeMenuScene(
            gitLab: makeLoadableBoard(url: "http://gitlab.internal", transport: GitLabFakeTransport()), origins: [:])

        try openMenu(scene).performActionForItem(at: 0)
        XCTAssertTrue(scene.content.isShowingGitLab)
        XCTAssertEqual(try openMenu(scene).items.first?.title, "關閉我的單")
    }

    func testShowIssueProjectsMenuItemNeedsASource() throws {
        let scene = try makeMenuScene(
            gitLab: makeLoadableBoard(url: "http://gitlab.internal", transport: GitLabFakeTransport()), origins: [:])
        let menuItem = NSMenuItem(title: "", action: #selector(MainWindowController.showIssueProjectsMenu(_:)), keyEquivalent: "")

        XCTAssertTrue(scene.controller.validateMenuItem(menuItem))
    }

    // MARK: 全部標為已讀（選單）

    func testMarkAllIssuesSeenMenuItemFollowsUnreadTotal() async throws {
        let gitLabTransport = GitLabFakeTransport()
        let gitLab = makeLoadableBoard(url: "http://gitlab.internal", transport: gitLabTransport)
        let gitHub = makeLoadableBoard(url: "http://gitlab.internal", transport: GitLabFakeTransport())
        _ = try makeController(gitLab: gitLab, gitHub: gitHub)
        let controller = try XCTUnwrap(self.controller)
        let menuItem = NSMenuItem(title: "", action: #selector(MainWindowController.markAllIssuesSeen(_:)), keyEquivalent: "")
        XCTAssertFalse(controller.validateMenuItem(menuItem), "兩個來源都沒有未讀時停用")

        await loadUnread(2, into: gitLab, transport: gitLabTransport)
        XCTAssertTrue(controller.validateMenuItem(menuItem), "清單關著也可以按")
    }

    func testMarkAllIssuesSeenClearsBothSourcesAndButton() async throws {
        let gitLabTransport = GitLabFakeTransport()
        let gitHubTransport = GitLabFakeTransport()
        let gitLab = makeLoadableBoard(url: "http://gitlab.internal", transport: gitLabTransport)
        let gitHub = makeLoadableBoard(url: "http://gitlab.internal", transport: gitHubTransport)
        let item = try makeController(gitLab: gitLab, gitHub: gitHub)
        await loadUnread(3, into: gitLab, transport: gitLabTransport)
        await loadUnread(1, into: gitHub, transport: gitHubTransport)
        XCTAssertEqual(item.image?.accessibilityDescription, "我的單，4 則未讀", "前提")

        try XCTUnwrap(controller).markAllIssuesSeen(nil)

        XCTAssertEqual(gitLab.unreadTotal, 0)
        XCTAssertEqual(gitHub.unreadTotal, 0)
        XCTAssertEqual(item.image?.accessibilityDescription, "我的單")
        XCTAssertEqual(item.toolTip, "我的單（⌃⌘G）")
    }
}

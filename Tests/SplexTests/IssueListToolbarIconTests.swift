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
        transport.set("notes/1", .respond("[]"))
        await refreshAndWait(board)
        transport.set("issues", .respond(GitLabJSON.list([GitLabJSON.issue(id: 1, comments: comments)])))
        await refreshAndWait(board)
    }

    private func makeController(gitLab: GitLabBoard, gitHub: GitLabBoard) throws -> NSToolbarItem {
        let workspaces = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { _ in true })
        let doubles = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: workspaces, logRoot: TestCheckLogs.root,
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
        XCTAssertEqual(item.toolTip, "我的單（⌃⌘G），4 則未讀")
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

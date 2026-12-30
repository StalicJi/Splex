import AppKit
import XCTest
@testable import Splex

/// 「我的單」蓋在內容區上（spec 4.1、4.2）：工具列按鈕、選單、蓋住範圍、焦點、與審閱和 Git 歷史的互動，
/// 以及主視窗把作用中終端機的位置交給清單、設定變更的處理（spec 5.5、7）。
/// 主視窗用假 git、假終端機引擎、假 GitLab 與 GitHub 環境（獨立的 UserDefaults、假 token、假傳輸層）
/// 與假範圍探測器，不連網路、不執行 git 或 gh。
@MainActor
final class GitLabCoverTests: XCTestCase {
    private static let splitFramesKey = "NSSplitView Subview Frames SplexGitLabSplit"
    private static let gitLabURL = URL(string: "http://gitlab.internal")!
    private static let taskDirectory = "/work/app.worktrees/fix-login"
    private static let gitHubOrigin = OriginLookup.url("https://github.com/octo/demo.git")
    private static let gitHubProject = IssueScope.project(.gitHub, path: "octo/demo")

    private var engine = FakeTerminalEngine()
    private let git = FakeTaskGit()
    private let book = ReviewCommentBook()
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var preferences: GitLabPreferences!
    private var transport: GitLabFakeTransport!
    private var board: GitLabBoard!
    private var gitHubPreferences: GitHubPreferences!
    private var gitHubTransport: GitLabFakeTransport!
    private var gitHubBoard: GitLabBoard!
    private var probe: ScopeFakeProbe!
    private var scopeResolver: IssueScopeResolver!
    private var manager: WorkspaceManager!
    private var tasks: TaskManager!
    private var controller: MainWindowController?
    private var appWorkspaceID: WorkspaceID!
    private var taskWorkspaceID: WorkspaceID!
    private var task: TaskModel!
    private var opened: [URL] = []

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "SplexTests-\(UUID())"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.set(IssueListFilter.related.rawValue, forKey: IssueListFilter.defaultsKey)
        preferences = GitLabPreferences(defaults: defaults)
        preferences.save(Self.gitLabURL)
        transport = GitLabFakeTransport()
        transport.set("user", .respond(GitLabJSON.user))
        transport.set("issues", .respond(GitLabJSON.list([GitLabJSON.issue(id: 1)])))
        transport.set("discussions/1", .respond(GitLabJSON.discussions("好")))
        let fake = transport!
        board = GitLabBoard(environment: .gitLab(
            preferences: preferences,
            tokenReader: GitLabFakeTokenReader(counter: GitLabCallCounter()),
            makeTransport: { fake },
            seenStore: GitLabSeenStore(defaults: defaults),
            now: { Date() }))
        // GitHub 預設沒勾選，勾選與否讀同一份獨立的 UserDefaults；範圍用假探測器判斷，
        // 兩個 Workspace 的 origin 預設都是 GitLab 的 g/p，不執行 git。
        gitHubPreferences = GitHubPreferences(defaults: defaults)
        gitHubTransport = GitLabFakeTransport()
        gitHubTransport.set("user", .respond(GitHubTestJSON.user))
        gitHubTransport.set("issues", .respond(GitHubJSON.list([GitHubJSON.issue(id: 501, number: 7)])))
        gitHubTransport.set("/repos/octo/demo/issues/7/comments", .respond("[]"))
        let gitHubSettings = gitHubPreferences!
        gitHubBoard = GitLabBoard(environment: .fakeGitHub(
            isEnabled: { gitHubSettings.isEnabled }, transport: gitHubTransport, defaults: defaults))
        probe = ScopeFakeProbe()
        for directory in ["/work/app", Self.taskDirectory] {
            probe.set(directory, .url("http://gitlab.internal/g/p.git"))
        }
        scopeResolver = IssueScopeResolver(probe: probe)
        opened = []
        UserDefaults.standard.removeObject(forKey: Self.splitFramesKey)
        git.review = TaskReview(
            mergeBase: String(repeating: "a", count: 40),
            changes: [GitFileChange(status: .modified, path: "f0.txt", oldPath: nil)],
            insertions: 1, deletions: 0, baseAheadCount: 0)
        git.diff = Self.diff
    }

    override func tearDown() async throws {
        board?.cancelAll()
        gitHubBoard?.cancelAll()
        if let window = controller?.window {
            window.attachedSheet.map(window.endSheet)
            window.orderOut(nil)
        }
        controller = nil
        defaults.removePersistentDomain(forName: suiteName)
        UserDefaults.standard.removeObject(forKey: Self.splitFramesKey)
        try await super.tearDown()
    }

    private static let diff = GitOutputParser.diff(from: "@@ -10,3 +10,4 @@ f\n a\n b\n+c\n d\n", isTruncated: false)

    // MARK: - 測試用工具

    /// 建立「App」與任務「Fix Login」兩個 Workspace，選取任務那個；`taskState` 是任務的狀態。
    /// `withComment`：建立主視窗前先替任務存一則意見，審閱畫面的「貼到 claude」才會啟用。
    private func makeController(
        taskState: TaskState = .working, withComment: Bool = false
    ) throws -> (MainWindowController, NSWindow) {
        manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/app", "/work/app.worktrees/fix-login"].contains($0) },
            locateConversation: { _ in nil })
        appWorkspaceID = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        taskWorkspaceID = try manager.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/app.worktrees/fix-login", linkToProject: false)
        task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app.worktrees/fix-login", workspaceID: taskWorkspaceID, state: taskState,
            createdAt: Date())
        tasks = TaskManager(workspaces: manager, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        if withComment { try saveComment() }
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, makeGitRepository: { _ in NotARepository() }, reviewComments: book,
            git: git, logRoot: TestCheckLogs.root, gitLab: board, gitHub: gitHubBoard, scopeResolver: scopeResolver,
            issueListDefaults: defaults)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        let content = try contentController(of: window)
        content.openGitLabURL = { [unowned self] in opened.append($0) }
        return (controller, window)
    }

    private func contentController(of window: NSWindow) throws -> WorkspaceContentViewController {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems.lazy.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    private func activeSessionID(of workspaceID: WorkspaceID) throws -> SessionID {
        let tab = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab)
        return try XCTUnwrap(tab.paneSessions[tab.activePaneID])
    }

    private func activeSession(of workspaceID: WorkspaceID) throws -> FakeTerminalSession {
        try XCTUnwrap(manager.liveSession(try activeSessionID(of: workspaceID)) as? FakeTerminalSession)
    }

    /// 終端機與狀態列那一層：和審閱畫面、Git 歷史疊在同一塊區域的終端機祖先。
    private func terminalChrome(in content: WorkspaceContentViewController, of workspaceID: WorkspaceID) throws -> NSView {
        let reviewView = content.review.view
        var view: NSView? = try activeSession(of: workspaceID).view
        while let current = view, current.superview?.subviews.contains(reviewView) != true {
            view = current.superview
        }
        return try XCTUnwrap(view, "找不到終端機那一層")
    }

    private func gitHistoryView(in content: WorkspaceContentViewController) throws -> NSView {
        try XCTUnwrap(content.children.first { $0 is GitHistoryViewController }).view
    }

    private func toolbarItem(_ identifier: NSToolbarItem.Identifier, in window: NSWindow) -> NSToolbarItem? {
        window.toolbar?.flattenedItems.first { $0.itemIdentifier == identifier }
    }

    private func menuItem(_ action: Selector) -> NSMenuItem {
        NSMenuItem(title: "", action: action, keyEquivalent: "")
    }

    private func isEnabled(_ action: Selector, in controller: MainWindowController) -> Bool {
        controller.validateMenuItem(menuItem(action))
    }

    /// 主選單裡快捷鍵是 `key`＋`modifiers` 的項目（唯一）。
    private func menuItem(forKey key: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSMenuItem {
        func items(in menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { [$0] + ($0.submenu.map(items(in:)) ?? []) }
        }
        let matches = items(in: MainMenu.make()).filter {
            $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers
        }
        XCTAssertEqual(matches.count, 1, "快捷鍵 \(key) 只能有一個選單項目")
        return try XCTUnwrap(matches.first)
    }

    private func keyEvent(_ characters: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags,
                          in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
    }

    private func spinRunLoop(_ seconds: TimeInterval = 0.3) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func reviewRequestCount() -> Int {
        git.calls.filter { $0.hasPrefix("review ") || $0 == "review" }.count
    }

    private func saveComment() throws {
        let rows = GitDiffLayout.unified(Self.diff)
        let row = try XCTUnwrap(rows.firstIndex { $0.new?.number == 12 })
        let anchor = try XCTUnwrap(ReviewCommentAnchor(rows: rows, selection: IndexSet(integer: row), clickedSide: nil))
        book.save(ReviewComment(
            change: GitFileChange(status: .modified, path: "f0.txt", oldPath: nil), anchor: anchor, body: "要處理錯誤"),
            for: task.id)
    }

    // MARK: - 工具列

    func testToolbarButtonOnlyWhenConfigured() throws {
        preferences.save(nil)
        let (_, window) = try makeController()
        XCTAssertNil(toolbarItem(MainWindowController.gitLabToolbarItem, in: window), "沒有網址時不在工具列上")

        preferences.save(Self.gitLabURL)

        let identifiers = try XCTUnwrap(window.toolbar?.flattenedItems).map(\.itemIdentifier)
        let gitIndex = try XCTUnwrap(identifiers.firstIndex(of: MainWindowController.gitHistoryToolbarItem))
        XCTAssertEqual(identifiers[gitIndex - 1], MainWindowController.gitLabToolbarItem, "在 Git 歷史左邊")
        let item = try XCTUnwrap(toolbarItem(MainWindowController.gitLabToolbarItem, in: window))
        XCTAssertEqual(item.label, "我的單")
        XCTAssertEqual(item.toolTip, "我的單（⌃⌘G）")
        XCTAssertEqual(item.action, #selector(MainWindowController.showIssueProjectsMenu(_:)), "按下彈出分 repo 的選單")
        XCTAssertFalse(item.isBordered)
        XCTAssertFalse(item.autovalidates)
        XCTAssertEqual(item.image?.accessibilityDescription, "我的單")

        preferences.save(nil)

        XCTAssertNil(toolbarItem(MainWindowController.gitLabToolbarItem, in: window), "清空網址就移除")
    }

    // MARK: - 蓋住的範圍

    func testToggleCoversColumnAndTerminal() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        window.orderFront(nil)
        let taskBar = try XCTUnwrap(descendants(of: TaskBarView.self, in: window.contentView).first)
        XCTAssertFalse(taskBar.isHiddenOrHasHiddenAncestor, "前提：任務列看得到")
        XCTAssertFalse(content.tabStripView.isHidden, "前提：Tab 列看得到")
        XCTAssertFalse(content.isTerminalCovered)

        controller.toggleGitLab(nil)

        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertTrue(content.isTerminalCovered, "照 The Cover Rule 算被蓋住")
        XCTAssertTrue(taskBar.isHiddenOrHasHiddenAncestor, "任務列一起被蓋住")
        XCTAssertTrue(content.tabStripView.isHidden, "Tab 列收起")
        XCTAssertTrue(try activeSession(of: taskWorkspaceID).view.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(content.gitLab.view.isHiddenOrHasHiddenAncestor, "GitLab 檢視看得到")
        XCTAssertTrue(window.firstResponder === content.gitLab.listView.table, "開啟時焦點在清單")

        controller.toggleGitLab(nil)

        XCTAssertFalse(content.isShowingGitLab)
        XCTAssertFalse(content.isTerminalCovered)
        XCTAssertFalse(taskBar.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(content.tabStripView.isHidden)
        XCTAssertTrue(content.gitLab.view.isHidden)
    }

    func testOpensWithoutAnyWorkspace() throws {
        manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            logRoot: TestCheckLogs.root, gitLab: board, gitHub: gitHubBoard, scopeResolver: scopeResolver)
        self.controller = controller
        let content = try contentController(of: try XCTUnwrap(controller.window))

        controller.toggleGitLab(nil)

        XCTAssertTrue(content.isShowingGitLab, "沒有任何 Workspace 也能打開")
        XCTAssertTrue(content.isTerminalCovered)
        XCTAssertEqual(content.gitLab.location, IssueLocation(directory: nil, isSSHPane: false))
        XCTAssertEqual(content.gitLab.scope, .noWorkspace)
    }

    func testUnderlyingViewsHiddenWhileShowing() throws {
        let (controller, window) = try makeController(taskState: .reviewing)
        let content = try contentController(of: window)
        let chrome = try terminalChrome(in: content, of: taskWorkspaceID)
        let gitHistory = try gitHistoryView(in: content)
        XCTAssertFalse(content.review.view.isHidden, "前提：審閱中")

        controller.toggleGitLab(nil)

        XCTAssertTrue(chrome.isHidden)
        XCTAssertTrue(gitHistory.isHidden)
        XCTAssertTrue(content.review.view.isHidden, "審閱畫面本身也隱藏，按鈕的快捷鍵不會先吃到")

        controller.toggleGitLab(nil)

        XCTAssertFalse(content.review.view.isHidden, "關掉後回到審閱")
        XCTAssertTrue(chrome.isHidden)
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing, "審閱狀態不動")

        // 底下是 Git 歷史：切到沒有任務的 Workspace 打開 Git 歷史。
        manager.selectWorkspace(appWorkspaceID)
        content.setGitHistoryVisible(true)
        let appChrome = try terminalChrome(in: content, of: appWorkspaceID)
        XCTAssertFalse(gitHistory.isHidden, "前提：Git 歷史開著")

        controller.toggleGitLab(nil)

        XCTAssertTrue(gitHistory.isHidden)
        XCTAssertTrue(appChrome.isHidden)
        XCTAssertTrue(content.review.view.isHidden)

        controller.toggleGitLab(nil)

        XCTAssertFalse(gitHistory.isHidden, "關掉後依原狀態顯示 Git 歷史")
        XCTAssertTrue(appChrome.isHidden)
        XCTAssertTrue(controller.isGitHistoryVisible)
    }

    /// 審閱中打開 GitLab：⌘↩、⌘R 不能落到底下審閱畫面的按鈕（不能把意見貼給 agent），要由 GitLab 的選單項目處理。
    func testKeyEquivalentsGoToGitLabNotReview() throws {
        let (controller, window) = try makeController(taskState: .reviewing, withComment: true)
        let content = try contentController(of: window)
        window.orderFront(nil)
        waitUntil("審閱讀取完成") { self.reviewRequestCount() == 1 }
        var actions: [TaskBarAction] = []
        content.review.onAction = { actions.append($0) }
        let commandReturn = try keyEvent("\r", keyCode: 36, .command, in: window)
        let commandR = try keyEvent("r", keyCode: 15, .command, in: window)

        // 對照組：GitLab 關著時，這兩個快捷鍵確實會觸發審閱畫面的按鈕。
        XCTAssertTrue(window.performKeyEquivalent(with: commandReturn))
        XCTAssertEqual(actions, [.pasteFeedback], "前提：審閱畫面接得到 ⌘↩")
        XCTAssertTrue(window.performKeyEquivalent(with: commandR))
        waitUntil("前提：審閱畫面接得到 ⌘R") { self.reviewRequestCount() == 2 }
        actions.removeAll()

        controller.toggleGitLab(nil)
        waitUntil("GitLab 清單讀取完成") { !self.board.isLoading && self.board.selectedItem != nil }
        let issueRequests = transport.requestCount("issues")

        XCTAssertFalse(window.performKeyEquivalent(with: commandReturn), "⌘↩ 不被底下的按鈕吃掉")
        XCTAssertFalse(window.performKeyEquivalent(with: commandR), "⌘R 不被底下的按鈕吃掉")
        spinRunLoop()
        XCTAssertEqual(actions, [], "審閱意見沒有被送出")
        XCTAssertEqual(reviewRequestCount(), 2, "審閱沒有重新整理")

        // 視窗沒接手的快捷鍵輪到主選單：⌘↩、⌘R 對應 GitLab 的選單項目。
        let openItem = try menuItem(forKey: "\r", .command)
        XCTAssertEqual(openItem.action, #selector(MainWindowController.openGitLabItemInBrowser(_:)))
        XCTAssertTrue(controller.validateMenuItem(openItem))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(openItem.action), to: controller, from: openItem))
        XCTAssertEqual(opened, [URL(string: "http://gitlab.internal/g/p/-/issues/1")!])
        let refreshItem = try menuItem(forKey: "r", .command)
        XCTAssertEqual(refreshItem.action, #selector(MainWindowController.refreshGitLab(_:)))
        XCTAssertTrue(controller.validateMenuItem(refreshItem))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(refreshItem.action), to: controller, from: refreshItem))
        waitUntil("GitLab 重新讀取清單") { self.transport.requestCount("issues") > issueRequests }
        XCTAssertEqual(actions, [])
    }

    // MARK: - 新增留言

    private func composerTextView(in root: NSView?) -> IssueComposerTextView? {
        descendants(of: IssueComposerTextView.self, in: root).first { !$0.isHiddenOrHasHiddenAncestor }
    }

    func testAddCommentMenuItemFocusesComposer() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        let item = menuItem(#selector(MainWindowController.addIssueComment(_:)))
        XCTAssertFalse(controller.validateMenuItem(item), "清單關著時停用")

        controller.toggleGitLab(nil)
        waitUntil("清單與留言讀取完成") { !self.board.isLoading && self.board.selectedItem != nil }
        XCTAssertTrue(controller.validateMenuItem(item), "清單開著且有選取的單")
        let textView = try XCTUnwrap(composerTextView(in: content.gitLab.detailView), "找不到新增留言框")
        XCTAssertFalse(window.firstResponder === textView)

        controller.addIssueComment(nil)
        XCTAssertTrue(window.firstResponder === textView, "焦點進到新增留言框")
    }

    /// ⌘↩ 在輸入框是送出；沒有焦點在輸入框時照舊是選單的「在瀏覽器開啟」。
    func testCommandReturnInComposerPostsInsteadOfOpeningBrowser() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)
        waitUntil("清單與留言讀取完成") { !self.board.isLoading && self.board.selectedItem != nil }
        waitUntil("留言讀完") {
            if case .loaded = self.board.notesState(for: 1) { return true }
            return false
        }
        transport.set("notes/1", .status(201))
        let textView = try XCTUnwrap(composerTextView(in: content.gitLab.detailView))
        controller.addIssueComment(nil)
        XCTAssertTrue(window.firstResponder === textView)
        textView.insertText("好的", replacementRange: textView.selectedRange())

        // 視窗層級的快捷鍵入口（NSApplication 會先問 key window，沒接手才輪到主選單）。
        XCTAssertTrue(window.performKeyEquivalent(with: try keyEvent("\r", keyCode: 36, .command, in: window)),
                      "輸入框接走 ⌘↩，不交給選單")
        waitUntil("送出了一個 POST") { self.transport.postCount("notes/1") == 1 }
        XCTAssertEqual(opened, [], "沒有開瀏覽器")

        XCTAssertTrue(window.makeFirstResponder(content.gitLab.listView.table))
        XCTAssertFalse(window.performKeyEquivalent(with: try keyEvent("\r", keyCode: 36, .command, in: window)),
                       "焦點在清單時視窗不接，輪到主選單")
        let openItem = try menuItem(forKey: "\r", .command)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(openItem.action), to: controller, from: openItem))
        XCTAssertEqual(opened, [URL(string: "http://gitlab.internal/g/p/-/issues/1")!], "清單裡 ⌘↩ 照舊開瀏覽器")
        XCTAssertEqual(transport.postCount("notes/1"), 1, "沒有多送")
    }

    // MARK: - 會先關掉 GitLab 的動作

    func testRevealClosesGitLabAndFocusesTerminal() throws {
        engine.makeFocusView = { FocusableView() }
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        let session = try activeSession(of: appWorkspaceID)
        controller.toggleGitLab(nil)

        controller.reveal(try activeSessionID(of: appWorkspaceID))

        XCTAssertFalse(content.isShowingGitLab)
        XCTAssertEqual(manager.selectedWorkspace?.id, appWorkspaceID)
        XCTAssertFalse(session.view.isHiddenOrHasHiddenAncestor, "終端機露出來")
        XCTAssertEqual((window.firstResponder as? NSView)?.isDescendant(of: session.view), true,
                       "焦點在終端機，現在是 \(String(describing: window.firstResponder))")
    }

    func testOpenSSHClosesGitLab() throws {
        engine.makeFocusView = { FocusableView() }
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        let connection = try manager.addSSHConnection(
            name: "甲", command: SSHCommand(arguments: ["a@one"]), to: appWorkspaceID)
        controller.toggleGitLab(nil)

        controller.openSSH(.saved(connection), in: appWorkspaceID, mode: .jumpOrOpen)

        XCTAssertFalse(content.isShowingGitLab)
        let session = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertFalse(session.view.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual((window.firstResponder as? NSView)?.isDescendant(of: session.view), true,
                       "焦點在剛開的終端機，現在是 \(String(describing: window.firstResponder))")
    }

    /// D3：開始新增 Workspace 或新任務就關掉，即使之後取消 sheet。
    func testNewWorkspaceAndNewTaskCloseGitLab() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        window.orderFront(nil)
        controller.toggleGitLab(nil)

        controller.newWorkspace(nil)

        XCTAssertFalse(content.isShowingGitLab, "⌘N 先關掉 GitLab")
        window.attachedSheet.map(window.endSheet)
        controller.toggleGitLab(nil)
        XCTAssertTrue(content.isShowingGitLab)

        controller.newTask(nil)

        XCTAssertFalse(content.isShowingGitLab, "新任務先關掉 GitLab")
        window.attachedSheet.map(window.endSheet)

        // Sidebar 標題的「+」也走同一個選單動作，不能繞過 `newWorkspace(_:)`。
        let addButton = try XCTUnwrap(descendants(of: NSButton.self, in: window.contentView)
            .first { $0.toolTip == "新增 Workspace（⌘N）" })
        XCTAssertNil(addButton.target, "沿 responder chain 送出")
        XCTAssertEqual(addButton.action, #selector(MainWindowController.newWorkspace(_:)))
        controller.toggleGitLab(nil)
        XCTAssertTrue(content.isShowingGitLab)

        XCTAssertTrue(window.firstResponder === content.gitLab.listView.table, "前提：焦點在 GitLab 清單")

        // 測試主程式不在前景、沒有 key window（實測 `NSApp.keyWindow`、`mainWindow` 都不是這個視窗），
        // target 為 nil 的 `performClick` 會被丟掉；改從目前的 first responder 沿 responder chain 送出按鈕的動作，
        // 和 App 在前景時點擊走同一條路。
        let action = try XCTUnwrap(addButton.action)
        XCTAssertTrue(try XCTUnwrap(window.firstResponder).tryToPerform(action, with: addButton),
                      "responder chain 找得到主視窗的 newWorkspace(_:)")

        XCTAssertFalse(content.isShowingGitLab, "Sidebar 的「+」先關掉 GitLab")
        XCTAssertNotNil(window.attachedSheet, "接著出現新增 Workspace 的 sheet")
        window.attachedSheet.map(window.endSheet)
    }

    func testReviewOnlyActionsAreDisabledUnderGitLab() throws {
        let (controller, window) = try makeController(taskState: .reviewing, withComment: true)
        let content = try contentController(of: window)
        let reviewOnly: [Selector] = [
            #selector(MainWindowController.pasteReviewFeedback(_:)), #selector(MainWindowController.toggleTaskBrief(_:)),
            #selector(MainWindowController.toggleReview(_:)),
        ]
        for action in reviewOnly {
            XCTAssertTrue(isEnabled(action, in: controller), "前提：沒開 GitLab 時啟用：\(action)")
        }

        controller.toggleGitLab(nil)
        XCTAssertTrue(content.isShowingGitLab)
        for action in reviewOnly {
            XCTAssertFalse(isEnabled(action, in: controller), "GitLab 開著時停用：\(action)")
        }

        let session = try activeSession(of: taskWorkspaceID)
        controller.pasteReviewFeedback(nil)
        controller.toggleTaskBrief(nil)
        controller.toggleReview(nil)

        XCTAssertEqual(session.sentTexts, [], "沒有貼出任何意見")
        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing, "任務沒有被繼續修改")
        XCTAssertTrue(content.isShowingGitLab, "GitLab 仍開著")
    }

    func testEnteringReviewClosesGitLab() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        window.orderFront(nil)
        controller.toggleGitLab(nil)

        tasks.startReview(task.id)

        XCTAssertFalse(content.isShowingGitLab, "選取中的任務進入審閱就關掉 GitLab")
        XCTAssertFalse(content.review.view.isHiddenOrHasHiddenAncestor, "審閱畫面露出來")

        // 切到本來就在審閱的 Workspace：GitLab 保持開著，焦點不被審閱畫面搶走。
        manager.selectWorkspace(appWorkspaceID)
        controller.toggleGitLab(nil)
        XCTAssertTrue(window.firstResponder === content.gitLab.listView.table)

        manager.selectWorkspace(taskWorkspaceID)

        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertTrue(content.review.view.isHidden)
        XCTAssertTrue(window.firstResponder === content.gitLab.listView.table, "焦點留在清單")

        // 任務紀錄因為別的原因變動，不算進入審閱。
        tasks.changeBaseBranch(task.id, to: "develop")

        XCTAssertTrue(content.isShowingGitLab)
    }

    func testOptionCommandGWhileGitLabOpen() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        manager.selectWorkspace(appWorkspaceID)
        controller.toggleGitLab(nil)

        controller.toggleGitHistory(nil)

        XCTAssertFalse(content.isShowingGitLab)
        XCTAssertTrue(controller.isGitHistoryVisible, "底下沒開 Git 歷史：關掉 GitLab 並打開 Git 歷史")

        controller.toggleGitLab(nil)
        controller.toggleGitHistory(nil)

        XCTAssertFalse(content.isShowingGitLab)
        XCTAssertTrue(controller.isGitHistoryVisible, "底下本來開著：只是露出來，不會關掉")
        XCTAssertFalse(try gitHistoryView(in: content).isHidden)
    }

    func testWindowEscapeClosesGitLabFirst() throws {
        engine.makeFocusView = { FocusableView() }
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        manager.selectWorkspace(appWorkspaceID)
        content.setGitHistoryVisible(true)
        controller.toggleGitLab(nil)
        let sidebarTable = try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
        XCTAssertTrue(window.makeFirstResponder(sidebarTable))

        controller.cancelOperation(nil)

        XCTAssertFalse(content.isShowingGitLab, "Esc 先關 GitLab")
        XCTAssertTrue(controller.isGitHistoryVisible, "Git 歷史還開著")

        controller.cancelOperation(nil)

        XCTAssertFalse(controller.isGitHistoryVisible, "再按一次才輪到 Git 歷史")
        let session = try activeSession(of: appWorkspaceID)
        XCTAssertEqual((window.firstResponder as? NSView)?.isDescendant(of: session.view), true,
                       "焦點回終端機，現在是 \(String(describing: window.firstResponder))")
    }

    func testEscapeInsideListClosesGitLab() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)

        content.gitLab.cancelOperation(nil)

        XCTAssertFalse(content.isShowingGitLab)
    }

    func testSwitchingWorkspaceKeepsGitLabOpen() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)

        manager.selectWorkspace(appWorkspaceID)
        XCTAssertTrue(content.isShowingGitLab, "從 Sidebar 換 Workspace 不關")
        controller.selectNextWorkspace(nil)
        XCTAssertTrue(content.isShowingGitLab, "上一個／下一個 Workspace 不關")
        XCTAssertTrue(content.isTerminalCovered)
    }

    // MARK: - 按鈕與選單狀態

    func testButtonStatesAndMenuChecks() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        manager.selectWorkspace(appWorkspaceID)
        content.setGitHistoryVisible(true)
        let gitItem = try XCTUnwrap(toolbarItem(MainWindowController.gitHistoryToolbarItem, in: window))
        XCTAssertEqual(gitItem.image?.accessibilityDescription, "Git 歷史（開啟中）", "前提")
        let toggleGitLab = menuItem(#selector(MainWindowController.toggleGitLab(_:)))
        let toggleGitHistory = menuItem(#selector(MainWindowController.toggleGitHistory(_:)))

        controller.toggleGitLab(nil)

        let gitLabItem = try XCTUnwrap(toolbarItem(MainWindowController.gitLabToolbarItem, in: window))
        XCTAssertEqual(gitLabItem.image?.accessibilityDescription, "我的單（開啟中）")
        XCTAssertEqual(gitItem.image?.accessibilityDescription, "Git 歷史", "被蓋住時 Git 歷史按鈕不呈開啟狀態")
        XCTAssertTrue(controller.validateMenuItem(toggleGitLab))
        XCTAssertEqual(toggleGitLab.state, .on)
        _ = controller.validateMenuItem(toggleGitHistory)
        XCTAssertEqual(toggleGitHistory.state, .off)

        controller.toggleGitLab(nil)

        XCTAssertEqual(gitLabItem.image?.accessibilityDescription, "我的單")
        XCTAssertEqual(gitItem.image?.accessibilityDescription, "Git 歷史（開啟中）")
        _ = controller.validateMenuItem(toggleGitLab)
        XCTAssertEqual(toggleGitLab.state, .off)
        _ = controller.validateMenuItem(toggleGitHistory)
        XCTAssertEqual(toggleGitHistory.state, .on)
    }

    func testURLChangeResetsBoard() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)
        waitUntil("清單讀取完成") { !self.board.isLoading && self.board.selectedItem != nil }
        let issueRequests = transport.requestCount("issues")

        // 同一台主機換成 https：範圍仍是 g/p，reset 後用快取的 remote 重算範圍，board 還沒抓過就抓。
        preferences.save(URL(string: "https://gitlab.internal")!)

        XCTAssertTrue(content.isShowingGitLab, "改成另一個網址仍開著")
        XCTAssertTrue(board.isLoading, "reset 後立刻重新整理")
        waitUntil("用新網址重新讀取") { !self.board.isLoading && self.transport.requestCount("issues") > issueRequests }

        preferences.save(nil)

        XCTAssertFalse(content.isShowingGitLab, "網址清空就關閉")
        XCTAssertNil(board.selectedItem, "清單已重設")
        XCTAssertNil(toolbarItem(MainWindowController.gitLabToolbarItem, in: window))
    }

    /// 取消勾選 GitLab 和 GitHub 一樣：清單資料清掉、按鈕拿掉，已讀紀錄留著；網址沒變，勾回來接著用。
    func testUncheckingGitLabKeepsSeenRecords() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)
        waitUntil("清單讀取完成") { !self.board.isLoading && self.board.selectedItem != nil }
        XCTAssertTrue(defaults.bool(forKey: "SplexGitLabSeenBaseline"), "前提：已建立已讀基準")

        preferences.setEnabled(false)

        XCTAssertFalse(content.isShowingGitLab, "只有 GitLab 時關掉清單")
        XCTAssertNil(board.selectedItem, "清單資料清掉")
        XCTAssertNil(toolbarItem(MainWindowController.gitLabToolbarItem, in: window))
        XCTAssertTrue(defaults.bool(forKey: "SplexGitLabSeenBaseline"), "已讀紀錄留著")
        XCTAssertFalse(isEnabled(#selector(MainWindowController.toggleGitLab(_:)), in: controller))

        preferences.setEnabled(true)

        XCTAssertNotNil(toolbarItem(MainWindowController.gitLabToolbarItem, in: window), "勾回來按鈕回來")
        XCTAssertTrue(defaults.bool(forKey: "SplexGitLabSeenBaseline"))
    }

    func testMenuValidation() throws {
        let gitLabActions: [Selector] = [
            #selector(MainWindowController.toggleGitLab(_:)), #selector(MainWindowController.refreshGitLab(_:)),
            #selector(MainWindowController.openGitLabItemInBrowser(_:)), #selector(MainWindowController.copyGitLabLink(_:)),
            #selector(MainWindowController.copyGitLabPrompt(_:)),
        ]
        let itemActions = Array(gitLabActions.dropFirst(2))
        preferences.save(nil)
        let (controller, window) = try makeController()
        let content = try contentController(of: window)

        for action in gitLabActions {
            XCTAssertFalse(isEnabled(action, in: controller), "沒網址時停用：\(action)")
        }
        controller.toggleGitLab(nil)
        XCTAssertFalse(content.isShowingGitLab, "沒網址時直接呼叫也不打開")

        preferences.save(Self.gitLabURL)
        XCTAssertTrue(isEnabled(#selector(MainWindowController.toggleGitLab(_:)), in: controller))
        XCTAssertFalse(isEnabled(#selector(MainWindowController.refreshGitLab(_:)), in: controller), "關著時停用")

        transport.set("issues", .hold)
        controller.toggleGitLab(nil)
        waitUntil("範圍判斷完成後開始讀取") { self.board.isLoading }
        XCTAssertFalse(isEnabled(#selector(MainWindowController.refreshGitLab(_:)), in: controller), "讀取中停用")
        for action in itemActions {
            XCTAssertFalse(isEnabled(action, in: controller), "沒有選取時停用：\(action)")
        }

        transport.release("issues", json: GitLabJSON.list([GitLabJSON.issue(id: 1)]))
        waitUntil("清單讀取完成") { !self.board.isLoading && self.board.selectedItem != nil }
        XCTAssertTrue(isEnabled(#selector(MainWindowController.refreshGitLab(_:)), in: controller))
        for action in itemActions {
            XCTAssertTrue(isEnabled(action, in: controller), "有選取時啟用：\(action)")
        }
    }

    // MARK: - 位置與設定變更（spec 5.5、7）

    private func messageText(in content: WorkspaceContentViewController) -> String {
        descendants(of: NSTextField.self, in: content.gitLab.view)
            .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue).joined(separator: "\n")
    }

    /// 模擬作用中終端機 cd 到別的目錄（OSC 7）。
    private func changeDirectory(of workspaceID: WorkspaceID, to path: String) throws {
        let session = try activeSession(of: workspaceID)
        manager.terminalSession(session, didChangeWorkingDirectory: path)
    }

    private func waitForGitHubProject(in content: WorkspaceContentViewController) {
        waitUntil("GitHub 清單讀取完成") {
            content.gitLab.scope == Self.gitHubProject && !self.gitHubBoard.isLoading
                && self.gitHubBoard.selectedItem != nil
        }
    }

    func testNotRepositoryMessageOpensSettingsForSelectedWorkspace() throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        let activePath = NSHomeDirectory() + "/splex-test/active-pane"
        let taskTab = try XCTUnwrap(manager.workspace(taskWorkspaceID)?.selectedTab)
        manager.closeTab(taskTab.id, in: taskWorkspaceID)
        XCTAssertNil(manager.workspace(taskWorkspaceID)?.selectedTab)
        probe.set(activePath, .notRepository)
        probe.set(Self.taskDirectory, .notRepository)
        manager.selectWorkspace(appWorkspaceID)
        try changeDirectory(of: appWorkspaceID, to: activePath)
        controller.toggleGitLab(nil)

        func messageButton(_ title: String) throws -> NSButton {
            try XCTUnwrap(descendants(of: NSButton.self, in: content.gitLab.view).first {
                $0.title == title && !$0.isHiddenOrHasHiddenAncestor
            })
        }

        for (workspaceID, path) in [(try XCTUnwrap(appWorkspaceID), "~/splex-test/active-pane"),
                                    (try XCTUnwrap(taskWorkspaceID), Self.taskDirectory)] {
            manager.selectWorkspace(workspaceID)
            waitUntil("完成目錄判斷") { content.gitLab.scope == .notRepository && !content.gitLab.isScopePending }
            XCTAssertTrue(messageText(in: content).contains("檢查的資料夾 \(path) 不是 git repository。"))
            try messageButton("Workspace 設定…").performClick(nil)
            let sheet = try XCTUnwrap(window.attachedSheet)
            let fields = descendants(of: NSTextField.self, in: sheet.contentView).filter(\.isEditable)
            let workspace = try XCTUnwrap(manager.workspace(workspaceID))
            XCTAssertTrue(fields.contains { $0.stringValue == workspace.name })
            XCTAssertTrue(fields.contains { $0.stringValue == workspace.workingDirectory })
            window.endSheet(sheet)
        }

        XCTAssertFalse(controller.settingsWindow?.isVisible ?? false)
    }

    func testCommandRRechecksNotRepositoryAtSameDirectory() throws {
        probe.set(Self.taskDirectory, .notRepository)
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)
        waitUntil("顯示非 repository 說明") { content.gitLab.scope == .notRepository }

        probe.set(Self.taskDirectory, .noOrigin)
        let refresh = try menuItem(forKey: "r", .command)
        XCTAssertTrue(controller.validateMenuItem(refresh))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(refresh.action), to: controller, from: refresh))

        waitUntil("⌘R 後顯示沒有 origin 的說明") { content.gitLab.scope == .noOrigin }
        XCTAssertTrue(messageText(in: content).contains("這個 repository 沒有 origin remote。"))
    }

    func testOnlyGitHubEnabledShowsButtonAndOpens() throws {
        preferences.save(nil)
        gitHubPreferences.setEnabled(true)
        probe.set(Self.taskDirectory, Self.gitHubOrigin)
        let (controller, window) = try makeController()
        let content = try contentController(of: window)

        XCTAssertNotNil(toolbarItem(MainWindowController.gitLabToolbarItem, in: window), "只勾 GitHub 也有按鈕")
        XCTAssertTrue(isEnabled(#selector(MainWindowController.toggleGitLab(_:)), in: controller), "⌃⌘G 可按")

        controller.toggleGitLab(nil)

        XCTAssertTrue(content.isShowingGitLab)
        waitForGitHubProject(in: content)
        XCTAssertTrue(isEnabled(#selector(MainWindowController.refreshGitLab(_:)), in: controller), "⌘R 可按")
        XCTAssertEqual(transport.requestCount("issues"), 0, "GitLab 沒有網址，不會去讀")
    }

    func testIssueNotificationOpensExactIssueInOtherWorkspace() async throws {
        gitHubPreferences.setEnabled(true)
        probe.set("/work/app", Self.gitHubOrigin)
        gitHubTransport.set("issues", .respond(GitHubJSON.list([
            GitHubJSON.issue(id: 501, number: 7), GitHubJSON.issue(id: 502, number: 8),
        ])))
        gitHubTransport.set("/repos/octo/demo/issues/8/comments", .respond("[]"))
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        let target = IssueCommentTarget(item: GitLabTestFixtures.item(id: 502, source: .gitHub, projectPath: "octo/demo"))

        await controller.revealIssueComment(target)

        XCTAssertEqual(manager.selectedWorkspace?.id, appWorkspaceID)
        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertEqual(content.gitLab.selectedItem?.id, 502)
        XCTAssertTrue(opened.isEmpty)

        content.gitLab.selectFilter(.assignedToMe)
        XCTAssertNil(content.gitLab.selectedItem)
        await controller.revealIssueComment(target)
        XCTAssertEqual(content.gitLab.filter, .related)
        XCTAssertEqual(content.gitLab.selectedItem?.id, 502)
        XCTAssertEqual(IssueListFilter(defaults: defaults), .related)
        XCTAssertTrue(opened.isEmpty)
    }

    func testInspectorDraftMatchesWorkspaceProjectAndOpensExactIssue() async throws {
        probe.set("/work/app", .url("http://gitlab.internal/g/other.git"))
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.last).viewController.view
        window.setContentSize(NSSize(width: 1350, height: 700))
        window.orderFront(nil)
        controller.toggleInspectorPanel(nil)

        func draftButton() -> NSButton? {
            descendants(of: NSButton.self, in: inspector).first {
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel()?.hasSuffix("#2") == true
            }
        }

        board.onIssueComment = { _ in }
        board.isAutoDraftEnabled = { true }
        board.issueDrafter = IssueReplyDrafter(usage: { provider in
            AgentUsage(provider: provider, fiveHour: AgentUsageWindow(usedPercent: 20, resetsAt: nil),
                       weekly: nil, updatedAt: Date())
        }, run: { _, _ in #"{"body":"我會核對版本。","toConfirm":""}"# })
        transport.set("issues", .respond(GitLabJSON.list([GitLabJSON.issue(id: 1), GitLabJSON.issue(id: 2)])))
        transport.set("discussions/2", .respond("[]"))
        board.refresh()
        await board.waitForRefresh()
        transport.set("issues", .respond(GitLabJSON.list([
            GitLabJSON.issue(id: 1), GitLabJSON.issue(id: 2, comments: 1),
        ])))
        let note = GitLabJSON.note(id: 1, body: "請 @me 核對版本", created: ISO8601DateFormatter().string(from: Date()))
        transport.set("discussions/2", .respond(GitLabJSON.discussion(id: "d1", notes: [note])))
        board.refresh()
        await board.waitForRefresh()

        let deadline = Date().addingTimeInterval(5)
        while draftButton() == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(board.itemsWithReadyDrafts.map(\.id), [2])
        _ = try XCTUnwrap(draftButton())
        XCTAssertFalse(content.isShowingGitLab)

        manager.selectWorkspace(appWorkspaceID)
        _ = await content.gitLab.scope(for: IssueLocation(directory: "/work/app", isSSHPane: false))
        XCTAssertNil(draftButton(), "不同專案不顯示草稿")
        manager.selectWorkspace(taskWorkspaceID)
        let button = try XCTUnwrap(draftButton())
        button.performClick(nil)
        let openDeadline = Date().addingTimeInterval(5)
        while content.gitLab.selectedItem?.id != 2, Date() < openDeadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(content.isShowingGitLab)
        XCTAssertEqual(content.gitLab.selectedItem?.id, 2)
        XCTAssertEqual(transport.postCount("discussions/2/d1/notes"), 0)
        XCTAssertTrue(opened.isEmpty)

        content.gitLab.selectFilter(.assignedToMe)
        XCTAssertNil(content.gitLab.selectedItem)
        try XCTUnwrap(draftButton()).performClick(nil)
        let filteredDeadline = Date().addingTimeInterval(5)
        while content.gitLab.selectedItem?.id != 2, Date() < filteredDeadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(content.gitLab.filter, .related)
        XCTAssertEqual(content.gitLab.selectedItem?.id, 2)
        XCTAssertEqual(IssueListFilter(defaults: defaults), .related)
        XCTAssertTrue(opened.isEmpty)
    }

    func testInspectorFailedCheckOpensTaskReviewWithoutRerunning() throws {
        try assertInspectorFailedCheck(width: 1500, usesPopover: false)
    }

    func testInspectorFailedCheckShowsPopoverWhenReviewIsNarrow() throws {
        try assertInspectorFailedCheck(width: 1010, usesPopover: true)
    }

    private func assertInspectorFailedCheck(width: CGFloat, usesPopover: Bool) throws {
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.last).viewController.view
        window.setContentSize(NSSize(width: width, height: 650))
        window.makeKeyAndOrderFront(nil)
        controller.checkStatusProvider = { _ in
            TaskCheckStatus(phase: .couldNotStart("找不到 make"), isStale: false, modifiedPaths: [],
                            steps: [], startedAt: nil, finishedAt: nil)
        }
        controller.toggleInspectorPanel(nil)
        waitUntil("Inspector 展開並完成排版", timeout: 3) {
            window.contentView?.layoutSubtreeIfNeeded()
            return inspector.frame.width >= 199 && (!usesPopover || content.view.bounds.width < 680)
        }
        let button = try XCTUnwrap(descendants(of: NSButton.self, in: inspector).first {
            $0.accessibilityLabel()?.contains("查看任務檢查") == true
        })
        button.performClick(nil)
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        XCTAssertFalse(content.review.view.isHidden)
        let checksTextIsVisible: (NSView?) -> Bool = { root in
            self.descendants(of: NSTextField.self, in: root).contains {
                !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.contains("找不到 make")
            }
        }
        if usesPopover {
            XCTAssertFalse(checksTextIsVisible(content.review.view), "審閱寬度 \(content.review.view.bounds.width)")
            waitUntil("窄審閱畫面用彈出視窗顯示檢查失敗原因", timeout: 2) {
                NSApp.windows.contains { $0 !== window && $0.isVisible && checksTextIsVisible($0.contentView) }
            }
        } else {
            XCTAssertTrue(checksTextIsVisible(content.review.view))
        }
        XCTAssertEqual(controller.taskChecks.status(of: task.id).phase, .none)
    }

    func testIssueNotificationWithoutMatchingWorkspaceOpensIssueURL() async throws {
        let (controller, _) = try makeController()
        let target = IssueCommentTarget(item: GitLabTestFixtures.item(projectPath: "other/project"))

        await controller.revealIssueComment(target)

        XCTAssertEqual(opened, [try XCTUnwrap(target.webURL)])
    }

    func testClearingGitLabKeepsListOpenWhenGitHubEnabled() throws {
        gitHubPreferences.setEnabled(true)
        probe.set(Self.taskDirectory, Self.gitHubOrigin)
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)
        waitForGitHubProject(in: content)

        preferences.save(nil)

        XCTAssertTrue(content.isShowingGitLab, "GitHub 還勾著，清單不關")
        XCTAssertEqual(content.gitLab.scope, Self.gitHubProject, "範圍不變")
        XCTAssertNotNil(toolbarItem(MainWindowController.gitLabToolbarItem, in: window), "按鈕還在")

        manager.selectWorkspace(appWorkspaceID)

        waitUntil("切到 GitLab 專案的位置") {
            content.gitLab.scope == .unsupportedHost(host: "gitlab.internal", path: "g/p")
        }
        let text = messageText(in: content)
        XCTAssertTrue(text.contains("也還沒開啟 GitLab。"), text)
        XCTAssertFalse(text.contains("也不是設定的 GitLab"), "沒有設定的 GitLab 可以比對：\(text)")
    }

    func testBothSourcesOffClosesList() throws {
        gitHubPreferences.setEnabled(true)
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)
        XCTAssertTrue(content.isShowingGitLab)

        preferences.save(nil)
        XCTAssertTrue(content.isShowingGitLab, "前提：只關 GitLab 還開著")

        gitHubPreferences.setEnabled(false)

        XCTAssertFalse(content.isShowingGitLab, "兩個來源都關掉就關閉清單")
        XCTAssertNil(toolbarItem(MainWindowController.gitLabToolbarItem, in: window), "按鈕消失")
        XCTAssertFalse(isEnabled(#selector(MainWindowController.toggleGitLab(_:)), in: controller))
    }

    func testUncheckingGitHubClearsDataButKeepsSeen() throws {
        gitHubPreferences.setEnabled(true)
        probe.set(Self.taskDirectory, Self.gitHubOrigin)
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)
        waitForGitHubProject(in: content)
        let seen = defaults.dictionary(forKey: "SplexGitHubSeen") as? [String: Double]
        XCTAssertEqual(seen?.keys.sorted(), ["501"], "前提：第一次讀取建立了已讀基準")

        gitHubPreferences.setEnabled(false)

        XCTAssertEqual(gitHubBoard.state, .idle, "清單資料清掉")
        XCTAssertNil(gitHubBoard.selectedItem)
        XCTAssertEqual(defaults.dictionary(forKey: "SplexGitHubSeen") as? [String: Double], seen, "已讀紀錄留著")
        XCTAssertTrue(content.isShowingGitLab, "GitLab 還有網址，清單不關")
        XCTAssertEqual(content.gitLab.scope, .gitHubDisabled(path: "octo/demo"))
        XCTAssertTrue(messageText(in: content).contains("GitHub 尚未開啟"), messageText(in: content))
    }

    func testReloadPassesLocation() throws {
        let (_, window) = try makeController()
        let content = try contentController(of: window)
        XCTAssertEqual(content.gitLab.location, IssueLocation(directory: Self.taskDirectory, isSSHPane: false),
                       "建立主視窗就交出選取中 Workspace 的位置")

        manager.selectWorkspace(appWorkspaceID)
        XCTAssertEqual(content.gitLab.location, IssueLocation(directory: "/work/app", isSSHPane: false), "切換 Workspace")

        manager.newTab(in: appWorkspaceID)
        let firstTab = try XCTUnwrap(manager.workspace(appWorkspaceID)?.tabs.first?.id)
        try changeDirectory(of: appWorkspaceID, to: "/work/app/docs")
        XCTAssertEqual(content.gitLab.location, IssueLocation(directory: "/work/app/docs", isSSHPane: false),
                       "新 Tab 的終端機 cd 之後跟著換")

        manager.selectTab(firstTab, in: appWorkspaceID)
        XCTAssertEqual(content.gitLab.location, IssueLocation(directory: "/work/app", isSSHPane: false), "切 Tab")

        try activeSession(of: appWorkspaceID).sshCommand = SSHCommand(arguments: ["a@one"])
        content.reload()
        XCTAssertEqual(content.gitLab.location, IssueLocation(directory: "/work/app", isSSHPane: true),
                       "作用中窗格正在 SSH")

        XCTAssertFalse(content.isShowingGitLab)
        XCTAssertEqual(probe.startedCount("/work/app") + probe.startedCount(Self.taskDirectory)
                       + probe.startedCount("/work/app/docs"), 0, "清單關著時只記下位置，不判斷範圍")
    }

    func testActionsFollowVisibleSelection() throws {
        let itemActions: [Selector] = [
            #selector(MainWindowController.openGitLabItemInBrowser(_:)), #selector(MainWindowController.copyGitLabLink(_:)),
            #selector(MainWindowController.copyGitLabPrompt(_:)),
        ]
        let refresh = #selector(MainWindowController.refreshGitLab(_:))
        gitHubPreferences.setEnabled(true)
        probe.set(Self.taskDirectory, Self.gitHubOrigin)
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        controller.toggleGitLab(nil)
        waitForGitHubProject(in: content)
        for action in itemActions {
            XCTAssertTrue(isEnabled(action, in: controller), "GitHub 的單選取中：\(action)")
        }

        // GitLab 專案讀取中：⌘R 停用。
        transport.set("issues", .hold)
        manager.selectWorkspace(appWorkspaceID)
        waitUntil("GitLab 專案開始讀取") { content.gitLab.scope == .project(.gitLab, path: "g/p") && self.board.isLoading }
        XCTAssertFalse(isEnabled(refresh, in: controller), "目前來源讀取中")

        // 回到 GitHub 專案：GitLab 還在讀，但看的是 GitHub，⌘R 可按。
        manager.selectWorkspace(taskWorkspaceID)
        waitUntil("回到 GitHub 專案") { content.gitLab.scope == Self.gitHubProject && !content.gitLab.isScopePending }
        XCTAssertTrue(board.isLoading, "前提：GitLab 仍在讀取")
        XCTAssertTrue(isEnabled(refresh, in: controller), "⌘R 只看目前範圍的來源")
        transport.release("issues", json: GitLabJSON.list([GitLabJSON.issue(id: 1)]))
        waitUntil("GitLab 讀取結束") { !self.board.isLoading }

        // cd 到不是 repo 的目錄：畫面上沒有單，單的動作停用。
        try changeDirectory(of: taskWorkspaceID, to: "/work/plain")

        waitUntil("範圍變成不是 repo") { content.gitLab.scope == .notRepository }
        for action in itemActions {
            XCTAssertFalse(isEnabled(action, in: controller), "範圍不是專案：\(action)")
        }
        XCTAssertNil(content.gitLab.selectedItem)
    }
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

/// 不是 repo 的目錄：Git 歷史只顯示空狀態，不跑真的 git。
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

extension GitLabCoverTests {
    func testIssueKeyboardAndAccessibilityOrder() async throws {
        let (controller, window) = try makeController()
        let issues = try contentController(of: window).gitLab
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebarItem = try XCTUnwrap(split.splitViewItems.first)
        sidebarItem.isCollapsed = false
        XCTAssertTrue(controller.isSidebarVisible)
        let sidebar = sidebarItem.viewController.view
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.center()
        window.orderBack(nil)
        controller.toggleGitLab(nil)
        try await waitForIssueFilterState {
            if case .loaded? = self.board.notesState(for: 1) { return self.board.selectedItem?.id == 1 }
            return false
        }
        window.layoutIfNeeded()
        let root = try XCTUnwrap(window.contentView)
        root.layoutSubtreeIfNeeded()
        window.recalculateKeyViewLoop()

        let list = issues.listView
        let search = list.searchField
        let filter = list.filterControl
        let find = try menuItem(forKey: "f", .command)
        XCTAssertEqual(find.action, #selector(MainWindowController.startSearch(_:)))
        XCTAssertTrue(controller.validateMenuItem(find))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(find.action), to: controller, from: find))
        let editor = try XCTUnwrap(search.currentEditor() as? NSTextView)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertTrue(list.control(search, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        XCTAssertTrue(window.firstResponder === list.table)

        let detailText = try XCTUnwrap(descendants(of: GitLabTextView.self, in: issues.detailView).first {
            !$0.isHiddenOrHasHiddenAncestor
        })
        let composer = try XCTUnwrap(composerTextView(in: issues.detailView))
        let sidebarTable = try XCTUnwrap(descendants(of: SidebarTableView.self, in: sidebar).first)

        func tabStops(backwards: Bool) throws -> [NSView] {
            var stops: [NSView] = []
            XCTAssertTrue(window.makeFirstResponder(search))
            XCTAssertNotNil(search.currentEditor())
            for _ in 0..<40 {
                if search.currentEditor() != nil {
                    // 搜尋框編輯結束後，AppKit 從搜尋框開始找下一個（或上一個）焦點。
                    XCTAssertTrue(window.makeFirstResponder(nil))
                    if backwards { window.selectKeyView(preceding: search) }
                    else { window.selectKeyView(following: search) }
                } else if backwards {
                    window.selectPreviousKeyView(nil)
                } else {
                    window.selectNextKeyView(nil)
                }
                if search.currentEditor() != nil {
                    stops.append(search)
                    break
                }
                stops.append(try XCTUnwrap(window.firstResponder as? NSView))
            }
            return stops
        }

        let forward = try tabStops(backwards: false)
        let backward = try tabStops(backwards: true)
        var expected: [NSView] = [list.table, detailText, composer, sidebarTable, search]
        // 鍵盤導覽會多停靠按鈕等控制項。若篩選取得焦點，搜尋、篩選與清單的相對次序須隨方向反轉。
        if forward.contains(filter) || backward.contains(filter) {
            expected.insert(filter, at: 0)
        }
        print("我的單鍵盤導覽 \(NSApp.isFullKeyboardAccessEnabled ? "開啟" : "關閉")")
        for (backwards, stops) in [(false, forward), (true, backward)] {
            let names = stops.map { "\(type(of: $0))/\($0.accessibilityLabel() ?? "")" }
            print("我的單 \(backwards ? "⇧Tab" : "Tab") 焦點 \(names)")
            let requiredStops = stops.filter { expected.contains($0) }
            let expectedOrder = backwards ? Array(expected.dropLast().reversed()) + [search] : expected
            XCTAssertTrue(stops.last === search, "焦點走完一輪要回到搜尋框")
            XCTAssertEqual(requiredStops, expectedOrder, "實際停靠 \(names)")
        }

        XCTAssertTrue(window.makeFirstResponder(list.table))
        let body = try XCTUnwrap(issues.splitView.superview)
        let initialRowCount = list.table.numberOfRows
        XCTAssertGreaterThan(initialRowCount, 0)
        let query = "沒有這張單"
        search.stringValue = query
        XCTAssertTrue(search.sendAction(search.action, to: search.target))
        XCTAssertEqual(list.table.numberOfRows, 0)

        let children = try XCTUnwrap(body.accessibilityChildren())
        let childNames = children.map { child in
            let view = (child as? NSView) ?? (child as? NSCell)?.controlView
            return view?.accessibilityLabel() ?? String(describing: type(of: child))
        }
        print("我的單無障礙子元件 \(children.map { String(describing: type(of: $0)) })")
        XCTAssertEqual(childNames, ["搜尋我的單", "我的單篩選", "NSSplitView"])
        let searchNode = try XCTUnwrap(children.first)
        XCTAssertTrue((searchNode as AnyObject) === search.cell)
        XCTAssertTrue(searchNode is NSSearchFieldCell)
        XCTAssertEqual(search.accessibilityLabel(), "搜尋我的單")
        XCTAssertEqual(filter.accessibilityLabel(), "我的單篩選")
        XCTAssertEqual(list.table.accessibilityLabel(), "我的單")

        // AppKit 以舊式屬性提供搜尋框 cell 的文字與兩個按鈕。
        func attribute(_ name: NSAccessibility.Attribute, of element: Any) -> Any? {
            (element as AnyObject).accessibilityAttributeValue?(name) ?? nil
        }
        XCTAssertEqual(attribute(.role, of: searchNode) as? String, NSAccessibility.Role.textField.rawValue)
        XCTAssertEqual(attribute(.subrole, of: searchNode) as? String, NSAccessibility.Subrole.searchField.rawValue)
        XCTAssertEqual(attribute(.value, of: searchNode) as? String, query)
        let clearButton = attribute(.clearButton, of: searchNode)
        let searchButton = attribute(.searchButton, of: searchNode)
        for button in [clearButton, searchButton] {
            XCTAssertEqual(button.flatMap { attribute(.role, of: $0) } as? String, NSAccessibility.Role.button.rawValue)
        }

        for control in [search, filter] {
            let center = NSPoint(x: control.bounds.midX, y: control.bounds.midY)
            let screenPoint = window.convertPoint(toScreen: control.convert(center, to: nil))
            let cell = try XCTUnwrap(control.cell)
            var hit = body.accessibilityHitTest(screenPoint)
            var path: [String] = []
            for _ in 0..<10 {
                guard let element = hit else { break }
                path.append(String(describing: type(of: element)))
                if (element as AnyObject) === cell { break }
                hit = attribute(.parent, of: element)
            }
            print("我的單無障礙點位 \(control.accessibilityLabel() ?? "") \(path)")
            XCTAssertTrue((hit as AnyObject?) === cell)
        }

        let clearNode = try XCTUnwrap(clearButton) as AnyObject
        XCTAssertTrue((clearNode.accessibilityActionNames?() ?? []).contains(.press))
        clearNode.accessibilityPerformAction?(.press)
        XCTAssertEqual(search.stringValue, "")
        XCTAssertEqual(attribute(.value, of: searchNode) as? String, "")
        XCTAssertEqual(list.table.numberOfRows, initialRowCount)
        XCTAssertEqual(board.selectedItem?.id, 1)
    }

    func testIssueFilterAtMinimumWindowWidthWithSidebar() async throws {
        defaults.removeObject(forKey: IssueListFilter.defaultsKey)
        transport.set("issues", .respond(GitLabJSON.list([GitLabJSON.issue(id: 1, title: "更新部署檢查清單")])))
        transport.set("project-issues/g/p", .respond(GitLabJSON.list([
            GitLabJSON.issue(id: 2, title: "補上回滾步驟", description: "驗證測試環境的部署和回滾流程。"),
        ])))
        transport.set("discussions/2", .respond("[]"))
        let (controller, window) = try makeController()
        let content = try contentController(of: window)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems.first?.isCollapsed = false
        XCTAssertTrue(controller.isSidebarVisible)
        window.setContentSize(NSSize(width: window.minSize.width, height: 470))
        controller.toggleGitLab(nil)
        try await waitForIssueFilterState {
            guard case .loaded = self.board.state, case .loaded = self.board.projectState else { return false }
            return Set(self.board.visibleItems.map(\.id)) == [1, 2]
        }
        board.select(2, byUser: false)
        try await waitForIssueFilterState {
            if case .loaded? = self.board.notesState(for: 2) { return true }
            return false
        }
        window.layoutIfNeeded()

        let root = try XCTUnwrap(window.contentView)
        let issues = content.gitLab
        let list = issues.listView
        XCTAssertEqual(window.frame.width, window.minSize.width, accuracy: 1)
        XCTAssertEqual(list.frame.width, GitLabLayout.listMinimumWidth, accuracy: 1)
        XCTAssertFalse(issues.splitView.isHidden)
        XCTAssertEqual(Set(board.visibleItems.map(\.id)), [1, 2])
        XCTAssertEqual(list.filterControl.accessibilityLabel(), "我的單篩選")
        let labels = (0..<list.filterControl.segmentCount).compactMap { list.filterControl.label(forSegment: $0) }
        XCTAssertEqual(labels, ["全部", "指派給我", "與我有關"])

        if ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"]?.isEmpty == false {
            window.setContentSize(NSSize(width: 1200, height: 800))
            root.layoutSubtreeIfNeeded()
            issues.splitView.setPosition(GitLabLayout.listDefaultWidth, ofDividerAt: 0)
            for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
                window.appearance = try XCTUnwrap(NSAppearance(named: appearance))
                root.layoutSubtreeIfNeeded()
                try writeIssueScreenshot("issue-top-gap-\(name)", of: root)
            }
            window.setContentSize(NSSize(width: window.minSize.width, height: 470))
        }

        for (name, appearance) in [("all-dark", NSAppearance.Name.darkAqua), ("all-light", .aqua)] {
            window.appearance = try XCTUnwrap(NSAppearance(named: appearance))
            root.layoutSubtreeIfNeeded()
            assertIssueFilterLayout(content: issues, in: root)
            try writeIssueScreenshot("issue-filter-\(name)", of: root)
        }

        window.appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        transport.set("issues", .respond("[]"))
        transport.set("project-issues/g/p", .respond("[]"))
        controller.refreshGitLab(nil)
        let emptyMessage = "這個專案沒有開著或最近關閉的單。"
        try await waitForIssueFilterState {
            !self.board.isLoading && !self.board.isProjectLoading && self.board.visibleItems.isEmpty
                && self.visibleIssueMessage(emptyMessage, in: issues.view) != nil
        }
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(issues.splitView.isHidden)
        assertIssueFilterLayout(content: issues, in: root, message: emptyMessage)
        try writeIssueScreenshot("issue-filter-empty-dark", of: root)

        board.reset()
        transport.set("issues", .fail(URLError(.cannotConnectToHost)))
        transport.set("project-issues/g/p", .fail(URLError(.cannotConnectToHost)))
        controller.refreshGitLab(nil)
        let failureMessage = GitLabError.unreachable(host: "gitlab.internal").message
        try await waitForIssueFilterState {
            self.board.projectState.error != nil && self.board.state.error != nil
                && self.visibleIssueMessage(failureMessage, in: issues.view) != nil
        }
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(issues.splitView.isHidden)
        assertIssueFilterLayout(content: issues, in: root, message: failureMessage, button: "打開隱私權與安全性設定")
        try writeIssueScreenshot("issue-filter-error-dark", of: root)
    }

    func testIssueMessageLayoutAndHitTargetsAfterResizingAndChangingScope() async throws {
        defaults.set(IssueListFilter.all.rawValue, forKey: IssueListFilter.defaultsKey)
        let populated = GitLabJSON.list([GitLabJSON.issue(id: 1)])
        transport.set("issues", .hold)
        defer { transport.release("issues", json: populated) }
        transport.set("project-issues/g/p", .respond(populated))
        transport.set("project-issues/g/empty", .respond("[]"))
        transport.set("project-issues/g/uncached", .hold)
        probe.set("/work/empty", .url("http://gitlab.internal/g/empty.git"))
        probe.set("/work/uncached", .url("http://gitlab.internal/g/uncached.git"))
        probe.set("/work/plain", .notRepository)
        let (controller, window) = try makeController()
        let issues = try contentController(of: window).gitLab
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems.first?.isCollapsed = false
        XCTAssertTrue(controller.isSidebarVisible)
        window.setContentSize(NSSize(width: window.minSize.width, height: 470))
        let root = try XCTUnwrap(window.contentView)
        let body = try XCTUnwrap(issues.splitView.superview)
        let messagePanel = try XCTUnwrap(body.subviews.last)
        let list = issues.listView
        controller.toggleGitLab(nil)

        func checkPopulated() async throws {
            try await waitForIssueFilterState {
                issues.scope == .project(.gitLab, path: "g/p") && issues.selectedItem?.id == 1 && !issues.splitView.isHidden
            }
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(messagePanel.isHidden)
            let bodyRect = body.convert(body.bounds, to: root)
            let detail = issues.detailView
            XCTAssertEqual(detail.convert(detail.bounds, to: root).maxY, bodyRect.maxY, accuracy: 0.5)
            assertIssueFilterLayout(content: issues, in: root)
        }

        func hit(_ view: NSView) -> NSView? {
            let center = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
            return body.hitTest(view.convert(center, to: body.superview))
        }

        func checkProjectMessage(_ text: String, button title: String? = nil, line: UInt = #line) async throws {
            try await waitForIssueFilterState(line: line) { self.visibleIssueMessage(text, in: messagePanel) != nil }
            for height: CGFloat in [520, 470] {
                window.setContentSize(NSSize(width: window.minSize.width, height: height))
                root.layoutSubtreeIfNeeded()
                XCTAssertTrue(issues.splitView.isHidden)
                XCTAssertFalse(messagePanel.isHidden)
                XCTAssertEqual(messagePanel.frame.maxY, list.controls.frame.minY, accuracy: 0.5)
                XCTAssertEqual(messagePanel.frame.minX, body.bounds.minX, accuracy: 0.5)
                XCTAssertEqual(messagePanel.frame.width, body.bounds.width, accuracy: 0.5)
                XCTAssertEqual(messagePanel.frame.minY, body.bounds.minY, accuracy: 0.5)
                assertIssueFilterLayout(content: issues, in: root, message: text, button: title, line: line)
                XCTAssertTrue(hit(list.searchField)?.isDescendant(of: list.searchField) == true)
                XCTAssertTrue(hit(list.filterControl) === list.filterControl)
                if let title {
                    let button = try XCTUnwrap(descendants(of: NSButton.self, in: messagePanel).first { $0.title == title })
                    XCTAssertTrue(hit(button) === button)
                }
            }
        }

        try await checkPopulated()
        // 專案清單可先顯示單據。相關清單的第一個快取就緒後，才切到空專案。
        try await waitForIssueFilterState { self.transport.heldCount("issues") == 1 }
        XCTAssertTrue(board.isLoading)
        XCTAssertNil(board.state.snapshot)
        transport.release("issues", json: populated)
        try await waitForIssueFilterState {
            if case .loaded = self.board.state { return true }
            return false
        }
        try changeDirectory(of: taskWorkspaceID, to: "/work/empty")
        try await waitForIssueFilterState {
            issues.scope == .project(.gitLab, path: "g/empty") && self.board.projectState.snapshot != nil
                && self.board.visibleItems.isEmpty
        }
        try await checkProjectMessage("這個專案沒有開著或最近關閉的單。")
        try changeDirectory(of: taskWorkspaceID, to: Self.taskDirectory)
        try await checkPopulated()

        try changeDirectory(of: taskWorkspaceID, to: "/work/uncached")
        try await waitForIssueFilterState { self.transport.heldCount("project-issues/g/uncached") == 1 }
        try await checkProjectMessage("讀取中…")
        transport.release("project-issues/g/uncached", json: "{}", status: 500)
        try await waitForIssueFilterState { self.board.projectState.error != nil }
        let error = try XCTUnwrap(board.projectState.error)
        try await checkProjectMessage(error.presentation(for: .gitLab).message, button: "重新整理")
        try changeDirectory(of: taskWorkspaceID, to: Self.taskDirectory)
        try await checkPopulated()

        try changeDirectory(of: taskWorkspaceID, to: "/work/plain")
        try await waitForIssueFilterState {
            issues.scope == .notRepository && !issues.isScopePending
                && self.visibleIssueMessage("檢查的資料夾 /work/plain 不是 git repository。", in: messagePanel) != nil
        }
        for height: CGFloat in [520, 470] {
            window.setContentSize(NSSize(width: window.minSize.width, height: height))
            root.layoutSubtreeIfNeeded()
            XCTAssertTrue(list.controls.isHidden)
            XCTAssertTrue(issues.splitView.isHidden)
            XCTAssertEqual(messagePanel.frame, body.bounds)
            XCTAssertTrue(hit(list.searchField) === messagePanel)
            XCTAssertTrue(hit(list.filterControl) === messagePanel)
            let labels = descendants(of: NSTextField.self, in: messagePanel)
            XCTAssertEqual(labels.count, 2)
            for label in labels {
                XCTAssertTrue(messagePanel.bounds.contains(label.convert(label.bounds, to: messagePanel)))
                XCTAssertGreaterThanOrEqual(label.bounds.height + 1, label.fittingSize.height)
            }
            let button = try XCTUnwrap(descendants(of: NSButton.self, in: messagePanel).first)
            XCTAssertEqual(button.title, "Workspace 設定…")
            XCTAssertTrue(messagePanel.bounds.contains(button.convert(button.bounds, to: messagePanel)))
            XCTAssertGreaterThanOrEqual(button.bounds.width + 1, button.intrinsicContentSize.width)
            XCTAssertTrue(hit(button) === button)
        }
        try changeDirectory(of: taskWorkspaceID, to: Self.taskDirectory)
        try await checkPopulated()
    }

    private func waitForIssueFilterState(file: StaticString = #filePath, line: UInt = #line,
                                         _ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "等待「我的單」畫面或資料狀態逾時", file: file, line: line)
    }

    private func visibleIssueMessage(_ message: String, in view: NSView) -> NSTextField? {
        descendants(of: NSTextField.self, in: view).first {
            !$0.isHiddenOrHasHiddenAncestor && $0.stringValue == message
        }
    }

    private func assertIssueFilterLayout(
        content: GitLabViewController, in root: NSView, message: String? = nil, button: String? = nil,
        line: UInt = #line
    ) {
        let search = content.listView.searchField
        let filter = content.listView.filterControl
        let searchRect = search.convert(search.bounds, to: root)
        let filterRect = filter.convert(filter.bounds, to: root)
        let coverRect = content.view.convert(content.view.bounds, to: root).insetBy(dx: -0.5, dy: -0.5)
        XCTAssertFalse(search.isHiddenOrHasHiddenAncestor, line: line)
        XCTAssertFalse(filter.isHiddenOrHasHiddenAncestor, line: line)
        XCTAssertTrue(coverRect.contains(searchRect), line: line)
        XCTAssertTrue(coverRect.contains(filterRect), line: line)
        XCTAssertFalse(searchRect.intersects(filterRect), line: line)
        XCTAssertEqual(filterRect.minX, searchRect.minX, accuracy: 0.5, line: line)
        XCTAssertEqual(filterRect.maxX, searchRect.maxX, accuracy: 0.5, line: line)
        XCTAssertGreaterThanOrEqual(filterRect.width, filter.intrinsicContentSize.width, line: line)
        if !content.splitView.isHidden {
            let scroll = content.listView.scrollView
            let listRect = scroll.convert(scroll.bounds, to: root)
            XCTAssertFalse(listRect.intersects(filterRect), line: line)
        }

        if let message {
            let label = visibleIssueMessage(message, in: content.view)
            XCTAssertNotNil(label, line: line)
            if let label {
                let labelRect = label.convert(label.bounds, to: root)
                XCTAssertTrue(coverRect.contains(labelRect), line: line)
                XCTAssertFalse(filterRect.intersects(labelRect), line: line)
                XCTAssertGreaterThanOrEqual(labelRect.height + 1, label.fittingSize.height, line: line)
            }
        }
        if let button {
            let action = descendants(of: NSButton.self, in: content.view).first {
                !$0.isHiddenOrHasHiddenAncestor && $0.title == button
            }
            XCTAssertNotNil(action, line: line)
            if let action {
                let actionRect = action.convert(action.bounds, to: root)
                XCTAssertTrue(coverRect.contains(actionRect), line: line)
                XCTAssertGreaterThanOrEqual(actionRect.width + 1, action.intrinsicContentSize.width, line: line)
            }
        }
    }

    private func writeIssueScreenshot(_ name: String, of root: NSView) throws {
        guard let path = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"], !path.isEmpty else { return }
        let size = root.bounds.size
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        root.displayIfNeeded()
        root.effectiveAppearance.performAsCurrentDrawingAppearance {
            root.cacheDisplay(in: root.bounds, to: bitmap)
        }
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("\(name).png")
        try png.write(to: url, options: .atomic)
    }
}

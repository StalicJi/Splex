import AppKit
import XCTest
@testable import Splex

/// Git 歷史檢視：每個 Workspace 各自記住開關、不影響終端機、停用終端機指令、顯示 repo 內容與錯誤狀態。
/// 使用假引擎與假的 `GitRepository`，不啟動 Shell 也不執行 git。
@MainActor
final class GitHistoryViewTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var controller: MainWindowController?
    /// 日誌欄收合狀態記在 UserDefaults，測試與 Debug App 共用；每個測試都從展開開始，結束後還原使用者的設定。
    private static let logCollapsedKey = "SplexGitLogCollapsed"
    private var savedLogCollapsed: Any?
    /// 「最近檢視」的分支也記在 UserDefaults，同樣先清空、結束後還原。
    private static let recentRefsKey = "SplexGitRecentRefs"
    private var savedRecentRefs: Any?

    override func setUp() async throws {
        try await super.setUp()
        savedLogCollapsed = UserDefaults.standard.object(forKey: Self.logCollapsedKey)
        UserDefaults.standard.set(false, forKey: Self.logCollapsedKey)
        savedRecentRefs = UserDefaults.standard.object(forKey: Self.recentRefsKey)
        UserDefaults.standard.removeObject(forKey: Self.recentRefsKey)
    }

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        UserDefaults.standard.set(savedLogCollapsed, forKey: Self.logCollapsedKey)
        UserDefaults.standard.set(savedRecentRefs, forKey: Self.recentRefsKey)
        try await super.tearDown()
    }

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/app", "/work/other", "/work/plain"].contains($0) },
            locateConversation: { _ in nil })
    }

    private func makeController(_ manager: WorkspaceManager) throws -> (MainWindowController, NSWindow) {
        let issueList = makeIssueListDoubles()
        let gitHubSettings = makeGitHubSettingsDoubles()
        let controller = MainWindowController(manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            makeGitRepository: { FakeGitRepository(directory: $0) },
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver,
            gitHubPreferences: gitHubSettings.preferences, gitHubTokenReader: gitHubSettings.tokenReader)
        self.controller = controller
        return (controller, try XCTUnwrap(controller.window))
    }

    func testGitHistoryIsRememberedPerWorkspace() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let other = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        manager.selectWorkspace(app)
        let (controller, window) = try makeController(manager)

        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.isGitHistoryVisible)
        waitUntil("顯示假 repo 的 commit") { visibleTexts(in: window).contains("Feat: 第二個") }

        manager.selectWorkspace(other)
        XCTAssertFalse(controller.isGitHistoryVisible, "另一個 Workspace 仍顯示終端機")
        XCTAssertFalse(visibleTexts(in: window).contains("GIT 歷史"))

        manager.selectWorkspace(app)
        XCTAssertTrue(controller.isGitHistoryVisible, "切回來時還原 Git 歷史")
        XCTAssertEqual(gitHistoryItem(in: window)?.image?.accessibilityDescription, "Git 歷史（開啟中）", "工具列按鈕呈現開啟狀態")

        controller.toggleGitHistory(nil)
        XCTAssertFalse(controller.isGitHistoryVisible)
        XCTAssertEqual(gitHistoryItem(in: window)?.image?.accessibilityDescription, "Git 歷史")
    }

    func testTogglingKeepsTerminalSessionsRunningAndDisablesTerminalCommands() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, _) = try makeController(manager)
        let sessionsBefore = engine.createdSessions.count
        XCTAssertGreaterThan(sessionsBefore, 0)

        controller.toggleGitHistory(nil)

        XCTAssertEqual(engine.createdSessions.count, sessionsBefore, "不會開新的終端機")
        XCTAssertTrue(engine.createdSessions.allSatisfy { !$0.isClosed }, "終端機照常執行")
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(MainWindowController.splitRight(_:)))))
        XCTAssertFalse(controller.validateMenuItem(menuItem(#selector(MainWindowController.closePane(_:)))))
        let toggleItem = menuItem(#selector(MainWindowController.toggleGitHistory(_:)))
        XCTAssertTrue(controller.validateMenuItem(toggleItem))
        XCTAssertEqual(toggleItem.state, .on)

        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.validateMenuItem(menuItem(#selector(MainWindowController.splitRight(_:)))))
    }

    func testShowsCommitDetailForSelectedCommit() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)

        controller.toggleGitHistory(nil)

        waitUntil("Commit 分頁顯示第一筆的完整訊息") {
            visibleTexts(in: window).contains("1. 第一點")
        }
        // 表格的儲存格在下一輪排版才建立，等清單文字出現再檢查。
        waitUntil("commit 清單顯示") { visibleTexts(in: window).contains("Feat: 第一個") }
        let texts = visibleTexts(in: window)
        let headRef = descendants(of: GitRefButton.self, in: window.contentView).first { $0.title == "⎇ main" }
        XCTAssertNotNil(headRef, "HEAD 所在分支的標籤是等寬的「⎇ main」，不是膠囊")
        let rowTexts = descendants(of: NSTextField.self, in: try commitTable(in: window)).map(\.stringValue)
        XCTAssertEqual(rowTexts.filter { $0 == "W" }.count, 2, "每筆 commit 都看得到作者")
        XCTAssertTrue(texts.contains("Feat: 第一個"))
    }

    /// Workspace 目錄不是 repo，但作用中的終端機 cd 進了 repo：跟狀態列的 branch 一樣，看終端機所在的目錄。
    func testReadsRepositoryOfActiveTerminalDirectory() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Home", workingDirectory: "/work/plain", linkToProject: false)
        let (controller, window) = try makeController(manager)
        try XCTUnwrap(engine.createdSessions.last).simulateWorkingDirectoryChange("/work/app")

        controller.toggleGitHistory(nil)

        waitUntil("顯示終端機所在 repo 的 commit") { visibleTexts(in: window).contains("Feat: 第二個") }
        XCTAssertFalse(visibleTexts(in: window).contains("這個目錄不是 Git repository。"))
    }

    func testChangesTabShowsFolderTreeAndFiltersBySearch() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains("1. 第一點") }

        try selectScope(.singleFile, in: window)
        let outline = try XCTUnwrap(descendants(of: NSOutlineView.self, in: window.contentView)
            .first { $0.tableColumns.first?.identifier.rawValue == "file" })
        XCTAssertEqual(outline.numberOfRows, 1, "假 repo 的 commit 只改了 c.txt")
        XCTAssertTrue(visibleTexts(in: window).contains("W"), "摘要列有作者")

        let search = try XCTUnwrap(descendants(of: NSSearchField.self, in: window.contentView).first)
        search.stringValue = "nothing"
        search.sendAction(search.action, to: search.target)
        XCTAssertEqual(outline.numberOfRows, 0, "沒有符合的檔案")
        search.stringValue = ""
        search.sendAction(search.action, to: search.target)
        XCTAssertEqual(outline.numberOfRows, 1, "清除搜尋後恢復")
    }

    func testAllScopeExpandsInlineDiffs() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains("1. 第一點") }
        try selectScope(.singleFile, in: window)

        try selectScope(.all, in: window)

        let expandAll = try XCTUnwrap(descendants(of: NSButton.self, in: window.contentView).first { $0.title == "全部收合" },
                                      "切到「全部」時自動展開")
        waitUntil("內嵌 diff 載入") {
            descendants(of: NSTableView.self, in: window.contentView).contains { table in
                table.tableColumns.first?.identifier.rawValue == "oldNumber" && table.numberOfRows > 0
                    && !table.isHiddenOrHasHiddenAncestor
            }
        }
        expandAll.performClick(nil)
        XCTAssertEqual(expandAll.title, "全部展開", "按一下全部收合")
    }

    /// 回歸測試：大型 commit（曾在 407 個檔案時發生）。每個檔案區塊都先建好 diff 檢視器，換 commit 時
    /// Auto Layout 要一次解幾千條 constraint，主執行緒卡住好幾分鐘。用暫存目錄裡有 400 個檔案的真實 repo。
    func testSelectingCommitWhileAllScopeIsHiddenDoesNotHang() throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("SplexHang-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: repo) }
        try runGit(["init", "-q", "-b", "main"], in: repo, creating: true)
        for (round, message) in ["Feat(Views): First", "Feat(Views): Second", "Feat(Views): Third"].enumerated() {
            for index in 0..<400 {
                let url = repo.appendingPathComponent("apps/frontend/src/components/module\(index % 20)/File\(index).tsx")
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "export const value = \(round)\n".write(to: url, atomically: true, encoding: .utf8)
            }
            try runGit(["add", "-A"], in: repo)
            try runGit(["commit", "-qm", message], in: repo)
        }

        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "Repo", workingDirectory: repo.path, linkToProject: false)
        let issueList = makeIssueListDoubles()
        let gitHubSettings = makeGitHubSettingsDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver,
            gitHubPreferences: gitHubSettings.preferences, gitHubTokenReader: gitHubSettings.tokenReader)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains { $0.hasSuffix("Third") } }

        try selectScope(.singleFile, in: window)
        // 第 0 列是日期標題，三個 commit 都在同一天：第 2 列是「Second」。
        let commitTable = try commitTable(in: window)
        commitTable.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        waitUntil("摘要顯示選取的 commit") { visibleTexts(in: window).contains { $0.hasSuffix("Second") } }
        // 只數「全部」清單裡的；逐檔模式本身也有一個 diff 檢視器。
        let allPane = try XCTUnwrap(descendants(of: NSScrollView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "全部變更" })
        XCTAssertTrue(descendants(of: GitDiffView.self, in: allPane).isEmpty, "「全部」清單隱藏時不建立 diff 檢視器")

        try selectScope(.all, in: window)
        XCTAssertEqual(descendants(of: GitDiffView.self, in: allPane).count, GitExpandedChangesList.expandAllLimit,
                       "檔案很多時只展開前幾個")
        XCTAssertTrue(visibleTexts(in: window).contains { $0.contains("只展開前") }, "說明為什麼沒有全部展開")
    }

    private func runGit(_ arguments: [String], in directory: URL, creating: Bool = false) throws {
        if creating { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path, "-c", "user.name=Test", "-c", "user.email=t@example.com",
                             "-c", "commit.gpgsign=false"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
    }

    /// Git 歷史開著時終端機區塊隱藏（游標不會被底下的終端機改成 I 形），但大小不變，終端機不會收到 resize。
    func testTerminalAreaIsHiddenWithoutResizingWhileGitHistoryShows() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.contentView?.layoutSubtreeIfNeeded()
        let terminalArea = try XCTUnwrap(descendants(of: TerminalAreaView.self, in: window.contentView).first)
        let frame = terminalArea.frame

        controller.toggleGitHistory(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(terminalArea.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(terminalArea.frame, frame, "隱藏不改變終端機大小")

        controller.toggleGitHistory(nil)
        XCTAssertFalse(terminalArea.isHiddenOrHasHiddenAncestor)
    }

    /// 外觀在設定視窗（⌘,）切換：跟隨系統／淺色／深色，外框立即套用。
    func testSettingsWindowSwitchesAppearance() throws {
        let saved = AppearanceMode.current
        defer { AppearanceMode.select(saved) }
        AppearanceMode.select(.system)
        let (controller, _) = try makeController(makeManager())

        controller.showSettings(nil)
        let settings = try XCTUnwrap(controller.settingsWindow)
        defer { settings.orderOut(nil) }
        XCTAssertTrue(settings.isVisible)
        let control = try XCTUnwrap(descendants(of: NSSegmentedControl.self, in: settings.contentView)
            .first { $0.accessibilityLabel() == "外觀" })
        XCTAssertEqual(control.selectedSegment, 0, "目前是跟隨系統")

        for (index, mode, name) in [(1, AppearanceMode.light, NSAppearance.Name.aqua), (2, .dark, .darkAqua)] {
            control.selectedSegment = index
            control.sendAction(control.action, to: control.target)
            XCTAssertEqual(AppearanceMode.current, mode)
            XCTAssertEqual(NSApp.appearance?.name, name)
        }
        control.selectedSegment = 0
        control.sendAction(control.action, to: control.target)
        XCTAssertNil(NSApp.appearance, "跟隨系統")
    }

    /// 工具列只有 icon：不帶背景，也沒有外觀按鈕（已移到設定視窗）。
    func testToolbarItemsHaveNoBackgroundAndNoAppearanceButton() throws {
        let (_, window) = try makeController(makeManager())
        let items = try XCTUnwrap(window.toolbar?.flattenedItems)
        XCTAssertFalse(items.contains { $0.label == "外觀" })
        let iconItems = [MainWindowController.sidebarToolbarItem, MainWindowController.gitHistoryToolbarItem]
        XCTAssertEqual(items.filter { iconItems.contains($0.itemIdentifier) || $0.label == "Inspector" }.count, 3)
        for item in items where iconItems.contains(item.itemIdentifier) || item.label == "Inspector" {
            XCTAssertFalse(item.isBordered, "\(item.label) 不帶背景")
        }
    }

    func testDirectoryOutsideRepositoryShowsEmptyState() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Plain", workingDirectory: "/work/plain", linkToProject: false)
        let (controller, window) = try makeController(manager)

        controller.toggleGitHistory(nil)

        waitUntil("顯示不是 repo 的說明") {
            visibleTexts(in: window).contains("這個目錄不是 Git repository。")
        }
        let backButton = descendants(of: NSButton.self, in: window.contentView)
            .first { $0.title == "回到終端機" && !$0.isHiddenOrHasHiddenAncestor }
        backButton?.performClick(nil)
        XCTAssertFalse(controller.isGitHistoryVisible)
    }

    /// 標題列右側和 GitLab 共用同一組圖示按鈕：只有圖示，tooltip 寫動作與快捷鍵。
    func testHeaderButtonsAreIconsWithShortcutTooltips() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Plain", workingDirectory: "/work/plain", linkToProject: false)
        let (controller, window) = try makeController(manager)
        controller.toggleGitHistory(nil)

        let buttons = descendants(of: NSButton.self, in: window.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }
        let close = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "回到終端機" && $0.image != nil })
        XCTAssertEqual(close.title, "")
        XCTAssertEqual(close.toolTip, "回到終端機（Esc）")
        let refresh = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "重新整理" })
        XCTAssertEqual(refresh.title, "")
        XCTAssertEqual(refresh.toolTip, "重新整理（⌘R）")
        XCTAssertEqual(refresh.keyEquivalent, "r", "Git 歷史的 ⌘R 由按鈕自己接")
    }

    /// 回歸測試：Git 歷史裡被拉伸的元件若 hugging 優先權高於視窗維持大小的 500，
    /// 主視窗會被縮成 Git 畫面的最小尺寸（曾經縮到 537×240）。
    func testShowingGitHistoryKeepsWindowSize() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        window.setContentSize(NSSize(width: 1100, height: 700))
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        let expectedSize = window.frame.size

        controller.toggleGitHistory(nil)
        waitUntil("顯示假 repo 的 commit") { visibleTexts(in: window).contains("Feat: 第二個") }
        let tabs = try XCTUnwrap(descendants(of: GitTabBar.self, in: window.contentView).first)
        for index in [1, 0] {
            tabs.select(index, notify: true)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            XCTAssertEqual(window.frame.size, expectedSize, "切到第 \(index) 個分頁後視窗大小不變")
        }
        for scope in [GitChangesPane.Scope.all, .singleFile] {
            try selectScope(scope, in: window)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            XCTAssertEqual(window.frame.size, expectedSize, "切到 \(scope) 後視窗大小不變")
        }
    }

    /// 日誌依日期分組：不同天的 commit 之間有日期標題列，標題列不能選取，上下鍵會跳過它。
    func testCommitLogGroupsByDayAndSkipsHeaderRows() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains("1. 第一點") }

        let table = try commitTable(in: window)
        XCTAssertEqual(table.numberOfRows, 4, "假 repo 的兩個 commit 在不同天：標題、commit、標題、commit")
        XCTAssertEqual(table.selectedRow, 1, "預設選取第一個 commit，不是標題列")
        XCTAssertFalse(table.delegate?.tableView?(table, shouldSelectRow: 2) ?? true, "日期標題列不能選取")

        window.makeFirstResponder(table)
        let down = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)),
            charactersIgnoringModifiers: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)),
            isARepeat: false, keyCode: 125))
        table.keyDown(with: down)
        XCTAssertEqual(table.selectedRow, 3, "往下跳過日期標題，選到第二個 commit")
        waitUntil("摘要換成第二個 commit") { visibleTexts(in: window).contains("Feat: 第一個") }
    }

    /// 摘要的 parent 是連結：點了選取那個 commit；「變更」分頁標題帶檔案數量。
    func testSummaryParentLinkSelectsParentAndTabShowsChangeCount() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains("1. 第一點") }

        let tabs = try XCTUnwrap(descendants(of: GitTabBar.self, in: window.contentView).first)
        let tabLabels = (tabs.accessibilityChildren() ?? []).compactMap { ($0 as? NSView)?.accessibilityLabel() }
        XCTAssertEqual(tabLabels, ["變更，1", "檔案樹"])

        let parent = try XCTUnwrap(descendants(of: NSButton.self, in: window.contentView)
            .first { $0.title == "aaaaaaa" && !$0.isHiddenOrHasHiddenAncestor })
        parent.performClick(nil)
        XCTAssertEqual(try commitTable(in: window).selectedRow, 3, "選取 parent 那一列")
        waitUntil("commit 卡片換成 parent") {
            descendants(of: GitPaneCard.self, in: window.contentView).contains { $0.title == "commit aaaaaaa" }
        }
    }

    /// 日誌欄整欄收合：寬度歸零、審閱區佔滿、視窗大小不變；再按一次回到原本寬度。
    func testLogColumnCollapsesAndRestores() throws {
        let key = Self.logCollapsedKey
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        window.setContentSize(NSSize(width: 1100, height: 700))
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains("1. 第一點") }
        let logScroll = try XCTUnwrap(try commitTable(in: window).enclosingScrollView)
        // 固定用傳統捲軸：系統「顯示捲軸」為自動又接著滑鼠時就是這種，捲軸佔寬度，曾讓收合後還留 17pt。
        // 不固定的話，結果會隨跑測試的機器有沒有接滑鼠而不同。
        logScroll.scrollerStyle = .legacy
        window.contentView?.layoutSubtreeIfNeeded()
        let expandedWidth = logScroll.frame.width
        let size = window.frame.size
        XCTAssertGreaterThan(expandedWidth, 200)

        let toggle = try XCTUnwrap(descendants(of: NSButton.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "收合日誌欄（⌥⌘B）" })
        toggle.performClick(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(logScroll.isHidden)
        XCTAssertEqual(logScroll.frame.width, 0)
        XCTAssertEqual(toggle.accessibilityLabel(), "展開日誌欄（⌥⌘B）")
        XCTAssertEqual(window.frame.size, size, "收合不改變視窗大小")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: key), "收合狀態記在 UserDefaults")

        toggle.performClick(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(logScroll.isHidden)
        XCTAssertTrue(logScroll.hasVerticalScroller, "展開後捲軸回來")
        XCTAssertEqual(logScroll.frame.width, expandedWidth, "回到收合前的寬度")
    }

    // MARK: - 卡片與分支

    /// 三張卡片（git log、commit、變更），彼此與邊緣留 8pt；commit 卡片標題寫短 SHA。
    func testHistoryIsThreePaneCardsWithGaps() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setContentSize(NSSize(width: 1100, height: 700))
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains("1. 第一點") }
        window.contentView?.layoutSubtreeIfNeeded()

        let cards = descendants(of: GitPaneCard.self, in: window.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertEqual(cards.map(\.title), ["", "commit bbbbbbb", ""])
        let log = cards[0], commit = cards[1], changes = cards[2]
        let frame = { (card: GitPaneCard) in card.convert(card.bounds, to: nil) }
        XCTAssertEqual(frame(commit).minX - frame(log).maxX, PaneCard.gap, accuracy: 0.5, "日誌與右側卡片之間 8pt")
        XCTAssertEqual(frame(commit).minY - frame(changes).maxY, PaneCard.gap, accuracy: 0.5, "commit 與變更卡片之間 8pt")
        XCTAssertEqual(frame(log).height, frame(commit).maxY - frame(changes).minY, accuracy: 0.5, "左右兩欄一樣高")
        XCTAssertEqual(changes.accessibilityLabel(), "變更")
        XCTAssertFalse(descendants(of: NSSegmentedControl.self, in: window.contentView)
            .contains { !$0.isHiddenOrHasHiddenAncestor }, "不用系統分段控制")
    }

    func testHistoryPaletteAndScreenshotsInDarkAndLight() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setContentSize(NSSize(width: 1280, height: 640))
        controller.toggleGitHistory(nil)
        waitUntil("Commit 詳情載入") { visibleTexts(in: window).contains("1. 第一點") }
        let savedScope = UserDefaults.standard.object(forKey: "SplexGitChangesScope")
        defer { UserDefaults.standard.set(savedScope, forKey: "SplexGitChangesScope") }
        try selectScope(.singleFile, in: window)

        let history = try gitHistory(in: window)
        let root = history.view
        let cards = descendants(of: GitPaneCard.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertEqual(cards.count, 3)
        let diff = try XCTUnwrap(descendants(of: GitDiffView.self, in: root).first { !$0.isHiddenOrHasHiddenAncestor })
        let scroll = try XCTUnwrap(descendants(of: NSScrollView.self, in: diff).first)
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        waitUntil("假 repo 的 diff 載入") { table.numberOfRows > 0 }
        diff.show(GitDiff(lines: [
            GitDiffLine(kind: .hunkHeader, text: "@@ -1,2 +1,2 @@"),
            GitDiffLine(kind: .deletion, text: "-let n = 2"),
            GitDiffLine(kind: .addition, text: "+let n = 3"),
            GitDiffLine(kind: .context, text: " print(n)"),
        ], isBinary: false, isTruncated: false), path: "Scale.swift")
        history.beginSearch()
        XCTAssertFalse(history.branchPicker.view.isHiddenOrHasHiddenAncestor)

        let files = try XCTUnwrap(descendants(of: NSScrollView.self, in: root).first { $0.accessibilityLabel() == "全部變更" })
        let outlines = descendants(of: NSOutlineView.self, in: root)
        XCTAssertEqual(outlines.count, 2, "逐檔清單與檔案樹")
        let fileText = GitTextPane(wraps: false).textView
        for (name, appearanceName) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            window.appearance = appearance
            window.contentView?.layoutSubtreeIfNeeded()
            let bitmap = try capturePaletteScreenshot(of: root, named: "git-history-\(name)", in: self)
            let dark = appearanceName == .darkAqua
            appearance.performAsCurrentDrawingAppearance {
                let panel = dark ? NSColor(srgbRed: 20 / 255, green: 20 / 255, blue: 20 / 255, alpha: 1)
                    : NSColor.textBackgroundColor.resolvedSRGB
                let backdrop = dark ? NSColor(srgbRed: 10 / 255, green: 10 / 255, blue: 10 / 255, alpha: 1)
                    : NSColor.windowBackgroundColor.resolvedSRGB
                let inset = Int(3 * CGFloat(bitmap.pixelsWide) / root.bounds.width)
                var channels = [UInt](repeating: 0, count: bitmap.samplesPerPixel)
                bitmap.getPixel(&channels, atX: inset, y: inset)
                let expectedBackdrop = [backdrop.redComponent, backdrop.greenComponent, backdrop.blueComponent]
                for (actual, expected) in zip(channels, expectedBackdrop) {
                    XCTAssertEqual(CGFloat(actual) / 255, expected, accuracy: 1 / 255, "\(name) Git 歷史的畫面底色")
                }
                for view in (cards.map { $0 as NSView }) + [history.branchPicker.view] {
                    view.updateLayer()
                    let color = view.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))
                    XCTAssertEqual(color?.resolvedSRGB, panel, "\(name) \(type(of: view))")
                }
                let listColor = dark ? panel : NSColor.controlBackgroundColor.resolvedSRGB
                for outline in outlines {
                    XCTAssertEqual(outline.backgroundColor.resolvedSRGB, listColor)
                    XCTAssertEqual(outline.enclosingScrollView?.backgroundColor.resolvedSRGB, listColor)
                }
                for color in [table.backgroundColor, scroll.backgroundColor, files.backgroundColor, fileText.backgroundColor] {
                    XCTAssertEqual(color.resolvedSRGB, panel, "\(name) diff、檔案清單與檔案內容使用卡片底色")
                }
            }
        }
    }

    /// 清單有焦點時按 b、選單的「尋找…」（⌘F）都進到標題列的輸入框；選了分支只切換檢視，選 HEAD 回來。
    func testSearchFieldSwitchesBranchAndBack() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        let find = menuItem(#selector(MainWindowController.startSearch(_:)))
        XCTAssertFalse(controller.validateMenuItem(find), "沒開 Git 歷史時由終端機處理")
        controller.toggleGitHistory(nil)
        waitUntil("顯示假 repo 的 commit") { visibleTexts(in: window).contains("Feat: 第二個") }
        let history = try gitHistory(in: window)
        XCTAssertTrue(controller.validateMenuItem(find))
        controller.startSearch(nil)
        XCTAssertTrue(history.refField.isEditing)

        XCTAssertEqual(history.branchPicker.model.items.map(\.refName),
                       ["HEAD", "refs/heads/main", "refs/heads/feature/cards", "refs/remotes/origin/main"])
        history.refField.textField.stringValue = "card"
        history.refField.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        XCTAssertEqual(history.branchPicker.model.items.map(\.refName), ["refs/heads/feature/cards"])
        XCTAssertTrue(history.branchPicker.chooseSelected())
        XCTAssertEqual(history.selectedRef, "refs/heads/feature/cards")
        waitUntil("日誌換成 feature/cards") {
            !visibleTexts(in: window).contains("Feat: 第二個") && visibleTexts(in: window).contains("Feat: 第一個")
        }
        XCTAssertNotNil(visibleButtons(in: window).first { $0.accessibilityLabel() == "檢視的分支：feature/cards" })

        history.beginSearch()
        while history.branchPicker.selectedItem?.refName != "HEAD" { history.branchPicker.moveSelection(by: -1) }
        XCTAssertTrue(history.branchPicker.chooseSelected())
        XCTAssertEqual(history.selectedRef, "HEAD")
        waitUntil("日誌回到 HEAD") { visibleTexts(in: window).contains("Feat: 第二個") }
    }

    /// 點 commit 上的分支名稱就切過去；點 HEAD 所在分支等於回到 HEAD。清單裡按 b 打開標題列的輸入框。
    func testClickingRefOnCommitSwitchesAndBKeyOpensPicker() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        controller.toggleGitHistory(nil)
        waitUntil("顯示 origin/main 標籤") {
            descendants(of: GitRefButton.self, in: window.contentView).contains { $0.title == "origin/main" }
        }
        let history = try gitHistory(in: window)

        let remote = try XCTUnwrap(descendants(of: GitRefButton.self, in: window.contentView).first { $0.title == "origin/main" })
        remote.performClick(nil)
        XCTAssertEqual(history.selectedRef, "refs/remotes/origin/main")
        XCTAssertEqual(GitRecentRefs().refs(in: "/work/app").first, "refs/remotes/origin/main", "記到最近檢視")

        history.viewRef("HEAD")
        waitUntil("回到 HEAD 的日誌") { visibleTexts(in: window).contains("Feat: 第二個") }
        let main = try XCTUnwrap(descendants(of: GitRefButton.self, in: window.contentView).first { $0.title == "⎇ main" })
        main.performClick(nil)
        XCTAssertEqual(history.selectedRef, "HEAD", "HEAD 所在的分支就是 HEAD")

        let table = try commitTable(in: window)
        window.makeFirstResponder(table)
        let b = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "b", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11))
        table.keyDown(with: b)
        XCTAssertTrue(history.refField.isEditing, "清單有焦點時按 b 打開輸入框")
    }

    // MARK: - 「全部」範圍的 Tab 循環

    /// 兩個區段：Tab 在區段的 diff 之間循環（Git 歷史沒有簡報面板），⇧Tab 反向。
    func testTabInAllScopeCyclesSectionDiffs() throws {
        let (window, pane) = try makeAllScopePane(changes: ["a.txt", "b.txt"])
        let tables = try loadedSectionTables(in: pane, count: 2)
        XCTAssertTrue(window.makeFirstResponder(tables[0]))

        window.selectNextKeyView(nil)
        XCTAssertTrue(window.firstResponder === tables[1], "第一個區段 → 第二個區段")
        window.selectNextKeyView(nil)
        XCTAssertTrue(window.firstResponder === tables[0], "最後一個區段 → 繞回第一個")
        window.selectPreviousKeyView(nil)
        XCTAssertTrue(window.firstResponder === tables[1], "⇧Tab 反向")
    }

    /// 讀取中的區段不是停點：還沒載完的 c.txt 被略過。
    func testTabInAllScopeSkipsLoadingSection() throws {
        let (window, pane) = try makeAllScopePane(changes: ["a.txt", "b.txt", "c.txt"], hangingPath: "c.txt")
        let tables = try loadedSectionTables(in: pane, count: 2)
        XCTAssertTrue(window.makeFirstResponder(tables[0]))

        window.selectNextKeyView(nil)
        XCTAssertTrue(window.firstResponder === tables[1])
        window.selectNextKeyView(nil)
        XCTAssertTrue(window.firstResponder === tables[0], "略過讀取中的區段，直接繞回第一個")
        window.selectPreviousKeyView(nil)
        XCTAssertTrue(window.firstResponder === tables[1], "⇧Tab 也略過")
    }

    /// Tab 到捲出可視範圍的區段時，清單會把它捲進來（往下、往回兩個方向）。
    func testTabScrollsFocusedSectionIntoView() throws {
        let paths = (0..<12).map { "f\($0).txt" }
        let (window, pane) = try makeAllScopePane(changes: paths)
        let tables = try loadedSectionTables(in: pane, count: paths.count)
        let scroll = try XCTUnwrap(descendants(of: NSScrollView.self, in: pane.view)
            .first { $0.accessibilityLabel() == "全部變更" })
        let document = try XCTUnwrap(scroll.documentView)
        func isVisible(_ table: NSTableView) -> Bool {
            scroll.documentVisibleRect.intersects(table.convert(table.bounds, to: document))
        }
        XCTAssertTrue(window.makeFirstResponder(tables[0]))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertFalse(isVisible(tables[0]), "前提：第一個區段已捲出可視範圍")

        window.makeFirstResponder(tables[tables.count - 1])
        window.selectNextKeyView(nil)
        XCTAssertTrue(window.firstResponder === tables[0])
        XCTAssertTrue(isVisible(tables[0]), "Tab 回到第一個區段時捲進可視範圍")

        window.selectPreviousKeyView(nil)
        XCTAssertTrue(window.firstResponder === tables[tables.count - 1])
        XCTAssertTrue(isVisible(tables[tables.count - 1]), "⇧Tab 回到最後一個區段時捲進可視範圍")
    }

    private func makeAllScopePane(
        changes paths: [String], hangingPath: String? = nil
    ) throws -> (NSWindow, GitChangesPane) {
        let scopeKey = "SplexGitChangesScope"
        let saved = UserDefaults.standard.object(forKey: scopeKey)
        addTeardownBlock { UserDefaults.standard.set(saved, forKey: scopeKey) }
        let pane = GitChangesPane()
        pane.setScope(.all)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        pane.view.frame = try XCTUnwrap(window.contentView).bounds
        pane.view.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(pane.view)
        window.orderFront(nil)
        addTeardownBlock { window.orderOut(nil) }
        pane.show(FakeChangeSource(
            changes: paths.map { GitFileChange(status: .modified, path: $0, oldPath: nil) }, hangingPath: hangingPath))
        return (window, pane)
    }

    /// 等 `count` 個區段的 diff 載入，回傳它們的表格（由上到下）。
    private func loadedSectionTables(in pane: GitChangesPane, count: Int) throws -> [NSTableView] {
        let tables: () -> [NSTableView] = {
            self.descendants(of: GitDiffView.self, in: pane.view)
                .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.rows.isEmpty }
                .map(\.tableView)
                .sorted {
                    $0.convert($0.bounds.origin, to: $0.window?.contentView).y
                        > $1.convert($1.bounds.origin, to: $1.window?.contentView).y
                }
        }
        waitUntil("\(count) 個區段的 diff 載入") { tables().count == count }
        return tables()
    }

    // MARK: - 輔助

    /// 變更分頁不綁 commit：任何一組變更都能顯示檔案樹與逐檔 diff，沒有變更時顯示來源自己的說明。
    func testChangesPaneShowsAnyChangeSource() throws {
        let pane = GitChangesPane()
        pane.setScope(.singleFile)
        pane.show(FakeChangeSource(changes: [
            GitFileChange(status: .modified, path: "a.txt", oldPath: nil),
            GitFileChange(status: .modified, path: "b.txt", oldPath: nil),
        ]))
        let outline = try XCTUnwrap(descendants(of: NSOutlineView.self, in: pane.view).first)
        XCTAssertEqual(outline.numberOfRows, 2)
        let diffTable = try XCTUnwrap(descendants(of: GitDiffView.self, in: pane.view).first
            .flatMap { descendants(of: NSTableView.self, in: $0).first })
        waitUntil("第一個檔案的 diff 載入") { diffTable.numberOfRows == 1 }

        let empty = FakeChangeSource(changes: [])
        pane.show(empty)
        XCTAssertEqual(outline.numberOfRows, 0)
        let messages = descendants(of: NSTextField.self, in: pane.view)
            .filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
        XCTAssertTrue(messages.contains(empty.emptyMessage), "\(messages)")
    }

    private func gitHistory(in window: NSWindow) throws -> GitHistoryViewController {
        func find(_ controller: NSViewController?) -> GitHistoryViewController? {
            guard let controller else { return nil }
            if let history = controller as? GitHistoryViewController { return history }
            return controller.children.lazy.compactMap(find).first
        }
        return try XCTUnwrap(find(window.contentViewController))
    }

    private func visibleButtons(in window: NSWindow) -> [NSButton] {
        descendants(of: NSButton.self, in: window.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }
    }

    private func commitTable(in window: NSWindow) throws -> NSTableView {
        try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Commit 清單" })
    }

    /// 「變更」分頁的範圍記在 UserDefaults（測試與 Debug App 共用），需要特定範圍的測試要先切好。
    private func selectScope(_ scope: GitChangesPane.Scope, in window: NSWindow) throws {
        let button = try XCTUnwrap(descendants(of: NSButton.self, in: window.contentView)
            .first { $0.identifier?.rawValue == "changesScope.\(scope.rawValue)" })
        button.performClick(nil)
    }

    private func menuItem(_ action: Selector) -> NSMenuItem {
        NSMenuItem(title: "", action: action, keyEquivalent: "")
    }

    private func gitHistoryItem(in window: NSWindow) -> NSToolbarItem? {
        window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.gitHistoryToolbarItem }
    }

    private func visibleTexts(in window: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: window.contentView)
            .filter { !$0.isHiddenOrHasHiddenAncestor }
            .map(\.stringValue)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

/// 固定內容的 repo：`/work/plain` 不是 repo，其他目錄有兩個 commit。
private struct FakeGitRepository: GitRepository {
    let directory: String

    private static let commits = [
        GitCommit(sha: String(repeating: "b", count: 40), parents: [String(repeating: "a", count: 40)],
                  authorName: "W", authorEmail: "w@x", authorDate: Date(timeIntervalSince1970: 1_760_000_000),
                  decorations: [GitDecoration(name: "main", kind: .localBranch, isHead: true)],
                  subject: "Feat: 第二個"),
        GitCommit(sha: String(repeating: "a", count: 40), parents: [],
                  authorName: "W", authorEmail: "w@x", authorDate: Date(timeIntervalSince1970: 1_759_000_000),
                  decorations: [GitDecoration(name: "origin/main", kind: .remoteBranch, isHead: false)],
                  subject: "Feat: 第一個"),
    ]

    private func requireRepository() throws {
        if directory == "/work/plain" { throw GitError.notARepository }
    }

    func refs() async throws -> GitRefs {
        try requireRepository()
        return GitRefs(topLevel: directory, head: .branch("main"), branches: [
            GitBranch(refName: "refs/heads/main", kind: .local),
            GitBranch(refName: "refs/heads/feature/cards", kind: .local),
            GitBranch(refName: "refs/remotes/origin/main", kind: .remote),
        ])
    }

    func fetch() async throws {
        try requireRepository()
    }

    /// HEAD 與 main 有兩個 commit；其他分支（feature/cards、origin/main）只有第一個。
    func log(ref: String, skip: Int, limit: Int) async throws -> [GitCommit] {
        try requireRepository()
        let commits = ["HEAD", "refs/heads/main"].contains(ref) ? Self.commits : Array(Self.commits.suffix(1))
        return Array(commits.dropFirst(skip).prefix(limit))
    }

    func commits(matching abbreviatedSHA: String) async throws -> [GitCommitMatch] {
        []
    }

    func commitDetail(sha: String) async throws -> GitCommitDetail {
        let commit = try XCTUnwrap(Self.commits.first { $0.sha == sha })
        return GitCommitDetail(
            commit: commit, message: "\(commit.subject)\n\n1. 第一點",
            changes: [GitFileChange(status: .modified, path: "c.txt", oldPath: nil)])
    }

    func diff(of change: GitFileChange, in commit: GitCommit) async throws -> GitDiff {
        GitDiff(lines: [GitDiffLine(kind: .addition, text: "+y")], isBinary: false, isTruncated: false)
    }

    func tree(sha: String, directory: String) async throws -> [GitTreeEntry] {
        [GitTreeEntry(kind: .file, path: "c.txt")]
    }

    func fileContent(sha: String, path: String) async throws -> GitFileContent {
        .text("a\ny\n")
    }
}

/// 不屬於任何 commit 的一組變更；每個檔案的 diff 都是一行新增。
private struct FakeChangeSource: GitChangeSource {
    let changes: [GitFileChange]
    /// 這個路徑的 diff 永遠讀取中（模擬還沒載完的區段）。
    var hangingPath: String?
    var emptyMessage: String { "沒有任何修改。" }

    func diff(of change: GitFileChange) async throws -> GitDiff {
        if change.path == hangingPath { try await Task.sleep(nanoseconds: 600_000_000_000) }
        return GitDiff(lines: [GitDiffLine(kind: .addition, text: "+\(change.path)")], isBinary: false, isTruncated: false)
    }
}

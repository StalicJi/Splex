import AppKit
import XCTest
@testable import Splex

/// 主選單的快捷鍵：「尋找」子選單、Git 歷史改鍵，以及全選單沒有重複的快捷鍵。
@MainActor
final class MainMenuShortcutTests: XCTestCase {
    private typealias Shortcut = (title: String, key: String, modifiers: NSEvent.ModifierFlags, action: Selector?)

    private func submenu(_ title: String, in menu: NSMenu) throws -> NSMenu {
        try XCTUnwrap(menu.items.first { $0.title == title }?.submenu, "找不到子選單「\(title)」")
    }

    private func shortcuts(of menu: NSMenu) -> [Shortcut] {
        menu.items.map { ($0.title, $0.keyEquivalent, $0.keyEquivalentModifierMask, $0.action) }
    }

    func testFindSubmenuItems() throws {
        let editMenu = try submenu("編輯", in: MainMenu.make())
        let findMenu = try submenu("尋找", in: editMenu)
        let entries = shortcuts(of: findMenu)

        let expected: [Shortcut] = [
            ("尋找…", "f", [.command], #selector(GhosttyTerminalContainerView.startSearch(_:))),
            ("尋找下一個", "g", [.command], #selector(GhosttyTerminalContainerView.findNext(_:))),
            ("尋找上一個", "g", [.command, .shift], #selector(GhosttyTerminalContainerView.findPrevious(_:))),
            ("使用所選範圍尋找", "e", [.command], #selector(GhosttyTerminalContainerView.searchSelection(_:))),
        ]
        XCTAssertEqual(entries.count, expected.count)
        for (actual, wanted) in zip(entries, expected) {
            XCTAssertEqual(actual.title, wanted.title)
            XCTAssertEqual(actual.key, wanted.key, wanted.title)
            XCTAssertEqual(actual.modifiers, wanted.modifiers, wanted.title)
            XCTAssertEqual(actual.action, wanted.action, wanted.title)
        }
    }

    func testFindSubmenuFollowsSeparatorAfterSelectAll() throws {
        let editMenu = try submenu("編輯", in: MainMenu.make())
        let selectAllIndex = try XCTUnwrap(editMenu.items.firstIndex { $0.title == "全選" })
        XCTAssertTrue(editMenu.items[selectAllIndex + 1].isSeparatorItem)
        XCTAssertEqual(editMenu.items[selectAllIndex + 2].title, "尋找")
    }

    func testGitHistoryUsesOptionCommandG() throws {
        let viewMenu = try submenu("顯示方式", in: MainMenu.make())
        let item = try XCTUnwrap(viewMenu.items.first { $0.title == "Git 歷史" })
        XCTAssertEqual(item.keyEquivalent, "g")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .option])
    }

    /// spec 4.1：「顯示方式」在「Git 歷史」下面的「我的單」子選單；改名後快捷鍵不變。
    func testGitLabSubmenu() throws {
        let viewMenu = try submenu("顯示方式", in: MainMenu.make())
        let gitHistoryIndex = try XCTUnwrap(viewMenu.items.firstIndex { $0.title == "Git 歷史" })
        let gitLabItem = viewMenu.items[gitHistoryIndex + 1]
        XCTAssertEqual(gitLabItem.title, "我的單")
        let entries = shortcuts(of: try XCTUnwrap(gitLabItem.submenu))

        let expected: [Shortcut] = [
            ("顯示或隱藏我的單", "g", [.command, .control], #selector(MainWindowController.toggleGitLab(_:))),
            ("有未讀的專案…", "", [.command], #selector(MainWindowController.showIssueProjectsMenu(_:))),
            ("重新整理", "r", [.command], #selector(MainWindowController.refreshGitLab(_:))),
            ("開任務…", "", [.command], #selector(MainWindowController.openIssueTask(_:))),
            ("交給 Bot…", "", [.command], #selector(MainWindowController.showIssueBotMenu(_:))),
            ("前往最近的交辦", "", [.command], #selector(MainWindowController.goToLatestIssueHandoff(_:))),
            ("在瀏覽器開啟", "\r", [.command], #selector(MainWindowController.openGitLabItemInBrowser(_:))),
            ("拷貝連結", "", [.command], #selector(MainWindowController.copyGitLabLink(_:))),
            ("拷貝成 prompt", "c", [.command, .option], #selector(MainWindowController.copyGitLabPrompt(_:))),
            ("新增留言…", "", [.command], #selector(MainWindowController.addIssueComment(_:))),
            ("套用 AI 草稿", "", [.command], #selector(MainWindowController.adoptIssueSuggestion(_:))),
            ("全部標為已讀", "", [.command], #selector(MainWindowController.markAllIssuesSeen(_:))),
            ("顯示已關閉的單", "", [.command], #selector(MainWindowController.toggleClosedIssues(_:))),
            ("", "", [], nil),
            ("全部", "", [.command], #selector(MainWindowController.selectIssueListFilter(_:))),
            ("指派給我", "", [.command], #selector(MainWindowController.selectIssueListFilter(_:))),
            ("與我有關", "", [.command], #selector(MainWindowController.selectIssueListFilter(_:))),
        ]
        XCTAssertEqual(entries.count, expected.count)
        for (actual, wanted) in zip(entries, expected) {
            XCTAssertEqual(actual.title, wanted.title)
            XCTAssertEqual(actual.key, wanted.key, wanted.title)
            if !wanted.key.isEmpty {
                XCTAssertEqual(actual.modifiers, wanted.modifiers, wanted.title)
            }
            XCTAssertEqual(actual.action, wanted.action, wanted.title)
        }
    }

    func testWorkspaceMenuHasAttentionEntries() throws {
        let workspaceMenu = try submenu("Workspace", in: MainMenu.make())
        let jump = try XCTUnwrap(workspaceMenu.items.first { $0.title == "跳到下一個需要注意的終端機" })
        XCTAssertEqual(jump.keyEquivalent, "u")
        XCTAssertEqual(jump.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(jump.action, #selector(MainWindowController.jumpToAttention(_:)))
        let list = try XCTUnwrap(workspaceMenu.items.first { $0.title == "顯示需要注意清單" })
        XCTAssertEqual(list.keyEquivalent, "u")
        XCTAssertEqual(list.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(list.action, #selector(MainWindowController.showAttentionMenu(_:)))
    }

    func testWorkspaceMenuHasToggleGroupItem() throws {
        let workspaceMenu = try submenu("Workspace", in: MainMenu.make())
        let item = try XCTUnwrap(workspaceMenu.items.first { $0.title == "展開／收合目前的群組" })
        XCTAssertEqual(item.action, #selector(MainWindowController.toggleSelectedGroup(_:)))

        let engine = FakeTerminalEngine()
        let project = ProjectModel(id: ProjectID(), name: "l1-ems", rootDirectory: "/a/l1-ems")
        var document = WorkspaceDocument()
        document.projects = [project]
        let manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        let alone = try manager.createWorkspace(name: "獨立", workingDirectory: "/a/alone", linkToProject: false)
        let first = try manager.createWorkspace(
            name: "甲", workingDirectory: "/a/l1-ems", linkToProject: false, projectID: project.id)
        _ = try manager.createWorkspace(
            name: "乙", workingDirectory: "/a/l1-ems", linkToProject: false, projectID: project.id)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        defer { controller.window?.orderOut(nil) }

        manager.selectWorkspace(alone)
        XCTAssertFalse(controller.validateMenuItem(item), "選取的 Workspace 不在群組內時停用")

        manager.selectWorkspace(first)
        XCTAssertTrue(controller.validateMenuItem(item))

        controller.toggleSelectedGroup(nil)
        XCTAssertTrue(manager.isGroupCollapsed(project.id))
        controller.toggleSelectedGroup(nil)
        XCTAssertFalse(manager.isGroupCollapsed(project.id))
    }

    func testWorkspaceMenuTogglesSelectedSingleMemberGroup() throws {
        let workspaceMenu = try submenu("Workspace", in: MainMenu.make())
        let item = try XCTUnwrap(workspaceMenu.items.first { $0.title == "展開／收合目前的群組" })
        let project = ProjectModel(id: ProjectID(), name: "P", rootDirectory: "/a/p")
        var document = WorkspaceDocument()
        document.projects = [project]
        let manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: FakeTerminalEngine()), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        let member = try manager.createWorkspace(
            name: "W", workingDirectory: project.rootDirectory, linkToProject: false, projectID: project.id)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        defer { controller.window?.orderOut(nil) }

        XCTAssertTrue(controller.validateMenuItem(item))
        controller.toggleSelectedGroup(item)
        XCTAssertTrue(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(manager.selectedWorkspace?.id, member)
        XCTAssertTrue(controller.validateMenuItem(item))
        controller.toggleSelectedGroup(item)
        XCTAssertFalse(manager.isGroupCollapsed(project.id))
        XCTAssertEqual(manager.selectedWorkspace?.id, member)
    }

    func testTaskMenuItems() throws {
        let mainMenu = MainMenu.make()
        let titles = mainMenu.items.map(\.title)
        let taskIndex = try XCTUnwrap(titles.firstIndex(of: "任務"))
        XCTAssertEqual(titles[taskIndex - 1], "Workspace")
        XCTAssertEqual(titles[taskIndex + 1], "編輯")

        let taskMenu = try submenu("任務", in: mainMenu)
        let entries = taskMenu.items.filter { !$0.isSeparatorItem }.map {
            ($0.title, $0.keyEquivalent, $0.keyEquivalentModifierMask, $0.action)
        }
        let expected: [Shortcut] = [
            ("新任務…", "n", [.command, .shift], #selector(MainWindowController.newTask(_:))),
            ("審閱變更", "r", [.command, .option], #selector(MainWindowController.toggleReview(_:))),
            ("貼上審閱意見", "", [.command], #selector(MainWindowController.pasteReviewFeedback(_:))),
            ("執行檢查", "k", [.command, .option], #selector(MainWindowController.toggleTaskCheck(_:))),
            ("編輯檢查…", "", [.command], #selector(MainWindowController.editTaskChecks(_:))),
            ("Worktree 初始化…", "", [.command], #selector(MainWindowController.editWorktreeSetup(_:))),
            ("合併…", "m", [.command, .shift], #selector(MainWindowController.mergeSelectedTask(_:))),
            ("重試清理", "", [.command], #selector(MainWindowController.retrySelectedTaskCleanup(_:))),
            ("丟棄任務…", "", [.command], #selector(MainWindowController.discardSelectedTask(_:))),
            ("只移除紀錄…", "", [.command], #selector(MainWindowController.forgetSelectedTask(_:))),
        ]
        XCTAssertEqual(entries.map(\.0), expected.map(\.title))
        for (actual, wanted) in zip(entries, expected) {
            XCTAssertEqual(actual.1, wanted.key, wanted.title)
            if !wanted.key.isEmpty { XCTAssertEqual(actual.2, wanted.modifiers, wanted.title) }
            XCTAssertEqual(actual.3, wanted.action, wanted.title)
        }

        let workspaceMenu = try submenu("Workspace", in: mainMenu)
        XCTAssertFalse(workspaceMenu.items.contains { $0.action == #selector(MainWindowController.newTask(_:)) })
    }

    /// ⌥⌘B 已是 Git 歷史「收合／展開日誌欄」按鈕的快捷鍵，簡報改用 ⌃⌘B（與 Inspector 的 ⌃⌘I 同一組修飾鍵）。
    func testCheckAndBriefShortcuts() throws {
        let check = try XCTUnwrap(Self.shortcut("k", [.option, .command]), "⌥⌘K")
        XCTAssertEqual(check.action, #selector(MainWindowController.toggleTaskCheck(_:)))
        let brief = try XCTUnwrap(Self.shortcut("b", [.control, .command]), "⌃⌘B")
        XCTAssertEqual(brief.action, #selector(MainWindowController.toggleTaskBrief(_:)))
        XCTAssertEqual(brief.title, "顯示／隱藏簡報")
        XCTAssertNil(Self.shortcut("b", [.option, .command]), "⌥⌘B 留給 Git 歷史")
    }

    func testOptionCommandSIsFreeAndAssigned() throws {
        let terminalMenu = try submenu("終端機", in: MainMenu.make())
        let owners = terminalMenu.items.filter {
            $0.keyEquivalent == "s" && $0.keyEquivalentModifierMask == [.command, .option]
        }
        XCTAssertEqual(owners.map(\.title), ["選擇 SSH 連線…"])
        XCTAssertEqual(owners.first?.action, #selector(MainWindowController.presentSSHMenu(_:)))
        let others = MainMenu.make().items.compactMap(\.submenu).filter { $0.title != "終端機" }.flatMap(\.items).filter {
            $0.keyEquivalent == "s" && $0.keyEquivalentModifierMask == [.command, .option]
        }
        XCTAssertTrue(others.isEmpty, "其他選單不能用 ⌥⌘S：\(others.map(\.title))")
    }

    func testTerminalMenuHasSSHSubmenu() throws {
        let terminalMenu = try submenu("終端機", in: MainMenu.make())
        XCTAssertNotNil(terminalMenu.items.first { $0.title == "SSH 連線" }?.submenu)
    }

    func testHelpMenuHasSingleLegendItem() throws {
        let mainMenu = MainMenu.make()
        let helpItem = try XCTUnwrap(mainMenu.items.last)
        let helpMenu = try XCTUnwrap(helpItem.submenu)
        XCTAssertEqual(helpMenu.title, "說明")
        XCTAssertEqual(helpMenu.items.map(\.title), ["狀態與數字說明…"])
        XCTAssertEqual(helpMenu.items.first?.action, #selector(MainWindowController.showStatusLegend(_:)))
    }

    func testInstallHandsWindowAndHelpMenusToApplication() throws {
        installMainMenuRestoringAppState()

        let mainMenu = try XCTUnwrap(NSApp.mainMenu)
        XCTAssertTrue(NSApp.windowsMenu === (try submenu("視窗", in: mainMenu)))
        XCTAssertTrue(NSApp.helpMenu === (try submenu("說明", in: mainMenu)))
    }

    /// 測試裡到處都呼叫 `make()`；它若改寫 App 的全域選單，會影響後面的測試。
    func testMakeLeavesApplicationMenusAlone() {
        let savedWindowsMenu = NSApp.windowsMenu
        let savedHelpMenu = NSApp.helpMenu
        // 先放一組跟 `make()` 無關的選單；AppKit 不一定接受設定的視窗選單，所以以設定後實際讀到的為準。
        NSApp.windowsMenu = NSMenu(title: "測試前的視窗選單")
        NSApp.helpMenu = NSMenu(title: "測試前的說明選單")
        let windowsMenuBefore = NSApp.windowsMenu
        let helpMenuBefore = NSApp.helpMenu
        defer {
            NSApp.windowsMenu = savedWindowsMenu
            NSApp.helpMenu = savedHelpMenu
        }

        _ = MainMenu.make()

        XCTAssertTrue(NSApp.windowsMenu === windowsMenuBefore)
        XCTAssertTrue(NSApp.helpMenu === helpMenuBefore)
    }

    func testMainMenuHasNoDuplicateShortcuts() {
        let relevantModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        var titlesByShortcut: [String: [String]] = [:]

        func collect(_ menu: NSMenu) {
            for item in menu.items where !item.isSeparatorItem {
                if let submenu = item.submenu { collect(submenu) }
                guard !item.keyEquivalent.isEmpty else { continue }
                var modifiers = item.keyEquivalentModifierMask.intersection(relevantModifiers)
                // 大寫字母代表按著 Shift，與明寫 .shift 的項目視為同一組合。
                if item.keyEquivalent != item.keyEquivalent.lowercased() { modifiers.insert(.shift) }
                let signature = "\(item.keyEquivalent.lowercased())|\(modifiers.rawValue)"
                titlesByShortcut[signature, default: []].append(item.title)
            }
        }
        collect(MainMenu.make())

        let duplicates = titlesByShortcut.values.filter { $0.count > 1 }
        XCTAssertTrue(duplicates.isEmpty, "快捷鍵重複的項目：\(duplicates)")
    }

    // MARK: - 既有快捷鍵

    /// 遞迴找出 `MainMenu.make()` 裡鍵位與修飾鍵都相符的第一個項目。
    static func shortcut(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> NSMenuItem? {
        shortcut(key, modifiers, in: MainMenu.make())
    }

    private static func shortcut(_ key: String, _ modifiers: NSEvent.ModifierFlags, in menu: NSMenu) -> NSMenuItem? {
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        for item in menu.items {
            if item.keyEquivalent == key, item.keyEquivalentModifierMask.intersection(relevant) == modifiers {
                return item
            }
            if let submenu = item.submenu, let found = shortcut(key, modifiers, in: submenu) { return found }
        }
        return nil
    }

    private static func arrowKey(_ code: Int) -> String { String(Character(UnicodeScalar(code)!)) }

    func testExistingShortcutsArePreserved() throws {
        let cmd: NSEvent.ModifierFlags = .command
        let up = Self.arrowKey(NSUpArrowFunctionKey), down = Self.arrowKey(NSDownArrowFunctionKey)
        let left = Self.arrowKey(NSLeftArrowFunctionKey), right = Self.arrowKey(NSRightArrowFunctionKey)
        let expected: [(key: String, modifiers: NSEvent.ModifierFlags, action: Selector)] = [
            ("n", cmd, #selector(MainWindowController.newWorkspace(_:))),
            ("n", [.shift, .command], #selector(MainWindowController.newTask(_:))),
            ("[", [.control, .command], #selector(MainWindowController.selectPreviousWorkspace(_:))),
            ("]", [.control, .command], #selector(MainWindowController.selectNextWorkspace(_:))),
            ("l", [.shift, .command], #selector(MainWindowController.focusWorkspaceList(_:))),
            ("r", [.shift, .command], #selector(MainWindowController.renameWorkspace(_:))),
            ("i", cmd, #selector(MainWindowController.editWorkspaceSettings(_:))),
            ("w", [.shift, .command], #selector(MainWindowController.closeWorkspace(_:))),
            ("o", [.shift, .command], #selector(MainWindowController.openFromProject(_:))),
            ("o", [.option, .command], #selector(MainWindowController.openFromWorktree(_:))),
            ("t", cmd, #selector(MainWindowController.newTab(_:))),
            ("[", [.shift, .command], #selector(MainWindowController.selectPreviousTab(_:))),
            ("]", [.shift, .command], #selector(MainWindowController.selectNextTab(_:))),
            ("w", [.option, .command], #selector(MainWindowController.closeTab(_:))),
            ("d", cmd, #selector(MainWindowController.splitRight(_:))),
            ("d", [.shift, .command], #selector(MainWindowController.splitDown(_:))),
            ("[", cmd, #selector(MainWindowController.focusPreviousPane(_:))),
            ("]", cmd, #selector(MainWindowController.focusNextPane(_:))),
            (up, [.option, .command], #selector(MainWindowController.focusPaneInDirection(_:))),
            (down, [.option, .command], #selector(MainWindowController.focusPaneInDirection(_:))),
            (left, [.option, .command], #selector(MainWindowController.focusPaneInDirection(_:))),
            (right, [.option, .command], #selector(MainWindowController.focusPaneInDirection(_:))),
            (up, [.control, .command], #selector(MainWindowController.resizePane(_:))),
            (down, [.control, .command], #selector(MainWindowController.resizePane(_:))),
            (left, [.control, .command], #selector(MainWindowController.resizePane(_:))),
            (right, [.control, .command], #selector(MainWindowController.resizePane(_:))),
            ("=", [.control, .command], #selector(MainWindowController.equalizePanes(_:))),
            ("\r", [.shift, .command], #selector(MainWindowController.togglePaneZoom(_:))),
            ("w", cmd, #selector(MainWindowController.closePane(_:))),
            ("f", cmd, #selector(GhosttyTerminalContainerView.startSearch(_:))),
            ("g", cmd, #selector(GhosttyTerminalContainerView.findNext(_:))),
            ("g", [.shift, .command], #selector(GhosttyTerminalContainerView.findPrevious(_:))),
            ("e", cmd, #selector(GhosttyTerminalContainerView.searchSelection(_:))),
            ("b", cmd, #selector(NSSplitViewController.toggleSidebar(_:))),
            ("i", [.control, .command], #selector(MainWindowController.toggleInspectorPanel(_:))),
            ("g", [.option, .command], #selector(MainWindowController.toggleGitHistory(_:))),
            ("f", [.option, .command], #selector(MainWindowController.toggleFocusMode(_:))),
            (",", cmd, #selector(MainWindowController.showSettings(_:))),
            ("q", cmd, #selector(NSApplication.terminate(_:))),
        ]
        for entry in expected {
            let item = try XCTUnwrap(Self.shortcut(entry.key, entry.modifiers), "找不到快捷鍵 \(entry.modifiers) \(entry.key)")
            XCTAssertEqual(item.action, entry.action, "\(item.title) 的 action")
        }

        // 方向鍵項目的 tag 是 PaneDirection 的索引
        let arrows: [(String, PaneDirection)] = [(up, .up), (down, .down), (left, .left), (right, .right)]
        for (key, direction) in arrows {
            let expectedTag = try XCTUnwrap(PaneDirection.allCases.firstIndex(of: direction))
            XCTAssertEqual(Self.shortcut(key, [.option, .command])?.tag, expectedTag)
            XCTAssertEqual(Self.shortcut(key, [.control, .command])?.tag, expectedTag)
        }

        for number in 1...9 {
            let workspaceItem = try XCTUnwrap(Self.shortcut("\(number)", cmd), "⌘\(number)")
            XCTAssertEqual(workspaceItem.action, #selector(MainWindowController.selectWorkspaceByNumber(_:)))
            XCTAssertEqual(workspaceItem.tag, number)
            let tabItem = try XCTUnwrap(Self.shortcut("\(number)", .control), "⌃\(number)")
            XCTAssertEqual(tabItem.action, #selector(MainWindowController.selectTabByNumber(_:)))
            XCTAssertEqual(tabItem.tag, number)
        }

        // ⇧⌘N 在「任務」選單，不在 Workspace 選單
        let taskMenu = try submenu("任務", in: MainMenu.make())
        let newTask = try XCTUnwrap(taskMenu.items.first {
            $0.keyEquivalent == "n" && $0.keyEquivalentModifierMask == [.command, .shift]
        })
        XCTAssertEqual(newTask.action, #selector(MainWindowController.newTask(_:)))
    }
}

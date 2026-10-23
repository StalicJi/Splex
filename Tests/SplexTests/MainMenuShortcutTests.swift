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

    func testHelpMenuHasSingleLegendItem() throws {
        let savedMainMenu = NSApp.mainMenu
        let savedWindowsMenu = NSApp.windowsMenu
        let savedHelpMenu = NSApp.helpMenu
        defer {
            NSApp.mainMenu = savedMainMenu
            NSApp.windowsMenu = savedWindowsMenu
            NSApp.helpMenu = savedHelpMenu
        }
        let mainMenu = MainMenu.make()
        let helpItem = try XCTUnwrap(mainMenu.items.last)
        let helpMenu = try XCTUnwrap(helpItem.submenu)
        XCTAssertEqual(helpMenu.title, "說明")
        XCTAssertTrue(NSApp.helpMenu === helpMenu)
        XCTAssertEqual(helpMenu.items.map(\.title), ["狀態與數字說明…"])
        XCTAssertEqual(helpMenu.items.first?.action, #selector(MainWindowController.showStatusLegend(_:)))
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

        // ⇧⌘N 目前在 Workspace 選單（Task 20 會搬到「任務」）
        let workspaceMenu = try submenu("Workspace", in: MainMenu.make())
        let newTask = try XCTUnwrap(workspaceMenu.items.first {
            $0.keyEquivalent == "n" && $0.keyEquivalentModifierMask == [.command, .shift]
        })
        XCTAssertEqual(newTask.action, #selector(MainWindowController.newTask(_:)))
    }
}

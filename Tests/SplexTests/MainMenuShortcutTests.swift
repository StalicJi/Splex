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
}

import AppKit
import XCTest
@testable import Splex

/// SSH 選單（spec 5.5）：內容、按住 ⌥ 的替代項、保存項目的啟用條件、空清單提示，
/// 以及不列入 `terminalActions`、刪除確認的提醒文字。使用假引擎，不啟動 Shell，也不執行真的 ssh。
@MainActor
final class SSHMenuTests: XCTestCase {
    private let workspaceID = WorkspaceID()
    private let target = NSObject()
    private let savedID = SSHConnectionID()
    private var savedEntry: SSHEntry {
        let command = SSHCommand(arguments: ["a@auto"])
        return SSHEntry(id: .saved(savedID), name: "autoserver", command: command, sessions: [])
    }
    private var unsavedEntry: SSHEntry {
        let command = SSHCommand(arguments: ["pj2603018-1"])
        return SSHEntry(id: .unsaved(command), name: "pj2603018-1", command: command, sessions: [SessionID()])
    }

    private func makeMenu(
        entries: [SSHEntry], activePaneEntry: SSHEntry? = nil, workspaceID: WorkspaceID? = nil
    ) -> NSMenu {
        let menu = NSMenu()
        SSHMenuBuilder.fill(
            menu, workspaceID: workspaceID ?? self.workspaceID, entries: entries, activePaneEntry: activePaneEntry,
            target: target)
        return menu
    }

    private func titles(_ menu: NSMenu) -> [String] {
        menu.items.filter { !$0.isAlternate }.map(\.title)
    }

    func testMenuListsEntriesThenManagementItems() {
        let menu = makeMenu(entries: [savedEntry, unsavedEntry])
        XCTAssertEqual(
            titles(menu), ["autoserver", "pj2603018-1", "", "保存目前窗格的連線", "新增 SSH 連線…", "編輯", "刪除"])
    }

    func testSelectingEntryOpensItAndHoldingOptionOffersOpenAnother() throws {
        let menu = makeMenu(entries: [savedEntry])
        let normal = menu.items[0]
        let alternate = menu.items[1]
        XCTAssertEqual(normal.action, #selector(MainWindowController.openSSHMenuItem(_:)))
        XCTAssertTrue(normal.target === target)
        XCTAssertEqual(
            normal.representedObject as? SSHMenuSelection,
            SSHMenuSelection(workspaceID: workspaceID, entryID: .saved(savedID), mode: .jumpOrOpen))

        XCTAssertTrue(alternate.isAlternate)
        XCTAssertEqual(alternate.keyEquivalentModifierMask, [.option])
        XCTAssertEqual(alternate.title, "再開一個區塊：autoserver")
        XCTAssertEqual(alternate.action, #selector(MainWindowController.openSSHMenuItem(_:)))
        XCTAssertEqual(
            alternate.representedObject as? SSHMenuSelection,
            SSHMenuSelection(workspaceID: workspaceID, entryID: .saved(savedID), mode: .openAnother))
    }

    func testSaveItemEnabledOnlyForUnsavedActivePane() throws {
        func saveItem(_ menu: NSMenu) throws -> NSMenuItem {
            try XCTUnwrap(menu.items.first { $0.title == "保存目前窗格的連線" })
        }
        let entries = [savedEntry, unsavedEntry]
        XCTAssertTrue(try saveItem(makeMenu(entries: entries, activePaneEntry: unsavedEntry)).isEnabled)
        XCTAssertFalse(try saveItem(makeMenu(entries: entries, activePaneEntry: savedEntry)).isEnabled)
        XCTAssertFalse(try saveItem(makeMenu(entries: entries, activePaneEntry: nil)).isEnabled)
    }

    func testEditAndDeleteSubmenusListSavedEntriesOnly() throws {
        let menu = makeMenu(entries: [savedEntry, unsavedEntry])
        let edit = try XCTUnwrap(menu.items.first { $0.title == "編輯" })
        let delete = try XCTUnwrap(menu.items.first { $0.title == "刪除" })
        XCTAssertEqual(edit.submenu?.items.map(\.title), ["autoserver"])
        XCTAssertEqual(edit.submenu?.items.first?.action, #selector(MainWindowController.editSSHConnection(_:)))
        XCTAssertEqual(delete.submenu?.items.map(\.title), ["autoserver"])
        XCTAssertEqual(delete.submenu?.items.first?.action, #selector(MainWindowController.deleteSSHConnection(_:)))
        XCTAssertTrue(edit.isEnabled)

        let onlyUnsaved = makeMenu(entries: [unsavedEntry])
        XCTAssertFalse(try XCTUnwrap(onlyUnsaved.items.first { $0.title == "編輯" }).isEnabled)
        XCTAssertFalse(try XCTUnwrap(onlyUnsaved.items.first { $0.title == "刪除" }).isEnabled)
    }

    func testNewConnectionItem() throws {
        let item = try XCTUnwrap(makeMenu(entries: []).items.first { $0.title == "新增 SSH 連線…" })
        XCTAssertEqual(item.action, #selector(MainWindowController.newSSHConnection(_:)))
        XCTAssertTrue(item.isEnabled)
    }

    func testEmptyListShowsDisabledHint() {
        let menu = makeMenu(entries: [])
        XCTAssertEqual(menu.items[0].title, "這個 Workspace 還沒有 SSH 連線")
        XCTAssertFalse(menu.items[0].isEnabled)
    }

    func testFillReplacesPreviousItems() {
        let menu = makeMenu(entries: [savedEntry])
        SSHMenuBuilder.fill(menu, workspaceID: workspaceID, entries: [], activePaneEntry: nil, target: target)
        XCTAssertEqual(menu.items[0].title, "這個 Workspace 還沒有 SSH 連線")
        XCTAssertEqual(menu.items.filter { $0.title == "新增 SSH 連線…" }.count, 1)
    }

    func testWithoutWorkspaceEverythingIsDisabled() {
        let menu = NSMenu()
        SSHMenuBuilder.fill(menu, workspaceID: nil, entries: [], activePaneEntry: nil, target: target)
        XCTAssertTrue(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { !$0.isEnabled })
    }

    func testSSHActionsAreNotTerminalActions() {
        let actions: [Selector] = [
            #selector(MainWindowController.presentSSHMenu(_:)), #selector(MainWindowController.openSSHMenuItem(_:)),
            #selector(MainWindowController.saveActivePaneSSH(_:)), #selector(MainWindowController.newSSHConnection(_:)),
            #selector(MainWindowController.editSSHConnection(_:)),
            #selector(MainWindowController.deleteSSHConnection(_:)),
        ]
        for action in actions {
            XCTAssertFalse(MainWindowController.terminalActions.contains(action), NSStringFromSelector(action))
        }
    }

    func testDeletionNote() {
        XCTAssertEqual(WorkspaceActions.sshDeletionNote(count: 3), "也會一併刪除 3 個 SSH 連線設定。")
        XCTAssertNil(WorkspaceActions.sshDeletionNote(count: 0))
    }
}

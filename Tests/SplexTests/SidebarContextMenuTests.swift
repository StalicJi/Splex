import AppKit
import XCTest
@testable import Splex

/// Sidebar 的 Workspace 右鍵選單：先鎖住現有項目與順序。
@MainActor
final class SidebarContextMenuTests: XCTestCase {
    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }

    func testContextMenuItems() throws {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil,
            directoryExists: { _ in true })
        let sidebar = WorkspaceSidebarViewController(manager: manager)
        sidebar.loadViewIfNeeded()

        let tableView = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)
        let menu = try XCTUnwrap(tableView.menu, "Sidebar 的列表要有右鍵選單")

        // 分隔線的標題是空字串
        XCTAssertEqual(menu.items.map(\.title),
                       ["重新命名…", "Workspace 設定…", "關閉（結束其中的終端機）", "", "刪除 Workspace…"])
        XCTAssertTrue(menu.items[3].isSeparatorItem)
    }
}

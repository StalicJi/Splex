import AppKit
import XCTest
@testable import Splex

/// Sidebar 的右鍵選單：先鎖住 Workspace 列的項目與順序，再依列的種類（spec 5.5）確認 SSH 列的選單。
@MainActor
final class SidebarContextMenuTests: XCTestCase {
    private let engine = FakeTerminalEngine()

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
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        let sidebar = WorkspaceSidebarViewController(manager: manager)
        sidebar.loadViewIfNeeded()

        let tableView = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)
        let menu = try XCTUnwrap(tableView.menu, "Sidebar 的列表要有右鍵選單")

        // 分隔線的標題是空字串
        XCTAssertEqual(menu.items.map(\.title),
                       ["重新命名…", "Workspace 設定…", "新增 SSH 連線…", "關閉（結束其中的終端機）", "", "刪除 Workspace…"])
        XCTAssertTrue(menu.items[4].isSeparatorItem)
    }

    // MARK: - SSH 列

    private struct SSHFixture {
        let manager: WorkspaceManager
        let sidebar: WorkspaceSidebarViewController
        let menu: NSMenu
        let workspaceID: WorkspaceID
        let saved: SSHConnectionID
        let manual: SSHCommand
        let session: FakeTerminalSession
    }

    private struct OpenRequest: Equatable {
        let entry: SSHEntry.ID
        let workspace: WorkspaceID
        let mode: SSHOpenMode
    }

    /// 一個 Workspace：保存的 autoserver（未連線），以及窗格裡手打的 ssh（未保存）。
    /// 列：0 部署、1 autoserver、2 dev@10.0.0.5。
    private func makeSSHFixture() throws -> SSHFixture {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        let workspaceID = try manager.createWorkspace(name: "部署", workingDirectory: "/a/部署", linkToProject: false)
        let saved = try manager.addSSHConnection(
            name: "autoserver", command: try SSHCommand.parse("autoserver").get(), to: workspaceID)
        let manual = try SSHCommand.parse("dev@10.0.0.5").get()
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.sshCommand = manual
        manager.refreshStatuses()

        let sidebar = WorkspaceSidebarViewController(manager: manager)
        sidebar.loadViewIfNeeded()
        manager.onChange = { [weak sidebar] _ in sidebar?.reload() }
        sidebar.reload()
        let tableView = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)
        XCTAssertEqual(tableView.numberOfRows, 3, "前提：Workspace 列加兩個 SSH 列")
        return SSHFixture(
            manager: manager, sidebar: sidebar, menu: try XCTUnwrap(tableView.menu), workspaceID: workspaceID,
            saved: saved, manual: manual, session: session)
    }

    func testMenuHighlightDrawsOnlyOutsideSelectionCard() throws {
        for row in 0..<4 {
            let fixture = try makeSSHFixture()
            _ = try fixture.manager.createWorkspace(name: "其他", workingDirectory: "/a/其他", linkToProject: false, select: false)
            try withMenuHighlight(in: fixture.sidebar, row: row) { table, overlay in
                let view = try XCTUnwrap(table.rowView(atRow: row, makeIfNecessary: false) as? SidebarTableRowView)
                XCTAssertEqual(view.isShowingCard, row < 3)
                XCTAssertEqual(try highlightHasInk(overlay), !view.isShowingCard, "第 \(row) 列的系統選單外框")
            }
        }
    }

    func testMenuHighlightRedrawAfterLastSSHRowDisappears() throws {
        let fixture = try makeSSHFixture()
        try withMenuHighlight(in: fixture.sidebar, row: 2) { table, overlay in
            _ = try highlightHasInk(overlay)
            fixture.session.sshCommand = nil
            fixture.manager.refreshStatuses()
            XCTAssertEqual(table.numberOfRows, 2)
            _ = try highlightHasInk(overlay)
        }
    }

    func testCollapsedGroupContainingSelectionSuppressesMenuHighlight() throws {
        let project = ProjectModel(id: ProjectID(), name: "部署", rootDirectory: "/a/部署")
        var document = WorkspaceDocument()
        document.projects = [project]
        let manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        for name in ["開發", "測試"] {
            _ = try manager.createWorkspace(name: name, workingDirectory: project.rootDirectory,
                                            linkToProject: false, projectID: project.id)
        }
        manager.setGroupCollapsed(project.id, true)
        let sidebar = WorkspaceSidebarViewController(manager: manager)
        sidebar.loadViewIfNeeded()
        sidebar.reload()
        try withMenuHighlight(in: sidebar, row: 0) { table, overlay in
            XCTAssertEqual(table.numberOfRows, 1)
            let view = try XCTUnwrap(table.rowView(atRow: 0, makeIfNecessary: false) as? SidebarTableRowView)
            XCTAssertTrue(view.isShowingCard)
            XCTAssertFalse(try highlightHasInk(overlay))
        }
    }

    private func withMenuHighlight(
        in sidebar: WorkspaceSidebarViewController, row: Int, perform: (NSTableView, NSView) throws -> Void
    ) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = sidebar.view
        sidebar.view.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)
        let setup = NSSelectorFromString("_setupContextMenuHighlightingForRow:column:")
        let method = try XCTUnwrap(class_getInstanceMethod(NSTableView.self, setup))
        typealias Setup = @convention(c) (NSTableView, Selector, Int, Int) -> Void
        let setHighlight = unsafeBitCast(method_getImplementation(method), to: Setup.self)
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        _ = table.menu(for: click)
        setHighlight(table, setup, row, 0)
        let overlay = try XCTUnwrap(table.subviews.last { NSStringFromClass(type(of: $0)) == "NSMenuHighlightView" })
        try withExtendedLifetime(window) { try perform(table, overlay) }
    }

    private func highlightHasInk(_ overlay: NSView) throws -> Bool {
        let bitmap = try XCTUnwrap(overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds))
        overlay.cacheDisplay(in: overlay.bounds, to: bitmap)
        return (0..<bitmap.pixelsHigh).contains { y in
            (0..<bitmap.pixelsWide).contains { x in
                (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
            }
        }
    }

    private func titles(_ fixture: SSHFixture, row: Int) -> [String] {
        fixture.sidebar.prepareContextMenu(fixture.menu, forRow: row)
        return fixture.menu.items.map(\.title)
    }

    private func perform(_ title: String, row: Int, in fixture: SSHFixture) throws {
        fixture.sidebar.prepareContextMenu(fixture.menu, forRow: row)
        let item = try XCTUnwrap(fixture.menu.items.first { $0.title == title }, "第 \(row) 列沒有「\(title)」")
        NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
    }

    func testContextMenuBySSHRowKind() throws {
        let fixture = try makeSSHFixture()

        XCTAssertEqual(titles(fixture, row: 1), ["連線", "再開一個區塊", "編輯…", "刪除"])
        XCTAssertEqual(titles(fixture, row: 2), ["保存", "再開一個區塊"])
        XCTAssertEqual(titles(fixture, row: 0).first, "重新命名…", "Workspace 列換回既有項目")
        for item in fixture.menu.items where !item.isSeparatorItem {
            XCTAssertTrue(item.target === fixture.sidebar, item.title)
        }
    }

    func testSSHMenuItemsActOnTheirEntry() throws {
        let fixture = try makeSSHFixture()
        var requests: [OpenRequest] = []
        fixture.sidebar.onOpenSSH = { requests.append(OpenRequest(entry: $0, workspace: $1, mode: $2)) }

        try perform("連線", row: 1, in: fixture)
        try perform("再開一個區塊", row: 1, in: fixture)
        try perform("再開一個區塊", row: 2, in: fixture)

        XCTAssertEqual(requests, [
            OpenRequest(entry: .saved(fixture.saved), workspace: fixture.workspaceID, mode: .jumpOrOpen),
            OpenRequest(entry: .saved(fixture.saved), workspace: fixture.workspaceID, mode: .openAnother),
            OpenRequest(entry: .unsaved(fixture.manual), workspace: fixture.workspaceID, mode: .openAnother),
        ])

        try perform("保存", row: 2, in: fixture)
        XCTAssertEqual(fixture.manager.sshConnections(in: fixture.workspaceID).map(\.command).last, fixture.manual)

        try perform("刪除", row: 1, in: fixture)
        XCTAssertEqual(fixture.manager.sshConnections(in: fixture.workspaceID).map(\.name), ["dev@10.0.0.5"])
        XCTAssertFalse(fixture.session.isClosed, "刪除只移除清單項目，不中斷連線")
    }

    func testWorkspaceMenuAddsNewSSHConnection() throws {
        let fixture = try makeSSHFixture()

        XCTAssertEqual(
            titles(fixture, row: 0),
            ["重新命名…", "Workspace 設定…", "新增 SSH 連線…", "關閉（結束其中的終端機）", "", "刪除 Workspace…"])
        let item = try XCTUnwrap(fixture.menu.items.first { $0.title == "新增 SSH 連線…" })
        XCTAssertTrue(item.target === fixture.sidebar)
        XCTAssertTrue(fixture.sidebar.responds(to: try XCTUnwrap(item.action)))
    }
}

import AppKit
import XCTest
@testable import Splex

/// Sidebar 第一行的狀態計數：狀態欄位只顯示最優先的 WAIT，計數補上幾個在等、幾個在跑。
/// 使用假引擎，不啟動 Shell。
@MainActor
final class SidebarStatusTallyTests: XCTestCase {
    private let engine = FakeTerminalEngine()
    private var window: NSWindow?
    private var manager: WorkspaceManager!
    private var table: NSTableView!

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
        try await super.tearDown()
    }

    /// 0 PJ2603017-茂林案（3 個終端機：2 個在等、1 個在跑）、1 splex（1 個在跑，被選取）。
    private func makeSidebar(width: CGFloat = 300) throws {
        manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        let busy = try manager.createWorkspace(name: "PJ2603017-茂林案", workingDirectory: "/a/busy", linkToProject: false)
        manager.newTab(in: busy)
        manager.newTab(in: busy)
        let busySessions = engine.createdSessions
        let solo = try manager.createWorkspace(name: "splex", workingDirectory: "/a/solo", linkToProject: false)
        manager.selectWorkspace(solo)

        let sidebar = WorkspaceSidebarViewController(manager: manager)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = sidebar
        window.setContentSize(NSSize(width: width, height: 600))
        self.window = window
        table = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)
        manager.onChange = { [weak sidebar] _ in sidebar?.reload() }

        XCTAssertEqual(busySessions.count, 3)
        for session in busySessions.prefix(2) {
            session.simulateAttention(.notification(title: "Claude Code", body: "等待你的回覆"))
        }
        sidebar.reload()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func testRowShowsWaitingAndRunningCountsBesideTheWaitBadge() throws {
        try makeSidebar()
        let cell = try cell(row: 0)

        XCTAssertEqual(try XCTUnwrap(descendants(of: StatusBadge.self, in: cell).first).status, .waiting, "狀態欄位不變")
        let tally = try XCTUnwrap(descendants(of: StatusTallyView.self, in: cell).first)
        XCTAssertFalse(tally.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(tally.displayedItems, [.init(status: .waiting, count: 2), .init(status: .running, count: 1)])
        XCTAssertEqual(visibleTexts(in: tally), ["2", "1"])
        XCTAssertEqual(tally.toolTip, "2 個輪到你、1 個執行中")
        XCTAssertTrue(cell.accessibilityLabel()?.contains("2 個輪到你、1 個執行中") == true,
                      "\(String(describing: cell.accessibilityLabel()))")
    }

    /// 計數在名稱右側、⌘ 編號前面。
    func testTallySitsBetweenNameAndShortcut() throws {
        try makeSidebar()
        let cell = try cell(row: 0)
        let tally = try XCTUnwrap(descendants(of: StatusTallyView.self, in: cell).first)
        let name = try label("PJ2603017-茂林案", in: cell)
        let shortcut = try label("⌘1", in: cell)

        XCTAssertLessThanOrEqual(frame(of: name, in: cell).maxX, frame(of: tally, in: cell).minX)
        XCTAssertLessThanOrEqual(frame(of: tally, in: cell).maxX, frame(of: shortcut, in: cell).minX)
    }

    func testSingleRunningTerminalShowsNoTally() throws {
        try makeSidebar()
        let cell = try cell(row: 1)

        let tally = descendants(of: StatusTallyView.self, in: cell).first
        XCTAssertTrue(tally?.isHiddenOrHasHiddenAncestor ?? true, "只有一個在跑，RUN 狀態欄位已經說清楚")
        XCTAssertFalse(cell.accessibilityLabel()?.contains("執行中、") == true)
    }

    /// Sidebar 最窄 220pt：名稱留不到 80pt 時計數先收起來，狀態欄位仍是 WAIT；朗讀照樣念出計數。
    func testNarrowSidebarDropsTallyBeforeSqueezingName() throws {
        try makeSidebar(width: 220)
        let cell = try cell(row: 0)
        cell.layoutSubtreeIfNeeded()

        let tally = try XCTUnwrap(descendants(of: StatusTallyView.self, in: cell).first)
        XCTAssertTrue(tally.isCrowded)
        XCTAssertTrue(tally.isHiddenOrHasHiddenAncestor)
        let name = try label("PJ2603017-茂林案", in: cell)
        XCTAssertGreaterThanOrEqual(
            name.alignmentRect(forFrame: name.frame).width + 0.5, min(name.intrinsicContentSize.width, StatusTallyView.minimumNameWidth),
            "名稱沒有被計數擠掉")
        XCTAssertTrue(cell.accessibilityLabel()?.contains("2 個輪到你、1 個執行中") == true)

        window?.setContentSize(NSSize(width: 300, height: 600))
        window?.contentView?.layoutSubtreeIfNeeded()
        cell.layoutSubtreeIfNeeded()
        XCTAssertFalse(tally.isHiddenOrHasHiddenAncestor, "Sidebar 拉寬後計數回來")
    }

    // MARK: - 收合的群組列

    /// 0 Supervisor（被選取）、1 l1-ems 群組列：茂林案 2 個在等＋1 個在跑、苗栗案 2 個在跑。
    private func makeGroupedSidebar(collapsed: Bool) throws -> ProjectID {
        let project = ProjectModel(id: ProjectID(), name: "l1-ems", rootDirectory: "/a/l1-ems")
        var document = WorkspaceDocument()
        document.projects = [project]
        manager = WorkspaceManager(
            document: document, sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true }, locateConversation: { _ in nil })
        let supervisor = try manager.createWorkspace(name: "Supervisor", workingDirectory: "/a/sup", linkToProject: false)
        let mulin = try manager.createWorkspace(
            name: "茂林案", workingDirectory: "/a/l1-ems", linkToProject: false, projectID: project.id)
        manager.newTab(in: mulin)
        manager.newTab(in: mulin)
        let mulinSessions = Array(engine.createdSessions.suffix(3))
        let miaoli = try manager.createWorkspace(
            name: "苗栗案", workingDirectory: "/a/l1-ems", linkToProject: false, projectID: project.id)
        manager.newTab(in: miaoli)
        manager.selectWorkspace(supervisor)
        for session in mulinSessions.prefix(2) {
            session.simulateAttention(.notification(title: "Claude Code", body: "等待你的回覆"))
        }
        manager.setGroupCollapsed(project.id, collapsed)

        let sidebar = WorkspaceSidebarViewController(manager: manager)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = sidebar
        window.setContentSize(NSSize(width: 300, height: 600))
        self.window = window
        table = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar.view).first)
        manager.onChange = { [weak sidebar] _ in sidebar?.reload() }
        sidebar.reload()
        window.contentView?.layoutSubtreeIfNeeded()
        return project.id
    }

    /// 規則和 Workspace 列一樣，只是算的是全部成員的終端機。
    func testCollapsedGroupCountsEveryMembersTerminals() throws {
        _ = try makeGroupedSidebar(collapsed: true)
        let cell = try cell(row: 1)

        XCTAssertEqual(try XCTUnwrap(descendants(of: StatusBadge.self, in: cell).first).status, .waiting, "整組狀態不變")
        let tally = try XCTUnwrap(descendants(of: StatusTallyView.self, in: cell).first)
        XCTAssertFalse(tally.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(tally.displayedItems, [.init(status: .waiting, count: 2), .init(status: .running, count: 3)])
        XCTAssertEqual(tally.toolTip, "2 個輪到你、3 個執行中")
        XCTAssertTrue(cell.accessibilityLabel()?.contains("終端機 2 個輪到你、3 個執行中") == true,
                      "\(String(describing: cell.accessibilityLabel()))")
    }

    /// 由左到右：整組狀態、計數、成員數、chevron。
    func testGroupTallySitsBetweenBadgeAndMemberCount() throws {
        _ = try makeGroupedSidebar(collapsed: true)
        let cell = try cell(row: 1)
        let badge = try XCTUnwrap(descendants(of: StatusBadge.self, in: cell).first)
        let tally = try XCTUnwrap(descendants(of: StatusTallyView.self, in: cell).first)
        let memberCount = try label("2 個", in: cell)

        XCTAssertLessThanOrEqual(frame(of: badge, in: cell).maxX, frame(of: tally, in: cell).minX)
        XCTAssertLessThanOrEqual(frame(of: tally, in: cell).maxX, frame(of: memberCount, in: cell).minX)
    }

    /// 展開時成員各自有計數，群組列和整組狀態一樣不顯示。
    func testExpandedGroupShowsNoTally() throws {
        let projectID = try makeGroupedSidebar(collapsed: false)
        let groupCell = try cell(row: 1)
        XCTAssertTrue(descendants(of: StatusTallyView.self, in: groupCell).allSatisfy(\.isHiddenOrHasHiddenAncestor))
        XCTAssertFalse(groupCell.accessibilityLabel()?.contains("終端機") == true)

        manager.setGroupCollapsed(projectID, true)
        let tally = try XCTUnwrap(descendants(of: StatusTallyView.self, in: try cell(row: 1)).first)
        XCTAssertFalse(tally.isHiddenOrHasHiddenAncestor, "收合後出現")
    }

    // MARK: - 輔助

    private func cell(row: Int) throws -> NSView {
        try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true), "第 \(row) 列沒有 cell")
    }

    private func label(_ text: String, in view: NSView) throws -> NSTextField {
        try XCTUnwrap(descendants(of: NSTextField.self, in: view).first { $0.stringValue == text }, "找不到「\(text)」")
    }

    private func visibleTexts(in view: NSView) -> [String] {
        descendants(of: NSTextField.self, in: view)
            .filter { !$0.isHiddenOrHasHiddenAncestor && !$0.stringValue.isEmpty }.map(\.stringValue)
    }

    private func frame(of view: NSView, in container: NSView) -> NSRect {
        view.convert(view.bounds, to: container)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

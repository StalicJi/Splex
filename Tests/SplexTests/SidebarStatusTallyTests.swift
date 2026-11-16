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

    /// 0 茂林案（3 個終端機：2 個在等、1 個在跑）、1 splex（1 個在跑，被選取）。
    private func makeSidebar() throws {
        manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { _ in true })
        let busy = try manager.createWorkspace(name: "茂林案", workingDirectory: "/a/busy", linkToProject: false)
        manager.newTab(in: busy)
        manager.newTab(in: busy)
        let busySessions = engine.createdSessions
        let solo = try manager.createWorkspace(name: "splex", workingDirectory: "/a/solo", linkToProject: false)
        manager.selectWorkspace(solo)

        let sidebar = WorkspaceSidebarViewController(manager: manager)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = sidebar
        window.setContentSize(NSSize(width: 300, height: 600))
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
        let name = try label("茂林案", in: cell)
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

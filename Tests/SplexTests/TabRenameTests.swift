import AppKit
import XCTest
@testable import Splex

/// Tab 改名：自訂名稱取代自動標題、清空恢復自動標題、存檔與搬移時保留，
/// 以及選單列、右鍵選單、雙擊三個入口。使用假引擎，不啟動 Shell。
@MainActor
final class TabRenameTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    // MARK: - WorkspaceManager

    func testRenameTabTrimsNameAndKeepsSessions() throws {
        let (manager, workspaceID) = try makeWorkspace()
        let before = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab)

        manager.renameTab(before.id, in: workspaceID, to: "  前端 API  ")

        let after = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab)
        XCTAssertEqual(after.customName, "前端 API")
        XCTAssertEqual(after.id, before.id)
        XCTAssertEqual(after.paneSessions, before.paneSessions)
        XCTAssertFalse(try XCTUnwrap(engine.createdSessions.first).isClosed, "改名不影響終端機")
    }

    func testRenameTabToBlankRestoresAutomaticTitle() throws {
        let (manager, workspaceID) = try makeWorkspace()
        let tabID = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.id)
        manager.renameTab(tabID, in: workspaceID, to: "前端 API")

        manager.renameTab(tabID, in: workspaceID, to: "   ")

        XCTAssertNil(manager.workspace(workspaceID)?.selectedTab?.customName)
    }

    func testCustomNameIsSavedAndOldDocumentsWithoutItStillDecode() throws {
        let (manager, workspaceID) = try makeWorkspace()
        let tabID = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.id)
        manager.renameTab(tabID, in: workspaceID, to: "前端 API")
        let tab = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab)

        let data = try JSONEncoder().encode(tab)
        XCTAssertEqual(try JSONDecoder().decode(TerminalTabModel.self, from: data).customName, "前端 API")

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "customName")
        let oldData = try JSONSerialization.data(withJSONObject: json)
        XCTAssertNil(try JSONDecoder().decode(TerminalTabModel.self, from: oldData).customName)
    }

    func testWholeTabMovedToAnotherWorkspaceKeepsItsName() throws {
        let (manager, source) = try makeWorkspace()
        let tabID = try XCTUnwrap(manager.workspace(source)?.selectedTab?.id)
        manager.renameTab(tabID, in: source, to: "前端 API")
        let target = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)

        XCTAssertTrue(try manager.transfer(.tab(tabID), to: target))

        XCTAssertEqual(manager.workspace(target)?.tabs.first { $0.id == tabID }?.customName, "前端 API")
    }

    func testPaneDraggedOutAsNewTabHasNoName() throws {
        let (manager, workspaceID) = try makeWorkspace()
        let tab = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab)
        manager.renameTab(tab.id, in: workspaceID, to: "前端 API")
        manager.split(tab.activePaneID, placement: .right, in: workspaceID)
        let newPane = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.activePaneID)

        manager.move(.pane(newPane), to: .newTab(at: 1), in: workspaceID)

        let tabs = try XCTUnwrap(manager.workspace(workspaceID)?.tabs)
        XCTAssertEqual(tabs.count, 2)
        XCTAssertEqual(tabs.first { $0.id == tab.id }?.customName, "前端 API", "原本的 Tab 保留名稱")
        XCTAssertNil(tabs.first { $0.id != tab.id }?.customName, "拖出來的新 Tab 沒有名稱")
    }

    // MARK: - Tab 列顯示

    func testTabStripShowsCustomNameInsteadOfTerminalTitle() throws {
        let (manager, workspaceID) = try makeWorkspace()
        let window = try openWindow(manager)
        let tabID = try XCTUnwrap(manager.workspace(workspaceID)?.selectedTab?.id)
        let session = try XCTUnwrap(engine.createdSessions.first)
        XCTAssertEqual(try stripTitle(of: tabID, in: window), "zsh")

        manager.renameTab(tabID, in: workspaceID, to: "前端 API")
        XCTAssertEqual(try stripTitle(of: tabID, in: window), "前端 API")

        session.simulateTitleChange("claude")
        XCTAssertEqual(try stripTitle(of: tabID, in: window), "前端 API", "有自訂名稱時終端機標題不會蓋掉它")

        manager.renameTab(tabID, in: workspaceID, to: "")
        XCTAssertEqual(try stripTitle(of: tabID, in: window), "claude", "清空後恢復自動標題")
    }

    // MARK: - 入口

    func testTabContextMenuOffersRenameAndClose() throws {
        let (strip, tabID) = makeStrip()
        var renamed: [TabID] = []
        var closed: [TabID] = []
        strip.onRename = { renamed.append($0) }
        strip.onClose = { closed.append($0) }

        let menu = try XCTUnwrap(try selectButton(of: tabID, in: strip).menu, "Tab 有右鍵選單")
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, ["重新命名…", "關閉 Tab"])

        for item in menu.items where !item.isSeparatorItem {
            _ = item.target.map { NSApp.sendAction(try! XCTUnwrap(item.action), to: $0, from: item) }
        }
        XCTAssertEqual(renamed, [tabID])
        XCTAssertEqual(closed, [tabID])
    }

    func testDoubleClickOnTabRequestsRename() throws {
        let (strip, tabID) = makeStrip()
        var renamed: [TabID] = []
        strip.onRename = { renamed.append($0) }

        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 2, pressure: 1))
        try selectButton(of: tabID, in: strip).mouseDown(with: event)

        XCTAssertEqual(renamed, [tabID])
    }

    func testRenameTabMenuItemSitsAboveCloseTab() throws {
        let terminalMenu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "終端機" }?.submenu)
        let titles = terminalMenu.items.map(\.title)
        let renameIndex = try XCTUnwrap(titles.firstIndex(of: "重新命名 Tab…"))
        XCTAssertEqual(titles[renameIndex + 1], "關閉 Tab")
        XCTAssertEqual(terminalMenu.items[renameIndex].action, #selector(MainWindowController.renameTab(_:)))
    }

    func testRenameTabIsATerminalActionAndNeedsATab() throws {
        XCTAssertTrue(MainWindowController.terminalActions.contains(#selector(MainWindowController.renameTab(_:))),
                      "審閱或 Git 歷史蓋住終端機時停用")

        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
            autosaver: nil, directoryExists: { _ in true }, locateConversation: { _ in nil })
        _ = try openWindow(manager)
        let item = NSMenuItem(title: "", action: #selector(MainWindowController.renameTab(_:)), keyEquivalent: "")
        XCTAssertFalse(try XCTUnwrap(controller).validateMenuItem(item), "沒有 Tab 時停用")
    }

    // MARK: - 輔助

    private func makeWorkspace() throws -> (WorkspaceManager, WorkspaceID) {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/app", "/work/b"].contains($0) }, locateConversation: { _ in nil })
        let workspaceID = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        return (manager, workspaceID)
    }

    private func openWindow(_ manager: WorkspaceManager) throws -> NSWindow {
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func stripTitle(of tabID: TabID, in window: NSWindow) throws -> String? {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let content = try XCTUnwrap(split.splitViewItems.lazy
            .compactMap { $0.viewController as? WorkspaceContentViewController }.first)
        let strip = try XCTUnwrap(content.tabStripView as? TabStripView)
        return strip.items.first { $0.id == tabID }?.title
    }

    private func makeStrip() -> (TabStripView, TabID) {
        let strip = TabStripView(frame: NSRect(x: 0, y: 0, width: 600, height: TabStripView.height))
        let tabID = TabID()
        strip.update(items: [TabStripView.Item(id: tabID, title: "zsh", status: nil)], selectedID: tabID)
        return (strip, tabID)
    }

    /// Tab 的選取按鈕（VoiceOver 角色是選項按鈕；關閉按鈕的 identifier 相同但角色不同）。
    private func selectButton(of tabID: TabID, in root: NSView) throws -> NSButton {
        try XCTUnwrap(descendants(of: NSButton.self, in: root).first {
            $0.identifier?.rawValue == tabID.description && $0.accessibilityRole() == .radioButton
        })
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

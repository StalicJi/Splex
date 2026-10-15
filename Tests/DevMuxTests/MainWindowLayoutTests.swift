import AppKit
import XCTest
@testable import DevMux

/// 主視窗版面：工具列與標題、Tab 列一律顯示、狀態列、Inspector、Focus Mode、Quick Access 選單與無障礙標籤。
/// 使用假引擎，不啟動 Shell；透過 View 階層確認畫面上的狀態。
@MainActor
final class MainWindowLayoutTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/app", "/work/other"].contains($0) })
    }

    private func makeController(_ manager: WorkspaceManager) throws -> (MainWindowController, NSWindow) {
        let controller = MainWindowController(manager: manager)
        self.controller = controller
        return (controller, try XCTUnwrap(controller.window))
    }

    private func visibleTexts(in window: NSWindow) -> [String] {
        descendants(of: NSTextField.self, in: window.contentView)
            .filter { !$0.isHiddenOrHasHiddenAncestor }
            .map(\.stringValue)
    }

    func testTitleToolbarAndStatusBarWithoutSeparateHeader() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: true)
        let (_, window) = try makeController(manager)

        XCTAssertEqual(window.title, "DevMux")
        XCTAssertEqual(window.subtitle, "Microgrid", "副標題是目前的 Workspace")
        let toolbarItems = try XCTUnwrap(window.toolbar).items.map(\.itemIdentifier.rawValue)
        XCTAssertTrue(toolbarItems.contains("DevMux.split") && toolbarItems.contains("DevMux.inspector"))

        let texts = visibleTexts(in: window)
        XCTAssertTrue(texts.contains("/work/app"), "狀態列右側顯示目錄")
        XCTAssertFalse(texts.contains { $0.contains("No Git") }, "不在 Git repository 時不顯示 branch")
        XCTAssertFalse(texts.contains { $0.contains("個終端機") }, "終端機數量只在 Sidebar 與 Inspector")
        XCTAssertTrue(texts.contains { $0.hasSuffix("執行中") }, "狀態列左側顯示作用中終端機的狀態")

        let addTabButton = descendants(of: NSButton.self, in: window.contentView)
            .first { $0.toolTip == "新增 Tab（⌘T）" }
        XCTAssertEqual(addTabButton?.isHiddenOrHasHiddenAncestor, false, "只有一個 Tab 時 Tab 列也顯示")
    }

    func testInspectorIsHiddenByDefaultAndToggles() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        XCTAssertFalse(controller.isInspectorVisible)

        controller.toggleInspectorPanel(nil)
        waitForLayout()

        XCTAssertTrue(controller.isInspectorVisible)
        let texts = visibleTexts(in: window)
        XCTAssertTrue(texts.contains("INSPECTOR"))
        XCTAssertTrue(texts.contains("共 1 個，1 個 Tab"))
        XCTAssertTrue(texts.contains("未關聯"))
        XCTAssertFalse(texts.contains("需要注意"), "沒有提示時整段隱藏")
        XCTAssertFalse(texts.contains { $0.contains("尚未支援") }, "不顯示開發中的佔位文字")
    }

    func testFocusModeHidesEverythingButTerminalAndRestoresPreviousState() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        controller.toggleInspectorPanel(nil)
        waitForLayout()

        controller.toggleFocusMode(nil)
        waitForLayout()
        XCTAssertTrue(controller.isFocusModeOn)
        XCTAssertFalse(controller.isSidebarVisible)
        XCTAssertFalse(controller.isInspectorVisible)
        XCTAssertFalse(visibleTexts(in: window).contains("/work/app"), "Focus Mode 隱藏狀態列")

        controller.toggleFocusMode(nil)
        waitForLayout()
        XCTAssertFalse(controller.isFocusModeOn)
        XCTAssertTrue(controller.isSidebarVisible)
        XCTAssertTrue(controller.isInspectorVisible, "還原進入前的狀態")
        XCTAssertTrue(visibleTexts(in: window).contains("/work/app"))
    }

    // MARK: - 無障礙

    func testTabStripAnnouncesAttentionAndWhichTabCloses() throws {
        let strip = TabStripView()
        let first = TabID()
        strip.update(items: [
            TabStripView.Item(id: first, title: "Backend", needsAttention: true),
            TabStripView.Item(id: TabID(), title: "Frontend", needsAttention: false),
        ], selectedID: first)
        let buttons = descendants(of: NSButton.self, in: strip)

        XCTAssertTrue(buttons.contains { $0.title == "Backend" && $0.accessibilityLabel() == "Backend，需要注意" },
                      "需要注意以語音標籤表達，不把符號寫進標題")
        XCTAssertTrue(buttons.contains { $0.accessibilityLabel() == "關閉 Tab：Frontend" })
        let closeBackend = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "關閉 Tab：Backend" })
        let closeFrontend = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "關閉 Tab：Frontend" })
        XCTAssertEqual(closeBackend.alphaValue, 1, "選取中的 Tab 一律顯示關閉按鈕")
        XCTAssertEqual(closeFrontend.alphaValue, 0, "其他 Tab 滑鼠移入才顯示")
    }

    // MARK: - Quick Access

    func testProjectsMenuOpensLinkedWorkspace() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: true)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let sidebar = WorkspaceSidebarViewController(manager: manager)
        _ = sidebar.view

        let menu = sidebar.makeProjectsMenu()
        XCTAssertEqual(menu.items.map(\.title), ["app"])
        menu.performActionForItem(at: 0)

        XCTAssertEqual(manager.selectedWorkspace?.id, app)
    }

    func testProjectsMenuExplainsWhenEmpty() throws {
        let sidebar = WorkspaceSidebarViewController(manager: makeManager())
        let menu = sidebar.makeProjectsMenu()
        XCTAssertEqual(menu.items.count, 1)
        XCTAssertFalse(menu.items[0].isEnabled)
    }

    func testWorktreesMenuMarksOpenWorkspacesAndCreatesNewOne() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let sidebar = WorkspaceSidebarViewController(manager: manager)
        _ = sidebar.view

        let menu = sidebar.makeWorktreesMenu([
            GitWorktree(path: "/work/app", branch: "main"),
            GitWorktree(path: "/work/other", branch: "feat/ui"),
        ])
        XCTAssertEqual(menu.items[0].state, .on, "已有 Workspace 的 worktree 打勾")
        XCTAssertEqual(menu.items[1].state, .off)
        XCTAssertTrue(menu.items[1].title.hasPrefix("feat/ui"))

        menu.performActionForItem(at: 1)

        XCTAssertEqual(manager.selectedWorkspace?.name, "feat/ui")
        XCTAssertEqual(manager.selectedWorkspace?.workingDirectory, "/work/other")
    }

    // MARK: - 輔助

    /// 收合 Sidebar / Inspector 有動畫，等版面更新完成。
    private func waitForLayout() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        controller?.window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

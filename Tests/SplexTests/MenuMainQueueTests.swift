import AppKit
import XCTest
@testable import Splex

/// 選單開著時是巢狀的 run loop。若選單是從主佇列的 block 裡彈出的，主佇列在選單關閉前都不會再執行：
/// Ghostty 的 tick、MainActor 的工作、控制通道全部停住。
@MainActor
final class MenuMainQueueTests: XCTestCase {
    private var controller: MainWindowController?
    private var manager: WorkspaceManager!
    private var tracking = TrackingProbe()

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        manager = nil
        try await super.tearDown()
    }

    /// 代替選單追蹤：跑一段巢狀 run loop，記下期間主佇列有沒有執行。
    @MainActor
    private final class TrackingProbe {
        var mainQueueRan: Bool?
        private var ran = false

        func track() {
            DispatchQueue.main.async { self.ran = true }
            let deadline = Date().addingTimeInterval(1)
            while !ran, Date() < deadline {
                RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.02))
            }
            mainQueueRan = ran
        }
    }

    /// 彈出時不真的顯示，改跑 `TrackingProbe`。
    private final class ProbeMenu: NSMenu {
        nonisolated(unsafe) var onPopUp: @MainActor @Sendable () -> Void = {}

        override func popUp(positioning item: NSMenuItem?, at location: NSPoint, in view: NSView?) -> Bool {
            let action = onPopUp
            MainActor.assumeIsolated { action() }
            return true
        }
    }

    private func makeProbeMenu() -> ProbeMenu {
        let menu = ProbeMenu()
        menu.onPopUp = { [tracking] in tracking.track() }
        return menu
    }

    private func makeController() throws -> MainWindowController {
        manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: FakeTerminalEngine()),
            autosaver: nil, directoryExists: { $0 == "/work/app" }, locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        return controller
    }

    private func assertMainQueueRunsWhileMenuIsOpen(line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while tracking.mainQueueRan == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(tracking.mainQueueRan, true, "選單開著時主佇列要繼續執行", line: line)
    }

    func testAttentionMenu() throws {
        let controller = try makeController()
        controller.presentAttentionMenu(makeProbeMenu(), .zero, nil)
        XCTAssertNil(tracking.mainQueueRan, "等這次點擊處理完才彈出")
        assertMainQueueRunsWhileMenuIsOpen()
    }

    func testIssueProjectsMenu() throws {
        let controller = try makeController()
        controller.presentIssueProjectsMenu(makeProbeMenu(), .zero, nil)
        XCTAssertNil(tracking.mainQueueRan, "等這次點擊處理完才彈出")
        assertMainQueueRunsWhileMenuIsOpen()
    }

    func testWorktreesMenu() throws {
        let controller = try makeController()
        controller.window?.layoutIfNeeded()
        let sidebar = try XCTUnwrap(
            (controller.contentViewController as? NSSplitViewController)?.splitViewItems
                .compactMap { $0.viewController as? WorkspaceSidebarViewController }.first)
        sidebar.popUpMenu = { [tracking] _, _, _ in tracking.track() }

        sidebar.presentWorktreesMenu()

        assertMainQueueRunsWhileMenuIsOpen()
    }

    /// 鍵盤或 VoiceOver 觸發的「…」。
    func testPaneMoreMenu() throws {
        let controller = try makeController()
        let content = try XCTUnwrap(controller.window?.contentView)
        controller.window?.layoutIfNeeded()
        let header = try XCTUnwrap(descendants(of: PaneHeaderView.self, in: content).first)
        let more = try XCTUnwrap(
            descendants(of: NSButton.self, in: header).first { $0.accessibilityLabel() == "更多窗格動作" })
        header.presentMoreMenu = { [tracking] _, _, _ in tracking.track() }

        more.performClick(nil)

        assertMainQueueRunsWhileMenuIsOpen()
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}

extension MenuMainQueueTests {
    func testIssueBotMenuTracksFromMenuBarMouseDownAndKeyboard() async throws {
        let fixture = try await BotWorkFixture()
        let host = try await issueBotWindow(fixture)
        let entry = try host.entry
        let menuItem = try host.menuItem("交給 Bot…")
        let taskItem = try host.menuItem("開任務…")
        XCTAssertTrue(menuItem.keyEquivalent.isEmpty)
        XCTAssertEqual(host.controller.validateMenuItem(menuItem), host.controller.validateMenuItem(taskItem))
        XCTAssertEqual(entry.accessibilityLabel(), "交給 Bot")
        XCTAssertTrue(entry.accessibilityHelp()?.contains("選單") == true)
        host.controller.toggleGitLab(nil)
        XCTAssertFalse(host.controller.validateMenuItem(menuItem))
        try await host.open()

        let scroll = host.content.gitLab.detailView.scrollView
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: scroll.documentView?.bounds.height ?? 0))
        scroll.reflectScrolledClipView(clip)
        let contentView = try XCTUnwrap(host.window.contentView)
        let clickPoint = entry.convert(NSPoint(x: 10, y: 5), to: nil)
        let mouse = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: clickPoint, modifierFlags: [],
            timestamp: 0, windowNumber: host.window.windowNumber, context: nil, eventNumber: 8, clickCount: 1, pressure: 1))
        var contents: [[String]] = []
        entry.target = host.controller
        defer { entry.target = nil }
        for mode in ["選單列", "滑鼠", "鍵盤"] {
            let probe = TrackingProbe()
            host.controller.presentIssueBotMenu = { menu, event, point, view in
                contents.append(menu.items.map(\.title))
                switch mode {
                case "選單列":
                    let rect = host.window.contentLayoutRect
                    XCTAssertTrue(view === contentView)
                    XCTAssertEqual(point.x, rect.maxX - menu.size.width - Spacing.gutter, accuracy: 1)
                    XCTAssertEqual(point.y, rect.maxY - Spacing.small, accuracy: 1)
                    XCTAssertNil(event)
                case "滑鼠":
                    XCTAssertTrue(event === mouse)
                    XCTAssertTrue(view === entry)
                    XCTAssertEqual(point, entry.convert(clickPoint, from: nil))
                default:
                    XCTAssertNil(event)
                    XCTAssertTrue(view === entry)
                    XCTAssertEqual(point.y, entry.isFlipped ? entry.bounds.maxY + 1 : entry.bounds.minY - 1)
                }
                probe.track()
            }
            switch mode {
            case "選單列": try host.activate(menuItem)
            case "滑鼠": RunLoop.afterCurrentEvent { entry.mouseDown(with: mouse) }
            default: entry.performClick(nil)
            }
            try await fixture.wait { probe.mainQueueRan != nil }
            XCTAssertEqual(probe.mainQueueRan, true, mode)
        }
        XCTAssertEqual(contents.count, 3)
        XCTAssertEqual(contents[0], contents[1])
        XCTAssertEqual(contents[0], contents[2])
        XCTAssertTrue(contents[0].contains { $0.hasPrefix(fixture.group.name + "\t") })
        let count = contents.count
        let sheet = NSPanel()
        host.window.beginSheet(sheet, completionHandler: nil)
        try host.activate(menuItem)
        await host.drainChoice()
        XCTAssertEqual(contents.count, count)
        host.window.endSheet(sheet)

        let bad = try await issueBotWindow(try await BotWorkFixture(), invalidURL: true)
        XCTAssertFalse(try bad.entry.isEnabled)
        XCTAssertEqual(try bad.entry.toolTip, "這張單沒有可用的網址")
        XCTAssertFalse(bad.controller.validateMenuItem(try bad.menuItem("交給 Bot…")))
    }
}

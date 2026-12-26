import AppKit
import XCTest
@testable import Splex

/// 主視窗版面：工具列與標題、Tab 列一律顯示、狀態列、Inspector、Focus Mode、Projects／Worktrees 選單與無障礙標籤。
/// 使用假引擎，不啟動 Shell；透過 View 階層確認畫面上的狀態。
@MainActor
final class MainWindowLayoutTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        NSApp.dockTile.badgeLabel = nil
        try await super.tearDown()
    }

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { ["/work/app", "/work/other"].contains($0) }, locateConversation: { _ in nil })
    }

    private func makeController(_ manager: WorkspaceManager) throws -> (MainWindowController, NSWindow) {
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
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

        XCTAssertEqual(window.title, "Microgrid", "視窗標題是目前的 Workspace，給「視窗」選單與 Mission Control 使用")
        XCTAssertEqual(window.titleVisibility, .hidden, "標題列不畫系統標題，位置留給 Tab")
        let toolbarItems = try XCTUnwrap(window.toolbar).flattenedItems.map(\.itemIdentifier.rawValue)
        let separatorIndex = try XCTUnwrap(toolbarItems.firstIndex(of: NSToolbarItem.Identifier.sidebarTrackingSeparator.rawValue))
        XCTAssertEqual(toolbarItems[separatorIndex + 1], "Splex.tabs", "Tab 在內容欄起點，即系統標題原本的位置")
        XCTAssertLessThan(try XCTUnwrap(toolbarItems.firstIndex(of: "Splex.brand")), separatorIndex,
                          "App 圖示與名稱在 Sidebar 上方，不占 Tab 的空間")
        let tabsItem = try XCTUnwrap(window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem })
        XCTAssertFalse(tabsItem.isBordered, "不加邊框，macOS 26 才不會畫膠囊形背景")
        let items = try XCTUnwrap(window.toolbar?.items)
        let usage = try XCTUnwrap(items.first { $0.itemIdentifier == MainWindowController.usageToolbarItem })
        let trailing = try XCTUnwrap(items.first { $0.itemIdentifier == MainWindowController.trailingButtonsToolbarItem })
        XCTAssertEqual(usage.visibilityPriority, .low)
        XCTAssertLessThan(usage.visibilityPriority.rawValue, tabsItem.visibilityPriority.rawValue)
        XCTAssertLessThan(usage.visibilityPriority.rawValue, trailing.visibilityPriority.rawValue)
        XCTAssertNil(descendants(of: AgentUsageStatusView.self, in: window.contentView).first)
        XCTAssertEqual(window.toolbarStyle, .unifiedCompact, "精簡標題列，高度留給終端機")
        XCTAssertTrue(toolbarItems.contains("Splex.inspector"))
        XCTAssertFalse(toolbarItems.contains("Splex.split"), "分割指令在選單列與窗格標題列，工具列不重複")

        let texts = visibleTexts(in: window)
        XCTAssertTrue(texts.contains("/work/app"), "狀態列右側顯示目錄")
        XCTAssertFalse(texts.contains { $0.contains("No Git") }, "不在 Git repository 時不顯示 branch")
        XCTAssertFalse(texts.contains { $0.contains("個終端機") }, "終端機數量只在 Sidebar 與 Inspector")
        XCTAssertFalse(texts.contains("RUN"), "狀態欄位只有符號，不寫狀態字")

        let addTabButton = descendants(of: NSButton.self, in: tabsItem.view)
            .first { $0.toolTip == "新增 Tab（⌘T）" }
        XCTAssertEqual(addTabButton?.isHiddenOrHasHiddenAncestor, false, "只有一個 Tab 時 Tab 列也顯示")
    }

    /// 工具列四顆 icon 統一用 `toolbarIconConfiguration` 的較小尺寸，強調中的 icon 也一樣大。
    func testToolbarIconsShareSmallerSymbolSize() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        let items = try XCTUnwrap(window.toolbar).flattenedItems

        func expectedSize(_ symbol: String) throws -> NSSize {
            let base = try XCTUnwrap(NSImage(systemSymbolName: symbol, accessibilityDescription: nil))
            return try XCTUnwrap(base.withSymbolConfiguration(MainWindowController.toolbarIconConfiguration)).size
        }
        func image(_ identifier: String) throws -> NSImage {
            try XCTUnwrap(items.first { $0.itemIdentifier.rawValue == identifier }?.image, identifier)
        }
        let defaultSize = try XCTUnwrap(NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: nil)).size
        XCTAssertLessThan(try expectedSize("sidebar.left").height, defaultSize.height, "比系統預設的 symbol 小")

        for (identifier, symbol) in [
            ("Splex.toggleSidebar", "sidebar.left"), ("Splex.gitHistory", "arrow.triangle.branch"),
            ("Splex.notifications", "bell"), ("Splex.inspector", "sidebar.right"),
        ] {
            XCTAssertEqual(try image(identifier).size, try expectedSize(symbol), identifier)
        }

        controller.toggleGitHistory(nil)
        let highlighted = try image("Splex.gitHistory")
        XCTAssertFalse(highlighted.isTemplate, "開啟中仍是強調色")
        XCTAssertEqual(highlighted.size, try expectedSize("arrow.triangle.branch"), "強調時大小不變")
        let symbol = try XCTUnwrap(NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil))
        let accentStyle = NSImage.SymbolConfiguration(paletteColors: [TechAccent.color])
        let expected = try XCTUnwrap(symbol.withSymbolConfiguration(
            MainWindowController.toolbarIconConfiguration.applying(accentStyle)))
        XCTAssertEqual(highlighted.symbolConfiguration, expected.symbolConfiguration)
    }

    /// 右側按鈕的中心相距 28pt（使用者 2026-11-22 決定；系統工具列項目一顆固定 36pt，排在一起太鬆）。
    /// 按下時仍以 toolbar item 當 sender，「從工具列點的」才會在游標處彈出選單。
    func testRightToolbarButtonsAreCompact() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        waitForLayout()
        let items = try XCTUnwrap(window.toolbar).flattenedItems
        let identifiers = ["Splex.gitHistory", "Splex.notifications", "Splex.inspector"]
        let frames = try identifiers.map { identifier -> NSRect in
            let view = try XCTUnwrap(items.first { $0.itemIdentifier.rawValue == identifier }?.view, identifier)
            return view.convert(view.bounds, to: nil)
        }
        for (identifier, frame) in zip(identifiers, frames) {
            XCTAssertEqual(frame.width, CompactToolbarItem.buttonWidth, "\(identifier) 的寬度一致、沒有零頭")
        }
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertEqual(right.midX - left.midX, 28, accuracy: 0.5, "相鄰按鈕中心相距 28pt")
        }

        var presentedIn: [NSView?] = []
        controller.presentAttentionMenu = { _, _, view in presentedIn.append(view) }
        let bell = try XCTUnwrap(items.first { $0.itemIdentifier.rawValue == "Splex.notifications" }?.view as? NSButton)
        bell.performClick(nil)
        XCTAssertEqual(presentedIn.count, 1, "按下就彈出需要注意清單")
        XCTAssertNil(presentedIn.first ?? nil, "sender 是 toolbar item，彈在游標處")
        window.orderOut(nil)
    }

    /// 視窗窄到終端機區放不下時自動收起 Inspector，變寬後再打開；使用者自己收起的不會被自動打開。
    func testInspectorAutoHidesInNarrowWindowAndReturnsWhenWide() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1180, height: 720))
        controller.toggleInspectorPanel(nil)
        waitForLayout()
        XCTAssertTrue(controller.isInspectorVisible)

        window.setContentSize(NSSize(width: 760, height: 520))
        waitForLayout()
        XCTAssertFalse(controller.isInspectorVisible, "760 寬扣掉 Sidebar 與 Inspector，終端機區不到 480pt")

        window.setContentSize(NSSize(width: 1180, height: 720))
        waitForLayout()
        XCTAssertTrue(controller.isInspectorVisible, "變寬後自動打開")

        controller.toggleInspectorPanel(nil)
        waitForLayout()
        window.setContentSize(NSSize(width: 760, height: 520))
        waitForLayout()
        window.setContentSize(NSSize(width: 1180, height: 720))
        waitForLayout()
        XCTAssertFalse(controller.isInspectorVisible, "使用者自己收起的不自動打開")
    }

    /// Sidebar 預設 240pt，比最窄的 220pt 寬一點，成員名稱比較不會被截掉中間。
    func testSidebarDefaultsTo240Points() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1180, height: 720))
        waitForLayout()
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        XCTAssertEqual(split.splitViewItems[0].viewController.view.frame.width, 240, accuracy: 1)
        controller.toggleInspectorPanel(nil)
        waitForLayout()
        XCTAssertEqual(split.splitViewItems[0].viewController.view.frame.width, 240, accuracy: 1, "打開 Inspector 不壓 Sidebar")
    }

    /// 一個正常、一個活著但有失敗提示、一個已結束：Sidebar 算「程序存活」，顯示 2/3；Inspector 不再顯示終端機數量。
    func testSidebarShowsLiveTerminalCount() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let first = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.split(first, placement: .right, in: id)
        let second = try XCTUnwrap(manager.workspace(id)?.selectedTab?.layout.paneIDs.first { $0 != first })
        manager.split(second, placement: .right, in: id)
        manager.terminateSessions(in: id)
        let panes = try XCTUnwrap(manager.workspace(id)?.selectedTab?.layout.paneIDs)
        XCTAssertEqual(panes.count, 3)
        manager.restartSession(in: panes[0], workspaceID: id)
        manager.restartSession(in: panes[1], workspaceID: id)
        let alertedSession = try XCTUnwrap(manager.workspace(id)?.selectedTab?.paneSessions[panes[1]])
        XCTAssertTrue(manager.raiseAgentAlert(.failed(agentID: "a1", name: "lint", reason: nil), for: alertedSession))
        let (controller, window) = try makeController(manager)
        controller.toggleInspectorPanel(nil)
        waitForLayout()

        let expected = RunningCount(running: 2, total: 3)
        XCTAssertEqual(manager.sessionCounts(in: id), expected)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.last).viewController.view
        XCTAssertFalse(descendants(of: NSTextField.self, in: inspector).filter { !$0.isHiddenOrHasHiddenAncestor }
            .map(\.stringValue).contains("2/3"), "終端機數量只在 Sidebar（One Count Rule）")
        let sidebarRow = try XCTUnwrap(descendants(of: NSView.self, in: window.contentView).first {
            ($0.accessibilityLabel() ?? "").hasPrefix("App，")
        })
        XCTAssertTrue(try XCTUnwrap(sidebarRow.accessibilityLabel()).contains("，\(expected.spokenText)"))
        XCTAssertTrue(descendants(of: NSTextField.self, in: sidebarRow).map(\.stringValue).contains("2/3"))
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
        XCTAssertTrue(texts.contains("AI 窗格"))
        XCTAssertTrue(texts.contains("沒有 Claude Code 或 Codex 窗格。"), "只有 shell 窗格時是空狀態")
        for removed in ["TERMINALS", "Branch", "Project", "未關聯"] {
            XCTAssertFalse(texts.contains(removed), "不該再有「\(removed)」")
        }
        XCTAssertFalse(texts.contains("WAIT"), "沒有提示時不顯示 WAIT")
        XCTAssertFalse(texts.contains { $0.contains("尚未支援") }, "不顯示開發中的佔位文字")
    }

    /// 每次打開 Inspector 都是最寬（`InspectorViewController.preferredWidth`），拖窄後收起再打開也回到最寬。
    func testInspectorOpensAtWidestWidth() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1400, height: 700))
        waitForLayout()
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let inspector = try XCTUnwrap(split.splitViewItems.last).viewController.view

        controller.toggleInspectorPanel(nil)
        waitForLayout()
        XCTAssertEqual(inspector.frame.width, InspectorViewController.preferredWidth, accuracy: 1, "打開時是最寬")

        let dividerIndex = split.splitViewItems.count - 2
        split.splitView.setPosition(split.splitView.bounds.width - 220, ofDividerAt: dividerIndex)
        waitForLayout()
        XCTAssertLessThan(inspector.frame.width, InspectorViewController.preferredWidth - 50, "可以拖窄")
        controller.toggleInspectorPanel(nil)
        waitForLayout()
        controller.toggleInspectorPanel(nil)
        waitForLayout()
        XCTAssertEqual(inspector.frame.width, InspectorViewController.preferredWidth, accuracy: 1, "再打開時回到最寬")

        split.splitView.setPosition(split.splitView.bounds.width - 220, ofDividerAt: dividerIndex)
        controller.toggleFocusMode(nil)
        waitForLayout()
        controller.toggleFocusMode(nil)
        waitForLayout()
        XCTAssertEqual(inspector.frame.width, InspectorViewController.preferredWidth, accuracy: 1, "離開 Focus Mode 還原時也是最寬")
    }

    /// AI 窗格很多時，卡片在 Inspector 的區段內捲動，不能把視窗撐高到超出螢幕。
    func testInspectorAgentCardsScrollInsteadOfGrowingWindow() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        for _ in 1..<40 { manager.newTab(in: id) }
        engine.createdSessions.forEach(markAsClaude)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1200, height: 600))
        waitForLayout()
        let heightBefore = try XCTUnwrap(window.contentView).frame.height
        controller.toggleInspectorPanel(nil)
        waitForLayout()

        XCTAssertEqual(try XCTUnwrap(window.contentView).frame.height, heightBefore, accuracy: 1, "卡片再多也不改變視窗高度")
        let inspector = try inspectorView(in: window)
        let workbench = try XCTUnwrap(descendants(of: AgentWorkbenchView.self, in: inspector).first)
        XCTAssertEqual(workbench.cards.count, 40)
        let frame = workbench.convert(workbench.bounds, to: inspector)
        XCTAssertGreaterThanOrEqual(frame.minY, -0.5, "卡片區段不超出 Inspector 下緣")
        XCTAssertLessThanOrEqual(frame.maxY, inspector.bounds.height + 0.5, "卡片區段不超出 Inspector 上緣")
        let scroll = try XCTUnwrap(descendants(of: VerticalScrollView.self, in: workbench).first)
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.frame.height, "放不下的卡片在區段內捲動")
    }

    /// 內容少時卡片貼合內容，下方留白，視窗高度不變；卡片在 Inspector 範圍內。
    func testInspectorAgentCardFitsContent() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        engine.createdSessions.forEach(markAsClaude)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1200, height: 700))
        waitForLayout()
        let heightBefore = try XCTUnwrap(window.contentView).frame.height
        controller.toggleInspectorPanel(nil)
        waitForLayout()

        XCTAssertEqual(try XCTUnwrap(window.contentView).frame.height, heightBefore, accuracy: 1)
        let inspector = try inspectorView(in: window)
        let card = try XCTUnwrap(descendants(of: AgentPaneCardView.self, in: inspector).first)
        XCTAssertEqual(card.frame.height, card.fittingSize.height, accuracy: 1, "卡片高度等於內容高度")
        let cardFrame = card.convert(card.bounds, to: inspector)
        XCTAssertTrue(inspector.bounds.contains(cardFrame), "卡片在 Inspector 範圍內")
        XCTAssertGreaterThan(cardFrame.minY, inspector.bounds.height / 2, "卡片下方留白，不吃滿 Inspector 的高度")
    }

    /// Inspector 已經打開時點作用中窗格的「子代理 N」（`onShowInspector`）：作用中沒變，也捲到它的卡片。
    func testShowingInspectorAgainRevealsActiveCard() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        for _ in 1..<20 { manager.newTab(in: id) }
        engine.createdSessions.forEach(markAsClaude)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1200, height: 500))
        controller.toggleInspectorPanel(nil)
        waitForLayout()
        let inspector = try inspectorView(in: window)
        let workbench = try XCTUnwrap(descendants(of: AgentWorkbenchView.self, in: inspector).first)
        let scroll = try XCTUnwrap(descendants(of: VerticalScrollView.self, in: workbench).first)
        let documentView = try XCTUnwrap(scroll.documentView)
        let active = try XCTUnwrap(workbench.cards.last)
        XCTAssertEqual(active.summary?.isActive, true)
        func activeIsVisible() -> Bool {
            scroll.documentVisibleRect.intersects(active.convert(active.bounds, to: documentView))
        }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertFalse(activeIsVisible())

        try contentController(of: window).onShowInspector?()
        waitForLayout()

        XCTAssertTrue(controller.isInspectorVisible)
        XCTAssertTrue(activeIsVisible(), "捲到作用中窗格的卡片")
    }

    private func markAsClaude(_ session: FakeTerminalSession) {
        session.codingAgent = .claude
        session.foregroundProcessID = 4242
        session.title = "Claude Code"
    }

    private func inspectorView(in window: NSWindow) throws -> NSView {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems.last).viewController.view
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

    func testStatusBarHeightStaysFixedWhenRestartButtonAppears() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        manager.newTab(in: id)
        let (_, window) = try makeController(manager)
        window.contentView?.layoutSubtreeIfNeeded()
        let before = try XCTUnwrap(engine.createdSessions.last).view.frame.height
        XCTAssertGreaterThan(before, 0)

        // 第一個 Tab 的終端機結束後，狀態列出現「重新啟動」按鈕；作用中的終端機高度不應改變。
        manager.terminateSessions(in: id)
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.restartSession(in: pane, workspaceID: id)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(descendants(of: NSButton.self, in: window.contentView).contains {
            $0.title == "重新啟動已結束的終端機" && !$0.isHiddenOrHasHiddenAncestor
        })

        let after = try XCTUnwrap(engine.createdSessions.last).view.frame.height
        XCTAssertEqual(after, before, "狀態列高度改變會讓所有終端機重新調整大小")
    }

    /// 內容欄比終端機區的最小寬度寬時，終端機區仍要撐滿整欄，不能只留最小寬度靠右；
    /// Tab 已經在標題列，終端機區直接從標題列底下開始。
    func testTerminalAreaSpansFullContentWidth() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (_, window) = try makeController(manager)
        window.setContentSize(NSSize(width: 1600, height: 900))
        window.contentView?.layoutSubtreeIfNeeded()
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let content = split.splitViewItems[1].viewController.view
        content.layoutSubtreeIfNeeded()

        XCTAssertTrue(descendants(of: TabStripView.self, in: content).isEmpty, "內容區不再有 Tab 列")
        let terminalArea = try XCTUnwrap(descendants(of: TerminalAreaView.self, in: content).first)
        let frame = try XCTUnwrap(terminalArea.superview).convert(terminalArea.frame, to: content)
        XCTAssertEqual(frame.minX, 0, accuracy: 0.5, "終端機區貼齊內容欄左緣")
        XCTAssertEqual(frame.width, content.bounds.width, accuracy: 0.5, "終端機區撐滿內容欄")
        XCTAssertEqual(frame.maxY, content.safeAreaRect.maxY, accuracy: 0.5, "上方不再留 Tab 列的高度")
    }

    /// App 名稱放在 Sidebar 上方的標題列（紅綠燈右邊、Sidebar 切換鈕左邊）；Sidebar 收起時拿掉，空間留給 Tab，展開再放回。
    /// 使用者 2026-11-22 決定拿掉 App 圖示，只留「Splex」文字。
    func testBrandSitsAboveSidebarAndHidesWhenSidebarCollapses() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        let toolbar = try XCTUnwrap(window.toolbar)
        func identifiers() -> [String] { toolbar.flattenedItems.map(\.itemIdentifier.rawValue) }
        let separator = NSToolbarItem.Identifier.sidebarTrackingSeparator.rawValue

        XCTAssertEqual(Array(identifiers().prefix(3)), ["Splex.brand", "Splex.toggleSidebar", separator])
        let brand = try XCTUnwrap(toolbar.flattenedItems.first { $0.itemIdentifier == MainWindowController.brandToolbarItem })
        XCTAssertFalse(brand.isBordered, "不加邊框，macOS 26 才不會畫膠囊形背景")
        XCTAssertEqual(brand.view?.accessibilityLabel(), "Splex")
        XCTAssertTrue(descendants(of: NSTextField.self, in: brand.view).contains { $0.stringValue == "Splex" }, "只有文字")
        XCTAssertTrue(descendants(of: NSImageView.self, in: brand.view).isEmpty, "不顯示 App 圖示")

        // 標題列裡的工具列項目要視窗在畫面上才會排版。
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        waitForLayout()
        let titlebarWithBrand = try XCTUnwrap(window.contentView).safeAreaInsets.top

        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems[0].isCollapsed = true
        waitForLayout()
        XCTAssertFalse(identifiers().contains("Splex.brand"), "Sidebar 收起時拿掉")
        XCTAssertEqual(try XCTUnwrap(window.contentView).safeAreaInsets.top, titlebarWithBrand, "拿掉品牌不改變標題列高度")

        split.splitViewItems[0].isCollapsed = false
        waitForLayout()
        XCTAssertEqual(Array(identifiers().prefix(3)), ["Splex.brand", "Splex.toggleSidebar", separator], "展開後放回原位")

        controller.toggleFocusMode(nil)
        waitForLayout()
        XCTAssertFalse(identifiers().contains("Splex.brand"), "Focus Mode 收起 Sidebar 時也拿掉")
    }

    /// Tab 列在標題列裡撐開、點得到；開著 Git 歷史時跟著終端機一起隱藏，關掉再出現。
    func testTabStripLivesInTitlebarAndHidesWithGitHistory() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        manager.newTab(in: id)
        let (controller, window) = try makeController(manager)
        // 標題列裡的工具列項目要視窗在畫面上才會排版。
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        window.setContentSize(NSSize(width: 1180, height: 600))
        waitForLayout()

        let item = try XCTUnwrap(window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem })
        let strip = try XCTUnwrap(item.view.flatMap { [$0] + descendants(of: TabStripView.self, in: $0) }?
            .compactMap { $0 as? TabStripView }.first)
        XCTAssertGreaterThan(strip.frame.width, 500, "Tab 列撐滿 Sidebar 與右側按鈕之間")

        // 從視窗外框做 hit test，確認點擊會送到 Tab，而不是被標題列拿去拖曳視窗。
        let tabButton = try XCTUnwrap(descendants(of: NSButton.self, in: strip).first { $0.toolTip == "新增 Tab（⌘T）" })
        let frameView = try XCTUnwrap(window.contentView?.superview)
        let center = tabButton.convert(NSPoint(x: tabButton.bounds.midX, y: tabButton.bounds.midY), to: frameView)
        XCTAssertTrue(frameView.hitTest(center)?.isDescendant(of: strip) == true, "點擊會送到 Tab 列")

        controller.toggleGitHistory(nil)
        XCTAssertTrue(strip.isHiddenOrHasHiddenAncestor, "Git 歷史蓋住終端機時 Tab 一起隱藏")
        controller.toggleGitHistory(nil)
        XCTAssertFalse(strip.isHiddenOrHasHiddenAncestor)
    }

    /// 搜尋列在標題列 Tab 列的右端（Git 按鈕左邊），跟著作用中窗格顯示它自己的搜尋；Git 歷史蓋住終端機時收起。
    func testTitlebarSearchBarFollowsActivePane() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        manager.newTab(in: id)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.orderFront(nil)
        window.setContentSize(NSSize(width: 1180, height: 600))
        let findPasteboard = NSPasteboard(name: .init("SplexTests.find.\(UUID().uuidString)"))
        addTeardownBlock { findPasteboard.releaseGlobally() }
        let searches = engine.createdSessions.map { session in
            let search = TerminalSearchController(
                perform: { _ in }, findPasteboard: TerminalFindPasteboard(pasteboard: findPasteboard))
            session.searchTarget = TerminalSearchTarget(
                controller: search, terminalFocusView: session.focusView, commandResponder: session.view,
                onFieldFocus: {})
            return search
        }
        XCTAssertEqual(searches.count, 2, "建立 Workspace 時的 Tab 加上新開的 Tab")
        let content = try contentController(of: window)
        content.reload()
        waitForLayout()

        let bar = content.searchBar
        let item = try XCTUnwrap(window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem })
        let itemView = try XCTUnwrap(item.view)
        XCTAssertTrue(bar.isDescendant(of: itemView), "搜尋列在 Tab 那個工具列項目裡")
        XCTAssertTrue(bar.isHidden, "沒在搜尋時不出現")

        searches[1].begin(needle: "abc")
        waitForLayout()
        XCTAssertFalse(bar.isHiddenOrHasHiddenAncestor)
        let strip = try XCTUnwrap(content.tabStripView as? TabStripView)
        let barFrame = bar.convert(bar.bounds, to: itemView)
        XCTAssertEqual(barFrame.maxX, itemView.bounds.maxX, accuracy: 1, "排在項目右端，緊鄰 Git 按鈕")
        XCTAssertEqual(barFrame.width, TerminalSearchBar.preferredWidth, accuracy: 1)
        XCTAssertEqual(barFrame.height, TerminalSearchBar.height, accuracy: 1)
        XCTAssertLessThanOrEqual(strip.convert(strip.bounds, to: itemView).maxX, barFrame.minX, "不蓋住 Tab 列")

        manager.selectTab(try XCTUnwrap(manager.workspace(id)?.tabs.first?.id), in: id)
        XCTAssertTrue(bar.isHidden, "作用中窗格沒在搜尋就收起")
        manager.selectTab(try XCTUnwrap(manager.workspace(id)?.tabs.last?.id), in: id)
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.searchField.stringValue, "abc", "換回來顯示原本的搜尋")

        controller.toggleGitHistory(nil)
        XCTAssertTrue(bar.isHidden, "Git 歷史蓋住終端機時收起")
        controller.toggleGitHistory(nil)
        XCTAssertFalse(bar.isHidden)
        XCTAssertNotNil(searches[1].state, "搜尋狀態一直留在窗格裡")
    }

    // MARK: - Sidebar 版面

    /// Sidebar 只有 WORKSPACES 標題與清單（Quick Access 區塊已移除，入口改用選單列）；標題與 Workspace 列圖示對齊同一條左側線。
    func testSidebarHasNoQuickAccessAndHeaderSharesLeadingEdge() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (_, window) = try makeController(manager)
        window.contentView?.layoutSubtreeIfNeeded()
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = split.splitViewItems[0].viewController.view
        sidebar.layoutSubtreeIfNeeded()

        let labels = descendants(of: NSTextField.self, in: sidebar)
        XCTAssertFalse(labels.contains { $0.stringValue == "QUICK ACCESS" }, "沒有 Quick Access 標題")
        let buttonTitles = descendants(of: NSButton.self, in: sidebar).map(\.title)
        for title in ["Projects", "Worktrees", "新任務"] {
            XCTAssertFalse(buttonTitles.contains(title), "Sidebar 沒有「\(title)」按鈕：\(buttonTitles)")
        }

        /// 文字實際的起點（扣掉 NSTextField 的內距）或圖示的起點，換算到 Sidebar 座標。
        func leadingEdge(of view: NSView) -> CGFloat {
            let rect = view.alignmentRect(forFrame: view.frame)
            return view.superview?.convert(rect, to: sidebar).minX ?? .nan
        }
        let workspacesHeader = try XCTUnwrap(labels.first { $0.stringValue == "WORKSPACES" })
        let table = try XCTUnwrap(descendants(of: NSTableView.self, in: sidebar).first)
        let rowIcon = try XCTUnwrap(descendants(of: NSImageView.self, in: table).first)
        XCTAssertEqual(leadingEdge(of: workspacesHeader), leadingEdge(of: rowIcon), accuracy: 2, "標題與列圖示同一條左側線")
    }

    // MARK: - 鍵盤入口

    func testFocusWorkspaceListExpandsSidebarAndMovesKeyboardFocus() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        controller.toggleFocusMode(nil)
        waitForLayout()
        XCTAssertFalse(controller.isSidebarVisible)

        controller.focusWorkspaceList(nil)

        XCTAssertFalse(controller.isFocusModeOn, "在 Focus Mode 中先離開，之後才不會又被收起")
        XCTAssertTrue(controller.isSidebarVisible, "Sidebar 收起時先展開")
        XCTAssertTrue(window.firstResponder is NSTableView, "鍵盤焦點在 Workspace 清單")
    }

    func testWorkspaceMenuHasKeyboardEntriesForProjectsAndWorktrees() throws {
        let workspaceMenu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "Workspace" }?.submenu)
        let entries = workspaceMenu.items.map { ($0.title, $0.keyEquivalent, $0.keyEquivalentModifierMask) }
        XCTAssertTrue(entries.contains { $0.0 == "從 Project 開啟…" && $0.1 == "o" && $0.2 == [.command, .shift] })
        XCTAssertTrue(entries.contains { $0.0 == "從 Worktree 開啟…" && $0.1 == "o" && $0.2 == [.command, .option] })
        XCTAssertTrue(entries.contains { $0.0 == "移到 Workspace 清單" && $0.1 == "l" && $0.2 == [.command, .shift] })
    }

    /// 新任務的入口是任務選單（⇧⌘N），Sidebar 不再有按鈕；Worktrees 選單只列既有的 worktree。
    func testNewTaskMenuItemIsTheEntryPoint() throws {
        let taskMenu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "任務" }?.submenu)
        let item = try XCTUnwrap(taskMenu.items.first { $0.title == "新任務…" })
        XCTAssertEqual(item.keyEquivalent, "n")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertEqual(item.action, #selector(MainWindowController.newTask(_:)))

        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (_, window) = try makeController(manager)
        XCTAssertFalse(
            descendants(of: NSButton.self, in: window.contentView).contains { $0.action == #selector(MainWindowController.newTask(_:)) },
            "畫面上沒有新任務按鈕")

        let worktree = GitWorktree(path: "/work/app", branch: "main")
        for worktrees in [[], [worktree]] {
            let worktreesMenu = WorkspaceSidebarViewController(manager: manager).makeWorktreesMenu(worktrees)
            XCTAssertFalse(worktreesMenu.items.contains { $0.action == #selector(MainWindowController.newTask(_:)) },
                           "新任務只放在選單列，Worktrees 選單不重複")
            XCTAssertFalse(worktreesMenu.items.contains { $0.title == "建立新的 worktree 尚未支援" })
            XCTAssertEqual(worktreesMenu.items.last?.isSeparatorItem, false, "清單最後不留多餘的分隔線")
        }
    }

    // MARK: - 無障礙

    func testTabStripAnnouncesAttentionAndWhichTabCloses() throws {
        let strip = TabStripView()
        let first = TabID()
        strip.update(items: [
            TabStripView.Item(id: first, title: "Backend", status: .waiting),
            TabStripView.Item(id: TabID(), title: "Frontend", status: .running),
        ], selectedID: first)
        let buttons = descendants(of: NSButton.self, in: strip)

        XCTAssertEqual(strip.accessibilityRole(), .tabGroup)
        XCTAssertTrue(buttons.contains {
            $0.title == "1 Backend" && $0.accessibilityLabel() == "Backend，輪到你"
                && $0.accessibilityRole() == .radioButton && $0.state == .on
        }, "狀態以語音標籤表達，不把符號寫進標題；Tab 以選項按鈕呈現")
        XCTAssertTrue(buttons.contains { $0.title == "2 Frontend" && $0.accessibilityLabel() == "Frontend" },
                      "執行中是常態，不另外標示")
        XCTAssertTrue(buttons.contains { $0.accessibilityLabel() == "關閉 Tab：Frontend" })
        let closeBackend = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "關閉 Tab：Backend" })
        let closeFrontend = try XCTUnwrap(buttons.first { $0.accessibilityLabel() == "關閉 Tab：Frontend" })
        XCTAssertEqual(closeBackend.alphaValue, 1, "選取中的 Tab 一律顯示關閉按鈕")
        XCTAssertEqual(closeFrontend.alphaValue, 0, "其他 Tab 滑鼠移入才顯示")
    }

    /// 切換 Workspace 時重用 Tab View：換一組數量相同的 Tab，按鈕還是同一批，只有內容跟著換。
    func testTabStripReusesTabViewsWhenItemsChange() throws {
        let strip = TabStripView()
        let first = TabID()
        strip.update(items: [
            TabStripView.Item(id: first, title: "Backend", status: .running),
            TabStripView.Item(id: TabID(), title: "Frontend", status: .running),
        ], selectedID: first)
        let before = descendants(of: NSButton.self, in: strip).filter { $0.accessibilityRole() == .radioButton }

        let other = TabID()
        strip.update(items: [
            TabStripView.Item(id: TabID(), title: "Docs", status: .exited),
            TabStripView.Item(id: other, title: "Server", status: .running),
        ], selectedID: other)
        let after = descendants(of: NSButton.self, in: strip).filter { $0.accessibilityRole() == .radioButton }

        XCTAssertEqual(after.count, 2)
        XCTAssertTrue(zip(before, after).allSatisfy { $0 === $1 }, "沿用原本的 Tab View，不重新建立")
        XCTAssertEqual(after.map(\.title), ["1 Docs", "2 Server"])
        XCTAssertEqual(after.map(\.state), [.off, .on], "選取狀態跟著新的內容")
        XCTAssertEqual(after.first?.accessibilityLabel(), "Docs，已結束")
    }

    /// 切到別的 Workspace 再切回來，標題列是重用的，不會越切越多。
    func testSwitchingWorkspacesReusesPaneHeaders() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let (_, window) = try makeController(manager)
        func headers() -> [PaneHeaderView] { descendants(of: PaneHeaderView.self, in: window.contentView) }

        manager.selectWorkspace(atIndex: 0)
        let original = try XCTUnwrap(headers().first { !$0.isHidden })
        manager.selectWorkspace(atIndex: 1)
        manager.selectWorkspace(atIndex: 0)

        XCTAssertEqual(headers().count, 1, "切換 Workspace 不另外建立標題列")
        XCTAssertTrue(headers().first === original)
        let pane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        XCTAssertEqual(original.identifier?.rawValue, pane.description, "標題列對應到目前的窗格")
    }

    /// Sidebar 拖曳排序：只接受清單內拖來的列，放到列上時改成插在那一列之前，放開後順序與 ⌘N 跟著換。
    func testDraggingWorkspaceRowReordersSidebar() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let other = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        manager.selectWorkspace(app)
        let (_, window) = try makeController(manager)
        let table = try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
        let dataSource = try XCTUnwrap(table.dataSource)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexDragTest-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        /// 模擬從第 `row` 列開始拖曳：把那一列寫進剪貼簿。
        func drag(row: Int, source: Any?) throws -> FakeDraggingInfo {
            let writer = try XCTUnwrap(dataSource.tableView?(table, pasteboardWriterForRow: row), "列可以拖曳")
            pasteboard.clearContents()
            pasteboard.writeObjects([writer])
            return FakeDraggingInfo(pasteboard: pasteboard, source: source)
        }
        func texts(inRow row: Int) -> [String] {
            descendants(of: NSTextField.self, in: table.view(atColumn: 0, row: row, makeIfNecessary: true))
                .filter { !$0.isHidden }.map(\.stringValue)
        }

        let outside = try drag(row: 0, source: nil)
        XCTAssertEqual(dataSource.tableView?(table, validateDrop: outside, proposedRow: 2, proposedDropOperation: .above), [],
                       "不是從清單拖來的不接受")

        let appDrag = try drag(row: 0, source: table)
        XCTAssertEqual(dataSource.tableView?(table, validateDrop: appDrag, proposedRow: 2, proposedDropOperation: .above), .move)
        XCTAssertTrue(dataSource.tableView?(table, acceptDrop: appDrag, row: 2, dropOperation: .above) ?? false)
        XCTAssertEqual(manager.workspaces.map(\.id), [other, app], "App 拖到最後")
        XCTAssertEqual(manager.selectedWorkspace?.id, app, "拖曳不切換 Workspace")
        XCTAssertTrue(Set(texts(inRow: 0)).isSuperset(of: ["Other", "⌘1"]), "Sidebar 重新排列，⌘N 跟著新的位置")
        XCTAssertTrue(Set(texts(inRow: 1)).isSuperset(of: ["App", "⌘2"]))

        let backDrag = try drag(row: 1, source: table)
        XCTAssertTrue(dataSource.tableView?(table, acceptDrop: backDrag, row: 0, dropOperation: .on) ?? false)
        XCTAssertEqual(manager.workspaces.map(\.id), [app, other], "放到列上等同插在那一列之前")
    }

    /// 把終端機拖到 Sidebar 的另一個 Workspace 上：放在列與列之間時改成放到下面那一列上，
    /// 不能放回自己所在的 Workspace；放開後搬過去並切到目標。
    func testDroppingTerminalOnSidebarRowMovesItToThatWorkspace() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let other = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        manager.selectWorkspace(app)
        let (_, window) = try makeController(manager)
        let table = try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })
        let dataSource = try XCTUnwrap(table.dataSource)
        let header = try XCTUnwrap(descendants(of: PaneHeaderView.self, in: window.contentView).first { !$0.isHidden })
        XCTAssertTrue(header is NSDraggingSource, "窗格標題列可以拖曳")
        let tabsItem = try XCTUnwrap(window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem })
        XCTAssertTrue(descendants(of: NSButton.self, in: tabsItem.view)
            .contains { $0.accessibilityRole() == .radioButton && $0 is NSDraggingSource }, "標題列裡的 Tab 可以拖曳")

        let pane = try XCTUnwrap(manager.workspace(app)?.selectedTab?.activePaneID)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexDragTest-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([TerminalTransfer.pane(pane).pasteboardItem])
        XCTAssertEqual(TerminalTransfer(pasteboard: pasteboard), .pane(pane))
        let drag = FakeDraggingInfo(pasteboard: pasteboard, source: header)

        XCTAssertEqual(dataSource.tableView?(table, validateDrop: drag, proposedRow: 0, proposedDropOperation: .on), [],
                       "不能放回自己所在的 Workspace")
        XCTAssertEqual(dataSource.tableView?(table, validateDrop: drag, proposedRow: 1, proposedDropOperation: .on), .move)
        XCTAssertEqual(dataSource.tableView?(table, validateDrop: drag, proposedRow: 2, proposedDropOperation: .above), .move,
                       "放在清單最後面時算是放到最後一列上")

        XCTAssertTrue(dataSource.tableView?(table, acceptDrop: drag, row: 1, dropOperation: .on) ?? false)
        XCTAssertEqual(manager.workspace(app)?.tabs.count, 0)
        XCTAssertEqual(manager.workspace(other)?.tabs.count, 2, "變成 Other 的新 Tab")
        XCTAssertEqual(manager.selectedWorkspace?.id, other, "放開後切到目標 Workspace")
        XCTAssertEqual(manager.workspaces.map(\.id), [app, other], "不是排序，Workspace 順序不變")
    }

    /// 把另一個 Tab 的窗格拖到目前窗格的下緣：出現下半部的預覽框，放開後上下堆疊；拖到自己身上不接受。
    func testDroppingPaneOnTerminalAreaEdgeStacksIt() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let firstTab = try XCTUnwrap(manager.workspace(app)?.selectedTab)
        manager.newTab(in: app)
        let movedPane = try XCTUnwrap(manager.workspace(app)?.selectedTab?.activePaneID)
        manager.selectTab(firstTab.id, in: app)
        let (_, window) = try makeController(manager)
        let area = try XCTUnwrap(descendants(of: TerminalAreaView.self, in: window.contentView).first)
        area.layoutSubtreeIfNeeded()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexDragTest-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        func drag(_ transfer: TerminalTransfer, toAreaPoint point: NSPoint) -> FakeDraggingInfo {
            pasteboard.clearContents()
            pasteboard.writeObjects([transfer.pasteboardItem])
            return FakeDraggingInfo(pasteboard: pasteboard, source: nil, location: area.convert(point, to: nil))
        }
        let nearBottom = NSPoint(x: area.bounds.midX, y: area.bounds.maxY - 20)

        XCTAssertEqual(area.draggingUpdated(drag(.pane(firstTab.activePaneID), toAreaPoint: nearBottom)), [],
                       "不能放在自己旁邊")
        let subviewCount = area.subviews.count
        let paneDrag = drag(.pane(movedPane), toAreaPoint: nearBottom)
        XCTAssertEqual(area.draggingUpdated(paneDrag), .move)
        XCTAssertEqual(area.subviews.count, subviewCount + 1, "出現預覽框")
        let preview = try XCTUnwrap(area.subviews.last)
        XCTAssertGreaterThan(preview.frame.minY, area.bounds.midY - 1, "預覽框在下半部（容器是左上角原點）")

        XCTAssertTrue(area.performDragOperation(paneDrag))
        XCTAssertNil(preview.superview, "放開後預覽框消失")
        let tab = try XCTUnwrap(manager.workspace(app)?.selectedTab)
        XCTAssertEqual(manager.workspace(app)?.tabs.count, 1, "搬空的 Tab 關閉")
        XCTAssertEqual(tab.layout.paneIDs, [firstTab.activePaneID, movedPane])
        guard case .split(let axis, _, _, _) = tab.layout.root else { return XCTFail("應該產生分割節點") }
        XCTAssertEqual(axis, .vertical, "放在下緣是上下堆疊")
    }

    /// 拖到 Tab 列：插在游標所在的兩個 Tab 之間；停在別的 Tab 上一下就切過去，好接著放進它的窗格旁。
    func testDroppingOnTabStripInsertsNewTabAndSpringLoadsHoveredTab() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let firstTab = try XCTUnwrap(manager.workspace(app)?.selectedTab)
        manager.split(firstTab.activePaneID, placement: .right, in: app)
        let splitPane = try XCTUnwrap(manager.workspace(app)?.selectedTab?.activePaneID)
        manager.newTab(in: app)
        let secondTab = try XCTUnwrap(manager.workspace(app)?.selectedTab)
        let (_, window) = try makeController(manager)
        let tabsItem = try XCTUnwrap(window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem })
        let strip = try XCTUnwrap(descendants(of: TabStripView.self, in: tabsItem.view).first)
        strip.layoutSubtreeIfNeeded()
        let tabButtons = descendants(of: NSButton.self, in: strip).filter { $0.accessibilityRole() == .radioButton }
        XCTAssertEqual(tabButtons.count, 2)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexDragTest-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        func drag(_ transfer: TerminalTransfer, toStripPoint point: NSPoint) -> FakeDraggingInfo {
            pasteboard.clearContents()
            pasteboard.writeObjects([transfer.pasteboardItem])
            return FakeDraggingInfo(pasteboard: pasteboard, source: nil, location: strip.convert(point, to: nil))
        }
        func center(of button: NSButton) -> NSPoint {
            let frame = strip.convert(button.bounds, from: button)
            return NSPoint(x: frame.midX, y: frame.midY)
        }

        // 停在第一個 Tab 上（目前選取第二個）：等一下就切到第一個 Tab。
        let hoverDrag = drag(.tab(secondTab.id), toStripPoint: center(of: tabButtons[0]))
        XCTAssertEqual(strip.draggingUpdated(hoverDrag), .move)
        XCTAssertEqual(manager.workspace(app)?.selectedTabID, secondTab.id, "還沒停夠久不切換")
        RunLoop.main.run(until: Date().addingTimeInterval(TabStripView.springLoadDelay + 0.3))
        XCTAssertEqual(manager.workspace(app)?.selectedTabID, firstTab.id, "停留後切到游標下的 Tab")
        strip.draggingExited(hoverDrag)

        // 窗格放在第一個 Tab 的左半邊：插在最前面變成新 Tab。
        let firstFrame = strip.convert(tabButtons[0].bounds, from: tabButtons[0])
        let paneDrag = drag(.pane(splitPane), toStripPoint: NSPoint(x: firstFrame.minX + 2, y: firstFrame.midY))
        XCTAssertEqual(strip.draggingUpdated(paneDrag), .move)
        XCTAssertTrue(strip.performDragOperation(paneDrag))
        let tabs = try XCTUnwrap(manager.workspace(app)?.tabs)
        XCTAssertEqual(tabs.count, 3)
        XCTAssertEqual(tabs[0].layout.paneIDs, [splitPane], "新 Tab 插在最前面")
        XCTAssertEqual(Array(tabs.map(\.id).dropFirst()), [firstTab.id, secondTab.id])
        XCTAssertEqual(manager.workspace(app)?.selectedTabID, tabs[0].id)
    }

    /// 工具列的通知 icon 在 Git 與 Inspector 中間：有提示時換成強調色，選單列出提示，點一筆切到那個終端機。
    func testNotificationsToolbarItemListsAttentionAndRevealsTerminal() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let appSession = try XCTUnwrap(engine.createdSessions.last)
        appSession.simulateTitleChange("claude")
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let (controller, window) = try makeController(manager)

        let identifiers = try XCTUnwrap(window.toolbar?.flattenedItems).map(\.itemIdentifier)
        let gitIndex = try XCTUnwrap(identifiers.firstIndex(of: MainWindowController.gitHistoryToolbarItem))
        XCTAssertEqual(identifiers[gitIndex + 1], MainWindowController.notificationsToolbarItem)
        XCTAssertEqual(identifiers[gitIndex + 2].rawValue, "Splex.inspector")
        let item = try XCTUnwrap(window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.notificationsToolbarItem })
        XCTAssertFalse(item.isBordered, "跟其他工具列 icon 一樣沒有背景")
        XCTAssertFalse(item is NSMenuToolbarItem, "下拉選單型的項目 icon 會被畫得比較小，跟 Git、Inspector 不一致")
        XCTAssertNotNil(item.action, "點下去彈出通知列表")
        XCTAssertEqual(item.image?.accessibilityDescription, "需要注意")
        let menu = controller.attentionMenu.menu
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(menu.items.first?.title, "沒有需要注意的終端機")
        XCTAssertFalse(menu.items[0].isEnabled)

        appSession.simulateAttention(.notification(title: "Claude Code", body: "等待你的回覆"))
        XCTAssertEqual(item.image?.accessibilityDescription, "需要注意（新的 1、仍在等你 0）")
        menu.delegate?.menuNeedsUpdate?(menu)
        let entryIndex = try XCTUnwrap(menu.items.firstIndex { $0.isEnabled && $0.representedObject != nil }, "跳過停用的分段標題")
        let entry = menu.items[entryIndex]
        XCTAssertTrue(entry.title.contains("App · claude") && entry.title.contains("等待你的回覆"), entry.title)

        menu.performActionForItem(at: entryIndex)
        XCTAssertEqual(manager.selectedWorkspace?.id, app, "點一筆切到那個終端機")
        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertEqual(item.image?.accessibilityDescription, "需要注意")
    }

    func testToolbarItemDescribesNewAndStillWaitingCounts() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let appSession = try XCTUnwrap(engine.createdSessions.last)
        let other = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let (_, window) = try makeController(manager)
        let item = try XCTUnwrap(window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.notificationsToolbarItem })
        XCTAssertEqual(item.label, "需要注意")
        XCTAssertEqual(item.toolTip, "需要注意")

        appSession.simulateAttention(.bell)
        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: try sessionID(of: other, in: manager))

        XCTAssertEqual(item.toolTip, "需要注意（新的 1、仍在等你 1）")
        XCTAssertEqual(item.image?.accessibilityDescription, "需要注意（新的 1、仍在等你 1）")

        manager.setAgentWaiting(nil, for: try sessionID(of: other, in: manager))
        XCTAssertTrue(manager.revealSession(try sessionID(of: app, in: manager)))
        XCTAssertEqual(item.toolTip, "需要注意")
    }

    func testKeyboardInvokedListAnchorsAtContentTopRight() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        var presented: (menu: NSMenu, point: NSPoint, view: NSView?)?
        controller.presentAttentionMenu = { presented = ($0, $1, $2) }

        XCTAssertTrue(NSApp.sendAction(#selector(MainWindowController.showAttentionMenu(_:)), to: controller, from: nil))

        let shown = try XCTUnwrap(presented)
        XCTAssertTrue(shown.view === window.contentView)
        XCTAssertEqual(shown.point.y, window.contentLayoutRect.maxY - Spacing.small)
        XCTAssertLessThanOrEqual(shown.point.x + shown.menu.size.width, window.contentLayoutRect.maxX)
    }

    func testToolbarClickedListUsesMouseLocation() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        let item = try XCTUnwrap(window.toolbar?.flattenedItems.first { $0.itemIdentifier == MainWindowController.notificationsToolbarItem })
        var presented: (point: NSPoint, view: NSView?)?
        controller.presentAttentionMenu = { _, point, view in presented = (point, view) }

        controller.showAttentionMenu(item)

        let shown = try XCTUnwrap(presented)
        XCTAssertNil(shown.view)
        XCTAssertEqual(shown.point, NSEvent.mouseLocation)
    }

    /// ⌘1～⌘9、⌃1～⌃9 在選單之前處理；多按了其他修飾鍵或數字 0 不算。
    func testNumberKeyShortcutRecognizesModifierDigits() throws {
        func event(_ characters: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: 0))
        }
        func number(_ characters: String, _ modifiers: NSEvent.ModifierFlags,
                    expecting modifier: NSEvent.ModifierFlags) throws -> Int? {
            NumberKeyShortcut.number(for: try event(characters, modifiers), modifier: modifier)
        }
        XCTAssertEqual(try number("2", .command, expecting: .command), 2)
        XCTAssertEqual(try number("9", [.command, .capsLock], expecting: .command), 9)
        XCTAssertNil(try number("2", [.command, .shift], expecting: .command))
        XCTAssertNil(try number("0", .command, expecting: .command))
        XCTAssertNil(try number("2", [], expecting: .command))

        XCTAssertEqual(try number("3", .control, expecting: .control), 3)
        XCTAssertNil(try number("3", .command, expecting: .control), "⌘ 數字是 Workspace，不是 Tab")
        XCTAssertNil(try number("3", .control, expecting: .command), "⌃ 數字是 Tab，不是 Workspace")
        XCTAssertNil(try number("3", [.control, .command], expecting: .control))
    }

    /// 從 App 的事件分派送出 ⌘2：不經過選單也會切到第 2 個 Workspace。
    func testCommandDigitSwitchesWorkspaceWithoutMenu() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        manager.selectWorkspace(atIndex: 0)
        let (_, window) = try makeController(manager)

        let savedMenu = NSApp.mainMenu
        NSApp.mainMenu = nil
        defer { NSApp.mainMenu = savedMenu }
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "2", charactersIgnoringModifiers: "2",
            isARepeat: false, keyCode: 19))
        NSApp.sendEvent(event)

        XCTAssertEqual(manager.selectedWorkspace?.name, "Other", "沒有選單時 ⌘2 也能切換")
    }

    /// 從 App 的事件分派送出 ⌃2：不經過選單也會切到目前 Workspace 的第 2 個 Tab，不切換 Workspace。
    func testControlDigitSwitchesTabWithoutMenu() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        manager.selectWorkspace(atIndex: 0)
        let firstTab = try XCTUnwrap(manager.workspace(id)?.selectedTabID)
        manager.newTab(in: id)
        let secondTab = try XCTUnwrap(manager.workspace(id)?.selectedTabID)
        manager.selectTab(firstTab, in: id)
        let (_, window) = try makeController(manager)

        let savedMenu = NSApp.mainMenu
        NSApp.mainMenu = nil
        defer { NSApp.mainMenu = savedMenu }
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "2", charactersIgnoringModifiers: "2",
            isARepeat: false, keyCode: 19))
        NSApp.sendEvent(event)

        XCTAssertEqual(manager.selectedWorkspace?.id, id, "⌃2 不切換 Workspace")
        XCTAssertEqual(manager.workspace(id)?.selectedTabID, secondTab, "沒有選單時 ⌃2 也能切換 Tab")
    }

    // MARK: - 選單動作

    func testAppearanceItemsSelectMode() throws {
        let savedMode = AppearanceMode.current
        defer { AppearanceMode.select(savedMode) }
        let (controller, _) = try makeController(makeManager())
        let viewMenu = try XCTUnwrap(MainMenu.make().items.first { $0.title == "顯示方式" }?.submenu)
        let items = viewMenu.items.filter { $0.title.hasPrefix("外觀：") }
        XCTAssertEqual(items.count, AppearanceMode.allCases.count)

        for (index, mode) in AppearanceMode.allCases.enumerated() {
            let item = items[index]
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: controller, from: item))
            XCTAssertEqual(AppearanceMode.current, mode)
            for other in items { _ = controller.validateMenuItem(other) }
            XCTAssertEqual(items.filter { $0.state == .on }.map(\.title), [item.title], "只有選中的外觀打勾")
        }
    }

    func testResizeAndEqualizeMenuActions() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let firstPane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        manager.split(firstPane, placement: .right, in: id)
        manager.setActivePane(firstPane, in: id)
        let (controller, window) = try makeController(manager)
        window.contentView?.layoutSubtreeIfNeeded()

        func ratio() throws -> Double {
            try XCTUnwrap(manager.workspace(id)?.selectedTab?.layout.ratio(at: []))
        }
        XCTAssertEqual(try ratio(), 0.5, accuracy: 0.0001)

        let rightIndex = try XCTUnwrap(PaneDirection.allCases.firstIndex(of: .right))
        let resizeItem = NSMenuItem(title: "分隔線往右移", action: #selector(MainWindowController.resizePane(_:)), keyEquivalent: "")
        resizeItem.tag = rightIndex
        controller.resizePane(resizeItem)
        XCTAssertGreaterThan(try ratio(), 0.5, "分隔線往右移，左邊的窗格變寬")

        controller.equalizePanes(nil)
        XCTAssertEqual(try ratio(), 0.5, accuracy: 0.0001)
    }

    func testCloseWorkspaceMenuEnabledOnlyWithRunningSessions() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, _) = try makeController(manager)
        let item = NSMenuItem(title: "關閉 Workspace", action: #selector(MainWindowController.closeWorkspace(_:)), keyEquivalent: "")

        XCTAssertTrue(controller.validateMenuItem(item), "有執行中的終端機時可以關閉")
        manager.terminateSessions(in: id)
        XCTAssertFalse(controller.validateMenuItem(item), "全部結束後不能再關閉")
        let pane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.restartSession(in: pane, workspaceID: id)
        XCTAssertTrue(controller.validateMenuItem(item))
    }

    // MARK: - 終端機主題、Sidebar 選取列、Projects／Worktrees 選單

    /// 切換淺色／深色後終端機換了主題，窗格背景與外觀要跟著換，標題列文字才不會深字配深底。
    func testTerminalThemeChangeUpdatesPaneBackground() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        let terminalArea = try XCTUnwrap(descendants(of: TerminalAreaView.self, in: window.contentView).first)

        let dark = NSColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1)
        controller.applyTerminalTheme(TerminalTheme(background: dark))
        XCTAssertEqual(terminalArea.paneBackground, dark)
        XCTAssertEqual(terminalArea.appearance?.name, .darkAqua, "深色背景用深色外觀的文字顏色")

        let light = NSColor(srgbRed: 0.98, green: 0.96, blue: 0.9, alpha: 1)
        controller.applyTerminalTheme(TerminalTheme(background: light))
        XCTAssertEqual(terminalArea.paneBackground, light)
        XCTAssertEqual(terminalArea.appearance?.name, .aqua, "淺色背景用淺色外觀的文字顏色")
    }

    /// 只有選取列顯示 Chrome 卡片，Sidebar 取得焦點時文字仍不反白。
    func testSelectedSidebarRowIsNeutralCard() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let (_, window) = try makeController(manager)
        window.layoutIfNeeded()

        let rows = descendants(of: WorkspaceTableRowView.self, in: window.contentView)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.filter(\.isShowingCard).count, 1, "只有選取列是卡片")
        let selected = try XCTUnwrap(rows.first(where: \.isSelected))
        XCTAssertTrue(selected.isShowingCard)
        selected.isEmphasized = true
        XCTAssertEqual(selected.interiorBackgroundStyle, .normal, "卡片文字不反白")
        for (name, expected) in [(NSAppearance.Name.aqua, NSColor.white),
                                 (.darkAqua, NSColor(srgbRed: 20/255, green: 26/255, blue: 36/255, alpha: 1))] {
            selected.appearance = NSAppearance(named: name)
            let card = try XCTUnwrap(selected.subviews.flatMap(\.subviews).first {
                $0.layer?.cornerRadius == SidebarTableRowView.cornerRadius
            })
            let fill = try XCTUnwrap(card.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)))
            XCTAssertEqual(fill.resolvedSRGB, expected.resolvedSRGB)
        }
    }

    func testWorkspacesHeaderUsesMonospacedSectionStyle() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let (controller, window) = try makeController(manager)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: 1280, height: 720))
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController as? WorkspaceSidebarViewController)
        let workspaces = try XCTUnwrap(descendants(of: NSTextField.self, in: sidebar.view)
            .first { $0.stringValue == "WORKSPACES" && !$0.isHiddenOrHasHiddenAncestor })
        let attributes = workspaces.attributedStringValue.attributes(at: 0, effectiveRange: nil)
        XCTAssertEqual(attributes[.font] as? NSFont, NSFont.monospacedSystemFont(ofSize: 11, weight: .regular))
        XCTAssertEqual(attributes[.kern] as? Double, 1.5)
        XCTAssertEqual(attributes[.foregroundColor] as? NSColor, .secondaryLabelColor)

        controller.toggleInspectorPanel(nil)
        waitForLayout()
        let heading = try XCTUnwrap(descendants(of: NSTextField.self, in: try inspectorView(in: window))
            .first { $0.stringValue == "AI 窗格" && !$0.isHiddenOrHasHiddenAncestor })
        let headingAttributes = heading.attributedStringValue.attributes(at: 0, effectiveRange: nil)
        XCTAssertEqual(headingAttributes[.font] as? NSFont, NSFont.systemFont(ofSize: 12, weight: .semibold))
        XCTAssertEqual(headingAttributes[.kern] as? Double, 0.4)
        XCTAssertEqual(headingAttributes[.foregroundColor] as? NSColor, .secondaryLabelColor)
    }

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

    /// 焦點在終端機 View 裡的文字框時，重繪畫面不能把焦點搶回終端機 View 本身（例如之後的搜尋列）。
    func testReloadKeepsFocusInsideActiveTerminal() throws {
        engine.makeView = { FocusableView() }
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (_, window) = try makeController(manager)
        waitForLayout()
        let session = try XCTUnwrap(engine.createdSessions.last)
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 22))
        session.view.addSubview(textField)
        XCTAssertTrue(window.makeFirstResponder(textField))

        try contentController(of: window).reload()

        let responder = window.firstResponder as? NSView
        XCTAssertEqual(responder?.isDescendant(of: session.view), true, "焦點仍在作用中終端機的 View 裡")
        XCTAssertFalse(responder === session.view, "不能被搶回終端機 View 本身")
    }

    /// 跟 Ghostty 一樣，放進版面的 View 不接受焦點、focusView 在它裡面：焦點要交給 focusView，
    /// 交給外層的 View 會失敗，終端機就打不了字。
    func testFocusActiveTerminalUsesFocusView() throws {
        engine.makeFocusView = { FocusableView() }
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let (_, window) = try makeController(manager)
        waitForLayout()
        let session = try XCTUnwrap(engine.createdSessions.last)
        XCTAssertFalse(session.focusView === session.view, "focusView 與放進版面的 View 不同")
        XCTAssertFalse(session.view.acceptsFirstResponder, "外層的 View 不接受焦點")
        window.makeFirstResponder(nil)

        try contentController(of: window).focusActiveTerminal(force: true)

        XCTAssertTrue(window.firstResponder === session.focusView, "焦點移到 Session 的 focusView")
    }

    // MARK: - 需要注意的提示

    /// 作用中窗格在跑、另一個窗格的 claude 仍在等你（提示已看過）：Tab 旗標仍是 WAIT。
    func testTabFlagShowsWaitingAgentInInactivePane() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let first = try XCTUnwrap(manager.workspace(app)?.selectedTab?.activePaneID)
        manager.split(first, placement: .right, in: app)
        let tab = try XCTUnwrap(manager.workspace(app)?.selectedTab)
        let second = try XCTUnwrap(tab.layout.paneIDs.first { $0 != first })
        manager.setActivePane(first, in: app)
        let (_, window) = try makeController(manager)
        let strip = try XCTUnwrap(try contentController(of: window).tabStripView as? TabStripView)
        XCTAssertEqual(strip.items.first?.status, .running)

        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: try XCTUnwrap(tab.paneSessions[second]))

        XCTAssertEqual(manager.attentionCount, 0, "沒有提示，只有 claude 仍在等")
        XCTAssertEqual(strip.items.first?.status, .waiting)
        XCTAssertTrue(manager.tabNeedsAttention(tab.id, in: app))
    }

    /// 沒有提示、也沒有 claude 在等時，Tab 旗標看作用中窗格，所以作用中窗格結束的 EXIT 保留；
    /// 其他窗格的 claude 在等你時改取彙總（WAIT），不等了再回到 EXIT。
    func testTabFlagKeepsExitOfActivePane() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let first = try XCTUnwrap(manager.workspace(app)?.selectedTab?.activePaneID)
        manager.split(first, placement: .right, in: app)
        let second = try XCTUnwrap(manager.workspace(app)?.selectedTab?.layout.paneIDs.first { $0 != first })
        manager.terminateSessions(in: app)
        manager.restartSession(in: second, workspaceID: app)
        manager.setActivePane(first, in: app)
        let (_, window) = try makeController(manager)
        let strip = try XCTUnwrap(try contentController(of: window).tabStripView as? TabStripView)
        XCTAssertEqual(strip.items.first?.status, .exited, "作用中窗格已結束，另一個還在跑")

        let secondSession = try XCTUnwrap(manager.workspace(app)?.selectedTab?.paneSessions[second])
        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: secondSession)
        XCTAssertEqual(strip.items.first?.status, .waiting)

        manager.setAgentWaiting(nil, for: secondSession)
        XCTAssertEqual(strip.items.first?.status, .exited)
    }

    /// 子代理失敗也進需要注意：⇧⌘U 跳到它所在的終端機，清單的標題寫出失敗的子代理名稱。
    func testJumpAndMenuReachSubagentFailure() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let appSession = try XCTUnwrap(engine.createdSessions.last)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let (controller, _) = try makeController(manager)
        XCTAssertTrue(manager.raiseAgentAlert(.failed(agentID: "a1", name: "lint", reason: nil), for: try sessionID(of: app, in: manager)))

        let menu = controller.attentionMenu.menu
        controller.attentionMenu.menuNeedsUpdate(menu)
        XCTAssertTrue(menu.items.contains { $0.title.contains("子代理失敗：lint") }, menu.items.map(\.title).joined())

        XCTAssertTrue(NSApp.sendAction(#selector(MainWindowController.jumpToAttention(_:)), to: controller, from: nil))
        XCTAssertEqual(manager.selectedWorkspace?.id, app)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.activePaneID,
                       manager.workspace(app)?.selectedTab?.paneSessions.first { $0.value == (try? sessionID(of: app, in: manager)) }?.key)
        XCTAssertEqual(manager.attentionCount, 0)
    }

    /// 背景 Workspace 的回答完成：Sidebar 列變成 WAIT（黃色實心圓）。
    func testAnsweredNoticeShowsWaitInSidebar() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let (_, window) = try makeController(manager)
        waitForLayout()
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController.view)
        func sidebarBadges() -> [StatusBadge] { descendants(of: StatusBadge.self, in: sidebar) }
        XCTAssertFalse(sidebarBadges().contains { $0.status == .waiting }, "還沒有提示時沒有 WAIT")

        XCTAssertTrue(manager.raiseAgentAlert(.answered("改好了", at: Date()), for: try sessionID(of: app, in: manager)))
        window.contentView?.layoutSubtreeIfNeeded()

        let badge = try XCTUnwrap(sidebarBadges().first { $0.status == .waiting }, "背景列顯示 WAIT")
        XCTAssertEqual(badge.symbolName, "circle.fill")
    }

    /// Dock 數字只算還沒看過的提示；點開一個就少一個。
    func testDockBadgeCountsUnseenNoticesOnly() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let appSession = try XCTUnwrap(engine.createdSessions.last)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let otherSession = try XCTUnwrap(engine.createdSessions.last)
        _ = try manager.createWorkspace(name: "Third", workingDirectory: "/work/app", linkToProject: false)
        _ = try makeController(manager)

        appSession.simulateAttention(.bell)
        otherSession.simulateAttention(.bell)
        XCTAssertEqual(NSApp.dockTile.badgeLabel, "2")

        XCTAssertTrue(manager.revealSession(try sessionID(of: app, in: manager)))
        XCTAssertEqual(NSApp.dockTile.badgeLabel, "1")
    }

    /// 從需要注意清單跳過去時，Git 歷史開著要先收起來，焦點才會回到那個終端機。
    func testJumpToAttentionMenuActionClosesGitHistory() throws {
        engine.makeFocusView = { FocusableView() }
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let appSession = try XCTUnwrap(engine.createdSessions.last)
        let (controller, window) = try makeController(manager)
        controller.toggleGitHistory(nil)
        XCTAssertTrue(controller.isGitHistoryVisible)
        let other = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        XCTAssertEqual(manager.selectedWorkspace?.id, other)
        XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: try sessionID(of: app, in: manager)))

        XCTAssertTrue(NSApp.sendAction(#selector(MainWindowController.jumpToAttention(_:)), to: controller, from: nil))

        XCTAssertEqual(manager.selectedWorkspace?.id, app)
        XCTAssertFalse(controller.isGitHistoryVisible)
        waitForLayout()
        XCTAssertEqual((window.firstResponder as? NSView)?.isDescendant(of: appSession.view), true)
    }

    /// 點 Sidebar 切走再切回來時焦點留在 Workspace 清單，不在 Git 歷史裡，Esc 仍要能關閉 Git 歷史並回到終端機。
    func testEscapeClosesGitHistoryWhenFocusStayedInSidebarAfterSwitchingBack() throws {
        engine.makeFocusView = { FocusableView() }
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let appSession = try XCTUnwrap(engine.createdSessions.last)
        let (controller, window) = try makeController(manager)
        controller.toggleGitHistory(nil)
        let other = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        controller.focusWorkspaceList(nil)
        manager.selectWorkspace(other)
        manager.selectWorkspace(app)
        XCTAssertTrue(controller.isGitHistoryVisible)
        let sidebarList = try XCTUnwrap(window.firstResponder as? NSTableView, "切回來後焦點還在 Workspace 清單")

        // 測試行程不在前景，`window.sendEvent` 送的 Esc 不會轉換，比照 ReviewFeedbackFlowTests 從 first responder 送出。
        sidebarList.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        XCTAssertFalse(controller.isGitHistoryVisible)
        waitForLayout()
        XCTAssertEqual((window.firstResponder as? NSView)?.isDescendant(of: appSession.view), true)

        // Git 歷史已關閉時 Esc 照常往下傳，不會又把它打開。
        controller.cancelOperation(nil)
        XCTAssertFalse(controller.isGitHistoryVisible)
    }

    /// 提示看過、但 claude 仍在等：⇧⌘U 仍可用；跳到它之後它就在畫面上，沒有下一個時停用。
    func testJumpMenuItemEnabledWhileAgentStillWaiting() throws {
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        _ = try manager.createWorkspace(name: "Other", workingDirectory: "/work/other", linkToProject: false)
        let (controller, _) = try makeController(manager)
        let item = NSMenuItem(
            title: "跳到下一個需要注意的終端機", action: #selector(MainWindowController.jumpToAttention(_:)),
            keyEquivalent: "")
        XCTAssertFalse(controller.validateMenuItem(item), "沒有人在等時停用")

        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: try sessionID(of: app, in: manager))

        XCTAssertEqual(manager.attentionCount, 0, "沒有還沒看的提示")
        XCTAssertTrue(controller.validateMenuItem(item), "claude 仍在等就可以跳過去")
        XCTAssertTrue(NSApp.sendAction(#selector(MainWindowController.jumpToAttention(_:)), to: controller, from: nil))
        XCTAssertEqual(manager.selectedWorkspace?.id, app)
        XCTAssertFalse(controller.validateMenuItem(item), "唯一在等的已在畫面上")
    }

    /// claude 回答完成後，任務所屬 Project 的檢查會自動開始（AgentMonitor → TaskCheckCoordinator 的接線）。
    func testTaskCheckRunsAfterAgentAnswers() async throws {
        let fixture = try ClaudeHomeFixture()
        defer { fixture.remove() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TaskCheckWiring-\(UUID().uuidString)")
        let repository = root.appendingPathComponent("repo").path
        let worktree = root.appendingPathComponent("repo.worktrees/fix-login").path
        try FileManager.default.createDirectory(atPath: repository, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: worktree, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { FileManager.default.fileExists(atPath: $0) }, locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "App", workingDirectory: repository, linkToProject: false)
        let taskWorkspace = try manager.createWorkspace(name: "Fix Login", workingDirectory: worktree, linkToProject: false)
        let session = try XCTUnwrap(engine.createdSessions.last)
        session.codingAgent = .claude
        session.foregroundProcessID = 4242
        manager.saveCheckSettings(
            ProjectCheckSettings(checks: [ProjectCheck(id: CheckID(), name: "建置", command: "make")]),
            forRepository: repository)
        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: repository, baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: worktree, workspaceID: taskWorkspace, state: .working, createdAt: Date())
        let git = FakeTaskGit()
        let tasks = TaskManager(workspaces: manager, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let runner = FakeTaskCheckRunner()
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager,
            agentSources: AgentSources(
                usage: AgentUsageHomeFixture.empty,
                activity: AgentActivitySource(home: fixture.home)),
            tasks: tasks,
            git: git, makeCheckRunner: { runner }, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        defer { controller.taskChecks.stopAll() }

        func refresh() async {
            let done = expectation(description: "讀完狀態")
            controller.refreshAgents { done.fulfill() }
            await fulfillment(of: [done], timeout: 5)
        }
        try fixture.register(pid: 4242, sessionId: "s1", status: "busy")
        try fixture.appendTranscript(sessionId: "s1", [])
        await refresh()
        XCTAssertEqual(controller.taskChecks.status(of: task.id).phase, .neverRun, "前提：回答前沒檢查過")

        try fixture.appendTranscript(sessionId: "s1", [ClaudeHomeFixture.assistantText("好了")])
        try fixture.register(pid: 4242, sessionId: "s1", status: "idle", statusUpdatedAt: 1_792_000_100_000)
        await refresh()

        let deadline = Date().addingTimeInterval(5)
        while runner.plan == nil, Date() < deadline { await Task.yield() }
        XCTAssertNotNil(runner.plan, "回答完成後檢查開始執行")
        XCTAssertNotEqual(controller.taskChecks.status(of: task.id).phase, .neverRun)
    }

    /// 檢查 log 放在傳入的根目錄；測試傳暫存資料夾，不會碰到使用者 Debug 版的 log。
    func testCheckLogsLiveUnderTheGivenRoot() throws {
        let logRoot = FileManager.default.temporaryDirectory.appendingPathComponent("CheckLogRoot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: logRoot) }
        let manager = makeManager()
        let workspace = try manager.createWorkspace(name: "Fix Login", workingDirectory: "/work/app", linkToProject: false)
        let step = TaskCheckStep(checkID: CheckID(), name: "建置", command: "make", state: .passed)
        var task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/other", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/app", workspaceID: workspace, state: .working, createdAt: Date())
        task.lastCheck = TaskCheckRun(
            startFingerprint: "f", endFingerprint: "f", startedAt: Date(), finishedAt: Date(), steps: [step], outcome: .passed)
        let directory = logRoot.appendingPathComponent(task.id.rawValue.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let logFile = directory.appendingPathComponent(TaskCheckPlan.logFileName(step: 0, checkID: step.checkID))
        try Data("輸出".utf8).write(to: logFile)
        let tasks = TaskManager(workspaces: manager, git: FakeTaskGit(), document: TaskDocument(tasks: [task]), save: { _ in })

        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, logRoot: logRoot,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller

        XCTAssertEqual(controller.taskChecks.logURL(for: task.id, step: 0)?.standardizedFileURL, logFile.standardizedFileURL)
    }

    /// spec 5.3：丟棄任務時，主視窗接好的 hook 先停掉執行中的檢查，等 runner 結束才移除 worktree。
    func testDiscardStopsTaskCheckBeforeRemovingWorktree() async throws {
        let fixture = try ClaudeHomeFixture()
        defer { fixture.remove() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TaskCheckDiscard-\(UUID().uuidString)")
        let repository = root.appendingPathComponent("repo").path
        let worktree = root.appendingPathComponent("repo.worktrees/fix-login").path
        try FileManager.default.createDirectory(atPath: repository, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: worktree, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { FileManager.default.fileExists(atPath: $0) }, locateConversation: { _ in nil })
        _ = try manager.createWorkspace(name: "App", workingDirectory: repository, linkToProject: false)
        let taskWorkspace = try manager.createWorkspace(name: "Fix Login", workingDirectory: worktree, linkToProject: false)
        manager.saveCheckSettings(
            ProjectCheckSettings(checks: [ProjectCheck(id: CheckID(), name: "建置", command: "make")]),
            forRepository: repository)
        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: repository, baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: worktree, workspaceID: taskWorkspace, state: .working, createdAt: Date())
        let git = FakeTaskGit()
        let tasks = TaskManager(workspaces: manager, git: git, document: TaskDocument(tasks: [task]), save: { _ in })
        let runner = FakeTaskCheckRunner()
        runner.finishesOnCancel = false
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager,
            agentSources: AgentSources(
                usage: AgentUsageHomeFixture.empty,
                activity: AgentActivitySource(home: fixture.home)),
            tasks: tasks,
            git: git, makeCheckRunner: { runner }, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        defer { controller.taskChecks.stopAll() }

        controller.taskChecks.toggleRun(task.id)
        var deadline = Date().addingTimeInterval(5)
        while !runner.isRunning, Date() < deadline { await Task.yield() }
        XCTAssertTrue(runner.isRunning, "前提：檢查正在執行")

        let discard = Task { await tasks.discard(task.id) }
        deadline = Date().addingTimeInterval(5)
        while runner.cancelRequests.isEmpty, Date() < deadline { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(runner.cancelRequests, [false], "丟棄時先停止檢查")
        XCTAssertFalse(git.callNames().contains("removeWorktree"), "runner 還沒結束，不能先移除 worktree")

        runner.finish(.cancelled)
        await discard.value
        XCTAssertTrue(git.callNames().contains("removeWorktree"))
        XCTAssertNil(tasks.task(task.id))
    }

    /// spec 12.3 C4：四個跳轉入口（⇧⌘U、需要注意清單、系統通知、Inspector 卡片）都走同一個 reveal：
    /// 任務 X 審閱中有 1 則意見、X 的 claude 有提示、畫面在別的 Workspace 而且 Git 歷史開著；
    /// 每輪之後 Git 歷史關閉、X 回到進行中、沒有 sheet、意見還在、終端機露出來而且拿到焦點。
    /// Inspector 只列目前 Workspace 的 AI 窗格，所以卡片那一輪改成畫面停在審閱中的 X，X 的終端機執行 claude。
    func testEveryRevealEntryLeavesReviewAndFocusesVisibleTerminal() throws {
        engine.makeFocusView = { FocusableView() }
        let manager = makeManager()
        let app = try manager.createWorkspace(name: "App", workingDirectory: "/work/app", linkToProject: false)
        let taskWorkspace = try manager.createWorkspace(
            name: "Fix Login", workingDirectory: "/work/other", linkToProject: false)
        let taskSessionID = try sessionID(of: taskWorkspace, in: manager)
        let taskSession = try XCTUnwrap(manager.liveSession(taskSessionID) as? FakeTerminalSession)
        let task = TaskModel(
            id: TaskID(), name: "Fix Login", prompt: "把登入修好", repositoryRoot: "/work/app", baseBranch: "main",
            baseCommit: String(repeating: "a", count: 40), branch: "task/fix-login",
            worktreePath: "/work/other", workspaceID: taskWorkspace, state: .working, createdAt: Date())
        let tasks = TaskManager(
            workspaces: manager, git: FakeTaskGit(), document: TaskDocument(tasks: [task]), save: { _ in })
        let book = ReviewCommentBook()
        let diff = GitOutputParser.diff(from: "@@ -10,3 +10,4 @@ f\n a\n b\n+c\n d\n", isTruncated: false)
        let rows = GitDiffLayout.unified(diff)
        let anchor = try XCTUnwrap(ReviewCommentAnchor(
            rows: rows, selection: IndexSet(integer: try XCTUnwrap(rows.firstIndex { $0.new?.number == 12 })),
            clickedSide: nil))
        book.save(ReviewComment(
            change: GitFileChange(status: .modified, path: "f0.txt", oldPath: nil), anchor: anchor, body: "處理錯誤"),
            for: task.id)
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: tasks, reviewComments: book,
            logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)

        let poster = FakeNotificationPoster()
        let preferenceKeys = ["SplexSystemNotifications", "SplexNotificationPermissionReminderShown"]
        let savedPreferences = preferenceKeys.map { UserDefaults.standard.object(forKey: $0) }
        defer { zip(preferenceKeys, savedPreferences).forEach { UserDefaults.standard.set($1, forKey: $0) } }
        let notifier = AttentionNotifier(
            manager: manager, poster: poster, authorization: FakeNotificationAuthorization(), isAppActive: { false })
        notifier.reveal = { [weak controller] in controller?.reveal($0) }
        notifier.start()

        let sidebarTable = try XCTUnwrap(descendants(of: NSTableView.self, in: window.contentView)
            .first { $0.accessibilityLabel() == "Workspace 清單" })

        /// 每輪重設：X 回到審閱、X 的 claude 有新提示，畫面停在 `screen`（App 時 Git 歷史開著）。
        /// 焦點放在 Sidebar：內容區重載時只會把焦點從終端機區域或視窗本身移回終端機，
        /// 焦點在別處時只有 reveal 先離開審閱、再交出焦點，終端機才拿得到。
        func reset(screen: WorkspaceID) throws {
            manager.selectWorkspace(app)
            if !controller.isGitHistoryVisible {
                controller.toggleGitHistory(nil)
            }
            tasks.startReview(task.id)
            manager.selectWorkspace(screen)
            XCTAssertTrue(manager.raiseAgentAlert(.waiting("等你授權"), for: taskSessionID))
            XCTAssertTrue(window.makeFirstResponder(sidebarTable))
            XCTAssertEqual(tasks.task(task.id)?.state, .reviewing)
        }

        func assertRevealed(_ entry: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(manager.selectedWorkspace?.id, taskWorkspace, entry, file: file, line: line)
            XCTAssertFalse(controller.isGitHistoryVisible, entry, file: file, line: line)
            XCTAssertEqual(tasks.task(task.id)?.state, .working, entry, file: file, line: line)
            XCTAssertNil(window.attachedSheet, entry, file: file, line: line)
            XCTAssertEqual(book.comments(for: task.id).count, 1, entry, file: file, line: line)
            XCTAssertEqual(manager.attentionCount, 0, entry, file: file, line: line)
            XCTAssertFalse(taskSession.view.isHiddenOrHasHiddenAncestor, "\(entry)：終端機可見", file: file, line: line)
            XCTAssertEqual((window.firstResponder as? NSView)?.isDescendant(of: taskSession.view), true,
                           "\(entry)：焦點在 X 的終端機，現在是 \(String(describing: window.firstResponder))",
                           file: file, line: line)
        }

        try reset(screen: app)
        XCTAssertTrue(controller.isGitHistoryVisible)
        XCTAssertTrue(NSApp.sendAction(#selector(MainWindowController.jumpToAttention(_:)), to: controller, from: nil))
        assertRevealed("⇧⌘U")

        try reset(screen: app)
        let menu = controller.attentionMenu.menu
        controller.attentionMenu.menuNeedsUpdate(menu)
        let menuIndex = try XCTUnwrap(menu.items.firstIndex { $0.representedObject as? SessionID == taskSessionID })
        menu.performActionForItem(at: menuIndex)
        assertRevealed("需要注意清單")

        try reset(screen: app)
        let onOpen = try XCTUnwrap(poster.onOpen)
        // poster 只弱參照 notifier；最後一次用到 notifier 之後它可能已被釋放，這一輪就會什麼都不做。
        withExtendedLifetime(notifier) { onOpen(taskSessionID.description) }
        assertRevealed("系統通知")

        markAsClaude(taskSession)
        try reset(screen: taskWorkspace)
        if !controller.isInspectorVisible {
            controller.toggleInspectorPanel(nil)
        }
        waitForLayout()
        let card = try XCTUnwrap(descendants(of: AgentPaneCardView.self, in: window.contentView)
            .first { $0.summary?.sessionID == taskSessionID && !$0.isHiddenOrHasHiddenAncestor }, "找不到 X 的卡片")
        XCTAssertTrue(card.accessibilityPerformPress())
        assertRevealed("Inspector 卡片")
    }

    // MARK: - 輔助

    private func sessionID(of workspaceID: WorkspaceID, in manager: WorkspaceManager) throws -> SessionID {
        try XCTUnwrap(manager.workspace(workspaceID)?.sessions.keys.first)
    }

    /// 收合 Sidebar / Inspector 有動畫，等版面更新完成。
    private func waitForLayout() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        controller?.window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func contentController(of window: NSWindow) throws -> WorkspaceContentViewController {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems.lazy.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

/// 代替系統的拖曳資訊：只提供剪貼簿與拖曳來源，其餘欄位回傳預設值。
@MainActor
private final class FakeDraggingInfo: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    /// 游標位置，視窗座標。
    let draggingLocation: NSPoint

    init(pasteboard: NSPasteboard, source: Any?, location: NSPoint = .zero) {
        draggingPasteboard = pasteboard
        draggingSource = source
        draggingLocation = location
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 0 }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

/// 能取得鍵盤焦點的 View；一般 NSView 不接受焦點，makeFirstResponder 會直接失敗。
private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

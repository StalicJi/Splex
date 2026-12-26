import AppKit
import XCTest
@testable import Splex

/// 右側 Inspector：顯示目前 Workspace 的待辦、草稿與 AI 窗格，點列跳到對應位置。
@MainActor
final class InspectorViewControllerTests: XCTestCase {
    private let engine = FakeTerminalEngine()

    private var idle: AgentActivity {
        AgentActivity(sessionId: "s1", status: .idle, statusChangedAt: Date().addingTimeInterval(-30), lastAnswer: "好了",
                      subagents: [
                          Subagent(id: "a1", name: "讀程式", state: .running, activity: "Read App.swift",
                                   startedAt: Date().addingTimeInterval(-60), lastActivityAt: Date().addingTimeInterval(-50)),
                      ])
    }

    private func makeManager() -> WorkspaceManager {
        WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine), autosaver: nil,
            directoryExists: { ["/work/a", "/work/b"].contains($0) }, locateConversation: { _ in nil })
    }

    private func markAsAgent(_ session: FakeTerminalSession?, _ agent: CodingAgent, title: String) throws {
        let session = try XCTUnwrap(session)
        session.codingAgent = agent
        session.foregroundProcessID = 4242
        session.title = title
    }

    private func makeInspector(_ manager: WorkspaceManager, activity: AgentActivity? = nil) -> InspectorViewController {
        let activity = activity ?? idle
        let inspector = InspectorViewController(manager: manager, agentActivity: { _ in activity })
        _ = inspector.view
        inspector.reload()
        layOut(inspector, width: InspectorViewController.preferredWidth, height: 700)
        return inspector
    }

    private func layOut(_ inspector: InspectorViewController, width: CGFloat, height: CGFloat) {
        inspector.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        inspector.view.layoutSubtreeIfNeeded()
        // 寬度改變後切換精簡版面會更動內容，再排一次。
        inspector.view.layoutSubtreeIfNeeded()
    }

    func testInspectorShowsOnlyAgentPaneCards() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        try markAsAgent(engine.createdSessions.last, .claude, title: "◐ App 內 supervisor 測試")
        manager.newTab(in: id)

        let inspector = makeInspector(manager)

        XCTAssertEqual(try workbench(in: inspector).cards.count, 1, "shell 窗格沒有卡片")
        let texts = visibleTexts(in: inspector.view)
        XCTAssertTrue(texts.contains("App 內 supervisor 測試"))
        XCTAssertFalse(texts.contains("待你處理"))
        XCTAssertFalse(texts.contains("待確認草稿"))
        XCTAssertFalse(texts.contains("好了"), "預設只顯示精簡窗格資料")
        for removed in ["TERMINALS", "Branch", "Project"] {
            XCTAssertFalse(texts.contains(removed), "不該再有「\(removed)」")
        }
        XCTAssertFalse(texts.contains { $0.contains("◐") }, "標題拿掉 AI CLI 的狀態符號")
    }

    func testAttentionShowsOnlyCurrentWorkspaceAndRevealsWaitingSession() throws {
        let manager = makeManager()
        let a = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        let aSession = try XCTUnwrap(manager.workspace(a)?.sessions.keys.first)
        let bSession = try XCTUnwrap(manager.workspace(b)?.sessions.keys.first)
        manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: aSession)
        manager.setAgentWaiting(AgentWaiting(text: "等你回覆", since: Date()), for: bSession)

        manager.selectWorkspace(a)
        let inspector = makeInspector(manager)
        let button = try XCTUnwrap(descendants(of: NSButton.self, in: inspector.view).first {
            $0.accessibilityLabel()?.contains("等你授權") == true
        })
        XCTAssertFalse(visibleTexts(in: inspector.view).contains("等你回覆"))
        var revealed: SessionID?
        inspector.onRevealSession = { revealed = $0 }
        button.performClick(nil)
        XCTAssertEqual(revealed, aSession)

        manager.setAgentWaiting(nil, for: aSession)
        inspector.reload()
        XCTAssertFalse(visibleTexts(in: inspector.view).contains("待你處理"))
        manager.selectWorkspace(b)
        inspector.reload()
        XCTAssertTrue(visibleTexts(in: inspector.view).contains("等你回覆"))
    }

    func testHiddenWithoutWorkspace() throws {
        let inspector = makeInspector(makeManager())

        XCTAssertTrue(try workbench(in: inspector).isHidden, "沒有選取 Workspace 時整個區段隱藏")
    }

    func testSwitchingWorkspaceReplacesCards() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        try markAsAgent(engine.createdSessions.last, .claude, title: "Claude Code")
        let b = try manager.createWorkspace(name: "B", workingDirectory: "/work/b", linkToProject: false)
        try markAsAgent(engine.createdSessions.last, .codex, title: "Codex")
        manager.selectWorkspace(manager.workspaces[0].id)
        let inspector = makeInspector(manager)
        XCTAssertEqual(try workbench(in: inspector).cards.map { $0.summary?.codingAgent }, [.claude])

        manager.selectWorkspace(b)
        inspector.reload()

        XCTAssertEqual(try workbench(in: inspector).cards.map { $0.summary?.codingAgent }, [.codex], "只剩新 Workspace 的卡片")
    }

    func testClickingCardRevealsSession() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        try markAsAgent(engine.createdSessions.last, .claude, title: "Claude Code")
        let claudePane = try XCTUnwrap(manager.workspace(id)?.selectedTab?.activePaneID)
        manager.newTab(in: id)
        let inspector = makeInspector(manager)
        let card = try XCTUnwrap(try workbench(in: inspector).cards.first)
        let sessionID = try XCTUnwrap(card.summary?.sessionID)

        var revealed: [SessionID] = []
        inspector.onRevealSession = { revealed.append($0) }
        XCTAssertTrue(card.accessibilityPerformPress())
        XCTAssertEqual(revealed, [sessionID], "有接主視窗的 reveal 時交給它")
        XCTAssertNotEqual(manager.selectedWorkspace?.selectedTab?.activePaneID, claudePane)

        inspector.onRevealSession = nil
        XCTAssertTrue(card.accessibilityPerformPress())
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.activePaneID, claudePane, "沒接時由 manager 切到那個窗格")
    }

    /// Inspector 窄於 260pt 時：狀態欄位只有符號，子代理的經過時間移到 tooltip。
    func testCompactInspectorHidesElapsedTime() throws {
        let manager = makeManager()
        _ = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        try markAsAgent(engine.createdSessions.last, .claude, title: "Claude Code")
        let inspector = makeInspector(manager)
        let toggle = try XCTUnwrap(descendants(of: NSButton.self, in: inspector.view).first {
            $0.identifier?.rawValue == "agentPaneDetailsToggle"
        })
        toggle.performClick(nil)

        layOut(inspector, width: 200, height: 700)
        let badges = descendants(of: StatusBadge.self, in: inspector.view).filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertFalse(badges.isEmpty)
        XCTAssertFalse(visibleTexts(in: inspector.view).contains(where: isElapsedTime), "經過時間移到 tooltip")

        layOut(inspector, width: 320, height: 700)
        XCTAssertTrue(visibleTexts(in: inspector.view).contains(where: isElapsedTime))
    }

    /// AI 窗格很多時整個區段在 Inspector 內捲動，不超出 Inspector。
    func testCardsScrollWithinInspector() throws {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        try markAsAgent(engine.createdSessions.last, .claude, title: "Claude Code")
        for _ in 0..<12 {
            manager.newTab(in: id)
            try markAsAgent(engine.createdSessions.last, .claude, title: "Claude Code")
        }
        let inspector = makeInspector(manager)
        layOut(inspector, width: InspectorViewController.preferredWidth, height: 500)

        let workbench = try workbench(in: inspector)
        XCTAssertEqual(workbench.cards.count, 13)
        let frame = workbench.convert(workbench.bounds, to: inspector.view)
        XCTAssertGreaterThanOrEqual(frame.minY, -0.5, "區段不超出 Inspector 下緣")
        XCTAssertLessThanOrEqual(frame.maxY, inspector.view.bounds.height + 0.5, "區段不超出 Inspector 上緣")
        let scroll = try XCTUnwrap(descendants(of: NSScrollView.self, in: workbench).first)
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.frame.height, "放不下的卡片在區段內捲動")
    }

    /// 收起時不更新（內容沒變時卡片不重畫）；展開後第一次 reload 換成目前的資料，
    /// 作用中窗格沒變也捲到它的卡片（收起前使用者捲到了最上面）。
    func testCollapsedInspectorSkipsUpdatesAndRevealsActiveCardWhenExpanded() throws {
        let collapsed = try makeCollapsedInspectorWithStaleCards()
        defer { collapsed.window.orderOut(nil) }

        collapsed.item.isCollapsed = false
        collapsed.inspector.reload()

        try waitUntilShowsCurrentDataAndRevealsActiveCard(collapsed)
    }

    /// 拖分隔線展開不會經過主視窗的 `reload()`；Inspector 自己發現展開，馬上換成目前的資料、捲到作用中窗格。
    func testExpandingByDraggingDividerUpdatesWithoutReload() throws {
        let collapsed = try makeCollapsedInspectorWithStaleCards()
        defer { collapsed.window.orderOut(nil) }

        collapsed.item.isCollapsed = false

        try waitUntilShowsCurrentDataAndRevealsActiveCard(collapsed)
    }

    /// 選單或快速鍵展開時主視窗先展開再 `reload()`（`setInspectorCollapsed(false)`）：
    /// 展開後的排版排定的補更新看到已經更新過，不再讀一次狀態、重畫一次。
    func testExpandingThroughToggleDoesNotCatchUpAgain() throws {
        let collapsed = try makeCollapsedInspectorWithStaleCards()
        defer { collapsed.window.orderOut(nil) }

        collapsed.item.isCollapsed = false
        // 先排版，讓展開後的補更新在 reload() 之前就排定，才測得到兩條路徑重疊的情況。
        collapsed.window.contentView?.layoutSubtreeIfNeeded()
        collapsed.inspector.reload()
        let readsAfterReload = collapsed.activityReads.count
        layOutAndDrainMainQueue(collapsed.window)

        XCTAssertEqual(collapsed.activityReads.count, readsAfterReload, "reload() 已經更新過，不再補更新")
        try waitUntilShowsCurrentDataAndRevealsActiveCard(collapsed)
    }

    // MARK: - 輔助

    /// 數 Inspector 讀了幾次 AI 狀態：每次更新卡片都會每個窗格讀一次。
    private final class CallCounter {
        var count = 0
    }

    private struct CollapsedInspector {
        let inspector: InspectorViewController
        let item: NSSplitViewItem
        let window: NSWindow
        let workbench: AgentWorkbenchView
        let scroll: NSScrollView
        let activityReads: CallCounter
    }

    /// 12 個 AI 窗格、捲到最上面後收起，收起期間第一個窗格改了標題（卡片還是舊的）。
    private func makeCollapsedInspectorWithStaleCards() throws -> CollapsedInspector {
        let manager = makeManager()
        let id = try manager.createWorkspace(name: "A", workingDirectory: "/work/a", linkToProject: false)
        try markAsAgent(engine.createdSessions.last, .claude, title: "Claude Code")
        for _ in 0..<11 {
            manager.newTab(in: id)
            try markAsAgent(engine.createdSessions.last, .claude, title: "Claude Code")
        }
        let activityReads = CallCounter()
        let (inspector, item, window) = makeSplitInspector(manager, activityReads: activityReads)
        inspector.reload()
        layOutAndDrainMainQueue(window)
        let workbench = try workbench(in: inspector)
        XCTAssertEqual(workbench.cards.count, 12)
        XCTAssertEqual(workbench.cards.last?.summary?.isActive, true)
        let scroll = try XCTUnwrap(descendants(of: NSScrollView.self, in: workbench).first)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)

        item.isCollapsed = true
        layOutAndDrainMainQueue(window)
        engine.createdSessions[0].title = "改過的標題"
        inspector.reload()
        XCTAssertEqual(workbench.cards.first?.summary?.title, "Claude Code", "收起時不更新")
        return CollapsedInspector(inspector: inspector, item: item, window: window, workbench: workbench, scroll: scroll,
                                  activityReads: activityReads)
    }

    /// 展開後的補更新與捲到作用中卡片都延到排版之後，一邊排版一邊等到條件成立。
    private func waitUntilShowsCurrentDataAndRevealsActiveCard(_ collapsed: CollapsedInspector,
                                                               file: StaticString = #filePath, line: UInt = #line) throws {
        let workbench = collapsed.workbench
        let active = try XCTUnwrap(workbench.cards.last, file: file, line: line)
        let documentView = try XCTUnwrap(collapsed.scroll.documentView, file: file, line: line)
        func isActiveCardVisible() -> Bool {
            collapsed.scroll.documentVisibleRect.intersects(active.convert(active.bounds, to: documentView))
        }
        waitUntil("展開後換成目前的資料並捲到作用中窗格", timeout: 2, file: file, line: line) {
            collapsed.window.contentView?.layoutSubtreeIfNeeded()
            return workbench.cards.first?.summary?.title == "改過的標題" && isActiveCardVisible()
        }
        XCTAssertEqual(workbench.cards.first?.summary?.title, "改過的標題", "展開後換成目前的資料", file: file, line: line)
        XCTAssertEqual(active.summary?.isActive, true, file: file, line: line)
        XCTAssertTrue(isActiveCardVisible(), "展開後捲到作用中窗格的卡片", file: file, line: line)
    }

    /// 排版後等主佇列上已排定的工作（排版時延後的補更新、捲動）跑完；主佇列依序執行，排在後面的這一個跑到就代表前面的都跑完了。
    private func layOutAndDrainMainQueue(_ window: NSWindow) {
        window.contentView?.layoutSubtreeIfNeeded()
        let drained = expectation(description: "主佇列已排定的工作跑完")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }

    /// 放進 split view 的 Inspector，可以收起、展開（主視窗的做法）。
    private func makeSplitInspector(_ manager: WorkspaceManager,
                                    activityReads: CallCounter) -> (InspectorViewController, NSSplitViewItem, NSWindow) {
        let inspector = InspectorViewController(manager: manager, agentActivity: { [idle] _ in
            activityReads.count += 1
            return idle
        })
        let split = NSSplitViewController()
        split.addSplitViewItem(NSSplitViewItem(viewController: NSViewController.placeholder()))
        let item = NSSplitViewItem(viewController: inspector)
        item.canCollapse = true
        split.addSplitViewItem(item)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = split
        window.setContentSize(NSSize(width: 900, height: 500))
        return (inspector, item, window)
    }

    private func workbench(in inspector: InspectorViewController) throws -> AgentWorkbenchView {
        try XCTUnwrap(descendants(of: AgentWorkbenchView.self, in: inspector.view).first)
    }

    /// Inspector 用目前時間計算，所以只認格式（「50 秒」「1 分 2 秒」「3 小時 4 分」）。
    private func isElapsedTime(_ text: String) -> Bool {
        text.range(of: #"^\d+ (秒|分 \d+ 秒|小時 \d+ 分)$"#, options: .regularExpression) != nil
    }

    private func visibleTexts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        root.subviews.flatMap { subview in ((subview as? T).map { [$0] } ?? []) + descendants(of: type, in: subview) }
    }
}

private extension NSViewController {
    static func placeholder() -> NSViewController {
        let controller = NSViewController()
        controller.view = NSView()
        return controller
    }
}

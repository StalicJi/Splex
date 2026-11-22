import AppKit
import XCTest
@testable import Splex

/// 窗格標題列：每個終端機窗格頂端一列，顯示狀態與名稱，右側有更多動作、放大、分割與關閉按鈕。
/// 按鈕作用在自己的窗格上，不需要先選取那個窗格。使用假引擎，不啟動 Shell。
@MainActor
final class PaneHeaderTests: XCTestCase {
    private var engine = FakeTerminalEngine()
    private var controller: MainWindowController?

    override func tearDown() async throws {
        controller?.window?.orderOut(nil)
        controller = nil
        try await super.tearDown()
    }

    func testEachPaneHasHeaderAndTerminalSitsBelowIt() throws {
        let (manager, workspaceID, firstPane) = try makeWorkspace()
        manager.split(firstPane, placement: .right, in: workspaceID)
        let window = try openWindow(manager)

        let panes = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.layout.paneIDs)
        for pane in panes {
            let header = try XCTUnwrap(header(of: pane, in: window), "每個窗格都有標題列")
            XCTAssertEqual(header.frame.height, PaneHeaderView.height)
            XCTAssertTrue(texts(in: header).contains("zsh"), "標題列顯示終端機名稱")
        }

        let firstTerminal = try XCTUnwrap(engine.createdSessions.first).view
        let firstHeader = try XCTUnwrap(header(of: firstPane, in: window))
        XCTAssertEqual(firstTerminal.frame.minY, firstHeader.frame.maxY, "終端機緊接在標題列下方，不被蓋住")
        XCTAssertEqual(firstTerminal.frame.minX, firstHeader.frame.minX)
        XCTAssertEqual(firstTerminal.frame.width, firstHeader.frame.width)
    }

    func testCloseButtonClosesOnlyItsOwnPaneWithoutSelectingItFirst() throws {
        let (manager, workspaceID, firstPane) = try makeWorkspace()
        manager.split(firstPane, placement: .right, in: workspaceID)
        let window = try openWindow(manager)
        XCTAssertNotEqual(manager.selectedWorkspace?.selectedTab?.activePaneID, firstPane, "前提：第一個窗格不是作用中")

        try button("關閉窗格", of: firstPane, in: window).performClick(nil)

        let remaining = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.layout.paneIDs)
        XCTAssertEqual(remaining.count, 1, "只關閉按下的那一個終端機")
        XCTAssertFalse(remaining.contains(firstPane))
        XCTAssertTrue(try XCTUnwrap(engine.createdSessions.first).isClosed, "關閉時結束那個終端機的 Shell")
        XCTAssertFalse(try XCTUnwrap(engine.createdSessions.last).isClosed)
        XCTAssertNil(header(of: firstPane, in: window), "關閉後標題列一起移除")
    }

    func testSplitButtonSplitsItsOwnPane() throws {
        let (manager, workspaceID, firstPane) = try makeWorkspace()
        manager.split(firstPane, placement: .right, in: workspaceID)
        let window = try openWindow(manager)

        try button("向右分割", of: firstPane, in: window).performClick(nil)

        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertEqual(tab.layout.paneIDs.count, 3)
        XCTAssertEqual(tab.layout.paneIDs.first, firstPane)
        XCTAssertEqual(tab.layout.paneIDs[1], tab.activePaneID, "新窗格開在按下的窗格旁邊，並成為作用中窗格")
    }

    func testZoomButtonZoomsItsOwnPaneAndRestores() throws {
        let (manager, workspaceID, firstPane) = try makeWorkspace()
        manager.split(firstPane, placement: .right, in: workspaceID)
        let window = try openWindow(manager)

        try button("放大窗格", of: firstPane, in: window).performClick(nil)

        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.zoomedPaneID, firstPane)
        let restore = try button("還原窗格", of: firstPane, in: window)
        restore.performClick(nil)
        XCTAssertNil(manager.selectedWorkspace?.selectedTab?.zoomedPaneID)
    }

    func testZoomIsDisabledWithSinglePane() throws {
        let (manager, _, firstPane) = try makeWorkspace()
        let window = try openWindow(manager)

        XCTAssertFalse(try button("放大窗格", of: firstPane, in: window).isEnabled, "只有一個窗格時沒有可放大的對象")
        XCTAssertTrue(try button("關閉窗格", of: firstPane, in: window).isEnabled)
    }

    func testMoreButtonOffersPaneActions() throws {
        let (manager, _, firstPane) = try makeWorkspace()
        let window = try openWindow(manager)

        let menu = try XCTUnwrap(try button("更多窗格動作", of: firstPane, in: window).menu)
        let titles = menu.items.map(\.title)
        XCTAssertEqual(titles.filter { !$0.isEmpty }, ["向右分割", "向下分割", "放大窗格", "關閉窗格"])

        let splitDown = try XCTUnwrap(menu.items.first { $0.title == "向下分割" })
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex(of: splitDown)))
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.layout.paneIDs.count, 2)
    }

    /// 滑鼠左鍵按下「…」就在 mouseDown 裡用那次的事件彈出選單，跟右鍵的系統內容選單走同一條路。
    /// 經按鈕 action 彈出時，外接 1x 螢幕上選單一開就被關掉（2026-11-22 實機：右鍵正常、左鍵不行）。
    func testLeftMouseDownOnMorePopsUpMenuWithThatEvent() throws {
        let (manager, _, firstPane) = try makeWorkspace()
        let window = try openWindow(manager)
        let header = try XCTUnwrap(header(of: firstPane, in: window))
        let more = try button("更多窗格動作", of: firstPane, in: window)
        var presented: [(NSMenu, NSEvent?, NSView)] = []
        header.presentMoreMenu = { menu, event, view in presented.append((menu, event, view)) }

        let point = more.convert(NSPoint(x: more.bounds.midX, y: more.bounds.midY), to: nil)
        let down = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        more.mouseDown(with: down)
        XCTAssertEqual(presented.count, 1, "按下當下就彈出，不等 action")
        XCTAssertTrue(presented.first?.0 === more.menu)
        XCTAssertTrue(presented.first?.1 === down, "帶著這次 mouseDown 事件")
        XCTAssertTrue(presented.first?.2 === more)
    }

    /// 點在按鈕外框邊緣外一點時，系統仍算按到按鈕，但只送 action、不經 mouseDown（2026-11-22 實機：點「…」最左邊仍一開就關）。
    /// 這時用 action 當下的滑鼠事件做出同位置的 mouseDown，走跟右鍵同一條內容選單路徑。
    func testMouseTriggeredActionUsesMouseDownAtSameLocation() throws {
        let up = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: 120, y: 30), modifierFlags: [], timestamp: 12,
            windowNumber: 7, context: nil, eventNumber: 3, clickCount: 1, pressure: 0))
        let down = try XCTUnwrap(PaneHeaderView.contextMenuEvent(for: up))
        XCTAssertEqual(down.type, .leftMouseDown)
        XCTAssertEqual(down.locationInWindow, NSPoint(x: 120, y: 30))
        XCTAssertEqual(down.windowNumber, 7)
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 7, context: nil,
            characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        XCTAssertNil(PaneHeaderView.contextMenuEvent(for: key), "鍵盤觸發不算滑鼠")
        XCTAssertNil(PaneHeaderView.contextMenuEvent(for: nil))
    }

    /// 鍵盤或 VoiceOver 觸發（沒有滑鼠事件）時，等 action 處理完才彈出，貼在按鈕下方。
    func testMoreActionWithoutMousePopsUpAfterwards() throws {
        let (manager, _, firstPane) = try makeWorkspace()
        let window = try openWindow(manager)
        let header = try XCTUnwrap(header(of: firstPane, in: window))
        let more = try button("更多窗格動作", of: firstPane, in: window)
        var presented: [(NSMenu, NSEvent?, NSView)] = []
        header.presentMoreMenu = { menu, event, view in presented.append((menu, event, view)) }

        more.performClick(nil)
        XCTAssertTrue(presented.isEmpty, "action 裡不當場彈出")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(presented.count, 1)
        XCTAssertNil(presented.first?.1, "沒有滑鼠事件")
        XCTAssertTrue(presented.first?.2 === more)
    }

    func testFocusModeHidesPaneHeaders() throws {
        let (manager, _, firstPane) = try makeWorkspace()
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: manager, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        XCTAssertNotNil(header(of: firstPane, in: window))

        controller.toggleFocusMode(nil)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        XCTAssertNil(header(of: firstPane, in: window), "Focus Mode 只留下終端機")
        let terminal = try XCTUnwrap(engine.createdSessions.first).view
        XCTAssertEqual(terminal.frame.minY, 0)
    }

    func testStoppedPaneShowsReasonAndRestartsInPlace() throws {
        let (manager, workspaceID, firstPane) = try makeWorkspace()
        manager.split(firstPane, placement: .right, in: workspaceID)
        let window = try openWindow(manager)
        // 結束全部後只重啟第二個窗格，讓畫面上恰好只有 firstPane 一個佔位畫面，按下的是哪個窗格才確定。
        manager.terminateSessions(in: workspaceID)
        let tabBefore = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        let secondPane = try XCTUnwrap(tabBefore.layout.paneIDs.first { $0 != firstPane })
        manager.restartSession(in: secondPane, workspaceID: workspaceID)
        window.contentView?.layoutSubtreeIfNeeded()

        let tabStopped = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        let oldSession = try XCTUnwrap(tabStopped.paneSessions[firstPane])
        let secondSession = try XCTUnwrap(tabStopped.paneSessions[secondPane])
        XCTAssertNil(manager.liveSession(oldSession))
        XCTAssertNotNil(manager.liveSession(secondSession))

        let placeholders = descendants(of: SessionPlaceholderView.self, in: window.contentView)
            .filter { !$0.isHiddenOrHasHiddenAncestor }
        let placeholder = try XCTUnwrap(placeholders.first)
        XCTAssertEqual(placeholders.count, 1, "只有結束的那個窗格顯示佔位畫面")
        // 原因文字（failureReason）只在啟動失敗時才有，這裡只鎖住狀態標題與按鈕。
        XCTAssertTrue(texts(in: placeholder).contains("終端機未執行"))
        let titleLabel = try XCTUnwrap(descendants(of: NSTextField.self, in: placeholder).first { $0.stringValue == "終端機未執行" })
        XCTAssertEqual(titleLabel.font?.pointSize, 12)
        let restartButton = try XCTUnwrap(descendants(of: NSButton.self, in: placeholder).first { $0.title == "重新啟動這個終端機" })
        restartButton.performClick(nil)

        let tabAfter = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertEqual(tabAfter.layout.paneIDs, tabBefore.layout.paneIDs, "版面不變，窗格 ID 不變")
        let newSession = try XCTUnwrap(tabAfter.paneSessions[firstPane])
        XCTAssertNotEqual(newSession, oldSession, "同一個窗格換成新的 session")
        XCTAssertNotNil(manager.liveSession(newSession))
        XCTAssertEqual(tabAfter.paneSessions[secondPane], secondSession, "另一個窗格不受影響")
    }

    func testPaneSplitButtonUsesSplitSymbol() throws {
        XCTAssertNotEqual(PaneHeaderView.splitSymbolName, GitChangesPane.sideBySideSymbolName)
        XCTAssertNotNil(NSImage(systemSymbolName: PaneHeaderView.splitSymbolName, accessibilityDescription: nil))
        let header = PaneHeaderView(pane: PaneID())
        let splitButton = try XCTUnwrap(descendants(of: NSButton.self, in: header).first { $0.accessibilityLabel() == "向右分割" })
        XCTAssertNotNil(splitButton.image)
    }

    /// 比照 BridgeMind 的比例加高（使用者 2026-11-22 決定）：32pt 高，圖示 12pt。
    func testHeaderIsTallerWithLargerIcons() throws {
        XCTAssertEqual(PaneHeaderView.height, 32)
        let header = PaneHeaderView(pane: PaneID())
        let buttons = descendants(of: NSButton.self, in: header)
        XCTAssertFalse(buttons.isEmpty)
        for button in buttons {
            XCTAssertEqual(button.symbolConfiguration, NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
        }
    }

    /// 名稱比照 BridgeMind 用灰色等寬字；作用中窗格的名稱加粗，其他不加粗。
    func testTitleIsGrayMonospacedAndBoldOnlyWhenActive() throws {
        let header = PaneHeaderView(pane: PaneID())
        for isActive in [true, false] {
            header.update(PaneHeader(title: "claude-main", status: .running, codingAgent: nil, agentBadge: nil,
                                     directory: "~/w", isZoomed: false, canZoom: false), isActive: isActive)
            let title = try XCTUnwrap(descendants(of: NSTextField.self, in: header).first { $0.stringValue == "claude-main" })
            XCTAssertEqual(title.font, isActive ? Typography.dataEmphasized : Typography.data, "isActive=\(isActive)")
            XCTAssertTrue(title.font?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
            XCTAssertEqual(title.font?.fontDescriptor.symbolicTraits.contains(.bold) == true, isActive, "isActive=\(isActive)")
            XCTAssertEqual(title.textColor, .secondaryLabelColor, "isActive=\(isActive)")
        }
    }

    /// 四顆按鈕的實際外框都是同樣的 20×20、落在整數點上。NSButton 預設的 alignment 內距跟著各符號的
    /// 原始尺寸走（有 0.5pt 的零頭），外框會變成 20.5×18、20×25 等；Retina 上看不出來，
    /// 1x 外接螢幕上每顆圖示被糊開、偏移的量不同，比例就跑掉。
    func testHeaderButtonsArePixelAlignedSquaresOfTheSameSize() throws {
        let header = PaneHeaderView(pane: PaneID())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: PaneHeaderView.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        header.frame = NSRect(x: 0, y: 0, width: 400, height: PaneHeaderView.height)
        window.contentView = header
        header.layoutSubtreeIfNeeded()

        let buttons = descendants(of: NSButton.self, in: header)
        XCTAssertEqual(buttons.count, 4)
        let frames = buttons.map { $0.convert($0.bounds, to: header) }
        for (button, frame) in zip(buttons, frames) {
            let name = button.accessibilityLabel() ?? "?"
            XCTAssertEqual(frame.size, NSSize(width: 24, height: 24), "\(name) 的外框")
            XCTAssertEqual(frame.origin.x, frame.origin.x.rounded(), "\(name) 的 x 在整數點上")
            XCTAssertEqual(frame.origin.y, frame.origin.y.rounded(), "\(name) 的 y 在整數點上")
        }
        XCTAssertEqual(Set(frames.map(\.minY)).count, 1, "四顆按鈕同一高度")
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertEqual(right.midX - left.midX, 28, "相鄰按鈕中心相距 28pt")
        }
        XCTAssertEqual(frames[0].midY, PaneHeaderView.height / 2, accuracy: 0.5, "垂直置中")
    }

    func testHeaderShowsIconOfRunningCodingAgent() throws {
        let (manager, workspaceID, firstPane) = try makeWorkspace()
        manager.split(firstPane, placement: .right, in: workspaceID)
        let window = try openWindow(manager)
        let secondPane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        XCTAssertNil(agentIcon(of: firstPane, in: window), "一般 Shell 不顯示 AI icon")

        let claudeSession = try XCTUnwrap(engine.createdSessions.first)
        claudeSession.codingAgent = .claude
        claudeSession.simulateTitleChange("✳ Claude Code")
        engine.createdSessions[1].codingAgent = .codex
        engine.createdSessions[1].simulateTitleChange("codex")

        XCTAssertEqual(agentIcon(of: firstPane, in: window)?.accessibilityLabel(), "Claude Code")
        XCTAssertEqual(agentIcon(of: secondPane, in: window)?.accessibilityLabel(), "Codex")
        let firstHeaderTexts = texts(in: try XCTUnwrap(header(of: firstPane, in: window)))
        XCTAssertTrue(firstHeaderTexts.contains("Claude Code"), "標題不重複顯示 Claude 自己的狀態符號")
        XCTAssertFalse(firstHeaderTexts.contains { $0.contains("✳") })
        XCTAssertNotNil(agentIcon(of: firstPane, in: window)?.image, "icon 圖檔要能從 asset catalog 載入")
        XCTAssertTrue(
            try XCTUnwrap(header(of: firstPane, in: window)).accessibilityLabel()?.contains("Claude Code") ?? false,
            "VoiceOver 也唸出正在使用的 AI")
    }

    func testPeriodicRefreshPicksUpAgentStartAndExitWithoutTitleChange() throws {
        let (manager, _, firstPane) = try makeWorkspace()
        let window = try openWindow(manager)
        let content = try contentController(of: window)
        let session = try XCTUnwrap(engine.createdSessions.first)

        session.codingAgent = .copilot
        content.refreshCodingAgents()
        XCTAssertEqual(agentIcon(of: firstPane, in: window)?.accessibilityLabel(), "GitHub Copilot")

        session.codingAgent = nil
        content.refreshCodingAgents()
        XCTAssertNil(agentIcon(of: firstPane, in: window), "離開 AI 回到 Shell 後 icon 消失")
    }

    func testWaitingPaneHeaderShowsExactlyOneWaitPlate() throws {
        let header = PaneHeaderView(pane: PaneID())
        header.update(PaneHeader(title: "claude", status: .waiting, codingAgent: .claude, agentBadge: AgentBadge(running: 2),
                                 directory: "~/w", isZoomed: false, canZoom: false), isActive: true)
        let visible = visibleTexts(in: header)

        XCTAssertEqual(visible.filter { $0 == "WAIT" }.count, 1, "\(visible)")
        XCTAssertTrue(visible.contains("子代理 2"), "等你時子代理數也顯示")
        let badge = try XCTUnwrap(descendants(of: StatusBadge.self, in: header).first)
        XCTAssertTrue(badge.isShowingPlate)
    }

    func testRunningPaneHeaderStaysGlyphOnly() throws {
        let header = PaneHeaderView(pane: PaneID())
        header.update(PaneHeader(title: "claude", status: .running, codingAgent: .claude, agentBadge: AgentBadge(running: 2),
                                 directory: "~/w", isZoomed: false, canZoom: false), isActive: true)

        XCTAssertFalse(visibleTexts(in: header).contains("RUN"), "執行中只有符號")
        let badge = try XCTUnwrap(descendants(of: StatusBadge.self, in: header).first)
        XCTAssertEqual(badge.style, .glyph)
        XCTAssertFalse(badge.isShowingPlate)
    }

    func testSubagentCountOpensInspectorOnThatPane() throws {
        let (manager, workspaceID, firstPane) = try makeWorkspace()
        manager.split(firstPane, placement: .right, in: workspaceID)
        let window = try openWindow(manager)
        let activePane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        XCTAssertNotEqual(activePane, firstPane)
        engine.createdSessions[0].codingAgent = .claude
        try contentController(of: window).agentBadge = { _ in AgentBadge(running: 1) }
        engine.createdSessions[0].simulateTitleChange("✳ Claude Code")
        XCTAssertFalse(try XCTUnwrap(controller).isInspectorVisible)

        let target = try XCTUnwrap(
            descendants(of: SubagentCountView.self, in: header(of: firstPane, in: window)).first { !$0.isHiddenOrHasHiddenAncestor })
        XCTAssertEqual(target.identifier?.rawValue, "subagentCount")
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { target.mouseDown(with: event) } else { target.mouseUp(with: event) }
        }
        waitForInspector()

        XCTAssertTrue(try XCTUnwrap(controller).isInspectorVisible)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.activePaneID, firstPane)
    }

    func testAllCodingAgentIconsAreBundled() {
        for agent in CodingAgent.allCases {
            XCTAssertNotNil(agent.icon, "\(agent.displayName) 的 icon 不在 asset catalog 裡")
            XCTAssertEqual(agent.icon?.isTemplate, true, "icon 要是 template 圖，才能依深淺色模式上色")
        }
    }

    // MARK: - 輔助

    private func agentIcon(of pane: PaneID, in window: NSWindow) -> NSImageView? {
        guard let header = header(of: pane, in: window) else { return nil }
        return descendants(of: NSImageView.self, in: header)
            .first { $0.identifier?.rawValue == "codingAgentIcon" && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func contentController(of window: NSWindow) throws -> WorkspaceContentViewController {
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return try XCTUnwrap(split.splitViewItems.lazy.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
    }

    // MARK: - SSH 標示

    func testSSHHeaderShowsTokenAndDestination() {
        let view = PaneHeaderView(pane: PaneID())
        view.update(sshHeader(sshDestination: "u@host"), isActive: true)

        XCTAssertFalse(sshLabel(in: view).isHidden)
        XCTAssertEqual(sshLabel(in: view).stringValue, "SSH")
        XCTAssertEqual(directoryLabel(in: view).stringValue, "u@host")
        XCTAssertTrue(view.accessibilityLabel()?.contains("SSH，u@host") == true, "\(view.accessibilityLabel() ?? "")")
    }

    func testNonSSHHeaderHidesToken() {
        let view = PaneHeaderView(pane: PaneID())
        view.update(sshHeader(sshDestination: nil), isActive: true)

        XCTAssertTrue(sshLabel(in: view).isHidden)
        XCTAssertEqual(directoryLabel(in: view).stringValue, "~/p")
        XCTAssertFalse(view.accessibilityLabel()?.contains("SSH") == true)
    }

    func testHeaderRefreshesWhenOnlySSHDestinationChanges() {
        let view = PaneHeaderView(pane: PaneID())
        view.update(sshHeader(sshDestination: nil), isActive: true)
        view.update(sshHeader(sshDestination: "u@host"), isActive: true)
        XCTAssertEqual(directoryLabel(in: view).stringValue, "u@host")
        XCTAssertFalse(sshLabel(in: view).isHidden)

        view.update(sshHeader(sshDestination: nil), isActive: true)
        XCTAssertEqual(directoryLabel(in: view).stringValue, "~/p")
        XCTAssertTrue(sshLabel(in: view).isHidden)
    }

    private func sshHeader(sshDestination: String?) -> PaneHeader {
        PaneHeader(
            title: "u@box: ~", status: nil, codingAgent: nil, sshDestination: sshDestination, directory: "~/p",
            isZoomed: false, canZoom: false)
    }

    private func sshLabel(in view: NSView) -> NSTextField {
        descendants(of: NSTextField.self, in: view).first { $0.identifier?.rawValue == "sshToken" } ?? NSTextField()
    }

    private func directoryLabel(in view: NSView) -> NSTextField {
        descendants(of: NSTextField.self, in: view).first { $0.identifier?.rawValue == "paneDirectory" } ?? NSTextField()
    }

    private func makeWorkspace() throws -> (WorkspaceManager, WorkspaceID, PaneID) {
        let manager = WorkspaceManager(
            document: WorkspaceDocument(),
            sessions: TerminalSessionManager(engine: engine),
            autosaver: nil,
            directoryExists: { $0 == "/work/app" })
        let workspaceID = try manager.createWorkspace(name: "Microgrid", workingDirectory: "/work/app", linkToProject: false)
        let pane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        return (manager, workspaceID, pane)
    }

    private func openWindow(_ manager: WorkspaceManager) throws -> NSWindow {
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(manager: manager, logRoot: TestCheckLogs.root,
            gitLab: issueList.gitLab, gitHub: issueList.gitHub, scopeResolver: issueList.scopeResolver)
        self.controller = controller
        let window = try XCTUnwrap(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func header(of pane: PaneID, in window: NSWindow) -> PaneHeaderView? {
        descendants(of: PaneHeaderView.self, in: window.contentView)
            .first { $0.identifier?.rawValue == pane.description && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func button(_ labelPrefix: String, of pane: PaneID, in window: NSWindow) throws -> NSButton {
        let header = try XCTUnwrap(header(of: pane, in: window), "找不到窗格的標題列")
        return try XCTUnwrap(
            descendants(of: NSButton.self, in: header).first { ($0.accessibilityLabel() ?? "").hasPrefix(labelPrefix) },
            "標題列沒有「\(labelPrefix)」按鈕")
    }

    private func visibleTexts(in root: NSView) -> [String] {
        descendants(of: NSTextField.self, in: root).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func waitForInspector() {
        let done = expectation(description: "Inspector 動畫")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { done.fulfill() }
        wait(for: [done], timeout: 2)
    }

    private func texts(in view: NSView) -> [String] {
        descendants(of: NSTextField.self, in: view).map(\.stringValue)
    }

    private func descendants<View: NSView>(of type: View.Type, in root: NSView?) -> [View] {
        guard let root else { return [] }
        return root.subviews.flatMap { subview in
            [subview as? View].compactMap { $0 } + descendants(of: type, in: subview)
        }
    }
}

import AppKit
import XCTest
@testable import Splex

@MainActor
final class TitlebarCrowdingTests: XCTestCase {
    static let crowdedTabTitles = [
        "整合測試與搜尋列排版回歸檢查和版面尺寸追蹤", "重構用量圓環與供應商狀態及各時段的顯示方式", "檢查工具列與側邊欄縮放後的位置與使用者操作", "Git", "zsh", "log", "CI", "QA",
    ]
    private var titles: [String] { Self.crowdedTabTitles }
    private let fullLabels = ["5h 42%  7d 18%", "7d 60%"]
    private let shortLabels = ["42%", "60%"]

    func testEightTabsAndFullUsageFitAt1500() throws {
        try withWindow { scene in
            XCTAssertEqual(scene.split.splitViewItems[0].viewController.view.frame.width, 240, accuracy: 1)
            try assertUsageVisible(scene)
            XCTAssertEqual(labels(in: scene.usage), fullLabels)
            XCTAssertEqual(scene.tabButtons.count, 8)
            for button in scene.tabButtons {
                try assertTabVisible(button, scene)
            }
        }
    }

    func testTabNamesShareOneCapAndPlusFollowsLastTab() throws {
        let strip = TabStripView(frame: NSRect(x: 0, y: 0, width: 1200, height: 28))
        let items = titles.map { TabStripView.Item(id: TabID(), title: $0, status: nil) }
        strip.update(items: items, selectedID: items.first?.id)
        strip.layoutSubtreeIfNeeded()
        let buttons = Self.tabButtons(in: strip)
        XCTAssertEqual(buttons.count, titles.count)
        let naturalWidths = buttons.map(\.frame.width)
        let plus = try XCTUnwrap(strip.subviews.compactMap { $0 as? NSButton }.last)
        let last = try XCTUnwrap(buttons.last?.superview)
        XCTAssertEqual(plus.frame.minX, last.convert(last.bounds, to: strip).maxX + Spacing.small, accuracy: 1)
        for button in buttons where button.intrinsicContentSize.width < 200 {
            XCTAssertEqual(button.frame.width, button.intrinsicContentSize.width, accuracy: 1)
        }

        strip.setFrameSize(NSSize(width: 630, height: 28))
        strip.layoutSubtreeIfNeeded()
        let widths = buttons.map(\.frame.width)
        let cap = try XCTUnwrap(widths.first)
        XCTAssertLessThan(cap, naturalWidths[0], "擁擠時會縮短第一個長名稱")
        for (index, button) in buttons.enumerated() {
            XCTAssertEqual(widths[index], min(naturalWidths[index], cap), accuracy: 1, titles[index])
            XCTAssertGreaterThanOrEqual(widths[index] + 0.5, min(naturalWidths[index], 48), titles[index])
            XCTAssertEqual(button.toolTip, titles[index])
            XCTAssertEqual(button.lineBreakMode, .byTruncatingMiddle)
        }
        XCTAssertEqual(plus.frame.minX, last.convert(last.bounds, to: strip).maxX + Spacing.small, accuracy: 1)
    }

    func testSelectedTabStaysVisibleWith24TabsAndAfterResizing() throws {
        try withWindow { scene in
            try assertUsageVisible(scene)
            let initialLabels = labels(in: scene.usage)
            for index in 8..<24 {
                addTab(to: scene.manager, workspace: scene.workspace, index: index)
            }
            for index in [0, 23] {
                scene.manager.selectTab(atIndex: index, in: scene.workspace)
                layout(scene.window)
                XCTAssertEqual(scene.tabButtons.count, 24)
                XCTAssertEqual(scene.tabButtons[index].state, .on)
                try assertTabVisible(scene.tabButtons[index], scene)
                try assertUsageVisible(scene)
                XCTAssertEqual(labels(in: scene.usage), initialLabels)
            }

            resize(scene.window, to: 700)
            XCTAssertEqual(labels(in: scene.usage), shortLabels)
            scene.content.searchBar.showSearch(TerminalSearchState(needle: "abc"))
            layout(scene.window)
            try assertTabVisible(try XCTUnwrap(scene.tabButtons.last(where: { $0.state == .on })), scene)
            try assertUsageVisible(scene)
            XCTAssertEqual(labels(in: scene.usage), [])

            scene.manager.closeTab(try XCTUnwrap(scene.manager.selectedWorkspace?.selectedTab?.id), in: scene.workspace)
            layout(scene.window)
            XCTAssertEqual(scene.tabButtons.count, 23)
            try assertTabVisible(try XCTUnwrap(scene.tabButtons.last(where: { $0.state == .on })), scene)
            XCTAssertEqual(labels(in: scene.usage), shortLabels)
            scene.content.searchBar.showSearch(TerminalSearchState(needle: "abc"))
            layout(scene.window)
            try assertUsageVisible(scene)
            XCTAssertEqual(labels(in: scene.usage), [])
        }
    }

    func testResizeChangesFormInBothDirectionsWithoutOverflow() throws {
        try withWindow { scene in
            for isVisible in [true, false] {
                scene.controller.toggleInspectorPanel(nil)
                waitUntil(isVisible ? "展開 Inspector" : "收合 Inspector") {
                    self.layout(scene.window)
                    return scene.controller.isInspectorVisible == isVisible
                }
                try assertUsageVisible(scene)
                XCTAssertEqual(labels(in: scene.usage), fullLabels)
            }

            // 數字文字縮短後，窄視窗加上搜尋列才會用到只剩圓環的形式。
            scene.content.searchBar.showSearch(TerminalSearchState(needle: "abc"))
            let widths = Array(stride(from: 1500, through: 700, by: -20))
            var forms: [Int: [String]] = [:]
            var transitions: [[String]] = []
            for width in widths + Array(widths.reversed()) {
                resize(scene.window, to: CGFloat(width))
                try assertUsageVisible(scene, "視窗寬 \(width)pt")
                let form = labels(in: scene.usage)
                if let previous = forms[width] {
                    XCTAssertEqual(form, previous, "同寬度的形式與縮放方向無關")
                }
                forms[width] = form
                if transitions.last != form { transitions.append(form) }
                let tabWidth = scene.strip.frame.width
                if form == fullLabels { XCTAssertGreaterThanOrEqual(tabWidth + 0.5, 240) }
                if form == shortLabels { XCTAssertGreaterThanOrEqual(tabWidth + 0.5, 160) }
            }
            XCTAssertEqual(transitions, [fullLabels, shortLabels, [], shortLabels, fullLabels])

            resize(scene.window, to: 700)
            XCTAssertEqual(labels(in: scene.usage), [])
            scene.split.splitViewItems[0].isCollapsed = true
            waitUntil("收合 Sidebar 後有空間顯示文字") {
                self.layout(scene.window)
                return !self.labels(in: scene.usage).isEmpty
            }
            scene.split.splitViewItems[0].isCollapsed = false
            waitUntil("展開 Sidebar 後恢復只顯示圓環") {
                self.layout(scene.window)
                return self.labels(in: scene.usage).isEmpty
            }
            try assertUsageVisible(scene)
            scene.content.searchBar.hideSearch()
            layout(scene.window)
            XCTAssertEqual(labels(in: scene.usage), shortLabels)
            try assertUsageVisible(scene)
        }
    }

    func testUsageFollowsWidthOfSeparateToolbarWindow() throws {
        try withWindow { scene in
            XCTAssertEqual(labels(in: scene.usage), fullLabels)
            let toolbar = try XCTUnwrap(scene.window.toolbar)
            let tabs = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == MainWindowController.tabsToolbarItem }?.view)
            let fullWidth = scene.usage.bounds.width
            let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: fullWidth + 350, height: 640),
                                styleMask: [.borderless], backing: .buffered, defer: false)
            let root = NSView()
            // 先卸下原工具列，讓 AppKit 清掉項目容器與自訂 view 之間的排版限制。
            scene.window.toolbar = nil
            let row = NSStackView(views: [tabs, scene.usage])
            row.spacing = 0
            row.translatesAutoresizingMaskIntoConstraints = false
            host.contentView = root
            root.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                row.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                row.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            ])

            let sizes: [(CGFloat, [String])] = [
                (fullWidth + 195, shortLabels), (fullWidth + 350, fullLabels), (fullWidth + 195, shortLabels),
            ]
            for (width, expected) in sizes {
                resize(host, to: width)
                tabs.needsLayout = true
                tabs.layoutSubtreeIfNeeded()
                layout(host)
                XCTAssertTrue(tabs.window === host && scene.usage.window === host)
                assertCapsuleProviders(scene.usage)
                XCTAssertEqual(labels(in: scene.usage), expected, "工具列宿主寬 \(width)pt")
            }

            // 整組移回主視窗，保留模擬用的排版，避免重新使用 AppKit 私有的項目容器。
            host.contentView = nil
            scene.window.contentViewController = nil
            scene.window.contentView = root
            scene.window.delegate?.windowDidExitFullScreen?(
                Notification(name: NSWindow.didExitFullScreenNotification, object: scene.window))
            waitUntil("工具列回到主視窗後恢復完整用量") {
                self.layout(scene.window)
                return scene.usage.window === scene.window && self.labels(in: scene.usage) == self.fullLabels
            }
        }
    }

    func testItemAndSidebarWidthChangesRecalculateUsageForm() throws {
        try withWindow { scene in
            scene.content.searchBar.showSearch(TerminalSearchState(needle: "abc"))
            let preferences = GitLabPreferences(defaults: scene.issueDefaults)
            let host = try XCTUnwrap(URL(string: "https://gitlab.example.test"))
            let widths = stride(from: 850, through: 1150, by: 5)
            let threshold = try XCTUnwrap(widths.first { width in
                resize(scene.window, to: CGFloat(width))
                return labels(in: scene.usage) == fullLabels
            }, "找到剛好能顯示完整形式的寬度")
            XCTAssertEqual(scene.window.frame.width, CGFloat(threshold), accuracy: 0.5)

            preferences.save(host)
            waitUntil("右側新增按鈕後切成只列最高用量") {
                self.layout(scene.window)
                return self.labels(in: scene.usage) == self.shortLabels
            }
            try assertUsageVisible(scene)
            preferences.save(nil)
            waitUntil("移除右側按鈕後恢復完整形式") {
                self.layout(scene.window)
                return self.labels(in: scene.usage) == self.fullLabels
            }

            let sidebar = scene.split.splitViewItems[0].viewController.view
            let sidebarWidth = sidebar.bounds.width
            scene.split.splitView.setPosition(sidebarWidth + 60, ofDividerAt: 0)
            waitUntil("拉寬 Sidebar 後切成只列最高用量") {
                self.layout(scene.window)
                return self.labels(in: scene.usage) == self.shortLabels
            } onTimeout: {
                "視窗 \(scene.window.frame.width)pt，Sidebar \(sidebar.bounds.width)pt（原為 \(sidebarWidth)pt）"
            }
            try assertUsageVisible(scene)
            scene.split.splitView.setPosition(sidebarWidth, ofDividerAt: 0)
            waitUntil("縮回 Sidebar 後恢復完整形式") {
                self.layout(scene.window)
                return self.labels(in: scene.usage) == self.fullLabels
            }

            try scene.fixture.writeTitlebarUsage(fullPlusUsage: true)
            let refreshed = expectation(description: "讀取讓完整形式變寬的新用量")
            scene.usage.refresh { refreshed.fulfill() }
            wait(for: [refreshed], timeout: 5)
            layout(scene.window)
            XCTAssertEqual(labels(in: scene.usage), ["100%", "100%"])
            try assertUsageVisible(scene)
        }
    }

    func testToolbarUsageKeepsKeyboardFocusAcrossWindowResize() throws {
        try withWindow { scene in
            scene.content.searchBar.showSearch(TerminalSearchState(needle: "abc"))
            layout(scene.window)
            let claude = try XCTUnwrap(scene.usage.arrangedSubviews.first)
            XCTAssertTrue(scene.window.makeFirstResponder(claude))
            let sizes: [(CGFloat, [String])] = [(850, shortLabels), (700, []), (1500, fullLabels), (700, [])]
            for (width, expected) in sizes {
                resize(scene.window, to: width)
                try assertUsageVisible(scene)
                XCTAssertEqual(labels(in: scene.usage), expected)
                XCTAssertTrue(scene.window.firstResponder === claude, "寬 \(width)pt 時焦點留在同一顆膠囊")
            }

            let sidebar = scene.split.splitViewItems[0]
            let collapsed = expectation(description: "Sidebar 收合動畫完成")
            NSAnimationContext.runAnimationGroup({ _ in
                scene.split.toggleSidebar(nil)
            }, completionHandler: {
                collapsed.fulfill()
            })
            wait(for: [collapsed], timeout: 5)
            waitUntil("Sidebar 收合後恢復用量文字") {
                self.layout(scene.window)
                return sidebar.isCollapsed && !self.labels(in: scene.usage).isEmpty
            }
            XCTAssertTrue(scene.window.firstResponder === claude)

            scene.split.toggleSidebar(nil)
            waitUntil("Sidebar 展開到定位並恢復圓環") {
                self.layout(scene.window)
                let sidebarView = sidebar.viewController.view
                let frame = sidebarView.convert(sidebarView.bounds, to: scene.split.splitView)
                return !sidebar.isCollapsed && abs(frame.minX) < 0.5
                    && scene.usage.window === scene.window && self.labels(in: scene.usage).isEmpty
            }
            waitUntil("Sidebar 展開後焦點回到原本的膠囊") {
                self.layout(scene.window)
                return scene.window.firstResponder === claude
            } onTimeout: {
                "焦點為 \(type(of: scene.window.firstResponder ?? scene.window))"
            }
        }
    }

    func testSearchAndUsageFitSideBySide() throws {
        try withWindow { scene in
            let original = labels(in: scene.usage)
            let session = try XCTUnwrap(scene.engine.createdSessions.last)
            let pasteboard = NSPasteboard(name: .init("SplexTests.find.\(UUID())"))
            defer { pasteboard.releaseGlobally() }
            let search = TerminalSearchController(
                perform: { _ in }, findPasteboard: TerminalFindPasteboard(pasteboard: pasteboard))
            session.searchTarget = TerminalSearchTarget(
                controller: search, terminalFocusView: session.focusView, commandResponder: session.view, onFieldFocus: {})
            scene.content.reload()

            search.begin(needle: "abc")
            layout(scene.window)
            let bar = scene.content.searchBar
            XCTAssertFalse(bar.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(bar.window === scene.window)
            XCTAssertEqual(bar.bounds.width, TerminalSearchBar.preferredWidth, accuracy: 1)
            XCTAssertGreaterThanOrEqual(bar.bounds.width + 0.5, TerminalSearchBar.minimumWidth)
            try assertUsageVisible(scene)
            XCTAssertLessThanOrEqual(frame(of: bar).maxX, frame(of: scene.usage).minX + 0.5)

            let selectedTab = try XCTUnwrap(scene.tabButtons.first { $0.state == .on })
            for width in [800.0, 720.0] {
                resize(scene.window, to: width)
                try assertUsageVisible(scene)
                XCTAssertTrue(bar.window === scene.window)
                XCTAssertGreaterThanOrEqual(bar.bounds.width + 0.5, TerminalSearchBar.minimumWidth, "視窗寬 \(width)pt")
                XCTAssertLessThanOrEqual(bar.bounds.width, TerminalSearchBar.preferredWidth + 0.5, "視窗寬 \(width)pt")
                try assertTabVisible(selectedTab, scene)
                XCTAssertLessThanOrEqual(frame(of: bar).maxX, frame(of: scene.usage).minX + 0.5)
            }
            XCTAssertLessThan(bar.bounds.width, TerminalSearchBar.preferredWidth)

            resize(scene.window, to: 1500)
            let providers = AgentUsagePreferences.enabledProviders
            AgentUsagePreferences.enabledProviders = []
            waitUntil("關閉用量後工具列移除膠囊") { scene.usage.window == nil }
            layout(scene.window)
            XCTAssertEqual(bar.bounds.width, TerminalSearchBar.preferredWidth, accuracy: 1, "關閉用量時搜尋列仍是偏好寬度")

            resize(scene.window, to: 800)
            XCTAssertNil(scene.usage.window)
            XCTAssertTrue(bar.window === scene.window)
            XCTAssertGreaterThanOrEqual(bar.bounds.width + 0.5, TerminalSearchBar.minimumWidth, "800pt 關閉用量")
            XCTAssertLessThanOrEqual(bar.bounds.width, TerminalSearchBar.preferredWidth + 0.5, "800pt 關閉用量")
            try assertTabVisible(selectedTab, scene)

            resize(scene.window, to: 1500)
            AgentUsagePreferences.enabledProviders = providers
            waitUntil("重新顯示用量") { scene.usage.window === scene.window }
            search.end()
            layout(scene.window)
            XCTAssertTrue(bar.isHidden)
            try assertUsageVisible(scene)
            XCTAssertEqual(labels(in: scene.usage), original)
        }
    }

    func testSelectedTabWithWaitingBadgeStaysVisibleDuringSearch() throws {
        try withWindow { scene in
            scene.manager.selectTab(atIndex: 0, in: scene.workspace)
            let tab = try XCTUnwrap(scene.manager.selectedWorkspace?.selectedTab)
            let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
            let session = try XCTUnwrap(scene.manager.liveSession(sessionID) as? FakeTerminalSession)
            let pasteboard = NSPasteboard(name: .init("SplexTests.find.\(UUID())"))
            defer { pasteboard.releaseGlobally() }
            let search = TerminalSearchController(
                perform: { _ in }, findPasteboard: TerminalFindPasteboard(pasteboard: pasteboard))
            session.searchTarget = TerminalSearchTarget(
                controller: search, terminalFocusView: session.focusView, commandResponder: session.view, onFieldFocus: {})
            scene.content.reload()
            scene.manager.setAgentWaiting(AgentWaiting(text: "等你授權", since: Date()), for: sessionID)
            search.begin(needle: "abc")

            let selected = try XCTUnwrap(scene.tabButtons.first { $0.state == .on })
            let tabView = try XCTUnwrap(selected.superview)
            let badge = try XCTUnwrap(Self.descendants(of: StatusBadge.self, in: tabView).first)
            for width in [720.0, 800.0] {
                resize(scene.window, to: width)
                XCTAssertEqual(badge.status, .waiting)
                XCTAssertFalse(badge.isHiddenOrHasHiddenAncestor)
                let searchBar = scene.content.searchBar
                XCTAssertTrue(searchBar.window === scene.window)
                XCTAssertGreaterThanOrEqual(searchBar.bounds.width + 0.5, TerminalSearchBar.minimumWidth)
                try assertUsageVisible(scene, "視窗寬 \(width)pt")
                try assertTabVisible(selected, scene)
            }
        }
    }

    @MainActor
    private struct Scene {
        let controller: MainWindowController
        let window: NSWindow
        let manager: WorkspaceManager
        let workspace: WorkspaceID
        let engine: FakeTerminalEngine
        let split: NSSplitViewController
        let content: WorkspaceContentViewController
        let strip: TabStripView
        let usage: AgentUsageStatusView
        let issueDefaults: UserDefaults
        let fixture: AgentUsageHomeFixture

        var tabButtons: [NSButton] { TitlebarCrowdingTests.tabButtons(in: strip) }
    }

    private func withWindow(_ check: (Scene) throws -> Void) throws {
        let previousProviders = UserDefaults.standard.object(forKey: "SplexUsageProviders")
        AgentUsagePreferences.enabledProviders = [.claude, .codex]
        defer { UserDefaults.standard.set(previousProviders, forKey: "SplexUsageProviders") }
        let home = try CodexHomeFixture()
        defer { home.remove() }
        let fixture = AgentUsageHomeFixture(home: home.home)
        try fixture.writeTitlebarUsage()
        let engine = FakeTerminalEngine()
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
            autosaver: nil, locateConversation: { _ in nil })
        let workspace = try manager.createWorkspace(name: "Usage", workingDirectory: home.home.path, linkToProject: false)
        for index in titles.indices { addTab(to: manager, workspace: workspace, index: index) }
        let issues = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager, agentSources: fixture.agentSources, logRoot: TestCheckLogs.root,
            gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
            issueListDefaults: issues.defaults)
        let window = try XCTUnwrap(controller.window)
        defer { withExtendedLifetime(controller) { window.orderOut(nil) } }
        window.setFrameAutosaveName("")
        window.alphaValue = 0
        window.orderBack(nil)
        resize(window, to: 1500)
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        split.splitViewItems[0].isCollapsed = false
        layout(window)
        split.splitView.setPosition(240, ofDividerAt: 0)
        let content = try XCTUnwrap(split.splitViewItems[1].viewController as? WorkspaceContentViewController)
        let strip = try XCTUnwrap(content.tabStripView as? TabStripView)
        waitUntil("用量項目已建立") { window.toolbar?.items.contains { $0.itemIdentifier == MainWindowController.usageToolbarItem } == true }
        let usage = try XCTUnwrap(window.toolbar?.items.first { $0.itemIdentifier == MainWindowController.usageToolbarItem }?.view
                                   as? AgentUsageStatusView)
        defer { usage.stopPolling() }
        layout(window)
        try check(Scene(controller: controller, window: window, manager: manager, workspace: workspace, engine: engine, split: split,
                        content: content, strip: strip, usage: usage, issueDefaults: issues.defaults, fixture: fixture))
    }

    private func addTab(to manager: WorkspaceManager, workspace: WorkspaceID, index: Int) {
        if index > 0 { manager.newTab(in: workspace) }
        if let id = manager.selectedWorkspace?.selectedTab?.id {
            manager.renameTab(id, in: workspace, to: titles[index % titles.count])
        }
    }

    private func resize(_ window: NSWindow, to width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: 640))
        layout(window)
    }

    private func layout(_ window: NSWindow) {
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        window.contentView?.superview?.layoutSubtreeIfNeeded()
    }

    private func assertUsageVisible(_ scene: Scene, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(scene.usage.window === scene.window, "用量膠囊在主視窗中。\(message)", file: file, line: line)
        let toolbar = try XCTUnwrap(scene.window.toolbar)
        XCTAssertTrue(toolbar.visibleItems?.contains { $0.view === scene.usage } == true, message, file: file, line: line)
        guard scene.usage.window === scene.window else { return }
        let trailing = try XCTUnwrap(toolbar.flattenedItems.first { $0.itemIdentifier == MainWindowController.gitHistoryToolbarItem }?.view)
        XCTAssertLessThanOrEqual(frame(of: scene.strip).maxX, frame(of: scene.usage).minX + 0.5, file: file, line: line)
        XCTAssertLessThanOrEqual(frame(of: scene.usage).maxX, frame(of: trailing).minX + 0.5, file: file, line: line)
        assertCapsuleProviders(scene.usage, file: file, line: line)
        for capsule in scene.usage.arrangedSubviews {
            let rings = Self.descendants(of: AgentUsageRingView.self, in: capsule)
            let labels = Self.descendants(of: NSTextField.self, in: capsule).filter { !$0.isHiddenOrHasHiddenAncestor }
            for view in (rings as [NSView]) + labels {
                let displayed = view.convert(view.bounds, to: capsule)
                XCTAssertFalse(displayed.isEmpty, message, file: file, line: line)
                XCTAssertTrue(capsule.bounds.insetBy(dx: -0.5, dy: -0.5).contains(displayed), message, file: file, line: line)
            }
            for label in labels {
                XCTAssertGreaterThanOrEqual(label.bounds.width + 0.5, label.attributedStringValue.size().width,
                                            message, file: file, line: line)
            }
        }
    }

    private func assertCapsuleProviders(_ usage: AgentUsageStatusView, file: StaticString = #filePath, line: UInt = #line) {
        let labels = usage.arrangedSubviews.compactMap { ($0 as? NSButton)?.accessibilityLabel() }
        XCTAssertEqual(labels.map { $0.components(separatedBy: "：").first }, ["Claude", "Codex"], file: file, line: line)
    }

    private func assertTabVisible(_ button: NSButton, _ scene: Scene, file: StaticString = #filePath, line: UInt = #line) throws {
        let clip = try XCTUnwrap(scene.strip.subviews.compactMap { $0 as? NSScrollView }.first?.contentView)
        let tab = try XCTUnwrap(button.superview)
        let tabFrame = frame(of: tab)
        let viewport = frame(of: clip).insetBy(dx: -0.5, dy: -0.5)
        XCTAssertFalse(tabFrame.isEmpty, file: file, line: line)
        XCTAssertTrue(viewport.contains(tabFrame), "\(button.title) 的 \(tabFrame) 應完整位於 \(viewport)", file: file, line: line)
    }

    private func frame(of view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

    private static func tabButtons(in strip: TabStripView) -> [NSButton] {
        descendants(of: NSButton.self, in: strip).filter { $0.accessibilityRole() == .radioButton }
    }

    private func labels(in view: NSView) -> [String] {
        Self.descendants(of: NSTextField.self, in: view).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private static func descendants<View: NSView>(of type: View.Type, in view: NSView) -> [View] {
        view.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }
}

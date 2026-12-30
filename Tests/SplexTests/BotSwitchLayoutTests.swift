import AppKit
import XCTest
@testable import Splex

/// 我的單與 Bot 對話來回切換時的版面。捲軸樣式由測試指定，不看系統設定。
@MainActor
final class BotSwitchLayoutTests: XCTestCase {
    private static let longRepo = "industrial-water-monitoring"
    /// 驗收指令用啟動參數指定捲軸樣式，確認程序真的採用。
    func testLaunchArgumentSelectsScrollerStyle() throws {
        guard let expected = ProcessInfo.processInfo.environment["SPLEX_EXPECTED_SCROLLBARS"] else { throw XCTSkip("沒有指定捲軸樣式") }
        switch expected {
        case "Always": XCTAssertEqual(NSScroller.preferredScrollerStyle, .legacy)
        case "WhenScrolling": XCTAssertEqual(NSScroller.preferredScrollerStyle, .overlay)
        default: XCTFail("未知的捲軸樣式 "+expected)
        }
    }

    func testRepeatedSwitchingKeepsWindowAndSidebarWidth() async throws {
        for style in [NSScroller.Style.legacy, .overlay] {
            let host = try await makeHost(width: 1180)
            try await host.openIssue()
            XCTAssertTrue(host.content.isShowingGitLab)
            XCTAssertFalse(host.controller.isInspectorVisible)
            XCTAssertEqual(host.sidebar.frame.width, 240, accuracy: 1)
            try await apply(style, to: host.scroll)
            let guardrail = LayoutGuard(host.scroll)
            for (step, showsBot) in [("開 Bot", true), ("開我的單", false), ("再開 Bot", true)] {
                if showsBot { host.showBot() } else { host.controller.toggleGitLab(nil) }
                try await settle()
                XCTAssertEqual(host.content.isShowingBotChat, showsBot, step)
                XCTAssertEqual(host.content.isShowingGitLab, !showsBot, step)
                XCTAssertEqual(host.scroll.scrollerStyle, style, step)
                XCTAssertLessThan(guardrail.changes, LayoutGuard.limit, step)
                XCTAssertEqual(host.window.frame.width, 1180, accuracy: 1, step)
                XCTAssertEqual(host.sidebar.frame.width, 240, accuracy: 1, step)
            }
        }
    }

    func testOpenFilePaneKeepsLayoutAndFocusAcrossIssueHandoff() async throws {
        let host = try await makeHost(width: 950)
        host.window.appearance = NSAppearance(named: .darkAqua)
        let manager = host.fixture.workspaces
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
        let file = host.fixture.repository.appendingPathComponent("README.md")
        try "# 檔案窗格\n\n這份 Markdown 會留在原本的 Tab。\n".write(to: file, atomically: true, encoding: .utf8)
        host.content.setFilePaneOccluded(false)
        manager.openFilePaneLink(TerminalLink(text: file.path, source: .detected), in: tab) { _ in
            XCTFail("文字檔應在檔案窗格開啟")
        }
        try await host.fixture.wait {
            self.botViews(FilePaneView.self, in: host.content.view).first?.text.string.contains("留在原本的 Tab") == true
        }
        let pane = try XCTUnwrap(botViews(FilePaneView.self, in: host.content.view).first)
        let root = try XCTUnwrap(host.window.contentView)
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(host.window.makeFirstResponder(pane.text))
        host.content.synchronizeFilePaneFocus()
        let state = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.filePane)
        let width = pane.frame.width
        XCTAssertGreaterThan(width, 0)
        try writeScreenshot("file-pane-switch-terminal", of: root)

        func assertScreen(issues: Bool, bot: Bool, focus: NSResponder, file: StaticString = #filePath, line: UInt = #line) {
            host.content.reload()
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.window.frame.width, 950, accuracy: 1, file: file, line: line)
            XCTAssertEqual(host.content.isShowingGitLab, issues, file: file, line: line)
            XCTAssertEqual(host.content.isShowingBotChat, bot, file: file, line: line)
            XCTAssertEqual(pane.isHiddenOrHasHiddenAncestor, issues || bot, file: file, line: line)
            XCTAssertTrue(host.window.firstResponder === focus, file: file, line: line)
            XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane, state, file: file, line: line)
        }

        try await host.openIssue()
        try await apply(.legacy, to: host.scroll)
        let table = host.content.gitLab.listView.table
        assertScreen(issues: true, bot: false, focus: table)
        try writeScreenshot("file-pane-switch-issues", of: root)
        let guardrail = LayoutGuard(host.scroll)
        let issue = try XCTUnwrap(host.content.gitLab.selectedItem)
        let handoff = try XCTUnwrap(IssueHandoff(item: issue, introduction: "請處理這張單："))
        let choice = NSMenuItem()
        choice.representedObject = IssueBotMenu.Choice(selection: .group(host.fixture.group.id), handoff: handoff)
        host.controller.chooseIssueBot(choice)
        try await host.fixture.wait { host.controller.botChat?.composer.string == handoff.prompt }
        try await settle()
        let chat = try XCTUnwrap(host.controller.botChat)
        XCTAssertEqual(chat.groupID, host.fixture.group.id)
        assertScreen(issues: false, bot: true, focus: chat.composer)
        XCTAssertLessThan(guardrail.changes, LayoutGuard.limit)
        try writeScreenshot("file-pane-switch-bot", of: root)

        host.controller.toggleGitLab(nil)
        try await settle()
        assertScreen(issues: true, bot: false, focus: table)
        host.controller.toggleGitLab(nil)
        try await settle()
        assertScreen(issues: false, bot: false, focus: pane.text)
        XCTAssertEqual(pane.frame.width, width, accuracy: 1)
        XCTAssertTrue(pane.text.string.contains("留在原本的 Tab"))
    }

    /// 第一組是窄視窗；第二組是預設視窗配長單號的已關閉單。兩組第一次打開 Bot 就會停不下來。
    func testOpeningBotSettlesAtRiskyWidths() async throws {
        for (width, detailWidth, repo, closed) in [(CGFloat(950), CGFloat(127), "demo", false), (1180, 357, Self.longRepo, true)] {
            for screen in NSScreen.screens {
                let host = try await makeHost(width: width, on: screen, repo: repo, closed: closed)
                host.window.orderFront(nil)
                try await host.openIssue()
                try await apply(.legacy, to: host.scroll)
                let guardrail = LayoutGuard(host.scroll)
                host.showBot()
                try await settle()
                XCTAssertTrue(host.content.isShowingBotChat)
                XCTAssertEqual(host.content.gitLab.listView.frame.width, 260, accuracy: 1)
                XCTAssertTrue(host.window.isVisible)
                XCTAssertEqual(host.window.screen, screen)
                XCTAssertEqual(host.detail.frame.width, detailWidth, accuracy: 2, "要真的落在會反覆排版的寬度")
                try assertSettled(host.scroll, guardrail, style: .legacy, "\(width)")
                host.window.orderOut(nil)
            }
        }
    }

    /// 每一組都是修正前停不下來的內容與寬度；同一個畫面依序換三次捲軸樣式。
    func testDetailSettlesWhenBylineIsSqueezed() async throws {
        let long = Self.longRepo + "#1234"
        for (ref, closed, width) in [("demo#12", false, CGFloat(127)), ("demo#12", true, 180), ("water-monitor#1234", true, 260),
                                     (long, false, 300), (long, true, 357)] {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 1000), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.orderOut(nil) }
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 1000))
            window.contentView = root
            let detail = GitLabDetailView(openURL: { _ in })
            detail.frame = NSRect(x: 0, y: 0, width: width, height: 1000)
            root.addSubview(detail)
            detail.show(item: GitLabTestFixtures.item(ref: ref, description: "內文", assignees: [GitLabTestFixtures.bob],
                isClosed: closed, closedAt: closed ? Date(timeIntervalSince1970: 1_000) : nil),
                me: nil, notes: nil, baseURL: nil, now: Date(timeIntervalSince1970: 2_000))
            let scroll = try XCTUnwrap(detail.subviews.compactMap { $0 as? NSScrollView }.first)
            for style in [NSScroller.Style.overlay, .legacy, .overlay] {
                detail.setFrameSize(NSSize(width: width, height: 1000))
                try await apply(style, to: scroll)
                let content = try XCTUnwrap(scroll.documentView).frame.height, guardrail = LayoutGuard(scroll)
                detail.setFrameSize(NSSize(width: width, height: content - 40))
                try await settle(1)
                XCTAssertEqual(scroll.contentView.frame.height, content - 40, accuracy: 1, "可視高度要真的變小")
                XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.contentView.frame.height, "內容要超出可視高度")
                try assertSettled(scroll, guardrail, style: style, "\(ref) \(closed) \(width)")
            }
        }
    }

    /// 固定捲軸下，留言從載入中換成多串長留言，再換成短內容；捲軸槽寬不能跟著內容改變。
    func testChangingNotesSettles() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 643), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 643))
        window.contentView = root
        let detail = GitLabDetailView(openURL: { _ in })
        detail.frame = NSRect(x: 0, y: 0, width: 357, height: 643)
        root.addSubview(detail)
        let now = Date(timeIntervalSince1970: 2_000)
        let item = GitLabTestFixtures.item(ref: Self.longRepo + "#1234", description: "內文", assignees: [GitLabTestFixtures.bob],
                                           isClosed: true, closedAt: Date(timeIntervalSince1970: 1_000))
        func notes(_ count: Int, _ body: String) -> GitLabBoard.NotesState {
            .loaded(GitLabNotes(notes: (1...count).map {
                GitLabNote(id: $0, author: GitLabTestFixtures.bob, body: "\(body)\($0)", createdAt: now, isSystem: false)
            }, hasMore: false))
        }
        let long = String(repeating: "這段留言會折成很多行。\n\n- 項目 `code`\n\n", count: 8)
        detail.show(item: item, me: nil, notes: .loading, baseURL: nil, now: now)
        let scroll = try XCTUnwrap(detail.subviews.compactMap { $0 as? NSScrollView }.first)
        try await apply(.legacy, to: scroll)
        let width = scroll.contentView.frame.width
        try assertSettled(scroll, LayoutGuard(scroll), style: .legacy, "載入留言")
        XCTAssertTrue(botViews(NSTextField.self, in: detail).contains { $0.stringValue == "讀取留言中…" })
        for (step, state, marker, overflows) in [("長留言", notes(6, long), "這段留言會折成很多行。", true), ("短內容", notes(1, "短"), "短1", false)] {
            let guardrail = LayoutGuard(scroll)
            detail.show(item: item, me: nil, notes: state, baseURL: nil, now: now)
            try await settle(2)
            XCTAssertTrue(botViews(GitLabTextView.self, in: detail).contains { $0.string.contains(marker) }, step)
            XCTAssertEqual(try XCTUnwrap(scroll.documentView).frame.height > scroll.contentView.frame.height, overflows, step)
            XCTAssertEqual(scroll.contentView.frame.width, width, accuracy: 0.5, step)
            try assertSettled(scroll, guardrail, style: .legacy, step)
        }
    }

    func testNothingIsClippedHorizontally() async throws {
        for width in [CGFloat(640), 1180] {
            let host = try await makeHost(width: width)
            host.window.appearance = NSAppearance(named: .darkAqua)
            try await host.openIssue()
            for style in [NSScroller.Style.legacy, .overlay] {
                try await apply(style, to: host.scroll)
                let clip = host.scroll.contentView
                XCTAssertEqual(host.window.frame.size, NSSize(width: width, height: 720))
                XCTAssertEqual(clip.frame.width, NSScrollView.contentSize(forFrameSize: host.scroll.frame.size, horizontalScrollerClass: nil,
                    verticalScrollerClass: style == .legacy ? NSScroller.self : nil, borderType: .noBorder, controlSize: .regular, scrollerStyle: style).width, accuracy: 0.5)
                let labels = botViews(NSTextField.self, in: host.detail).filter { $0.stringValue == "t12" }
                let buttons = botViews(NSButton.self, in: host.detail).filter { ["在瀏覽器開啟", "拷貝連結", "留言"].contains($0.title) }
                XCTAssertEqual(labels.count, 1)
                XCTAssertEqual(buttons.map(\.title).sorted(), ["在瀏覽器開啟", "拷貝連結", "留言"].sorted())
                if style == .overlay {
                    XCTAssertEqual(clip.frame.width, host.detail.bounds.width, accuracy: 0.5)
                }
                for view in labels as [NSView] + buttons {
                    let frame = view.convert(view.bounds, to: clip)
                    XCTAssertFalse(view.isHiddenOrHasHiddenAncestor)
                    XCTAssertGreaterThanOrEqual(frame.minX, clip.bounds.minX - 2)
                    XCTAssertLessThanOrEqual(frame.maxX, clip.bounds.maxX)
                }
            }
        }
    }

    /// 長名字與長提示不能把輸入列撐出對話區，也不能撐寬視窗。
    func testLongHintsStayInsideTheConversation() async throws {
        let longName = String(repeating: "總", count: 20)
        for (size, name, inputWidth, inspector) in [(NSSize(width: 640, height: 360), longName, CGFloat(367), false), (NSSize(width: 950, height: 720), longName, 356, true),
                                                    (NSSize(width: 1180, height: 720), "總監", 586, true), (NSSize(width: 1512, height: 900), longName, 680, true)] {
            let host = try await makeHost(width: size.width, height: size.height, leadName: name)
            host.controller.showBotGroup(host.fixture.group.id)
            let chat = try XCTUnwrap(host.controller.botChat), parts = try ChatFooter(chat)
            for (state, draft, hint) in [("空", "", ""), ("超過字數", String(repeating: "字", count: 20_001), ""), ("長錯誤", "短", Self.longHint)] {
                chat.composer.string = draft
                chat.textDidChange(Notification(name: NSText.didChangeNotification))
                if !hint.isEmpty { parts.feedback.stringValue = hint; parts.feedback.isHidden = false }
                try await settle(1)
                let note = "\(size) \(state)"
                XCTAssertEqual(host.window.frame.size, size, note)
                XCTAssertEqual(host.controller.isInspectorVisible, inspector, note)
                parts.assertPlaced(width: inputWidth, note)
            }
        }
    }

    /// 同一個視窗縮放時，第一次同步排版就要排對；提示換行不能讓閱讀位置跑掉。
    func testFirstLayoutAfterResizeKeepsFooterAndReadingPosition() async throws {
        let host = try await makeHost(width: 1180, leadName: String(repeating: "總", count: 20), messages: 24)
        let root = try XCTUnwrap(host.window.contentView)
        host.controller.showBotGroup(host.fixture.group.id)
        let chat = try XCTUnwrap(host.controller.botChat), parts = try ChatFooter(chat)
        root.layoutSubtreeIfNeeded()
        parts.assertPlaced(width: 586, "第一次打開")
        parts.feedback.stringValue = Self.longHint
        parts.feedback.isHidden = false
        try await settle(1)
        let clip = chat.history.contentView, document = try XCTUnwrap(chat.history.documentView)
        func move(to y: CGFloat) { clip.scroll(to: NSPoint(x: 0, y: y)); chat.history.reflectScrolledClipView(clip) }
        for (place, atBottom) in [("貼底", true), ("中段", false)] {
            host.window.setContentSize(NSSize(width: 1180, height: 720))
            root.layoutSubtreeIfNeeded()
            try await settle(1)
            for (width, inputWidth) in [(CGFloat(950), CGFloat(356)), (1180, 586), (950, 356)] {
                let rows = botViews(BotChatHistoryRow.self, in: document)
                XCTAssertEqual(rows.count, 24)
                let row = try XCTUnwrap(rows.dropFirst(9).first), note = "\(place) → \(width)"
                move(to: atBottom ? document.bounds.height - clip.bounds.height : row.frame.minY + 5)
                let oldHint = parts.feedback.frame.height
                host.window.setContentSize(NSSize(width: width, height: 720))
                root.layoutSubtreeIfNeeded()
                func state() -> [CGFloat] { [parts.input.frame.width, parts.feedback.frame.height, clip.bounds.height, clip.bounds.minY, row.frame.minY, document.bounds.height] }
                let first = state()
                parts.assertPlaced(width: inputWidth, note)
                XCTAssertNotEqual(parts.feedback.frame.height, oldHint, "提示要真的重新折行：" + note)
                if atBottom { XCTAssertEqual(clip.bounds.maxY, document.bounds.height, accuracy: 1, note) }
                else { XCTAssertEqual(clip.bounds.minY - row.frame.minY, 5, accuracy: 1, note) }
                root.needsLayout = true
                host.window.updateConstraintsIfNeeded()
                root.layoutSubtreeIfNeeded()
                XCTAssertEqual(state(), first, "第二次排版：" + note)
                try await settle(1)
                XCTAssertEqual(state(), first, "畫面更新後：" + note)
            }
        }
    }

    func testScreenshots() async throws {
        guard let folder = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"], !folder.isEmpty else { throw XCTSkip("沒有指定截圖目錄") }
        for (name, size, showsBot) in [("issue-640", NSSize(width: 640, height: 720), false), ("issue-1180", NSSize(width: 1180, height: 720), false),
                                       ("chat-1180", NSSize(width: 1180, height: 720), true), ("chat-1512", NSSize(width: 1512, height: 900), true)] {
            let host = try await makeHost(width: size.width, height: size.height)
            host.window.appearance = NSAppearance(named: .darkAqua)
            try await host.openIssue()
            try await apply(.legacy, to: host.scroll)
            if showsBot { host.controller.showBotGroup(host.fixture.group.id) }
            try await settle()
            XCTAssertEqual(host.content.isShowingBotChat, showsBot, name)
            XCTAssertEqual(host.content.isShowingGitLab, !showsBot, name)
            XCTAssertEqual(host.scroll.scrollerStyle, .legacy)
            try writeScreenshot("bot-switch-\(name)", of: XCTUnwrap(host.window.contentView))
            XCTAssertEqual(host.window.frame.size, size, name)
        }
    }

    private func writeScreenshot(_ name: String, of root: NSView) throws {
        guard let folder = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"], !folder.isEmpty else { return }
        let image = try XCTUnwrap(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: image)
        try XCTUnwrap(image.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }

    // MARK: - 輔助

    private static let longHint = String(repeating: "無法儲存 bots.json。/Users/example/Library/Application Support/Splex ", count: 6)

    @MainActor
    private struct ChatFooter {
        let chat: BotChatView, input: NSView, footer: NSView, area: NSView, feedback: NSTextField
        init(_ chat: BotChatView) throws {
            self.chat = chat
            input = try XCTUnwrap(chat.sendButton.superview)
            footer = try XCTUnwrap(input.superview)
            area = try XCTUnwrap(footer.superview)
            feedback = try XCTUnwrap(footer.subviews.last as? NSTextField)
        }
        func assertPlaced(width: CGFloat, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(input.frame.width, width, accuracy: 1, note, file: file, line: line)
            XCTAssertEqual(input.frame.width, min(680, area.bounds.width - 32), accuracy: 1, note, file: file, line: line)
            XCTAssertEqual(footer.frame.midX, area.bounds.midX, accuracy: 1, note, file: file, line: line)
            let send = chat.sendButton.convert(chat.sendButton.bounds, to: input)
            XCTAssertFalse(chat.sendButton.isHiddenOrHasHiddenAncestor, note, file: file, line: line)
            XCTAssertGreaterThanOrEqual(send.minX, 0, note, file: file, line: line)
            XCTAssertLessThanOrEqual(send.maxX, input.bounds.maxX + 0.5, note, file: file, line: line)
        }
    }

    /// 連續變動到上限就關掉自動收起，讓測試用斷言失敗，不讓 AppKit 結束程序。
    @MainActor
    private final class LayoutGuard {
        static let limit = 20
        private(set) var changes = 0
        private var tokens: [any NSObjectProtocol] = []
        init(_ scroll: NSScrollView) {
            scroll.contentView.postsFrameChangedNotifications = true
            tokens = [NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self, weak scroll] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.changes += 1
                    if self.changes == Self.limit { scroll?.autohidesScrollers = false }
                }
            }]
        }
        isolated deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }

    /// 沒有碰到保護上限，而且從根視圖同步再排一次之後，尺寸都不再變。
    private func assertSettled(_ scroll: NSScrollView, _ guardrail: LayoutGuard, style: NSScroller.Style, _ note: String,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let document = try XCTUnwrap(scroll.documentView), window = try XCTUnwrap(scroll.window)
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        func sizes() -> [NSSize] { ([scroll.contentView] + all(document)).map(\.frame.size) }
        XCTAssertLessThan(guardrail.changes, LayoutGuard.limit, note, file: file, line: line)
        let before = sizes(), changes = guardrail.changes
        XCTAssertGreaterThan(botViews(GitLabTextView.self, in: document).count, 0, "要包含內文", file: file, line: line)
        for view in [scroll] + all(document) { view.needsUpdateConstraints = true; view.needsLayout = true }
        window.updateConstraintsIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(sizes(), before, note, file: file, line: line)
        XCTAssertEqual(guardrail.changes, changes, note, file: file, line: line)
        XCTAssertEqual(scroll.scrollerStyle, style, note, file: file, line: line)
    }

    /// 系統可能晚一點才把樣式改掉；指定後要連續維持一段時間才算數，逾時就失敗。
    private func apply(_ style: NSScroller.Style, to scroll: NSScrollView) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        var stable = 0
        while stable < 5 {
            guard ContinuousClock.now < deadline else {
                XCTFail("捲軸樣式預期 \(style.rawValue)，實際 \(scroll.scrollerStyle.rawValue)，系統偏好 \(NSScroller.preferredScrollerStyle.rawValue)")
                throw CocoaError(.fileReadUnknown)
            }
            if scroll.scrollerStyle != style {
                scroll.scrollerStyle = style
                stable = 0
            }
            try await Task.sleep(for: .milliseconds(50))
            if scroll.scrollerStyle == style { stable += 1 }
        }
    }

    @MainActor
    private struct Host {
        let fixture: BotWorkFixture, controller: MainWindowController, window: NSWindow, board: GitLabBoard
        let content: WorkspaceContentViewController, sidebar: NSView, closed: Bool
        var detail: GitLabDetailView { content.gitLab.detailView }
        var scroll: NSScrollView { detail.subviews.compactMap { $0 as? NSScrollView }.first! }
        func showBot() { controller.showBot(fixture.center.bots[0].id) }
        func openIssue() async throws {
            controller.toggleGitLab(nil)
            try await fixture.wait { board.visibleItems.contains { $0.id == 12 } }
            if closed { content.gitLab.toggleClosedCollapsed(for: .issue) }
            board.select(12, byUser: true)
            try await fixture.wait { content.gitLab.selectedItem?.id == 12 }
            for _ in 0..<4 { try await Task.sleep(for: .milliseconds(80)) }
        }
    }

    private func settle(_ rounds: Int = 5) async throws { for _ in 0..<rounds { try await Task.sleep(for: .milliseconds(80)) } }

    private func makeHost(width: CGFloat, height: CGFloat = 720, on screen: NSScreen? = nil, repo: String = "demo", closed: Bool = false,
                          leadName: String = "總監", messages: Int = 0) async throws -> Host {
        let fixture = try await BotWorkFixture(leadName: leadName), number = repo == "demo" ? 12 : 1234
        if messages > 0 {
            guard case .loaded(var document) = fixture.botStore.load() else { throw CocoaError(.fileReadUnknown) }
            document.conversations[fixture.group.conversationID] = (1...messages).map {
                BotMessage(id: BotMessageID(), botID: fixture.group.leadID, sender: .user,
                           content: "\($0) " + String(repeating: "模擬對話會隨著視窗寬度換行。", count: 12), time: Date(timeIntervalSince1970: 100), state: .completed)
            }
            try fixture.botStore.save(document)
            fixture.reload()
        }
        try await fixture.run("remote", "add", "origin", "https://github.com/octo/\(repo).git")
        _ = try fixture.workspaces.createWorkspace(name: "Splex", workingDirectory: fixture.repository.path, linkToProject: false)
        let doubles = makeIssueListDoubles(), transport = GitLabFakeTransport()
        var issue = GitHubJSON.issue(id: 12, number: number, repo: "octo/\(repo)", body: "內文")
        if closed { issue = issue.replacingOccurrences(of: #""state":"open""#, with: #""state":"closed","closed_at":"\#(ISO8601DateFormatter().string(from: Date()))""#) }
        transport.set("user", .respond(GitHubTestJSON.user))
        transport.set("issues", .respond(GitHubJSON.list([issue])))
        transport.set("project-issues/octo/\(repo)", .respond(GitHubJSON.list([issue])))
        transport.set("/repos/octo/\(repo)/issues/\(number)/comments", .respond(GitHubJSON.list([GitHubJSON.comment(id: 1)])))
        let board = GitLabBoard(environment: .fakeGitHub(transport: transport, defaults: doubles.defaults))
        let controller = MainWindowController(manager: fixture.workspaces, agentSources: AgentUsageHomeFixture.emptyAgentSources,
            tasks: fixture.tasks, botCenter: fixture.center, git: fixture.git, makeCheckRunner: { BotTestCheckRunner() },
            logRoot: fixture.directory.url.appendingPathComponent("window-logs"), gitLab: doubles.gitLab, gitHub: board,
            scopeResolver: IssueScopeResolver(probe: IssueLocationProbe()), issueListDefaults: doubles.defaults,
            issueRefresher: IssueAutoRefresher(boards: []))
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        window.setContentSize(NSSize(width: width, height: height))
        if let screen { window.setFrameOrigin(screen.visibleFrame.origin) }
        let content = try botContent(window)
        // 分欄會記住上次寬度，測試固定從最窄的 260 開始。
        content.gitLab.splitView.autosaveName = nil
        content.gitLab.listView.setFrameSize(NSSize(width: 260, height: content.gitLab.listView.frame.height))
        addTeardownBlock { @MainActor [controller] in
            controller.window?.orderOut(nil); board.cancelAll(); fixture.center.prepareForTermination()
        }
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        return Host(fixture: fixture, controller: controller, window: window, board: board, content: content,
                    sidebar: split.splitViewItems[0].viewController.view, closed: closed)
    }
}

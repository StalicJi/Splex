import AppKit
import XCTest
@testable import Splex

@MainActor
final class TerminalContextMenuTests: XCTestCase {
    private let engine = GhosttyTerminalEngine(configSource: .files([]))
    private var sessions: TerminalSessionManager!
    private var manager: WorkspaceManager!
    private var content: WorkspaceContentViewController!
    private var window: NSWindow!
    private var home: URL!

    override func setUp() async throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("SplexMenu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        sessions = TerminalSessionManager(engine: engine)
        manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: sessions, autosaver: nil,
            locateConversation: { _ in nil })
        let issues = makeIssueListDoubles()
        content = WorkspaceContentViewController(
            manager: manager,
            reviewComments: ReviewCommentBook(), gitLab: issues.gitLab, gitHub: issues.gitHub,
            scopeResolver: issues.scopeResolver)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 520),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = content
        window.setContentSize(NSSize(width: 1000, height: 520))
        manager.onChange = { [weak content] _ in content?.reload() }
    }

    override func tearDown() async throws {
        manager.onChange = nil
        sessions.shutdown()
        window.close()
        content = nil
        window = nil
        try FileManager.default.removeItem(at: home)
    }

    func testMenuOrderValidationAndDisplayOnlyShortcuts() throws {
        let (_, _, session) = try openWorkspace()
        let url = "https://example.com/a:b?c=1"
        showLines("plain", url, in: session)
        let surface = try surface(of: session)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        surface.standardPasteboardOverride = pasteboard
        XCTAssertFalse(surface.hasSelection)

        let plain = try menuOpenedByRightMouseDown(in: session, column: 1, row: 0)
        assertItems(in: plain, hasLink: false)
        XCTAssertFalse(try item("拷貝", in: plain).isEnabled)
        XCTAssertFalse(try item("貼上", in: plain).isEnabled)
        XCTAssertFalse(try item("使用所選範圍尋找", in: plain).isEnabled)
        XCTAssertTrue(try item("全選", in: plain).isEnabled)
        XCTAssertTrue(surface.hasSelection, "Ghostty 仍會選到右鍵點的字\n\(session.visibleText())")

        surface.selectAll(nil)
        XCTAssertTrue(surface.hasSelection)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("menu-paste-test", forType: .string))
        let selectedLink = try menuOpenedByRightMouseDown(in: session, column: 10, row: 1)
        assertItems(in: selectedLink, hasLink: true)
        assertItems(in: try menu(in: session, column: url.count, row: 1), hasLink: false)
        XCTAssertTrue(try item("拷貝", in: selectedLink).isEnabled)
        XCTAssertTrue(try item("使用所選範圍尋找", in: selectedLink).isEnabled)
        XCTAssertTrue(try item("貼上", in: selectedLink).isEnabled)

        func allItems(in menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { item in [item] + (item.submenu.map(allItems(in:)) ?? []) }
        }
        let mainItems = allItems(in: MainMenu.make())
        let shortcuts = [
            "拷貝": "⌘C", "貼上": "⌘V", "全選": "⌘A", "尋找…": "⌘F",
            "使用所選範圍尋找": "⌘E", "向右分割": "⌘D", "向下分割": "⇧⌘D", "關閉窗格": "⌘W",
        ]
        for (title, shortcut) in shortcuts {
            let mainItem = try XCTUnwrap(mainItems.first { $0.title == title })
            let shift = mainItem.keyEquivalentModifierMask.contains(.shift) ? "⇧" : ""
            let command = mainItem.keyEquivalentModifierMask.contains(.command) ? "⌘" : ""
            XCTAssertEqual(shift + command + mainItem.keyEquivalent.uppercased(), shortcut)
            XCTAssertEqual(displayTitle(try item(title, in: selectedLink)), title + "\t" + shortcut)
        }
        XCTAssertEqual(displayTitle(try item("清除畫面", in: selectedLink)), "清除畫面\t⌘K")
        XCTAssertEqual(displayTitle(try item("開啟連結", in: selectedLink)), "開啟連結")
        XCTAssertTrue(selectedLink.items.allSatisfy { $0.keyEquivalent.isEmpty })
    }

    func testContextMenuPastesFileAndURLObjects() throws {
        let (_, _, session) = try openWorkspace()
        let surface = try surface(of: session)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        surface.standardPasteboardOverride = pasteboard
        let file = home.appendingPathComponent("Menu (1) & $HOME")
        try Data().write(to: file)
        let other = home.appendingPathComponent("another file")
        try Data().write(to: other)
        let url = try XCTUnwrap(URL(string: "https://example.test/context-menu"))
        var inputs = 0
        surface.onUserInput = { inputs += 1 }
        let cases = [
            ([file], "ls -1 ", "", [file.path]),
            ([file, other], "printf '<%s>\\n' ", "", ["<\(file.path)>", "<\(other.path)>"]),
            ([url], "printf '%s\\n' '", "'", [url.absoluteString]),
        ]
        for (index, item) in cases.enumerated() {
            let (objects, prefix, suffix, expected) = item
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects(objects.map { $0 as NSURL }))
            let menu = try menu(in: session, column: 0, row: 0)
            session.sendText(prefix)
            try choose("貼上", in: menu)
            XCTAssertEqual(inputs, index + 1)
            session.sendText(suffix)
            session.sendReturnKey()
            for line in expected {
                waitForLine(in: session, description: "右鍵選單的貼上結果") { $0 == line }
            }
        }
    }

    func testMouseReportingSendsRightButtonAndShiftLetsUserOpenMenu() throws {
        let (_, _, session) = try openWorkspace()
        let surface = try surface(of: session)
        run("stty -echo; printf '\\033[?1000h\\033[?1006h'; echo report-ready; IFS= read -r input; "
            + "printf '\\033[?1000l\\033[?1006l'; printf '%s\\n' \"$input\" | cat -v; echo report-ended; stty echo",
            in: session)
        waitForLine(in: session, description: "程式已要求滑鼠回報") { $0 == "report-ready" }

        let down = try mouseEvent(.rightMouseDown, in: session, column: 3, row: 0)
        XCTAssertNil(surface.menu(for: down))
        surface.mouseMoved(with: try mouseEvent(.mouseMoved, in: session, column: 3, row: 0))
        XCTAssertNil(try menuOpened(by: down, on: surface))
        surface.rightMouseUp(with: try mouseEvent(.rightMouseUp, in: session, column: 3, row: 0))

        let shifted = try menuOpenedByRightMouseDown(in: session, column: 3, row: 0, flags: .shift)
        assertItems(in: shifted, hasLink: false)
        surface.rightMouseUp(with: try mouseEvent(.rightMouseUp, in: session, column: 3, row: 0))
        session.sendReturnKey()
        waitForLine(in: session, description: "程式已關掉滑鼠回報") { $0 == "report-ended" }
        let report = #"^\^\[\[<2;\d+;\d+M\^\[\[<2;\d+;\d+m$"#
        XCTAssertTrue(session.visibleText().split(whereSeparator: \.isNewline).contains {
            $0.range(of: report, options: .regularExpression) != nil
        }, "程式應只收到一般右鍵的按下和放開\n\(session.visibleText())")
        assertItems(in: try menu(in: session, column: 3, row: 0), hasLink: false)
    }

    func testActionsUseTheClickedPaneEvenAfterFocusChanges() throws {
        let (workspace, paneA, left) = try openWorkspace()
        let sessionB = try XCTUnwrap(manager.split(paneA, placement: .right, in: workspace, launch: shell))
        let paneB = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        let right = try XCTUnwrap(manager.liveSession(sessionB) as? GhosttyTerminalSession)
        let sessionA = try XCTUnwrap(manager.sessionID(for: paneA, in: workspace))
        let leftPasteboard = NSPasteboard.withUniqueName()
        let rightPasteboard = NSPasteboard.withUniqueName()
        defer {
            leftPasteboard.releaseGlobally()
            rightPasteboard.releaseGlobally()
        }
        try surface(of: left).standardPasteboardOverride = leftPasteboard
        try surface(of: right).standardPasteboardOverride = rightPasteboard
        run("printf '\\033[2J\\033[Hleft-marker\\n'", in: left)
        run("printf '\\033[2J\\033[Hright-marker\\n'", in: right)
        waitForLine(in: left, description: "A 有獨立文字") { $0 == "left-marker" }
        waitForLine(in: right, description: "B 有獨立文字") { $0 == "right-marker" }
        try surface(of: left).selectAll(nil)
        try surface(of: right).selectAll(nil)

        XCTAssertTrue(window.makeFirstResponder(left.focusView))
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.activePaneID, paneA)
        let clicked = try menu(in: right, column: 3, row: 0)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.activePaneID, paneB)
        XCTAssertTrue(window.firstResponder === right.focusView)
        for item in clicked.items where !item.isSeparatorItem {
            XCTAssertNotNil(item.target, item.title)
        }

        XCTAssertTrue(window.makeFirstResponder(left.focusView))
        try choose("拷貝", in: clicked)
        waitUntil("拷貝 B 的文字") {
            rightPasteboard.string(forType: .string)?.contains("right-marker") == true
        }
        XCTAssertFalse(rightPasteboard.string(forType: .string)?.contains("left-marker") == true)
        XCTAssertNil(leftPasteboard.string(forType: .string))

        try choose("清除畫面", in: clicked)
        waitUntil("清除 B 的畫面") { !right.visibleText().contains("right-marker") }
        XCTAssertTrue(left.visibleText().contains("left-marker"))

        try choose("向右分割", in: clicked)
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertEqual(tab.layout.paneIDs, [paneA, paneB, tab.activePaneID])
        XCTAssertTrue(manager.liveSession(sessionA) === left)

        run("printf '\\033]133;A\\007'", in: right)
        waitUntil("B 回到可直接關閉的提示字元") { !right.needsCloseConfirmation }
        try choose("關閉窗格", in: clicked)
        XCTAssertNil(manager.liveSession(sessionB))
        XCTAssertTrue(manager.liveSession(sessionA) === left)
        XCTAssertTrue(left.visibleText().contains("left-marker"))
    }

    func testEveryURLCellOpensTheWholeLinkThroughTheSessionOpener() throws {
        let (_, _, session) = try openWorkspace()
        let url = "https://example.com/path:8080/x?y=1"
        showLines("plain", "詳見\(url) for details", in: session)
        var opened: [String] = []
        session.linkOpener = TerminalLinkOpener(
            open: { opened.append($0.absoluteString) },
            confirm: { _, _, _ in XCTFail("這個網址應直接交給 opener") },
            block: { _, _ in XCTFail("這個網址應通過開啟規則") })
        for column in 4..<(4 + url.count) {
            let menu = try menu(in: session, column: column, row: 1)
            try choose("開啟連結", in: menu)
            XCTAssertEqual(opened.last, url, "網址上的第 \(column - 3) 格")
        }
        XCTAssertEqual(opened, Array(repeating: url, count: url.count))
        for (column, row) in [(1, 0), (1, 1), (4 + url.count, 1), (60, 1)] {
            let menu = try menu(in: session, column: column, row: row)
            XCTAssertFalse(menu.items.contains { title(of: $0) == "開啟連結" })
        }
    }

    func testContextLinkExcludesSurroundingPunctuation() throws {
        let (_, _, session) = try openWorkspace()
        let docs = "https://example.com/docs"
        let wiki = "https://en.wikipedia.org/wiki/Foo_(bar)"
        var opened: [String] = []
        session.linkOpener = TerminalLinkOpener(
            open: { opened.append($0.absoluteString) },
            confirm: { _, _, _ in XCTFail("這些網址應直接交給 opener") },
            block: { _, _ in XCTFail("這些網址應通過開啟規則") })

        for (leading, url, trailing) in [("(", docs, ")"), ("", docs, ","), ("", docs, "."), ("(", wiki, ").")] {
            showLines("plain", leading + url + trailing, in: session)
            let endOfURL = leading.count + url.count
            try choose("開啟連結", in: menu(in: session, column: endOfURL - 1, row: 1))
            XCTAssertEqual(opened.last, url)
            for column in endOfURL..<(endOfURL + trailing.count) {
                let menu = try menu(in: session, column: column, row: 1)
                XCTAssertFalse(menu.items.contains { title(of: $0) == "開啟連結" }, "外部標點第 \(column) 欄")
            }
        }
    }

    func testContextLinkStopsAtCJKPunctuationBeforeAdjacentText() throws {
        let (_, _, session) = try openWorkspace()
        var opened: [String] = []
        session.linkOpener = TerminalLinkOpener(
            open: { opened.append($0.absoluteString) },
            confirm: { _, _, _ in XCTFail("這些網址應直接交給 opener") },
            block: { _, _ in XCTFail("這些網址應通過開啟規則") })

        let cases = [
            ("「", "https://example.com/docs", "」是說明頁"),
            ("", "https://example.com/a", "，然後"),
            ("（", "https://example.com/guide", "）是指南"),
        ]
        for (leading, url, trailing) in cases {
            showLines("plain", leading + url + trailing, in: session)
            let endOfURL = leading.count * 2 + url.count
            try choose("開啟連結", in: menu(in: session, column: endOfURL - 1, row: 1))
            XCTAssertEqual(opened.last, url)
            for column in endOfURL..<(endOfURL + trailing.count * 2) {
                let menu = try menu(in: session, column: column, row: 1)
                XCTAssertFalse(menu.items.contains { title(of: $0) == "開啟連結" }, "標點後第 \(column) 欄")
            }
        }
        XCTAssertEqual(opened, cases.map { $0.1 })
    }

    private var shell: SessionLaunch {
        SessionLaunch(command: "/bin/zsh -f", environment: ["HOME": home.path, "ZDOTDIR": home.path])
    }

    private func openWorkspace() throws -> (WorkspaceID, PaneID, GhosttyTerminalSession) {
        let id = try manager.createWorkspace(name: "Menu", workingDirectory: home.path,
                                             linkToProject: false, firstLaunch: shell)
        var settings = try XCTUnwrap(manager.settingsDraft(for: id))
        settings.defaultCommand = "/bin/zsh -f"
        settings.environment = shell.environment
        try manager.applySettings(settings, to: id)
        let pane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        let sessionID = try XCTUnwrap(manager.sessionID(for: pane, in: id))
        window.contentView?.layoutSubtreeIfNeeded()
        let session = try XCTUnwrap(manager.liveSession(sessionID) as? GhosttyTerminalSession)
        run("printf 'menu-shell-%s\\n' ready", in: session)
        waitForLine(in: session, description: "測試 Shell 已就緒") { $0 == "menu-shell-ready" }
        return (id, pane, session)
    }

    private func showLines(_ first: String, _ second: String, in session: GhosttyTerminalSession) {
        run("printf '\\033[2J\\033[H%s\\n%s\\n' '\(first)' '\(second)'", in: session)
        waitForLine(in: session, description: "指定文字已顯示在終端機") { $0 == second }
    }

    private func surface(of session: GhosttyTerminalSession) throws -> GhosttySurfaceView {
        try XCTUnwrap(session.focusView as? GhosttySurfaceView)
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, in session: GhosttyTerminalSession, column: Int, row: Int,
        flags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        let surface = try surface(of: session)
        let size = session.gridSize
        XCTAssertGreaterThan(size.columns, column)
        XCTAssertGreaterThan(size.rows, row)
        let pixelWidth = Double(session.gridWidthInPixels) / Double(size.columns)
        let cellWidth = surface.convertFromBacking(NSSize(width: pixelWidth, height: 0)).width
        let cellHeight = surface.firstRect(forCharacterRange: NSRange(location: 0, length: 0),
                                           actualRange: nil).height
        XCTAssertGreaterThan(cellWidth, 0)
        XCTAssertGreaterThan(cellHeight, 0)
        // Ghostty 的預設水平和垂直內距都是 2 pt。
        let point = NSPoint(x: 2 + (Double(column) + 0.5) * cellWidth,
                            y: surface.bounds.height - 2 - (Double(row) + 0.5) * cellHeight)
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: surface.convert(point, to: nil), modifierFlags: flags, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func menu(
        in session: GhosttyTerminalSession, column: Int, row: Int, flags: NSEvent.ModifierFlags = [],
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> NSMenu {
        let event = try mouseEvent(.rightMouseDown, in: session, column: column, row: row, flags: flags)
        return try XCTUnwrap(try surface(of: session).menu(for: event), "右鍵應產生終端機選單", file: file, line: line)
    }

    private func menuOpenedByRightMouseDown(
        in session: GhosttyTerminalSession, column: Int, row: Int, flags: NSEvent.ModifierFlags = [],
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> NSMenu {
        let event = try mouseEvent(.rightMouseDown, in: session, column: column, row: row, flags: flags)
        let surface = try surface(of: session)
        return try XCTUnwrap(try menuOpened(by: event, on: surface),
                             "右鍵應產生終端機選單\n\(session.visibleText())", file: file, line: line)
    }

    private func menuOpened(by event: NSEvent, on surface: GhosttySurfaceView) throws -> NSMenu? {
        let build = try XCTUnwrap(surface.makeContextMenu)
        var opened: NSMenu?
        // 保留真正的事件與選單建構流程，在離屏視窗中略過 AppKit 的選單追蹤。
        surface.makeContextMenu = { link, hadSelection in
            opened = build(link, hadSelection)
            return nil
        }
        defer { surface.makeContextMenu = build }
        surface.rightMouseDown(with: event)
        return opened
    }

    private func displayTitle(_ item: NSMenuItem) -> String { item.attributedTitle?.string ?? item.title }

    private func title(of item: NSMenuItem) -> String {
        String(displayTitle(item).prefix { $0 != "\t" })
    }

    private func assertItems(in menu: NSMenu, hasLink: Bool, file: StaticString = #filePath, line: UInt = #line) {
        var expected = ["拷貝", "貼上", "全選", "｜", "尋找…", "使用所選範圍尋找", "｜"]
        if hasLink { expected += ["開啟連結", "｜"] }
        expected += ["向右分割", "向下分割", "｜", "清除畫面", "｜", "關閉窗格"]
        XCTAssertEqual(menu.items.map { $0.isSeparatorItem ? "｜" : title(of: $0) }, expected,
                       file: file, line: line)
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first { self.title(of: $0) == title }, "選單應有「\(title)」")
    }

    private func choose(_ title: String, in menu: NSMenu) throws {
        let item = try item(title, in: menu)
        XCTAssertTrue(item.isEnabled)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex(of: item)))
    }
}

import AppKit
import XCTest
@testable import Splex

@MainActor
final class FilePaneWindowTests: XCTestCase {
    private var directory: URL!
    private var controller: MainWindowController!
    private var manager: WorkspaceManager!
    private var engine: FakeTerminalEngine!
    private var workspace: WorkspaceID!
    private var content: WorkspaceContentViewController!
    private var window: NSWindow!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexFilePaneWindow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directory = directory.resolvingSymlinksInPath()
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        content?.setFilePaneOccluded(true)
        controller = nil
        content = nil
        window = nil
        manager = nil
        engine = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testPreviewSourceReadOnlyAndLinkDispatch() async throws {
        try makeScene()
        let markdown = """
        # 安裝方式

        | 指令 | 說明 |
        | -- | -- |
        | build | 編譯 |

        - 先安裝 Swift
        - 再執行 `swift build`

        ```swift
        let value = 1
        ```

        ![截圖](pic.png)
        [下一份](next.md?x=1#段落)
        [網站](https://example.com)
        [本機](file:///不存在的檔案.txt)
        [自訂](sample://target)
        [指令](javascript:fake())
        [段落](#段落)
        """
        let path = try file("README.md", markdown)
        _ = try file("next.md", "# 第二份")
        _ = try file("pic.png", "\0")
        let swift = try file("Main.swift", "import Foundation\nlet value = 1\n")
        var opened: [URL] = []
        var confirmed: [URL] = []
        var blocked: [TerminalLink.Denial] = []
        content.fileLinkOpener = TerminalLinkOpener(
            open: { opened.append($0) }, confirm: { _, url, _ in confirmed.append(url) },
            block: { reason, _ in blocked.append(reason) })
        let fileView = try await open(path, waitFor: "安裝方式")
        XCTAssertTrue(fileView.text.string.contains("[圖片] 截圖"))
        XCTAssertTrue(fileView.text.string.contains("先安裝 Swift"))
        let storage = try XCTUnwrap(fileView.text.textStorage)
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            XCTAssertNil(value, "圖片應呈現為文字連結")
        }
        XCTAssertTrue(storage.string.contains("build"))
        let nextLinkRange = (storage.string as NSString).range(of: "下一份")
        guard nextLinkRange.location != NSNotFound else { return XCTFail("預覽應顯示下一份的連結") }
        let nextURL = try XCTUnwrap(storage.attribute(.link, at: nextLinkRange.location, effectiveRange: nil) as? URL)
        XCTAssertFalse(fileView.text.isEditable)
        XCTAssertTrue(fileView.text.isSelectable)
        try assertCopy("安裝方式", in: fileView.text)
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(confirmed.isEmpty)

        for link in ["https://example.com", "pic.png", "file:///不存在的檔案.txt", "sample://target", "javascript:fake()", "#段落"] {
            XCTAssertTrue(fileView.textView(fileView.text, clickedOnLink: try XCTUnwrap(URL(string: link)), at: 0))
        }
        try await waitFor("圖片依系統規則開啟", timeout: 2) { opened.count == 2 }
        XCTAssertEqual(opened.map(\.scheme), ["https", "file"])
        XCTAssertEqual(confirmed.map(\.scheme), ["sample", "javascript"])
        XCTAssertEqual(blocked, [.inaccessibleFile])

        manager.setFilePaneMode(.source, in: workspace)
        try await waitFor("原始碼完成", timeout: 2) { fileView.text.string == markdown }
        XCTAssertTrue(fileView.text.showsLineNumbers)
        XCTAssertEqual(fileView.gutter.labels.first?.number, 1)
        XCTAssertFalse(fileView.text.isEditable)
        XCTAssertTrue(fileView.text.isSelectable)
        try assertCopy("# 安裝方式", in: fileView.text)
        XCTAssertTrue(fileView.textView(fileView.text, clickedOnLink: nextURL, at: 0))
        try await waitFor("下一份 Markdown 從預覽開始", timeout: 2) { fileView.text.string == "第二份" }
        XCTAssertEqual(blocked, [.inaccessibleFile])
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane?.mode, .preview)
        XCTAssertFalse(fileView.text.showsLineNumbers)

        let code = try await open(swift, waitFor: "import Foundation")
        XCTAssertTrue(fileView === code)
        XCTAssertTrue(code.text.showsLineNumbers)
        XCTAssertTrue(descendants(NSSegmentedControl.self, in: code.header).allSatisfy(\.isHidden))
        XCTAssertEqual(code.text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                       GitStyle.syntaxColor(.keyword))

        let large = try file("large.md", "## 原始碼\n" + String(repeating: "x\n", count: 300_000))
        _ = try await open(large, waitFor: "## 原始碼")
        XCTAssertTrue(fileView.text.showsLineNumbers)
        XCTAssertTrue(descendants(NSSegmentedControl.self, in: code.header).allSatisfy(\.isHidden))
    }

    func testPreviewLinksKeepChinesePathsAndOnlyTrimBareWebURLs() async throws {
        try makeScene()
        let docs = directory.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "# 中文指南正文".write(to: docs.appendingPathComponent("指南.md"), atomically: true, encoding: .utf8)
        let explicit = "https://example.com/指南"
        let multiline = "https://example.com/另一份"
        let doc = try file("links.md", """
        [docs/指南.md](docs/指南.md)

        [\(explicit)](\(explicit))

        [
        \(multiline)
        ](\(multiline))

        看 https://example.com/changes補充說明
        """)
        var externalActions: [URL] = []
        content.fileLinkOpener = TerminalLinkOpener(
            open: { externalActions.append($0) }, confirm: { _, url, _ in externalActions.append(url) },
            block: { _, target in XCTFail("預覽連結應有安全、可讀取的目標 \(target)") })
        let pane = try await open(doc, waitFor: "補充說明")
        let storage = try XCTUnwrap(pane.text.textStorage)
        let string = storage.string as NSString
        let documentRange = NSRange(location: 0, length: storage.length)
        var localRange = NSRange()
        let label = string.range(of: "docs/指南.md")
        let localURL = try XCTUnwrap(storage.attribute(
            .link, at: label.location, longestEffectiveRange: &localRange, in: documentRange) as? URL)
        XCTAssertEqual(localRange, label)
        XCTAssertEqual(localURL.path, "docs/指南.md")
        var explicitRange = NSRange()
        let web = string.range(of: explicit)
        let webURL = storage.attribute(.link, at: web.location, longestEffectiveRange: &explicitRange, in: documentRange) as? URL
        XCTAssertEqual(webURL, URL(string: explicit))
        XCTAssertEqual(explicitRange, web)
        let multilineWeb = string.range(of: multiline)
        guard multilineWeb.location != NSNotFound else { return XCTFail("跨行連結應保留完整顯示文字") }
        XCTAssertEqual(storage.attribute(.link, at: NSMaxRange(multilineWeb) - 1, effectiveRange: nil) as? URL,
                       URL(string: multiline))
        let bare = string.range(of: "https://example.com/changes")
        XCTAssertEqual(storage.attribute(.link, at: bare.location, effectiveRange: nil) as? URL,
                       URL(string: "https://example.com/changes"))
        XCTAssertNil(storage.attribute(.link, at: NSMaxRange(bare), effectiveRange: nil))

        XCTAssertTrue(pane.textView(pane.text, clickedOnLink: localURL, at: label.location))
        try await waitFor("相對連結開啟中文檔名", timeout: 2) { pane.text.string.contains("中文指南正文") }
        XCTAssertTrue(externalActions.isEmpty)
    }

    func testSwitchingFromSourceClearsGutterBeforeContentIsAvailable() async throws {
        try makeScene()
        let source = try file("main.swift", "let answer = 42\n")
        let view = try await open(source, waitFor: "let answer")
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
        view.reader = FilePaneReader(read: { _, _ in nil })
        let states: [(String, FilePaneSnapshot.Content?, String)] = [
            ("waiting.swift", nil, "正在讀取檔案"),
            ("large.swift", .tooLarge(FilePaneReader.byteLimit + 1), "檔案太大"),
            ("unreadable.swift", .unreadable, "無法讀取檔案"),
            ("missing.swift", .missing, "找不到檔案"),
        ]
        for (name, snapshot, notice) in states {
            _ = try await open(source, waitFor: "let answer")
            // 在離屏視窗先排好這一行，確保切換前真的有可見的舊行號。
            view.text.layoutManager?.ensureLayout(forCharacterRange: NSRange(location: 0, length: view.text.string.utf16.count))
            view.needsLayout = true
            try await waitFor("原始碼行號已顯示", timeout: 2) {
                view.layoutSubtreeIfNeeded()
                return view.text.showsLineNumbers && view.gutter.labels.first?.number == 1
            }

            let path = directory.appendingPathComponent(name).path
            var contents = FilePaneContents()
            if let snapshot { contents.update(with: FilePaneSnapshot(path: path, content: snapshot)) }
            view.configure(FilePaneState(path: path, mode: .source), tabID: tab,
                           focused: false, contents: contents, visible: true)
            XCTAssertTrue(view.text.string.isEmpty, name)
            XCTAssertFalse(view.text.showsLineNumbers, name)
            XCTAssertTrue(view.gutter.isHidden, name)
            XCTAssertTrue(view.gutter.labels.isEmpty, name)
            view.layoutSubtreeIfNeeded()
            XCTAssertTrue(hasNotice(notice, in: view))
        }
    }

    func testGutterDoesNotPaintOutsideItsBoundsWhenDirtyRectIsLarger() throws {
        let gutter = FilePaneGutter(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.clear(NSRect(x: 0, y: 0, width: 40, height: 40))
        context.cgContext.translateBy(x: 5, y: 10)
        gutter.draw(NSRect(x: 0, y: -8, width: 10, height: 26))
        NSGraphicsContext.restoreGraphicsState()

        let paintedRows = (0..<40).filter { (bitmap.colorAt(x: 14, y: $0)?.alphaComponent ?? 0) > 0 }
        XCTAssertEqual(paintedRows.count, 10, "分隔線前後都應落在行號區內")
    }

    func testGhosttyResizeRequestMatchesMenuDistanceWithFilePaneOpen() async throws {
        try makeScene()
        let first = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        manager.split(first.activePaneID, placement: .right, in: workspace)
        let session = try XCTUnwrap(engine.createdSessions.last)
        let view = try await open(try file("README.md", "# 可調寬度"), waitFor: "可調寬度")
        let area = try XCTUnwrap(view.superview as? TerminalAreaView)
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertLessThan(area.terminalBounds.width, area.bounds.width)

        controller.resizePane(direction(.right))
        let menuRatio = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.layout.ratio(at: []))
        XCTAssertEqual(menuRatio, 0.5 + 10 / area.terminalBounds.width, accuracy: 0.0001)

        manager.setSplitRatio(0.5, at: [], tab: tab.id, in: workspace)
        XCTAssertTrue(session.delegate?.terminalSession(session, didRequest: .resizeSplit(.right, amount: 10)) == true)
        let ghosttyRatio = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.layout.ratio(at: []))
        XCTAssertEqual(ghosttyRatio, menuRatio, accuracy: 0.0001)
    }

    func testFocusNavigationSearchZoomSplitAndCloseUseMainWindowCommands() async throws {
        try makeScene()
        let initial = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        manager.split(initial.activePaneID, placement: .right, in: workspace)
        let terminals = engine.createdSessions
        XCTAssertEqual(terminals.count, 2)
        let file = try await open(try self.file("README.md", "# Searchable"), waitFor: "Searchable")
        window.makeFirstResponder(terminals[1].focusView)
        controller.focusNextPane(nil)
        XCTAssertTrue(window.firstResponder === file.text)
        content.reload()
        XCTAssertTrue(window.firstResponder === file.text)

        controller.startSearch(nil)
        XCTAssertTrue(file.scroll.isFindBarVisible)
        XCTAssertTrue(content.searchBar.isHidden)
        file.scroll.isFindBarVisible = false

        controller.togglePaneZoom(nil)
        XCTAssertTrue(manager.selectedWorkspace?.selectedTab?.isFilePaneZoomed == true)
        XCTAssertTrue(terminals.allSatisfy { $0.view.isHidden && !$0.isVisible })
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: file) == true)
        controller.togglePaneZoom(nil)
        XCTAssertTrue(terminals.allSatisfy { !$0.view.isHidden })

        controller.focusPaneInDirection(direction(.left))
        XCTAssertTrue(window.firstResponder === terminals[1].focusView)
        controller.focusPaneInDirection(direction(.right))
        XCTAssertTrue(window.firstResponder === file.text)
        controller.splitRight(nil)
        XCTAssertEqual(engine.createdSessions.count, 3)
        XCTAssertFalse(content.isFilePaneFocused)
        XCTAssertFalse(file.isHidden)

        controller.togglePaneZoom(nil)
        XCTAssertTrue(file.isHidden)
        XCTAssertNotNil(manager.selectedWorkspace?.selectedTab?.zoomedPaneID)
        controller.togglePaneZoom(nil)
        XCTAssertFalse(file.isHidden)
        controller.focusNextPane(nil)
        XCTAssertTrue(window.firstResponder === file.text)
        controller.closePane(nil)
        XCTAssertNil(manager.selectedWorkspace?.selectedTab?.filePane)
        XCTAssertEqual(manager.runningSessionCount(in: workspace), 3)
        XCTAssertTrue(window.firstResponder === engine.createdSessions[2].focusView)
    }

    func testFindFieldKeepsFocusAndCloseOnlyClosesFilePane() async throws {
        try makeScene()
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        manager.split(tab.activePaneID, placement: .right, in: workspace)
        let paneSessions = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.paneSessions)
        let terminals = engine.createdSessions
        let view = try await open(try file("search.md", "# Searchable\n\nSearchable again"), waitFor: "again")
        manager.focusFilePane(in: workspace)
        content.focusActiveTerminal(force: true)
        controller.startSearch(nil)
        controller.focusPreviousPane(nil)
        XCTAssertTrue(window.firstResponder === terminals[1].focusView)
        XCTAssertTrue(view.scroll.isFindBarVisible)
        view.scroll.layoutSubtreeIfNeeded()
        let search = try XCTUnwrap(descendants(NSSearchField.self, in: view.scroll).first)

        XCTAssertTrue(window.makeFirstResponder(search))
        let editor = try XCTUnwrap(window.firstResponder)
        XCTAssertTrue(content.isFilePaneFocused)
        content.reload()
        XCTAssertTrue(window.firstResponder === editor, "重新整理後保留檔案尋找欄位的焦點")

        controller.startSearch(nil)
        XCTAssertTrue(view.scroll.isFindBarVisible)
        search.stringValue = "Searchable"
        search.sendAction(search.action, to: search.target)
        let next = #selector(MainWindowController.findNext(_:))
        XCTAssertTrue(controller.validateMenuItem(NSMenuItem(title: "尋找下一個", action: next, keyEquivalent: "g")))
        XCTAssertTrue(try XCTUnwrap(window.firstResponder).tryToPerform(next, with: nil))
        XCTAssertTrue(content.isFilePaneFocused)

        XCTAssertTrue(window.makeFirstResponder(search))
        let zoomEditor = try XCTUnwrap(window.firstResponder)
        controller.togglePaneZoom(nil)
        XCTAssertTrue(manager.selectedWorkspace?.selectedTab?.isFilePaneZoomed == true)
        XCTAssertTrue(window.firstResponder === zoomEditor)
        controller.togglePaneZoom(nil)
        XCTAssertFalse(manager.selectedWorkspace?.selectedTab?.isFilePaneZoomed == true)
        controller.focusPaneInDirection(direction(.up))
        controller.focusPaneInDirection(direction(.down))
        XCTAssertTrue(window.firstResponder === zoomEditor)

        controller.focusNextPane(nil)
        XCTAssertTrue(window.firstResponder === terminals[0].focusView)
        controller.focusPreviousPane(nil)
        XCTAssertTrue(content.isFilePaneFocused)
        XCTAssertTrue(window.makeFirstResponder(search))
        controller.focusPaneInDirection(direction(.left))
        XCTAssertTrue(window.firstResponder === terminals[1].focusView)
        controller.focusPaneInDirection(direction(.right))
        XCTAssertTrue(content.isFilePaneFocused)

        controller.focusPreviousPane(nil)
        XCTAssertFalse(content.isFilePaneFocused)
        XCTAssertTrue(window.makeFirstResponder(search))
        controller.closePane(nil)
        let afterClose = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertNil(afterClose.filePane, "尋找欄位有焦點時，⌘W 關閉檔案窗格")
        XCTAssertEqual(afterClose.paneSessions, paneSessions, "兩個終端機都繼續開著")
        XCTAssertTrue(window.firstResponder === terminals[1].focusView)
    }

    func testDismissingFindBarRestoresFileFocusForEscapeAndDone() async throws {
        try makeScene()
        let body = (1...400).map { "段落 \($0) 的檔案文字\n\n" }.joined()
        let pane = try await open(try file("find.md", "# 查找\n\n" + body), waitFor: "段落 400")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        for mode in [FilePaneState.Mode.preview, .source] {
            manager.setFilePaneMode(mode, in: workspace)
            try await waitFor("顯示 \(mode)", timeout: 2) {
                pane.text.string.hasPrefix(mode == .source ? "# 查找" : "查找")
            }
            for escape in [true, false] {
                let step = "\(mode) / \(escape ? "Esc" : "完成")"
                manager.focusFilePane(in: workspace)
                content.focusActiveTerminal(force: true)
                controller.startSearch(nil)
                let bar = try XCTUnwrap(pane.scroll.findBarView)
                let search = try XCTUnwrap(descendants(NSSearchField.self, in: bar).first)
                XCTAssertTrue(window.makeFirstResponder(search), step)
                XCTAssertTrue(pane.scroll.isFindBarVisible, step)

                if escape {
                    try sendFilePaneKey(53, "\u{1b}")
                } else {
                    try findBarDoneButton(in: bar).performClick(nil)
                }
                try await waitFor("關閉搜尋列 \(step)", timeout: 2) { !pane.scroll.isFindBarVisible }
                let responder = try XCTUnwrap(window.firstResponder)
                XCTAssertTrue(responder === pane.text, "\(step) 的焦點在 \(type(of: responder))")

                try setViewport(200, in: pane)
                let start = pane.scroll.contentView.bounds.minY
                try sendFilePaneKey(121, "\u{F72D}")
                try await waitFor("PageDown 捲動檔案 \(step)", timeout: 0.5) {
                    pane.scroll.contentView.bounds.minY > start
                }

                let selected = "段落 20"
                pane.text.setSelectedRange((pane.text.string as NSString).range(of: selected))
                // 從當前焦點尋找 ⌘C 的接收者，將選取寫到測試專用的剪貼簿。
                var target: NSResponder? = window.firstResponder
                while let current = target, !current.responds(to: #selector(NSText.copy(_:))) {
                    target = current.nextResponder
                }
                let copyTarget = try XCTUnwrap(target as? NSTextView)
                if copyTarget !== pane.text, copyTarget.isHiddenOrHasHiddenAncestor {
                    copyTarget.string = "隱藏的 Git 歷史"
                    copyTarget.selectAll(nil)
                }
                pasteboard.declareTypes([.string], owner: nil)
                XCTAssertTrue(copyTarget.writeSelection(to: pasteboard, types: [.string]), step)
                XCTAssertEqual(pasteboard.string(forType: .string), selected, step)
                if !escape { try screenshot("find-closed-\(mode.rawValue)", pane: pane) }
            }
        }
    }

    func testDismissingFindBarPreservesFocusOutsideFilePane() async throws {
        try makeScene()
        let pane = try await open(try file("find.txt", "檔案文字"), waitFor: "檔案文字")
        let terminal = try XCTUnwrap(engine.createdSessions.first).focusView
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let sidebar = try XCTUnwrap(split.splitViewItems.first?.viewController.view)
        let table = try XCTUnwrap(descendants(NSTableView.self, in: sidebar).first)
        for target in [terminal, table] {
            manager.focusFilePane(in: workspace)
            content.focusActiveTerminal(force: true)
            controller.startSearch(nil)
            XCTAssertTrue(pane.scroll.isFindBarVisible)
            if target === terminal {
                controller.focusPreviousPane(nil)
            } else {
                XCTAssertTrue(window.makeFirstResponder(target))
            }
            XCTAssertTrue(window.firstResponder === target)

            try findBarDoneButton(in: XCTUnwrap(pane.scroll.findBarView)).performClick(nil)
            try await waitFor("關閉搜尋列", timeout: 2) { !pane.scroll.isFindBarVisible }
            XCTAssertTrue(window.firstResponder === target, "保留 \(type(of: target)) 的焦點")
            if target === terminal { XCTAssertFalse(content.isFilePaneFocused) }
        }
    }

    func testLeavingTabWithFindBarOpenFocusesDestinationTerminal() async throws {
        for action in TabDeparture.allCases {
            for searchFieldFocused in [true, false] {
                try makeScene()
                let destination = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
                let destinationTerminal = try XCTUnwrap(engine.createdSessions.first).focusView
                if action == .closeShortcutWithFile {
                    _ = try await open(try file("destination.md", "# 目的分頁\n\n目的分頁也有檔案窗格。"), waitFor: "也有檔案窗格")
                    XCTAssertFalse(try XCTUnwrap(manager.selectedWorkspace?.selectedTab).filePaneFocused)
                }
                manager.newTab(in: workspace)
                let source = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
                let sourceTerminal = try XCTUnwrap(engine.createdSessions.last)
                let pane = try await open(try file("source.md", "# 來源分頁\n\n這裡原本正在搜尋。"), waitFor: "原本正在搜尋")
                try openFindBar(in: pane, searchFieldFocused: searchFieldFocused)
                let label = "\(action.rawValue)／\(searchFieldFocused ? "搜尋欄" : "檔案文字")"
                let takeScreenshots = action == .closeShortcutWithFile && searchFieldFocused
                if takeScreenshots { try screenshot("leave-tab-before", pane: pane) }
                let strip = content.tabStripView
                window.contentView?.layoutSubtreeIfNeeded()
                let buttons = descendants(NSButton.self, in: strip)

                switch action {
                case .addButton:
                    try XCTUnwrap(buttons.first { $0.toolTip == "新增 Tab（⌘T）" }).performClick(nil)
                case .closeShortcut, .closeShortcutWithFile:
                    try pressCloseTabShortcut()
                case .closeButton:
                    try XCTUnwrap(buttons.first {
                        $0.identifier?.rawValue == source.description && $0.toolTip == "關閉 Tab（⌥⌘W）"
                    }).performClick(nil)
                case .selectTab:
                    try XCTUnwrap(buttons.first {
                        $0.identifier?.rawValue == destination.description && $0.accessibilityRole() == .radioButton
                    }).performClick(nil)
                case .terminalExit:
                    sourceTerminal.simulateProcessExit()
                }

                if action == .closeShortcutWithFile {
                    try await waitFor("目的分頁的檔案重新顯示", timeout: 2) {
                        pane.text.string.contains("也有檔案窗格")
                    }
                }
                controller.windowDidUpdate(Notification(name: NSWindow.didUpdateNotification, object: window))
                let selected = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
                let expectedTerminal: NSView
                if action == .addButton {
                    XCTAssertEqual(manager.selectedWorkspace?.tabs.count, 3, label)
                    expectedTerminal = try XCTUnwrap(engine.createdSessions.last).focusView
                } else {
                    XCTAssertEqual(selected.id, destination, label)
                    XCTAssertEqual(manager.selectedWorkspace?.tabs.count, action == .selectTab ? 2 : 1, label)
                    expectedTerminal = destinationTerminal
                }
                XCTAssertNotEqual(selected.id, source, label)
                XCTAssertFalse(pane.scroll.isFindBarVisible, label)
                XCTAssertFalse(selected.filePaneFocused, label)
                let responder = try XCTUnwrap(window.firstResponder)
                XCTAssertTrue(responder === expectedTerminal, "\(label) 的焦點在 \(type(of: responder))")
                if takeScreenshots { try screenshot("leave-tab-after", pane: pane) }
            }
        }
    }

    func testReplacingFileInSameTabWithFindBarOpenKeepsVisibleFocus() async throws {
        for searchFieldFocused in [true, false] {
            try makeScene()
            let source = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
            let terminal = try XCTUnwrap(engine.createdSessions.first).focusView
            let pane = try await open(try file("before.md", "# 換檔前"), waitFor: "換檔前")
            try openFindBar(in: pane, searchFieldFocused: searchFieldFocused)

            let replacement = try await open(try file("after.md", "# 換檔後"), waitFor: "換檔後")

            XCTAssertTrue(replacement === pane)
            XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.id, source)
            XCTAssertFalse(pane.scroll.isFindBarVisible)
            let responder = try XCTUnwrap(window.firstResponder)
            let label = searchFieldFocused ? "搜尋欄" : "檔案文字"
            print("同 Tab 換檔（\(label)）的焦點：\(type(of: responder))")
            XCTAssertTrue(responder === pane.text || responder === terminal, "\(label) 換檔後的焦點在 \(type(of: responder))")
        }
    }

    private enum TabDeparture: String, CaseIterable {
        case addButton = "Tab 列＋"
        case closeShortcut = "⌥⌘W"
        case closeButton = "Tab 列×"
        case selectTab = "切換 Tab"
        case terminalExit = "終端機結束"
        case closeShortcutWithFile = "⌥⌘W（目的分頁有檔案）"
    }

    private func openFindBar(in pane: FilePaneView, searchFieldFocused: Bool) throws {
        manager.focusFilePane(in: workspace)
        content.focusActiveTerminal(force: true)
        controller.startSearch(nil)
        let bar = try XCTUnwrap(pane.scroll.findBarView)
        let search = try XCTUnwrap(descendants(NSSearchField.self, in: bar).first)
        XCTAssertTrue(window.makeFirstResponder(searchFieldFocused ? search : pane.text))
        XCTAssertTrue(pane.scroll.isFindBarVisible)
        if searchFieldFocused {
            XCTAssertTrue(window.firstResponder === search.currentEditor())
        } else {
            XCTAssertTrue(window.firstResponder === pane.text)
        }
    }

    private func pressCloseTabShortcut() throws {
        let menu = try XCTUnwrap(MainMenu.make().items.first { $0.submenu?.title == "終端機" }?.submenu)
        let item = try XCTUnwrap(menu.items.first { $0.action == #selector(MainWindowController.closeTab(_:)) })
        item.target = controller
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "∑", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
        XCTAssertTrue(menu.performKeyEquivalent(with: event))
    }

    private func findBarDoneButton(in bar: NSView) throws -> NSButton {
        try XCTUnwrap(descendants(NSButton.self, in: bar).first { ["完成", "Done"].contains($0.title) })
    }

    private func sendFilePaneKey(_ code: UInt16, _ characters: String) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
    }

    func testOneTerminalCanZoomAndDefaultAppActionChecksExecutableFile() async throws {
        try makeScene()
        let shell = try file("script.sh", "#!/bin/sh\necho hi")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
        let view = try await open(shell, waitFor: "echo hi")
        XCTAssertEqual(manager.runningSessionCount(in: workspace), 1)
        let area = try XCTUnwrap(view.superview as? TerminalAreaView)
        let divider = try XCTUnwrap(descendants(SplitDividerView.self, in: area).first)
        divider.onDrag?([], 0.6)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane?.width, 0.4)
        XCTAssertEqual(view.frame.width / (view.frame.width + area.terminalBounds.width), 0.4, accuracy: 0.01)
        divider.onDrag?([], 1)
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane?.width, SplitTree.minimumRatio)
        divider.onDrag?([], 0.5)
        controller.togglePaneZoom(nil)
        XCTAssertTrue(view.isHidden)
        controller.togglePaneZoom(nil)
        XCTAssertFalse(view.isHidden)
        var denied: [TerminalLink.Denial] = []
        content.fileLinkOpener = TerminalLinkOpener(
            open: { _ in XCTFail("不可執行檔案") }, confirm: { _, _, _ in XCTFail("不可詢問是否執行") },
            block: { reason, _ in denied.append(reason) })
        let openButton = try XCTUnwrap(descendants(NSButton.self, in: view.header).first { $0.toolTip == "用預設 App 開啟" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(openButton.action), to: openButton.target, from: openButton))
        XCTAssertEqual(denied, [.unsafeFile])
        XCTAssertTrue(content.isFilePaneFocused)
    }

    func testVisibleFileReloadsDirectAndAtomicWritesAndPausesWhileHidden() async throws {
        let meter = ReadMeter()
        let disk = FilePaneReader()
        try makeScene(reader: FilePaneReader(read: { url, previous in
            await meter.record(url)
            return await disk.read(url, previous)
        }))
        let body = (1...180).map { "第 \($0) 行的內容\n" }.joined()
        let doc = try file("watch.md", body + "初版")
        let view = try await open(doc, waitFor: "初版")
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
        manager.setFilePaneMode(.source, in: workspace)
        try await waitFor("開啟原始碼", timeout: 2) { view.text.showsLineNumbers }
        let scroll = view.scroll
        let origin = CGPoint(x: 0, y: 450)
        view.text.layoutManager?.ensureLayout(for: try XCTUnwrap(view.text.textContainer))
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        try (body + "直接寫入").write(to: doc, atomically: false, encoding: .utf8)
        try await waitFor("直接寫入更新", timeout: 2) { view.text.string.hasSuffix("直接寫入") }
        XCTAssertEqual(scroll.contentView.bounds.origin.y, origin.y, accuracy: 1)
        try (body + "原子替換").write(to: doc, atomically: true, encoding: .utf8)
        try await waitFor("原子替換更新", timeout: 2) { view.text.string.hasSuffix("原子替換") }
        XCTAssertEqual(scroll.contentView.bounds.origin.y, origin.y, accuracy: 1)

        try FileManager.default.removeItem(at: doc)
        try await waitFor("刪除會提示", timeout: 2) { self.hasNotice("找不到檔案", in: view) }
        XCTAssertTrue(view.text.string.hasSuffix("原子替換"))
        try (body + "重建").write(to: doc, atomically: true, encoding: .utf8)
        try await waitFor("重建後恢復", timeout: 2) {
            view.text.string.hasSuffix("重建") && !self.hasNotice("找不到檔案", in: view)
        }
        XCTAssertTrue(view.text.showsLineNumbers)
        XCTAssertEqual(scroll.contentView.bounds.origin.y, origin.y, accuracy: 1)

        manager.newTab(in: workspace)
        try await Task.sleep(for: .milliseconds(100))
        let before = meter.count(for: doc)
        try (body + "隱藏時修改").write(to: doc, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(meter.count(for: doc), before)

        manager.selectTab(tab, in: workspace)
        try await waitFor("返回 Tab 補讀", timeout: 2) { view.text.string.hasSuffix("隱藏時修改") }
        XCTAssertTrue(view.text.showsLineNumbers)
        XCTAssertTrue(manager.closeFilePane(in: workspace))
        try await Task.sleep(for: .milliseconds(100))
        let closed = meter.count(for: doc)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(meter.count(for: doc), closed)
    }

    func testFileObservationStopsWhenCoveredOrWindowIsOccluded() async throws {
        let meter = ReadMeter()
        let disk = FilePaneReader()
        try makeScene(reader: FilePaneReader(read: { url, previous in
            await meter.record(url)
            return await disk.read(url, previous)
        }))
        let doc = try file("visibility.txt", "初版")
        let view = try await open(doc, waitFor: "初版")
        try await waitFor("原本正在監看", timeout: 2) { meter.count(for: doc) >= 2 }

        content.setGitHistoryVisible(true)
        XCTAssertTrue(content.isTerminalCovered)
        try await verifyNoRead(doc, meter: meter, contents: "被蓋住時修改")
        content.setGitHistoryVisible(false)
        try await waitFor("取消覆蓋後補讀", timeout: 2) { view.text.string == "被蓋住時修改" }

        XCTAssertFalse(window.occlusionState.contains(.visible))
        controller.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window))
        try await verifyNoRead(doc, meter: meter, contents: "視窗不可見時修改")
        content.setFilePaneOccluded(false)
        try await waitFor("視窗恢復可見後補讀", timeout: 2) { view.text.string == "視窗不可見時修改" }

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        try await verifyNoRead(doc, meter: meter, contents: "視窗關閉後修改")
        XCTAssertEqual(view.text.string, "視窗不可見時修改")
    }

    func testBotChatPausesFileObservationAndRestoresFileViewport() async throws {
        let fixture = try BotCenterFixture()
        let bot = try fixture.createBot()
        let meter = ReadMeter()
        let disk = FilePaneReader()
        try makeScene(reader: FilePaneReader(read: { url, previous in
            await meter.record(url)
            return await disk.read(url, previous)
        }), botCenter: fixture.center)
        let lines = (1...800).map { "第 \($0) 行\n" }.joined()
        let doc = try file("covered.md", lines + "初版")
        let pane = try await open(doc, waitFor: "初版")
        manager.setFilePaneMode(.source, in: workspace)
        try await waitFor("原始碼已顯示", timeout: 2) { pane.text.string == lines + "初版" }
        try setViewport(2_000, in: pane)
        XCTAssertTrue(window.makeFirstResponder(pane.text))
        controller.windowDidUpdate(Notification(name: NSWindow.didUpdateNotification, object: window))
        try await waitFor("蓋住前正在監看", timeout: 2) { meter.count(for: doc) >= 2 }
        let viewport = pane.scroll.contentView.bounds.origin.y
        let original = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.filePane)
        XCTAssertTrue(content.isFilePaneFocused)

        controller.showBot(bot.id)
        let chat = try XCTUnwrap(controller.botChat)
        XCTAssertTrue(content.isTerminalCovered)
        XCTAssertFalse(content.isFilePaneFocused)
        XCTAssertTrue(pane.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(window.firstResponder === chat.composer)
        content.reload()
        content.focusActiveTerminal(force: true)
        XCTAssertTrue(window.firstResponder === chat.composer)
        try await verifyNoRead(doc, meter: meter, contents: lines + "新版")
        XCTAssertTrue(pane.text.string.hasSuffix("初版"))

        controller.toggleBot(nil)
        XCTAssertFalse(content.isTerminalCovered)
        try await waitFor("關閉 Bot 對話後補讀且還原捲動", timeout: 2) {
            pane.text.string.hasSuffix("新版") && abs(pane.scroll.contentView.bounds.origin.y - viewport) < 1
        }
        XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.filePane, original)
        XCTAssertTrue(window.firstResponder === pane.text)
    }

    private func verifyNoRead(_ doc: URL, meter: ReadMeter, contents: String) async throws {
        try await Task.sleep(for: .milliseconds(100))
        let count = meter.count(for: doc)
        try contents.write(to: doc, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(meter.count(for: doc), count, contents)
    }

    func testTwoFileTabsRestoreTheirOwnScrollPositionAfterUpdates() async throws {
        try makeScene()
        let lines = (1...800).map { "第 \($0) 行\n" }.joined()
        let first = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
        let a = try file("a.txt", lines + "A 初版")
        let view = try await open(a, waitFor: "A 初版")
        try setViewport(2_000, in: view)

        manager.newTab(in: workspace)
        let second = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
        let b = try file("b.txt", lines + "B 初版")
        _ = try await open(b, waitFor: "B 初版")
        try setViewport(3_000, in: view)
        try (lines + "A 已更新").write(to: a, atomically: true, encoding: .utf8)

        manager.selectTab(first, in: workspace)
        try await waitForViewport("回到第一個 Tab 後更新內容並恢復捲動") {
            view.text.string.hasSuffix("A 已更新") && abs(view.scroll.contentView.bounds.minY - 2_000) < 1
        }
        try (lines + "B 已更新").write(to: b, atomically: true, encoding: .utf8)
        manager.selectTab(second, in: workspace)
        try await waitForViewport("回到第二個 Tab 後更新內容並恢復捲動") {
            view.text.string.hasSuffix("B 已更新") && abs(view.scroll.contentView.bounds.minY - 3_000) < 1
        }
    }

    private func setViewport(_ y: CGFloat, in view: FilePaneView) throws {
        view.text.layoutManager?.ensureLayout(for: try XCTUnwrap(view.text.textContainer))
        window.layoutIfNeeded()
        let clip = view.scroll.contentView
        clip.scroll(to: CGPoint(x: 0, y: y))
        view.scroll.reflectScrolledClipView(clip)
        XCTAssertEqual(clip.bounds.minY, y, accuracy: 1)
    }

    func testDeepScrollSurvivesFileEditsAndDisplayModeChanges() async throws {
        executionTimeAllowance = 60
        try makeScene()
        let original = String(repeating: "## 段落\n\n一行說明文字與 `build`。\n\n", count: 2_000)
        let doc = try file("deep.md", original + "初版")
        let view = try await open(doc, waitFor: "初版")
        manager.setFilePaneMode(.source, in: workspace)
        try await waitFor("原始碼已準備", timeout: 3) { view.text.showsLineNumbers }
        let container = try XCTUnwrap(view.text.textContainer)
        let layout = FilePaneLayoutProbe()
        layout.allowsNonContiguousLayout = true
        container.replaceLayoutManager(layout)
        layout.ensureLayout(for: container)
        let clip = view.scroll.contentView
        let deep = CGPoint(x: 0, y: 25_000)
        clip.scroll(to: deep)
        view.scroll.reflectScrolledClipView(clip)
        XCTAssertEqual(clip.bounds.minY, deep.y, accuracy: 1)
        layout.recording = true

        let expanded = original + original.prefix(original.count / 4) + "加長版"
        try expanded.write(to: doc, atomically: true, encoding: .utf8)
        try await waitForViewport("加長後留在原捲動位置") {
            view.text.string.hasSuffix("加長版") && abs(clip.bounds.minY - deep.y) < 1
        }
        manager.setFilePaneMode(.preview, in: workspace)
        try await waitForViewport("預覽保留原捲動位置") {
            !view.text.showsLineNumbers && view.text.string.hasSuffix("加長版") && abs(clip.bounds.minY - deep.y) < 1
        }
        manager.setFilePaneMode(.source, in: workspace)
        try await waitForViewport("切回原始碼保留原捲動位置") {
            view.text.showsLineNumbers && view.text.string.hasSuffix("加長版") && abs(clip.bounds.minY - deep.y) < 1
        }
        let shortened = String(repeating: "縮短後的一行。\n", count: 100)
        try shortened.write(to: doc, atomically: true, encoding: .utf8)
        try await waitForViewport("縮短後停在新檔案的底部") {
            let bottom = max(0, view.text.frame.height - clip.bounds.height)
            return view.text.string == shortened && bottom > 0 && abs(clip.bounds.minY - bottom) < 1
        }
        XCTAssertTrue(view.text.showsLineNumbers)
        XCTAssertTrue(layout.replacementLayoutRequests.isEmpty, layout.replacementLayoutRequests.joined(separator: "\n"))
    }

    private func waitForViewport(
        _ description: String, timeout: Duration = .seconds(4), file: StaticString = #filePath, line: UInt = #line,
        _ ready: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !ready(), clock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(ready() && clock.now < deadline, description, file: file, line: line)
    }

    func testReplacingFileContentsKeepsCopyAndFindSelectionInBounds() async throws {
        try makeScene()
        let original = String(repeating: "let value = 1 // 可搜尋\n", count: 900) + "原始長檔"
        let swift = try file("selection.swift", original)
        let view = try await open(swift, waitFor: "原始長檔")
        window.makeFirstResponder(view.text)
        view.text.find(.showFindInterface)
        XCTAssertTrue(view.scroll.isFindBarVisible)
        let deep = NSRange(location: 9_000, length: 40)
        view.text.setSelectedRange(deep)

        let short = "let short = 1\n"
        try short.write(to: swift, atomically: true, encoding: .utf8)
        try await waitFor("檔案已有縮短的內容", timeout: 2) { view.text.string == short }
        try checkCopyAndFind(in: view, expecting: NSRange(location: short.utf16.count, length: 0))

        view.text.setSelectedRange(NSRange(location: 4, length: 5))
        try "".write(to: swift, atomically: true, encoding: .utf8)
        try await waitFor("檔案內容已清空", timeout: 2) { view.text.string.isEmpty }
        try checkCopyAndFind(in: view, expecting: NSRange(location: 0, length: 0))

        let markdown = String(repeating: "[連結](guides/example.md)\n\n", count: 450) + "連結文件末尾"
        let doc = try file("selection.md", markdown)
        _ = try await open(doc, waitFor: "連結文件末尾")
        manager.setFilePaneMode(.source, in: workspace)
        try await waitFor("切到原始碼", timeout: 2) { view.text.string == markdown }
        view.text.setSelectedRange(deep)
        manager.setFilePaneMode(.preview, in: workspace)
        try await waitFor("切到較短的預覽", timeout: 2) { !view.text.showsLineNumbers && view.text.string.hasSuffix("連結文件末尾") }
        let previewLength = try XCTUnwrap(view.text.textStorage?.length)
        try checkCopyAndFind(in: view, expecting: NSRange(location: previewLength, length: 0))

        view.text.setSelectedRange(NSRange(location: 10, length: 5))
        _ = try await open(try file("replacement.txt", "另一個檔案"), waitFor: "另一個檔案")
        try checkCopyAndFind(in: view, expecting: NSRange(location: 0, length: 0))
    }

    private func checkCopyAndFind(in view: FilePaneView, expecting expected: NSRange) throws {
        let length = try XCTUnwrap(view.text.textStorage?.length)
        let selection = view.text.selectedRange()
        XCTAssertEqual(selection, expected)
        // 基準版會在後續 AppKit 動作丟例外。先驗證不變條件，讓紅燈以斷言失敗結束。
        guard selection.location <= length, selection.length <= length - selection.location else { return }
        _ = view.text.writablePasteboardTypes
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertFalse(view.text.writeSelection(to: pasteboard, type: .string))
        view.text.findNext(nil)
        view.text.findPrevious(nil)
        view.text.searchSelection(nil)
    }

    func testClosingFilePaneReleasesItsDocument() async throws {
        try makeScene()
        let doc = try file("closed.txt", "關閉後應釋放這份文字")
        let view = try await open(doc, waitFor: "關閉後應釋放這份文字")
        weak var storage = view.text.textStorage
        XCTAssertNotNil(storage)
        XCTAssertTrue(manager.closeFilePane(in: workspace))
        XCTAssertTrue(view.isHidden)
        XCTAssertTrue(view.text.string.isEmpty)
        try await waitFor("原先的文字儲存已釋放", timeout: 1) { storage == nil }
    }

    func testDeepPreviewUpdateKeepsViewportUntilReplacementIsReady() async throws {
        try makeScene()
        let paragraph = "## 標題\n\n**說明**與 [文件](guide.md)，以及 `swift build`。\n\n- 項目\n- 下一項\n\n"
        let body = String(repeating: paragraph, count: 499_950 / paragraph.utf8.count)
        let doc = try file("atomic.md", body + "舊版尾端")
        let view = try await open(doc, waitFor: "舊版尾端")
        let target = try scrollDeep(in: view)
        let clip = view.scroll.contentView
        XCTAssertGreaterThan(target, 50_000)

        let revisedBody = "## 更新" + body.dropFirst("## 標題".count)
        let clock = ContinuousClock()
        let start = clock.now
        try (revisedBody + "新版尾端").write(to: doc, atomically: true, encoding: .utf8)
        var jumped = false
        try await waitForViewport("原位置顯示新版") {
            jumped = jumped || abs(clip.bounds.minY - target) > 1
            return view.text.string.hasSuffix("新版尾端") && abs(clip.bounds.minY - target) < 1
        }
        let duration = start.duration(to: clock.now)
        print("FilePaneRound3 500 KB 更新位置 \(Int(target)) pt，延遲 \(duration)，有跳動 \(jumped)")
        XCTAssertFalse(jumped, "離屏排版期間應留在原本的畫面")
        try assertVisibleFileGlyphs(in: view)
        #if !DEBUG
        XCTAssertLessThanOrEqual(duration, .seconds(2))
        #endif

        let versions = (1...5).map { String(format: "REV%02d", $0) }
        let writer = Task.detached { () throws -> [String: ContinuousClock.Instant] in
            var times: [String: ContinuousClock.Instant] = [:]
            let clock = ContinuousClock()
            let start = clock.now
            for (index, version) in versions.enumerated() {
                try await clock.sleep(until: start + .seconds(index))
                times[version] = clock.now
                try (revisedBody + version).write(to: doc, atomically: true, encoding: .utf8)
            }
            return times
        }
        defer { writer.cancel() }
        var shown: [String: ContinuousClock.Instant] = [:]
        try await waitForViewport("連續改寫後顯示最後一版", timeout: .seconds(12)) {
            jumped = jumped || abs(clip.bounds.minY - target) > 1
            guard let storage = view.text.textStorage, storage.length >= 5 else { return false }
            let marker = storage.mutableString.substring(from: storage.length - 5)
            if versions.contains(marker), shown[marker] == nil { shown[marker] = clock.now }
            return shown[versions[versions.count - 1]] != nil
        }
        let writes = try await writer.value
        let latencies = versions.compactMap { version -> Duration? in
            guard let written = writes[version], let displayed = shown[version] else { return nil }
            return written.duration(to: displayed)
        }
        print("FilePaneRound3 500 KB 深處連續覆寫：\(latencies.count)/\(versions.count) 版，延遲 \(latencies)，有跳動 \(jumped)")
        XCTAssertFalse(jumped)
        #if !DEBUG
        XCTAssertEqual(latencies.count, versions.count)
        XCTAssertLessThanOrEqual(latencies.max() ?? .seconds(99), .seconds(2))
        #endif
    }

    func testLargeSourceUpdateKeepsOldDocumentAndFollowsKeyboardScroll() async throws {
        executionTimeAllowance = 60
        try makeScene()
        let line = "let value = Foundation.Data(count: 12) // 說明\n"
        let body = String(repeating: line, count: 1_899_950 / line.utf8.count)
        let doc = try file("keyboard.swift", body + "舊版尾端")
        let view = try await open(doc, waitFor: "舊版尾端")
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
        let oldStorage = try XCTUnwrap(view.text.textStorage)
        XCTAssertTrue(window.makeFirstResponder(view.text))
        let oldY = try scrollDeep(in: view)
        let clip = view.scroll.contentView
        XCTAssertGreaterThan(oldY, 100_000)

        let clock = ContinuousClock()
        let start = clock.now
        try (body + "新版尾端").write(to: doc, atomically: true, encoding: .utf8)
        try await waitFor("已讀入新版，準備離屏排版", timeout: 3) {
            guard case .text(let source, _, _) = self.manager.contents(ofFilePaneIn: tab).latest?.content else { return false }
            return source.hasSuffix("新版尾端")
        }
        XCTAssertTrue(view.text.textStorage === oldStorage)
        XCTAssertEqual(clip.bounds.minY, oldY, accuracy: 1)
        try assertVisibleFileGlyphs(in: view)
        XCTAssertTrue(view.text.tryToPerform(#selector(NSResponder.scrollPageUp(_:)), with: nil))
        try await waitForViewport("鍵盤向上捲動") { clip.bounds.minY < oldY - 10 }
        try await Task.sleep(for: .milliseconds(200))
        let keyboardY = clip.bounds.minY
        XCTAssertGreaterThan(keyboardY, 100_000)

        var jumpedToTop = false
        try await waitForViewport("新版採用鍵盤移動後的位置", timeout: .seconds(12)) {
            jumpedToTop = jumpedToTop || clip.bounds.minY < 100
            return view.text.string.hasSuffix("新版尾端") && abs(clip.bounds.minY - keyboardY) < 1
        }
        print("FilePaneRound3 1.9 MB 更新，鍵盤位置 \(Int(oldY))→\(Int(keyboardY))→\(Int(clip.bounds.minY)) pt，延遲 \(start.duration(to: clock.now))，有跳動 \(jumpedToTop)")
        XCTAssertFalse(jumpedToTop)
        try assertVisibleFileGlyphs(in: view)
    }

    private func scrollDeep(in view: FilePaneView) throws -> CGFloat {
        let layout = try XCTUnwrap(view.text.layoutManager)
        let length = try XCTUnwrap(view.text.textStorage?.length)
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: length))
        XCTAssertGreaterThanOrEqual(layout.firstUnlaidCharacterIndex(), length)
        let clip = view.scroll.contentView
        let height = max(view.text.laidOutHeight, clip.bounds.height)
        view.text.setFrameSize(CGSize(width: view.text.frame.width, height: height))
        let origin = ((height - clip.bounds.height) * 0.9).rounded()
        clip.scroll(to: CGPoint(x: 0, y: origin))
        view.scroll.reflectScrolledClipView(clip)
        XCTAssertEqual(clip.bounds.minY, origin, accuracy: 1)
        return origin
    }

    private func assertVisibleFileGlyphs(in view: FilePaneView) throws {
        let clip = view.scroll.contentView
        let visible = view.text.convert(clip.bounds, from: clip)
            .offsetBy(dx: -view.text.textContainerOrigin.x, dy: -view.text.textContainerOrigin.y)
        let layout = try XCTUnwrap(view.text.layoutManager)
        let container = try XCTUnwrap(view.text.textContainer)
        XCTAssertGreaterThan(layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: container).length, 0)
    }

    func testFilePaneScreenshotsAtRegularAndMinimumWindowSizes() async throws {
        let markdown = """
        # notebox

        在終端機裡記筆記的小工具，筆記存成一般的 Markdown 檔。

        ## 安裝

        需要 Swift 6 以上。完整步驟看 [使用指南](guide.md)。

        ```sh
        git clone notebox
        swift build -c release
        ```

        | 指令 | 用途 |
        | --- | --- |
        | list | 列出筆記 |

        ![筆記畫面](screenshot.png)
        """
        let readme = directory.appendingPathComponent("README.md")
        let large = try file("large.md", String(repeating: "x", count: FilePaneReader.byteLimit + 1))
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            for minimum in [false, true] {
                try makeScene()
                window.appearance = NSAppearance(named: appearance)
                controller.applyTerminalTheme(TerminalTheme(
                    background: suffix == "dark" ? NSColor(white: 0.08, alpha: 1) : .white, palette: nil))
                let name = minimum ? "-minimum" : ""
                if minimum {
                    window.setFrame(CGRect(origin: window.frame.origin, size: window.minSize), display: false)
                } else {
                    window.setContentSize(CGSize(width: 1360, height: 800))
                }
                try await Task.sleep(for: .milliseconds(150))
                window.layoutIfNeeded()
                try markdown.write(to: readme, atomically: true, encoding: .utf8)
                let view = try await open(readme, waitFor: "筆記畫面")
                manager.focusFilePane(in: workspace)
                try screenshot("preview\(name)-\(suffix)", pane: view)

                manager.setFilePaneMode(.source, in: workspace)
                try await waitFor("原始碼畫面", timeout: 2) { view.text.string == markdown }
                try screenshot("source\(name)-\(suffix)", pane: view)

                manager.toggleZoom(in: workspace)
                try screenshot("zoomed\(name)-\(suffix)", pane: view)
                manager.toggleZoom(in: workspace)

                content.isChromeHidden = true
                try screenshot("focus-mode\(name)-\(suffix)", pane: view)
                XCTAssertEqual(view.layer?.cornerRadius, 0)
                content.isChromeHidden = false

                try FileManager.default.removeItem(at: readme)
                try await waitFor("刪除提示", timeout: 2) { self.hasNotice("找不到檔案", in: view) }
                try screenshot("missing\(name)-\(suffix)", pane: view)

                _ = try await open(large, waitFor: nil)
                try await waitFor("大小提示", timeout: 2) { self.hasNotice("檔案太大", in: view) }
                try screenshot("large\(name)-\(suffix)", pane: view)
            }
        }
    }

    func testMeasurePreviewMainThreadPauses() async throws {
        try makeScene()
        let paragraph = "## 標題\n\n**說明**與 [文件](guide.md)，以及 `swift build`。\n\n- 項目\n- 下一項\n\n"
        for bytes in [30 * 1024, 500 * 1024] {
            let marker = "測量完成 \(bytes / 1024)"
            let heading = "\n# " + marker
            let count = (bytes - heading.utf8.count) / paragraph.utf8.count
            let padding = bytes - heading.utf8.count - count * paragraph.utf8.count
            let text = String(repeating: paragraph, count: count) + String(repeating: " ", count: padding) + heading
            XCTAssertEqual(text.utf8.count, bytes)
            let doc = try file("measure-\(bytes).md", text)
            let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
            let elapsed = Stopwatch()
            manager.openFilePaneLink(TerminalLink(text: doc.path, source: .detected), in: tab) { _ in
                XCTFail("測量檔案應可開啟")
            }
            let openingPause = try await measureMainThreadPause("初次預覽完成") {
                self.descendants(FilePaneView.self, in: self.content.view).first?.text.string.hasSuffix(marker) == true
            }
            print("FilePanePerformance \(bytes / 1024) KiB 初次預覽：停頓 \(openingPause) ms，完成 \(elapsed.milliseconds) ms")
            let view = try XCTUnwrap(descendants(FilePaneView.self, in: content.view).first)
            let clip = view.scroll.contentView
            let layout = try XCTUnwrap(view.text.layoutManager)
            let length = try XCTUnwrap(view.text.textStorage?.length)
            let target = bytes == 30 * 1024 ? 1_000.0 : 18_000.0
            while view.text.laidOutHeight < target + clip.bounds.height,
                  layout.firstUnlaidCharacterIndex() < length {
                let first = layout.firstUnlaidCharacterIndex()
                layout.ensureLayout(forCharacterRange: NSRange(location: first, length: min(4_096, length - first)))
                XCTAssertGreaterThan(layout.firstUnlaidCharacterIndex(), first)
                guard layout.firstUnlaidCharacterIndex() > first else { break }
                try await Task.sleep(for: .milliseconds(1))
            }
            let laidHeight = view.text.laidOutHeight
            if laidHeight > view.text.frame.height {
                view.text.setFrameSize(CGSize(width: view.text.frame.width, height: laidHeight))
            }
            let end = max(0, clip.documentRect.height - clip.bounds.height)
            let y = min(target, end)
            XCTAssertGreaterThan(y, clip.bounds.height, "量測更新前應先捲離第一個可見區")
            clip.scroll(to: CGPoint(x: 0, y: y))
            view.scroll.reflectScrolledClipView(clip)
            let origin = clip.bounds.minY
            let updatedMarker = "更新完成 \(bytes / 1024)"
            let updated = String(text.dropLast(marker.count)) + updatedMarker
            let updateElapsed = Stopwatch()
            try updated.write(to: doc, atomically: true, encoding: .utf8)
            let updatePause = try await measureMainThreadPause("捲動後更新並恢復原捲動位置") {
                view.text.string.hasSuffix(updatedMarker) && abs(clip.bounds.minY - origin) < 1
            }
            print("FilePanePerformance \(bytes / 1024) KiB 捲動後更新：停頓 \(updatePause) ms，完成 \(updateElapsed.milliseconds) ms，捲動位置 \(Int(origin)) pt")
        }
    }

    func testPreviewKeepsUpWithOneRewritePerSecond() async throws {
        try makeScene()
        let paragraph = "## 標題\n\n**說明**與 [文件](guide.md)，以及 `swift build`。\n\n- 項目\n- 下一項\n\n"
        let bytes = 500 * 1024
        let prefix = String(repeating: paragraph, count: (bytes - 16) / paragraph.utf8.count)
        let padding = String(repeating: " ", count: bytes - prefix.utf8.count - "\n# REV00".utf8.count)
        let body = prefix + padding + "\n# "
        let doc = try file("live.md", body + "REV00")
        let view = try await open(doc, waitFor: "REV00")
        view.text.layoutManager?.ensureLayout(forCharacterRange: NSRange(location: 0, length: 20_000))
        view.text.setFrameSize(CGSize(width: view.text.frame.width, height: max(view.text.frame.height, view.text.laidOutHeight)))
        let clip = view.scroll.contentView
        clip.scroll(to: CGPoint(x: 0, y: 3_000))
        view.scroll.reflectScrolledClipView(clip)
        XCTAssertEqual(clip.bounds.minY, 3_000, accuracy: 1)
        let versions = (1...12).map { String(format: "REV%02d", $0) }
        let writer = Task.detached { () throws -> [String: TimeInterval] in
            var writes: [String: TimeInterval] = [:]
            let clock = ContinuousClock()
            let start = clock.now
            for (index, version) in versions.enumerated() {
                try await clock.sleep(until: start + .seconds(index))
                writes[version] = ProcessInfo.processInfo.systemUptime
                try (body + version).write(to: doc, atomically: true, encoding: .utf8)
            }
            return writes
        }
        defer { writer.cancel() }

        var displayed: [String: TimeInterval] = [:]
        let longest = try await measureMainThreadPause("每秒改寫結束後仍能顯示最後一版", timeout: 24) {
            guard let storage = view.text.textStorage, storage.length >= 5 else { return false }
            let marker = storage.mutableString.substring(from: storage.length - 5)
            if versions.contains(marker), displayed[marker] == nil {
                displayed[marker] = ProcessInfo.processInfo.systemUptime
            }
            return displayed[versions[versions.count - 1]] != nil && abs(clip.bounds.minY - 3_000) < 1
        }
        let writes = try await writer.value
        let latencies = versions.compactMap { version -> Int? in
            guard let written = writes[version], let shown = displayed[version] else { return nil }
            return Int((shown - written) * 1000)
        }
        print("FilePaneReview 500 KiB 每秒覆寫：顯示 \(latencies.count)/\(versions.count) 版，延遲 \(latencies) ms，停頓 \(longest) ms，捲動位置 \(Int(clip.bounds.minY)) pt")
        #if !DEBUG
        XCTAssertEqual(latencies.count, versions.count)
        XCTAssertLessThanOrEqual(latencies.max() ?? Int.max, 2_000)
        #endif
    }

    private func measureMainThreadPause(_ description: String, timeout: TimeInterval = 5, until complete: () -> Bool) async throws -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        let tick = 0.005
        var longest: TimeInterval = 0
        while !complete(), Date() < deadline {
            let start = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(for: .milliseconds(5))
            longest = max(longest, ProcessInfo.processInfo.systemUptime - start - tick)
        }
        XCTAssertTrue(complete(), description)
        return Int(longest * 1000)
    }

    private func makeScene(reader: FilePaneReader = FilePaneReader(), botCenter: BotCenter? = nil) throws {
        window?.orderOut(nil)
        content?.setFilePaneOccluded(true)
        engine = FakeTerminalEngine()
        engine.makeView = { FileTestTerminalView() }
        manager = WorkspaceManager(document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
                                   autosaver: nil, locateConversation: { _ in nil }, filePaneReader: reader)
        let boards = makeIssueListDoubles()
        controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, botCenter: botCenter, logRoot: TestCheckLogs.root,
            gitLab: boards.gitLab, gitHub: boards.gitHub, scopeResolver: boards.scopeResolver, frameAutosaveName: "")
        window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        content = try XCTUnwrap(split.splitViewItems.compactMap { $0.viewController as? WorkspaceContentViewController }.first)
        workspace = try manager.createWorkspace(name: "notebox", workingDirectory: directory.path, linkToProject: false)
        content.setFilePaneOccluded(false)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func direction(_ direction: PaneDirection) -> NSMenuItem {
        let item = NSMenuItem()
        item.tag = PaneDirection.allCases.firstIndex(of: direction) ?? 0
        return item
    }

    private func file(_ name: String, _ text: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func open(_ url: URL, waitFor text: String?) async throws -> FilePaneView {
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
        manager.openFilePaneLink(TerminalLink(text: url.path, source: .detected), in: tab) { _ in
            XCTFail("文字檔應在窗格開啟")
        }
        try await waitFor("等待 \(url.lastPathComponent)", timeout: 5) {
            guard self.manager.selectedWorkspace?.selectedTab?.filePane?.path == url.path else { return false }
            guard let text else { return true }
            return self.descendants(FilePaneView.self, in: self.content.view).first?.text.string.contains(text) == true
        }
        return try XCTUnwrap(descendants(FilePaneView.self, in: content.view).first)
    }

    private func hasNotice(_ prefix: String, in view: FilePaneView) -> Bool {
        descendants(NSTextField.self, in: view).contains {
            !$0.isHiddenOrHasHiddenAncestor && $0.stringValue.hasPrefix(prefix)
        }
    }

    private func assertCopy(_ expected: String, in textView: NSTextView) throws {
        let range = (textView.string as NSString).range(of: expected)
        XCTAssertNotEqual(range.location, NSNotFound)
        guard range.location != NSNotFound else { return }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        textView.setSelectedRange(range)
        pasteboard.declareTypes([.string], owner: nil)
        XCTAssertTrue(textView.writeSelection(to: pasteboard, type: .string))
        XCTAssertEqual(pasteboard.string(forType: .string), expected)
    }

    private func waitFor(
        _ description: String, timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line,
        _ predicate: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(predicate(), description, file: file, line: line)
    }

    private func descendants<View: NSView>(_ type: View.Type, in root: NSView) -> [View] {
        root.subviews.flatMap { child in (child as? View).map { [$0] } ?? descendants(type, in: child) }
    }

    private func screenshot(_ state: String, pane: FilePaneView) throws {
        let root = try XCTUnwrap(window.contentView?.superview)
        window.layoutIfNeeded()
        root.layoutSubtreeIfNeeded()
        pane.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(pane.frame.width, 0)
        XCTAssertGreaterThan(pane.frame.height, root.bounds.height - 115)
        for button in descendants(NSButton.self, in: pane.header).filter({ !$0.isHidden }) {
            XCTAssertTrue(pane.header.bounds.contains(button.frame), "\(state) \(button.toolTip ?? "") \(button.frame)")
        }
        if pane.gutter.isHidden {
            XCTAssertTrue(pane.gutter.labels.isEmpty, state)
        } else {
            XCTAssertTrue(pane.gutter.clipsToBounds, state)
            XCTAssertTrue(pane.scroll.frame.contains(pane.gutter.frame), state)
        }
        let rect = root.bounds
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2), pixelsHigh: Int(rect.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = rect.size
        root.displayIfNeeded()
        root.effectiveAppearance.performAsCurrentDrawingAppearance {
            root.cacheDisplay(in: rect, to: bitmap)
        }
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let name = "file-pane-\(state)"
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let path = ProcessInfo.processInfo.environment["SPLEX_UI_SHOTS"] {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(name + ".png"))
        }
    }

    private struct Stopwatch {
        let start = ProcessInfo.processInfo.systemUptime
        var milliseconds: Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
    }
}

private final class FilePaneLayoutProbe: NSLayoutManager {
    var recording = false
    private(set) var replacementLayoutRequests: [String] = []

    override func ensureLayout(forBoundingRect bounds: NSRect, in container: NSTextContainer) {
        guard !recordReplacementLayout("ensureLayout", bounds) else { return }
        super.ensureLayout(forBoundingRect: bounds, in: container)
    }

    override func glyphRange(forBoundingRect bounds: NSRect, in container: NSTextContainer) -> NSRange {
        if recordReplacementLayout("glyphRange", bounds) {
            return glyphRange(forBoundingRectWithoutAdditionalLayout: bounds, in: container)
        }
        return super.glyphRange(forBoundingRect: bounds, in: container)
    }

    private func recordReplacementLayout(_ name: String, _ bounds: CGRect) -> Bool {
        guard recording, name == "ensureLayout" || bounds.minY > 1_000,
              Thread.callStackSymbols.contains(where: { $0.contains("replaceText") }) else { return false }
        // 攔下會卡住的呼叫，讓舊程式能呈現紅燈並把測試鎖還給下一輪。
        replacementLayoutRequests.append("\(name) y=\(Int(bounds.minY))，字元數 \(textStorage?.length ?? 0)")
        return true
    }
}

@MainActor
private final class ReadMeter {
    private var counts: [URL: Int] = [:]

    func record(_ url: URL) { counts[url, default: 0] += 1 }
    func count(for url: URL) -> Int { counts[url, default: 0] }
}

@MainActor
private final class FileTestTerminalView: NSView {
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        MainWindowSurface.windowPanel.setFill()
        dirtyRect.fill()
        let data: [NSAttributedString.Key: Any] = [.font: GitStyle.code, .foregroundColor: NSColor.labelColor]
        let text = "❯ 幫我看一下安裝說明\n\n  README.md 的安裝步驟已更新\n\n❯ "
        (text as NSString).draw(at: NSPoint(x: Spacing.gutter, y: Spacing.gutter), withAttributes: data)
    }
}

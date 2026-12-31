import AppKit
import GhosttyKit
import XCTest
@testable import Splex

/// 實際透過 libghostty 啟動 Shell 的整合測試。需以 Splex.app 為 Test Host 執行，
/// 才能從 App bundle 找到 Ghostty 的 terminfo 與 shell integration resources。
@MainActor
final class GhosttyTerminalIntegrationTests: XCTestCase {
    /// 不載入使用者的 zsh 設定，避免個人 prompt / plugin 影響結果與速度。
    private static let isolatedShell = TerminalSessionConfiguration(command: "/bin/zsh -f")

    private var engine: GhosttyTerminalEngine?
    private var openedWindows: [NSWindow] = []
    private var openedSessions: [GhosttyTerminalSession] = []

    override func tearDown() async throws {
        openedSessions.forEach { $0.close() }
        openedWindows.forEach { $0.close() }
        engine?.shutdown()
        openedSessions = []
        openedWindows = []
        engine = nil
        try await super.tearDown()
    }

    func testShellExecutesBasicCommands() throws {
        let session = try startSession(Self.isolatedShell)

        run("echo \"Hello Splex\"", in: session)
        waitForLine(in: session, description: "echo 輸出") { $0 == "Hello Splex" }

        run("pwd", in: session)
        waitForLine(in: session, description: "pwd 輸出家目錄") { $0 == NSHomeDirectory() }

        run("ls -d /Applications", in: session)
        waitForLine(in: session, description: "ls 輸出") { $0 == "/Applications" }

        run("git --version", in: session)
        waitForLine(in: session, description: "git 版本") { $0.hasPrefix("git version ") }
    }

    func testPromptJumpMenuTargetsActivePaneWhileSidebarHasFocus() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let sessions = TerminalSessionManager(engine: GhosttyTerminalEngine(configSource: .files([])))
        defer { sessions.shutdown() }
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: sessions, autosaver: nil,
            locateConversation: { _ in nil })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager,
            agentSources: AgentSources(
                usage: AgentUsageHomeFixture.empty,
                activity: AgentActivitySource(home: home)),
            logRoot: TestCheckLogs.root, gitLab: issueList.gitLab, gitHub: issueList.gitHub,
            scopeResolver: issueList.scopeResolver)
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        defer { window.close() }

        let workspaceID = try manager.createWorkspace(
            name: "提示列跳轉", workingDirectory: home.path, linkToProject: false,
            firstLaunch: SessionLaunch(command: Self.isolatedShell.command, environment: ["ZDOTDIR": home.path]))
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let session = try XCTUnwrap(manager.liveSession(sessionID) as? GhosttyTerminalSession)
        preparePromptScrollback(in: session)
        controller.focusWorkspaceList(nil)
        let sidebarResponder = window.firstResponder
        XCTAssertNotNil(sidebarResponder as? NSTableView)

        let terminalMenu = try XCTUnwrap(MainMenu.make().item(withTitle: "終端機")?.submenu)
        let previous = try XCTUnwrap(terminalMenu.item(withTitle: "跳到上一個提示列"))
        let next = try XCTUnwrap(terminalMenu.item(withTitle: "跳到下一個提示列"))
        for item in [previous, next] {
            XCTAssertTrue(item.keyEquivalent.isEmpty)
            XCTAssertTrue(controller.validateMenuItem(item))
        }
        for (item, prompt) in [(previous, "PROMPT-3"), (previous, "PROMPT-2"), (next, "PROMPT-3")] {
            // 離屏視窗沒有 key window，直接指定 responder chain 在主視窗上找到的 action target。
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: controller, from: item))
            waitForTopLine(prompt, in: session)
            XCTAssertTrue(window.firstResponder === sidebarResponder)
        }

        manager.closeTab(tab.id, in: workspaceID)
        XCTAssertFalse(controller.validateMenuItem(previous))
        XCTAssertFalse(controller.validateMenuItem(next))
    }

    func testCommandArrowsReachGhosttyPromptBindingsAfterMenuLookup() throws {
        engine = GhosttyTerminalEngine(configSource: .files([]))
        let session = try startSession(Self.isolatedShell)
        let window = try XCTUnwrap(session.view.window)
        XCTAssertTrue(window.firstResponder === session.focusView)
        preparePromptScrollback(in: session)

        let menu = MainMenu.make()
        for (arrow, prompt) in [(CommandVerticalArrow.up, "PROMPT-3"), (.up, "PROMPT-2"), (.down, "PROMPT-3")] {
            let event = try arrow.event(in: window)
            XCTAssertFalse(menu.performKeyEquivalent(with: event))
            XCTAssertFalse(window.performKeyEquivalent(with: event))
            window.sendEvent(event)
            waitForTopLine(prompt, in: session)
        }
    }

    private func preparePromptScrollback(in session: GhosttyTerminalSession) {
        let rows = session.gridSize.rows
        XCTAssertGreaterThan(rows, 1)
        run(#"for n in 1 2 3; do printf '\e]133;A\aPROMPT-%s\n\e]133;C\a' "$n"; "#
            + "repeat \(rows + 5) { print -r -- \"output-$n\" }; "
            + #"printf '\e]133;D;0\a'; done; print -r -- SCROLLBACK-READY"#, in: session)
        waitForLine(in: session, description: "三段輸出已印完") { $0 == "SCROLLBACK-READY" }
        XCTAssertFalse(session.visibleText().contains("PROMPT-3"), "第三個提示列應已捲出畫面")
    }

    private func waitForTopLine(
        _ expected: String, in session: GhosttyTerminalSession, line: UInt = #line
    ) {
        waitUntil("畫面第一行是 \(expected)", line: line) {
            session.visibleText().components(separatedBy: "\n").first == expected
        } onTimeout: {
            "目前畫面內容：\n\(session.visibleText())"
        }
    }

    /// 終端機裡的程式要求滑鼠回報（全螢幕的 TUI，例如 Claude Code 的按鈕）時，點擊要送進程式，不能被 Splex 吃掉。
    func testClicksReachProgramsThatAskForMouseReports() throws {
        let session = try startSession(Self.isolatedShell)
        let surface = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        let window = try XCTUnwrap(surface.window)
        // 開啟按鍵回報（1000）與 SGR 格式（1006），之後收到什麼就原樣印出來；`cat -v` 把 ESC 印成 `^[`。
        run("printf '\\033[?1000h\\033[?1006h'; echo ready; cat -v", in: session)
        waitForLine(in: session, description: "程式已要求滑鼠回報") { $0 == "ready" }

        let point = NSPoint(x: surface.bounds.midX, y: surface.bounds.midY)
        func mouseEvent(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: surface.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        surface.mouseMoved(with: try mouseEvent(.mouseMoved))
        surface.mouseDown(with: try mouseEvent(.leftMouseDown))
        surface.mouseUp(with: try mouseEvent(.leftMouseUp))

        waitUntil("程式收到按下與放開") {
            let text = session.visibleText()
            return text.contains("^[[<0;") && text.contains("M") && text.contains("m")
        } onTimeout: {
            "目前畫面內容：\n\(session.visibleText())"
        }
        let text = session.visibleText()
        XCTAssertNotNil(text.range(of: #"\^\[\[<0;\d+;\d+M"#, options: .regularExpression), "按下：\(text)")
        XCTAssertNotNil(text.range(of: #"\^\[\[<0;\d+;\d+m"#, options: .regularExpression), "放開：\(text)")
    }

    /// 回傳 false 的話，libghostty 會改用它自己不設限的開啟方式，所以擋下時也要回報已處理。
    func testLinksGoThroughLinkOpenerAndAreAlwaysHandled() throws {
        let session = try startSession(Self.isolatedShell)
        var opened: [URL] = []
        var blocked: [String] = []
        session.linkOpener = TerminalLinkOpener(
            open: { opened.append($0) }, confirm: { _, _, _ in }, block: { _, target in blocked.append(target) })
        let missing = "/splex-不存在-\(UUID().uuidString).command"

        XCTAssertTrue(openLink(Array(URL(fileURLWithPath: missing).absoluteString.utf8), in: session))
        XCTAssertEqual(blocked, [missing])

        XCTAssertTrue(openLink([0xFF, 0xFE], in: session), "不是 UTF-8 的目標也不能交回 libghostty 開啟")
        XCTAssertEqual(opened, [])
    }

    func testDetectedTextLinkRestoresSplitWithoutChangingTerminalFocus() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docs = home.appendingPathComponent("Docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try "# 檔案窗格測試".write(to: docs.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        let sessions = TerminalSessionManager(engine: GhosttyTerminalEngine(configSource: .files([])))
        defer { sessions.shutdown() }
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: sessions, autosaver: nil, locateConversation: { _ in nil })
        let issueList = makeIssueListDoubles()
        let controller = MainWindowController(
            manager: manager,
            agentSources: AgentSources(usage: AgentUsageHomeFixture.empty, activity: AgentActivitySource(home: home)),
            logRoot: TestCheckLogs.root, gitLab: issueList.gitLab, gitHub: issueList.gitHub,
            scopeResolver: issueList.scopeResolver, frameAutosaveName: "")
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        defer { window.close() }
        let launch = SessionLaunch(command: Self.isolatedShell.command, environment: ["ZDOTDIR": home.path])
        let workspace = try manager.createWorkspace(
            name: "檔案窗格", workingDirectory: home.path, linkToProject: false, firstLaunch: launch)
        let firstPane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
        let secondID = try XCTUnwrap(manager.split(firstPane, placement: .right, in: workspace, launch: launch))
        let session = try XCTUnwrap(manager.liveSession(secondID) as? GhosttyTerminalSession)
        manager.toggleZoom(in: workspace)
        let before = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertNotNil(before.zoomedPaneID)
        XCTAssertTrue(window.makeFirstResponder(session.focusView))
        run("echo pane-input-ready; read -r answer; printf 'received:%s\\n' \"$answer\"", in: session)
        waitForLine(in: session, description: "終端機等待鍵盤輸入") { $0 == "pane-input-ready" }
        var externalActions: [String] = []
        session.linkOpener = TerminalLinkOpener(
            open: { externalActions.append($0.path) }, confirm: { target, _, _ in externalActions.append(target) },
            block: { _, target in externalActions.append(target) })

        XCTAssertTrue(openLink(Array("Docs/a.md".utf8), kind: GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN, in: session))
        waitUntil("文字檔開啟並還原版面", condition: { manager.selectedWorkspace?.selectedTab?.zoomedPaneID == nil })
        let after = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        XCTAssertEqual(after.layout, before.layout)
        XCTAssertEqual(after.paneSessions, before.paneSessions)
        XCTAssertEqual(after.activePaneID, before.activePaneID)
        XCTAssertTrue(window.firstResponder === session.focusView)
        XCTAssertEqual(externalActions, [])
        let area = try XCTUnwrap(session.view.superview as? TerminalAreaView)
        let file = try XCTUnwrap(area.filePaneView)
        XCTAssertFalse(file.isHidden)
        XCTAssertGreaterThan(file.frame.minX, session.view.frame.maxX)
        XCTAssertEqual(file.frame.width, area.terminalBounds.width, accuracy: 1)
        for (characters, keyCode) in [("x", UInt16(7)), ("\r", UInt16(36))] {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: keyCode))
            window.firstResponder?.keyDown(with: event)
        }
        waitForLine(in: session, description: "開檔後仍可往終端機輸入") { $0 == "received:x" }
    }

    /// ⌘Z、⇧⌘Z、⌘X 在選單之前攔下後，真的要走一般的按鍵路徑送進終端機。
    func testUndoAndCutKeysReachTheTerminal() throws {
        let session = try startSession(Self.isolatedShell)
        let surface = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        session.view.window?.makeFirstResponder(surface)
        var inputs = 0
        surface.onUserInput = { inputs += 1 }

        for (character, code, flags) in [("z", 6, .command), ("Z", 6, [.command, .shift]), ("x", 7, .command)]
            as [(String, UInt16, NSEvent.ModifierFlags)] {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
            _ = surface.performKeyEquivalent(with: event)
        }

        XCTAssertEqual(inputs, 3)
    }

    private func openLink(
        _ bytes: [UInt8], kind: ghostty_action_open_url_kind_e = GHOSTTY_ACTION_OPEN_URL_KIND_OSC8,
        in session: GhosttyTerminalSession
    ) -> Bool {
        bytes.withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { text in
                var action = ghostty_action_s()
                action.tag = GHOSTTY_ACTION_OPEN_URL
                action.action.open_url = ghostty_action_open_url_s(
                    kind: kind, url: text.baseAddress, len: UInt(text.count))
                return session.handle(action: action)
            }
        }
    }

    func testWindowResizeUpdatesTerminalGrid() throws {
        let session = try startSession(Self.isolatedShell)
        let window = try XCTUnwrap(session.view.window)

        window.setContentSize(NSSize(width: 500, height: 300))
        let small = session.gridSize
        window.setContentSize(NSSize(width: 1100, height: 700))
        let large = session.gridSize

        XCTAssertGreaterThan(small.columns, 0)
        XCTAssertGreaterThan(large.columns, small.columns, "視窗變寬後欄數應增加")
        XCTAssertGreaterThan(large.rows, small.rows, "視窗變高後列數應增加")

        // Shell 端也要收到新尺寸（TIOCSWINSZ）。
        run("stty size", in: session)
        waitForLine(in: session, description: "stty size 與 grid 一致") { $0 == "\(large.rows) \(large.columns)" }
    }

    /// libghostty 讓 surface 成為 layer-hosting View，子 View 不會顯示，所以 surface 外包一層容器。
    func testContainerHostsSurfaceWithoutSubviews() throws {
        let session = try startSession(Self.isolatedShell)
        XCTAssertTrue(session.view is GhosttyTerminalContainerView, "放進版面的是容器")
        let focusView = session.focusView
        XCTAssertTrue(focusView is GhosttySurfaceView, "鍵盤焦點交給 surface")
        XCTAssertTrue(focusView.superview === session.view)
        XCTAssertEqual(focusView.frame, session.view.bounds, "surface 填滿容器")
        XCTAssertTrue(focusView.subviews.isEmpty, "surface 裡不放任何子 View")

        let window = try XCTUnwrap(session.view.window)
        window.setContentSize(NSSize(width: 600, height: 300))
        XCTAssertEqual(focusView.frame, session.view.bounds, "容器改變尺寸後 surface 仍填滿")
    }

    func testCopyAndPasteThroughSystemPasteboard() throws {
        let session = try startSession(Self.isolatedShell)
        let surfaceView = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        surfaceView.standardPasteboardOverride = pasteboard

        // 貼上：從剪貼簿貼入指令後執行。
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("echo pasted-from-clipboard", forType: .string))
        surfaceView.paste(nil)
        session.sendReturnKey()
        waitForLine(in: session, description: "貼上的指令被執行") { $0 == "pasted-from-clipboard" }

        // 複製：全選後複製，剪貼簿應包含畫面內容。
        pasteboard.clearContents()
        surfaceView.selectAll(nil)
        surfaceView.copy(nil)
        let copied = try XCTUnwrap(pasteboard.string(forType: .string), "複製後剪貼簿應有文字")
        XCTAssertTrue(copied.contains("pasted-from-clipboard"))
    }

    func testPasteInsertsFilesAndURLObjects() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = ["My Shot (1) & $HOME.png", "second file"].map { directory.appendingPathComponent($0) }
        for file in files { try Data().write(to: file) }
        let url = try XCTUnwrap(URL(string: "https://example.test/path?a=1&b=2"))

        let session = try startSession(Self.isolatedShell)
        let view = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.standardPasteboardOverride = pasteboard
        let menu = try XCTUnwrap(MainMenu.make().item(withTitle: "編輯")?.submenu)
        let action = try XCTUnwrap(menu.item(withTitle: "貼上"))
        var inputs = 0
        view.onUserInput = { inputs += 1 }
        run("echo paste-ready", in: session)
        waitForLine(in: session, description: "測試 Shell 已就緒") { $0 == "paste-ready" }

        for (index, objects) in [Array(files.prefix(1)), files, [url]].enumerated() {
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects(objects.map { $0 as NSURL }))
            XCTAssertNil(pasteboard.string(forType: .string))
            XCTAssertTrue(view.validateUserInterfaceItem(action))
            if index < 2 {
                session.sendText("ls -1 ")
            } else {
                session.sendText("printf '%s\\n' '")
            }
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(action.action), to: view, from: action))
            XCTAssertEqual(inputs, index + 1)
            if index == 2 { session.sendText("'") }
            let expected = index < 2 ? objects[objects.count - 1].lastPathComponent : url.absoluteString
            XCTAssertFalse(session.visibleText().split(separator: "\n").contains { $0 == expected },
                           "在使用者按 Return 前沒有執行指令")
            session.sendReturnKey()
            waitForLine(in: session, description: "Shell 收到物件轉換結果") {
                index < 2 ? $0.hasSuffix(expected) : $0 == expected
            }
        }
    }

    func testPasteOfPathWithNewlineAsksFirst() throws {
        let session = try startSession(Self.isolatedShell)
        let view = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        let window = try XCTUnwrap(view.window)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.standardPasteboardOverride = pasteboard
        let file = URL(fileURLWithPath: "/tmp/line\nbreak")
        XCTAssertTrue(pasteboard.writeObjects([file as NSURL]))
        let converted = try XCTUnwrap(TerminalDropContent.text(from: pasteboard))
        let directory = try pasteCaptureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        for (index, buttonTitle) in ["取消", "允許"].enumerated() {
            let bytes = directory.appendingPathComponent("capture-\(index)")
            startPasteCapture(in: session, at: bytes, marker: "paste-\(index)")
            view.paste(nil)
            waitUntil("含換行的路徑需要確認", timeout: 2) { window.attachedSheet != nil }
            let sheet = try XCTUnwrap(window.attachedSheet)
            XCTAssertEqual(try Data(contentsOf: bytes), Data())
            func button(in view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.title == buttonTitle { return button }
                return view.subviews.lazy.compactMap(button).first
            }
            try XCTUnwrap(button(in: XCTUnwrap(sheet.contentView))).performClick(nil)
            waitForLine(in: session, description: "前景程式已收完輸入") { $0 == "paste-\(index)-done" }
            let expected = index == 0 ? Data() : Data(converted.replacingOccurrences(of: "\n", with: "\r").utf8)
            XCTAssertEqual(try Data(contentsOf: bytes), expected)
        }
    }

    func testProgramCannotReadFileOrURLObjects() throws {
        let directory = try pasteCaptureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("ghostty.conf")
        try "clipboard-read = allow\n".write(to: config, atomically: true, encoding: .utf8)
        engine = GhosttyTerminalEngine(configSource: .files([config.path]))
        let session = try startSession(Self.isolatedShell)
        let view = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.standardPasteboardOverride = pasteboard
        let file = URL(fileURLWithPath: "/tmp/only-file-object")
        let url = try XCTUnwrap(URL(string: "https://example.test/only-url-object"))
        let testText = "clipboard-positive-control"
        let encoded = Data(testText.utf8).base64EncodedString()

        let objects: [NSPasteboardWriting] = [file as NSURL, url as NSURL, testText as NSString]
        for (index, object) in objects.enumerated() {
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects([object]))
            let bytes = directory.appendingPathComponent("osc-\(index)")
            startPasteCapture(in: session, at: bytes, marker: "osc-\(index)", request: #"printf '\033]52;c;?\007'"#)
            waitForLine(in: session, description: "OSC 52 已收完回應") { $0 == "osc-\(index)-done" }
            let response = String(decoding: try Data(contentsOf: bytes), as: UTF8.self)
            if index < 2 {
                XCTAssertTrue(response.isEmpty || response == "\u{1b}]52;c;\u{7}", response)
            } else {
                XCTAssertTrue(response.contains(encoded), response)
            }
        }
    }

    func testPasteWithoutUsableContentSendsNothing() throws {
        let session = try startSession(Self.isolatedShell)
        let view = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        view.standardPasteboardOverride = pasteboard
        let directory = try pasteCaptureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = URL(fileURLWithPath: "/tmp/path with space")
        let url = try XCTUnwrap(URL(string: "https://example.test/with-title"))
        let inputs: [(NSPasteboard.PasteboardType?, URL?, String?, Bool, String)] = [
            (nil, nil, "text", true, "text"),
            (nil, file, "filename", true, "filename"),
            (nil, url, "web title", true, "web title"),
            (.png, nil, nil, false, ""),
            (nil, nil, nil, false, ""),
            (nil, nil, "", true, ""),
            (.fileURL, nil, nil, true, ""),
            (.URL, nil, nil, true, ""),
            (nil, file, "", true, TerminalDropContent.shellEscaped(file.path)),
        ]
        var notifications = 0
        view.onUserInput = { notifications += 1 }
        for (index, input) in inputs.enumerated() {
            let (type, object, text, enabled, expected) = input
            pasteboard.clearContents()
            if let type {
                pasteboard.declareTypes([type], owner: nil)
                if type == .png {
                    let image = try XCTUnwrap(NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                    image.setColor(.black, atX: 0, y: 0)
                    XCTAssertTrue(pasteboard.setData(try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                                     forType: .png))
                }
            }
            var objects: [NSPasteboardWriting] = []
            if let object { objects.append(object as NSURL) }
            if let text { objects.append(text as NSString) }
            if !objects.isEmpty { XCTAssertTrue(pasteboard.writeObjects(objects)) }
            XCTAssertEqual(view.canPaste, enabled, "情境 \(index)")
            let bytes = directory.appendingPathComponent("paste-\(index)")
            startPasteCapture(in: session, at: bytes, marker: "formats-\(index)")
            view.paste(nil)
            XCTAssertEqual(notifications, index + 1)
            waitForLine(in: session, description: "貼上情境 \(index) 收完輸入") { $0 == "formats-\(index)-done" }
            XCTAssertNil(view.window?.attachedSheet)
            XCTAssertEqual(try Data(contentsOf: bytes), Data(expected.utf8), "情境 \(index)")
        }
    }

    private func pasteCaptureDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SplexPaste-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func startPasteCapture(
        in session: GhosttyTerminalSession, at output: URL, marker: String, request: String = ":",
        tenths: Int = 15
    ) {
        run("saved_tty=$(stty -g); stty raw -echo min 0 time \(tenths); "
            + ": > '\(output.path)'; printf '\\r\\n%s\\r\\n' '\(marker)-ready'; \(request); "
            + "/bin/dd bs=1 of='\(output.path)' 2>/dev/null; stty \"$saved_tty\"; "
            + "printf '\\r\\n%s\\r\\n' '\(marker)-done'", in: session)
        waitForLine(in: session, description: "前景程式已就緒") { $0 == "\(marker)-ready" }
    }

    func testInitialInputRunsInDefaultShell() throws {
        let session = try startSession(TerminalSessionConfiguration(initialInput: "echo marker-$((40+2))\n"))
        waitForLine(in: session, timeout: 15, description: "輸入被執行") { $0 == "marker-42" }
    }

    func testInitialInputShellHasShellIntegration() throws {
        let session = try startSession(TerminalSessionConfiguration(initialInput: "cd /private/tmp\n"))
        waitUntil("OSC 7 回報", timeout: 15, condition: { session.workingDirectory == "/private/tmp" })
    }

    func testShellExitRequestsSessionClose() throws {
        // 指定 command 時 libghostty 會強制 wait-after-command（程序結束後保留畫面），
        // 因此這裡使用與 App 相同的預設 Shell 設定。
        let session = try startSession(TerminalSessionConfiguration())
        let delegate = CloseRecordingDelegate()
        session.delegate = delegate

        // libghostty 會把執行不到 abnormal-command-exit-runtime（預設 250ms）就結束的程序視為異常，
        // 只顯示錯誤訊息而不關閉。先確認 Shell 正常運作並存活超過門檻，再模擬使用者輸入 exit。
        run("echo ready", in: session)
        waitForLine(in: session, timeout: 30, description: "Shell 就緒") { $0 == "ready" }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        run("exit", in: session)
        waitUntil("Shell 結束後通知關閉") { delegate.closeRequestCount > 0 } onTimeout: {
            "目前畫面內容：\n\(session.visibleText())"
        }

        session.close()
        session.close() // 重複關閉不應崩潰
        XCTAssertEqual(session.gridSize.columns, 0, "關閉後 surface 應已釋放")
    }

    /// 需要 shell integration：`isolatedShell`（zsh -f）不讀啟動檔，沒有 integration，所以用預設登入 Shell。
    func testCommandFinishedReachesDelegate() throws {
        let session = try startSession(TerminalSessionConfiguration(initialInput: "echo ready\n"))
        let delegate = CommandRecordingDelegate()
        session.delegate = delegate
        waitForLine(in: session, timeout: 15, description: "Shell 就緒") { $0 == "ready" }

        run("sh -c 'sleep 1; exit 3'", in: session)
        waitUntil("收到結束碼 3", timeout: 15, condition: { delegate.results.contains { $0.exitCode == 3 } },
                  onTimeout: { "收到的事件：\(delegate.results)" })
        let failed = try XCTUnwrap(delegate.results.last { $0.exitCode == 3 })
        XCTAssertGreaterThanOrEqual(failed.duration, 1)

        let countAfterFailure = delegate.results.count
        run("true", in: session)
        waitUntil("再收到結束碼 0", timeout: 15, condition: {
            delegate.results.dropFirst(countAfterFailure).contains { $0.exitCode == 0 }
        }, onTimeout: { "收到的事件：\(delegate.results)" })
    }

    func testForegroundArgumentsWhileRunning() throws {
        let session = try startSession(Self.isolatedShell)
        run("echo ready", in: session)
        waitForLine(in: session, description: "Shell 就緒") { $0 == "ready" }
        run("sleep 5", in: session)
        waitUntil("讀到 sleep 的 argv", condition: { session.foregroundArguments == ["sleep", "5"] }, onTimeout: {
            "讀到的 argv：\(String(describing: session.foregroundArguments))"
        })
        waitUntil("回到提示字元後是互動式 Shell", timeout: 15, condition: {
            session.foregroundArguments.map(ProcessArguments.isInteractiveShell) == true
        })
    }

    /// 程式送出 BEL 與 OSC 9 桌面通知時，libghostty 的 action 要轉成 `TerminalAttention` 交給上層。
    func testBellAndDesktopNotificationReachDelegate() throws {
        let session = try startSession(Self.isolatedShell)
        let delegate = AttentionRecordingDelegate()
        session.delegate = delegate
        run("echo ready", in: session)
        waitForLine(in: session, description: "Shell 就緒") { $0 == "ready" }

        run("printf '\\a'", in: session)
        waitUntil("收到響鈴") { delegate.attentions.contains(.bell) } onTimeout: {
            "收到的事件：\(delegate.attentions)"
        }

        run("printf '\\e]9;Splex 測試通知\\a'", in: session)
        waitUntil("收到桌面通知") {
            delegate.attentions.contains { $0.summary == "Splex 測試通知" }
        } onTimeout: {
            "收到的事件：\(delegate.attentions)"
        }
    }

    /// 把含空白與括號的檔案拖進終端機：Shell 收到的是跳脫後的路徑，指令能正確找到檔案；文字則原樣輸入。
    func testDroppedFilePathAndTextReachShell() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexDrop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("My Shot (1) & $HOME.png")
        try Data().write(to: file)

        let session = try startSession(Self.isolatedShell)
        let surfaceView = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        XCTAssertTrue(surfaceView.registeredDraggedTypes.contains(.fileURL), "終端機要登記接收檔案拖放")
        run("echo ready", in: session)
        waitForLine(in: session, description: "Shell 就緒") { $0 == "ready" }

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("SplexTests.drop.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        session.sendText("ls ")
        XCTAssertTrue(surfaceView.insertDroppedContent(from: pasteboard))
        session.sendReturnKey()
        waitForLine(in: session, description: "ls 找到拖進來的檔案") { $0.hasSuffix("My Shot (1) & $HOME.png") }

        pasteboard.clearContents()
        pasteboard.setString("echo dropped-text", forType: .string)
        XCTAssertTrue(surfaceView.insertDroppedContent(from: pasteboard))
        session.sendReturnKey()
        waitForLine(in: session, description: "拖進來的文字原樣輸入") { $0 == "dropped-text" }
    }

    /// 使用者預設的登入 Shell（含個人設定與 PATH）。claude 未安裝時只驗證 Shell 可用。
    func testDefaultLoginShellHasUserPath() throws {
        let configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SplexClaudeVersion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: configDirectory) }
        let configuration = TerminalSessionConfiguration(environment: ["CLAUDE_CONFIG_DIR": configDirectory.path])
        let session = try startSession(configuration)

        run("echo \"Hello Splex\"", in: session)
        waitForLine(in: session, timeout: 30, description: "預設 Shell 啟動並執行指令") { $0 == "Hello Splex" }

        run("command -v claude >/dev/null && claude --version || echo claude-not-installed", in: session)
        waitForLine(in: session, timeout: 30, description: "claude --version 或未安裝訊息") { line in
            line == "claude-not-installed" || line.contains("Claude Code")
        }
    }

    /// 右側窗格被拖到最窄（10%）時，終端機畫面要裁切在窗格內，格線也不能比窗格寬。
    func testDetectsCodingAgentRunningInForeground() throws {
        let session = try startSession(Self.isolatedShell)
        run("echo ready", in: session)
        waitForLine(in: session, description: "Shell 就緒") { $0 == "ready" }
        XCTAssertNil(session.codingAgent, "Shell 本身不是 AI CLI")

        // 以 claude 當 argv[0] 執行 sleep，跟 Claude Code 原生執行檔在前景執行時看到的參數相同。
        run("(exec -a claude sleep 3)", in: session)
        waitUntil("前景程序被認出是 Claude Code", condition: { session.codingAgent == .claude })
        waitUntil("程式結束回到 Shell 後不再是 AI CLI", condition: { session.codingAgent == nil })
    }

    func testForegroundSshIsDetected() throws {
        let session = try startSession(Self.isolatedShell)
        run("echo ready", in: session)
        waitForLine(in: session, description: "就緒") { $0 == "ready" }
        XCTAssertNil(session.sshCommand, "Shell 本身不是 ssh")

        // 以 ssh 當 argv[0] 執行 sleep，不連任何主機。
        run("(exec -a ssh sleep 3)", in: session)
        waitUntil("認出 ssh", condition: { session.sshCommand?.arguments == ["3"] })
        waitUntil("結束後回到 nil", condition: { session.sshCommand == nil })
    }

    func testNarrowSplitPaneKeepsTerminalWithinPaneBounds() throws {
        let session = try startSession(Self.isolatedShell)
        let window = try XCTUnwrap(session.view.window)
        let terminalArea = TerminalAreaView(frame: NSRect(x: 0, y: 0, width: 1200, height: 500))
        window.contentView = terminalArea
        window.setContentSize(terminalArea.frame.size)

        let leftPane = PaneID()
        let rightPane = PaneID()
        let layout = SplitTree(root: .split(
            axis: .horizontal, ratio: SplitTree.maximumRatio,
            first: .pane(id: leftPane), second: .pane(id: rightPane)))
        let sessionID = SessionID()
        terminalArea.display(
            layout: layout,
            panes: [leftPane: .stopped(nil), rightPane: .live(sessionID, session)],
            activePane: rightPane,
            isLive: { $0 == sessionID })

        let paneFrame = session.view.frame
        XCTAssertEqual(paneFrame.maxX, terminalArea.bounds.maxX, "右側窗格應貼齊容器右緣，不超出")
        XCTAssertEqual(session.view.layer?.masksToBounds, true, "終端機 layer 應裁切在窗格範圍內")
        XCTAssertEqual(session.focusView.layer?.masksToBounds, true, "surface 自己的 layer 也要裁切")

        let paneWidthInPixels = Int(session.view.convertToBacking(session.view.bounds.size).width)
        XCTAssertEqual(session.surfaceWidthInPixels, paneWidthInPixels, "libghostty 的畫面寬度應等於窗格寬度")
        XCTAssertLessThanOrEqual(session.gridWidthInPixels, paneWidthInPixels, "格線寬度不能超出窗格")

        // Shell 端的欄數也要跟著窄窗格更新，提示字元才會在窗格內換行。
        let grid = session.gridSize
        run("stty size", in: session)
        waitForLine(in: session, description: "窄窗格的 stty size") { $0 == "\(grid.rows) \(grid.columns)" }
    }

    // MARK: - 搜尋

    /// 從容器開始搜尋、打字、導覽到結束，整條路都經過 libghostty 的 binding action 與搜尋回呼。
    func testSearchRoundTripThroughLibghostty() throws {
        let restorePasteboard = try findPasteboardRestoration()
        defer { restorePasteboard() }
        let (session, bar) = try startSessionWithSearchBar()
        let window = try XCTUnwrap(session.view.window)
        let container = try XCTUnwrap(session.view as? GhosttyTerminalContainerView)

        // 指令本身不含 needle，畫面上只有輸出的 3 筆。
        run("printf 'nee%sdle-%s\\n' '' 1 '' 2 '' 3; echo other", in: session)
        waitForLine(in: session, description: "輸出完成") { $0 == "other" }

        container.startSearch(nil)
        waitUntil("搜尋列顯示且輸入框有焦點") { !bar.isHidden && isFocusInside(bar, of: window) }

        bar.searchField.stringValue = "needle"
        bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.searchField))
        waitUntil("libghostty 回報 3 筆") { session.search.state?.total == 3 } onTimeout: {
            "狀態：\(String(describing: session.search.state))"
        }

        XCTAssertTrue(isFocusInside(bar, of: window), "打字後焦點仍在搜尋框")
        let fieldEditor = try XCTUnwrap(window.firstResponder)
        let findNext = #selector(GhosttyTerminalContainerView.findNext(_:))
        // 第一次 findNext 後的計數不寫死（實測打字後不會自動選取，顯示 -/3，但這不是本測試要固定的行為）。
        var attempts = 0
        while bar.counterText != "3/3" && attempts < 5 {
            let before = session.search.state?.selected
            XCTAssertTrue(fieldEditor.tryToPerform(findNext, with: nil), "焦點在搜尋框時，搜尋列把指令轉給容器")
            waitUntil("選取的結果改變") { session.search.state?.selected != before } onTimeout: {
                "狀態：\(String(describing: session.search.state))"
            }
            attempts += 1
        }
        XCTAssertEqual(bar.counterText, "3/3")
        XCTAssertTrue(bar.isOlderEnabled, "導覽會循環，最舊一筆仍可往上找")

        // libghostty 的導覽頭尾循環：最舊一筆再往上回到最新一筆，最新一筆再往下回到最舊一筆。
        XCTAssertTrue(fieldEditor.tryToPerform(findNext, with: nil))
        waitUntil("往上找循環到 1/3") { bar.counterText == "1/3" } onTimeout: { "計數：\(bar.counterText)" }
        XCTAssertTrue(session.focusView.tryToPerform(
            #selector(GhosttyTerminalContainerView.findPrevious(_:)), with: nil), "surface 的 responder chain 到得了容器")
        waitUntil("往下找循環到 3/3") { bar.counterText == "3/3" } onTimeout: { "計數：\(bar.counterText)" }

        session.search.requestEnd()
        waitUntil("搜尋列隱藏、焦點回到終端機") {
            bar.isHidden && window.firstResponder === session.focusView
        } onTimeout: {
            "isHidden=\(bar.isHidden) firstResponder=\(String(describing: window.firstResponder))"
        }
        XCTAssertNil(session.search.state)
    }

    func testSearchFieldFocusReportsTerminalFocus() throws {
        let restorePasteboard = try findPasteboardRestoration()
        defer { restorePasteboard() }
        let (session, bar) = try startSessionWithSearchBar()
        let window = try XCTUnwrap(session.view.window)
        let container = try XCTUnwrap(session.view as? GhosttyTerminalContainerView)
        let delegate = FocusRecordingDelegate()
        session.delegate = delegate

        container.startSearch(nil)

        waitUntil("輸入框有焦點並通知 delegate") { isFocusInside(bar, of: window) && delegate.focusCount > 0 } onTimeout: {
            "focusCount=\(delegate.focusCount) firstResponder=\(String(describing: window.firstResponder))"
        }
    }

    /// session 把 surface 的「切回 Splex」回呼接到 controller：別的 App 改過尋找剪貼簿，搜尋中的窗格換成新字。
    func testApplicationActivationAdoptsExternalFindPasteboard() throws {
        let restorePasteboard = try findPasteboardRestoration()
        defer { restorePasteboard() }
        let (session, bar) = try startSessionWithSearchBar()
        let window = try XCTUnwrap(session.view.window)
        let container = try XCTUnwrap(session.view as? GhosttyTerminalContainerView)
        let surface = try XCTUnwrap(session.focusView as? GhosttySurfaceView)

        container.startSearch(nil)
        waitUntil("搜尋列顯示且輸入框有焦點") { !bar.isHidden && isFocusInside(bar, of: window) }
        bar.searchField.stringValue = "error"
        bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.searchField))
        XCTAssertEqual(session.search.state?.needle, "error")

        surface.onApplicationDidBecomeActive?()
        XCTAssertEqual(session.search.state?.needle, "error", "剪貼簿是 Splex 自己寫的，不換字")

        NSPasteboard.find.clearContents()
        NSPasteboard.find.setString("fatal", forType: .string)
        surface.onApplicationDidBecomeActive?()
        XCTAssertEqual(session.search.state?.needle, "fatal")
    }

    // MARK: - 輔助

    private func isFocusInside(_ view: NSView, of window: NSWindow) -> Bool {
        (window.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }

    private func findPasteboardRestoration() throws -> () -> Void {
        let pasteboard = NSPasteboard.find
        let changeCount = pasteboard.changeCount
        let savedItems = try (pasteboard.pasteboardItems ?? []).map { item in
            let snapshot = NSPasteboardItem()
            for type in item.types {
                let data = try XCTUnwrap(item.data(forType: type), "尋找剪貼簿的項目必須能完整備份")
                try XCTSkipUnless(snapshot.setData(data, forType: type), "尋找剪貼簿的型別必須能完整備份")
            }
            return snapshot
        }
        try XCTSkipUnless(pasteboard.changeCount == changeCount, "尋找剪貼簿在備份期間被改動")
        return {
            guard pasteboard.changeCount != changeCount else { return }
            pasteboard.clearContents()
            if !savedItems.isEmpty {
                XCTAssertTrue(pasteboard.writeObjects(savedItems), "還原尋找剪貼簿的全部項目")
            }
        }
    }

    /// 照 App 的做法把搜尋列放在終端機旁邊（兄弟 View，不在終端機的 responder chain 上），並綁定這個窗格。
    /// 腳本停在 `read` 時沒有子程序，只有 argv 分得出它不是提示字元；認錯的話點 SSH 項目會結束執行中的腳本。
    func testRunningShellScriptIsNotAtPrompt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("wait.sh")
        try "echo script-waiting\nread -r answer\necho script-finished\n".write(to: script, atomically: true, encoding: .utf8)
        let session = try startSession(Self.isolatedShell)
        run("echo ready", in: session)
        waitForLine(in: session, description: "就緒") { $0 == "ready" }
        waitUntil("一般 Shell 停在提示字元", condition: { session.isAtShellPrompt })

        run("/bin/bash \(script.path)", in: session)
        waitForLine(in: session, description: "腳本開始等待") { $0 == "script-waiting" }
        waitUntil("跑腳本時不算停在提示字元", condition: { !session.isAtShellPrompt })
        XCTAssertFalse(session.isForegroundIdle, "跑腳本的窗格是 RUN，不是 IDLE")
        XCTAssertFalse(session.hasOtherProcessesOnTerminal, "前提：停在 read 時 PTY 上沒有別的程序，這個條件擋不住")

        session.sendReturnKey()
        waitForLine(in: session, description: "腳本結束") { $0 == "script-finished" }
        waitUntil("回到提示字元", condition: { session.isAtShellPrompt })
    }

    /// 一般流程仍能重用：照 Splex 開 SSH 窗格的方式啟動（預設登入 Shell 加 `initialInput`，這裡用 echo 代替 ssh），
    /// 指令結束回到有 shell integration 的提示字元後，PTY 上只有 login 和 Shell，關閉也不用確認。
    /// 用的是使用者真實的登入 Shell 與設定（同 App）：設定 ZDOTDIR 來隔離會蓋掉 Ghostty 注入的 shell integration（實測），
    /// 關閉確認就會一直是 true。
    func testLoginShellBackAtPromptPassesReuseChecks() throws {
        var configuration = TerminalSessionConfiguration()
        configuration.initialInput = "echo splex-launch-done\n"
        let session = try startSession(configuration)

        waitForLine(in: session, timeout: 30, description: "啟動輸入執行完") { $0 == "splex-launch-done" }
        waitUntil("回到提示字元", timeout: 30, condition: { session.isAtShellPrompt })
        waitUntil("shell integration 回報停在提示字元，關閉不用確認", condition: { !session.needsCloseConfirmation })
        XCTAssertFalse(session.hasOtherProcessesOnTerminal, "PTY 上只有 login 和 Shell")
    }

    /// 重用區塊前查整個 PTY：經過 libghostty 與 login 包裝啟動的 Shell 停在提示字元時不能誤擋（login 是 root，
    /// 讀得到才算祖先）；進了巢狀 Shell 之後，外層的背景工作不是前景的子程序，也要擋下。
    func testOtherProcessesOnTerminalIncludeOuterShellJobs() throws {
        let session = try startSession(Self.isolatedShell)
        run("echo ready", in: session)
        waitForLine(in: session, description: "就緒") { $0 == "ready" }
        waitUntil("停在提示字元", condition: { session.isAtShellPrompt })
        let outer = try XCTUnwrap(session.foregroundProcessID)
        XCTAssertFalse(session.hasOtherProcessesOnTerminal, "只有 login 和 Shell，可以重用")

        run("sleep 300 &", in: session)
        waitUntil("背景工作算別的程序", condition: { session.hasOtherProcessesOnTerminal })
        run("/bin/bash --norc --noprofile -i", in: session)
        waitUntil("內層 bash 成為前景", condition: { session.isAtShellPrompt && session.foregroundProcessID != outer })
        XCTAssertTrue(session.hasOtherProcessesOnTerminal, "外層的 sleep 還在同一個 PTY 上")

        run("exit", in: session)
        waitUntil("回到外層 Shell", condition: { session.foregroundProcessID == outer })
        run("kill %1", in: session)
        waitUntil("背景工作結束後又可以重用", condition: { !session.hasOtherProcessesOnTerminal })
    }

    /// 經過 libghostty 實際啟動的一般 Shell 都要認得，否則狀態會一直顯示 RUN、區塊也不能重用。
    func testPlainShellsCountAsAtPrompt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let emptyRC = directory.appendingPathComponent("rc")
        try "".write(to: emptyRC, atomically: true, encoding: .utf8)

        let login = try startSession(TerminalSessionConfiguration())
        waitUntil("預設登入 Shell", timeout: 30, condition: { login.isAtShellPrompt })
        let bash = try startSession(TerminalSessionConfiguration(command: "/bin/bash --noprofile --rcfile \(emptyRC.path)"))
        waitUntil("帶 --rcfile 的 bash", condition: { bash.isAtShellPrompt })
    }

    private func startSessionWithSearchBar() throws -> (GhosttyTerminalSession, TerminalSearchBar) {
        let bar = TerminalSearchBar()
        let session = try startSession(Self.isolatedShell, besides: bar)
        bar.bind(to: session.searchTarget)
        return (session, bar)
    }

    private func startSession(
        _ configuration: TerminalSessionConfiguration, besides sibling: NSView? = nil
    ) throws -> GhosttyTerminalSession {
        let engine = self.engine ?? GhosttyTerminalEngine(configSource: .files([]))
        self.engine = engine
        let session = try engine.makeGhosttySession(configuration: configuration)
        openedSessions.append(session)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        if let sibling {
            let root = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
            session.view.frame = root.bounds
            session.view.autoresizingMask = [.width, .height]
            root.addSubview(session.view)
            sibling.frame = NSRect(x: 0, y: 0, width: TerminalSearchBar.preferredWidth, height: TerminalSearchBar.height)
            root.addSubview(sibling)
            window.contentView = root
        } else {
            window.contentView = session.view
        }
        window.makeFirstResponder(session.focusView)
        openedWindows.append(window)
        return session
    }
}

@MainActor
private final class CloseRecordingDelegate: TerminalSessionDelegate {
    private(set) var closeRequestCount = 0

    func terminalSession(_ session: TerminalSession, didChangeTitle title: String) {}

    func terminalSessionDidRequestClose(_ session: TerminalSession, processAlive: Bool) {
        closeRequestCount += 1
    }
}

@MainActor
private final class FocusRecordingDelegate: TerminalSessionDelegate {
    private(set) var focusCount = 0

    func terminalSessionDidBecomeFocused(_ session: TerminalSession) {
        focusCount += 1
    }

    func terminalSessionDidRequestClose(_ session: TerminalSession, processAlive: Bool) {}
}

@MainActor
private final class AttentionRecordingDelegate: TerminalSessionDelegate {
    private(set) var attentions: [TerminalAttention] = []

    func terminalSession(_ session: TerminalSession, didChangeTitle title: String) {}

    func terminalSession(_ session: TerminalSession, didRequestAttention attention: TerminalAttention) -> Bool {
        attentions.append(attention)
        return true
    }

    func terminalSessionDidRequestClose(_ session: TerminalSession, processAlive: Bool) {}
}

@MainActor
private final class CommandRecordingDelegate: TerminalSessionDelegate {
    private(set) var results: [CommandResult] = []

    func terminalSession(_ session: TerminalSession, didFinishCommand result: CommandResult) {
        results.append(result)
    }

    func terminalSessionDidRequestClose(_ session: TerminalSession, processAlive: Bool) {}
}

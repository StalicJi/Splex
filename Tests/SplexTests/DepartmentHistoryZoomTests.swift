import AppKit
import XCTest
@testable import Splex

@MainActor
final class DepartmentHistoryZoomTests: XCTestCase {
    func testMainWindowZoomsHistoryFromMessagesComposerAndSidebar() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        let id = try XCTUnwrap(scene.center.conversations.first?.id)
        _ = try scene.center.send(in: id, from: .user, to: .department(scene.departments[0].id),
                                  kind: .assignment, body: "請確認場站資料")
        let history = try scene.openHistory()
        XCTAssertEqual(try bodySize(in: scene, history: history), 13)

        history.focusHistory()
        try press(.increase, in: scene, history: history, expecting: 14)
        history.focusComposer()
        XCTAssertTrue(scene.window.firstResponder === history.composer)
        try press(.plus, in: scene, history: history, expecting: 15)
        scene.controller.focusWorkspaceList(nil)
        XCTAssertTrue(scene.window.firstResponder is SidebarTableView)
        try press(.decrease, in: scene, history: history, expecting: 14)
        try press(.reset, in: scene, history: history, expecting: 13)

        for _ in 0..<20 { try ZoomKey.increase.assertHandled(in: scene.window) }
        waitUntil("放大到上限") { (try? self.bodySize(in: scene, history: history)) == 28 }
        for _ in 0..<25 { try ZoomKey.decrease.assertHandled(in: scene.window) }
        waitUntil("縮小到下限") { (try? self.bodySize(in: scene, history: history)) == 9 }
    }

    func testZoomKeysReachRealGhosttyBeforeAndAfterHistory() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let center = try DepartmentCenter(
            repository: DepartmentRepository(fileURL: folder.appendingPathComponent("departments.json")),
            writeInBackground: { _ in })
        let sessions = TerminalSessionManager(engine: GhosttyTerminalEngine(configSource: .files([])))
        defer { sessions.shutdown() }
        let manager = WorkspaceManager(
            document: WorkspaceDocument(), sessions: sessions, autosaver: nil,
            locateConversation: { _ in nil }, departments: center)
        let workspace = try manager.createWorkspace(
            name: "縮放測試", workingDirectory: folder.path, linkToProject: false,
            firstLaunch: SessionLaunch(command: "/bin/zsh -f", environment: ["ZDOTDIR": folder.path]))
        let tab = try XCTUnwrap(manager.workspace(workspace)?.selectedTab)
        let sessionID = try XCTUnwrap(tab.paneSessions[tab.activePaneID])
        let terminal = try XCTUnwrap(manager.liveSession(sessionID) as? GhosttyTerminalSession)
        let surface = try XCTUnwrap(terminal.focusView as? GhosttySurfaceView)
        let issues = makeIssueListDoubles()
        let preferences = try ReadingZoomDefaults()
        defer { preferences.remove() }
        let controller = MainWindowController(
            manager: manager, agentSources: AgentUsageHomeFixture.emptyAgentSources, logRoot: TestCheckLogs.root,
            gitLab: issues.gitLab, gitHub: issues.gitHub, scopeResolver: issues.scopeResolver,
            issueListDefaults: preferences.defaults, readingZoom: ReadingZoom(defaults: preferences.defaults))
        controller.stopAgentMonitor()
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        defer { window.orderOut(nil) }
        let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
        let content = try XCTUnwrap(split.splitViewItems[1].viewController as? WorkspaceContentViewController)
        window.layoutIfNeeded()
        XCTAssertTrue(window.makeFirstResponder(surface))
        var receivedInput = 0
        surface.onUserInput = { receivedInput += 1 }
        waitUntil("Ghostty 格線已建立") { terminal.gridSize.columns > 0 }
        func gridSize() -> NSSize {
            let grid = terminal.gridSize
            return NSSize(width: grid.columns, height: grid.rows)
        }
        let baseline = gridSize()
        XCTAssertGreaterThan(baseline.width, 0)
        XCTAssertGreaterThan(baseline.height, 0)
        let menu = MainMenu.make()
        func sendsToTerminal(_ key: ZoomKey) throws {
            let event = try key.event(in: window, zhuyin: false)
            XCTAssertFalse(menu.performKeyEquivalent(with: event))
            XCTAssertTrue(window.firstResponder === surface)
            XCTAssertFalse(window.performKeyEquivalent(with: event))
            let before = receivedInput
            window.sendEvent(event)
            XCTAssertEqual(receivedInput, before + 1)
        }
        func verifyTerminalZoom() throws {
            try sendsToTerminal(.increase)
            waitUntil("Ghostty 放大", timeout: 2) { gridSize().width < baseline.width || gridSize().height < baseline.height }
            try sendsToTerminal(.reset)
            waitUntil("Ghostty 還原", timeout: 2) { gridSize() == baseline }
            try sendsToTerminal(.decrease)
            waitUntil("Ghostty 縮小", timeout: 2) { gridSize().width > baseline.width || gridSize().height > baseline.height }
            try sendsToTerminal(.reset)
            waitUntil("Ghostty 從縮小還原", timeout: 2) { gridSize() == baseline }
        }

        try verifyTerminalZoom()
        content.setDepartmentHistoryVisible(true)
        let beforeKeys = receivedInput
        for key in ZoomKey.allCases {
            let event = try key.event(in: window, zhuyin: false)
            XCTAssertFalse(menu.performKeyEquivalent(with: event))
            XCTAssertTrue(window.performKeyEquivalent(with: event))
        }
        XCTAssertEqual(gridSize(), baseline)
        XCTAssertEqual(receivedInput, beforeKeys)
        content.setDepartmentHistoryVisible(false)
        let hidden = try XCTUnwrap(content.departmentHistory)
        XCTAssertFalse(hidden.performKeyEquivalent(with: try ZoomKey.increase.event(in: window)))
        try verifyTerminalZoom()
    }

    func testHistoryZoomSurvivesANewWindowAndRejectsInvalidPreferences() throws {
        let preferences = try ReadingZoomDefaults()
        defer { preferences.remove() }
        let defaults = preferences.defaults
        do {
            let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles(), readingZoomDefaults: defaults)
            defer { scene.close() }
            try fillHistory(in: scene, count: 1)
            let history = try scene.openHistory()
            try press(.increase, in: scene, history: history, expecting: 14)
        }
        func restoredSize() throws -> CGFloat {
            let scene = try DepartmentWindowFixture(
                issues: makeIssueListDoubles(), readingZoomDefaults: preferences.reopen())
            defer { scene.close() }
            try fillHistory(in: scene, count: 1)
            return try bodySize(in: scene, history: scene.openHistory())
        }
        XCTAssertEqual(try restoredSize(), 14)
        for invalid: Any in [0, 999, "14", 14.5, true] {
            defaults.set(invalid, forKey: ReadingZoom.defaultsKey)
            XCTAssertEqual(try restoredSize(), 13, "\(invalid)")
        }
        defaults.removeObject(forKey: ReadingZoom.defaultsKey)
        XCTAssertEqual(try restoredSize(), 13)
    }

    func testZoomPreservesFirstVisibleMessageAndFollowingTheBottom() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        try fillHistory(in: scene, count: 80)
        let history = try scene.openHistory()
        try scrollToMessage(30, in: history)
        XCTAssertEqual(firstVisibleMessage(in: history), 30)
        for size in [14, 15, 16, 13] {
            try press(size == 13 ? .reset : .increase, in: scene, history: history, expecting: CGFloat(size))
            XCTAssertEqual(firstVisibleMessage(in: history), 30)
        }
        history.revealNewest()
        for size in [14, 15, 16, 13] {
            try press(size == 13 ? .reset : .increase, in: scene, history: history, expecting: CGFloat(size))
            let document = try XCTUnwrap(history.scroll.documentView)
            XCTAssertEqual(history.scroll.contentView.bounds.maxY, document.bounds.maxY, accuracy: 1)
        }
    }

    func testZoomPreservesComposerSelectionUndoAndMarkedText() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        try fillHistory(in: scene, count: 1)
        let history = try scene.openHistory()
        let before = scene.center.conversations
        let workspaces = scene.manager.workspaces
        history.focusComposer()
        let editor = history.composer
        editor.insertText("插話草稿", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.breakUndoCoalescing()
        let undo = try XCTUnwrap(editor.undoManager)
        let selection = NSRange(location: 1, length: 2)
        editor.setSelectedRange(selection)
        for size in [14, 15, 16, 13] {
            try press(size == 13 ? .reset : .increase, in: scene, history: history, expecting: CGFloat(size))
            XCTAssertTrue(scene.window.firstResponder === editor)
            XCTAssertEqual(editor.string, "插話草稿")
            XCTAssertEqual(editor.selectedRange(), selection)
            XCTAssertTrue(undo.canUndo)
        }
        undo.undo()
        XCTAssertTrue(editor.string.isEmpty)
        undo.redo()
        XCTAssertEqual(editor.string, "插話草稿")

        editor.setSelectedRange(NSRange(location: 4, length: 0))
        editor.setMarkedText("ㄏㄠˇ", selectedRange: NSRange(location: 2, length: 1),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        let draft = editor.string
        let marked = editor.markedRange()
        let selected = editor.selectedRange()
        for size in [14, 15, 16, 13] {
            try press(size == 13 ? .reset : .increase, in: scene, history: history, expecting: CGFloat(size))
            XCTAssertTrue(editor.hasMarkedText())
            XCTAssertEqual(editor.markedRange(), marked)
            XCTAssertEqual(editor.selectedRange(), selected)
            XCTAssertEqual(editor.string, draft)
        }
        editor.unmarkText()
        XCTAssertEqual(scene.center.conversations, before)
        XCTAssertEqual(scene.manager.workspaces, workspaces)
    }

    func testHoldingZoomUpdatesBeforeTheKeyIsReleased() async throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        try fillHistory(in: scene, count: 1)
        let history = try scene.openHistory()
        var visibleSizes: [CGFloat] = []
        var previous: CGFloat = 13
        var lastChange = ProcessInfo.processInfo.systemUptime
        var longestGap: TimeInterval = 0
        var keysSinceChange = 0
        var mostKeysWithoutChange = 0
        for index in 0..<15 {
            let event = try ZoomKey.plus.event(in: scene.window, isRepeat: index > 0)
            XCTAssertTrue(scene.window.performKeyEquivalent(with: event))
            try await Task.sleep(for: .milliseconds(30))
            let size = try bodySize(in: scene, history: history)
            if size > previous {
                visibleSizes.append(size)
                previous = size
                keysSinceChange = 0
                let now = ProcessInfo.processInfo.systemUptime
                longestGap = max(longestGap, now - lastChange)
                lastChange = now
            } else {
                keysSinceChange += 1
                mostKeysWithoutChange = max(mostKeysWithoutChange, keysSinceChange)
            }
        }
        XCTAssertGreaterThanOrEqual(visibleSizes.count, 3, "持續按著時應定期重排")
        XCTAssertLessThan(visibleSizes.count, 15, "連續按鍵仍應合併重排")
        // 每 30ms 送一次鍵。以未更新期間送出的按鍵數檢查持續重排，牆鐘時間另外記錄。
        XCTAssertLessThanOrEqual(mostKeysWithoutChange, 5)
        print(String(format: "長按縮放觀察到 %d 次更新，最長間隔 %.1f ms", visibleSizes.count, longestGap * 1_000))
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(try bodySize(in: scene, history: history), 28)
    }

    func testTenZoomKeysKeepFiveHundredMessagesResponsive() throws {
        let scene = try DepartmentWindowFixture(issues: makeIssueListDoubles())
        defer { scene.close() }
        try fillHistory(in: scene, count: 500)
        let openedAt = ProcessInfo.processInfo.systemUptime
        let history = try scene.openHistory()
        let opening = ProcessInfo.processInfo.systemUptime - openedAt
        try scrollToMessage(240, in: history)
        XCTAssertEqual(firstVisibleMessage(in: history), 240)

        let work = MainThreadDelay()
        // 從背景定時送訊號，量到等待主執行緒的時間，也包含縮放後的 AppKit 排版。
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        timer.setEventHandler { @Sendable in
            let sentAt = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { work.record(sentAt: sentAt) }
        }
        timer.resume()
        defer { timer.cancel() }
        let started = ProcessInfo.processInfo.systemUptime
        for _ in 0..<10 {
            try ZoomKey.increase.assertHandled(in: scene.window)
        }
        let burst = ProcessInfo.processInfo.systemUptime - started
        XCTAssertLessThan(burst, 1)
        waitUntil("500 則訊息合併縮放到 23pt", timeout: 4) {
            (try? self.bodySize(in: scene, history: history)) == 23
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        XCTAssertEqual(firstVisibleMessage(in: history), 240)
        print(String(format: "AC-006 首次開啟 %.1f ms，十次送鍵 %.1f ms，主執行緒最長停頓 %.1f ms（%d 次取樣）",
                     opening * 1_000, burst * 1_000, work.longest * 1_000, work.count))
        XCTAssertGreaterThan(work.count, 0)
        XCTAssertLessThanOrEqual(work.longest, opening * 1.5)
    }

    private func fillHistory(in scene: DepartmentWindowFixture, count: Int) throws {
        let id = try XCTUnwrap(scene.center.conversations.first?.id)
        for index in 0..<count {
            _ = try scene.center.send(
                in: id, from: .user, to: .department(scene.departments[0].id), kind: .assignment,
                body: "第 \(index) 則。請檢查匯入資料的場站代碼，並確認這個欄位支援空值與多選。"
                    + "整理檢查結果，讓參與部門都可以看到最新的進度。")
        }
    }

    private func scrollToMessage(_ index: Int, in history: DepartmentHistoryView) throws {
        let document = try XCTUnwrap(history.scroll.documentView)
        let row = history.history.arrangedSubviews[index]
        let top = row.convert(row.bounds, to: document).minY + 2
        let clip = history.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: top))
        history.scroll.reflectScrolledClipView(clip)
    }

    private func firstVisibleMessage(in history: DepartmentHistoryView) -> Int? {
        guard let document = history.scroll.documentView else { return nil }
        let top = history.scroll.contentView.bounds.minY
        return history.history.arrangedSubviews.firstIndex { $0.convert($0.bounds, to: document).maxY > top }
    }

    private func bodySize(in scene: DepartmentWindowFixture, history: DepartmentHistoryView) throws -> CGFloat {
        let first = try XCTUnwrap(history.history.arrangedSubviews.first)
        return try XCTUnwrap(scene.views(NSTextField.self, in: first).first {
            $0.identifier?.rawValue == "department-message-body"
        }?.font?.pointSize)
    }

    private func press(
        _ key: ZoomKey, in scene: DepartmentWindowFixture, history: DepartmentHistoryView, expecting size: CGFloat
    ) throws {
        try key.assertHandled(in: scene.window)
        waitUntil("訊息內文字級調成 \(size)", timeout: 0.5) {
            (try? self.bodySize(in: scene, history: history)) == size
        }
    }
}

struct ReadingZoomDefaults {
    private let suite: String
    let defaults: UserDefaults

    init() throws {
        suite = "SplexTests.ReadingZoom.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    func reopen() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
    }
}

@MainActor
private final class MainThreadDelay {
    private(set) var count = 0
    private(set) var longest: TimeInterval = 0

    func record(sentAt: TimeInterval) {
        count += 1
        longest = max(longest, ProcessInfo.processInfo.systemUptime - sentAt)
    }
}

@MainActor
enum ZoomKey: CaseIterable {
    case increase, plus, decrease, reset

    func event(in window: NSWindow, zhuyin: Bool = true, isRepeat: Bool = false) throws -> NSEvent {
        let (keyCode, latin, phonetic): (UInt16, String, String) = switch self {
        case .increase: (24, "=", "=")
        case .plus: (24, "+", "＋")
        case .decrease: (27, "-", "ㄦ")
        case .reset: (29, "0", "ㄢ")
        }
        let characters = zhuyin ? phonetic : latin
        return try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: self == .plus ? [.command, .shift] : .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: keyCode))
    }

    func assertHandled(in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(window.performKeyEquivalent(with: try event(in: window)), "\(self)", file: file, line: line)
    }
}

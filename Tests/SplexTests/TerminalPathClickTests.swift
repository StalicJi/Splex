import AppKit
import XCTest
@testable import Splex

@MainActor
private final class PathRecorder: TerminalSessionDelegate {
    var links: [TerminalLink] = []

    func terminalSessionDidRequestClose(_ session: TerminalSession, processAlive: Bool) {}
    func terminalSession(_ session: TerminalSession, open link: TerminalLink,
                         fallback: @escaping (TerminalLink) -> Void) -> Bool {
        links.append(link)
        return true
    }
}

@MainActor
final class TerminalPathClickTests: XCTestCase {
    private var directory: URL!
    private var engine: GhosttyTerminalEngine!
    private var sessions: [GhosttyTerminalSession] = []
    private var windows: [NSWindow] = []
    private let recorder = PathRecorder()

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("Docs"), withIntermediateDirectories: true)
        for name in ["README.md", "Docs/a.md"] {
            try name.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let config = directory.appendingPathComponent("ghostty.conf")
        try "click-repeat-interval = 500\nshell-integration = none\n".write(to: config, atomically: true, encoding: .utf8)
        engine = GhosttyTerminalEngine(configSource: .files([config.path]))
    }

    override func tearDown() async throws {
        sessions.forEach { $0.close() }
        windows.forEach { $0.close() }
        engine?.shutdown()
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    private func start(_ mode: Int? = nil, alternate: Bool = false, line: String = "README.md Docs/a.md",
                       display: String? = nil, program: String? = nil,
                       ready: ((GhosttyTerminalSession) -> Bool)? = nil) throws -> GhosttyTerminalSession {
        let session = try engine.makeGhosttySession(configuration: .init(
            workingDirectory: directory.path, command: "/bin/zsh -f",
            environment: ["HOME": directory.path, "ZDOTDIR": directory.path]))
        sessions.append(session)
        session.delegate = recorder
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = session.view
        window.makeFirstResponder(session.focusView)
        windows.append(window)
        waitUntil("前景是互動式 Shell", condition: { session.isAtShellPrompt })
        let content = display ?? line
        var command = "unsetopt prompt_sp; PS1=''; printf '\\033[2J\\033[H\(content)\\n'"
        if mode != nil || program != nil {
            let alt = alternate ? "\\033[?1049h" : ""
            let reporting = mode.map { "\\033[?\($0)h\\033[?1006h" } ?? ""
            let executable = program ?? "(exec -a claude /bin/cat) >packets"
            command = "stty raw -echo; printf '\(alt)\(reporting)\\033[2J\\033[H\(content)\\n'; \(executable)"
        }
        run(command, in: session)
        waitUntil("畫面第一列與前景程序均已就緒") {
            session.visibleText().hasPrefix(line) && (ready?(session) ??
                (mode == nil ? session.isAtShellPrompt : session.foregroundArguments?.first == "claude"))
        }
        return session
    }

    private func event(_ type: NSEvent.EventType, in session: GhosttyTerminalSession, column: Int, row: Int = 0,
                       flags: NSEvent.ModifierFlags = .command, count: Int = 1, dx: CGFloat = 0) throws -> NSEvent {
        let view = session.focusView
        let window = try XCTUnwrap(view.window)
        let surface = try XCTUnwrap(view as? GhosttySurfaceView)
        let width = view.convertFromBacking(NSSize(width: Double(session.gridWidthInPixels) / Double(session.gridSize.columns), height: 0)).width
        let height = surface.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil).height
        let point = NSPoint(x: dx + 2 + (Double(column) + 0.5) * width, y: view.bounds.height - 2 - (Double(row) + 0.5) * height)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: count, pressure: 1))
    }

    private func click(_ session: GhosttyTerminalSession, column: Int, flags: NSEvent.ModifierFlags = .command) throws {
        let view = session.focusView
        view.mouseMoved(with: try event(.mouseMoved, in: session, column: column, flags: flags))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        view.mouseDown(with: try event(.leftMouseDown, in: session, column: column, flags: flags))
        view.mouseUp(with: try event(.leftMouseUp, in: session, column: column, flags: flags))
        RunLoop.main.run(until: Date().addingTimeInterval(0.10))
    }

    private var packets: String {
        (try? String(contentsOf: directory.appendingPathComponent("packets"), encoding: .utf8)) ?? ""
    }

    private func checkNames(_ session: GhosttyTerminalSession, capture: Bool, names: [(String, Int)] = [("README.md", 4), ("Docs/a.md", 13)]) throws {
        for (name, column) in names {
            let target = directory.appendingPathComponent(name).path
            XCTAssertTrue(FileManager.default.fileExists(atPath: target))
            XCTAssertTrue(session.visibleText().hasPrefix("README.md Docs/a.md"))
            if capture {
                try click(session, column: column, flags: [])
                XCTAssertTrue(packets.contains("\u{1b}[<0;\(column + 1);1M\u{1b}[<0;\(column + 1);1m"), packets.debugDescription)
            }
            recorder.links = []
            let before = packets
            try send(.mouseMoved, session, column: column)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            try send(.leftMouseDown, session, column: column)
            try send(.leftMouseDragged, session, column: column + 1)
            try send(.leftMouseDragged, session, column: column)
            try send(.leftMouseUp, session, column: column)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(recorder.links.map(\.text), [target], name)
            if capture { XCTAssertEqual(String(packets.dropFirst(before.count)), "", name) }
        }
    }

    func testA1Shell() throws { try checkNames(start(), capture: false) }

    func testA2MouseReporting() throws {
        for mode in [1000, 1002, 1003] {
            try checkNames(start(mode), capture: true)
        }
    }

    func testA3AlternateScreen() throws {
        try checkNames(start(1002, alternate: true), capture: true, names: [("README.md", 4)])
    }
}

extension TerminalPathClickTests {
    private func send(_ type: NSEvent.EventType, _ session: GhosttyTerminalSession, column: Int = 4,
                      row: Int = 0, flags: NSEvent.ModifierFlags = .command, count: Int = 1, dx: CGFloat = 0) throws {
        var input = try event(type, in: session, column: column, row: row, flags: flags, count: count, dx: dx)
        let view = session.focusView
        switch type {
        case .leftMouseDown: view.mouseDown(with: input)
        case .leftMouseUp: view.mouseUp(with: input)
        case .leftMouseDragged: view.mouseDragged(with: input)
        case .mouseMoved: view.mouseMoved(with: input)
        case .otherMouseDown, .otherMouseUp:
            let cg = try XCTUnwrap(input.cgEvent)
            cg.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            input = try XCTUnwrap(NSEvent(cgEvent: cg))
            XCTAssertEqual(input.buttonNumber, 2)
            if type == .otherMouseDown { view.otherMouseDown(with: input) } else { view.otherMouseUp(with: input) }
        default: XCTFail("未指定事件入口")
        }
    }

    private func checkGesture(opens: Int, reports: String = "",
                              _ body: (GhosttyTerminalSession, Bool) throws -> Void) throws {
        for capture in [false, true] {
            let session = try start(capture ? 1002 : nil)
            if capture {
                try click(session, column: 4, flags: [])
                XCTAssertTrue(packets.hasSuffix("\u{1b}[<0;5;1M\u{1b}[<0;5;1m"))
            }
            try send(.mouseMoved, session)
            let before = packets
            recorder.links = []
            try body(session, capture)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(recorder.links.map(\.text), Array(repeating: directory.appendingPathComponent("README.md").path, count: opens))
            if capture { XCTAssertEqual(String(packets.dropFirst(before.count)), reports) }
            XCTAssertTrue(session.hasUserInteraction)
        }
    }

    func testB1DistanceBoundary() throws {
        try checkGesture(opens: 0) { s, _ in
            for distance: CGFloat in [4, 10] {
                try send(.leftMouseDown, s)
                try send(.leftMouseDragged, s, dx: distance)
                try send(.leftMouseUp, s, dx: distance)
            }
        }
    }

    func testB2ReturnToOrigin() throws {
        try checkGesture(opens: 1) { s, _ in
            try send(.leftMouseDown, s)
            try send(.leftMouseDragged, s, dx: 12)
            try send(.leftMouseDragged, s)
            try send(.leftMouseUp, s)
        }
    }

    func testB3ReleaseCommandFirst() throws {
        try checkGesture(opens: 1) { s, _ in
            try send(.leftMouseDown, s)
            try send(.leftMouseUp, s, flags: [])
        }
    }

    func testB4TripleClick() throws {
        try checkGesture(opens: 1) { s, _ in
            for count in 1...3 {
                try send(.leftMouseDown, s, count: count)
                try send(.leftMouseUp, s, count: count)
            }
        }
    }

    func testB5PlainSecondClick() throws {
        try checkGesture(opens: 1, reports: "\u{1b}[<0;5;1M\u{1b}[<0;5;1m") { s, _ in
            try send(.leftMouseDown, s)
            try send(.leftMouseUp, s)
            try send(.leftMouseDown, s, flags: [], count: 2)
            try send(.leftMouseUp, s, flags: [], count: 2)
        }
    }

    func testB6CancelThenRestore() throws {
        try checkGesture(opens: 0) { s, _ in
            let window = try XCTUnwrap(s.view.window)
            for cancel in [
                { s.view.isHidden = true; s.view.isHidden = false },
                { s.isVisible = false; s.isVisible = true },
                { window.contentView = nil; window.contentView = s.view }
            ] {
                try send(.leftMouseDown, s)
                cancel()
                try send(.leftMouseDragged, s)
                try send(.leftMouseUp, s)
            }
        }
    }

    func testB6ReleaseAfterWindowRegainsKey() async throws {
        for mode in [nil, 1002] as [Int?] {
            let session = try start(mode)
            let source = try XCTUnwrap(session.focusView.window)
            let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                                 styleMask: [.titled], backing: .buffered, defer: false)
            other.isReleasedWhenClosed = false
            defer { other.close() }
            try await activate(source)
            if mode != nil {
                try click(session, column: 4, flags: [])
                XCTAssertTrue(packets.hasSuffix(pair(4)))
            }
            let before = packets
            try send(.mouseMoved, session)
            try send(.leftMouseDown, session)
            try await activate(other)
            XCTAssertFalse(source.isKeyWindow)
            try await activate(source)
            try send(.leftMouseDragged, session)
            try send(.leftMouseUp, session)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(recorder.links.isEmpty)
            XCTAssertEqual(packets, before)
        }
    }

    func testB6SwitchWorkspaceTabAndBack() async throws {
        for capture in [false, true] {
            try await withWorkspace { manager, id, s, window, shell in
                let source = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.id)
                _ = try manager.openBackgroundTab(in: id, workingDirectory: directory.path, launch: shell).get()
                let other = try XCTUnwrap(manager.selectedWorkspace?.tabs.first { $0.id != source }?.id)
                if capture {
                    run("stty raw -echo; printf '\\033[?1002h\\033[?1006h\\033[2J\\033[HREADME.md\\n'; (exec -a claude /bin/cat) >packets", in: s)
                    waitUntil("擷取滑鼠的程式已就緒") { s.foregroundArguments?.first == "claude" }
                    try click(s, column: 4, flags: [])
                    XCTAssertTrue(packets.hasSuffix(pair(4)))
                }
                let before = packets
                try send(.mouseMoved, s)
                try send(.leftMouseDown, s)
                manager.selectTab(other, in: id)
                window.contentView?.layoutSubtreeIfNeeded()
                XCTAssertFalse(s.isVisible)
                manager.selectTab(source, in: id)
                window.contentView?.layoutSubtreeIfNeeded()
                XCTAssertTrue(s.isVisible)
                try send(.leftMouseDragged, s, dx: 1)
                try send(.leftMouseUp, s)
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertNil(manager.selectedWorkspace?.selectedTab?.filePane)
                XCTAssertEqual(packets, before)
            }
        }
    }

    func testB7LostRelease() throws {
        try checkGesture(opens: 0, reports: "\u{1b}[<0;5;1M\u{1b}[<0;5;1m") { s, _ in
            try send(.leftMouseDown, s)
            try send(.leftMouseDown, s, flags: [])
            try send(.leftMouseUp, s, flags: [])
        }
    }

    private func selection(in s: GhosttyTerminalSession) throws -> String? {
        let v = try XCTUnwrap(s.focusView as? GhosttySurfaceView)
        let board = NSPasteboard.withUniqueName()
        defer { v.standardPasteboardOverride = nil; board.releaseGlobally() }
        board.clearContents()
        v.standardPasteboardOverride = board
        v.copy(nil)
        return board.string(forType: .string)
    }

    private func drag(_ session: GhosttyTerminalSession, from: Int, to: Int, flags: NSEvent.ModifierFlags) throws {
        try send(.mouseMoved, session, column: from, flags: flags)
        try send(.leftMouseDown, session, column: from, flags: flags)
        try send(.leftMouseDragged, session, column: to, flags: flags)
        try send(.leftMouseUp, session, column: to, flags: flags)
    }

    func testB8SelectionAndNextDrag() throws {
        for capture in [false, true] {
            let s = try start(capture ? 1002 : nil)
            try drag(s, from: 0, to: 6, flags: capture ? .shift : [])
            let initial = try XCTUnwrap(selection(in: s))
            XCTAssertFalse(initial.isEmpty)
            recorder.links = []
            try click(s, column: 4)
            XCTAssertEqual(recorder.links.map(\.text), [directory.appendingPathComponent("README.md").path])
            XCTAssertEqual(try selection(in: s), initial)
            let count = packets.count
            try drag(s, from: 10, to: 14, flags: [])
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if capture {
                XCTAssertEqual(String(packets.dropFirst(count)), "\u{1b}[<0;11;1M\u{1b}[<32;15;1M\u{1b}[<0;15;1m")
            } else { XCTAssertEqual(try selection(in: s), "Docs") }
        }
    }

    func testB9MarkedText() throws {
        for capture in [false, true] {
            let s = try start(capture ? 1002 : nil)
            let view = try XCTUnwrap(s.focusView as? GhosttySurfaceView)
            let range = NSRange(location: NSNotFound, length: 0)
            view.setMarkedText("組", selectedRange: NSRange(location: 1, length: 0), replacementRange: range)
            try click(s, column: 4)
            XCTAssertTrue(view.hasMarkedText())
            view.insertText("組字", replacementRange: range)
            XCTAssertFalse(view.hasMarkedText())
            waitUntil("組字送到前景") { capture ? self.packets.contains("組字") : s.visibleText().contains("組字") }
        }
    }

    func testB10MiddleDuringOwnedClick() throws {
        try checkGesture(opens: 1, reports: "\u{1b}[<1;5;1M\u{1b}[<1;5;1m") { s, _ in
            try send(.leftMouseDown, s)
            try send(.otherMouseDown, s)
            try send(.otherMouseUp, s)
            try send(.leftMouseUp, s)
        }
    }

    func testB11MiddleAlreadyPressed() throws {
        try checkGesture(opens: 0, reports: "\u{1b}[<1;5;1M\u{1b}[<0;5;1M\u{1b}[<0;5;1m\u{1b}[<1;5;1m") { s, _ in
            let surface = try XCTUnwrap(s.focusView as? GhosttySurfaceView)
            // 直接派送 NSEvent 不會改動系統的實體按鍵狀態。
            surface.pressedMouseButtons = { 1 << 2 }
            try send(.otherMouseDown, s)
            try send(.leftMouseDown, s)
            try send(.leftMouseUp, s)
            try send(.otherMouseUp, s)
        }
    }

    func testB12ReleaseAfterClosing() throws {
        try checkGesture(opens: 0) { s, _ in
            let up = try event(.leftMouseUp, in: s, column: 4)
            try send(.leftMouseDown, s)
            s.close()
            s.focusView.mouseUp(with: up)
        }
    }

    func testB13UnregisteredSource() throws {
        let manager = WorkspaceManager(document: WorkspaceDocument(), sessions: TerminalSessionManager(engine: engine),
                                       autosaver: nil, locateConversation: { _ in nil })
        for mode in [nil, 1002] as [Int?] {
            let s = try start(mode)
            s.delegate = manager
            s.linkOpener = TerminalLinkOpener(open: { _ in XCTFail() }, confirm: { _, _, _ in XCTFail() },
                                              block: { _, _ in XCTFail() })
            try click(s, column: 4)
            XCTAssertNil(manager.selectedWorkspace)
        }
    }
}

private final class QueryTrace: @unchecked Sendable {
    let released = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var events: [String] = []
    func record(_ value: String) { lock.withLock { events.append(value) } }
    var snapshot: [String] { lock.withLock { events } }

    func block(_ sample: TerminalPathSample) -> String? {
        record(Thread.isMainThread ? "主執行緒" : "查詢")
        _ = released.wait(timeout: .now() + 5)
        defer { finished.signal() }
        return sample.resolve()
    }

    func release() {
        record("放行")
        released.signal()
    }
}

extension TerminalPathClickTests {
    private func busyQuery(_ scenario: Int) throws {
        let first = try start(1002)
        let other = try start(1002, program: "(exec -a claude /bin/cat) >otherPackets")
        let surface = try XCTUnwrap(first.focusView as? GhosttySurfaceView)
        let second = try XCTUnwrap(other.focusView as? GhosttySurfaceView)
        let trace = QueryTrace()
        defer { trace.release() }
        surface.pathQuery.timeout = .milliseconds(5)
        surface.pathQuery.resolve = trace.block
        second.pathQuery.resolve = { sample in trace.record("第二個查詢"); return sample.resolve() }
        // 即使等待端未實作期限，獨立執行緒仍會放行，使測試可回報實際事件順序。
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { trace.release() }
        try send(.mouseMoved, first)
        try send(.leftMouseDown, first)
        trace.record("按下返回")
        try send(.leftMouseUp, first)
        waitUntil("逾時的點擊照送") { self.packets.contains("\u{1b}[<0;5;1M\u{1b}[<0;5;1m") }
        if scenario == 2 {
            try click(other, column: 4)
            first.close()
            XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("otherPackets"), encoding: .utf8), pair(4))
            let replacement = try start(1002, program: "(exec -a claude /bin/cat) >replacementPackets")
            let view = try XCTUnwrap(replacement.focusView as? GhosttySurfaceView)
            view.pathQuery.resolve = second.pathQuery.resolve
            try click(replacement, column: 4)
            XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("replacementPackets"), encoding: .utf8), pair(4))
        }
        XCTAssertEqual(trace.snapshot, ["查詢", "按下返回"])
        let released = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { trace.release(); released.signal() }
        XCTAssertEqual(released.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(trace.finished.wait(timeout: .now() + 2), .success)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(recorder.links.isEmpty)
        if scenario == 3 {
            try click(other, column: 4)
            XCTAssertEqual(recorder.links.map(\.text), [directory.appendingPathComponent("README.md").path])
        }
    }

    func testG1Timeout() throws { try busyQuery(1) }
    func testG2GlobalSlotSurvivesClose() throws { try busyQuery(2) }
    func testG3LateResultDiscarded() throws { try busyQuery(3) }

    func testG4LongDeadline() throws {
        let session = try start()
        let view = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        let trace = QueryTrace()
        view.pathQuery.timeout = .seconds(1)
        view.pathQuery.resolve = { sample in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { trace.release() }
            return trace.block(sample)
        }
        try click(session, column: 4)
        XCTAssertEqual(trace.snapshot, ["查詢", "放行"])
        XCTAssertEqual(recorder.links.map(\.text), [directory.appendingPathComponent("README.md").path])
    }

    func testG5DefaultDeadline() throws {
        let session = try start()
        let view = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        var deadlines: [DispatchTimeInterval] = []
        view.pathQuery.wait = { semaphore, start, interval in
            deadlines.append(interval)
            return semaphore.wait(timeout: start + interval)
        }
        try click(session, column: 4)
        XCTAssertEqual(deadlines, [.milliseconds(100)])
    }

    func testG6CandidateLimitOnWorker() throws {
        let session = try start()
        let surface = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        let trace = QueryTrace()
        surface.pathQuery.resolve = { _ in
            let texts = [String(repeating: "(", count: 80) + "x" + String(repeating: ")", count: 80),
                         "x" + String(repeating: ".", count: 80), "看README.md的說明"]
            for (index, offset) in [80, 0, 1].enumerated() {
                var names: [String] = []
                _ = TerminalPathName.find(in: texts[index], offset: offset) { name in
                    names.append(name)
                    if Thread.isMainThread { trace.record("主執行緒") }
                    return nil
                }
                trace.record("\(names.count)/\(Set(names).count)")
            }
            return nil
        }
        try click(session, column: 4)
        XCTAssertEqual(trace.snapshot, ["32/32", "32/32", "2/2"])
    }
}

extension TerminalPathClickTests {
    private func withWorkspace(_ body: (WorkspaceManager, WorkspaceID, GhosttyTerminalSession, NSWindow, SessionLaunch) async throws -> Void) async throws {
        let storage = TerminalSessionManager(engine: GhosttyTerminalEngine(configSource: .files([directory.appendingPathComponent("ghostty.conf").path])))
        defer { storage.shutdown() }
        let manager = WorkspaceManager(document: WorkspaceDocument(), sessions: storage, autosaver: nil,
                                       locateConversation: { _ in nil })
        let issues = makeIssueListDoubles()
        let controller = MainWindowController(manager: manager,
            agentSources: AgentSources(usage: AgentUsageHomeFixture.empty, activity: AgentActivitySource(home: directory)),
            logRoot: TestCheckLogs.root, gitLab: issues.gitLab, gitHub: issues.gitHub,
            scopeResolver: issues.scopeResolver, frameAutosaveName: "")
        let window = try XCTUnwrap(controller.window)
        window.setFrameAutosaveName("")
        defer { window.close() }
        let shell = SessionLaunch(command: "/bin/zsh -f", environment: ["HOME": directory.path, "ZDOTDIR": directory.path])
        let id = try manager.createWorkspace(name: "檔名", workingDirectory: directory.path,
                                              linkToProject: false, firstLaunch: shell)
        let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
        let session = try XCTUnwrap(tab.paneSessions[tab.activePaneID].flatMap(manager.liveSession) as? GhosttyTerminalSession)
        show("README.md", in: session)
        try await body(manager, id, session, window, shell)
        withExtendedLifetime(controller) {}
    }

    private func show(_ text: String, in s: GhosttyTerminalSession) {
        run("printf '\\033[2J\\033[H%s\\n' '\(text)'", in: s)
        waitUntil("畫面顯示指定文字") { s.visibleText().hasPrefix(text) && s.isAtShellPrompt }
    }

    private func waitForWorkspace(_ description: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), description, line: line)
    }

    private func activate(_ window: NSWindow) async throws {
        NSApp.unhide(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let deadline = ContinuousClock.now + .seconds(5)
        while !(NSApp.isActive && window.isKeyWindow), .now < deadline {
            if NSApp.isActive { window.makeKey() }
            try await Task.sleep(for: .milliseconds(30))
        }
        guard NSApp.isActive && window.isKeyWindow else {
            throw NSError(domain: "TerminalPathClickTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "測試宿主無法進入前景。active=\(NSApp.isActive) key=\(window.isKeyWindow) hidden=\(NSApp.isHidden) visible=\(window.isVisible)",
            ])
        }
    }

    private func checkFocus(fromFile: Bool) async throws {
        try await withWorkspace { manager, id, s, window, shell in
            let tab = try XCTUnwrap(manager.selectedWorkspace?.selectedTab)
            let pane = tab.activePaneID
            let sibling = try XCTUnwrap(manager.split(pane, placement: .right, in: id, launch: shell))
            let other = try XCTUnwrap(manager.liveSession(sibling))
            try await activate(window)
            if fromFile {
                let otherPath = directory.appendingPathComponent("Docs/a.md").path
                manager.openFilePaneLink(.init(text: otherPath, source: .detected), in: tab.id) { _ in XCTFail() }
                try await waitForWorkspace("先開另一份檔案") { manager.selectedWorkspace?.selectedTab?.filePane?.path == otherPath }
                let area = try XCTUnwrap(s.view.superview as? TerminalAreaView)
                let text = try XCTUnwrap(area.filePaneView?.text)
                XCTAssertTrue(window.makeFirstResponder(text))
                XCTAssertTrue(window.firstResponder === text)
            } else {
                XCTAssertTrue(window.makeFirstResponder(other.focusView))
                XCTAssertTrue(window.firstResponder === other.focusView)
            }
            window.contentView?.layoutSubtreeIfNeeded()
            for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                window.sendEvent(try event(type, in: s, column: 4))
            }
            try await waitForWorkspace("點到的檔案開在同一個 Tab") {
                manager.selectedWorkspace?.selectedTab?.filePane?.path == self.directory.appendingPathComponent("README.md").path
            }
            XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.id, tab.id)
            XCTAssertEqual(manager.selectedWorkspace?.selectedTab?.activePaneID, pane)
            XCTAssertTrue(window.firstResponder === s.focusView)
        }
    }

    func testA6FocusFromOtherTerminal() async throws { try await checkFocus(fromFile: false) }
    func testA7FocusFromFilePane() async throws { try await checkFocus(fromFile: true) }

    func testA8FileTypes() async throws {
        try await withWorkspace { manager, _, s, _, _ in
            try "#!/bin/sh\nexit 0".write(to: directory.appendingPathComponent("script"), atomically: true, encoding: .utf8)
            XCTAssertEqual(chmod(directory.appendingPathComponent("script").path, 0o700), 0)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 4, bitsPerPixel: 32))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("picture.png"))
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: directory.appendingPathComponent("program"))
            var opened: [String] = []
            var denied: [String] = []
            s.linkOpener = TerminalLinkOpener(open: { opened.append($0.path) }, confirm: { _, _, _ in XCTFail() },
                                              block: { _, path in denied.append(path) })
            for name in ["README.md", "script", "picture.png", "program"] {
                show(name, in: s)
                try click(s, column: 2)
                let path = directory.appendingPathComponent(name).path
                try await waitForWorkspace("開啟或擋下 " + name) {
                    switch name {
                    case "picture.png": opened == [path]
                    case "program": denied == [path]
                    default: manager.selectedWorkspace?.selectedTab?.filePane?.path == path
                    }
                }
            }
            XCTAssertEqual(opened.count, 1)
            XCTAssertEqual(denied.count, 1)
        }
    }

    func testA4Scrollback() throws {
        let s = try start()
        run("printf '\\033[3J\\033[2J\\033[HREADME.md\\n'; for i in {1..80}; do echo filler; done; echo finished", in: s)
        waitForLine(in: s, description: "檔名已捲出畫面") { $0 == "finished" }
        let view = try XCTUnwrap(s.focusView as? GhosttySurfaceView)
        view.performBindingAction("scroll_to_top")
        waitUntil("捲回檔名") { s.visibleText().split(separator: "\n").contains("README.md") }
        let row = try XCTUnwrap(s.visibleText().components(separatedBy: "\n").firstIndex(of: "README.md"))
        try send(.leftMouseDown, s, row: row)
        try send(.leftMouseUp, s, row: row)
        XCTAssertEqual(recorder.links.map(\.text), [directory.appendingPathComponent("README.md").path])
    }

    func testA5ThreeWrappedRows() throws {
        let s = try start()
        let width = s.gridSize.columns
        let name = String(repeating: "a", count: width) + "/" + String(repeating: "b", count: width) + ".md"
        let target = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "測試".write(to: target, atomically: true, encoding: .utf8)
        show(name, in: s)
        for row in 0...2 {
            recorder.links = []
            try send(.leftMouseDown, s, column: 1, row: row)
            try send(.leftMouseUp, s, column: 1, row: row)
            XCTAssertEqual(recorder.links.map(\.text), [target.path])
        }
    }

    func testF3LaunchedSSH() async throws {
        try await withWorkspace { manager, workspace, s, _, _ in
            let pane = try XCTUnwrap(manager.selectedWorkspace?.selectedTab?.activePaneID)
            let sid = try XCTUnwrap(manager.sessionID(for: pane, in: workspace))
            manager.markLaunched(sid, connection: nil, command: .init(arguments: ["example.test"]))
            s.linkOpener = TerminalLinkOpener(open: { _ in XCTFail() }, confirm: { _, _, _ in XCTFail() }, block: { _, _ in XCTFail() })
            XCTAssertTrue(s.isAtShellPrompt)
            try click(s, column: 4)
            XCTAssertNil(manager.selectedWorkspace?.selectedTab?.filePane)
        }
    }

    func testF4SSHBeforeRelease() async throws {
        try await withWorkspace { manager, _, s, _, _ in
            s.linkOpener = TerminalLinkOpener(open: { _ in XCTFail() }, confirm: { _, _, _ in XCTFail() }, block: { _, _ in XCTFail() })
            try send(.leftMouseDown, s)
            XCTAssertEqual(mkfifo(directory.appendingPathComponent("example.test").path, 0o600), 0)
            run("(exec -a ssh /bin/cat example.test)", in: s)
            waitUntil("互動式 SSH 替身已在前景") { s.sshCommand != nil }
            try send(.leftMouseUp, s)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertNil(manager.selectedWorkspace?.selectedTab?.filePane)
        }
    }
}

extension TerminalPathClickTests {
    private var modes: [Int?] { [nil, 1000, 1002, 1003] }

    private func reportedClick(_ s: GhosttyTerminalSession, column: Int, flags: NSEvent.ModifierFlags,
                               mode: Int?, expected: String, open: [TerminalLink] = []) throws {
        if mode != nil {
            try click(s, column: column, flags: [])
            XCTAssertTrue(packets.contains("\u{1b}[<0;\(column + 1);1M\u{1b}[<0;\(column + 1);1m"))
        }
        try send(.mouseMoved, s, column: column, flags: flags)
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        let count = packets.count
        recorder.links = []
        try send(.leftMouseDown, s, column: column, flags: flags)
        try send(.leftMouseUp, s, column: column, flags: flags)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(recorder.links, open)
        if mode != nil { XCTAssertEqual(String(packets.dropFirst(count)), expected) }
        else { XCTAssertNil(try selection(in: s)) }
    }

    private func pair(_ column: Int, code: Int = 0) -> String {
        "\u{1b}[<\(code);\(column + 1);1M\u{1b}[<\(code);\(column + 1);1m"
    }

    func testC1Misses() throws {
        for mode in modes {
            let s = try start(mode, line: "missing.md plain    Docs")
            for col in [3, 12, 17, 22] {
                try reportedClick(s, column: col, flags: .command, mode: mode, expected: pair(col))
            }
        }
    }

    func testC2URLs() throws {
        for mode in modes {
            for url in ["https://example.test", "https://example.test/?f=README.md"] {
                let s = try start(mode, line: url)
                let col = url.count - 2
                try reportedClick(s, column: col, flags: .command, mode: mode, expected: pair(col),
                                  open: mode == nil ? [.init(text: url, source: .detected)] : [])
            }
        }
    }

    private func linkedSession(_ target: String) throws -> GhosttyTerminalSession {
        try start(line: "README.md", display: "\\033]8;;\(target)\\033\\\\README.md\\033]8;;\\033\\\\")
    }

    func testC3OSC8Targets() throws {
        let file = directory.appendingPathComponent("Docs/README.md")
        try "另一份".write(to: file, atomically: true, encoding: .utf8)
        for target in ["https://example.test/osc", file.absoluteString] {
            let s = try linkedSession(target)
            try reportedClick(s, column: 3, flags: .command, mode: nil, expected: "",
                              open: [.init(text: target, source: .osc8)])
        }
    }

    func testC4ModifiedClicks() throws {
        for mode in modes {
            for (flags, code): (NSEvent.ModifierFlags, Int) in [([], 0), ([.command, .shift], 4),
                ([.command, .option], 8), ([.command, .control], 16)] {
                let s = try start(mode)
                try reportedClick(s, column: 4, flags: flags, mode: mode,
                                  expected: flags.contains(.shift) ? "" : pair(4, code: code))
            }
        }
    }

    func testC5DragFromText() throws {
        for mode in modes {
            let s = try start(mode, line: "plain text README.md")
            if mode != nil {
                try click(s, column: 0, flags: [])
                XCTAssertTrue(packets.hasSuffix(pair(0)))
            }
            try send(.mouseMoved, s, column: 0)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let count = packets.count
            try drag(s, from: 0, to: 5, flags: .command)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertTrue(recorder.links.isEmpty)
            if let mode {
                let movement = mode == 1000 ? "" : "\u{1b}[<32;6;1M"
                XCTAssertEqual(String(packets.dropFirst(count)), "\u{1b}[<0;1;1M" + movement + "\u{1b}[<0;6;1m")
            } else { XCTAssertEqual(try selection(in: s), "plain") }
        }
    }

    func testC6TripleSelectOutput() throws {
        let s = try start(line: "prompt", display: "\\033]133;A\\aprompt\\033]133;B\\a command\\n\\033]133;C\\afirst plain\\nsecond plain\\n\\033]133;D;0\\a")
        try send(.mouseMoved, s, column: 3, row: 1)
        for count in 1...3 {
            try send(.leftMouseDown, s, column: 3, row: 1, count: count)
            try send(.leftMouseUp, s, column: 3, row: 1, count: count)
        }
        XCTAssertEqual(try selection(in: s), "first plain\nsecond plain")
        XCTAssertTrue(recorder.links.isEmpty)
    }

    func testC7IndependentSurfaces() throws {
        let linked = try linkedSession("https://example.test/osc")
        let plain = try start()
        try send(.mouseMoved, linked, column: 3)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try click(plain, column: 3)
        XCTAssertEqual(recorder.links, [.init(text: directory.appendingPathComponent("README.md").path, source: .detected)])
    }

    func testC8WithoutHoverReport() throws {
        let s = try linkedSession("https://example.test/osc")
        try send(.leftMouseDown, s)
        try send(.leftMouseUp, s)
        XCTAssertEqual(recorder.links, [.init(text: directory.appendingPathComponent("README.md").path, source: .detected)])
    }
}

extension TerminalPathClickTests {
    private func file(in folder: String, text: String) throws -> URL {
        let parent = directory.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let url = parent.appendingPathComponent("README.md")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func changeDirectory(_ relative: String, session: GhosttyTerminalSession) {
        run("cd '\(relative)'; printf '\\033[2J\\033[HREADME.md\\n'", in: session)
        waitUntil("cd 結束") {
            session.foregroundProcessID.flatMap { ProcessDetails.workingDirectory(pid: $0) }
                .map { URL(fileURLWithPath: $0).standardizedFileURL.path } == self.directory.appendingPathComponent(relative).standardizedFileURL.path &&
                session.visibleText().hasPrefix("README.md") && session.isAtShellPrompt
        }
    }

    func testE1ImmediateCD() throws {
        let target = try file(in: "next", text: "新目錄")
        let s = try start()
        changeDirectory("next", session: s)
        try send(.leftMouseDown, s)
        try send(.leftMouseUp, s)
        XCTAssertEqual(recorder.links.map(\.text), [target.path])
    }

    func testE2ForegroundWins() throws {
        let target = try file(in: "foreground", text: "新目錄")
        let s = try start()
        run("printf '\\033]7;file://localhost\(directory.path)\\a'", in: s)
        waitUntil("已記錄初始目錄") { s.workingDirectory == self.directory.path }
        changeDirectory("foreground", session: s)
        XCTAssertEqual(s.workingDirectory, directory.path)
        try click(s, column: 4)
        XCTAssertEqual(recorder.links.map(\.text), [target.path])
    }

    private func git(_ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + args
        process.environment = ["HOME": directory.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"]
        try process.run()
        waitUntil("Git 完成") { !process.isRunning }
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testE3NoFallbackDirectory() throws {
        try git(["init", "-q"])
        let s = try start()
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("empty"), withIntermediateDirectories: true)
        run("printf '\\033]7;file://localhost\(directory.path)\\a'", in: s)
        waitUntil("已記錄專案目錄") { s.workingDirectory == self.directory.path }
        changeDirectory("empty", session: s)
        try click(s, column: 4)
        XCTAssertTrue(recorder.links.isEmpty)
        let captured = try start(1002, display: "\\033]7;file://localhost\(directory.path)\\aREADME.md Docs/a.md",
                                 program: "(cd empty; exec -a claude /bin/cat) >packets")
        XCTAssertEqual(captured.workingDirectory, directory.path)
        try reportedClick(captured, column: 4, flags: .command, mode: 1002, expected: pair(4))
    }

    func testE4SeparateWorktrees() throws {
        try git(["init", "-q"])
        try git(["add", "README.md"])
        try git(["-c", "user.name=Test", "-c", "user.email=test@example.test", "commit", "-qm", "fixture"])
        try git(["worktree", "add", "--detach", "second", "HEAD"])
        let other = try file(in: "second", text: "第二份")
        let first = try start()
        let second = try start()
        changeDirectory("second", session: second)
        try click(first, column: 4)
        try click(second, column: 4)
        XCTAssertEqual(recorder.links.map(\.text), [directory.appendingPathComponent("README.md").path, other.path])
    }

    func testE5AttachDirectory() throws {
        let target = try file(in: "attach-dir", text: "attach")
        _ = try file(in: "worker-dir", text: "worker")
        let s = try start(1002, program: "(cd worker-dir; exec -a claude /bin/sleep 30) & echo $! >worker.pid; (cd attach-dir; exec -a claude /usr/bin/tee attach fake-id) >packets",
                          ready: { $0.foregroundArguments == ["claude", "attach", "fake-id"] })
        let pidText = try String(contentsOf: directory.appendingPathComponent("worker.pid"), encoding: .utf8)
        let pid = try XCTUnwrap(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))
        let cwd = try XCTUnwrap(ProcessDetails.workingDirectory(pid: pid))
        XCTAssertEqual(URL(fileURLWithPath: cwd).standardizedFileURL.path, directory.appendingPathComponent("worker-dir").path)
        XCTAssertNotEqual(s.foregroundProcessID, pid)
        try click(s, column: 4)
        XCTAssertEqual(recorder.links.map(\.text), [target.path])
    }

    func testE6AllowedArguments() {
        for argv in [["-zsh"], ["/bin/zsh", "-l"], ["claude"], ["claude", "attach", "id"],
                     ["node", "/test/node_modules/@anthropic-ai/claude-code/cli.js"]] {
            XCTAssertTrue(TerminalPathSample.accepts(argv), argv[0])
        }
    }

    func testE7OtherArguments() {
        for argv in [["zsh", "-lic", "true"], ["fish", "-C", "true"], ["node", "--require", "preload.js", "/test/cli.js"],
                     ["bun", "run", "/test/cli.js"]] {
            XCTAssertFalse(TerminalPathSample.accepts(argv), argv[0])
        }
    }

    func testF1OtherForegroundPrograms() throws {
        for argv in [["ssh", "example.test"], ["ssh", "example.test", "command"], ["docker"], ["tmux"], ["less"]] {
            let s = try start(1002, program: "(exec -a \(argv[0]) /usr/bin/tee \(argv.dropFirst().joined(separator: " "))) >packets",
                              ready: { $0.foregroundArguments == argv })
            for col in [4, 13] {
                try reportedClick(s, column: col, flags: .command, mode: 1002, expected: pair(col))
            }
        }
    }


    func testF1GhosttyPathsWithoutMouseReporting() throws {
        for argv in [["ssh", "example.test"], ["ssh", "example.test", "command"], ["docker"], ["tmux"], ["less"]] {
            let program = "(exec -a \(argv[0]) /usr/bin/tee \(argv.dropFirst().joined(separator: " "))) >packets"
            let s = try start(program: program, ready: { $0.foregroundArguments == argv })
            try reportedClick(s, column: 4, flags: .command, mode: nil, expected: "")
            try reportedClick(s, column: 13, flags: .command, mode: nil, expected: "",
                              open: [.init(text: directory.appendingPathComponent("Docs/a.md").path, source: .detected)])
        }
    }

    func testF2GhosttyPathsDuringPipeline() throws {
        let s = try start(program: "/usr/bin/true | /bin/sleep 2", ready: {
            guard let pid = $0.foregroundProcessID else { return false }
            return $0.foregroundArguments == nil && kill(-pid, 0) == 0
        })
        try reportedClick(s, column: 4, flags: .command, mode: nil, expected: "")
        try reportedClick(s, column: 13, flags: .command, mode: nil, expected: "",
                          open: [.init(text: directory.appendingPathComponent("Docs/a.md").path, source: .detected)])
    }

    func testF2VanishedPipelineLeader() throws {
        let s = try start(1002, program: "/usr/bin/true | /bin/sleep 2; /bin/cat >packets", ready: {
            guard let pid = $0.foregroundProcessID else { return false }
            return $0.foregroundArguments == nil && kill(-pid, 0) == 0
        })
        for col in [4, 13] { try click(s, column: col) }
        waitUntil("管線結束後讀出兩次完整點擊") { self.packets == self.pair(4) + self.pair(13) }
        XCTAssertTrue(recorder.links.isEmpty)
    }
}

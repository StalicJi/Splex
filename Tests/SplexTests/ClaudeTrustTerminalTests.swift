import AppKit
import XCTest
@testable import Splex

@MainActor
final class ClaudeTrustTerminalTests: XCTestCase {
    func testRealTerminalSendsOnlyDownAndReturnWithTerminalModesEnabled() throws {
        for visible in [true, false] {
            try withTerminal { terminal in
                terminal.session.isVisible = visible
                terminal.session.view.isHidden = !visible
                let start = ClaudeTrustAutomation.now()
                XCTAssertEqual(ClaudeTrustPrompt.selection(in: terminal.session.activeScreenText(), target: terminal.target), .no)
                let elapsed = (ClaudeTrustAutomation.now() - start) * 1000
                let sample = XCTAttachment(string: String(format: "讀取與辨識畫面（可見 %@）%.3f ms", String(visible), elapsed))
                sample.name = "Claude 信任提示耗時"
                sample.lifetime = .keepAlways
                add(sample)
                print(String(format: "CLAUDE_TRUST_SCREEN_MS visible=%@ %.3f", String(visible), elapsed))

                let check = terminal.makeAttempt()
                terminal.advance(5, check: check)
                try terminal.wait { terminal.session.activeScreenText().contains("❯ Yes, I trust this folder") }
                terminal.advance(5, check: check)
                XCTAssertEqual(terminal.stop, .confirmed)
                try terminal.wait { terminal.received == Data([27, 91, 66, 13]) }
                // 測試程式在讀到 Return 後繼續收資料，以免把多餘的位元組漏掉。
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertEqual(terminal.received, Data([27, 91, 66, 13]))
                XCTAssertFalse(terminal.session.hasUserInteraction)
            }
        }
    }

    func testScrolledViewportDoesNotSupplyTheTrustPrompt() throws {
        try withTerminal { terminal in
            try Data().write(to: terminal.root.appendingPathComponent("scroll"))
            try terminal.wait { terminal.session.activeScreenText().contains("ACTIVE-SCREEN") }
            terminal.surface.performBindingAction("scroll_to_top")
            try terminal.wait { terminal.session.visibleText().contains("Trust this folder?") }
            XCTAssertFalse(terminal.session.activeScreenText().contains("Trust this folder?"))
            terminal.advance(10, check: terminal.makeAttempt())
            XCTAssertNil(terminal.stop)
            XCTAssertTrue(terminal.received.isEmpty)
            XCTAssertTrue(terminal.session.visibleText().contains("Trust this folder?"))
        }
    }

    func testGhosttyBindingsStopBeforeAnyInputReachesThePTY() throws {
        for (binding, selectYes) in [("down", false), ("enter", true)] {
            try withTerminal(binding: "keybind = \(binding)=text:binding-fired", selectYes: selectYes) { terminal in
                terminal.advance(10, check: terminal.makeAttempt())
                XCTAssertEqual(terminal.stop, .binding)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertTrue(terminal.received.isEmpty)
                XCTAssertFalse(terminal.session.hasUserInteraction)
            }
        }
    }

    func testUserEventsSetOnlyTheNewInteractionFlagWhenAppropriate() throws {
        for event in ["key", "paste", "drop", "insert", "left", "right", "scroll"] {
            try withTerminal { terminal in
                let surface = terminal.surface
                let window = terminal.window
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                board.setString("fixture", forType: .string)
                surface.standardPasteboardOverride = board
                var callbacks = 0
                surface.onUserInput = { callbacks += 1 }
                XCTAssertFalse(terminal.session.hasUserInteraction)
                let point = surface.convert(NSPoint(x: 20, y: 20), to: nil)
                switch event {
                case "key":
                    let key = try XCTUnwrap(NSEvent.keyEvent(
                        with: .keyDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
                    surface.keyDown(with: key)
                case "paste": surface.paste(nil)
                case "drop": XCTAssertTrue(surface.insertDroppedContent(from: board))
                case "insert": surface.insertText("字", replacementRange: NSRange(location: NSNotFound, length: 0))
                case "scroll":
                    let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                                   wheel1: 1, wheel2: 0, wheel3: 0))
                    surface.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cg)))
                default:
                    let type: NSEvent.EventType = event == "left" ? .leftMouseDown : .rightMouseDown
                    let mouse = try XCTUnwrap(NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                    if type == .leftMouseDown { surface.mouseDown(with: mouse) } else { surface.rightMouseDown(with: mouse) }
                }
                XCTAssertTrue(terminal.session.hasUserInteraction, event)
                XCTAssertEqual(callbacks, ["key", "paste", "drop"].contains(event) ? 1 : 0, event)
            }
        }
    }

    func testUserMenuActionsMarkInteractionWithoutReportingInput() throws {
        let actions: [(String, @MainActor (TrustPTYFixture) -> Void)] = [
            ("拷貝", { $0.surface.copy(nil) }),
            ("全選", { $0.surface.selectAll(nil) }),
            ("清除畫面", { $0.surface.clearScreen(nil) }),
            ("上一個提示列", { $0.session.perform(.previousPrompt) }),
            ("下一個提示列", { $0.session.perform(.nextPrompt) }),
            ("尋找", { ($0.session.view as? GhosttyTerminalContainerView)?.startSearch(nil) }),
            ("尋找選取範圍", { ($0.session.view as? GhosttyTerminalContainerView)?.searchSelection(nil) }),
            ("開啟連結", { $0.session.perform(.openLink(.init(open: {}))) }),
        ]
        for (name, action) in actions {
            try withTerminal { terminal in
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                terminal.surface.standardPasteboardOverride = board
                var callbacks = 0
                terminal.surface.onUserInput = { callbacks += 1 }
                _ = terminal.session.visibleText()
                _ = terminal.session.activeScreenText()
                XCTAssertFalse(terminal.session.hasUserInteraction)
                action(terminal)
                XCTAssertTrue(terminal.session.hasUserInteraction, name)
                XCTAssertEqual(callbacks, 0, name)
                terminal.advance(5, check: terminal.makeAttempt())
                XCTAssertEqual(terminal.stop, .userInput, name)
                XCTAssertTrue(terminal.received.isEmpty, name)
            }
        }
    }

    private func withTerminal(
        binding: String? = nil, selectYes: Bool = false, _ body: (TrustPTYFixture) throws -> Void
    ) throws {
        let terminal = try TrustPTYFixture(binding: binding, selectYes: selectYes)
        defer { terminal.close() }
        try terminal.wait {
            FileManager.default.fileExists(atPath: terminal.root.appendingPathComponent("ready").path)
                && terminal.session.activeScreenText().contains("enter to confirm · esc to cancel")
        }
        let fixturePID = try String(contentsOf: terminal.root.appendingPathComponent("ready"), encoding: .utf8)
        XCTAssertEqual(terminal.session.foregroundProcessID, Int32(fixturePID))
        XCTAssertEqual(terminal.session.codingAgent, .claude)
        try body(terminal)
    }
}

@MainActor
private final class TrustPTYFixture {
    private let fixture: TrustFolderFixture
    private let engine: GhosttyTerminalEngine
    let session: GhosttyTerminalSession
    let window: NSWindow
    let surface: GhosttySurfaceView
    let target: ClaudeTrustTarget
    var now = 0.0
    var stop: ClaudeTrustAttempt.Stop?

    var root: URL { fixture.root }
    var received: Data { (try? Data(contentsOf: root.appendingPathComponent("received"))) ?? Data() }

    init(binding: String?, selectYes: Bool) throws {
        fixture = try TrustFolderFixture()
        let root = fixture.root
        target = try XCTUnwrap(ClaudeTrustTarget.resolve(directory: root.path, home: root.deletingLastPathComponent().path))
        let script = root.appendingPathComponent("replay.py")
        try Self.replay.write(to: script, atomically: true, encoding: .utf8)
        let launcher = root.appendingPathComponent("launcher.sh")
        try #"exec -a claude "$SPLEX_TEST_PYTHON" -I "$SPLEX_TEST_REPLAY""#
            .write(to: launcher, atomically: true, encoding: .utf8)
        let config = root.appendingPathComponent("ghostty")
        try ("shell-integration = none\n" + (binding ?? "")).write(to: config, atomically: true, encoding: .utf8)
        let engine = GhosttyTerminalEngine(configSource: .files([config.path]))
        self.engine = engine
        let session = try engine.makeGhosttySession(configuration: .init(
            workingDirectory: root.path,
            command: #"/bin/zsh -f -ic '/bin/bash --noprofile --norc "$SPLEX_TEST_LAUNCHER"; :'"#,
            environment: [
                "HOME": root.path, "ZDOTDIR": root.path, "SHELL": "/bin/zsh",
                "SPLEX_TEST_LAUNCHER": launcher.path, "SPLEX_TEST_REPLAY": script.path, "SPLEX_TEST_SELECT_YES": selectYes ? "1" : "0",
                "SPLEX_TEST_PYTHON": "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/Current/Resources/Python.app/Contents/MacOS/Python",
            ]))
        self.session = session
        surface = try XCTUnwrap(session.focusView as? GhosttySurfaceView)
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 380)
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = session.view
        session.view.frame = frame
        session.view.layoutSubtreeIfNeeded()
    }

    func close() {
        session.close()
        window.close()
        engine.shutdown()
    }

    func makeAttempt() -> ClaudeTrustAttempt {
        ClaudeTrustAttempt(session: session, target: target, startedAt: now, isLive: { _ in true },
                           clock: { [unowned self] in now }, dialog: { .init(isOpen: false, revision: 0) })
    }

    func advance(_ count: Int, check: ClaudeTrustAttempt) {
        for _ in 0..<count {
            now += 0.25
            if stop == nil { stop = check.check() }
        }
    }

    func wait(_ condition: () -> Bool) throws {
        let timeout = Date().addingTimeInterval(4)
        while !condition(), Date() < timeout {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        _ = try XCTUnwrap(condition() ? true : nil, "終端機測試程式未就緒。\n\(session.activeScreenText())")
    }

    private static let replay = #"""
    import os
    import select
    import tty
    from pathlib import Path

    tty.setraw(0)
    root = Path.cwd()
    os.write(1, b"\x1b[?2004h\x1b[>5u\x1b[?2004$p\x1b[?u")
    response = b""
    while b"\x1b[?2004;1$y" not in response or b"\x1b[?5u" not in response:
        if not select.select([0], [], [], 2)[0]:
            os.write(1, ("MODE QUERY FAILED: " + repr(response)).encode())
            raise SystemExit(1)
        response += os.read(0, 1024)

    def draw(yes):
        # 用游標移動留下空白，模擬 Claude Code 畫提示的方式。
        lines = [
            "Trust this folder?", "", str(root), "",
            "Files here can run code without asking. Learn more", "",
            ("  " if yes else "❯ ") + "No, exit",
            ("❯ " if yes else "  ") + "Yes, I trust this folder", "",
            "enter to confirm · esc to cancel",
        ]
        out = "\x1b[2J\x1b[H"
        for line in lines:
            out += "\x1b[1C"
            for char in line:
                out += "\x1b[1C" if char == " " else char
            out += "\r\n"
        os.write(1, out.encode("utf-8"))

    yes = os.environ["SPLEX_TEST_SELECT_YES"] == "1"
    draw(yes)
    (root / "ready").write_text(str(os.getpid()))
    received = b""
    scrolled = False
    while True:
        if not scrolled and (root / "scroll").exists():
            os.write(1, b"scrollback fixture\r\n" * 100 + b"ACTIVE-SCREEN")
            scrolled = True
        if select.select([0], [], [], 0.02)[0]:
            chunk = os.read(0, 1024)
            if not chunk:
                break
            received += chunk
            (root / "received").write_bytes(received)
            if not yes and received == b"\x1b[B" and not scrolled:
                yes = True
                draw(yes)
    """#
}

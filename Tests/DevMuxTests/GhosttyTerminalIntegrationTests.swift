import AppKit
import XCTest
@testable import DevMux

/// 實際透過 libghostty 啟動 Shell 的整合測試。需以 DevMux.app 為 Test Host 執行，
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

        run("echo \"Hello DevMux\"", in: session)
        waitForLine(in: session, description: "echo 輸出") { $0 == "Hello DevMux" }

        run("pwd", in: session)
        waitForLine(in: session, description: "pwd 輸出家目錄") { $0 == NSHomeDirectory() }

        run("ls -d /Applications", in: session)
        waitForLine(in: session, description: "ls 輸出") { $0 == "/Applications" }

        run("git --version", in: session)
        waitForLine(in: session, description: "git 版本") { $0.hasPrefix("git version ") }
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

    func testCopyAndPasteThroughSystemPasteboard() throws {
        let session = try startSession(Self.isolatedShell)
        let surfaceView = try XCTUnwrap(session.view as? GhosttySurfaceView)
        let savedClipboard = NSPasteboard.general.string(forType: .string)
        defer { restoreClipboard(savedClipboard) }

        // 貼上：從剪貼簿貼入指令後執行。
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("echo pasted-from-clipboard", forType: .string)
        surfaceView.paste(nil)
        session.sendReturnKey()
        waitForLine(in: session, description: "貼上的指令被執行") { $0 == "pasted-from-clipboard" }

        // 複製：全選後複製，剪貼簿應包含畫面內容。
        NSPasteboard.general.clearContents()
        surfaceView.selectAll(nil)
        surfaceView.copy(nil)
        let copied = try XCTUnwrap(NSPasteboard.general.string(forType: .string), "複製後剪貼簿應有文字")
        XCTAssertTrue(copied.contains("pasted-from-clipboard"))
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

    /// 使用者預設的登入 Shell（含個人設定與 PATH）。claude 未安裝時只驗證 Shell 可用。
    func testDefaultLoginShellHasUserPath() throws {
        let session = try startSession(TerminalSessionConfiguration())

        run("echo \"Hello DevMux\"", in: session)
        waitForLine(in: session, timeout: 30, description: "預設 Shell 啟動並執行指令") { $0 == "Hello DevMux" }

        run("command -v claude >/dev/null && claude --version || echo claude-not-installed", in: session)
        waitForLine(in: session, timeout: 30, description: "claude --version 或未安裝訊息") { line in
            line == "claude-not-installed" || line.contains("Claude Code")
        }
    }

    // MARK: - 輔助

    private func startSession(_ configuration: TerminalSessionConfiguration) throws -> GhosttyTerminalSession {
        let engine = self.engine ?? GhosttyTerminalEngine()
        self.engine = engine
        let session = try engine.makeGhosttySession(configuration: configuration)
        openedSessions.append(session)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = session.view
        window.makeFirstResponder(session.view)
        openedWindows.append(window)
        return session
    }

    private func run(_ command: String, in session: GhosttyTerminalSession) {
        session.sendText(command)
        session.sendReturnKey()
    }

    private func waitForLine(
        in session: GhosttyTerminalSession,
        timeout: TimeInterval = 10,
        description: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        matching predicate: (String) -> Bool
    ) {
        waitUntil(description, timeout: timeout, file: file, line: line) {
            session.visibleText()
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .contains(where: predicate)
        } onTimeout: {
            "目前畫面內容：\n\(session.visibleText())"
        }
    }

    /// 持續執行主執行緒的 RunLoop，讓 libghostty 的 wakeup → tick 能被處理。
    private func waitUntil(
        _ description: String,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line,
        condition: () -> Bool,
        onTimeout: () -> String = { "" }
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        XCTFail("逾時（\(timeout) 秒）：\(description)\n\(onTimeout())", file: file, line: line)
    }

    private func restoreClipboard(_ string: String?) {
        NSPasteboard.general.clearContents()
        if let string {
            NSPasteboard.general.setString(string, forType: .string)
        }
    }
}

@MainActor
private final class CloseRecordingDelegate: TerminalSessionDelegate {
    private(set) var closeRequestCount = 0

    func terminalSession(_ session: TerminalSession, didChangeTitle title: String) {}

    func terminalSessionDidRequestClose(_ session: TerminalSession) {
        closeRequestCount += 1
    }
}

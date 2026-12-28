import AppKit
@testable import Splex

/// 不啟動真正 Shell 的測試用引擎，用來驗證 Workspace 層的 Session 生命週期邏輯。
@MainActor
final class FakeTerminalEngine: TerminalEngine {
    private(set) var createdSessions: [FakeTerminalSession] = []
    private(set) var isShutDown = false
    var failNextSession = false
    var onTerminalThemeChange: ((TerminalTheme) -> Void)?
    /// 交給新建的 Session 當 `view`；需要能取得焦點的 View 時換掉。
    var makeView: () -> NSView = { NSView() }
    /// 設定時，新建的 Session 另有一個放在 `view` 裡的 focusView，模擬 Ghostty 的容器加 surface。
    var makeFocusView: (() -> NSView)?

    func makeSession(configuration: TerminalSessionConfiguration) throws -> TerminalSession {
        if failNextSession {
            failNextSession = false
            throw GhosttyError.surfaceCreationFailed
        }
        let session = FakeTerminalSession(configuration: configuration, view: makeView(), focusView: makeFocusView?())
        createdSessions.append(session)
        return session
    }

    var needsQuitConfirmation: Bool { false }

    func shutdown() {
        isShutDown = true
    }
}

@MainActor
final class FakeTerminalSession: TerminalSession {
    let configuration: TerminalSessionConfiguration
    let view: NSView
    private let distinctFocusView: NSView?
    var title = "zsh"
    var workingDirectory: String?
    weak var delegate: TerminalSessionDelegate?
    var needsCloseConfirmation = false
    var isVisible = true
    /// 模擬前景執行中的 AI CLI。
    var codingAgent: CodingAgent?
    /// 模擬前景程序的 pid（對應 Claude Code 登記檔用）。
    var foregroundProcessID: Int32?
    /// 模擬 Shell 停在提示字元。
    var isAtShellPrompt = false
    /// 模擬前景執行中的互動式 ssh。
    var sshCommand: SSHCommand?
    /// 模擬前景程序的 argv。
    var foregroundArguments: [String]?
    /// 模擬 PTY 上還有前景 Shell 與其祖先以外的程序：Shell 的背景工作，或巢狀 Shell 時外層的背景工作。
    var hasOtherProcessesOnTerminal = false
    var isForegroundIdle: Bool { isAtShellPrompt || sshCommand != nil }
    /// 模擬支援捲動緩衝搜尋的窗格。
    var searchTarget: TerminalSearchTarget?
    private(set) var closeCount = 0
    private(set) var sentTexts: [String] = []

    var trustScreenText = ""
    var hasUserInteraction = false
    var blockedTrustKey: TerminalPromptKey?
    private(set) var trustKeys: [TerminalPromptKey] = []

    func activeScreenText() -> String { trustScreenText }

    func sendPromptKey(_ key: TerminalPromptKey) -> Bool {
        guard blockedTrustKey != key else { return false }
        trustKeys.append(key)
        return true
    }

    var isClosed: Bool { closeCount > 0 }

    init(configuration: TerminalSessionConfiguration, view: NSView = NSView(), focusView: NSView? = nil) {
        self.configuration = configuration
        self.view = view
        distinctFocusView = focusView
        if let focusView {
            focusView.frame = view.bounds
            focusView.autoresizingMask = [.width, .height]
            view.addSubview(focusView)
        }
    }

    var focusView: NSView { distinctFocusView ?? view }

    func sendText(_ text: String) {
        sentTexts.append(text)
    }

    func close() {
        closeCount += 1
    }

    /// 模擬 Shell 回報目前目錄（OSC 7）。
    func simulateWorkingDirectoryChange(_ path: String) {
        workingDirectory = path
        delegate?.terminalSession(self, didChangeWorkingDirectory: path)
    }

    /// 模擬終端機響鈴或送出桌面通知；回傳上層是否標示為「需要注意」。
    @discardableResult
    func simulateAttention(_ attention: TerminalAttention) -> Bool {
        delegate?.terminalSession(self, didRequestAttention: attention) ?? false
    }

    /// 模擬 Shell 回報指令執行完畢。
    func simulateCommandFinished(exitCode: Int?, duration: TimeInterval) {
        delegate?.terminalSession(self, didFinishCommand: CommandResult(exitCode: exitCode, duration: duration))
    }

    /// 模擬前景程式更新終端機標題（OSC 0/2）。
    func simulateTitleChange(_ newTitle: String) {
        title = newTitle
        delegate?.terminalSession(self, didChangeTitle: newTitle)
    }

    /// 模擬終端機 View 取得鍵盤焦點。
    func simulateFocus() {
        delegate?.terminalSessionDidBecomeFocused(self)
    }

    /// 模擬使用者在終端機裡按鍵或貼上。
    func simulateUserInput() {
        delegate?.terminalSessionDidReceiveUserInput(self)
    }

    /// 模擬 Shell 自行結束（使用者輸入 exit）。
    func simulateProcessExit() {
        delegate?.terminalSessionDidRequestClose(self, processAlive: false)
    }
}

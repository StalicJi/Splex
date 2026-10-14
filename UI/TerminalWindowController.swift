import AppKit

/// 承載單一終端機 Session 的視窗。只依賴 `TerminalSession` 協定，不知道底層引擎。
@MainActor
final class TerminalWindowController: NSWindowController, NSWindowDelegate {
    private let session: TerminalSession

    init(session: TerminalSession) {
        self.session = session
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.title = session.title
        window.minSize = NSSize(width: 320, height: 200)
        window.isReleasedWhenClosed = false
        // 分頁屬於第二階段功能，先停用系統自動分頁。
        window.tabbingMode = .disallowed
        window.contentView = session.view
        window.initialFirstResponder = session.view
        window.center()
        super.init(window: window)

        window.delegate = self
        session.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TerminalWindowController 不支援從 Interface Builder 建立")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard session.needsCloseConfirmation else { return true }
        let alert = NSAlert()
        alert.messageText = "要關閉這個終端機嗎？"
        alert.informativeText = "終端機中仍有程序在執行，關閉後程序會被終止。"
        alert.addButton(withTitle: "關閉")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: sender) { response in
            guard response == .alertFirstButtonReturn else { return }
            sender.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        session.close()
    }
}

extension TerminalWindowController: TerminalSessionDelegate {
    func terminalSession(_ session: TerminalSession, didChangeTitle title: String) {
        window?.title = title
    }

    func terminalSessionDidRequestClose(_ session: TerminalSession) {
        // Shell 已結束時不需再確認，直接關閉視窗。
        window?.close()
    }
}

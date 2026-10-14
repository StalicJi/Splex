import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let terminalEngine: TerminalEngine
    private var windowController: TerminalWindowController?

    init(terminalEngine: TerminalEngine) {
        self.terminalEngine = terminalEngine
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()

        // 作為單元測試的 Host App 時不開啟終端機，測試會自行建立需要的 Session。
        guard !Self.isRunningUnitTests else { return }
        openTerminalWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !Self.isRunningUnitTests
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard terminalEngine.needsQuitConfirmation else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "要結束 DevMux 嗎？"
        alert.informativeText = "終端機中仍有程序在執行，結束後程序會被終止。"
        alert.addButton(withTitle: "結束")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 先關閉視窗以釋放 surface（結束 Shell），再釋放引擎全域資源。
        windowController?.close()
        windowController = nil
        terminalEngine.shutdown()
    }

    private func openTerminalWindow() {
        do {
            let session = try terminalEngine.makeSession(configuration: TerminalSessionConfiguration())
            let controller = TerminalWindowController(session: session)
            controller.showWindow(nil)
            controller.window?.makeFirstResponder(session.view)
            windowController = controller
        } catch {
            presentFatalError(error)
        }
    }

    private func presentFatalError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "無法啟動終端機"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "結束")
        alert.runModal()
        NSApp.terminate(nil)
    }

    private static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}

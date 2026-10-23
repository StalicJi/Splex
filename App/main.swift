import AppKit

// 必須在建立 Ghostty engine 與任何 pane 之前執行，pane 才不會繼承啟動者的 Claude Code session。
InheritedSessionEnvironment.removeFromProcess()

// 不使用 Storyboard，以程式碼組裝 App。NSApplication.delegate 是 weak 參照，
// appDelegate 宣告為全域常數以維持整個行程的生命週期。
let appDelegate = AppDelegate(terminalEngine: GhosttyTerminalEngine())
let application = NSApplication.shared
application.delegate = appDelegate
application.setActivationPolicy(.regular)
application.run()

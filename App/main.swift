import AppKit

// 不使用 Storyboard，以程式碼組裝 App。NSApplication.delegate 是 weak 參照，
// appDelegate 宣告為全域常數以維持整個行程的生命週期。
let appDelegate = AppDelegate(terminalEngine: GhosttyTerminalEngine())
let application = NSApplication.shared
application.delegate = appDelegate
application.setActivationPolicy(.regular)
application.run()

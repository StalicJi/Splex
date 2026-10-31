import Foundation

/// 測試建立 `MainWindowController` 時傳入的檢查 log 根目錄：放在暫存資料夾。
/// 不傳的話會用真的 Application Support，任務一有變動就會刪掉使用者 Debug 版留下的 log。
enum TestCheckLogs {
    static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("SplexTestCheckLogs-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
}

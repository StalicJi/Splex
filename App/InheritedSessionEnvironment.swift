import Foundation

/// 清除從啟動者繼承而來的 Claude Code session 與上層 Splex 環境變數。
///
/// 從 Claude Code 裡執行 `./Scripts/dev.sh run`（`open`）啟動 Splex 時，整份環境會被繼承，
/// Ghostty 再把它原樣傳給每個 pane 的 shell。pane 裡的 Claude Code 因此誤以為自己是啟動者的子 session
/// （`CLAUDE_CODE_CHILD_SESSION=1`），不開放跨 session 傳訊，也不儲存 transcript。
/// 終端機 App 不該把啟動者的 agent session 傳給使用者開的 shell，所以在建立任何 surface 前清掉。
///
/// 從 Splex 終端機再啟動另一個 Splex 時，上層注入的 `SPLEX_*` 也會被繼承；
/// 清掉它們，新 App 自己執行的 git（及其 hook）才拿不到上層的 token。
enum InheritedSessionEnvironment {
    private static let exactNames: Set<String> = ["CLAUDECODE", "CLAUDE_PID", "CLAUDE_EFFORT", "CLAUDE_PLUGIN_DATA"]
    private static let splexNames: Set<String> = ["SPLEX_SESSION_TOKEN", "SPLEX_SOCKET", "SPLEX_CLI", "SPLEX_TASK_PROMPT"]
    private static let namePrefix = "CLAUDE_CODE_"

    /// 從目前行程移除這些變數，之後建立的 pane 都不會再繼承。
    /// `environment` 與 `unset` 可注入，測試才不必改動真正的行程環境。
    static func removeFromProcess(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        unset: (String) -> Void = { unsetenv($0) }
    ) {
        for name in names(in: environment) {
            unset(name)
        }
    }

    /// 移除 Splex 自己注入的控制變數（`SPLEX_*`），其餘原樣保留。
    /// 設定檔裡的環境變數是使用者可編輯的，不能讓它偽造 token 或 socket。
    static func removingControlVariables(from environment: [String: String]) -> [String: String] {
        environment.filter { !splexNames.contains($0.key) }
    }

    /// 回傳環境中應該移除的變數名稱。
    static func names(in environment: [String: String]) -> [String] {
        environment.keys.filter { exactNames.contains($0) || splexNames.contains($0) || $0.hasPrefix(namePrefix) }.sorted()
    }
}

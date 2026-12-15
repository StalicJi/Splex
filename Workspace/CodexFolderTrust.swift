import Foundation

/// Claude 從 CLI（`splex tab new`、`splex task new`）開的 codex 直接信任工作目錄（使用者 2026-12-14 決定）；
/// 使用者在介面上手動建立的任務不套用。
///
/// codex 在沒信任過的目錄、而且帶著任務描述啟動時，會先停在「Trust this folder?」，
/// Splex 讀不到狀態只能回報 unknown，agent 就一直卡著沒人發現。
/// 這裡用 `-c` 只替這一次啟動設成信任，不寫進 `~/.codex/config.toml`，清單不會越積越多。
///
/// CLI 帶 `--full-access` 時（使用者 2026-12-15 決定，只給「Claude 監督、Codex 實作」工作流派出的任務）
/// 另外帶 `--dangerously-bypass-approvals-and-sandbox`：不等授權、沒有沙箱，才能在 worktree 跑 Docker、連網與 commit。
enum CodexFolderTrust {
    /// 帶任務描述、並信任 `workingDirectory` 的 codex 啟動設定。
    @MainActor
    static func sessionLaunch(prompt: String, workingDirectory: String, fullAccess: Bool = false) -> SessionLaunch {
        SessionLaunch(
            command: fullAccess ? fullAccessLaunchCommand : launchCommand,
            environment: [
                TaskManager.promptEnvironmentKey: prompt,
                environmentKey: override(for: workingDirectory),
            ])
    }

    static let environmentKey = "SPLEX_CODEX_TRUST"

    /// 跟 `TaskManager.launchCommand(for: .codex)` 一樣，只多帶 `-c "$SPLEX_CODEX_TRUST"`；
    /// 設定值走環境變數，路徑有空白、引號或中文都不用處理 Shell 跳脫。
    static let launchCommand =
        #""${SHELL:-/bin/zsh}" -lic 'codex -c "$SPLEX_CODEX_TRUST" -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#

    /// `launchCommand` 加上不經授權、不用沙箱。
    static let fullAccessLaunchCommand =
        #""${SHELL:-/bin/zsh}" -lic 'codex --dangerously-bypass-approvals-and-sandbox -c "$SPLEX_CODEX_TRUST" -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#

    /// `-c` 的設定值。整個 `projects` 寫成 inline table：實測把路徑放進 key（`projects."<路徑>".trust_level`）無效，
    /// codex 照樣跳信任提示。原路徑與實體路徑（`realpath`）都列上，codex 用哪一種比對都對得到；
    /// 不用 `resolvingSymlinksInPath`，它會把 /private/tmp 反過來縮成 /tmp。
    static func override(for workingDirectory: String) -> String {
        let standardized = (workingDirectory as NSString).standardizingPath
        var directories = [standardized]
        if let resolved = realpath(standardized, nil) {
            let physical = String(cString: resolved)
            free(resolved)
            if physical != standardized { directories.append(physical) }
        }
        let entries = directories.map { "\(tomlString($0))={trust_level=\"trusted\"}" }
        return "projects={\(entries.joined(separator: ","))}"
    }

    /// TOML basic string：反斜線、雙引號與控制字元要跳脫。
    private static func tomlString(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                escaped += String(format: "\\u%04X", scalar.value)
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return "\"\(escaped)\""
    }
}

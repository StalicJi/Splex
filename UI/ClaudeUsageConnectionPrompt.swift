import AppKit

/// 「接上 Claude Code 的 statusline」的確認視窗與接上流程（spec 4.1）。狀態列與設定頁共用。
@MainActor
enum ClaudeUsageConnectionPrompt {
    enum Outcome: Equatable { case connected, declined, failed }

    /// 查證結果（Task 4）：已經開著的 claude 不會重讀 settings.json，要重開才生效。
    static let needsRestart = true
    static let restartNotice = "已經開著的 claude 要重開才會生效。"

    /// 已接上但還沒有用量時的說明；狀態列 tooltip 與設定頁共用。
    static let connectedWaitingNotice = "已接上，claude 下一次回應後就會出現用量。只有 Pro／Max 訂閱有用量。\(restartNotice)"

    /// 沒有 settings.json 時不會產生備份檔，就不提備份。
    static func makeConfirmAlert(hasOriginalStatusLine: Bool, hasSettingsFile: Bool) -> NSAlert {
        var sentences = ["Splex 會修改 ~/.claude/settings.json 的 statusLine，讓 Claude Code 把 5 小時與每週用量交給 Splex。"]
        if hasOriginalStatusLine { sentences.append("你原本的狀態列會照常顯示。") }
        let restoreSentence = "之後可以在 Splex 設定裡中斷連接，還原原本的設定。"
        sentences.append(hasSettingsFile ? "改之前會備份成 settings.json.splex-backup，\(restoreSentence)" : restoreSentence)
        if needsRestart { sentences.append(restartNotice) }

        let alert = NSAlert()
        alert.messageText = "讓 Splex 接上 Claude Code 的狀態列？"
        alert.informativeText = sentences.joined(separator: "\n")
        alert.addButton(withTitle: "啟用")
        alert.addButton(withTitle: "不要")
        return alert
    }

    /// 跳確認視窗，按「啟用」就接上；失敗時跳錯誤視窗。`present` 可注入，測試不實際跳窗。
    static func run(
        connection: ClaudeUsageConnection,
        present: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    ) -> Outcome {
        let currentCommand = connection.currentStatusLineCommand()
        let hasOriginal = currentCommand != nil && currentCommand != ClaudeUsageConnection.statusLineCommand
        let confirmAlert = makeConfirmAlert(hasOriginalStatusLine: hasOriginal, hasSettingsFile: connection.hasSettingsFile)
        guard present(confirmAlert) == .alertFirstButtonReturn else {
            return .declined
        }
        do {
            try connection.connect()
            return .connected
        } catch {
            let alert = NSAlert()
            alert.messageText = "無法接上 Claude Code 的狀態列"
            alert.informativeText = error.message
            alert.addButton(withTitle: "好")
            _ = present(alert)
            return .failed
        }
    }
}

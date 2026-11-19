import Foundation

/// `splex usage record-claude` 的核心：把 Claude Code statusline 傳來的 `rate_limits`
/// 合併進 `~/.claude/splex-usage.json`。App 與 CLI 共用，不能引用 App 端型別。
enum ClaudeUsageRecorder {
    static let snapshotOverrideKey = "SPLEX_CLAUDE_USAGE_FILE"

    static func snapshotURL(environment: [String: String]) -> URL {
        if let override = environment[snapshotOverrideKey], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appending(path: ".claude/splex-usage.json")
    }

    /// 回傳是否真的寫了檔：輸入無效、沒有比現有快照更新的數字、編碼失敗或寫入失敗都回 false。
    @discardableResult
    static func record(statusLineInput: Data, snapshotURL: URL, now: Date) -> Bool {
        guard let incoming = ClaudeUsageSnapshot.decodeStatusLineInput(statusLineInput, now: now) else { return false }
        let existingData = try? Data(contentsOf: snapshotURL)
        let existing = existingData.flatMap { ClaudeUsageSnapshot.decode($0, fileDate: .distantPast) }
        let merged = ClaudeUsageSnapshot.encode(incoming.keepingFresher(than: existing))
        guard !merged.isEmpty, merged != existingData else { return false }
        return write(merged, to: snapshotURL)
    }

    /// 先寫同資料夾的暫存檔再換名，讀的一方不會看到寫到一半的檔案。
    private static func write(_ data: Data, to url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        let temporary = folder.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: temporary)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
            return true
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return false
        }
    }
}

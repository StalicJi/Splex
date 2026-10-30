import Foundation

/// 任務簡報的純函式：組出送給 agent 的第一個 prompt，與整理表單的驗收條件。
enum TaskBrief {
    static func launchPrompt(description: String, criteria: [String], checks: [ProjectCheck]) -> String {
        var sections = [description]
        if !criteria.isEmpty {
            let lines = criteria.enumerated().map { "\($0.offset + 1). \($0.element)" }
            sections.append((["驗收條件："] + lines).joined(separator: "\n"))
        }
        if !checks.isEmpty {
            let lines = checks.map { "- \($0.name)：\($0.command)" }
            sections.append((["完成後 Splex 會在 worktree 依序執行這些檢查，請先自己確認會通過："] + lines).joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    /// 一行一條，去掉前後空白與空行。
    static func normalizedCriteria(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

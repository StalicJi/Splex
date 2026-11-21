import Foundation

/// 「我的單」的資料來源；board 只認這個協定，GitLab 與 GitHub 各自實作。
protocol IssueProvider: Sendable {
    func currentUser() async throws(GitLabError) -> GitLabUser
    func openItems() async throws(GitLabError) -> GitLabItemList
    func recentNotes(for item: GitLabItem) async throws(GitLabError) -> GitLabNotes
    func postComment(_ body: String, on item: GitLabItem, to target: IssueReplyTarget) async throws(GitLabError)
}

/// 清單的時間窗：開著的單全留，已關閉的單只留最近 30 天內關閉的。
enum IssueListWindow {
    static let recentlyClosed: TimeInterval = 30 * 24 * 60 * 60

    /// 伺服器端的 `updated_after`／`since` 只能篩更新時間，所以關閉時間要在本機再判斷一次；
    /// 沒有 closedAt 的已關閉單無從判斷，直接丟掉。
    static func isKept(_ item: GitLabItem, since: Date) -> Bool {
        guard item.isClosed else { return true }
        guard let closedAt = item.closedAt else { return false }
        return closedAt >= since
    }

    static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}

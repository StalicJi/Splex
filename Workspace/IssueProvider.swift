import Foundation

/// 「我的單」的資料來源；board 只認這個協定，GitLab 與 GitHub 各自實作。
protocol IssueProvider: Sendable {
    func currentUser() async throws(GitLabError) -> GitLabUser
    func openItems() async throws(GitLabError) -> GitLabItemList
    func recentNotes(for item: GitLabItem) async throws(GitLabError) -> GitLabNotes
}

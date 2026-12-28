import Foundation

/// 「我的單」的資料來源；board 只認這個協定，GitLab 與 GitHub 各自實作。
protocol IssueProvider: Sendable {
    func currentUser() async throws(GitLabError) -> GitLabUser
    func openItems() async throws(GitLabError) -> GitLabItemList
    func projectItems(projectPath: String) async throws(GitLabError) -> GitLabItemList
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

enum ProjectIssueList {
    private static let pageLimit = 5

    static func validatePath(_ path: String, segmentCount: Int? = nil) throws(GitLabError) {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty,
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              segmentCount == nil || segments.count == segmentCount
        else { throw .badFormat }
    }

    /// Link 只用來判斷是否還有下一頁。請求網址仍由各來源自行組成。
    static func hasNextLink(_ header: String?) -> Bool {
        let pattern = #"<[^>]*>(?:\s*;\s*[\w-]+\s*=\s*(?:"[^"]*"|[^,;\s]+))*?\s*;\s*rel\s*=\s*"next""#
        return header?.range(of: pattern, options: .regularExpression) != nil
    }

    /// 關閉時間下限為 nil 時抓開著的單。兩個狀態各自分頁，但合併後才依關閉時間篩選。
    static func load(
        now: Date,
        fetchPage: (_ page: Int, _ closedSince: Date?) async throws(GitLabError) -> (items: [GitLabItem], hasNext: Bool)
    ) async throws(GitLabError) -> GitLabItemList {
        let closedSince = now.addingTimeInterval(-IssueListWindow.recentlyClosed)
        let windows: [Date?] = [nil, closedSince]
        var latestByID: [Int: GitLabItem] = [:]
        var isTruncated = false
        for window in windows {
            for page in 1...pageLimit {
                guard !Task.isCancelled else { throw .cancelled }
                let result = try await fetchPage(page, window)
                for item in result.items {
                    if let existing = latestByID[item.id], existing.updatedAt >= item.updatedAt { continue }
                    latestByID[item.id] = item
                }
                if !result.hasNext { break }
                if page == pageLimit { isTruncated = true }
            }
        }
        let items = latestByID.values
            .filter { IssueListWindow.isKept($0, since: closedSince) }
            .sorted {
                if $0.updatedAt == $1.updatedAt { return $0.id < $1.id }
                return $0.updatedAt > $1.updatedAt
            }
        guard !Task.isCancelled else { throw .cancelled }
        return GitLabItemList(items: items, isTruncated: isTruncated)
    }
}

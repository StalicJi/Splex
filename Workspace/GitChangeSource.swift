import Foundation

/// 一組可以逐檔讀 diff 的變更：commit 的變更或任務的審閱範圍。
protocol GitChangeSource: Sendable {
    var changes: [GitFileChange] { get }
    /// 沒有任何變更時顯示的說明。
    var emptyMessage: String { get }
    func diff(of change: GitFileChange) async throws -> GitDiff
}

/// 一個 commit 和第一個 parent 比較的變更。
struct GitCommitChanges: GitChangeSource {
    let detail: GitCommitDetail
    let repository: GitRepository

    var changes: [GitFileChange] { detail.changes }
    var emptyMessage: String { "這個 commit 沒有檔案變更。" }

    func diff(of change: GitFileChange) async throws -> GitDiff {
        try await repository.diff(of: change, in: detail.commit)
    }
}

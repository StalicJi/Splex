import Foundation

/// 各目錄的 Git branch，Sidebar 與狀態列共用。
///
/// 讀檔在背景執行；查詢時先回傳快取（還沒讀到時為 nil，避免先顯示錯的結果），
/// 超過 `refreshInterval` 就在背景重新讀取，branch 有變化才呼叫 `onUpdate`，不會造成重繪循環。
@MainActor
final class GitBranchCache {
    var onUpdate: (() -> Void)?

    private struct Entry {
        var branch: String?
        var readAt: Date
    }

    private let refreshInterval: TimeInterval
    private let readBranch: @Sendable (String) -> String?
    private var entries: [String: Entry] = [:]
    private var pending: Set<String> = []

    init(
        refreshInterval: TimeInterval = 3,
        readBranch: @escaping @Sendable (String) -> String? = GitBranchReader.branch(at:)
    ) {
        self.refreshInterval = refreshInterval
        self.readBranch = readBranch
    }

    /// 回傳 branch；不在 Git repository 內或還在讀取時回傳 nil。
    func branch(for directory: String) -> String? {
        let entry = entries[directory]
        if entry.map({ Date().timeIntervalSince($0.readAt) > refreshInterval }) ?? true {
            refresh(directory)
        }
        return entry?.branch
    }

    private func refresh(_ directory: String) {
        guard pending.insert(directory).inserted else { return }
        let readBranch = readBranch
        Task.detached(priority: .utility) { [weak self] in
            let branch = readBranch(directory)
            await MainActor.run {
                guard let self else { return }
                self.pending.remove(directory)
                let changed = self.entries[directory].map { $0.branch != branch } ?? true
                self.entries[directory] = Entry(branch: branch, readAt: Date())
                if changed { self.onUpdate?() }
            }
        }
    }
}

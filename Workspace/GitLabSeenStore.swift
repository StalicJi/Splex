import Foundation

/// 記住每張單看到哪個 `updatedAt` 與當時的留言數，用來標示「有新動態」與「未讀留言數」。
/// 每個來源用自己的一組 key，GitLab 與 GitHub 的紀錄互不影響。
final class GitLabSeenStore {
    struct Keys {
        let seen: String
        let baseline: String
        /// 單 id → 看過時的留言數。
        let comments: String
        /// 記下紀錄屬於哪個帳號 id；nil 表示這個來源不比對帳號。
        let owner: String?

        static let gitLab = Keys(
            seen: "SplexGitLabSeen", baseline: "SplexGitLabSeenBaseline", comments: "SplexGitLabSeenComments", owner: nil)
        static let gitHub = Keys(
            seen: "SplexGitHubSeen", baseline: "SplexGitHubSeenBaseline", comments: "SplexGitHubSeenComments",
            owner: "SplexGitHubSeenOwner")
    }

    private let defaults: UserDefaults
    private let keys: Keys
    private var assignmentKey: String { keys.seen + "Assignments" }

    private struct AssignmentBaseline: Codable, Equatable {
        let apiBaseURL: URL
        let accountID: Int
        var assignedIDs: Set<Int>
    }

    init(defaults: UserDefaults = .standard, keys: Keys = .gitLab) {
        self.defaults = defaults
        self.keys = keys
    }

    private var seenTimes: [String: Double] {
        get { defaults.dictionary(forKey: keys.seen) as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: keys.seen) }
    }

    private var seenCommentCounts: [String: Int] {
        get { defaults.dictionary(forKey: keys.comments) as? [String: Int] ?? [:] }
        set { defaults.set(newValue, forKey: keys.comments) }
    }

    private var hasBaseline: Bool {
        defaults.bool(forKey: keys.baseline)
    }

    /// 更新時間和關閉時間差在這之內，視為「只是被關閉」：GitLab／GitHub 關閉時會順手更新 `updatedAt`。
    static let closingOnlyWindow: TimeInterval = 60

    /// 還沒建立基準時一律不算新動態，避免第一次打開整份清單都亮點。
    /// 看過的單只是被關閉（含自己合併）也不算，不然「已關閉」的提示會一直亮著；沒看過的單照舊算新單。
    func isFresh(_ item: GitLabItem) -> Bool {
        guard hasBaseline else { return false }
        guard let seenTime = seenTimes[String(item.id)] else { return true }
        return item.updatedAt.timeIntervalSince1970 > seenTime && !isClosingOnly(item)
    }

    private func isClosingOnly(_ item: GitLabItem) -> Bool {
        guard item.isClosed, let closedAt = item.closedAt else { return false }
        return item.updatedAt.timeIntervalSince(closedAt) < Self.closingOnlyWindow && unreadCommentCount(item) == 0
    }

    /// 有基準、但已讀紀錄裡沒有這張單：它是基準之後才出現的新單。
    func isNew(_ item: GitLabItem) -> Bool {
        hasBaseline && seenTimes[String(item.id)] == nil
    }

    func markSeen(_ item: GitLabItem) {
        seenTimes[String(item.id)] = item.updatedAt.timeIntervalSince1970
        seenCommentCounts[String(item.id)] = item.commentCount
    }

    /// 自己送出的留言不算未讀：已讀數以原紀錄（沒有就用目前的留言數）加一，下次清單多出來的那一則就被抵掉。
    func recordOwnComment(_ item: GitLabItem) {
        let key = String(item.id)
        seenCommentCounts[key] = (seenCommentCounts[key] ?? item.commentCount) + 1
    }

    /// 沒有基準時一律 0（第一次抓取全部當已讀）；有基準但這張單沒有紀錄代表它是新出現的，留言全算未讀。
    func unreadCommentCount(_ item: GitLabItem) -> Int {
        guard hasBaseline else { return 0 }
        guard let seenCount = seenCommentCounts[String(item.id)] else { return item.commentCount }
        return max(0, item.commentCount - seenCount)
    }

    /// 留言紀錄不剔除：單離開清單（關閉超過 30 天、取消指派）後回來，讀過的留言不該全變未讀。
    /// 清單被截斷時不刪紀錄：沒抓到不代表單不見了，刪了會讓它之後被誤判成新動態。
    /// 有 owner key 時，帳號換了（`gh auth switch`）舊帳號的紀錄就不適用，清掉後用這次的清單重建基準。
    func reconcile(with list: GitLabItemList, ownerID: Int? = nil) {
        if let ownerKey = keys.owner, let ownerID, defaults.object(forKey: ownerKey) as? Int != ownerID {
            reset()
            defaults.set(ownerID, forKey: ownerKey)
        }
        guard hasBaseline else {
            seenTimes = Dictionary(
                uniqueKeysWithValues: list.items.map { (String($0.id), $0.updatedAt.timeIntervalSince1970) }
            )
            seenCommentCounts = Self.commentCounts(of: list.items)
            defaults.set(true, forKey: keys.baseline)
            return
        }
        // 舊版沒有留言紀錄：以目前的留言數當基準，免得升級後每張既有的單都跳出全部留言為未讀。
        if defaults.object(forKey: keys.comments) == nil {
            seenCommentCounts = Self.commentCounts(of: list.items)
        }
        guard !list.isTruncated else { return }
        let currentIDs = Set(list.items.map { String($0.id) })
        seenTimes = seenTimes.filter { currentIDs.contains($0.key) }
    }

    private static func commentCounts(of items: [GitLabItem]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: items.map { (String($0.id), $0.commentCount) })
    }

    /// 指派通知有獨立基準，重開 App 後繼續比對。新帳號或主機只建立基準，避免補跳所有舊單。
    func newAssignments(in list: GitLabItemList, apiBaseURL: URL, accountID: Int) -> [GitLabItem] {
        let stored = defaults.data(forKey: assignmentKey).flatMap {
            try? JSONDecoder().decode(AssignmentBaseline.self, from: $0)
        }
        let previous = stored.flatMap { $0.apiBaseURL == apiBaseURL && $0.accountID == accountID ? $0 : nil }
        let assigned = list.items.filter { $0.assignees.contains { $0.id == accountID } }
        var next = AssignmentBaseline(apiBaseURL: apiBaseURL, accountID: accountID, assignedIDs: Set(assigned.map(\.id)))
        if list.isTruncated, let previous {
            // 單消失可能只是掉到下一頁。仍在清單裡並已解除指派的單可以確定移除。
            next.assignedIDs.formUnion(previous.assignedIDs.subtracting(list.items.map(\.id)))
        }
        if next != stored {
            defaults.set(try? JSONEncoder().encode(next), forKey: assignmentKey)
        }
        guard let previous else { return [] }
        return assigned.filter { !$0.isClosed && !previous.assignedIDs.contains($0.id) }
    }

    func reset() {
        defaults.removeObject(forKey: keys.seen)
        defaults.removeObject(forKey: keys.baseline)
        defaults.removeObject(forKey: keys.comments)
        defaults.removeObject(forKey: assignmentKey)
        if let ownerKey = keys.owner { defaults.removeObject(forKey: ownerKey) }
    }
}

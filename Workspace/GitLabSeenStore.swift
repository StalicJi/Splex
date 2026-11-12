import Foundation

/// 記住每張單看到哪個 `updatedAt`，用來標示「有新動態」。
/// 每個來源用自己的一組 key，GitLab 與 GitHub 的紀錄互不影響。
final class GitLabSeenStore {
    struct Keys {
        let seen: String
        let baseline: String
        /// 記下紀錄屬於哪個帳號 id；nil 表示這個來源不比對帳號。
        let owner: String?

        static let gitLab = Keys(seen: "SplexGitLabSeen", baseline: "SplexGitLabSeenBaseline", owner: nil)
        static let gitHub = Keys(
            seen: "SplexGitHubSeen", baseline: "SplexGitHubSeenBaseline", owner: "SplexGitHubSeenOwner")
    }

    private let defaults: UserDefaults
    private let keys: Keys

    init(defaults: UserDefaults = .standard, keys: Keys = .gitLab) {
        self.defaults = defaults
        self.keys = keys
    }

    private var seenTimes: [String: Double] {
        get { defaults.dictionary(forKey: keys.seen) as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: keys.seen) }
    }

    private var hasBaseline: Bool {
        defaults.bool(forKey: keys.baseline)
    }

    /// 還沒建立基準時一律不算新動態，避免第一次打開整份清單都亮點。
    func isFresh(_ item: GitLabItem) -> Bool {
        guard hasBaseline else { return false }
        guard let seenTime = seenTimes[String(item.id)] else { return true }
        return item.updatedAt.timeIntervalSince1970 > seenTime
    }

    func markSeen(_ item: GitLabItem) {
        seenTimes[String(item.id)] = item.updatedAt.timeIntervalSince1970
    }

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
            defaults.set(true, forKey: keys.baseline)
            return
        }
        guard !list.isTruncated else { return }
        let currentIDs = Set(list.items.map { String($0.id) })
        seenTimes = seenTimes.filter { currentIDs.contains($0.key) }
    }

    func reset() {
        defaults.removeObject(forKey: keys.seen)
        defaults.removeObject(forKey: keys.baseline)
        if let ownerKey = keys.owner { defaults.removeObject(forKey: ownerKey) }
    }
}

import Foundation

/// 記住每張單看到哪個 `updatedAt`，用來標示「有新動態」。
final class GitLabSeenStore {
    private enum Key {
        static let seen = "SplexGitLabSeen"
        static let baseline = "SplexGitLabSeenBaseline"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var seenTimes: [String: Double] {
        get { defaults.dictionary(forKey: Key.seen) as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: Key.seen) }
    }

    private var hasBaseline: Bool {
        defaults.bool(forKey: Key.baseline)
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
    func reconcile(with list: GitLabItemList) {
        guard hasBaseline else {
            seenTimes = Dictionary(
                uniqueKeysWithValues: list.items.map { (String($0.id), $0.updatedAt.timeIntervalSince1970) }
            )
            defaults.set(true, forKey: Key.baseline)
            return
        }
        guard !list.isTruncated else { return }
        let currentIDs = Set(list.items.map { String($0.id) })
        seenTimes = seenTimes.filter { currentIDs.contains($0.key) }
    }

    func reset() {
        defaults.removeObject(forKey: Key.seen)
        defaults.removeObject(forKey: Key.baseline)
    }
}

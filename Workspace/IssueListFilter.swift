import Foundation

enum IssueListFilter: Int, CaseIterable {
    case all
    case assignedToMe
    case related

    static let defaultsKey = "SplexIssueListFilter"

    init(defaults: UserDefaults) {
        self = Self(rawValue: defaults.integer(forKey: Self.defaultsKey)) ?? .all
    }

    var title: String {
        switch self {
        case .all: "全部"
        case .assignedToMe: "指派給我"
        case .related: "與我有關"
        }
    }

    func emptyMessage(isTruncated: Bool, hasAccount: Bool) -> String {
        if isTruncated { return "已載入的部分沒有符合的單，結果沒有全部列出。" }
        switch self {
        case .all: return "這個專案沒有開著或最近關閉的單。"
        case .assignedToMe:
            return hasAccount ? "這個專案沒有指派給你的單。" : "無法確認登入帳號，請按 ⌘R 重試。"
        case .related: return "這個專案沒有指派給你或你開的單。"
        }
    }
}

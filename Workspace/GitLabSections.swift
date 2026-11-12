import Foundation

struct GitLabSection: Equatable, Sendable {
    let kind: GitLabItemKind
    let items: [GitLabItem]
}

enum GitLabSections {
    /// 依類型分段：Task、Issue 在前，其他類型依名稱排；段內新到舊；沒有單的段不出現。
    static func make(_ items: [GitLabItem]) -> [GitLabSection] {
        let grouped = Dictionary(grouping: items, by: \.kind)
        let orderedKinds = grouped.keys.sorted { lhs, rhs in
            if lhs.sortRank != rhs.sortRank { return lhs.sortRank < rhs.sortRank }
            return lhs.title < rhs.title
        }
        return orderedKinds.map { kind in
            let newestFirst = grouped[kind, default: []].sorted { $0.updatedAt > $1.updatedAt }
            return GitLabSection(kind: kind, items: newestFirst)
        }
    }

    /// `l1-ems#68` → `#68`：清單只顯示一個專案，列上只寫編號。
    static func shortReference(of item: GitLabItem) -> String {
        guard let separator = item.ref.lastIndex(of: "#") else { return item.ref }
        return String(item.ref[separator...])
    }
}

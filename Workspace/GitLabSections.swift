import Foundation

struct GitLabSection: Equatable, Sendable {
    let kind: GitLabItemKind
    let items: [GitLabItem]

    var openCount: Int { items.filter { !$0.isClosed }.count }
    var closedCount: Int { items.count - openCount }
}

enum GitLabSections {
    /// 依類型分段：Task、Issue 在前，其他類型依名稱排；段內先列開著的、再列已關閉的，各自新到舊；沒有單的段不出現。
    static func make(_ items: [GitLabItem]) -> [GitLabSection] {
        let grouped = Dictionary(grouping: items, by: \.kind)
        let orderedKinds = grouped.keys.sorted { lhs, rhs in
            if lhs.sortRank != rhs.sortRank { return lhs.sortRank < rhs.sortRank }
            return lhs.title < rhs.title
        }
        return orderedKinds.map { kind in
            let newestFirst = grouped[kind, default: []].sorted {
                if $0.isClosed != $1.isClosed { return !$0.isClosed }
                return $0.updatedAt > $1.updatedAt
            }
            return GitLabSection(kind: kind, items: newestFirst)
        }
    }

    /// `api-v2#68` → `#68`：清單只顯示一個專案，列上只寫編號。
    static func shortReference(of item: GitLabItem) -> String {
        guard let separator = item.ref.lastIndex(of: "#") else { return item.ref }
        return String(item.ref[separator...])
    }
}

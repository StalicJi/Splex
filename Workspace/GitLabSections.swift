import Foundation

/// 同一個類型段裡、同一個專案的單。
struct GitLabProjectGroup: Equatable, Sendable {
    let projectID: Int
    /// 專案名稱，取自單號 `l1-ems#68` 的 `#` 前面。
    let name: String
    let items: [GitLabItem]
}

struct GitLabSection: Equatable, Sendable {
    let kind: GitLabItemKind
    let groups: [GitLabProjectGroup]

    /// 段內所有單，依畫面上的順序（專案一組一組排）。
    var items: [GitLabItem] { groups.flatMap(\.items) }
}

enum GitLabSections {
    /// 依類型分段：Task、Issue 在前，其他類型依名稱排；沒有單的段不出現。
    /// 段內依專案分組：最近有更新的專案排前面（同時間依名稱），組內新到舊。
    static func make(_ items: [GitLabItem]) -> [GitLabSection] {
        let byKind = Dictionary(grouping: items, by: \.kind)
        let orderedKinds = byKind.keys.sorted { lhs, rhs in
            if lhs.sortRank != rhs.sortRank { return lhs.sortRank < rhs.sortRank }
            return lhs.title < rhs.title
        }
        return orderedKinds.map { kind in
            GitLabSection(kind: kind, groups: projectGroups(of: byKind[kind, default: []]))
        }
    }

    private static func projectGroups(of items: [GitLabItem]) -> [GitLabProjectGroup] {
        let groups = Dictionary(grouping: items, by: \.projectID).map { projectID, items in
            let newestFirst = items.sorted { $0.updatedAt > $1.updatedAt }
            return GitLabProjectGroup(projectID: projectID, name: projectName(of: newestFirst[0]), items: newestFirst)
        }
        return groups.sorted { lhs, rhs in
            let lhsLatest = lhs.items[0].updatedAt
            let rhsLatest = rhs.items[0].updatedAt
            if lhsLatest != rhsLatest { return lhsLatest > rhsLatest }
            return lhs.name < rhs.name
        }
    }

    /// `l1-ems#68` → `l1-ems`；沒有 `#` 時整個當成名稱。
    static func projectName(of item: GitLabItem) -> String {
        guard let separator = item.ref.lastIndex(of: "#") else { return item.ref }
        return String(item.ref[..<separator])
    }

    /// `l1-ems#68` → `#68`：專案名稱已經在組標題上，列上只寫編號。
    static func shortReference(of item: GitLabItem) -> String {
        guard let separator = item.ref.lastIndex(of: "#") else { return item.ref }
        return String(item.ref[separator...])
    }
}

import Foundation

/// 變更檔案資料夾樹的一個節點：資料夾（`change` 為 nil）或檔案。
struct GitChangeTreeNode: Equatable, Sendable {
    let name: String
    /// 從 repo 根目錄算起的完整路徑。
    let path: String
    let change: GitFileChange?
    let children: [GitChangeTreeNode]

    var isFolder: Bool { change == nil }
}

/// 把 commit 的變更檔案依路徑排成資料夾樹（Changes 分頁左側）。
enum GitChangeTree {
    /// 資料夾排在檔案前面，各自依名稱排序。`filter` 不分大小寫比對完整路徑（rename 也比對舊路徑），
    /// 符合的檔案保留它所在的上層資料夾；沒有任何符合檔案的資料夾不顯示。
    static func build(_ changes: [GitFileChange], filter: String = "") -> [GitChangeTreeNode] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let matching = query.isEmpty ? changes : changes.filter { change in
            ([change.path] + [change.oldPath].compactMap { $0 }).contains { $0.lowercased().contains(query) }
        }
        return nodes(for: matching.map { ($0.path.split(separator: "/").map(String.init), $0) }, parentPath: "")
    }

    private static func nodes(for entries: [([String], GitFileChange)], parentPath: String) -> [GitChangeTreeNode] {
        var files: [GitChangeTreeNode] = []
        var folders: [String: [([String], GitFileChange)]] = [:]
        for (components, change) in entries {
            guard let first = components.first else { continue }
            if components.count == 1 {
                files.append(GitChangeTreeNode(name: first, path: change.path, change: change, children: []))
            } else {
                folders[first, default: []].append((Array(components.dropFirst()), change))
            }
        }
        let folderNodes = folders.map { name, children in
            let path = parentPath.isEmpty ? name : "\(parentPath)/\(name)"
            return GitChangeTreeNode(name: name, path: path, change: nil, children: nodes(for: children, parentPath: path))
        }
        let byName: (GitChangeTreeNode, GitChangeTreeNode) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return folderNodes.sorted(by: byName) + files.sorted(by: byName)
    }
}

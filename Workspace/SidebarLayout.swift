import Foundation

struct SidebarGroup: Equatable {
    let projectID: ProjectID
    let name: String
    let memberCount: Int
    /// 文件順序的第一個成員（收合時可能被隱藏），拖到群組前面時用它當插入點。
    let firstMember: WorkspaceID
    let isCollapsed: Bool
    /// 成員 `⌘` 編號的範圍，只含 1～9；沒有任何成員有編號時為 nil。
    let shortcutRange: ClosedRange<Int>?
    /// 收合時被隱藏的成員合併後的狀態；展開或沒有隱藏成員時為 nil。
    let hiddenStatus: SessionStatus?
    /// 收合時所有成員中等待使用者的數量（給語音標籤用）；展開時為 0。
    let waitingCount: Int
}

enum SidebarEntry: Equatable {
    case group(SidebarGroup)
    case workspace(WorkspaceID, group: ProjectID?, shortcut: Int?)
}

enum SidebarDrag: Equatable {
    case workspace(WorkspaceID)
    case group(ProjectID)
}

/// `row` 是插入位置（在該列之前，等於列數代表最後），`before` 是文件裡要排在它前面的 Workspace。
struct SidebarDrop: Equatable {
    let row: Int
    let before: WorkspaceID?
}

/// 決定 Sidebar 看得到哪些列，以及哪些拖放合法。全部是沒有副作用的純函式。
enum SidebarLayout {
    private static let maxShortcut = 9

    static func entries(
        workspaces: [WorkspaceModel], projects: [ProjectModel], collapsed: Set<ProjectID>,
        selected: WorkspaceID?, status: (WorkspaceID) -> SessionStatus?
    ) -> [SidebarEntry] {
        // `groups` 會碰檔案系統，整個版面只算一次。
        let members = WorkspaceOrdering.groups(workspaces: workspaces, projects: projects)
        var groupByWorkspace: [WorkspaceID: ProjectID] = [:]
        for (projectID, ids) in members { for id in ids { groupByWorkspace[id] = projectID } }
        let shortcutByWorkspace = Dictionary(
            uniqueKeysWithValues: workspaces.enumerated().map { ($0.element.id, $0.offset + 1 <= maxShortcut ? $0.offset + 1 : nil) })

        var result: [SidebarEntry] = []
        var emitted = Set<ProjectID>()
        for workspace in workspaces {
            let projectID = groupByWorkspace[workspace.id]
            if let projectID {
                guard let ids = members[projectID], let project = projects.first(where: { $0.id == projectID })
                else { continue }
                if emitted.insert(projectID).inserted {
                    let isCollapsed = collapsed.contains(projectID)
                    let keptIDs = isCollapsed
                        ? ids.filter { isKeptWhenCollapsed($0, selected: selected, status: status) } : ids
                    result.append(.group(makeGroup(
                        project: project, ids: ids, keptIDs: keptIDs, isCollapsed: isCollapsed,
                        shortcuts: shortcutByWorkspace, status: status)))
                    result += keptIDs.map { .workspace($0, group: projectID, shortcut: shortcutByWorkspace[$0] ?? nil) }
                }
                continue
            }
            result.append(.workspace(workspace.id, group: nil, shortcut: shortcutByWorkspace[workspace.id] ?? nil))
        }
        return result
    }

    /// 收合時仍要看得到的成員：正在看的，以及需要使用者處理的（WAIT、FAIL）。
    private static func isKeptWhenCollapsed(
        _ id: WorkspaceID, selected: WorkspaceID?, status: (WorkspaceID) -> SessionStatus?
    ) -> Bool {
        id == selected || status(id) == .waiting || status(id) == .failed
    }

    private static func makeGroup(
        project: ProjectModel, ids: [WorkspaceID], keptIDs: [WorkspaceID], isCollapsed: Bool,
        shortcuts: [WorkspaceID: Int?], status: (WorkspaceID) -> SessionStatus?
    ) -> SidebarGroup {
        let memberShortcuts = ids.compactMap { shortcuts[$0] ?? nil }
        let keptSet = Set(keptIDs)
        let hiddenStatuses = ids.filter { !keptSet.contains($0) }.compactMap(status)
        return SidebarGroup(
            projectID: project.id, name: project.name, memberCount: ids.count, firstMember: ids[0],
            isCollapsed: isCollapsed,
            shortcutRange: memberShortcuts.min().flatMap { low in memberShortcuts.max().map { low...$0 } },
            hiddenStatus: isCollapsed ? SessionStatus.summary(of: hiddenStatuses) : nil,
            waitingCount: isCollapsed ? ids.filter { status($0) == .waiting }.count : 0)
    }

    /// 回傳 nil 代表這個位置不能放。
    /// - 成員只能在自己的群組內換位置；
    /// - 外人（獨立 Workspace、別組成員、整個群組）落在別組的成員之間時，改放到那一組的上方或下方，群組才不會被切開；
    /// - 整個群組不能放進自己的範圍。
    /// `before` 永遠不會是被拖動的 Workspace 自己，`WorkspaceOrdering.moving` 才不會找不到插入點。
    static func drop(
        proposedRow: Int, dragging: SidebarDrag, entries: [SidebarEntry], workspaces: [WorkspaceModel]
    ) -> SidebarDrop? {
        guard (0...entries.count).contains(proposedRow) else { return nil }
        let spans = groupSpans(in: entries)

        switch dragging {
        case .workspace(let id):
            guard let ownerGroup = ownerGroup(of: id, in: entries) else { return nil }
            let target: SidebarDrop
            if let ownerID = ownerGroup {
                guard let own = spans.first(where: { $0.group.projectID == ownerID }),
                      proposedRow > own.headerRow, proposedRow <= own.endRow
                else { return nil }
                target = SidebarDrop(row: proposedRow, before: entryID(at: proposedRow, in: entries))
            } else {
                target = retargeted(row: proposedRow, entries: entries, spans: spans)
            }
            guard target.before == id else { return target }
            return SidebarDrop(row: target.row, before: workspaceID(after: id, in: workspaces))
        case .group(let projectID):
            guard let own = spans.first(where: { $0.group.projectID == projectID }),
                  !(own.headerRow...own.endRow).contains(proposedRow)
            else { return nil }
            return retargeted(row: proposedRow, entries: entries, spans: spans)
        }
    }

    /// 群組列與它底下可見成員的列範圍；`endRow` 是最後一個可見成員的下一列。
    private struct GroupSpan {
        let group: SidebarGroup
        let headerRow: Int
        let endRow: Int
    }

    private static func groupSpans(in entries: [SidebarEntry]) -> [GroupSpan] {
        var spans: [GroupSpan] = []
        for (row, entry) in entries.enumerated() {
            guard case .group(let group) = entry else { continue }
            var endRow = row + 1
            while endRow < entries.count, case .workspace(_, group.projectID, _) = entries[endRow] { endRow += 1 }
            spans.append(GroupSpan(group: group, headerRow: row, endRow: endRow))
        }
        return spans
    }

    /// 外層是 nil 代表找不到這個 Workspace；內層是它所屬的群組（獨立 Workspace 為 nil）。
    private static func ownerGroup(of id: WorkspaceID, in entries: [SidebarEntry]) -> ProjectID?? {
        for case .workspace(id, let group, _) in entries { return .some(group) }
        return nil
    }

    /// 該列代表的文件位置：Workspace 列是它自己，群組列是第一個成員，最後一列之後為 nil。
    private static func entryID(at row: Int, in entries: [SidebarEntry]) -> WorkspaceID? {
        guard row < entries.count else { return nil }
        switch entries[row] {
        case .group(let group): return group.firstMember
        case .workspace(let id, _, _): return id
        }
    }

    private static func retargeted(row: Int, entries: [SidebarEntry], spans: [GroupSpan]) -> SidebarDrop {
        guard let span = spans.first(where: { $0.headerRow < row && row < $0.endRow }) else {
            return SidebarDrop(row: row, before: entryID(at: row, in: entries))
        }
        let memberCount = span.endRow - span.headerRow - 1
        // 已經越過一半以上的成員就算下半部。
        if (row - span.headerRow - 1) * 2 <= memberCount {
            return SidebarDrop(row: span.headerRow, before: span.group.firstMember)
        }
        return SidebarDrop(row: span.endRow, before: entryID(at: span.endRow, in: entries))
    }

    private static func workspaceID(after id: WorkspaceID, in workspaces: [WorkspaceModel]) -> WorkspaceID? {
        guard let index = workspaces.firstIndex(where: { $0.id == id }), index + 1 < workspaces.count else { return nil }
        return workspaces[index + 1].id
    }
}

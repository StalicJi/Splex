import Foundation

struct SidebarGroup: Equatable {
    let projectID: ProjectID
    let name: String
    /// 文件順序的全部成員；收合時都沒有列，選取卡片靠它找到被收起來的選取。
    let members: [WorkspaceID]
    let isCollapsed: Bool
    /// 收合時全部成員合併後的狀態（WAIT 優先），顯示在群組列上；展開時為 nil。
    let collapsedStatus: SessionStatus?
    /// 收合時所有成員中等待使用者的數量（給語音標籤用）；展開時為 0。
    let waitingCount: Int

    var memberCount: Int { members.count }
    /// 文件順序的第一個成員（收合時沒有列），拖到群組前面時用它當插入點。
    var firstMember: WorkspaceID { members[0] }
}

enum SidebarEntry: Equatable {
    case group(SidebarGroup)
    case workspace(WorkspaceID, group: ProjectID?, shortcut: Int?)
    /// 緊接在所屬 Workspace 列之後；Workspace 收合隱藏時一起隱藏。
    case ssh(WorkspaceID, SSHEntry)
}

/// 一列上下要不要留白。群組之間只靠留白分開（不畫線），留白算在列高裡。
struct SidebarRowGaps: Equatable {
    /// 群組列上方：和上面的列分開。
    var above = false
    /// 群組最後一列（含最後一個成員的 SSH 列）下方：群組外的下一列才不會看起來像群組的一員。
    var below = false
}

/// 選取卡片在一列裡畫的那一段。選取的 Workspace 有 SSH 列時，卡片從 Workspace 列（上段）一路包到
/// 最後一條 SSH 列（下段），各列各畫一段，接起來是一張卡片。
enum SidebarCardSegment: Equatable {
    /// 卡片只在這一列：上下兩端都是圓角。
    case whole
    case top
    case middle
    case bottom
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

    /// `sshEntries` 只對看得到的 Workspace 呼叫，被收合藏起來的成員不讀。
    /// 選取不影響版面：選取的成員被收起來時，由 `cardSegments` 把卡片畫在群組列上。
    static func entries(
        workspaces: [WorkspaceModel], projects: [ProjectModel], collapsed: Set<ProjectID>,
        status: (WorkspaceID) -> SessionStatus?, sshEntries: (WorkspaceID) -> [SSHEntry] = { _ in [] }
    ) -> [SidebarEntry] {
        let members = WorkspaceOrdering.groups(workspaces: workspaces, projects: projects)
        var groupByWorkspace: [WorkspaceID: ProjectID] = [:]
        for (projectID, ids) in members { for id in ids { groupByWorkspace[id] = projectID } }
        // 任務不佔編號（`WorkspaceOrdering.shortcutOrder`）。
        // 重複的 WorkspaceID（手動編輯過的 workspaces.json）取第一次出現的編號，不能當掉。
        let shortcutByWorkspace = Dictionary(
            WorkspaceOrdering.shortcutOrder(workspaces: workspaces, projects: projects).enumerated()
                .map { ($0.element, $0.offset + 1 <= maxShortcut ? $0.offset + 1 : nil) },
            uniquingKeysWith: { first, _ in first })

        var result: [SidebarEntry] = []
        func appendWorkspace(_ id: WorkspaceID, group: ProjectID?) {
            result.append(.workspace(id, group: group, shortcut: shortcutByWorkspace[id] ?? nil))
            result += sshEntries(id).map { .ssh(id, $0) }
        }
        var emitted = Set<ProjectID>()
        for workspace in workspaces {
            let projectID = groupByWorkspace[workspace.id]
            if let projectID {
                guard let ids = members[projectID], let project = projects.first(where: { $0.id == projectID })
                else { continue }
                if emitted.insert(projectID).inserted {
                    // 收合就整組收起，選取中、WAIT、FAIL 的成員也一樣；誰在等你看群組列的整組狀態。
                    let isCollapsed = collapsed.contains(projectID)
                    result.append(.group(makeGroup(project: project, ids: ids, isCollapsed: isCollapsed, status: status)))
                    if !isCollapsed {
                        for id in ids { appendWorkspace(id, group: projectID) }
                    }
                }
                continue
            }
            appendWorkspace(workspace.id, group: nil)
        }
        return result
    }

    private static func makeGroup(
        project: ProjectModel, ids: [WorkspaceID], isCollapsed: Bool, status: (WorkspaceID) -> SessionStatus?
    ) -> SidebarGroup {
        SidebarGroup(
            projectID: project.id, name: project.name, members: ids, isCollapsed: isCollapsed,
            collapsedStatus: isCollapsed ? SessionStatus.summary(of: ids.compactMap(status)) : nil,
            waitingCount: isCollapsed ? ids.filter { status($0) == .waiting }.count : 0)
    }

    /// 每一列上下的留白，和 `entries` 一一對應。清單第一列是群組列時上方不留；
    /// 群組的下一列是另一個群組列時，最後一列下方不留，由那個群組列上方的留白代替，兩組之間才不會疊成兩倍。
    static func gaps(for entries: [SidebarEntry]) -> [SidebarRowGaps] {
        var result = Array(repeating: SidebarRowGaps(), count: entries.count)
        for span in groupSpans(in: entries) {
            result[span.headerRow].above = span.headerRow > 0
            let isFollowedByGroup = span.endRow < entries.count && isGroup(entries[span.endRow])
            if !isFollowedByGroup { result[span.endRow - 1].below = true }
        }
        return result
    }

    /// 選取卡片在每一列畫哪一段，和 `entries` 一一對應：包住選取的 Workspace 和它的 SSH 列；
    /// 選取的成員被收合藏起來時，卡片畫在它的群組列上（群組列仍然不是選取列）。
    static func cardSegments(for entries: [SidebarEntry], selected: WorkspaceID?) -> [SidebarCardSegment?] {
        var result = [SidebarCardSegment?](repeating: nil, count: entries.count)
        guard let selected else { return result }
        if let row = entries.firstIndex(where: { if case .workspace(selected, _, _) = $0 { true } else { false } }) {
            var lastRow = row
            while lastRow + 1 < entries.count, case .ssh(selected, _) = entries[lastRow + 1] { lastRow += 1 }
            if lastRow == row {
                result[row] = .whole
            } else {
                result[row] = .top
                for middle in row + 1 ..< lastRow { result[middle] = .middle }
                result[lastRow] = .bottom
            }
        } else if let groupRow = entries.firstIndex(where: {
            if case .group(let group) = $0 { group.isCollapsed && group.members.contains(selected) } else { false }
        }) {
            result[groupRow] = .whole
        }
        return result
    }

    private static func isGroup(_ entry: SidebarEntry) -> Bool {
        if case .group = entry { true } else { false }
    }

    /// 回傳 nil 代表這個位置不能放。
    /// - 落在 Workspace 列與它的 SSH 列之間（或 SSH 列彼此之間），改成這些 SSH 列之後，Workspace 和它的 SSH 列才不會被切開；
    /// - 只有一個成員時，拖成員等同拖整組。有多個成員時，成員只能在自己的群組內換位置；
    /// - 獨立 Workspace 或整個群組落在另一組的成員之間時，改放到那一組的上方或下方；
    /// - 拖整組時，原始或調整後的落點在自己的範圍內都不能放。
    /// `before` 永遠不會是被拖動的 Workspace 自己，`WorkspaceOrdering.moving` 才不會找不到插入點。
    static func drop(
        proposedRow: Int, dragging: SidebarDrag, entries: [SidebarEntry], workspaces: [WorkspaceModel]
    ) -> SidebarDrop? {
        guard (0...entries.count).contains(proposedRow) else { return nil }
        let proposedRow = rowAfterSSHRows(from: proposedRow, in: entries)
        let spans = groupSpans(in: entries)

        let drag: SidebarDrag
        if case .workspace(let id) = dragging, let singleton = spans.first(where: {
            !$0.group.isCollapsed && $0.group.memberCount == 1 && $0.group.members.contains(id)
        }) {
            drag = .group(singleton.group.projectID)
        } else {
            drag = dragging
        }

        switch drag {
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
            guard let own = spans.first(where: { $0.group.projectID == projectID }) else { return nil }
            let ownRows = own.headerRow...own.endRow
            guard !ownRows.contains(proposedRow) else { return nil }
            let target = retargeted(row: proposedRow, entries: entries, spans: spans)
            return ownRows.contains(target.row) ? nil : target
        }
    }

    private static func rowAfterSSHRows(from row: Int, in entries: [SidebarEntry]) -> Int {
        var row = row
        while row < entries.count, case .ssh = entries[row] { row += 1 }
        return row
    }

    /// 群組列與它底下可見成員（含成員的 SSH 列）的列範圍；`endRow` 是最後一個可見成員最後一列的下一列。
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
            while endRow < entries.count, belongs(entries[endRow], to: group.projectID) { endRow += 1 }
            spans.append(GroupSpan(group: group, headerRow: row, endRow: endRow))
        }
        return spans
    }

    /// SSH 列一定緊接在所屬的 Workspace 列之後，所以跟在成員後面的 SSH 列就屬於那個成員的群組。
    private static func belongs(_ entry: SidebarEntry, to projectID: ProjectID) -> Bool {
        switch entry {
        case .workspace(_, let group, _): group == projectID
        case .ssh: true
        case .group: false
        }
    }

    /// 外層是 nil 代表找不到這個 Workspace；內層是它所屬的群組（獨立 Workspace 為 nil）。
    private static func ownerGroup(of id: WorkspaceID, in entries: [SidebarEntry]) -> ProjectID?? {
        for case .workspace(id, let group, _) in entries { return .some(group) }
        return nil
    }

    /// 該列代表的文件位置：Workspace 列是它自己，群組列是第一個成員，SSH 列算它後面的下一列，最後一列之後為 nil。
    private static func entryID(at row: Int, in entries: [SidebarEntry]) -> WorkspaceID? {
        guard row < entries.count else { return nil }
        switch entries[row] {
        case .group(let group): return group.firstMember
        case .workspace(let id, _, _): return id
        case .ssh: return entryID(at: row + 1, in: entries)
        }
    }

    private static func retargeted(row: Int, entries: [SidebarEntry], spans: [GroupSpan]) -> SidebarDrop {
        guard let span = spans.first(where: { $0.headerRow < row && row < $0.endRow }) else {
            return SidebarDrop(row: row, before: entryID(at: row, in: entries))
        }
        let rowCount = span.endRow - span.headerRow - 1
        // 已經越過群組內一半以上的列就算下半部。
        if (row - span.headerRow - 1) * 2 <= rowCount {
            return SidebarDrop(row: span.headerRow, before: span.group.firstMember)
        }
        return SidebarDrop(row: span.endRow, before: entryID(at: span.endRow, in: entries))
    }

    private static func workspaceID(after id: WorkspaceID, in workspaces: [WorkspaceModel]) -> WorkspaceID? {
        guard let index = workspaces.firstIndex(where: { $0.id == id }), index + 1 < workspaces.count else { return nil }
        return workspaces[index + 1].id
    }
}

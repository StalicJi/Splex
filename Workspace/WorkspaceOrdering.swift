import Foundation

/// 決定哪些 Workspace 成群，以及它們在文件裡的順序。全部是沒有副作用的純函式。
/// 同一個群組的成員在文件裡必須相鄰，畫面順序、`⌘` 數字與拖拉才不會錯亂。
enum WorkspaceOrdering {
    /// 改關聯的範圍涵蓋 Project 根目錄、子目錄及它的任務 worktree。
    /// 依路徑元件比對，`/a/l1-ems2` 不算在 `/a/l1-ems` 底下。
    nonisolated static func contains(_ workingDirectory: String, in project: ProjectModel) -> Bool {
        let directory = pathComponents(workingDirectory)
        return startsWith(directory, pathComponents(project.rootDirectory)) || isInsideWorktrees(directory, of: project)
    }

    /// 工作目錄在 Project 的 `.worktrees` 資料夾裡，也就是 Splex 任務的 Workspace。
    /// 只看路徑，`WorkspaceManager` 才不用依賴 `TaskManager`。
    nonisolated static func isTaskWorktree(_ workspace: WorkspaceModel, of project: ProjectModel) -> Bool {
        workspace.projectID == project.id && isInsideWorktrees(pathComponents(workspace.workingDirectory), of: project)
    }

    /// `⌘1`～`⌘9` 依這個順序：文件順序去掉任務 Workspace（使用者 2026-11-16 決定任務不佔編號），
    /// 開任務、結束任務都不會推動其他 Workspace 的編號。Sidebar 顯示與選取都用它，兩邊才不會對不上。
    /// 沒有 Project 的任務認不出來，照舊佔編號。
    nonisolated static func shortcutOrder(workspaces: [WorkspaceModel], projects: [ProjectModel]) -> [WorkspaceID] {
        workspaces.filter { workspace in
            !projects.contains { isTaskWorktree(workspace, of: $0) }
        }.map(\.id)
    }

    private nonisolated static func isInsideWorktrees(_ directory: [String], of project: ProjectModel) -> Bool {
        let root = pathComponents(project.rootDirectory)
        guard let name = root.last, root.count > 1 else { return false }
        let worktrees = Array(root.dropLast()) + ["\(name).worktrees"]
        // 目錄已刪除時可能無法解開 symlink，所以也保留組出來的原始路徑。
        if directory.count > worktrees.count && startsWith(directory, worktrees) { return true }
        let resolved = pathComponents(NSString.path(withComponents: worktrees))
        return directory.count > resolved.count && startsWith(directory, resolved)
    }

    private nonisolated static func startsWith(_ path: [String], _ prefix: [String]) -> Bool {
        path.count >= prefix.count && Array(path.prefix(prefix.count)) == prefix
    }

    /// 已連結現存 Project 的 Workspace 依文件順序成組，一個成員也成組。
    nonisolated static func groups(
        workspaces: [WorkspaceModel], projects: [ProjectModel]
    ) -> [ProjectID: [WorkspaceID]] {
        let projectIDs = Set(projects.map(\.id))
        var members: [ProjectID: [WorkspaceID]] = [:]
        for workspace in workspaces {
            guard let projectID = workspace.projectID, projectIDs.contains(projectID) else { continue }
            members[projectID, default: []].append(workspace.id)
        }
        return members
    }

    /// 穩定排序：把成員往第一個成員靠攏，其餘相對順序不變。
    nonisolated static func normalized(
        _ workspaces: [WorkspaceModel], projects: [ProjectModel]
    ) -> [WorkspaceModel] {
        let membersByWorkspace = groupMembership(workspaces: workspaces, projects: projects)
        var emitted = Set<ProjectID>()
        var result: [WorkspaceModel] = []
        for workspace in workspaces {
            guard let projectID = membersByWorkspace[workspace.id] else {
                result.append(workspace)
                continue
            }
            guard emitted.insert(projectID).inserted else { continue }
            result += workspaces.filter { membersByWorkspace[$0.id] == projectID }
        }
        return result
    }

    /// 把 `id` 移到它所屬群組最後一個其他成員的後面；沒有其他成員時維持原樣。
    nonisolated static func joining(
        _ id: WorkspaceID, in workspaces: [WorkspaceModel], projects: [ProjectModel]
    ) -> [WorkspaceModel] {
        guard let joining = workspaces.first(where: { $0.id == id }),
              let projectID = joining.projectID,
              projects.contains(where: { $0.id == projectID }),
              let lastOtherIndex = workspaces.lastIndex(where: { $0.id != id && $0.projectID == projectID })
        else { return workspaces }
        var result = workspaces.filter { $0.id != id }
        let insertionIndex = result.firstIndex { $0.id == workspaces[lastOtherIndex].id }! + 1
        result.insert(joining, at: insertionIndex)
        return normalized(result, projects: projects)
    }

    /// 以整段為單位移動，`before` 為 nil 代表移到最後。段內順序依 `block` 的順序。
    nonisolated static func moving(
        block: [WorkspaceID], before: WorkspaceID?, in workspaces: [WorkspaceModel]
    ) -> [WorkspaceModel] {
        let moved = block.compactMap { id in workspaces.first { $0.id == id } }
        let blockIDs = Set(block)
        var result = workspaces.filter { !blockIDs.contains($0.id) }
        let insertionIndex = before.flatMap { target in result.firstIndex { $0.id == target } } ?? result.count
        result.insert(contentsOf: moved, at: insertionIndex)
        return result
    }

    private nonisolated static func groupMembership(
        workspaces: [WorkspaceModel], projects: [ProjectModel]
    ) -> [WorkspaceID: ProjectID] {
        var membership: [WorkspaceID: ProjectID] = [:]
        for (projectID, ids) in groups(workspaces: workspaces, projects: projects) {
            for id in ids { membership[id] = projectID }
        }
        return membership
    }

    private nonisolated static func pathComponents(_ path: String) -> [String] {
        (WorkspaceManager.canonicalPath(path) as NSString).pathComponents
    }
}

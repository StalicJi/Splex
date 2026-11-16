import Foundation

/// 一個 repo 的未讀：新單張數與未讀留言數，算法和標題列紅圈相同，所以各 repo 加總等於紅圈。
struct IssueProjectUnread: Equatable {
    let source: IssueSource
    /// 第一張單的寫法（大小寫）；比對一律不分大小寫。
    let path: String
    let projectURL: URL?
    let newCount: Int
    let unreadCommentCount: Int
    /// 有未讀的單裡最新的更新時間，選單依它排序。
    let latestActivity: Date

    var total: Int { newCount + unreadCommentCount }

    /// 路徑最後一段，和清單標題列的專案名稱一致。
    var shortName: String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    func matches(path other: String) -> Bool {
        path.caseInsensitiveCompare(other) == .orderedSame
    }

    /// 依 repo 分組（不分大小寫，名稱取第一張單的寫法），只留有未讀的 repo，最近動態新到舊。
    static func make(
        items: [GitLabItem], source: IssueSource,
        isNew: (GitLabItem) -> Bool, unreadCommentCount: (GitLabItem) -> Int
    ) -> [IssueProjectUnread] {
        var order: [String] = []
        var groups: [String: [GitLabItem]] = [:]
        for item in items {
            let key = item.projectPath.lowercased()
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return newestFirst(order.compactMap { key -> IssueProjectUnread? in
            let projectItems = groups[key, default: []]
            let unreadItems = projectItems.filter { isNew($0) || unreadCommentCount($0) > 0 }
            guard let first = projectItems.first, let latest = unreadItems.map(\.updatedAt).max() else { return nil }
            return IssueProjectUnread(
                source: source, path: first.projectPath,
                projectURL: projectItems.lazy.compactMap(\.projectURL).first,
                newCount: unreadItems.filter(isNew).count,
                unreadCommentCount: unreadItems.reduce(0) { $0 + unreadCommentCount($1) },
                latestActivity: latest)
        })
    }

    /// 最近動態新到舊；時間相同時照原本的順序（穩定），兩個來源合併後的順序才固定。
    static func newestFirst(_ projects: [IssueProjectUnread]) -> [IssueProjectUnread] {
        projects.enumerated().sorted { lhs, rhs in
            lhs.element.latestActivity != rhs.element.latestActivity
                ? lhs.element.latestActivity > rhs.element.latestActivity
                : lhs.offset < rhs.offset
        }
        .map(\.element)
    }
}

/// 選單建立當下，一個 Workspace 對到哪個 repo（只看快取，不跑 git）。
struct IssueWorkspaceCandidate: Equatable {
    enum Mapping: Equatable {
        case project(IssueSource, path: String)
        /// 還沒判斷過（沒有快取），背景正在判斷。
        case pending
        /// 不是 repo、作用中窗格是 SSH、或來源沒開：不對應任何 repo。
        case unavailable
    }

    let id: WorkspaceID
    let name: String
    let isTask: Bool
    let mapping: Mapping
}

/// 選單裡一個 repo 項目。
struct IssueUnreadMenuEntry: Equatable {
    enum Target: Equatable {
        case workspace(WorkspaceID)
        /// 還有 Workspace 在判斷中、目前沒對到：點了等判斷完再決定。
        case pending
        case browser(URL)
        /// 沒有對應的 Workspace，也沒有網址可開。
        case unavailable
    }

    let project: IssueProjectUnread
    let title: String
    let subtitle: String
    let target: Target

    /// 「新單 N」；只有未讀留言時為 nil。
    var newItemsText: String? {
        project.newCount > 0 ? "新單 \(project.newCount)" : nil
    }

    /// 「新單 1 · 未讀留言 2」：選單第一行右半與語音名稱。macOS 13 的選單項目沒有系統徽章，數字用文字寫。
    var countText: String {
        let comments = project.unreadCommentCount > 0 ? "未讀留言 \(project.unreadCommentCount)" : nil
        return [newItemsText, comments].compactMap { $0 }.joined(separator: " · ")
    }
}

/// 標題列「我的單」選單的內容：哪些 repo、各自切到哪裡、寫什麼字。純邏輯，Workspace 對應由呼叫端從快取算好。
enum IssueUnreadMenuPlan {
    static func entries(
        projects: [IssueProjectUnread], workspaces: [IssueWorkspaceCandidate], selectedWorkspaceID: WorkspaceID?
    ) -> [IssueUnreadMenuEntry] {
        let titles = displayTitles(of: projects)
        return zip(projects, titles).map { project, title in
            let matches = workspaces.filter {
                guard case .project(let source, let path) = $0.mapping else { return false }
                return source == project.source && project.matches(path: path)
            }
            let target = target(
                for: project, matches: matches, hasPending: workspaces.contains { $0.mapping == .pending },
                selectedWorkspaceID: selectedWorkspaceID)
            return IssueUnreadMenuEntry(
                project: project, title: title,
                subtitle: subtitle(source: project.source, target: target, matchNames: matches.map(\.name)),
                target: target)
        }
    }

    /// 「我的單（⌃⌘G）：l1-ems 2、go-device-simulator 1」；沒有未讀時只有前半。
    static func tooltip(projects: [IssueProjectUnread]) -> String {
        let base = "我的單（⌃⌘G）"
        guard !projects.isEmpty else { return base }
        let parts = zip(projects, displayTitles(of: projects)).map { "\($1) \($0.total)" }
        return base + "：" + parts.joined(separator: "、")
    }

    /// 選取中的 Workspace 對得上就留在原地；否則 Sidebar 順序第一個非任務的（免得跳進審閱中的任務），都是任務才選任務。
    private static func target(
        for project: IssueProjectUnread, matches: [IssueWorkspaceCandidate], hasPending: Bool,
        selectedWorkspaceID: WorkspaceID?
    ) -> IssueUnreadMenuEntry.Target {
        let chosen = matches.first { $0.id == selectedWorkspaceID }
            ?? matches.first { !$0.isTask }
            ?? matches.first
        if let chosen { return .workspace(chosen.id) }
        if hasPending { return .pending }
        return project.projectURL.map(IssueUnreadMenuEntry.Target.browser) ?? .unavailable
    }

    private static func subtitle(source: IssueSource, target: IssueUnreadMenuEntry.Target, matchNames: [String]) -> String {
        let detail: String
        switch target {
        case .workspace: detail = matchNames.joined(separator: "、")
        case .pending: detail = "判斷中…"
        case .browser: detail = "沒有對應的本機 Workspace，在瀏覽器開啟"
        case .unavailable: detail = "沒有對應的本機 Workspace"
        }
        return "\(source.displayName) · \(detail)"
    }

    /// 路徑最後一段；和別的 repo 撞名（不分大小寫）時改寫完整路徑。
    private static func displayTitles(of projects: [IssueProjectUnread]) -> [String] {
        let counts = Dictionary(grouping: projects, by: { $0.shortName.lowercased() }).mapValues(\.count)
        return projects.map { counts[$0.shortName.lowercased(), default: 0] > 1 ? $0.path : $0.shortName }
    }
}

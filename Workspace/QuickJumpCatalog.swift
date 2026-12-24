import Foundation

enum QuickJumpTarget: Equatable {
    case workspace(WorkspaceID)
    case tab(WorkspaceID, TabID)
    case pane(WorkspaceID, PaneID)
    case ssh(WorkspaceID, SSHEntry.ID)

    enum Kind: CaseIterable {
        case workspace, tab, pane, ssh

        var title: String {
            switch self {
            case .workspace: "Workspace"
            case .tab: "Tab"
            case .pane: "窗格"
            case .ssh: "SSH"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .workspace: .workspace
        case .tab: .tab
        case .pane: .pane
        case .ssh: .ssh
        }
    }
}

struct QuickJumpItem: Equatable {
    let target: QuickJumpTarget
    let name: String
    var workspaceName: String?
    var status: SessionStatus?
}

@MainActor
struct QuickJumpCatalog {
    private let items: [QuickJumpItem]

    init(manager: WorkspaceManager) {
        let current = manager.selectedWorkspace?.id
        let workspaces = manager.workspaces.filter { $0.id == current } + manager.workspaces.filter { $0.id != current }
        let entries = workspaces.flatMap { workspace -> [QuickJumpItem] in
            let id = workspace.id
            let workspaceItem = QuickJumpItem(
                target: .workspace(id), name: workspace.name, status: manager.status(ofWorkspace: id))
            let tabs = workspace.tabs.map { tab in
                QuickJumpItem(target: .tab(id, tab.id), name: manager.tabTitle(tab, in: workspace),
                              workspaceName: workspace.name, status: manager.status(of: tab, in: id))
            }
            let panes = workspace.tabs.flatMap { tab in
                tab.layout.paneIDs.compactMap { pane -> QuickJumpItem? in
                    guard let session = tab.paneSessions[pane] else { return nil }
                    let title = manager.terminalTitle(for: session, in: workspace)
                    let name = manager.liveSession(session)?.codingAgent?.headerTitle(from: title) ?? title
                    return QuickJumpItem(target: .pane(id, pane), name: name,
                                         workspaceName: workspace.name, status: manager.status(of: session, in: id))
                }
            }
            let connections = manager.sshEntries(in: id).map { entry in
                QuickJumpItem(target: .ssh(id, entry.id), name: entry.name, workspaceName: workspace.name,
                              status: SessionStatus.summary(of: entry.sessions.map { manager.status(of: $0, in: id) }))
            }
            return [workspaceItem] + tabs + panes + connections
        }
        items = QuickJumpTarget.Kind.allCases.flatMap { kind in entries.filter { $0.target.kind == kind } }
    }

    func results(matching input: String) -> [QuickJumpItem] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return items }
        var prefixes: [QuickJumpItem] = []
        var otherMatches: [QuickJumpItem] = []
        for item in items {
            let name = item.name.lowercased()
            if name.hasPrefix(query) {
                prefixes.append(item)
            } else if Self.containsInOrder(query, in: name) {
                otherMatches.append(item)
            }
        }
        return prefixes + otherMatches
    }

    private static func containsInOrder(_ query: String, in name: String) -> Bool {
        var remaining = query[...]
        for character in name {
            if character == remaining.first {
                remaining = remaining.dropFirst()
                if remaining.isEmpty { return true }
            }
        }
        return false
    }
}

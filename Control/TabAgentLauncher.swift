import Foundation

/// `splex tab new` 的請求；名稱已驗證、目錄已確認存在（由 handler 負責）。
struct TabAgentRequest: Equatable {
    let name: String
    let prompt: String
    let agentType: TaskAgent
    let workingDirectory: String
    /// 只對 codex（`splex tab new --full-access`）。
    var fullAccess = false
}

enum TabAgentLaunchError: Error, Equatable {
    /// 帶目前所有 Tab agent（依 `createdAt` 排序），讓呼叫端列出佔名額的是誰。
    case limitReached([TabAgentModel])
    case codexAlreadyRunning(directory: String)
    case launchFailed(String)
    case requesterWorkspaceMissing
}

/// `tab.new` 的商業規則：名額上限、codex 同目錄檢查、背景開 Tab、建立紀錄。
/// `launch` 從檢查到新增紀錄之間不得有 `await`，整段在 MainActor 一次做完，名額才不會被別的請求插隊。
@MainActor
final class TabAgentLauncher {
    static let limit = 5

    private let workspaces: WorkspaceManager
    private let inspectProcess: (Int32) -> AgentProcess?
    private let now: () -> Date

    init(
        workspaces: WorkspaceManager,
        inspectProcess: @escaping (Int32) -> AgentProcess? = AgentProcess.inspect,
        now: @escaping () -> Date = Date.init
    ) {
        self.workspaces = workspaces
        self.inspectProcess = inspectProcess
        self.now = now
    }

    func launch(_ request: TabAgentRequest, by origin: TaskOrigin) throws(TabAgentLaunchError) -> TabAgentModel {
        let existing = workspaces.tabAgents
        guard existing.count < Self.limit else {
            throw .limitReached(existing.sorted { $0.createdAt < $1.createdAt })
        }
        let directory = WorkspaceManager.canonicalPath(request.workingDirectory)
        if request.agentType == .codex, isCodexActive(in: directory) {
            throw .codexAlreadyRunning(directory: directory)
        }
        let prompt = TabAgentBrief.launchPrompt(description: request.prompt, name: request.name)
        let launch = request.agentType == .codex
            ? CodexFolderTrust.sessionLaunch(
                prompt: prompt, workingDirectory: request.workingDirectory, fullAccess: request.fullAccess)
            : ClaudeBackgroundSession.launch(name: request.name, prompt: prompt)
        let pane: AgentPane
        switch workspaces.openBackgroundTab(
            in: origin.workspaceID, workingDirectory: request.workingDirectory, launch: launch) {
        case .success(let opened): pane = opened
        case .failure(.workspaceNotFound): throw .requesterWorkspaceMissing
        case .failure(.sessionFailed(let reason)): throw .launchFailed(reason)
        }
        let record = TabAgentModel(
            id: TabAgentID(), paneID: pane.pane, name: request.name, agentType: request.agentType,
            workingDirectory: directory, origin: origin, createdAt: now())
        workspaces.addTabAgent(record)
        return record
    }

    /// Tab agent 與部門共用同目錄檢查，包含已執行及剛啟動的 Codex。
    func isCodexActive(in directory: String) -> Bool {
        isCodexRunning(in: directory) || hasLiveCodexTabAgent(in: directory) || hasLaunchingCodexDepartment(in: directory)
    }

    private func hasLaunchingCodexDepartment(in directory: String) -> Bool {
        workspaces.departments?.departments.contains { department in
            guard department.agentType == .codex, let starting = workspaces.launchingDepartmentDirectory(department) else {
                return false
            }
            return WorkspaceManager.canonicalPath(starting) == directory
        } ?? false
    }

    private func isCodexRunning(in directory: String) -> Bool {
        workspaces.workspaces
            .flatMap(\.tabs)
            .flatMap { $0.paneSessions.values }
            .contains { sessionID in
                guard let session = workspaces.liveSession(sessionID), session.codingAgent == .codex,
                      let pid = session.foregroundProcessID, let process = inspectProcess(pid) else { return false }
                return WorkspaceManager.canonicalPath(process.workingDirectory) == directory
            }
    }

    private func hasLiveCodexTabAgent(in directory: String) -> Bool {
        workspaces.tabAgents.contains { tab in
            guard tab.agentType == .codex, WorkspaceManager.canonicalPath(tab.workingDirectory) == directory,
                  let location = workspaces.location(ofTabAgent: tab) else { return false }
            return workspaces.agentPane(ofTabAgent: tab) != nil
                || workspaces.status(of: location.sessionID, in: location.workspaceID) == .running
        }
    }
}

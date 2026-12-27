import Foundation
import os

/// 把控制通道接進 App（spec 6.2）：啟動時拿 `ControlEndpoint.prepare` 的結果，
/// 建 `WorkspaceManager` 前先提供 `sessionEnvironment`（還原的終端機才拿得到 token），
/// `TaskManager` 與主視窗組好之後 `start` 開始服務；結束時 `stop` → 存檔與結束終端機 → `closeSocket`。
///
/// 端點不可用（`.unavailable`）時記下原因，終端機只注入 `SPLEX_CLI` 與 PATH，也不啟動 server。
@MainActor
final class ControlServiceAssembly {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.splex.Splex", category: "Control")

    private let socket: ListeningSocket?
    private let helpersPath: String
    private let processPath: String
    /// handler 與兩個 `AgentWaitCoordinator` 必須共用同一個（以計數決定何時釋放 App Nap 的 activity）。
    private let activity = ProcessActivityHolder()
    private weak var workspaces: WorkspaceManager?
    private var server: ControlServer?
    var socketPath: String? { socket?.path }
    /// 還原終端機時 `WorkspaceManager` 還沒交給這裡，那段期間不清理舊 token：
    /// 否則每發一個新 token 都會把前一個還原的終端機的 token 當成已結束而移除。
    /// `start` 之前沒有 server，不會有人來查 token。
    private lazy var registry = SessionTokenRegistry(isLive: { [weak self] sessionID in
        guard let workspaces = self?.workspaces else { return true }
        return workspaces.liveSession(sessionID) != nil
    })

    init(preparation: ControlEndpoint.Preparation, helpersPath: String, processPath: String) {
        switch preparation {
        case .ready(let socket):
            self.socket = socket
        case .unavailable(let reason):
            socket = nil
            Self.logger.error("控制服務無法使用，終端機不注入 SPLEX_SOCKET 與 SPLEX_SESSION_TOKEN：\(reason, privacy: .public)")
        }
        self.helpersPath = helpersPath
        self.processPath = processPath
    }

    /// 交給 `WorkspaceManager.init`：每次啟動終端機都發新 token（服務中才發）並套用控制用的環境變數。
    var sessionEnvironment: @MainActor (SessionID, [String: String]) -> [String: String] {
        { [weak self] sessionID, environment in
            self?.controlEnvironment(for: sessionID, merging: environment) ?? environment
        }
    }

    /// 在 `TaskManager` 與主視窗之後呼叫；這之前進來的連線在 backlog 排隊。
    func start(workspaces: WorkspaceManager, tasks: TaskManager, window: MainWindowController) {
        self.workspaces = workspaces
        guard let socket, server == nil else { return }
        let tabPaneStatus: (TabAgentModel) -> AgentPaneStatus = { [weak window] in window?.tabAgentPaneStatus(of: $0) ?? .none }
        let agentState = AgentStopState(
            agentPaneStatus: { [weak window] in window?.agentPaneStatus(of: $0) ?? .none },
            workspaceStatus: { [weak workspaces] in workspaces?.status(ofWorkspaceExcludingTabAgents: $0) },
            tabPaneStatus: tabPaneStatus,
            tabSessionStatus: { [weak workspaces] tab in
                guard let workspaces else { return nil }
                return workspaces.location(ofTabAgent: tab).map { workspaces.status(of: $0.sessionID, in: $0.workspaceID) }
            })
        let summaries = AgentSummaries(
            workspaces: workspaces, agentState: agentState, tabPaneStatus: tabPaneStatus,
            tabLastReply: { [weak window] in window?.tabAgentLastReply(of: $0) },
            taskLastReply: { [weak window] in window?.taskLastReply(of: $0) })
        let taskWaits = AgentWaitCoordinator<TaskID, ControlTaskSummary>(
            poll: { tasks.task($0).map(summaries.task) },
            scheduleDeadline: WaitDeadline.scheduleOnMainRunLoop,
            activity: activity)
        let tabWaits = AgentWaitCoordinator<TabAgentID, ControlTabAgentSummary>(
            poll: { workspaces.tabAgent($0).flatMap(summaries.tab) },
            scheduleDeadline: WaitDeadline.scheduleOnMainRunLoop,
            activity: activity)
        // coordinator 由 handler 持有；這裡用弱參考，否則 WorkspaceManager → 這個 closure → coordinator → poll →
        // AgentSummaries → WorkspaceManager 會形成循環。
        workspaces.afterStatusRefresh = { [weak taskWaits, weak tabWaits] in
            taskWaits?.check(now: Date())
            tabWaits?.check(now: Date())
        }
        let handler = ControlCommandHandler(
            registry: registry, workspaces: workspaces, tasks: tasks, summaries: summaries, taskWaits: taskWaits,
            tabWaits: tabWaits, launcher: TabAgentLauncher(workspaces: workspaces),
            closer: TabAgentCloser(workspaces: workspaces, agentState: agentState),
            discarder: TaskDiscarder(tasks: tasks, workspaces: workspaces, agentState: agentState),
            refreshAgents: { [weak window] completion in
                // handler 以 continuation 等 completion，視窗不在時也要呼叫一次。
                guard let window else { return completion() }
                window.refreshAgents(completion: completion)
            },
            log: LoggerControlAuditLog(), activity: activity,
            departmentStatus: { [weak window] in window?.departmentPaneStatus(of: $0) ?? .none })
        let server = ControlServer(socket: socket, handler: handler)
        guard server.start() else {
            // 不留下沒人 accept 的 socket，CLI 才會得到連線被拒（結束碼 3）而不是卡住。
            Self.logger.error("控制服務無法開始接受連線，已關閉 socket")
            closeSocket()
            return
        }
        self.server = server
    }

    /// 停止 accept 並關閉所有連線（等待中的 CLI 看到連線中斷）；socket 留到 `closeSocket` 才關。
    func stop() {
        server?.stop()
        server = nil
    }

    /// 結束流程的最後一步：移除自己的 socket 並釋放 flock，之後另一個 Splex 才能接手服務。
    func closeSocket() {
        socket?.close()
    }

    private func controlEnvironment(for sessionID: SessionID, merging environment: [String: String]) -> [String: String] {
        let token = socket == nil ? nil : registry.issue(for: sessionID)
        return ControlEnvironment.apply(
            to: environment, token: token, socketPath: socket?.path, helpersPath: helpersPath, processPath: processPath)
    }
}

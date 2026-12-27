import Foundation

/// 定時讀取 AI CLI 自己寫的狀態與對話紀錄，對應到所有正在跑 Claude Code 或 Codex 的終端機（不只畫面上的那個）：
/// Claude Code 用 `ClaudeActivityReader`，Codex 用 `CodexActivityReader`。不需要 mod、hook 或改使用者的設定。
/// Codex 的紀錄沒有「等授權」事件，所以 Codex 窗格沒有 WAIT，等授權時靠 Codex 自己送的終端機通知。
///
/// - 窗格標題列用 `badge(for:)` 顯示執行中的子代理數與 WAIT；Inspector 用 `activity(for:)` 顯示細節。
/// - 新出現的提示（主對話在等你、子代理失敗、回答完成）交給 `WorkspaceManager` 進「需要注意」；
///   同一件事只提示一次，使用者看過、清掉之後不會每次讀取又冒出來。主對話不再等待時撤掉還沒看到的等待提示；
///   開始新的一輪（不再閒置）時撤掉上一輪的回答完成。
/// - 第一次對應到某個終端機時，只記下當時已有的提示、不提示：那些多半是很久以前的事，不是剛發生的。
/// - 每一輪都把 claude 是否仍在等你寫給 `WorkspaceManager.setAgentWaiting(_:for:)`：提示看過就清掉，
///   但只要 claude 還在等就維持 WAIT。Codex 沒有等授權的狀態，永遠寫 nil。
@MainActor
final class AgentMonitor {
    /// 狀態變化最多約 1.25 秒（含計時器誤差）反映到畫面；對話紀錄只讀新增的行，每秒讀一次的成本很低。
    static let refreshInterval: TimeInterval = 1

    /// 標題列的計數改變時呼叫，讓畫面重繪。
    var onBadgesChange: (() -> Void)?
    /// 每一輪讀完都呼叫（Inspector 更新經過時間與子代理）。
    var onRefresh: (() -> Void)?
    /// 新出現的「回答完成」提示。使用者正在看、不發提示時也照樣呼叫（任務檢查不看使用者有沒有在看）。
    var onAgentAnswered: ((SessionID, CodingAgent, WorkspaceID) -> Void)?
    /// 每一輪讀到 agent 在工作都呼叫（level 規則，不是狀態轉變）。
    var onAgentWorking: ((SessionID, CodingAgent, WorkspaceID) -> Void)?

    private let manager: WorkspaceManager
    private let reader: ClaudeActivityReader
    private let codexReader: CodexActivityReader
    /// 用 pid 取程序的啟動時間與目錄（Codex 用來找對話）；測試時換成假的，因為假終端機的 pid 不是真的程序。
    private let inspectProcess: (Int32) -> AgentProcess?
    private var timer: Timer?
    private var pendingRead: Task<Void, Never>?
    /// 還沒呼叫的 completion。讀取被下一次 refresh 取代時留給新的那次，讀完一起呼叫。
    private var pendingCompletions: [() -> Void] = []
    private var activities: [SessionID: AgentActivity] = [:]
    private var codexReadFailures: [SessionID: CodexStateDatabase.ReadFailure] = [:]
    private var badges: [SessionID: AgentBadge] = [:]
    /// 每個終端機上次讀到的提示，用來找出新出現的。
    private var knownAlerts: [SessionID: Set<AgentAlert>] = [:]
    /// 上一輪監看的終端機；這一輪不再是監看對象（回到 Shell、換成別的程式）時要清掉它的「仍在等」。
    private var previousTargets: Set<SessionID> = []
    private var previousClaudeJobs: Set<SessionID> = []
    private(set) lazy var departmentChannel: DepartmentChannel? = manager.departments.map { center in
        DepartmentChannel(center: center, workspaces: manager, inspectProcess: inspectProcess) { [weak self] sessionID in
            await self?.readDepartmentActivity(for: sessionID)
        }
    }

    init(
        manager: WorkspaceManager, activitySource: AgentActivitySource,
        inspectProcess: @escaping (Int32) -> AgentProcess? = { AgentProcess.inspect(pid: $0) }
    ) {
        self.manager = manager
        reader = activitySource.claude
        codexReader = activitySource.codex
        self.inspectProcess = inspectProcess
    }

    func badge(for sessionID: SessionID) -> AgentBadge? {
        badges[sessionID]
    }

    func activity(for sessionID: SessionID) -> AgentActivity? {
        activities[sessionID]
    }

    /// 任務 agent 所在窗格的狀態；Sidebar、任務列與控制通道（`AgentStopState`）共用。
    func paneStatus(of task: TaskModel) -> AgentPaneStatus {
        resolve(manager.agentPane(running: task.agentType.codingAgent, in: task.workspaceID))
    }

    /// Tab agent 窗格的狀態；前景已不是紀錄裡的 agent 時是 `.none`。
    func paneStatus(ofTabAgent tab: TabAgentModel) -> AgentPaneStatus {
        resolve(manager.agentPane(ofTabAgent: tab))
    }

    func paneStatus(of department: Department) -> AgentPaneStatus {
        resolve(departmentChannel?.pane(for: department))
    }

    /// 任務 agent 停下來（閒置）時最近一輪完整的回覆，給 `splex task status`／`wait`。
    func lastReply(of task: TaskModel) -> String? {
        idleReply(in: manager.agentPane(running: task.agentType.codingAgent, in: task.workspaceID))
    }

    /// Tab agent 停下來（閒置）時最近一輪完整的回覆，給 `splex tab status`／`wait`。
    func lastReply(ofTabAgent tab: TabAgentModel) -> String? {
        idleReply(in: manager.agentPane(ofTabAgent: tab))
    }

    /// 在忙、讀不到或沒有回覆時是 nil：在忙時手上的是上一輪的回覆，不能當成結果。
    private func idleReply(in pane: AgentPane?) -> String? {
        guard let pane, let activity = activity(for: pane.sessionID), activity.status == .idle else { return nil }
        return activity.lastReply
    }

    private func resolve(_ pane: AgentPane?) -> AgentPaneStatus {
        guard let pane else { return .none }
        return AgentPaneStatus.resolve(
            pane: pane, activity: activity(for: pane.sessionID), unknownDetail: codexReadFailures[pane.sessionID])
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = Self.refreshInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pendingRead?.cancel()
        departmentChannel?.stop()
    }

    /// 立刻讀一次，回傳這個終端機的狀態；讀不到時 nil。
    func refreshedActivity(for sessionID: SessionID) async -> AgentActivity? {
        await withCheckedContinuation { continuation in
            refresh { continuation.resume() }
        }
        return activities[sessionID]
    }

    /// 讀檔在 `ClaudeActivityReader`（actor）裡執行，不佔主執行緒；沒有 Claude Code 終端機時不讀檔。
    func refresh(completion: (() -> Void)? = nil) {
        let targets = agentSessions()
        pendingRead?.cancel()
        if let completion { pendingCompletions.append(completion) }
        let (reader, codexReader) = (reader, codexReader)
        let claudeSources = targets.compactMap(\.source.claude)
        let codexProcesses = targets.compactMap { $0.source.codexPID.flatMap(inspectProcess) }
        pendingRead = Task { [weak self] in
            async let claudeRead = reader.activities(for: claudeSources)
            async let codexRead = codexReader.activities(for: codexProcesses)
            let (claude, codex) = await (claudeRead, codexRead)
            guard let self, !Task.isCancelled else { return }
            var matches: [SessionID: AgentActivity] = [:]
            var failures: [SessionID: CodexStateDatabase.ReadFailure] = [:]
            var agents: [SessionID: CodingAgent] = [:]
            var claudeJobs: Set<SessionID> = []
            for target in targets {
                let sessionID = target.sessionID
                switch target.source {
                case .claude(let source):
                    if case .backgroundJob(let jobID) = source {
                        // 讀檔期間可能已關閉或離開 attach，搬移也可能改變 Workspace。依目前的位置更新資料。
                        guard let workspaceID = self.workspaceID(of: sessionID),
                              let workspace = self.manager.workspace(workspaceID),
                              self.manager.foregroundClaudeJobID(of: sessionID, in: workspace) == jobID else { continue }
                        self.manager.recordClaudeBackgroundSession(
                            jobID, conversationID: claude[source]?.sessionId, for: sessionID, in: workspace)
                        claudeJobs.insert(sessionID)
                    }
                    matches[sessionID] = claude[source]
                    agents[sessionID] = .claude
                case .codex(let pid):
                    matches[sessionID] = codex.activities[pid]
                    failures[sessionID] = codex.failures[pid]
                    agents[sessionID] = .codex
                }
            }
            self.codexReadFailures = failures
            for sessionID in self.previousClaudeJobs.subtracting(claudeJobs) {
                self.manager.withdrawAgentWaiting(for: sessionID)
                self.manager.withdrawAgentAnswered(for: sessionID)
            }
            self.previousClaudeJobs = claudeJobs
            self.apply(matches, targets: agents)
            self.departmentChannel?.scheduleDeliveries(after: matches)
            self.finishPendingCompletions()
        }
    }

    /// 部門貼上前重讀目標。保留同種 agent 的完整清單，讓讀取器保留快取並辨識同目錄的 Codex。
    private func readDepartmentActivity(for sessionID: SessionID) async -> AgentActivity? {
        let targets = agentSessions()
        guard let target = targets.first(where: { $0.sessionID == sessionID }) else { return nil }
        switch target.source {
        case .claude(let source): return await reader.activities(for: targets.compactMap(\.source.claude))[source]
        case .codex(let pid):
            let processes = targets.compactMap { $0.source.codexPID.flatMap(inspectProcess) }
            return await codexReader.activities(for: processes).activities[pid]
        }
    }

    private func finishPendingCompletions() {
        let completions = pendingCompletions
        pendingCompletions = []
        completions.forEach { $0() }
    }

    // MARK: - 私有輔助

    private struct Target {
        enum Source {
            case claude(ClaudeActivityReader.Source)
            case codex(Int32)

            var claude: ClaudeActivityReader.Source? {
                if case .claude(let source) = self { return source }
                return nil
            }

            var codexPID: Int32? {
                if case .codex(let pid) = self { return pid }
                return nil
            }
        }

        let sessionID: SessionID
        let source: Source
    }

    /// 有狀態可讀的 AI CLI：Claude Code 讀登記檔，Codex 用程序啟動時間與目錄找對話。
    static let monitoredAgents: Set<CodingAgent> = [.claude, .codex]

    private func agentSessions() -> [Target] {
        manager.workspaces.flatMap { workspace in
            workspace.tabs.flatMap(\.paneSessions.values).compactMap { sessionID in
                agentTarget(for: sessionID, in: workspace)
            }
        }
    }

    private func agentTarget(for sessionID: SessionID, in workspace: WorkspaceModel) -> Target? {
        guard let session = manager.liveSession(sessionID) else { return nil }
        if let job = manager.foregroundClaudeJobID(of: sessionID, in: workspace) {
            return Target(sessionID: sessionID, source: .claude(.backgroundJob(job)))
        }
        guard let pid = session.foregroundProcessID else { return nil }
        switch session.codingAgent {
        case .claude: return Target(sessionID: sessionID, source: .claude(.process(pid)))
        case .codex: return Target(sessionID: sessionID, source: .codex(pid))
        default: return nil
        }
    }

    private func workspaceID(of sessionID: SessionID) -> WorkspaceID? {
        manager.workspaces.first { $0.sessions[sessionID] != nil }?.id
    }

    private func apply(_ matches: [SessionID: AgentActivity], targets: [SessionID: CodingAgent]) {
        let previous = activities
        activities = matches
        let departmentTurns = departmentChannel?.observe(matches) ?? [:]
        let newBadges = matches.compactMapValues(\.badge)
        // 不再是 Claude Code 的終端機：忘掉它的提示，下次對應到時重新記錄。
        knownAlerts = knownAlerts.filter { targets.keys.contains($0.key) }
        for sessionID in previousTargets.subtracting(targets.keys) {
            manager.setAgentWaiting(nil, for: sessionID)
            manager.setAgentIdle(false, for: sessionID)
        }
        previousTargets = Set(targets.keys)
        for (sessionID, agent) in targets {
            guard let activity = matches[sessionID] else {
                // 讀不到登記檔：Claude Code 已結束，或剛啟動還沒寫出來。忘掉已知的提示，
                // 下次讀到時當成第一次看到，舊的回答與失敗才不會被當成剛發生。
                knownAlerts.removeValue(forKey: sessionID)
                manager.withdrawAgentWaiting(for: sessionID)
                manager.setAgentWaiting(nil, for: sessionID)
                manager.setAgentIdle(false, for: sessionID)
                continue
            }
            manager.setAgentWaiting(agentWaiting(of: activity, agent: agent, sessionID: sessionID), for: sessionID)
            manager.setAgentIdle(activity.isIdle, for: sessionID)
            let turnUpdate = departmentTurns[sessionID]
            let departmentTurn: DepartmentChannel.CompletedTurn? = if case .completed(let completed) = turnUpdate {
                completed
            } else { nil }
            var alerts = activity.alerts(after: previous[sessionID])
            if turnUpdate != nil {
                alerts = alerts.filter { alert in
                    if case .answered = alert { return false }
                    return true
                }
            }
            defer { knownAlerts[sessionID] = alerts }
            // 第一次對應到時 `knownAlerts` 還沒有紀錄會提早結束這一輪，所以在忙的通知要放在那之前。
            if activity.status?.isWorking == true, let workspaceID = workspaceID(of: sessionID) {
                onAgentWorking?(sessionID, agent, workspaceID)
            }
            guard let known = knownAlerts[sessionID] ?? (departmentTurn == nil ? nil : []) else { continue }
            for alert in alerts.subtracting(known).sorted(by: { $0.summary < $1.summary }) {
                manager.raiseAgentAlert(alert, for: sessionID)
                if case .answered = alert, let workspaceID = workspaceID(of: sessionID) {
                    onAgentAnswered?(sessionID, agent, workspaceID)
                }
            }
            if let departmentTurn {
                if departmentTurn.alertsUser { manager.raiseAgentAlert(departmentTurn.alert, for: sessionID) }
                if let workspaceID = workspaceID(of: sessionID) { onAgentAnswered?(sessionID, agent, workspaceID) }
            }
            if !alerts.contains(where: \.isWaiting) {
                manager.withdrawAgentWaiting(for: sessionID)
            }
            if activity.status?.isWorking == true {
                manager.withdrawAgentAnswered(for: sessionID)
            }
        }
        if newBadges != badges {
            badges = newBadges
            onBadgesChange?()
        }
        manager.refreshStatuses()
        onRefresh?()
    }

    /// claude 在等你時回傳在等什麼、從何時開始；Codex 一律 nil。
    /// 舊版 Claude Code 沒有 status 時間時沿用上一輪記下的時間，「已等 N 分鐘」才不會每輪歸零。
    private func agentWaiting(of activity: AgentActivity, agent: CodingAgent, sessionID: SessionID) -> AgentWaiting? {
        guard agent == .claude, case .waiting(let waitingFor) = activity.status else { return nil }
        let since = activity.statusChangedAt ?? manager.agentWaiting(for: sessionID)?.since ?? Date()
        return AgentWaiting(text: AgentActivity.waitingText(waitingFor), since: since)
    }
}

extension AgentAlert {
    var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }
}

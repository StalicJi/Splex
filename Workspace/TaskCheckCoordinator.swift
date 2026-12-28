import Foundation

/// 決定任務檢查要不要跑、每個 Project 一次跑一個任務、結果是否過期與「檢查改了檔案」，
/// 並在步驟邊界透過 `TaskManager` 寫入 `lastCheck`（spec 5）。佇列、過期與失敗附上旗標只存在記憶體（spec 4.4）。
@MainActor
final class TaskCheckCoordinator {
    var onChange: (() -> Void)?

    private let tasks: TaskManager
    private let workspaces: WorkspaceManager
    private let git: TaskGit
    private let logRoot: URL
    private let makeRunner: () -> TaskCheckRunning
    private let agentPaneStatus: (TaskModel) -> AgentPaneStatus
    private let tabAgentPaneStatus: (TabAgentModel) -> AgentPaneStatus
    private let now: () -> Date

    private struct QueueEntry {
        let taskID: TaskID
        /// 手動排入的不看指紋與「自動執行」。
        var isManual: Bool
        var botRequests: [BotCheckRequest] = []
    }

    /// 一個 Project 正在處理的任務：從離開佇列（開始算指紋）到結果寫回為止。
    @MainActor
    private final class ActiveCheck {
        let taskID: TaskID
        let isManual: Bool
        let startedAt: Date
        let botRequests: [BotCheckRequest]
        /// 決定要跑時才建立；指紋沒變而略過時不需要。
        var runner: TaskCheckRunning?
        /// 還在算指紋、尚未決定要不要跑時為 nil。
        var progress: TaskCheckRun?
        var overlapsBotDevelopment = false
        var isStopRequested = false
        /// 執行中又回答完成：不中斷，結束後再排一次（spec 5.3）。停止之後、還在寬限期內收到的回答完成
        /// 就是 spec 5.4 說的「下一次回答完成」，也照樣排。
        var rerunsAfterward = false
        /// `stopAndWait` 等這次執行結束（離開 `activeChecks`）。
        var finishWaiters: [CheckedContinuation<Void, Never>] = []

        init(entry: QueueEntry, startedAt: Date) {
            taskID = entry.taskID
            isManual = entry.isManual
            botRequests = entry.botRequests
            self.startedAt = startedAt
        }
    }

    private struct CheckConfiguration: Equatable {
        let checks: [ProjectCheck]
        let timeoutMinutes: Int

        init(_ settings: ProjectCheckSettings) {
            checks = settings.checks
            timeoutMinutes = settings.timeoutMinutes
        }
    }

    private var queues: [ProjectID: [QueueEntry]] = [:]
    private var activeChecks: [ProjectID: ActiveCheck] = [:]
    private var staleTaskIDs: Set<TaskID> = []
    private var botDevelopingTaskIDs: Set<TaskID> = []
    private var botReusableConfigurations: [TaskID: CheckConfiguration] = [:]
    private var failureAttachedTaskIDs: Set<TaskID> = []
    /// 任務 agent Session 最後一次被看到 `isWorking` 的時間（過期判斷用）。
    private var lastTurnSeenAt: [TaskID: Date] = [:]

    init(
        tasks: TaskManager, workspaces: WorkspaceManager, git: TaskGit, logRoot: URL,
        makeRunner: @escaping () -> TaskCheckRunning = { TaskCheckRunner() },
        agentPaneStatus: @escaping (TaskModel) -> AgentPaneStatus = { _ in .none },
        tabAgentPaneStatus: @escaping (TabAgentModel) -> AgentPaneStatus = { _ in .none },
        now: @escaping () -> Date = Date.init
    ) {
        self.tasks = tasks
        self.workspaces = workspaces
        self.git = git
        self.logRoot = logRoot
        self.makeRunner = makeRunner
        self.agentPaneStatus = agentPaneStatus
        self.tabAgentPaneStatus = tabAgentPaneStatus
        self.now = now
    }

    // MARK: - 觸發

    /// spec 5.2：任務的 agent 窗格回答完成，且任務可以跑、Project 開著自動執行時排入。
    func agentAnswered(session: SessionID, agent: CodingAgent, workspace: WorkspaceID) {
        for task in signaledTasks(session: session, agent: agent, workspace: workspace)
        where canRun(task) && settings(for: task)?.runsAutomatically == true && !worktreeHasBusyAgent(task) {
            enqueue(task.id, isManual: false)
        }
    }

    /// 每一輪輪詢看到任務 agent 在工作都會呼叫（level 規則，不是狀態轉變）。
    func agentStartedTurn(session: SessionID, agent: CodingAgent, workspace: WorkspaceID) {
        for task in signaledTasks(session: session, agent: agent, workspace: workspace) {
            markAgentWorked(task)
        }
    }

    func botStartedWork(_ id: TaskID) {
        guard let task = tasks.task(id) else { return }
        botDevelopingTaskIDs.insert(id)
        activeCheck(for: id)?.check.overlapsBotDevelopment = true
        markAgentWorked(task)
    }

    func botFinishedDevelopment(_ id: TaskID) {
        botDevelopingTaskIDs.remove(id)
    }

    func requestBotCheck(_ id: TaskID) -> BotCheckRequest {
        let request = BotCheckRequest()
        if let refusal = automaticRefusal(for: id) {
            request.finish(refusal)
        } else {
            enqueue(id, isManual: false, botRequest: request)
        }
        return request
    }

    func resolveBotCheckIfInactive(_ request: BotCheckRequest) {
        guard request.result == nil,
              !activeChecks.values.contains(where: { $0.botRequests.contains { $0 === request } }),
              !queues.values.joined().contains(where: { $0.botRequests.contains { $0 === request } })
        else { return }
        request.finish(.stopped)
    }

    private func markAgentWorked(_ task: TaskModel) {
        lastTurnSeenAt[task.id] = now()
        // 已有結論時先標過期，執行中的檢查則等到結束才判斷。
        if Self.isConclusive(task.lastCheck?.outcome) { markStale(task.id) }
    }

    // MARK: - 手動執行與停止

    func toggleRun(_ id: TaskID) {
        guard canToggleRun(id) else { return }
        if isRunningOrQueued(id) { stop(id) } else { enqueue(id, isManual: true) }
    }

    /// 任務沒有對應的檢查或合併進行中時停用（spec 5.4）。
    func canToggleRun(_ id: TaskID) -> Bool {
        guard let task = tasks.task(id), !tasks.isBusy(id) else { return false }
        return isRunningOrQueued(id) || canRun(task)
    }

    func isRunningOrQueued(_ id: TaskID) -> Bool {
        activeCheck(for: id) != nil || queues.values.contains { $0.contains { $0.taskID == id } }
    }

    /// 執行中：送停止（SIGTERM，寬限後 SIGKILL），結果由 runner 記為 cancelled；排隊中：移出佇列，上次結果不動。
    func stop(_ id: TaskID) {
        for projectID in queues.keys {
            removeQueued(in: projectID) { $0 == id }
        }
        if let check = activeCheck(for: id)?.check {
            check.isStopRequested = true
            check.rerunsAfterward = false
            check.runner?.cancel(force: false)
        }
        onChange?()
    }

    /// 停止並等這次執行真的結束（含 SIGTERM 之後的寬限期）才返回。開始合併前用：
    /// 檢查（formatter、會跑 git 的指令）若還在改檔或握著 index.lock，會和 commitAll 互相干擾（spec 5.3）。
    func stopAndWait(_ id: TaskID) async {
        stop(id)
        guard let check = activeCheck(for: id)?.check else { return }
        await withCheckedContinuation { check.finishWaiters.append($0) }
    }

    /// App 結束前同步呼叫（在 `taskManager.flush()` 之前）：直接 SIGKILL，執行中的記為 interrupted。
    func stopAll() {
        for projectID in queues.keys { removeQueued(in: projectID) { _ in true } }
        queues.removeAll()
        for check in activeChecks.values {
            check.botRequests.forEach { $0.finish(.stopped) }
            check.runner?.cancel(force: true)
            guard var run = check.progress else { continue }
            run.outcome = .interrupted
            run.finishedAt = now()
            for index in run.steps.indices where run.steps[index].state == .running { run.steps[index].state = .pending }
            tasks.recordCheck(run, for: check.taskID)
        }
        for projectID in Array(activeChecks.keys) { deactivate(projectID) }
        onChange?()
    }

    /// 任務合併完成、丟棄或只移除紀錄後呼叫：移出佇列、停止執行中的檢查、刪除它的 log 資料夾。
    func tasksDidChange() {
        let existing = Set(tasks.tasks.map(\.id))
        var changed = false
        for projectID in queues.keys {
            let before = queues[projectID]?.count ?? 0
            removeQueued(in: projectID) { !existing.contains($0) }
            changed = changed || queues[projectID]?.count != before
        }
        for (projectID, check) in activeChecks where !existing.contains(check.taskID) {
            check.isStopRequested = true
            check.runner?.cancel(force: false)
            check.botRequests.forEach { $0.finish(.stopped) }
            deactivate(projectID)
            changed = true
            startNextCheck(in: projectID)
        }
        staleTaskIDs.formIntersection(existing)
        botDevelopingTaskIDs.formIntersection(existing)
        botReusableConfigurations = botReusableConfigurations.filter { existing.contains($0.key) }
        failureAttachedTaskIDs.formIntersection(existing)
        lastTurnSeenAt = lastTurnSeenAt.filter { existing.contains($0.key) }
        deleteLogDirectories(keeping: existing)
        if changed { onChange?() }
    }

    // MARK: - 狀態

    func status(of id: TaskID) -> TaskCheckStatus {
        guard let task = tasks.task(id) else {
            return TaskCheckStatus(phase: .none, isStale: false, modifiedPaths: [], steps: [], startedAt: nil, finishedAt: nil)
        }
        let last = task.lastCheck
        if let active = activeCheck(for: id), let run = active.check.progress {
            let step = run.steps.firstIndex { $0.state == .running }
                ?? run.steps.firstIndex { $0.state == .pending } ?? max(run.steps.count - 1, 0)
            return TaskCheckStatus(
                phase: .running(step: step, of: run.steps.count), isStale: false, modifiedPaths: [], steps: run.steps,
                startedAt: run.startedAt, finishedAt: nil)
        }
        if isRunningOrQueued(id) {
            let projectID = queues.first { $0.value.contains { $0.taskID == id } }?.key
            let runningTask = projectID.flatMap { activeChecks[$0]?.taskID }
            return TaskCheckStatus(
                phase: .queued, isStale: false, modifiedPaths: [], steps: last?.steps ?? [],
                startedAt: last?.startedAt, finishedAt: last?.finishedAt, queuedBehind: runningTask)
        }
        let phase: TaskCheckStatus.Phase
        var incompleteReason: TaskCheckStatus.IncompleteReason?
        if settings(for: task)?.hasChecks != true {
            phase = .none
        } else {
            switch last?.outcome {
            case nil: phase = .neverRun
            case .passed: phase = .passed
            case .failed(let step): phase = .failed(step: step)
            case .couldNotStart(let reason): phase = .couldNotStart(reason)
            case .cancelled: (phase, incompleteReason) = (.incomplete, .stopped)
            // 紀錄停在 running 而這裡沒有在執行，代表 App 當掉或被強制結束，比照 App 結束時中斷。
            case .interrupted, .running: (phase, incompleteReason) = (.incomplete, .interrupted)
            }
        }
        return TaskCheckStatus(
            phase: phase, isStale: phase != .none && staleTaskIDs.contains(id), modifiedPaths: last?.modifiedPaths ?? [],
            steps: last?.steps ?? [], startedAt: last?.startedAt, finishedAt: last?.finishedAt,
            incompleteReason: incompleteReason)
    }

    /// spec 5.5 第 3 條：進入審閱或按 ⌘R 時，worktree 內容和檢查結束時不同就標成過期。
    /// 兩邊任一個指紋算不出來時無從比較，維持原狀。
    func refreshStaleness(of id: TaskID) async {
        guard let task = tasks.task(id), let last = task.lastCheck, Self.isConclusive(last.outcome),
              let endFingerprint = last.endFingerprint, !staleTaskIDs.contains(id), activeCheck(for: id) == nil,
              let current = try? await git.worktreeFingerprint(worktree: task.worktreePath),
              current != endFingerprint else { return }
        // 算指紋期間可能已開始新的檢查；只標記同一筆結果。
        guard tasks.task(id)?.lastCheck == last, activeCheck(for: id) == nil else { return }
        markStale(id)
    }

    func logURL(for id: TaskID, step: Int) -> URL? {
        let steps = activeCheck(for: id)?.check.progress?.steps ?? tasks.task(id)?.lastCheck?.steps ?? []
        guard steps.indices.contains(step) else { return nil }
        let url = logDirectory(for: id)
            .appendingPathComponent(TaskCheckPlan.logFileName(step: step, checkID: steps[step].checkID))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - 貼到 agent 時附上檢查失敗

    func attachesFailure(_ id: TaskID) -> Bool {
        failureAttachedTaskIDs.contains(id)
    }

    func setAttachesFailure(_ attaches: Bool, for id: TaskID) {
        if attaches { failureAttachedTaskIDs.insert(id) } else { failureAttachedTaskIDs.remove(id) }
        onChange?()
    }

    func failureFeedback(for id: TaskID) -> CheckFailureFeedback? {
        guard attachesFailure(id), let task = tasks.task(id), let last = task.lastCheck,
              case .failed(let index) = last.outcome, last.steps.indices.contains(index) else { return nil }
        let step = last.steps[index]
        switch step.state {
        case .failed(let exitCode):
            return CheckFailureFeedback(
                name: step.name, command: step.command, exitCode: exitCode, timeoutMinutes: nil, outputTail: step.outputTail)
        case .timedOut:
            // 紀錄裡沒有當時的逾時設定，用目前的設定。
            let minutes = settings(for: task)?.timeoutMinutes ?? ProjectCheckSettings().timeoutMinutes
            return CheckFailureFeedback(
                name: step.name, command: step.command, exitCode: nil, timeoutMinutes: minutes, outputTail: step.outputTail)
        case .pending, .running, .passed, .skipped:
            return nil
        }
    }

    func didPasteFeedback(for id: TaskID) {
        failureAttachedTaskIDs.remove(id)
        onChange?()
    }

    // MARK: - 佇列

    private func removeQueued(in projectID: ProjectID, matching removal: (TaskID) -> Bool) {
        queues[projectID]?.removeAll { entry in
            guard removal(entry.taskID) else { return false }
            entry.botRequests.forEach { $0.finish(.stopped) }
            return true
        }
    }

    private func automaticRefusal(for id: TaskID) -> BotCheckOutcome? {
        guard let task = tasks.task(id), !tasks.isBusy(id), task.state == .working || task.state == .reviewing else {
            return .couldNotStart("任務目前無法執行檢查。")
        }
        guard let settings = settings(for: task), settings.hasChecks else { return .unconfigured }
        return settings.runsAutomatically ? nil : .automaticDisabled
    }

    private func enqueue(_ id: TaskID, isManual: Bool, botRequest: BotCheckRequest? = nil) {
        guard let task = tasks.task(id), let projectID = workspaces.project(forRepository: task.repositoryRoot)?.id else {
            botRequest?.finish(.unconfigured)
            return
        }
        if botRequest == nil, let active = activeChecks[projectID], active.taskID == id {
            active.rerunsAfterward = true
            return
        }
        if let index = queues[projectID]?.firstIndex(where: { $0.taskID == id }) {
            if isManual { queues[projectID]?[index].isManual = true }
            if let botRequest { queues[projectID]?[index].botRequests.append(botRequest) }
            return
        }
        queues[projectID, default: []].append(QueueEntry(
            taskID: id, isManual: isManual, botRequests: botRequest.map { [$0] } ?? []))
        startNextCheck(in: projectID)
        onChange?()
    }

    /// 輪到時重新判斷能不能跑（spec 5.3：排隊期間改了設定或開始合併），不成立就移出。
    private func startNextCheck(in projectID: ProjectID) {
        while activeChecks[projectID] == nil, let entry = queues[projectID]?.first {
            queues[projectID]?.removeFirst()
            let refusal = automaticRefusal(for: entry.taskID)
            if let refusal { entry.botRequests.forEach { $0.finish(refusal) } }
            guard let task = tasks.task(entry.taskID), canRun(task), entry.isManual || refusal == nil else { continue }
            let check = ActiveCheck(entry: entry, startedAt: now())
            check.overlapsBotDevelopment = botDevelopingTaskIDs.contains(entry.taskID)
            activeChecks[projectID] = check
            Task { await self.perform(check, in: projectID) }
        }
        if queues[projectID]?.isEmpty == true { queues[projectID] = nil }
    }

    private func perform(_ check: ActiveCheck, in projectID: ProjectID) async {
        guard !check.isStopRequested else { return release(check, in: projectID) }
        guard let task = tasks.task(check.taskID) else {
            return release(check, in: projectID, outcome: .couldNotStart("找不到任務。"))
        }
        guard Self.directoryExists(task.worktreePath) else {
            return finishWithoutRunning(check, task: task, in: projectID)
        }
        // spec 6.2：算不出指紋時照常執行，指紋記為 nil（下一次一律視為有變更）。
        let startFingerprint = try? await git.worktreeFingerprint(worktree: task.worktreePath)
        guard isActive(check, in: projectID), !check.isStopRequested else { return release(check, in: projectID) }
        let refusal = automaticRefusal(for: check.taskID)
        if let refusal { check.botRequests.forEach { $0.finish(refusal) } }
        guard let current = tasks.task(check.taskID), let settings = settings(for: current), settings.hasChecks,
              check.isManual || check.botRequests.isEmpty || refusal == nil else {
            return release(check, in: projectID)
        }
        // spec 5.2：內容和上次有結論的檢查結束時一樣，結果仍然成立，不必重跑。
        // Bot 只沿用這次啟動後確認未與開發重疊、且與目前設定相同的結果。
        let configuration = CheckConfiguration(settings)
        let requiresKnownResult = current.botName != nil || !check.botRequests.isEmpty
        if !check.isManual, (!requiresKnownResult || botReusableConfigurations[current.id] == configuration),
           let startFingerprint, let last = current.lastCheck,
           last.endFingerprint == startFingerprint, Self.isConclusive(last.outcome) {
            // Ruling 8：過期的意思是「之後又有變更」；內容沒變，結果仍然有效，清掉過期標記。
            // 但算指紋期間 agent 又被看到在工作時，剛算的指紋已不代表現在的內容，不清。
            // 「附上檢查失敗」不跟著恢復（Ruling 11）：使用者可能已手動取消勾選，分不出來。
            let isStale = check.overlapsBotDevelopment || agentWorked(during: check)
            if !isStale { staleTaskIDs.remove(current.id) }
            return release(check, in: projectID, outcome: .reused(last), isStale: isStale)
        }

        let plan = makePlan(for: current, settings: settings)
        botReusableConfigurations[current.id] = nil
        staleTaskIDs.remove(current.id)
        failureAttachedTaskIDs.remove(current.id)
        record(TaskCheckRun(
            startFingerprint: startFingerprint, endFingerprint: nil, startedAt: check.startedAt, finishedAt: nil,
            steps: Self.pendingSteps(of: plan), outcome: .running), of: check, in: projectID)
        let runner = makeRunner()
        check.runner = runner
        if check.isStopRequested { runner.cancel(force: false) }
        let result = await runner.run(plan, startFingerprint: startFingerprint) { [weak self] progress in
            guard let self else { return }
            record(normalized(progress, of: check), of: check, in: projectID)
        }
        guard isActive(check, in: projectID) else { return }
        await finish(check, result: normalized(result, of: check), worktree: current.worktreePath,
                     configuration: configuration, in: projectID)
    }

    /// 結果寫回，判斷過期與「檢查改了檔案」（spec 5.5）。
    private func finish(
        _ check: ActiveCheck, result: TaskCheckRun, worktree: String, configuration: CheckConfiguration, in projectID: ProjectID
    ) async {
        var run = result
        if Self.isConclusive(run.outcome) {
            run.endFingerprint = try? await git.worktreeFingerprint(worktree: worktree)
            if let start = run.startFingerprint, let end = run.endFingerprint, start != end {
                // 失敗時沒有路徑可列，`modifiedPaths` 留空。
                run.modifiedPaths = (try? await git.changedPaths(from: start, to: end, worktree: worktree)) ?? []
            }
        }
        guard isActive(check, in: projectID) else { return }
        run.finishedAt = now()
        // 檢查期間（含排隊後算指紋到現在）agent 被看到在工作：worktree 的變化可能來自 agent，
        // 結果不代表最後的內容，標成過期；涵蓋 spec 5.5 第 1、2 條在執行期間發生的情況。
        // 反之 agent 沒動過，開始與結束的指紋不同就只可能是檢查自己改了檔案（lockfile、formatter），
        // 這時不算過期，記下 `modifiedPaths` 讓使用者知道合併時會一起帶入。
        let isStale = Self.isConclusive(run.outcome) && (check.overlapsBotDevelopment || agentWorked(during: check))
        if isStale { run.modifiedPaths = [] }
        if Self.isConclusive(run.outcome), !check.overlapsBotDevelopment {
            botReusableConfigurations[check.taskID] = configuration
        }
        tasks.recordCheck(run, for: check.taskID)
        if isStale { staleTaskIDs.insert(check.taskID) }
        // 失敗預設附上；過期的失敗可能已被 agent 修好，不附上（spec 4.4）。
        if case .failed = run.outcome, !isStale { failureAttachedTaskIDs.insert(check.taskID) }
        let outcome: BotCheckOutcome = switch run.outcome {
        case .couldNotStart(let reason): .couldNotStart(reason)
        case .cancelled, .interrupted: .stopped
        default: .finished(run)
        }
        release(check, in: projectID, outcome: outcome, isStale: isStale)
    }

    /// worktree 不見時不呼叫 runner，直接記為無法開始；舊的 log 已不屬於這筆結果，一起刪掉。
    private func finishWithoutRunning(_ check: ActiveCheck, task: TaskModel, in projectID: ProjectID) {
        let steps = settings(for: task).map { Self.pendingSteps(of: makePlan(for: task, settings: $0)) } ?? []
        botReusableConfigurations[task.id] = nil
        staleTaskIDs.remove(task.id)
        failureAttachedTaskIDs.remove(task.id)
        try? FileManager.default.removeItem(at: logDirectory(for: task.id))
        let reason = "找不到 worktree：\(task.worktreePath)"
        tasks.recordCheck(TaskCheckRun(
            startFingerprint: nil, endFingerprint: nil, startedAt: check.startedAt, finishedAt: now(), steps: steps,
            outcome: .couldNotStart(reason: reason)), for: task.id)
        release(check, in: projectID, outcome: .couldNotStart(reason))
    }

    private func record(_ run: TaskCheckRun, of check: ActiveCheck, in projectID: ProjectID) {
        guard isActive(check, in: projectID) else { return }
        check.progress = run
        tasks.recordCheck(run, for: check.taskID)
        onChange?()
    }

    private func release(
        _ check: ActiveCheck, in projectID: ProjectID, outcome: BotCheckOutcome = .stopped, isStale: Bool = false
    ) {
        guard isActive(check, in: projectID) else { return }
        check.botRequests.forEach {
            $0.finish(check.isStopRequested ? .stopped : outcome, isStale: !check.isStopRequested && isStale)
        }
        deactivate(projectID)
        if check.rerunsAfterward, queues[projectID]?.contains(where: { $0.taskID == check.taskID }) != true {
            queues[projectID, default: []].append(QueueEntry(taskID: check.taskID, isManual: false))
        }
        startNextCheck(in: projectID)
        onChange?()
    }

    // MARK: - 輔助

    /// 訊號對應到的任務：任務自己的 agent 窗格，加上工作目錄在任務 worktree 底下的 Tab agent 窗格
    /// （Tab agent 可能開在任何 Workspace，所以看它紀錄的工作目錄，不看它所在的 Workspace；spec 6.7）。
    private func signaledTasks(session: SessionID, agent: CodingAgent, workspace: WorkspaceID) -> [TaskModel] {
        var matched: [TaskModel] = []
        if let task = tasks.task(forWorkspace: workspace), agent == task.agentType.codingAgent,
           workspaces.agentPane(running: agent, in: workspace)?.sessionID == session {
            matched.append(task)
        }
        for task in tasks.tasks where !matched.contains(where: { $0.id == task.id }) {
            let hasSignalingTabAgent = workspaces.tabAgents(under: task.worktreePath).contains {
                $0.agentType.codingAgent == agent && workspaces.agentPane(ofTabAgent: $0)?.sessionID == session
            }
            if hasSignalingTabAgent { matched.append(task) }
        }
        return matched
    }

    /// 任務 agent 或 worktree 裡的任一個 Tab agent 還在忙：先不跑檢查，等最後一個停下來的回答完成訊號。
    private func worktreeHasBusyAgent(_ task: TaskModel) -> Bool {
        agentPaneStatus(task) == .busy
            || workspaces.tabAgents(under: task.worktreePath).contains { tabAgentPaneStatus($0) == .busy }
    }

    /// spec 5.2 第 2、3 條（不含「自動執行」）：任務在進行或審閱中、沒有在合併、Project 有檢查。
    private func canRun(_ task: TaskModel) -> Bool {
        (task.state == .working || task.state == .reviewing) && !tasks.isBusy(task.id)
            && settings(for: task)?.hasChecks == true
    }

    private func settings(for task: TaskModel) -> ProjectCheckSettings? {
        workspaces.project(forRepository: task.repositoryRoot)?.checkSettings
    }

    private func activeCheck(for id: TaskID) -> (projectID: ProjectID, check: ActiveCheck)? {
        activeChecks.first { $0.value.taskID == id }.map { ($0.key, $0.value) }
    }

    private func isActive(_ check: ActiveCheck, in projectID: ProjectID) -> Bool {
        activeChecks[projectID] === check
    }

    /// 移出執行中，並讓 `stopAndWait` 返回。
    private func deactivate(_ projectID: ProjectID) {
        let check = activeChecks.removeValue(forKey: projectID)
        check?.finishWaiters.forEach { $0.resume() }
        check?.finishWaiters = []
    }

    /// 從這次開始（離開佇列）到現在，任務 agent 是否被看到在工作。
    private func agentWorked(during check: ActiveCheck) -> Bool {
        lastTurnSeenAt[check.taskID].map { $0 >= check.startedAt } ?? false
    }

    private func markStale(_ id: TaskID) {
        guard !staleTaskIDs.contains(id) else { return }
        staleTaskIDs.insert(id)
        failureAttachedTaskIDs.remove(id)
        onChange?()
    }

    private func makePlan(for task: TaskModel, settings: ProjectCheckSettings) -> TaskCheckPlan {
        TaskCheckPlan(
            worktree: task.worktreePath,
            steps: settings.checks.map { TaskCheckPlan.Step(checkID: $0.id, name: $0.name, command: $0.command) },
            timeout: TimeInterval(settings.timeoutMinutes * 60),
            environment: workspaces.checkEnvironment(forWorkspace: task.workspaceID),
            logDirectory: logDirectory(for: task.id))
    }

    /// 開始時間與指紋以 coordinator 為準（注入的時鐘），runner 回報的只取步驟與結果。
    private func normalized(_ run: TaskCheckRun, of check: ActiveCheck) -> TaskCheckRun {
        TaskCheckRun(
            startFingerprint: check.progress?.startFingerprint, endFingerprint: run.endFingerprint,
            startedAt: check.startedAt, finishedAt: run.finishedAt, steps: run.steps, outcome: run.outcome,
            modifiedPaths: run.modifiedPaths)
    }

    private func logDirectory(for id: TaskID) -> URL {
        logRoot.appendingPathComponent(id.rawValue.uuidString, isDirectory: true)
    }

    /// 只刪以任務 ID 命名、但任務已不存在的資料夾。
    private func deleteLogDirectories(keeping existing: Set<TaskID>) {
        let keptNames = Set(existing.map(\.rawValue.uuidString))
        let items = (try? FileManager.default.contentsOfDirectory(at: logRoot, includingPropertiesForKeys: nil)) ?? []
        for item in items where UUID(uuidString: item.lastPathComponent) != nil && !keptNames.contains(item.lastPathComponent) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    private static func pendingSteps(of plan: TaskCheckPlan) -> [TaskCheckStep] {
        plan.steps.map { TaskCheckStep(checkID: $0.checkID, name: $0.name, command: $0.command, state: .pending) }
    }

    private static func isConclusive(_ outcome: TaskCheckOutcome?) -> Bool {
        switch outcome {
        case .passed, .failed: true
        default: false
        }
    }

    private static func directoryExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

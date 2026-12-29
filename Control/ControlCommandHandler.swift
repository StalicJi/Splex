import Foundation
import os

/// 一次 `task.new`、`task.discard`、`tab.new` 或 `tab.close` 的稽核紀錄（Agent CLI spec 5「上限與開啟者」、Tab agent CLI spec 5「稽核」）。
struct ControlAuditEntry: Equatable {
    enum Kind: String {
        case task, taskDiscard, tab, tabClose
    }

    let kind: Kind
    let requester: SessionID
    /// 發出請求的終端機所在的 Workspace 名稱（請求當下）。
    let openerWorkspaceName: String
    /// 連線對方的 pid；由 socket server 補上，handler 不知道時為 nil。
    var peerPID: Int32?
    let name: String
    let prompt: String
    let agentType: TaskAgent
    /// 只有建立成功的任務有 branch。
    let branch: String?
    let outcome: String
    /// 成功開啟，或要求關閉的 Tab agent 窗格；任務與被拒絕的 `tab.new` 沒有。
    var paneID: PaneID? = nil
    /// `task.new`／`tab.new` 要求 codex 不經授權、沒有沙箱（`--full-access`）。
    var fullAccess = false
}

@MainActor
protocol ControlAuditLog {
    func record(_ entry: ControlAuditEntry)
}

/// 寫進系統記錄（category `Control`），任務合併或丟棄、Tab 關掉後仍查得到；描述以 private 記錄。
struct LoggerControlAuditLog: ControlAuditLog {
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.splex.Splex", category: "Control")

    func record(_ entry: ControlAuditEntry) {
        let peer = entry.peerPID.map(String.init) ?? "-"
        switch entry.kind {
        case .task:
            logger.notice("""
                task.new requester=\(entry.requester.description, privacy: .public) \
                opener=\(entry.openerWorkspaceName, privacy: .public) peer=\(peer, privacy: .public) \
                name=\(entry.name, privacy: .public) agentType=\(entry.agentType.rawValue, privacy: .public) branch=\(entry.branch ?? "-", privacy: .public) \
                fullAccess=\(entry.fullAccess, privacy: .public) \
                outcome=\(entry.outcome, privacy: .public) prompt=\(entry.prompt, privacy: .private)
                """)
        case .taskDiscard:
            logger.notice("""
                task.discard requester=\(entry.requester.description, privacy: .public) \
                opener=\(entry.openerWorkspaceName, privacy: .public) peer=\(peer, privacy: .public) \
                name=\(entry.name, privacy: .public) agentType=\(entry.agentType.rawValue, privacy: .public) branch=\(entry.branch ?? "-", privacy: .public) \
                outcome=\(entry.outcome, privacy: .public)
                """)
        case .tab:
            let pane = entry.paneID?.description ?? "-"
            logger.notice("""
                tab.new requester=\(entry.requester.description, privacy: .public) \
                opener=\(entry.openerWorkspaceName, privacy: .public) peer=\(peer, privacy: .public) \
                name=\(entry.name, privacy: .public) agentType=\(entry.agentType.rawValue, privacy: .public) pane=\(pane, privacy: .public) \
                fullAccess=\(entry.fullAccess, privacy: .public) \
                outcome=\(entry.outcome, privacy: .public) prompt=\(entry.prompt, privacy: .private)
                """)
        case .tabClose:
            let pane = entry.paneID?.description ?? "-"
            logger.notice("""
                tab.close requester=\(entry.requester.description, privacy: .public) \
                opener=\(entry.openerWorkspaceName, privacy: .public) peer=\(peer, privacy: .public) \
                name=\(entry.name, privacy: .public) agentType=\(entry.agentType.rawValue, privacy: .public) pane=\(pane, privacy: .public) \
                outcome=\(entry.outcome, privacy: .public)
                """)
        }
    }
}

/// 轉換層：token → 請求者的終端機 → 呼叫 `TaskManager`／`TabAgentLauncher`／`AgentWaitCoordinator` → `ControlResponse`
/// （Agent CLI spec 6.1、6.3–6.5；Tab agent CLI spec 4.6、6.3–6.5）。
///
/// 規則都在這裡再檢查一次（名稱、基底、描述大小、工作目錄、ID 種類），不信任 CLI 已經擋過。
@MainActor
final class ControlCommandHandler {
    private static let unauthorizedMessage = "這個終端機沒有 Splex 的授權，請在 Splex 開啟的終端機裡執行。"
    private static let invalidBaseMessage = "基底必須是主工作目錄的本機 branch，不能用任務 branch；子任務一律從主工作目錄的 branch 分出。"
    private static let maxNameLength = 100

    /// 發出請求的終端機：token 對應的 Session 所在的 Workspace 與窗格。
    private struct Requester {
        let sessionID: SessionID
        let workspaceID: WorkspaceID
        let paneID: PaneID
        let workspaceName: String

        var origin: TaskOrigin { TaskOrigin(workspaceID: workspaceID, paneID: paneID, workspaceName: workspaceName) }
    }

    /// `task.new`／`tab.new` 的參數，加上請求的 cwd 與連線對方的 pid（稽核用）。
    private struct NewRequest<Arguments> {
        let arguments: Arguments
        let cwd: String
        let peerPID: Int32?
    }

    /// 處理途中決定拒絕；原樣回給 CLI。
    private struct Rejection: Error {
        let code: ControlErrorCode
        let message: String

        var response: ControlResponse { .failure(code, message) }
    }

    /// `task.*` 與 `tab.*` 各自的 ID：錯誤訊息的用語，以及拿錯種類時的提示（spec 4.6）。
    private enum IDKind {
        case task, tab

        var other: IDKind {
            switch self {
            case .task: .tab
            case .tab: .task
            }
        }

        func malformedMessage(_ text: String) -> String {
            switch self {
            case .task: "任務 ID 必須是完整的 UUID：\(text)"
            case .tab: "Tab agent ID 必須是完整的 UUID：\(text)"
            }
        }

        var waitCountMessage: String {
            switch self {
            case .task: "task.wait 需要 1–\(ControlProtocol.maxWaitIDs) 個任務 ID。"
            case .tab: "tab.wait 需要 1–\(ControlProtocol.maxWaitIDs) 個 Tab agent ID。"
            }
        }

        /// `ids` 其實是這個種類的 ID，請改用這個種類的指令。
        func misusedMessage(_ ids: String) -> String {
            switch self {
            case .task: "\(ids) 是任務 ID，請用 splex task status／wait"
            case .tab: "\(ids) 是 Tab agent ID，請用 splex tab status／wait"
            }
        }
    }

    private let registry: SessionTokenRegistry
    private let workspaces: WorkspaceManager
    private let tasks: TaskManager
    private let summaries: AgentSummaries
    private let taskWaits: AgentWaitCoordinator<TaskID, ControlTaskSummary>
    private let tabWaits: AgentWaitCoordinator<TabAgentID, ControlTabAgentSummary>
    private let launcher: TabAgentLauncher
    private let closer: TabAgentCloser
    private let discarder: TaskDiscarder
    private let refreshAgents: (@escaping () -> Void) -> Void
    private let log: ControlAuditLog
    private let activity: ActivityHolding

    /// `activity` 要和兩個 `AgentWaitCoordinator` 共用同一個 `ProcessActivityHolder`（以計數決定何時釋放）。
    init(
        registry: SessionTokenRegistry, workspaces: WorkspaceManager, tasks: TaskManager, summaries: AgentSummaries,
        taskWaits: AgentWaitCoordinator<TaskID, ControlTaskSummary>,
        tabWaits: AgentWaitCoordinator<TabAgentID, ControlTabAgentSummary>, launcher: TabAgentLauncher, closer: TabAgentCloser,
        discarder: TaskDiscarder, refreshAgents: @escaping (@escaping () -> Void) -> Void, log: ControlAuditLog, activity: ActivityHolding
    ) {
        self.registry = registry
        self.workspaces = workspaces
        self.tasks = tasks
        self.summaries = summaries
        self.taskWaits = taskWaits
        self.tabWaits = tabWaits
        self.launcher = launcher
        self.closer = closer
        self.discarder = discarder
        self.refreshAgents = refreshAgents
        self.log = log
        self.activity = activity
    }

    func handle(_ request: ControlRequest) async -> ControlResponse {
        let requester: Requester
        do {
            requester = try authorize(request)
        } catch {
            return Self.rejection(for: error).response
        }
        switch request.command {
        case .taskNew(let arguments):
            return await createTask(NewRequest(arguments: arguments, cwd: request.cwd, peerPID: request.peerPID), by: requester)
        case .taskList:
            return .tasks(tasks.tasks.filter { $0.botName == nil }.map(currentSummary))
        case .taskStatus(let id):
            return taskStatus(id)
        case .taskDiscard(let id):
            return await discardTask(id, peerPID: request.peerPID, by: requester)
        case .tabNew(let arguments):
            return openTab(NewRequest(arguments: arguments, cwd: request.cwd, peerPID: request.peerPID), by: requester)
        case .tabList:
            return .tabAgents(workspaces.tabAgents.sorted { $0.createdAt < $1.createdAt }.compactMap { summaries.tab($0)?.summary })
        case .tabStatus(let id):
            return tabStatus(id)
        case .tabClose(let id):
            return await closeTab(id, peerPID: request.peerPID, by: requester)
        case .taskWait, .tabWait:
            return await startWait(request).1.value
        }
    }

    /// 檢查 ID 後先讓 `AgentMonitor` 立刻讀一次，再交給該種類的 `AgentWaitCoordinator` 登記；
    /// 回傳的 WaiterID 給 server 斷線時取消用。請求不合格時沒有 WaiterID，結果 Task 直接帶著錯誤回應。
    func startWait(_ request: ControlRequest) async -> (UUID?, Task<ControlResponse, Never>) {
        do {
            _ = try authorize(request)
            switch request.command {
            case .taskWait(let rawIDs, let timeout):
                let ids = try validatedWaitIDs(rawIDs, kind: .task).map { TaskID($0) }
                let seconds = try Self.validatedTimeout(timeout)
                try rejectBotTasks(ids)
                return try await register(ids, spelledAs: rawIDs, timeout: seconds, in: taskWaits, validate: {
                    try self.rejectBotTasks(ids)
                }) {
                    .wait(ControlWaitResult(tasks: $0.summaries, gone: $0.gone, timedOut: $0.timedOut))
                }
            case .tabWait(let rawIDs, let timeout):
                let ids = try validatedWaitIDs(rawIDs, kind: .tab).map { TabAgentID($0) }
                let seconds = try Self.validatedTimeout(timeout)
                return try await register(ids, spelledAs: rawIDs, timeout: seconds, in: tabWaits) {
                    .tabWait(ControlTabWaitResult(tabs: $0.summaries, gone: $0.gone, timedOut: $0.timedOut))
                }
            default:
                throw Rejection(code: .badRequest, message: "這不是 wait 請求。")
            }
        } catch {
            let response = Self.rejection(for: error).response
            return (nil, Task { response })
        }
    }

    /// 對方已斷線（server 偵測到 EOF）：結束那筆等待，不寫回應。WaiterID 只屬於其中一個 coordinator，另一個不做事。
    func cancelWait(_ id: UUID) {
        taskWaits.cancel(id)
        tabWaits.cancel(id)
    }

    // MARK: - 授權

    private func authorize(_ request: ControlRequest) throws -> Requester {
        guard request.version == ControlProtocol.version else {
            throw Rejection(
                code: .unsupported, message: "App 支援協定 \(ControlProtocol.version)，請求是 \(request.version)；請重開 Splex")
        }
        guard let sessionID = registry.sessionID(for: request.token),
              let workspace = workspaces.workspaces.first(where: { $0.pane(for: sessionID) != nil }),
              let pane = workspace.pane(for: sessionID)?.pane
        else { throw Rejection(code: .unauthorized, message: Self.unauthorizedMessage) }
        return Requester(sessionID: sessionID, workspaceID: workspace.id, paneID: pane, workspaceName: workspace.name)
    }

    // MARK: - task.new

    private func createTask(_ request: NewRequest<TaskNewArguments>, by requester: Requester) async -> ControlResponse {
        activity.begin()
        defer { activity.end() }
        // 交給 handler 之後就跑完：呼叫端（連線）的取消不能傳進建立流程，
        // 否則 git 會被中止、建到一半的任務被回滾（spec 6.3）。
        return await Task { await self.performCreate(request, by: requester) }.value
    }

    private func performCreate(_ request: NewRequest<TaskNewArguments>, by requester: Requester) async -> ControlResponse {
        let response: ControlResponse
        let branch: String?
        let outcome: String
        do {
            let draft = try await makeDraft(request)
            let id = try await tasks.create(draft, origin: requester.origin)
            guard let task = tasks.task(id) else { throw Rejection(code: .internal, message: "任務建立後找不到紀錄。") }
            response = .task(currentSummary(of: task))
            branch = task.branch
            outcome = "created \(task.id)"
        } catch {
            let rejection = Self.rejection(for: error)
            response = rejection.response
            branch = nil
            // 控制記錄只保留初始化失敗分類，詳細輸出由新任務表單顯示。
            outcome = error is WorktreeSetupError
                ? "rejected \(rejection.code.rawValue): Worktree 初始化失敗"
                : "rejected \(rejection.code.rawValue): \(rejection.message)"
        }
        log.record(ControlAuditEntry(
            kind: .task, requester: requester.sessionID, openerWorkspaceName: requester.workspaceName, peerPID: request.peerPID,
            name: request.arguments.name, prompt: request.arguments.prompt, agentType: request.arguments.agentType,
            branch: branch, outcome: outcome, fullAccess: request.arguments.fullAccess))
        return response
    }

    /// 依 spec 6.3 的順序檢查：名稱 → 描述大小 → 所屬 repo → 基底。
    private func makeDraft(_ request: NewRequest<TaskNewArguments>) async throws -> TaskManager.Draft {
        let arguments = request.arguments
        let name = try Self.validatedName(arguments.name)
        guard arguments.prompt.utf8.count <= ControlProtocol.maxPromptBytes else {
            throw Rejection(code: .tooLarge, message: "任務描述超過 64 KiB。")
        }
        try Self.validateFullAccess(arguments.fullAccess, agentType: arguments.agentType)
        let directory = Self.resolvedDirectory(repo: arguments.repo, cwd: request.cwd)
        guard let defaults = await tasks.formDefaults(forDirectory: directory) else {
            throw Rejection(code: .notARepository, message: "不在 Git repository 裡，或 repository 沒有任何本機 branch：\(directory)")
        }
        return TaskManager.Draft(
            repositoryRoot: defaults.repositoryRoot, baseBranch: try validatedBase(arguments.base, defaults: defaults),
            name: name, prompt: arguments.prompt, agentType: arguments.agentType, fullAccess: arguments.fullAccess)
    }

    /// 只有 codex 有「不經授權、沒有沙箱」的啟動方式。
    private static func validateFullAccess(_ fullAccess: Bool, agentType: TaskAgent) throws {
        guard !fullAccess || agentType == .codex else {
            throw Rejection(code: .badRequest, message: "--full-access 只能搭配 --agent codex。")
        }
    }

    /// 和 CLI 的本機檢查相同：去掉前後空白後 1–100 個字元，不含 Unicode Cc 類的控制字元。
    private static func validatedName(_ rawName: String) throws -> String {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { throw Rejection(code: .invalidDraft, message: "名稱不能是空白。") }
        if name.count > maxNameLength {
            throw Rejection(code: .invalidDraft, message: "名稱最多 \(maxNameLength) 個字元（目前 \(name.count) 個）。")
        }
        if name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            throw Rejection(code: .invalidDraft, message: "名稱不能含換行、tab 等控制字元。")
        }
        return name
    }

    /// 子任務一律從主工作目錄的本機 branch 分出：tag、SHA、遠端 branch、任務 branch 都擋下（spec 4.2）。
    private func validatedBase(_ base: String?, defaults: TaskFormDefaults) throws -> String {
        guard let base else { return defaults.baseBranch }
        let isTaskBranch = base.hasPrefix(TaskSlug.branch(for: "")) || tasks.tasks.contains { $0.branch == base }
        guard defaults.branches.contains(base), !isTaskBranch else {
            throw Rejection(code: .invalidDraft, message: Self.invalidBaseMessage)
        }
        return base
    }

    /// CLI 已經把 `--repo` 轉成絕對路徑；繞過 CLI 送來相對路徑時仍以 cwd 解析。
    private static func resolvedDirectory(repo: String?, cwd: String) -> String {
        guard let repo else { return cwd }
        if repo.hasPrefix("/") { return repo }
        return URL(fileURLWithPath: repo, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).standardizedFileURL.path
    }

    // MARK: - tab.new

    /// 從檢查名額到新增紀錄之間不得有 `await`（spec 5）：整段在 MainActor 上一次做完，名額才不會被別的請求插隊。
    private func openTab(_ request: NewRequest<TabNewArguments>, by requester: Requester) -> ControlResponse {
        let response: ControlResponse
        let paneID: PaneID?
        let outcome: String
        do {
            let tabRequest = try validatedTabRequest(request)
            let tab = try launchTab(tabRequest, by: requester.origin)
            response = .tabCreated(try created(tab))
            paneID = tab.paneID
            outcome = "created \(tab.id)"
        } catch {
            let rejection = Self.rejection(for: error)
            response = rejection.response
            paneID = nil
            outcome = "rejected \(rejection.code.rawValue): \(rejection.message)"
        }
        log.record(ControlAuditEntry(
            kind: .tab, requester: requester.sessionID, openerWorkspaceName: requester.workspaceName, peerPID: request.peerPID,
            name: request.arguments.name, prompt: request.arguments.prompt, agentType: request.arguments.agentType,
            branch: nil, outcome: outcome, paneID: paneID, fullAccess: request.arguments.fullAccess))
        return response
    }

    /// 依 spec 6.3 的順序檢查：名稱 → 描述大小 → 工作目錄。
    /// 目錄一定要在這裡擋：`openBackgroundTab` 遇到不存在的目錄會退回 Workspace 的目錄，Tab agent 就會在別的地方工作。
    private func validatedTabRequest(_ request: NewRequest<TabNewArguments>) throws -> TabAgentRequest {
        let arguments = request.arguments
        let name = try Self.validatedName(arguments.name)
        guard arguments.prompt.utf8.count <= ControlProtocol.maxPromptBytes else {
            throw Rejection(code: .tooLarge, message: "描述超過 64 KiB。")
        }
        try Self.validateFullAccess(arguments.fullAccess, agentType: arguments.agentType)
        guard workspaces.directoryExists(atPath: request.cwd) else {
            throw Rejection(code: .badRequest, message: "工作目錄不存在或不是資料夾：\(request.cwd)")
        }
        return TabAgentRequest(
            name: name, prompt: arguments.prompt, agentType: arguments.agentType, workingDirectory: request.cwd,
            fullAccess: arguments.fullAccess)
    }

    private func launchTab(_ request: TabAgentRequest, by origin: TaskOrigin) throws -> TabAgentModel {
        do throws(TabAgentLaunchError) {
            return try launcher.launch(request, by: origin)
        } catch {
            throw launchRejection(for: error)
        }
    }

    private func created(_ tab: TabAgentModel) throws -> ControlTabCreated {
        guard let summary = summaries.tab(tab)?.summary, let tabNumber = summary.tabNumber else {
            throw Rejection(code: .internal, message: "Tab agent 開啟後找不到它的窗格。")
        }
        let hints = ControlCommandLine.tabAgentHints(
            id: summary.id, agentType: tab.agentType, workspaceName: summary.workspaceName, tabNumber: tabNumber)
        return ControlTabCreated(tab: summary, next: hints.next, note: hints.note)
    }

    private func launchRejection(for error: TabAgentLaunchError) -> Rejection {
        switch error {
        case .limitReached(let tabs):
            let lines = ["已有 \(tabs.count) 個由 CLI 開啟的 Tab agent："] + tabs.map(summaries.limitLine) + ["請先用 splex tab close <ID> 關掉你開的、已經用完的 Tab，其他的請使用者關掉後再開"]
            return Rejection(code: .limitReached, message: lines.joined(separator: "\n"))
        case .codexAlreadyRunning(let directory):
            return Rejection(
                code: .invalidDraft,
                message: "這個目錄已經有 codex 在跑（\(directory)），Splex 分不出同一個目錄裡兩個 codex 的狀態；請改用 splex task new（另開 worktree）或 --agent claude。")
        case .launchFailed(let reason):
            return Rejection(code: .internal, message: "新 Tab 的終端機啟動失敗，已關閉這個 Tab：\(reason)")
        case .requesterWorkspaceMissing:
            return Rejection(code: .internal, message: "找不到請求者所在的 Workspace")
        }
    }

    // MARK: - status

    private func rejectBotTasks(_ ids: [TaskID]) throws {
        guard !ids.contains(where: { tasks.task($0)?.botName != nil }) else {
            throw Rejection(code: .forbidden, message: "這是 Bot 的任務，請在 Splex 的 Bot 畫面查看")
        }
    }

    private func taskStatus(_ id: String) -> ControlResponse {
        do {
            let taskID = TaskID(try validatedID(id, kind: .task))
            guard let task = tasks.task(taskID) else { throw Rejection(code: .notFound, message: "找不到任務 \(id)") }
            try rejectBotTasks([taskID])
            return .task(currentSummary(of: task))
        } catch {
            return Self.rejection(for: error).response
        }
    }

    /// 找不到紀錄，或紀錄的窗格已不在（對帳之前的瞬間）都是 `not_found`（spec 6.4）。
    private func tabStatus(_ id: String) -> ControlResponse {
        do {
            return .tabAgent(try existingTab(id).summary)
        } catch {
            return Self.rejection(for: error).response
        }
    }

    private func existingTab(_ id: String) throws -> (tab: TabAgentModel, summary: ControlTabAgentSummary) {
        let tabID = TabAgentID(try validatedID(id, kind: .tab))
        guard let tab = workspaces.tabAgent(tabID), let summary = summaries.tab(tab)?.summary else {
            throw Rejection(code: .notFound, message: "找不到 Tab agent \(id)（窗格可能已關閉）；用 splex tab list 查")
        }
        return (tab, summary)
    }

    // MARK: - tab.close

    /// 先讓 `AgentMonitor` 重讀一次再判斷：用上一輪的狀態會關掉剛開始工作的 agent。
    /// 重讀期間 Tab 可能已被使用者關掉，所以讀完要重新找一次。
    private func closeTab(_ id: String, peerPID: Int32?, by requester: Requester) async -> ControlResponse {
        do {
            _ = try existingTab(id)
            await refreshAgentStatuses()
            let (tab, summary) = try existingTab(id)
            return closeTab(tab, summary: summary, peerPID: peerPID, by: requester)
        } catch {
            return Self.rejection(for: error).response
        }
    }

    private func closeTab(
        _ tab: TabAgentModel, summary: ControlTabAgentSummary, peerPID: Int32?, by requester: Requester
    ) -> ControlResponse {
        let response: ControlResponse
        let outcome: String
        do throws(TabAgentCloseError) {
            try closer.close(tab, by: requester.paneID)
            response = .tabClosed(ControlTabClosed(id: summary.id, name: summary.name, workspaceName: summary.workspaceName))
            outcome = "closed \(tab.id)"
        } catch {
            let rejection = closeRejection(for: error, tab: summary)
            response = rejection.response
            outcome = "rejected \(rejection.code.rawValue): \(rejection.message)"
        }
        log.record(ControlAuditEntry(
            kind: .tabClose, requester: requester.sessionID, openerWorkspaceName: requester.workspaceName, peerPID: peerPID,
            name: tab.name, prompt: "", agentType: tab.agentType, branch: nil, outcome: outcome, paneID: tab.paneID))
        return response
    }

    private func closeRejection(for error: TabAgentCloseError, tab: ControlTabAgentSummary) -> Rejection {
        let number = tab.tabNumber.map(String.init) ?? "?"
        let place = "「\(tab.name)」（\(tab.workspaceName) 第 \(number) 個 Tab）"
        switch error {
        case .notOpener:
            return Rejection(code: .forbidden, message: "\(place)不是這個終端機開的，不能關；請開它的 agent 關，或請使用者在畫面上關。")
        case .agentNotStopped(let agent, let reason):
            let detail = reason.map { "（\($0)）" } ?? ""
            return Rejection(
                code: .agentNotStopped,
                message: "沒有關閉\(place)：agent 是 \(agent)\(detail)，確定停下來（idle 或 exited）才能關。還在工作就用 splex tab wait \(tab.id) 等它停下來；在等使用者或讀不到狀態時，請使用者到 Splex 查看。")
        }
    }

    // MARK: - task.discard

    /// 和 `tab.close` 一樣先讓 `AgentMonitor` 重讀一次，用上一輪的狀態會丟掉剛開始工作的任務；讀完要重新找一次任務。
    private func discardTask(_ id: String, peerPID: Int32?, by requester: Requester) async -> ControlResponse {
        let task: TaskModel
        do {
            let taskID = TaskID(try validatedID(id, kind: .task))
            guard tasks.task(taskID) != nil else { throw Rejection(code: .notFound, message: "找不到任務 \(id)") }
            try rejectBotTasks([taskID])
            await refreshAgentStatuses()
            try rejectBotTasks([taskID])
            guard let current = tasks.task(taskID) else { throw Rejection(code: .notFound, message: "找不到任務 \(id)") }
            task = current
        } catch {
            return Self.rejection(for: error).response
        }
        activity.begin()
        defer { activity.end() }
        // 和 task.new 相同：開始清理後就跑完，連線斷掉也不中途停下。
        let response = await Task { await self.performDiscard(task, by: requester) }.value
        let outcome: String = switch response {
        case .taskDiscarded: "discarded \(task.id)"
        case .failure(let code, let message): "rejected \(code.rawValue): \(message)"
        default: "unexpected"
        }
        log.record(ControlAuditEntry(
            kind: .taskDiscard, requester: requester.sessionID, openerWorkspaceName: requester.workspaceName, peerPID: peerPID,
            name: task.name, prompt: "", agentType: task.agentType, branch: task.branch, outcome: outcome))
        return response
    }

    private func performDiscard(_ task: TaskModel, by requester: Requester) async -> ControlResponse {
        do {
            try await discarder.discard(task, by: requester.paneID)
            return .taskDiscarded(ControlTaskDiscarded(id: task.id.description, name: task.name, branch: task.branch))
        } catch let error as TaskDiscardError {
            return discardRejection(for: error, task: task).response
        } catch {
            return Self.rejection(for: error).response
        }
    }

    private func discardRejection(for error: TaskDiscardError, task: TaskModel) -> Rejection {
        let name = "「\(task.name)」"
        let refused = "沒有丟棄\(name)："
        let askUser = "要放棄這些修改時，請使用者到 Splex 畫面上丟棄。"
        switch error {
        case .notOpener:
            return Rejection(
                code: .forbidden,
                message: "\(name)不是這個終端機用 splex task new 開的，不能丟棄；請開它的 agent 丟棄，或請使用者在 Splex 畫面上丟棄。")
        case .notActive(let state):
            return Rejection(
                code: .notDiscardable,
                message: "\(refused)任務目前是 \(state)，不能用 CLI 丟棄；請使用者到 Splex 畫面上處理（例如重試清理或移除紀錄）。")
        case .agentNotStopped(let agent, let reason):
            let detail = reason.map { "（\($0)）" } ?? ""
            return Rejection(
                code: .agentNotStopped,
                message: "\(refused)agent 是 \(agent)\(detail)，確定停下來（idle 或 exited）才能丟棄。還在工作就用 splex task wait \(task.id) 等它停下來；在等使用者或讀不到狀態時，請使用者到 Splex 查看。")
        case .tabAgentsInWorktree(let tabs):
            let lines = tabs.map { "\($0.id)\t\(summaries.limitLine($0))" }
            return Rejection(
                code: .notDiscardable,
                message: (["\(refused)worktree 裡還有 \(tabs.count) 個 Tab agent，請先用 splex tab close <ID> 關掉（不是你開的請使用者關）："] + lines)
                    .joined(separator: "\n"))
        case .uncommittedChanges(let count):
            return Rejection(
                code: .notDiscardable,
                message: "\(refused)worktree 有 \(count) 個檔案還沒 commit（\(task.worktreePath)）。請先 commit 並合併；\(askUser)")
        case .hiddenChanges(.paths(let paths)):
            return Rejection(
                code: .notDiscardable,
                message: "\(refused)worktree 有 \(paths.count) 個檔案的修改被 Git 標記隱藏，git status 看不到："
                    + "\(HiddenWorktreeChanges.displayList(paths))（\(task.worktreePath)）。"
                    + "要保留時，在這個資料夾對每個檔案分兩次執行 git update-index --no-assume-unchanged -- <檔案> 與 "
                    + "git update-index --no-skip-worktree -- <檔案>，再 git add、commit 並合併或 push；\(askUser)")
        case .hiddenChanges(.inspectionFailed(let reason)):
            return Rejection(
                code: .gitFailed,
                message: "\(refused)無法檢查 worktree 有沒有被 Git 標記隱藏的修改（\(task.worktreePath)）。"
                    + "原因：\(reason)。請排除後再試，或請使用者到 Splex 畫面上確認後丟棄。")
        case .unsettledCommits(let count):
            return Rejection(
                code: .notDiscardable,
                message: "\(refused)\(task.branch) 有 \(count) 個 commit 既沒合併進 \(task.baseBranch)、也還沒 push。用 merge 或 fast-forward 合併，或 push 到遠端（本機的 origin/… 追蹤分支要跟著更新）後再丟棄；squash 合併看不出已合併。\(askUser)")
        case .cleanupFailed(let step, let message):
            return Rejection(
                code: .gitFailed,
                message: "\(name)的 Workspace 已關閉，但清理停在 \(step.rawValue)：\(message)\n任務還佔著名額，請使用者到 Splex 畫面上重試清理。")
        }
    }

    private func currentSummary(of task: TaskModel) -> ControlTaskSummary {
        summaries.task(task).summary
    }

    // MARK: - wait

    private func register<Key: Hashable & Sendable & CustomStringConvertible, Summary: Sendable>(
        _ ids: [Key], spelledAs rawIDs: [String], timeout: TimeInterval, in coordinator: AgentWaitCoordinator<Key, Summary>,
        validate: () throws -> Void = {},
        response: @escaping @Sendable (WaitOutcome<Summary>) -> ControlResponse
    ) async throws -> (UUID?, Task<ControlResponse, Never>) {
        await refreshAgentStatuses()
        try validate()
        let (waiterID, result) = coordinator.register(ids: ids, timeout: timeout)
        let spellings = Self.firstSpellings(of: rawIDs)
        return (waiterID, Task {
            var outcome = await result.value
            // gone 照呼叫端送的拼法回（例如小寫），不回正規化後的大寫 UUID。
            outcome.gone = outcome.gone.map { spellings[$0] ?? $0 }
            return response(outcome)
        })
    }

    /// 讓 `AgentMonitor` 立刻讀一次，讀完才返回。
    private func refreshAgentStatuses() async {
        let refresh = refreshAgents
        await withCheckedContinuation { continuation in refresh { continuation.resume() } }
    }

    private static func validatedTimeout(_ seconds: Int) throws -> TimeInterval {
        guard (0...ControlProtocol.maxWaitTimeout).contains(seconds) else {
            throw Rejection(code: .badRequest, message: "timeout 必須是 0–\(ControlProtocol.maxWaitTimeout) 秒。")
        }
        return TimeInterval(seconds)
    }

    // MARK: - ID

    /// 單一 ID：格式 → 種類。
    private func validatedID(_ text: String, kind: IDKind) throws -> UUID {
        let id = try Self.uuid(text, kind: kind)
        try rejectIDs(ofOtherKindThan: kind, in: [text])
        return id
    }

    /// wait 的 ID：格式 → 數量 → 種類（spec 6.5）；回傳去重後的 ID，順序照第一次出現。
    private func validatedWaitIDs(_ rawIDs: [String], kind: IDKind) throws -> [UUID] {
        let ids = try rawIDs.map { try Self.uuid($0, kind: kind) }.reduce(into: [UUID]()) { unique, id in
            if !unique.contains(id) { unique.append(id) }
        }
        guard (1...ControlProtocol.maxWaitIDs).contains(ids.count) else {
            throw Rejection(code: .badRequest, message: kind.waitCountMessage)
        }
        try rejectIDs(ofOtherKindThan: kind, in: rawIDs)
        return ids
    }

    /// 拿另一種的 ID 來問時整批拒絕，依呼叫端的拼法列出全部用錯的 ID（spec 4.6、Ruling 9）。
    private func rejectIDs(ofOtherKindThan kind: IDKind, in rawIDs: [String]) throws {
        let other = kind.other
        var seen: Set<UUID> = []
        let misused = rawIDs.filter { raw in
            guard let id = UUID(uuidString: raw), seen.insert(id).inserted else { return false }
            return exists(id, as: other)
        }
        guard !misused.isEmpty else { return }
        throw Rejection(code: .badRequest, message: other.misusedMessage(misused.joined(separator: "、")))
    }

    private func exists(_ id: UUID, as kind: IDKind) -> Bool {
        switch kind {
        case .task: tasks.task(TaskID(id)) != nil
        case .tab: workspaces.tabAgent(TabAgentID(id)) != nil
        }
    }

    private static func uuid(_ text: String, kind: IDKind) throws -> UUID {
        guard let id = UUID(uuidString: text) else {
            throw Rejection(code: .badRequest, message: kind.malformedMessage(text))
        }
        return id
    }

    /// 正規化後的 ID 字串（大寫 UUID，等於 `TypedID.description`）→ 呼叫端第一次送的拼法。
    private static func firstSpellings(of rawIDs: [String]) -> [String: String] {
        var spellings: [String: String] = [:]
        for raw in rawIDs {
            guard let id = UUID(uuidString: raw), spellings[id.uuidString] == nil else { continue }
            spellings[id.uuidString] = raw
        }
        return spellings
    }

    // MARK: - 錯誤

    private static func rejection(for error: Error) -> Rejection {
        switch error {
        case let rejection as Rejection:
            return rejection
        case TaskManagerError.limitReached(let counted):
            let lines = counted.map { "\($0.name)（\(AgentSummaries.stateName($0.state))）" }
            return Rejection(
                code: .limitReached,
                message: (["已有 \(counted.count) 個由 CLI 開啟的任務："] + lines).joined(separator: "\n"))
        case TaskManagerError.invalidDraft(let problem):
            return Rejection(code: .invalidDraft, message: problem)
        case TaskManagerError.notFound:
            return Rejection(code: .notFound, message: "任務已不在（可能剛被使用者合併或丟棄）。")
        case is GitError, is TaskGitError:
            return Rejection(code: .gitFailed, message: TaskManager.describe(error))
        case let failure as WorktreeSetupError:
            return Rejection(
                code: .internal, message: "\(failure.summary)\n要看詳細輸出請改從 Splex 的新任務表單建立。")
        default:
            return Rejection(code: .internal, message: TaskManager.describe(error))
        }
    }
}

/// server 在背景佇列呼叫；`ControlCommandHandler` 是 `@MainActor`，每個 async 方法都會切回主執行緒執行。
extension ControlCommandHandler: ControlRequestHandling {}

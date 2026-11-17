import Foundation
import os

/// 一次 `task.new` 的稽核紀錄（spec 5「上限與開啟者」）。
struct ControlAuditEntry: Equatable {
    let requester: SessionID
    /// 開任務的終端機所在的 Workspace 名稱（建立當下）。
    let openerWorkspaceName: String
    /// 連線對方的 pid；由 socket server 補上，handler 不知道時為 nil。
    var peerPID: Int32?
    let name: String
    let prompt: String
    let agentType: TaskAgent
    /// 被拒絕時沒有 branch。
    let branch: String?
    let outcome: String
}

@MainActor
protocol ControlAuditLog {
    func record(_ entry: ControlAuditEntry)
}

/// 寫進系統記錄（category `Control`），任務合併或丟棄後仍查得到；描述以 private 記錄。
struct LoggerControlAuditLog: ControlAuditLog {
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.splex.Splex", category: "Control")

    func record(_ entry: ControlAuditEntry) {
        let peer = entry.peerPID.map(String.init) ?? "-"
        logger.notice("""
            task.new requester=\(entry.requester.description, privacy: .public) \
            opener=\(entry.openerWorkspaceName, privacy: .public) peer=\(peer, privacy: .public) \
            name=\(entry.name, privacy: .public) agentType=\(entry.agentType.rawValue, privacy: .public) branch=\(entry.branch ?? "-", privacy: .public) \
            outcome=\(entry.outcome, privacy: .public) prompt=\(entry.prompt, privacy: .private)
            """)
    }
}

/// 轉換層：token → 請求者的終端機 → 呼叫 `TaskManager`／`AgentWaitCoordinator` → `ControlResponse`（spec 6.1、6.3–6.5）。
///
/// 規則都在這裡再檢查一次（名稱、基底、描述大小），不信任 CLI 已經擋過。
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

    private struct NewTaskRequest {
        let arguments: TaskNewArguments
        let cwd: String
        let peerPID: Int32?
    }

    /// 處理途中決定拒絕；原樣回給 CLI。
    private struct Rejection: Error {
        let code: ControlErrorCode
        let message: String

        var response: ControlResponse { .failure(code, message) }
    }

    private let registry: SessionTokenRegistry
    private let workspaces: WorkspaceManager
    private let tasks: TaskManager
    private let agentState: AgentStopState
    private let taskWaits: AgentWaitCoordinator<TaskID, ControlTaskSummary>
    private let refreshAgents: (@escaping () -> Void) -> Void
    private let log: ControlAuditLog
    private let activity: ActivityHolding

    /// `activity` 要和 `AgentWaitCoordinator` 共用同一個 `ProcessActivityHolder`（以計數決定何時釋放）。
    init(
        registry: SessionTokenRegistry, workspaces: WorkspaceManager, tasks: TaskManager, agentState: AgentStopState,
        taskWaits: AgentWaitCoordinator<TaskID, ControlTaskSummary>, refreshAgents: @escaping (@escaping () -> Void) -> Void, log: ControlAuditLog,
        activity: ActivityHolding
    ) {
        self.registry = registry
        self.workspaces = workspaces
        self.tasks = tasks
        self.agentState = agentState
        self.taskWaits = taskWaits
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
            let newTask = NewTaskRequest(arguments: arguments, cwd: request.cwd, peerPID: request.peerPID)
            return await createTask(newTask, by: requester)
        case .taskList:
            return .tasks(tasks.tasks.map(currentSummary))
        case .taskStatus(let id):
            do {
                let taskID = try Self.taskID(id)
                guard let task = tasks.task(taskID) else { throw Rejection(code: .notFound, message: "找不到任務 \(id)") }
                return .task(currentSummary(of: task))
            } catch {
                return Self.rejection(for: error).response
            }
        case .taskWait:
            return await startWait(request).1.value
        case .tabNew, .tabList, .tabStatus, .tabWait:
            // Task 8 換成真正的處理。
            return .failure(.unsupported, "這個版本的 Splex 還不支援 \(request.command.wireName)")
        }
    }

    /// 先讓 `AgentMonitor` 立刻讀一次，再交給 `AgentWaitCoordinator` 登記；回傳的 WaiterID 給 server 斷線時取消用。
    /// 請求不合格時沒有 WaiterID，結果 Task 直接帶著錯誤回應。
    func startWait(_ request: ControlRequest) async -> (UUID?, Task<ControlResponse, Never>) {
        let ids: [TaskID]
        let spellings: [String: String]
        let timeout: Int
        do {
            _ = try authorize(request)
            guard case .taskWait(let rawIDs, let requestedTimeout) = request.command else {
                throw Rejection(code: .badRequest, message: "這不是 task.wait 請求。")
            }
            ids = try Self.validatedWaitIDs(rawIDs)
            spellings = Self.firstSpellings(of: rawIDs)
            guard (0...ControlProtocol.maxWaitTimeout).contains(requestedTimeout) else {
                throw Rejection(code: .badRequest, message: "timeout 必須是 0–\(ControlProtocol.maxWaitTimeout) 秒。")
            }
            timeout = requestedTimeout
        } catch {
            let response = Self.rejection(for: error).response
            return (nil, Task { response })
        }

        let refresh = refreshAgents
        await withCheckedContinuation { continuation in refresh { continuation.resume() } }
        let (waiterID, result) = taskWaits.register(ids: ids, timeout: TimeInterval(timeout))
        return (waiterID, Task {
            let outcome = await result.value
            // gone 照呼叫端送的拼法回（例如小寫），不回正規化後的大寫 UUID。
            return .wait(ControlWaitResult(
                tasks: outcome.summaries, gone: outcome.gone.map { spellings[$0] ?? $0 }, timedOut: outcome.timedOut))
        })
    }

    /// 對方已斷線（server 偵測到 EOF）：結束那筆等待，不寫回應。
    func cancelWait(_ id: UUID) {
        taskWaits.cancel(id)
    }

    /// 任務那個 `AgentWaitCoordinator` 的 `poll` 也用這個；`evaluation` 為 nil 時 `agent`、`reason` 留空。
    nonisolated static func summary(of task: TaskModel, evaluation: AgentStopState.Evaluation? = nil) -> ControlTaskSummary {
        ControlTaskSummary(
            id: task.id.description, name: task.name, agentType: task.agentType, branch: task.branch, worktreePath: task.worktreePath,
            state: stateName(task.state), agent: evaluation?.agent, reason: evaluation?.reason,
            openedBy: task.origin.map { OpenedBy(workspaceName: $0.workspaceName) }, createdAt: task.createdAt)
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

    private func createTask(_ request: NewTaskRequest, by requester: Requester) async -> ControlResponse {
        activity.begin()
        defer { activity.end() }
        // 交給 handler 之後就跑完：呼叫端（連線）的取消不能傳進建立流程，
        // 否則 git 會被中止、建到一半的任務被回滾（spec 6.3）。
        return await Task { await self.performCreate(request, by: requester) }.value
    }

    private func performCreate(_ request: NewTaskRequest, by requester: Requester) async -> ControlResponse {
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
            outcome = "rejected \(rejection.code.rawValue): \(rejection.message)"
        }
        log.record(ControlAuditEntry(
            requester: requester.sessionID, openerWorkspaceName: requester.workspaceName, peerPID: request.peerPID,
            name: request.arguments.name, prompt: request.arguments.prompt, agentType: request.arguments.agentType,
            branch: branch, outcome: outcome))
        return response
    }

    /// 依 spec 6.3 的順序檢查：名稱 → 描述大小 → 所屬 repo → 基底。
    private func makeDraft(_ request: NewTaskRequest) async throws -> TaskManager.Draft {
        let arguments = request.arguments
        let name = try Self.validatedName(arguments.name)
        guard arguments.prompt.utf8.count <= ControlProtocol.maxPromptBytes else {
            throw Rejection(code: .tooLarge, message: "任務描述超過 64 KiB。")
        }
        let directory = Self.resolvedDirectory(repo: arguments.repo, cwd: request.cwd)
        guard let defaults = await tasks.formDefaults(forDirectory: directory) else {
            throw Rejection(code: .notARepository, message: "不在 Git repository 裡，或 repository 沒有任何本機 branch：\(directory)")
        }
        return TaskManager.Draft(
            repositoryRoot: defaults.repositoryRoot, baseBranch: try validatedBase(arguments.base, defaults: defaults),
            name: name, prompt: arguments.prompt, agentType: arguments.agentType)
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

    // MARK: - 摘要與錯誤

    private func currentSummary(of task: TaskModel) -> ControlTaskSummary {
        Self.summary(of: task, evaluation: agentState.evaluate(task))
    }

    private nonisolated static func stateName(_ state: TaskState) -> String {
        switch state {
        case .working: "working"
        case .reviewing: "reviewing"
        case .missing: "missing"
        case .cleanupFailed: "cleanupFailed"
        }
    }

    private static func taskID(_ text: String) throws -> TaskID {
        guard let uuid = UUID(uuidString: text) else {
            throw Rejection(code: .badRequest, message: "任務 ID 必須是完整的 UUID：\(text)")
        }
        return TaskID(uuid)
    }

    /// 正規化後的 ID 字串 → 呼叫端第一次送的拼法。
    private static func firstSpellings(of rawIDs: [String]) -> [String: String] {
        var spellings: [String: String] = [:]
        for raw in rawIDs {
            guard let id = try? taskID(raw), spellings[id.description] == nil else { continue }
            spellings[id.description] = raw
        }
        return spellings
    }

    private static func validatedWaitIDs(_ rawIDs: [String]) throws -> [TaskID] {
        let ids = try rawIDs.map(taskID).reduce(into: [TaskID]()) { unique, id in
            if !unique.contains(id) { unique.append(id) }
        }
        guard (1...ControlProtocol.maxWaitIDs).contains(ids.count) else {
            throw Rejection(code: .badRequest, message: "task.wait 需要 1–\(ControlProtocol.maxWaitIDs) 個任務 ID。")
        }
        return ids
    }

    private static func rejection(for error: Error) -> Rejection {
        switch error {
        case let rejection as Rejection:
            return rejection
        case TaskManagerError.limitReached(let counted):
            let lines = counted.map { "\($0.name)（\(stateName($0.state))）" }
            return Rejection(
                code: .limitReached,
                message: (["已有 \(counted.count) 個由 CLI 開啟的任務："] + lines).joined(separator: "\n"))
        case TaskManagerError.invalidDraft(let problem):
            return Rejection(code: .invalidDraft, message: problem)
        case is GitError, is TaskGitError:
            return Rejection(code: .gitFailed, message: TaskManager.describe(error))
        default:
            return Rejection(code: .internal, message: TaskManager.describe(error))
        }
    }
}

/// server 在背景佇列呼叫；`ControlCommandHandler` 是 `@MainActor`，每個 async 方法都會切回主執行緒執行。
extension ControlCommandHandler: ControlRequestHandling {}

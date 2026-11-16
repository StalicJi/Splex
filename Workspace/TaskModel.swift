import Foundation

enum TaskIDTag {}
typealias TaskID = TypedID<TaskIDTag>

/// 清理（合併或丟棄之後）的步驟，依執行順序排列；失敗時從失敗的那一步重試。
enum CleanupStep: String, Codable, Sendable, CaseIterable {
    case deleteWorkspace, removeWorktree, deleteBranch
}

/// 任務的狀態。「建立中」只存在於建立流程期間，不會寫進紀錄。
enum TaskState: Codable, Equatable, Sendable {
    /// Workspace 開著，任務的 agent 在 worktree 裡工作。
    case working
    /// 顯示審閱畫面；agent 仍在背景。
    case reviewing
    /// 任務 branch 已 push 並開好 MR，等使用者在 GitLab 合併；不能審閱、不能在本機合併，只能丟棄。
    case awaitingMerge
    /// worktree 目錄、任務 branch 或 Workspace 不見了，只能丟棄。
    case missing
    /// 已決定合併或丟棄，但清理沒做完。
    case cleanupFailed(step: CleanupStep, message: String)
}

/// 任務是從哪個 pane 開出來的（由 claude 透過 `splex` CLI 建立時才有）。
struct TaskOrigin: Codable, Equatable, Sendable {
    let workspaceID: WorkspaceID
    let paneID: PaneID
    /// 建立當下的 Workspace 名稱，Workspace 之後被改名或關閉時仍可顯示。
    let workspaceName: String
}

/// 一個任務：一個 worktree、一條 `task/` branch 與一個 Workspace。
struct TaskModel: Codable, Equatable, Sendable, Identifiable {
    let id: TaskID
    var name: String
    var prompt: String
    /// 主工作目錄（合併時在這裡執行 squash）。
    let repositoryRoot: String
    var baseBranch: String
    /// 建任務時基底 branch 所在的 commit。
    let baseCommit: String
    let branch: String
    let worktreePath: String
    let workspaceID: WorkspaceID
    var state: TaskState
    let createdAt: Date
    /// 手動建立的任務沒有來源；舊紀錄也沒有這個欄位。
    var origin: TaskOrigin? = nil
    /// 執行任務的 AI CLI；舊紀錄沒有這個欄位，讀成 claude。
    var agentType: TaskAgent = .claude
    /// 驗收條件，一行一條，建立後不變。
    var acceptanceCriteria: [String] = []
    /// 審閱時勾選了哪幾條（`acceptanceCriteria` 的索引），離開審閱也保留。
    var confirmedCriteria: Set<Int> = []
    /// 最近一次檢查；從沒跑過時為 nil。
    var lastCheck: TaskCheckRun? = nil
    /// 分配給這個任務的開發伺服器 port（`SPLEX_TASK_PORT`）；舊紀錄沒有。
    var port: Int? = nil
    /// 送出 MR 當下任務 branch 的 commit；舊紀錄和尚未送出的任務沒有。
    var submittedCommit: String? = nil
}

extension TaskModel {
    private enum CodingKeys: String, CodingKey {
        case id, name, prompt, repositoryRoot, baseBranch, baseCommit, branch, worktreePath
        case workspaceID, state, createdAt, origin, agentType
        case acceptanceCriteria, confirmedCriteria, lastCheck, port, submittedCommit
    }

    /// `agentType` 缺少或不認得時都讀成 claude：單一欄位的錯誤不能讓整份 `tasks.json` 解碼失敗，
    /// 否則 `VersionedJSONFile` 會把整個檔案移去備份，所有任務都會從 App 消失。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(TaskID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        prompt = try container.decode(String.self, forKey: .prompt)
        repositoryRoot = try container.decode(String.self, forKey: .repositoryRoot)
        baseBranch = try container.decode(String.self, forKey: .baseBranch)
        baseCommit = try container.decode(String.self, forKey: .baseCommit)
        branch = try container.decode(String.self, forKey: .branch)
        worktreePath = try container.decode(String.self, forKey: .worktreePath)
        workspaceID = try container.decode(WorkspaceID.self, forKey: .workspaceID)
        state = try container.decode(TaskState.self, forKey: .state)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        origin = try container.decodeIfPresent(TaskOrigin.self, forKey: .origin)
        let agentName = (try? container.decodeIfPresent(String.self, forKey: .agentType)) ?? nil
        agentType = agentName.flatMap(TaskAgent.init(rawValue:)) ?? .claude
        // 檢查相關的新欄位同樣單獨容錯，讀不懂時取預設值。
        acceptanceCriteria = (try? container.decodeIfPresent([String].self, forKey: .acceptanceCriteria)) ?? []
        let confirmed = (try? container.decodeIfPresent(Set<Int>.self, forKey: .confirmedCriteria)) ?? []
        confirmedCriteria = confirmed.filter { acceptanceCriteria.indices.contains($0) }
        lastCheck = (try? container.decodeIfPresent(TaskCheckRun.self, forKey: .lastCheck)) ?? nil
        port = (try? container.decodeIfPresent(Int.self, forKey: .port)) ?? nil
        submittedCommit = (try? container.decodeIfPresent(String.self, forKey: .submittedCommit)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(prompt, forKey: .prompt)
        try container.encode(repositoryRoot, forKey: .repositoryRoot)
        try container.encode(baseBranch, forKey: .baseBranch)
        try container.encode(baseCommit, forKey: .baseCommit)
        try container.encode(branch, forKey: .branch)
        try container.encode(worktreePath, forKey: .worktreePath)
        try container.encode(workspaceID, forKey: .workspaceID)
        try container.encode(state, forKey: .state)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(origin, forKey: .origin)
        try container.encode(agentType.rawValue, forKey: .agentType)
        try container.encode(acceptanceCriteria, forKey: .acceptanceCriteria)
        try container.encode(confirmedCriteria.sorted(), forKey: .confirmedCriteria)
        try container.encodeIfPresent(lastCheck, forKey: .lastCheck)
        try container.encodeIfPresent(port, forKey: .port)
        try container.encodeIfPresent(submittedCommit, forKey: .submittedCommit)
    }
}

/// 任務紀錄的根文件（`tasks.json`）。
struct TaskDocument: VersionedDocument {
    static let currentSchemaVersion = 1

    var schemaVersion = TaskDocument.currentSchemaVersion
    var tasks: [TaskModel] = []
}

extension TaskAgent {
    /// 窗格裡對應這個 agent 的 AI CLI；找任務的 agent 窗格時用。
    var codingAgent: CodingAgent {
        switch self {
        case .claude: .claude
        case .codex: .codex
        }
    }
}

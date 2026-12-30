import Foundation

enum TaskIDTag {}
typealias TaskID = TypedID<TaskIDTag>

/// 清理（合併或丟棄之後）的步驟，依執行順序排列；失敗時從失敗的那一步重試。
enum CleanupStep: String, Codable, Sendable, CaseIterable {
    case deleteWorkspace, removeWorktree, deleteBranch
}

enum TaskRemovalReason: String, Codable, Sendable {
    case merged, discarded, forgotten
}

/// 任務的狀態。「建立中」只存在於建立流程期間，不會寫進紀錄。
enum TaskState: Codable, Equatable, Sendable {
    /// Workspace 開著，任務的 agent 在 worktree 裡工作。
    case working
    /// 顯示審閱畫面；agent 仍在背景。
    case reviewing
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
    var botName: String? = nil
    var issueURL: String? = nil
    /// 執行任務的 AI CLI；舊紀錄沒有這個欄位，讀成 claude。
    var agentType: TaskAgent = .claude
    /// 驗收條件，一行一條，建立後不變。
    var acceptanceCriteria: [String] = []
    /// 審閱時勾選了哪幾條（`acceptanceCriteria` 的索引），離開審閱也保留。
    var confirmedCriteria: Set<Int> = []
    /// 最近一次檢查；從沒跑過時為 nil。
    var lastCheck: TaskCheckRun? = nil
    /// 合併的 commit 已經進了基底：之後的清理在移除 worktree 前要先收好殘留的修改，丟棄時不用。
    var mergeCommitted = false
    /// 合併收進去的任務 commit，以及之後已經告訴過使用者的 commit；清理時任務停在別的 commit 上就要先停下來。
    /// 舊紀錄沒有這個欄位。
    var settledCommits: [String] = []
}

extension TaskModel {
    private enum CodingKeys: String, CodingKey {
        case id, name, prompt, repositoryRoot, baseBranch, baseCommit, branch, worktreePath
        case workspaceID, state, createdAt, origin, agentType, botName, issueURL
        case acceptanceCriteria, confirmedCriteria, lastCheck, mergeCommitted, settledCommits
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
        botName = try? container.decodeIfPresent(String.self, forKey: .botName)
        if let value = try? container.decode(String.self, forKey: .issueURL),
           let url = URL(string: value), let host = url.host, !host.isEmpty,
           ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            issueURL = value
        }
        let agentName = (try? container.decodeIfPresent(String.self, forKey: .agentType)) ?? nil
        agentType = agentName.flatMap(TaskAgent.init(rawValue:)) ?? .claude
        // 檢查相關的新欄位同樣單獨容錯，讀不懂時取預設值。
        acceptanceCriteria = (try? container.decodeIfPresent([String].self, forKey: .acceptanceCriteria)) ?? []
        let confirmed = (try? container.decodeIfPresent(Set<Int>.self, forKey: .confirmedCriteria)) ?? []
        confirmedCriteria = confirmed.filter { acceptanceCriteria.indices.contains($0) }
        lastCheck = (try? container.decodeIfPresent(TaskCheckRun.self, forKey: .lastCheck)) ?? nil
        mergeCommitted = (try? container.decodeIfPresent(Bool.self, forKey: .mergeCommitted)) ?? false
        settledCommits = (try? container.decodeIfPresent([String].self, forKey: .settledCommits)) ?? []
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
        try container.encodeIfPresent(botName, forKey: .botName)
        try container.encodeIfPresent(issueURL, forKey: .issueURL)
        try container.encode(agentType.rawValue, forKey: .agentType)
        try container.encode(acceptanceCriteria, forKey: .acceptanceCriteria)
        try container.encode(confirmedCriteria.sorted(), forKey: .confirmedCriteria)
        try container.encodeIfPresent(lastCheck, forKey: .lastCheck)
        if mergeCommitted { try container.encode(true, forKey: .mergeCommitted) }
        if !settledCommits.isEmpty { try container.encode(settledCommits, forKey: .settledCommits) }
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

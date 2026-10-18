import Foundation

enum TaskIDTag {}
typealias TaskID = TypedID<TaskIDTag>

/// 清理（合併或丟棄之後）的步驟，依執行順序排列；失敗時從失敗的那一步重試。
enum CleanupStep: String, Codable, Sendable, CaseIterable {
    case deleteWorkspace, removeWorktree, deleteBranch
}

/// 任務的狀態。「建立中」只存在於建立流程期間，不會寫進紀錄。
enum TaskState: Codable, Equatable, Sendable {
    /// Workspace 開著，claude 在 worktree 裡工作。
    case working
    /// 顯示審閱畫面；claude 仍在背景。
    case reviewing
    /// worktree 目錄、任務 branch 或 Workspace 不見了，只能丟棄。
    case missing
    /// 已決定合併或丟棄，但清理沒做完。
    case cleanupFailed(step: CleanupStep, message: String)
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
}

/// 任務紀錄的根文件（`tasks.json`）。
struct TaskDocument: VersionedDocument {
    static let currentSchemaVersion = 1

    var schemaVersion = TaskDocument.currentSchemaVersion
    var tasks: [TaskModel] = []
}

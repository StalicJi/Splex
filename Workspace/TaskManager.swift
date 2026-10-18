import Foundation

enum TaskManagerError: Error, Equatable {
    /// 表單內容有問題，附上給使用者看的說明（與 `TaskPreview.problem` 相同）。
    case invalidDraft(String)
}

/// 建任務表單的即時預覽：送出後會產生的 branch 與 worktree 路徑，以及不能送出的原因。
struct TaskPreview: Equatable {
    let slug: String
    let branch: String
    let worktreePath: String
    /// nil 表示可以送出。
    let problem: String?
}

/// 任務流程的唯一入口：建立、審閱、合併、丟棄與清理。
///
/// 任務模組依賴 `WorkspaceManager`，反過來不成立：Workspace 不知道自己是不是任務。
/// 狀態改變都會存檔並呼叫 `onChange`。
@MainActor
final class TaskManager {
    /// 任務第一個終端機的啟動指令。libghostty 以 `/bin/sh -c` 執行帶參數的 command，
    /// 而從 Finder 開啟的 App 的 PATH 找不到 claude，所以先進入使用者的登入互動 shell；
    /// 任務描述只經環境變數 `SPLEX_TASK_PROMPT` 傳遞，不必處理跳脫。claude 結束後留在 worktree 的 shell。
    static let launchCommand = #"exec "${SHELL:-/bin/zsh}" -lic 'claude "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#
    static let promptEnvironmentKey = "SPLEX_TASK_PROMPT"

    struct Draft: Equatable {
        var repositoryRoot: String
        var baseBranch: String
        var name: String
        var prompt: String
    }

    private(set) var tasks: [TaskModel]
    var onChange: (() -> Void)?

    private let workspaces: WorkspaceManager
    private let git: TaskGit
    private let save: (TaskDocument) -> Void
    private let directoryExists: (String) -> Bool
    private let now: () -> Date

    init(
        workspaces: WorkspaceManager, git: TaskGit, document: TaskDocument, save: @escaping (TaskDocument) -> Void,
        directoryExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.workspaces = workspaces
        self.git = git
        self.tasks = document.tasks
        self.save = save
        self.directoryExists = directoryExists
        self.now = now
    }

    var document: TaskDocument { TaskDocument(tasks: tasks) }

    func task(_ id: TaskID) -> TaskModel? {
        tasks.first { $0.id == id }
    }

    func task(forWorkspace id: WorkspaceID) -> TaskModel? {
        tasks.first { $0.workspaceID == id }
    }

    // MARK: - 建立

    func preview(_ draft: Draft) async -> TaskPreview {
        let existingSlugs = Set(tasks.map { String($0.branch.dropFirst(TaskSlug.branch(for: "").count)) })
        let slug = TaskSlug.resolve(name: draft.name, date: now(), existing: existingSlugs)
        let branch = TaskSlug.branch(for: slug)
        let path = TaskSlug.worktreePath(for: slug, repositoryRoot: draft.repositoryRoot)
        return TaskPreview(slug: slug, branch: branch, worktreePath: path,
                           problem: await problem(in: draft, branch: branch, worktreePath: path))
    }

    /// 依表單由上到下的順序回報第一個問題。
    private func problem(in draft: Draft, branch: String, worktreePath: String) async -> String? {
        if draft.repositoryRoot.isEmpty { return "請選擇 Repository。" }
        if draft.baseBranch.isEmpty { return "請選擇基底 branch。" }
        if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "請輸入任務名稱。" }
        if draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "請輸入任務描述，它會成為 claude 的第一個 prompt。"
        }
        do {
            if try await git.branchExists(branch, repository: draft.repositoryRoot) {
                return "branch \(branch) 已經存在，請換一個名稱。"
            }
        } catch {
            return "無法讀取 Repository：\(Self.describe(error))"
        }
        if directoryExists(worktreePath) { return "資料夾 \(worktreePath) 已經存在，請換一個名稱。" }
        return nil
    }

    /// 建 worktree 與 branch → 建 Workspace 並以任務描述啟動 claude → 存紀錄。
    /// Workspace 建立失敗時倒序移除 worktree 與 branch，不留下紀錄。
    @discardableResult
    func create(_ draft: Draft) async throws -> TaskID {
        let preview = await preview(draft)
        if let problem = preview.problem { throw TaskManagerError.invalidDraft(problem) }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseCommit = try await git.commit(of: draft.baseBranch, repository: draft.repositoryRoot)
        try await git.addWorktree(
            repository: draft.repositoryRoot, path: preview.worktreePath, branch: preview.branch, baseCommit: baseCommit)

        let workspaceID: WorkspaceID
        do {
            workspaceID = try workspaces.createWorkspace(
                name: name, workingDirectory: preview.worktreePath, linkToProject: false,
                firstLaunch: SessionLaunch(command: Self.launchCommand, environment: [Self.promptEnvironmentKey: draft.prompt]))
        } catch {
            try? await git.removeWorktree(repository: draft.repositoryRoot, path: preview.worktreePath)
            try? await git.deleteBranch(preview.branch, repository: draft.repositoryRoot)
            throw error
        }

        let task = TaskModel(
            id: TaskID(), name: name, prompt: draft.prompt, repositoryRoot: draft.repositoryRoot,
            baseBranch: draft.baseBranch, baseCommit: baseCommit, branch: preview.branch,
            worktreePath: preview.worktreePath, workspaceID: workspaceID, state: .working, createdAt: now())
        tasks.append(task)
        commit()
        return task.id
    }

    // MARK: - 狀態

    func startReview(_ id: TaskID) {
        update(id) { if $0.state == .working { $0.state = .reviewing } }
    }

    func resumeWork(_ id: TaskID) {
        update(id) { if $0.state == .reviewing { $0.state = .working } }
    }

    /// App 啟動時呼叫一次：Workspace、worktree 資料夾或任務 branch 不見的標成遺失；審閱中的回到進行中。
    /// 清理未完成的任務不檢查，它的 Workspace 本來就可能已刪除。
    func reconcileOnLaunch() async {
        var changed = false
        for index in tasks.indices where tasks[index].state == .working || tasks[index].state == .reviewing {
            let task = tasks[index]
            let branchExists = (try? await git.branchExists(task.branch, repository: task.repositoryRoot)) ?? false
            let isIntact = workspaces.workspace(task.workspaceID) != nil && directoryExists(task.worktreePath)
                && branchExists
            let state: TaskState = isIntact ? .working : .missing
            if tasks[index].state != state {
                tasks[index].state = state
                changed = true
            }
        }
        if changed { commit() }
    }

    // MARK: - 輔助

    private func update(_ id: TaskID, _ body: (inout TaskModel) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        var task = tasks[index]
        body(&task)
        guard task != tasks[index] else { return }
        tasks[index] = task
        commit()
    }

    private func commit() {
        save(document)
        onChange?()
    }

    /// git 的錯誤保留 stderr 原文，不翻譯。
    static func describe(_ error: Error) -> String {
        switch error {
        case GitError.commandFailed(let stderr): stderr
        case GitError.gitNotFound(let detail): detail
        case GitError.notARepository: "不是 Git repository。"
        case TaskManagerError.invalidDraft(let problem): problem
        default: error.localizedDescription
        }
    }
}

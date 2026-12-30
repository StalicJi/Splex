import Foundation

enum TaskManagerError: Error, Equatable {
    /// 表單內容有問題，附上給使用者看的說明（與 `TaskPreview.problem` 相同）。
    case invalidDraft(String)
    /// 任務已不存在（例如已被清理）。
    case notFound
    /// 這個任務正在合併，暫時不能做其他操作。
    case busy
    /// commit 失敗、還原 squash 也失敗：主工作目錄仍有 squash 的暫存內容，附上兩次 git 的輸出。
    case mergeNotReverted(String)
    case hiddenChangesPreventMerge(HiddenWorktreeChanges)
    /// claude 從 CLI 開的任務已達 `TaskManager.cliTaskLimit` 個，附上目前計入的任務。
    case limitReached([TaskModel])
}

/// 建任務表單的即時預覽：送出後會產生的 branch 與 worktree 路徑，以及不能送出的原因。
struct TaskPreview: Equatable {
    let slug: String
    let branch: String
    let worktreePath: String
    /// nil 表示可以送出。
    let problem: String?
}

/// 按下「合併…」時的檢查結果；通過檢查前不做任何寫入。
enum MergeCheck: Equatable {
    case ready
    /// 給使用者看的原因，含要處理的檔案清單。
    case blocked(String)
    /// 基底 branch 已被刪除；列出可以改選的本機 branch。
    case baseBranchMissing(candidates: [String])
}

enum HiddenWorktreeChanges: Equatable {
    case paths([String])
    case inspectionFailed(String)

    func isCovered(by acknowledged: Self) -> Bool {
        switch (self, acknowledged) {
        case (.paths(let paths), _) where paths.isEmpty:
            return true
        case (.paths(let paths), .paths(let known)):
            return Set(paths.map { Data($0.utf8) }).isSubset(of: Set(known.map { Data($0.utf8) }))
        case (.inspectionFailed, .inspectionFailed):
            return true
        default:
            return false
        }
    }

    static func displayList(_ paths: [String]) -> String {
        TaskManager.list(paths, format: escapeControls)
    }

    private static func escapeControls(_ path: String) -> String {
        path.unicodeScalars.map { scalar in
            switch scalar {
            case "\n": "\\n"
            case "\r": "\\r"
            case "\t": "\\t"
            case "\\": "\\\\"
            case _ where CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar):
                "\\u{\(String(scalar.value, radix: 16))}"
            default: String(scalar)
            }
        }.joined()
    }
}

/// 丟棄前確認對話框要列出的內容。
struct DiscardSummary: Equatable {
    /// 任務 branch 相對建任務時的基底多了幾個 commit。
    let commitCount: Int
    let uncommittedCount: Int
    let worktreePath: String
    var hiddenChanges: HiddenWorktreeChanges = .paths([])
}

/// `TaskManager.unsettledWork` 的結果。
struct UnsettledWork: Equatable {
    let uncommittedCount: Int
    /// 既沒合併進基底 branch、也還沒 push 到任何遠端的 commit 數。
    let unsettledCommitCount: Int
}

/// 建任務表單的預設值。
struct TaskFormDefaults: Equatable {
    let repositoryRoot: String
    let branches: [String]
    let baseBranch: String
}

/// 任務流程的唯一入口：建立、審閱、合併、丟棄與清理。
///
/// 任務模組依賴 `WorkspaceManager`，反過來不成立：Workspace 不知道自己是不是任務。
/// 狀態改變都會存檔並呼叫 `onChange`。
@MainActor
final class TaskManager {
    /// 任務第一個終端機的啟動指令。從 Finder 開啟的 App 的 PATH 找不到 claude／codex，所以先進入使用者的登入互動 shell；
    /// 任務描述只經環境變數 `SPLEX_TASK_PROMPT` 傳遞，不必處理跳脫。agent 結束後留在 worktree 的 shell。
    /// `--` 讓以 `-` 開頭的描述（例如 Markdown 清單）不被當成 agent 的選項。
    ///
    /// 開頭不能寫 `exec`：Ghostty 在 macOS 會把指令包成 `bash -c "exec -l <指令>"`，
    /// 再加一個 `exec` 會變成去執行名為 exec 的程式而失敗（`exec: exec: not found`）。
    ///
    /// 各 agent 是否接受 `--` 加位置參數的 prompt 要逐一實測，所以每個 agent 各寫一條完整字串，不用樣板代入。
    static func launchCommand(for agent: TaskAgent) -> String {
        switch agent {
        case .claude: #""${SHELL:-/bin/zsh}" -lic 'claude -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#
        case .codex: #""${SHELL:-/bin/zsh}" -lic 'codex -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#
        }
    }
    static let promptEnvironmentKey = "SPLEX_TASK_PROMPT"
    /// claude 從 CLI 開的任務（`origin != nil`）最多同時存在幾個；遺失與清理未完成的也算，手動建立的不算。
    static let cliTaskLimit = 5

    struct Draft: Equatable {
        var repositoryRoot: String
        var baseBranch: String
        var name: String
        var prompt: String
        var agentType: TaskAgent = .claude
        var acceptanceCriteria: [String] = []
        /// 只有 CLI 開的 codex 任務會用到（`splex task new --full-access`）。
        var fullAccess = false
        var issueURL: String? = nil
    }

    private(set) var tasks: [TaskModel]
    var onChange: (() -> Void)?
    var onTaskRemoved: ((TaskID, TaskRemovalReason) -> Void)?
    /// 開始合併（`commitAll` 之前）與丟棄／重試清理（刪 Workspace、worktree 與紀錄之前）都會呼叫並等它返回，
    /// 此時任務已標成進行中；讓檢查先真的停下來，不會和合併搶 index.lock，也不會在被刪掉的 worktree 裡繼續跑（spec 5.3）。
    var onWillReleaseWorktree: ((TaskID) async -> Void)?
    /// 合併進行中的任務（squash 已放進暫存區、還沒 commit 或取消）；期間拒絕丟棄、清理與再次合併。不寫進紀錄。
    private var busyTaskIDs: Set<TaskID> = []
    /// commit 訊息 sheet 開著的任務放進主工作目錄的 squash。
    private var stagedSquashes: [TaskID: StagedSquash] = [:]

    private let workspaces: WorkspaceManager
    private let git: TaskGit
    private let save: (TaskDocument) -> Void
    private let directoryExists: (String) -> Bool
    private let now: () -> Date
    private let flushWrites: () -> Void
    /// 最後一個排進來的建立請求；下一個建立先等它結束（不論成敗）。
    private var creationTail: Task<Void, Never>?

    init(
        workspaces: WorkspaceManager, git: TaskGit, document: TaskDocument, save: @escaping (TaskDocument) -> Void,
        directoryExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        now: @escaping () -> Date = Date.init, flush: @escaping () -> Void = {}
    ) {
        self.workspaces = workspaces
        self.git = git
        self.tasks = document.tasks
        self.save = save
        self.directoryExists = directoryExists
        self.now = now
        self.flushWrites = flush
        interruptRunningChecks()
    }

    /// App 結束或當掉時檢查還在跑；重新啟動後沒有程序了，記為中斷。
    /// 被打斷的步驟沒有結果，從 running 改回 pending（與 `TaskCheckCoordinator.stopAll` 一致）。
    private func interruptRunningChecks() {
        var changed = false
        for index in tasks.indices where tasks[index].lastCheck?.outcome == .running {
            guard var run = tasks[index].lastCheck else { continue }
            run.outcome = .interrupted
            for step in run.steps.indices where run.steps[step].state == .running { run.steps[step].state = .pending }
            tasks[index].lastCheck = run
            changed = true
        }
        if changed { save(document) }
    }

    var document: TaskDocument { TaskDocument(tasks: tasks) }

    /// 同步等背景的存檔寫完（App 結束前呼叫）。
    func flush() {
        flushWrites()
    }

    func task(_ id: TaskID) -> TaskModel? {
        tasks.first { $0.id == id }
    }

    func task(forWorkspace id: WorkspaceID) -> TaskModel? {
        tasks.first { $0.workspaceID == id }
    }

    func isBusy(_ id: TaskID) -> Bool {
        busyTaskIDs.contains(id)
    }

    // MARK: - 建立

    /// `directory` 所屬 repo 的主工作目錄、本機 branch 與目前的 branch（detached 時用第一個 branch）；
    /// 不在 repo 裡時回傳 nil。
    func formDefaults(forDirectory directory: String) async -> TaskFormDefaults? {
        guard let root = try? await git.mainWorktreeRoot(containing: directory),
              let branches = try? await git.localBranches(repository: root), let first = branches.first
        else { return nil }
        let current = (try? await git.currentBranch(repository: root)) ?? nil
        return TaskFormDefaults(repositoryRoot: root, branches: branches, baseBranch: current ?? first)
    }

    func preview(_ draft: Draft) async -> TaskPreview {
        await preview(draft, branchNameSource: draft.name)
    }

    private func preview(_ draft: Draft, branchNameSource: String) async -> TaskPreview {
        let prefix = TaskSlug.branch(for: "")
        // 紀錄以外的 `task/` branch（例如上次留下的）也算用過，日期編號才不會一直撞到「branch 已存在」。
        let taskBranches = draft.repositoryRoot.isEmpty
            ? [] : ((try? await git.localBranches(repository: draft.repositoryRoot)) ?? []).filter { $0.hasPrefix(prefix) }
        let existingSlugs = Set((tasks.map(\.branch) + taskBranches).map { String($0.dropFirst(prefix.count)) })
        let slug = TaskSlug.resolve(name: branchNameSource, date: now(), existing: existingSlugs) { [directoryExists] in
            directoryExists(TaskSlug.worktreePath(for: $0, repositoryRoot: draft.repositoryRoot))
        }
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
            return "請輸入任務描述，它會成為 \(draft.agentType.rawValue) 的第一個 prompt。"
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

    /// 建 worktree 與 branch → 初始化 worktree → 建 Workspace 並啟動任務的 agent → 存紀錄。表單與 CLI 共用。
    ///
    /// 建立請求依序執行：前一個結束（不論成敗）才開始下一個，所以上限檢查與預覽看得到前一個建好的任務，
    /// 預覽確認過的 branch 與路徑也不會被 Splex 自己的另一個建立搶走。
    /// `origin` 不為 nil 時檢查 CLI 任務上限，而且不切換到新 Workspace。
    /// 失敗時倒序移除這次建的 worktree 與 branch，不留下紀錄；branch 或資料夾被外部搶先時這次沒建任何東西，不移除。
    @discardableResult
    func create(_ draft: Draft, origin: TaskOrigin? = nil) async throws -> TaskID {
        try await create(draft, origin: origin, botName: nil)
    }

    func createBotTask(repository: String, name: String, prompt: String, botName: String) async throws -> TaskID {
        let root = try await git.mainWorktreeRoot(containing: repository)
        let draft = Draft(repositoryRoot: root, baseBranch: "", name: name, prompt: prompt, agentType: .codex)
        return try await create(draft, origin: nil, botName: botName)
    }

    private func create(_ draft: Draft, origin: TaskOrigin?, botName: String?) async throws -> TaskID {
        let previous = creationTail
        let creation = Task {
            await previous?.value
            // 排隊期間呼叫端取消了：輪到時直接結束，不碰 git。
            try Task.checkCancellation()
            var draft = draft
            if botName != nil {
                guard let branch = try await git.currentBranch(repository: draft.repositoryRoot) else {
                    throw TaskManagerError.invalidDraft("主工作目錄是 detached HEAD，請先切到本機 branch。")
                }
                draft.baseBranch = branch
            }
            return try await self.performCreate(draft, origin: origin, botName: botName)
        }
        creationTail = Task { _ = await creation.result }
        // 建立在另一個 Task 裡跑，呼叫端（表單按取消）的取消要轉過去，git 才會被中止並回滾。
        return try await withTaskCancellationHandler {
            try await creation.value
        } onCancel: {
            creation.cancel()
        }
    }

    private func performCreate(_ draft: Draft, origin: TaskOrigin?, botName: String?) async throws -> TaskID {
        if origin != nil {
            let openedFromCLI = tasks.filter { $0.origin != nil }
            if openedFromCLI.count >= Self.cliTaskLimit { throw TaskManagerError.limitReached(openedFromCLI) }
        }
        let preview = await preview(draft, branchNameSource: botName == nil ? draft.name : "")
        if let problem = preview.problem { throw TaskManagerError.invalidDraft(problem) }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseRef = botName == nil ? draft.baseBranch : "refs/heads/\(draft.baseBranch)"
        let baseCommit = try await git.commit(of: baseRef, repository: draft.repositoryRoot)
        do {
            try await git.addWorktree(
                repository: draft.repositoryRoot, path: preview.worktreePath, branch: preview.branch, baseCommit: baseCommit)
        } catch TaskGitError.alreadyExists {
            // 預覽之後被 Splex 以外的程序搶先建立：這次什麼都沒建，branch 與資料夾是別人的，不能移除。
            throw TaskManagerError.invalidDraft("branch 或資料夾已經被其他程式建立，請換一個名稱。")
        } catch {
            // 其他錯誤或使用者取消（git 被中途結束）時可能已建了一半；預覽確認過 branch 原本不存在，可以放心移除。
            await rollBack(draft, preview)
            throw error
        }

        let project = workspaces.project(forRepository: draft.repositoryRoot)
        do {
            if let project, let setup = project.worktreeSetup {
                try await WorktreeSetupRunner.run(
                    setup, project: project, repositoryRoot: draft.repositoryRoot, worktreePath: preview.worktreePath)
            }
            try Task.checkCancellation()
        } catch {
            await rollBack(draft, preview)
            throw error
        }

        let checks = project?.checkSettings?.checks ?? []
        let launchPrompt = TaskBrief.launchPrompt(
            description: draft.prompt, criteria: draft.acceptanceCriteria, checks: checks)
        let firstLaunch: SessionLaunch?
        if botName != nil {
            firstLaunch = nil
        } else if origin == nil {
            firstLaunch = SessionLaunch(
                command: Self.launchCommand(for: draft.agentType), environment: [Self.promptEnvironmentKey: launchPrompt])
        } else {
            switch draft.agentType {
            case .claude:
                firstLaunch = ClaudeBackgroundSession.launch(name: preview.slug, prompt: launchPrompt)
            case .codex:
                firstLaunch = CodexFolderTrust.sessionLaunch(
                    prompt: launchPrompt, workingDirectory: preview.worktreePath, fullAccess: draft.fullAccess)
            }
        }
        let workspaceID: WorkspaceID
        do {
            workspaceID = try workspaces.createWorkspace(
                name: name, workingDirectory: preview.worktreePath, linkToProject: false,
                firstLaunch: firstLaunch,
                select: origin == nil && botName == nil, projectID: project?.id)
        } catch {
            await rollBack(draft, preview)
            throw error
        }

        var task = TaskModel(
            id: TaskID(), name: name, prompt: draft.prompt, repositoryRoot: draft.repositoryRoot,
            baseBranch: draft.baseBranch, baseCommit: baseCommit, branch: preview.branch,
            worktreePath: preview.worktreePath, workspaceID: workspaceID, state: .working, createdAt: now(),
            origin: origin, botName: botName, issueURL: draft.issueURL, agentType: draft.agentType)
        task.acceptanceCriteria = draft.acceptanceCriteria
        tasks.append(task)
        commit()
        return task.id
    }

    /// 新建立 Project 後，把同一個 repository 的既有任務 Workspace 補關聯上去。
    func linkTaskWorkspaces(ofRepository root: String, toProject projectID: ProjectID) {
        for task in tasks where task.repositoryRoot == root {
            workspaces.linkWorkspace(task.workspaceID, toProject: projectID)
        }
    }

    /// 倒序移除這次建立的 worktree 與 branch，完成後才返回。
    ///
    /// 使用者取消時這裡在已取消的 Task 裡，git 指令會繼承取消、還沒啟動就被中止（`GitCommandRunner`），
    /// 所以另開一個不繼承取消的 Task 跑完回滾。
    private func rollBack(_ draft: Draft, _ preview: TaskPreview) async {
        let git = git
        await Task {
            try? await git.removeWorktree(repository: draft.repositoryRoot, path: preview.worktreePath)
            try? await git.deleteBranch(preview.branch, repository: draft.repositoryRoot)
        }.value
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
        for task in tasks where task.state == .working || task.state == .reviewing {
            guard !isBusy(task.id) else { continue }
            let branchExists = try? await git.branchExists(task.branch, repository: task.repositoryRoot)
            // 等 Git 時其他操作可能移除任務、切換到審閱或開始清理。回來後以 ID 取目前的紀錄。
            guard let index = tasks.firstIndex(where: { $0.id == task.id }),
                  tasks[index].state == task.state, !isBusy(task.id) else { continue }
            let state: TaskState
            if workspaces.workspace(task.workspaceID) == nil || !directoryExists(task.worktreePath) {
                state = .missing
            } else if let branchExists {
                state = branchExists ? .working : .missing
            } else {
                continue
            }
            if tasks[index].state != state {
                tasks[index].state = state
                changed = true
            }
        }
        if changed { commit() }
    }

    // MARK: - 審閱

    /// 審閱畫面的摘要與變更清單：任務 worktree 目前內容對上它和基底的分岔點。
    func reviewChanges(_ id: TaskID) async throws -> TaskReviewChanges {
        guard let task = task(id) else { throw TaskManagerError.notFound }
        let review = try await git.review(worktree: task.worktreePath, baseBranch: task.baseBranch)
        return TaskReviewChanges(review: review, worktree: task.worktreePath, git: git)
    }

    // MARK: - 合併

    /// spec 5.1 步驟 1、2：主工作目錄必須停在基底、暫存區為空，未暫存的修改不能和任務改到同一個檔案。
    func checkMerge(_ id: TaskID) async throws -> MergeCheck {
        guard let task = task(id) else { return .blocked("找不到這個任務。") }
        guard try await git.branchExists(task.baseBranch, repository: task.repositoryRoot) else {
            let candidates = try await git.localBranches(repository: task.repositoryRoot).filter { $0 != task.branch }
            return .baseBranchMissing(candidates: candidates)
        }
        let head = try await git.headBranch(worktree: task.worktreePath)
        guard head == task.branch else {
            return .blocked("任務資料夾目前不在 \(task.branch) 上（現在是 \(head ?? "detached HEAD")），請切回後再合併。")
        }
        let status = try await git.mainTreeStatus(repository: task.repositoryRoot)
        guard status.branch == task.baseBranch else {
            return .blocked("主工作目錄目前在 \(status.branch ?? "detached HEAD")，請先切回 \(task.baseBranch) 再合併。")
        }
        guard status.stagedPaths.isEmpty else {
            return .blocked("主工作目錄有已暫存的修改，會被混進合併的 commit：\(Self.list(status.stagedPaths))。請先 commit 或取消暫存。")
        }
        let review = try await git.review(worktree: task.worktreePath, baseBranch: task.baseBranch)
        let taskPaths = Set(review.changes.flatMap { [$0.path, $0.oldPath].compactMap { $0 } })
        let overlap = status.unstagedOrUntrackedPaths.filter(taskPaths.contains)
        guard overlap.isEmpty else {
            return .blocked("主工作目錄裡這些檔案有尚未 commit 的修改，和任務改到同一個檔案：\(Self.list(overlap))。請先處理後再合併。")
        }
        return .ready
    }

    /// 寫入最近一次檢查；只在步驟邊界呼叫（spec 5.1），內容沒變時不存檔。
    func recordCheck(_ run: TaskCheckRun, for id: TaskID) {
        update(id) { $0.lastCheck = run }
    }

    /// 審閱時勾選的驗收條件；不存在的索引丟掉。
    func setConfirmedCriteria(_ indexes: Set<Int>, for id: TaskID) {
        update(id) { task in task.confirmedCriteria = indexes.filter { task.acceptanceCriteria.indices.contains($0) } }
    }

    func changeBaseBranch(_ id: TaskID, to branch: String) {
        update(id) { $0.baseBranch = branch }
    }

    /// spec 5.1 步驟 3、4：收齊 worktree 裡的修改並 squash 進主工作目錄，回傳預填的 commit 訊息。
    /// 衝突時已還原，拋出 `TaskGitError.conflicts`，任務留在審閱中。
    func beginMerge(_ id: TaskID) async throws -> String {
        guard let task = task(id) else { throw TaskManagerError.notFound }
        guard !isBusy(id) else { throw TaskManagerError.busy }
        let issueTitle = task.issueURL.map { _ in Self.issueMergeTitle(for: task) }
        busyTaskIDs.insert(id)
        await onWillReleaseWorktree?(id)
        do {
            let hiddenChanges = await inspectHiddenChanges(task)
            guard hiddenChanges.isCovered(by: .paths([])) else {
                throw TaskManagerError.hiddenChangesPreventMerge(hiddenChanges)
            }
            _ = try await git.commitAll(
                worktree: task.worktreePath, message: "Splex: 合併前收齊 \(issueTitle ?? task.name) 的修改")
            stagedSquashes[id] = try await git.squashMerge(branch: task.branch, repository: task.repositoryRoot)
        } catch {
            releaseBusy(id)
            throw error
        }
        return issueTitle ?? "\(task.name)\n\n\(task.prompt)"
    }

    /// 單據文字可能含關閉其他單的指令，合併時只帶去掉半形標點的名稱。
    private static func issueMergeTitle(for task: TaskModel) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in task.name.unicodeScalars {
            let asciiPunctuation = scalar.isASCII && !(65...90).contains(scalar.value)
                && !(97...122).contains(scalar.value) && !(48...57).contains(scalar.value)
            scalars.append(asciiPunctuation ? " " : scalar)
        }
        guard scalars.contains(where: { $0.properties.isAlphabetic || $0.properties.numericType != nil }) else {
            return task.branch
        }
        return scalars.split { $0.properties.isWhitespace }.map(String.init).joined(separator: " ")
    }

    func stagedTaskCommit(_ id: TaskID) -> String? {
        stagedSquashes[id]?.commit
    }

    func clearOrphanedBotNames(keeping taskIDs: Set<TaskID>) {
        let orphans = tasks.indices.filter { tasks[$0].botName != nil && !taskIDs.contains(tasks[$0].id) }
        guard !orphans.isEmpty else { return }
        for index in orphans { tasks[index].botName = nil }
        commit()
    }

    /// 取消 commit 訊息 sheet：還原 squash，任務留在審閱中。
    func cancelMerge(_ id: TaskID) async throws {
        guard let task = task(id), let squash = stagedSquashes.removeValue(forKey: id) else { return }
        defer { releaseBusy(id) }
        try await git.resetMerge(squash, repository: task.repositoryRoot)
    }

    /// commit 後清理；commit 失敗（例如 pre-commit hook 拒絕）時還原 squash 並拋出錯誤，任務留在審閱中。
    func finishMerge(_ id: TaskID, message: String) async throws {
        guard let task = task(id), let squash = stagedSquashes.removeValue(forKey: id) else { return }
        defer { releaseBusy(id) }
        do {
            try await git.commit(repository: task.repositoryRoot, message: message)
        } catch {
            do {
                try await git.resetMerge(squash, repository: task.repositoryRoot)
            } catch let resetError {
                throw TaskManagerError.mergeNotReverted("\(Self.describe(error))\n\(Self.describe(resetError))")
            }
            throw error
        }
        update(id) {
            $0.mergeCommitted = true
            $0.settledCommits = [squash.commit]
        }
        _ = await runCleanUp(id, from: .deleteWorkspace, acknowledged: .paths([]), validateBeforeClosingWorkspace: { _ in })
    }

    // MARK: - 丟棄與清理

    /// `splex task discard` 丟棄前的檢查：worktree 未 commit 的檔案數，以及 task branch 與 worktree 目前的 commit
    /// 既沒進基底 branch、也不在任何遠端追蹤分支的 commit 數（兩者取多的；agent 可能切走 branch 或停在 detached HEAD）。
    /// 已 push 也算收好：l1-ems 這類 repo 只 push 任務分支、不合併（使用者 2026-12-15 決定）。
    func unsettledWork(_ id: TaskID) async throws -> UnsettledWork {
        guard let task = task(id) else { throw TaskManagerError.notFound }
        let uncommitted = try await git.uncommittedCount(worktree: task.worktreePath)
        var tips = [try await git.commit(of: "HEAD", repository: task.worktreePath)]
        if try await git.branchExists(task.branch, repository: task.repositoryRoot) {
            tips.append("refs/heads/\(task.branch)")
        }
        var unsettled = 0
        for tip in tips {
            let count = try await git.unsettledCommitCount(
                from: "refs/heads/\(task.baseBranch)", to: tip, repository: task.repositoryRoot)
            unsettled = max(unsettled, count)
        }
        return UnsettledWork(uncommittedCount: uncommitted, unsettledCommitCount: unsettled)
    }

    func discardSummary(_ id: TaskID, observed: HiddenWorktreeChanges? = nil) async throws -> DiscardSummary {
        guard let task = task(id) else { throw TaskManagerError.notFound }
        let commits = (try? await git.commitCount(from: task.baseCommit, to: task.branch, repository: task.repositoryRoot)) ?? 0
        // worktree 遺失時讀不到，沒有未 commit 的檔案可以丟。
        let uncommitted = (try? await git.uncommittedCount(worktree: task.worktreePath)) ?? 0
        guard let current = self.task(id) else { throw TaskManagerError.notFound }
        let hiddenChanges: HiddenWorktreeChanges
        if Self.discardStart(current) == .deleteBranch {
            hiddenChanges = .paths([])
        } else if let observed {
            hiddenChanges = observed
        } else {
            hiddenChanges = await inspectHiddenChanges(current)
        }
        return DiscardSummary(
            commitCount: commits, uncommittedCount: uncommitted,
            worktreePath: task.worktreePath, hiddenChanges: hiddenChanges)
    }

    /// 合併進行中時不動作（UI 先用 `isBusy` 擋下並說明）。
    @discardableResult
    func discard(_ id: TaskID, acknowledged: HiddenWorktreeChanges = .paths([])) async -> HiddenWorktreeChanges? {
        await discard(id, acknowledged: acknowledged, validateBeforeClosingWorkspace: { _ in })
    }

    func discard(
        _ id: TaskID, acknowledged: HiddenWorktreeChanges = .paths([]),
        validateBeforeClosingWorkspace: (TaskModel) throws -> Void
    ) async rethrows -> HiddenWorktreeChanges? {
        guard !isBusy(id), let task = task(id) else { return nil }
        return try await runCleanUp(
            id, from: Self.discardStart(task), acknowledged: acknowledged,
            validateBeforeClosingWorkspace: validateBeforeClosingWorkspace)
    }

    @discardableResult
    func retryCleanup(_ id: TaskID) async -> HiddenWorktreeChanges? {
        guard !isBusy(id), case .cleanupFailed(let step, _) = task(id)?.state else { return nil }
        return await runCleanUp(id, from: step, acknowledged: .paths([]), validateBeforeClosingWorkspace: { _ in })
    }

    private static func discardStart(_ task: TaskModel) -> CleanupStep {
        if case .cleanupFailed(let step, _) = task.state { return step }
        return .deleteWorkspace
    }

    /// 清理一直失敗（例如主 repo 已被搬走）或任務遺失時的出口：只移除紀錄，剩下的由使用者手動處理。
    func forget(_ id: TaskID) {
        guard !isBusy(id), let task = task(id) else { return }
        switch task.state {
        case .cleanupFailed, .missing:
            removeRecord(task, reason: task.mergeCommitted ? .merged : .forgotten)
        case .working, .reviewing:
            return
        }
    }

    /// 清理期間也算進行中，避免重試清理被連按。
    private func runCleanUp(
        _ id: TaskID, from firstStep: CleanupStep, acknowledged: HiddenWorktreeChanges,
        validateBeforeClosingWorkspace: (TaskModel) throws -> Void
    ) async rethrows -> HiddenWorktreeChanges? {
        busyTaskIDs.insert(id)
        defer { releaseBusy(id) }
        await onWillReleaseWorktree?(id)
        guard let task = task(id) else { return nil }
        if firstStep != .deleteBranch, let blocked = await unacknowledgedChanges(task, acknowledged: acknowledged) {
            if task.mergeCommitted || Self.cleanupFailed(task) {
                recordHiddenCleanupFailure(task, step: firstStep, changes: blocked)
            }
            return blocked
        }
        return try await cleanUp(
            task, from: firstStep, acknowledged: acknowledged, validateBeforeClosingWorkspace: validateBeforeClosingWorkspace)
    }

    /// 依序：結束終端機並刪 Workspace → 移除 worktree → 刪任務 branch → 刪紀錄。
    /// 任一步失敗時停在那一步（已完成的不回復），記下錯誤，之後從那一步重試。
    private func cleanUp(
        _ task: TaskModel, from firstStep: CleanupStep, acknowledged: HiddenWorktreeChanges,
        validateBeforeClosingWorkspace: (TaskModel) throws -> Void
    ) async rethrows -> HiddenWorktreeChanges? {
        let id = task.id
        // CLI 在隱藏修改查詢結束後，用當下的任務同步驗證。從這裡到刪 Workspace 不能再暫停。
        if firstStep == .deleteWorkspace {
            guard let current = self.task(id) else { return nil }
            try validateBeforeClosingWorkspace(current)
        }
        for step in CleanupStep.allCases.drop(while: { $0 != firstStep }) {
            do {
                switch step {
                case .deleteWorkspace:
                    if workspaces.workspace(task.workspaceID) != nil { workspaces.deleteWorkspace(task.workspaceID) }
                case .removeWorktree:
                    if try await preserveLateChanges(task) { return nil }
                    if let blocked = await unacknowledgedChanges(task, acknowledged: acknowledged) {
                        recordHiddenCleanupFailure(task, step: step, changes: blocked)
                        return blocked
                    }
                    // 隱藏修改查詢期間可能又有一般修改。查完後立刻接續移除 worktree。
                    if task.mergeCommitted, try await preserveLateChanges(task) { return nil }
                    try await git.removeWorktree(repository: task.repositoryRoot, path: task.worktreePath)
                case .deleteBranch:
                    try await git.deleteBranch(task.branch, repository: task.repositoryRoot)
                }
            } catch {
                update(id) { $0.state = .cleanupFailed(step: step, message: Self.describe(error)) }
                return nil
            }
        }
        removeRecord(task, reason: task.mergeCommitted ? .merged : .discarded)
        return nil
    }

    private func inspectHiddenChanges(_ task: TaskModel) async -> HiddenWorktreeChanges {
        guard directoryExists(task.worktreePath) else { return .paths([]) }
        do {
            return .paths(try await git.hiddenWorktreeChanges(worktree: task.worktreePath))
        } catch {
            guard directoryExists(task.worktreePath) else { return .paths([]) }
            return .inspectionFailed(Self.describe(error))
        }
    }

    private func unacknowledgedChanges(
        _ task: TaskModel, acknowledged: HiddenWorktreeChanges
    ) async -> HiddenWorktreeChanges? {
        let changes = await inspectHiddenChanges(task)
        return changes.isCovered(by: acknowledged) ? nil : changes
    }

    private static func cleanupFailed(_ task: TaskModel) -> Bool {
        if case .cleanupFailed = task.state { return true }
        return false
    }

    private func recordHiddenCleanupFailure(_ task: TaskModel, step: CleanupStep, changes: HiddenWorktreeChanges) {
        let prefix = task.mergeCommitted ? "已合併到 \(task.baseBranch)，只剩清理還沒完成。" : ""
        let detail: String
        switch changes {
        case .paths(let paths):
            let notMerged = task.mergeCommitted ? "沒有收進這次合併，" : ""
            let keep = task.mergeCommitted ? "要保留就先取出這些修改；不需要" : "不需要"
            detail = "任務資料夾有 \(paths.count) 個檔案的修改被 Git 標記隱藏，\(notMerged)先保留下來："
                + "\(HiddenWorktreeChanges.displayList(paths))。\(keep)就按「重試清理」，確認後一起刪除。"
        case .inspectionFailed(let reason):
            detail = "無法檢查任務資料夾有沒有被 Git 標記隱藏的修改，先保留下來。原因：\(reason)"
        }
        update(task.id) { $0.state = .cleanupFailed(step: step, message: prefix + detail) }
    }

    private func removeRecord(_ task: TaskModel, reason: TaskRemovalReason) {
        tasks.removeAll { $0.id == task.id }
        commit()
        onTaskRemoved?(task.id, reason)
    }

    static let lateChangesCommitMessage = "Splex: 合併之後才寫入、沒有收進合併的修改"

    /// commit 訊息 sheet 開著時 agent 又寫了檔案或自己 commit：都沒收進合併，移除 worktree、刪 branch 會把它們弄丟。
    /// 已合併的任務先把殘留的檔案 commit 起來，再看任務停在哪個 commit；有沒收進去的就回傳 true，清理停下來讓使用者決定。
    /// 說明過的 commit 記進 `settledCommits`，重試時不再停。
    private func preserveLateChanges(_ task: TaskModel) async throws -> Bool {
        guard let current = self.task(task.id), current.mergeCommitted else { return false }
        let savedLeftovers = try await git.commitAll(worktree: task.worktreePath, message: Self.lateChangesCommitMessage)
        // 舊版紀錄的任務不知道合併到哪個 commit，只能看有沒有殘留的檔案。
        var unsettled: Set<String> = []
        if !current.settledCommits.isEmpty {
            // worktree 可能不在任務 branch 上（agent 切走或 detached HEAD），兩邊都要看。
            var tips: Set<String> = [try await git.commit(of: "HEAD", repository: task.worktreePath)]
            if try await git.branchExists(task.branch, repository: task.repositoryRoot) {
                tips.insert(try await git.commit(of: "refs/heads/\(task.branch)", repository: task.repositoryRoot))
            }
            unsettled = tips.subtracting(current.settledCommits)
            update(task.id) { $0.settledCommits += unsettled.sorted() }
        }
        guard savedLeftovers || !unsettled.isEmpty else { return false }
        update(task.id) { $0.state = .cleanupFailed(step: .removeWorktree, message: Self.lateChangesNotice(task)) }
        return true
    }

    private static func lateChangesNotice(_ task: TaskModel) -> String {
        "合併之後任務又有新的修改，沒有收進這次的合併。修改都在 branch \(task.branch) 或任務資料夾目前的 commit 上，"
            + "任務資料夾與 branch 都先保留；需要時從那裡取回（例如 git cherry-pick），確認不需要後再重試清理。"
    }

    // MARK: - 輔助

    private func releaseBusy(_ id: TaskID) {
        if busyTaskIDs.remove(id) != nil { onChange?() }
    }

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

    /// 檔案清單最多列 10 個，其餘以數量表示。
    nonisolated fileprivate static func list(_ paths: [String], format: (String) -> String = { $0 }) -> String {
        let shown = paths.prefix(10).map(format).joined(separator: "、")
        return paths.count > 10 ? "\(shown) 等 \(paths.count) 個檔案" : shown
    }

    private static func hiddenMergeNotice(_ changes: HiddenWorktreeChanges) -> String {
        let prefix = "還沒有合併，主工作目錄沒有變動。"
        switch changes {
        case .paths(let paths):
            return prefix + "任務有 \(paths.count) 個檔案的修改被 Git 標記隱藏，不會收進合併，之後會隨任務資料夾一起刪除："
                + HiddenWorktreeChanges.displayList(paths) + "\n"
                + "請在任務的終端機對每個檔案分兩次執行：\n"
                + "git update-index --no-assume-unchanged -- <檔案>\n"
                + "git update-index --no-skip-worktree -- <檔案>\n"
                + "要收進合併就接著 git add、commit；不要就還原檔案。處理完再合併一次。"
        case .inspectionFailed(let reason):
            return prefix + "無法檢查任務有沒有被 Git 標記隱藏的修改。原因：\(reason)"
        }
    }

    /// git 的錯誤保留 stderr 原文，不翻譯。
    static func describe(_ error: Error) -> String {
        switch error {
        case GitError.commandFailed(let stderr): stderr
        case GitError.gitNotFound(let detail): detail
        case GitError.notARepository: "不是 Git repository。"
        case TaskManagerError.invalidDraft(let problem): problem
        case TaskManagerError.notFound: "找不到這個任務。"
        case TaskManagerError.busy: "這個任務正在處理中，請稍候。"
        case TaskManagerError.mergeNotReverted(let detail):
            "主工作目錄仍留著 squash 的暫存內容，請自行處理。暫存區可能有其他人的修改，不要直接執行 git reset --merge。\n\(detail)"
        case TaskManagerError.hiddenChangesPreventMerge(let changes): hiddenMergeNotice(changes)
        case TaskGitError.stagedChanges(let paths):
            "主工作目錄有已暫存的修改，會被混進合併的 commit：\(list(paths))。請先 commit 或取消暫存。"
        case TaskGitError.squashModified(let paths):
            "這些檔案在合併放進來之後又被改過，為了不蓋掉那些修改，沒有還原：\(list(paths))。"
        default: error.localizedDescription
        }
    }
}

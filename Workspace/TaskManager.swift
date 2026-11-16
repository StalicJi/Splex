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
    /// claude 從 CLI 開的任務已達 `TaskManager.cliTaskLimit` 個，附上目前計入的任務。
    case limitReached([TaskModel])
    /// 主管名下進行中的任務加上建立／重開中的預留已達主管的並行上限。
    case supervisorLimitReached(maxWorking: Int, working: Int, reserved: Int)
    /// worktree 初始化失敗、逾時或無法啟動，附上原因與指令輸出尾端；已回滾 worktree 與 branch。
    case setupFailed(String)
    /// 任務目前的狀態不能做這個操作，附上說明。
    case wrongState(String)
    /// 送出前的檢查沒通過，附上原因（沒有檢查結果、檢查未通過、程式碼在檢查後改過）。
    case checksNotPassed(String)
    /// GitLab 上的 merge request 還不能讓任務清理，附上查到的狀態。
    case notMerged(MergeRequestOutcome)
    /// 查不到 GitLab 上的狀態，附上原因。
    case gitLabUnavailable(String)
}

/// repo 主管名下任務的並行規則。
struct SupervisedTaskPolicy: Equatable {
    /// 同一個主管同時「進行中」（`.working`）的任務上限。
    /// nil 表示有主管、但它的設定讀不到（資料夾不見或 `supervisor.json` 壞掉）：此時不知道上限，
    /// 新增與重開任務一律拒絕，不能退回 CLI 上限照樣放行。
    let maxWorking: Int?
    let workerSettingsPath: String?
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

/// 丟棄前確認對話框要列出的內容。
struct DiscardSummary: Equatable {
    /// 任務 branch 相對建任務時的基底多了幾個 commit。
    let commitCount: Int
    let uncommittedCount: Int
    let worktreePath: String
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
    /// `--settings` 與它的值要分成兩個 `${…:+…}`：zsh 不對展開結果做 word splitting，
    /// 寫在同一個裡面會變成單一參數 `--settings <路徑>`；兩段都在變數未設時消失。
    /// `--` 讓以 `-` 開頭的描述（例如 Markdown 清單）不被當成 agent 的選項。
    ///
    /// 開頭不能寫 `exec`：Ghostty 在 macOS 會把指令包成 `bash -c "exec -l <指令>"`，
    /// 再加一個 `exec` 會變成去執行名為 exec 的程式而失敗（`exec: exec: not found`）。
    ///
    /// 各 agent 是否接受 `--` 加位置參數的 prompt 要逐一實測，所以每個 agent 各寫一條完整字串，不用樣板代入。
    static func launchCommand(for agent: TaskAgent) -> String {
        switch agent {
        case .claude: #""${SHELL:-/bin/zsh}" -lic 'claude ${SPLEX_TASK_SETTINGS:+--settings} ${SPLEX_TASK_SETTINGS:+"$SPLEX_TASK_SETTINGS"} -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#
        case .codex: #""${SHELL:-/bin/zsh}" -lic 'codex -- "$SPLEX_TASK_PROMPT"; exec "${SHELL:-/bin/zsh}" -l'"#
        }
    }
    static let promptEnvironmentKey = "SPLEX_TASK_PROMPT"
    static let portEnvironmentKey = "SPLEX_TASK_PORT"
    /// 主管開的工作 agent 要套用的 settings 檔路徑；只經環境變數傳入，不拼進指令字串，路徑有空白或引號也安全。
    static let settingsEnvironmentKey = "SPLEX_TASK_SETTINGS"
    /// claude 從 CLI 開的任務（`origin != nil`）最多同時存在幾個；遺失與清理未完成的也算，手動建立的不算。
    static let cliTaskLimit = 5
    static let supervisorConfigUnreadableMessage = "主管設定讀不到，請在 Splex 按「重新產生」。"

    struct Draft: Equatable {
        var repositoryRoot: String
        var baseBranch: String
        var name: String
        var prompt: String
        var agentType: TaskAgent = .claude
        var acceptanceCriteria: [String] = []
    }

    private(set) var tasks: [TaskModel]
    var onChange: (() -> Void)?
    /// 開始合併（`commitAll` 之前）與丟棄／重試清理（刪 Workspace、worktree 與紀錄之前）都會呼叫並等它返回，
    /// 此時任務已標成進行中；讓檢查先真的停下來，不會和合併搶 index.lock，也不會在被刪掉的 worktree 裡繼續跑（spec 5.3）。
    var onWillReleaseWorktree: ((TaskID) async -> Void)?
    /// 合併進行中的任務（squash 已放進暫存區、還沒 commit 或取消）；期間拒絕丟棄、清理與再次合併。不寫進紀錄。
    private var busyTaskIDs: Set<TaskID> = []
    /// 每個主管「正在占用、還沒反映在任務狀態」的 worker 名額：建立中的任務與正在貼意見重開的任務。
    /// 名額檢查和實際加入之間隔著 await，沒有預留就會讓同時進行的請求一起通過而超過上限。
    private var reservedSlots: [WorkspaceID: Int] = [:]
    /// 依任務來源 Workspace 查主管的並行規則；沒有規則表示不是主管任務（由第 3 期接上）。
    var supervisorPolicy: (WorkspaceID) -> SupervisedTaskPolicy? = { _ in nil }

    private let workspaces: WorkspaceManager
    private let git: TaskGit
    private let save: (TaskDocument) -> Void
    private let directoryExists: (String) -> Bool
    private let now: () -> Date
    private let flushWrites: () -> Void
    private let setupRunner: WorktreeSetupRunning
    private let mergeChecker: MergeRequestChecking?
    /// 最後一個排進來的建立請求；下一個建立先等它結束（不論成敗）。
    private var creationTail: Task<Void, Never>?

    init(
        workspaces: WorkspaceManager, git: TaskGit, document: TaskDocument, save: @escaping (TaskDocument) -> Void,
        directoryExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        now: @escaping () -> Date = Date.init, flush: @escaping () -> Void = {},
        setupRunner: WorktreeSetupRunning = WorktreeSetupRunner(),
        mergeChecker: MergeRequestChecking? = nil
    ) {
        self.workspaces = workspaces
        self.git = git
        self.tasks = document.tasks
        self.save = save
        self.directoryExists = directoryExists
        self.now = now
        self.flushWrites = flush
        self.setupRunner = setupRunner
        self.mergeChecker = mergeChecker
        interruptRunningChecks()
        workspaces.resumeLaunchOverride = { [weak self] in self?.resumeLaunch(for: $1, inWorkspace: $0) }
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
        let prefix = TaskSlug.branch(for: "")
        // 紀錄以外的 `task/` branch（例如上次留下的）也算用過，日期編號才不會一直撞到「branch 已存在」。
        let taskBranches = draft.repositoryRoot.isEmpty
            ? [] : ((try? await git.localBranches(repository: draft.repositoryRoot)) ?? []).filter { $0.hasPrefix(prefix) }
        let existingSlugs = Set((tasks.map(\.branch) + taskBranches).map { String($0.dropFirst(prefix.count)) })
        let slug = TaskSlug.resolve(name: draft.name, date: now(), existing: existingSlugs) { [directoryExists] in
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

    /// 建 worktree 與 branch → 建 Workspace 並以任務描述啟動任務的 agent → 存紀錄。表單（`origin` 為 nil）與 CLI 共用。
    ///
    /// 建立請求依序執行：前一個結束（不論成敗）才開始下一個，所以上限檢查與預覽看得到前一個建好的任務，
    /// 預覽確認過的 branch 與路徑也不會被 Splex 自己的另一個建立搶走。
    /// `origin` 不為 nil 時檢查 CLI 任務上限，而且不切換到新 Workspace。
    /// 失敗時倒序移除這次建的 worktree 與 branch，不留下紀錄；branch 或資料夾被外部搶先時這次沒建任何東西，不移除。
    @discardableResult
    func create(_ draft: Draft, origin: TaskOrigin? = nil) async throws -> TaskID {
        let previous = creationTail
        let creation = Task {
            await previous?.value
            // 排隊期間呼叫端取消了：輪到時直接結束，不碰 git。
            try Task.checkCancellation()
            return try await self.performCreate(draft, origin: origin)
        }
        creationTail = Task { _ = await creation.result }
        // 建立在另一個 Task 裡跑，呼叫端（表單按取消）的取消要轉過去，git 才會被中止並回滾。
        return try await withTaskCancellationHandler {
            try await creation.value
        } onCancel: {
            creation.cancel()
        }
    }

    private func performCreate(_ draft: Draft, origin: TaskOrigin?) async throws -> TaskID {
        // 預留的名額在整個建立流程（成功或失敗）結束時釋放；成功時任務已加入 tasks，不會重複計算。
        var reservedOwner: WorkspaceID?
        defer { if let reservedOwner { releaseWorkingSlot(for: reservedOwner) } }
        if let origin {
            if let policy = supervisorPolicy(origin.workspaceID) {
                try reserveWorkingSlot(for: origin.workspaceID, policy: policy)
                reservedOwner = origin.workspaceID
            } else {
                // 主管任務有自己的上限，不佔 claude 從 CLI 開任務的名額。
                let openedFromCLI = tasks.filter { task in
                    guard let owner = task.origin?.workspaceID else { return false }
                    return supervisorPolicy(owner) == nil
                }
                if openedFromCLI.count >= Self.cliTaskLimit { throw TaskManagerError.limitReached(openedFromCLI) }
            }
        }
        // 以所有現存任務紀錄（不論狀態）占用的 port 為準，避免和還沒清理的任務撞 port。
        guard let port = TaskPort.next(excluding: Set(tasks.compactMap(\.port))) else {
            throw TaskManagerError.invalidDraft("沒有可用的 port，請先清理已完成的任務。")
        }
        let preview = await preview(draft)
        if let problem = preview.problem { throw TaskManagerError.invalidDraft(problem) }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseCommit = try await git.commit(of: draft.baseBranch, repository: draft.repositoryRoot)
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
        if let setup = project?.worktreeSetup {
            let outcome = await setupRunner.run(
                setup, worktree: preview.worktreePath,
                environment: (project?.environment ?? [:]).merging([Self.portEnvironmentKey: String(port)]) { _, new in new })
            if let message = Self.setupFailureMessage(outcome) {
                await rollBack(draft, preview)
                throw TaskManagerError.setupFailed(message)
            }
        }

        let checks = project?.checkSettings?.checks ?? []
        let launchPrompt = TaskBrief.launchPrompt(
            description: draft.prompt, criteria: draft.acceptanceCriteria, checks: checks)
        var launchEnvironment = [Self.promptEnvironmentKey: launchPrompt, Self.portEnvironmentKey: String(port)]
        // codex 沒有 --settings，指令不讀這個變數，所以只對 claude 設定。
        if draft.agentType == .claude, let origin,
            let settingsPath = supervisorPolicy(origin.workspaceID)?.workerSettingsPath
        {
            launchEnvironment[Self.settingsEnvironmentKey] = settingsPath
        }
        let workspaceID: WorkspaceID
        do {
            workspaceID = try workspaces.createWorkspace(
                name: name, workingDirectory: preview.worktreePath, linkToProject: false,
                firstLaunch: SessionLaunch(
                    command: Self.launchCommand(for: draft.agentType),
                    environment: launchEnvironment),
                select: origin == nil, projectID: project?.id)
        } catch {
            await rollBack(draft, preview)
            throw error
        }

        var task = TaskModel(
            id: TaskID(), name: name, prompt: draft.prompt, repositoryRoot: draft.repositoryRoot,
            baseBranch: draft.baseBranch, baseCommit: baseCommit, branch: preview.branch,
            worktreePath: preview.worktreePath, workspaceID: workspaceID, state: .working, createdAt: now(),
            origin: origin, agentType: draft.agentType)
        task.acceptanceCriteria = draft.acceptanceCriteria
        task.port = port
        tasks.append(task)
        commit()
        return task.id
    }

    /// App 重開接回主管任務工作 agent 的 claude 對話時，沿用建立時的 settings 與 port（spec：工作 agent 一律套用
    /// worker-settings）；settings 路徑取目前主管的 policy。不是主管任務或不是 claude 時回 nil，照一般方式接回。
    private func resumeLaunch(for conversation: AgentConversation, inWorkspace id: WorkspaceID) -> SessionLaunch? {
        guard conversation.agent == .claude, let task = task(forWorkspace: id), let owner = task.origin?.workspaceID,
              let policy = supervisorPolicy(owner)
        else { return nil }
        var launch = conversation.resumeLaunch(settingsVariable: Self.settingsEnvironmentKey)
        launch.environment[Self.settingsEnvironmentKey] = policy.workerSettingsPath
        launch.environment[Self.portEnvironmentKey] = task.port.map(String.init)
        return launch
    }

    /// 新建立 Project（儲存檢查設定）後，把同一個 repository 的既有任務 Workspace 補關聯上去。
    func linkTaskWorkspaces(ofRepository root: String, toProject projectID: ProjectID) {
        for task in tasks where task.repositoryRoot == root {
            workspaces.linkWorkspace(task.workspaceID, toProject: projectID)
        }
    }

    /// 初始化成功回傳 nil；否則回傳給使用者看的失敗說明（含輸出尾端）。
    private static func setupFailureMessage(_ outcome: WorktreeSetupOutcome) -> String? {
        switch outcome {
        case .succeeded: nil
        case .failed(let exitCode, let tail): "初始化指令失敗（結束碼 \(exitCode)）。\n\(tail)"
        case .timedOut(let tail): "初始化指令逾時。\n\(tail)"
        case .couldNotStart(let reason): "初始化指令無法啟動：\(reason)"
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

    /// App 啟動時呼叫一次：Workspace、worktree 資料夾或任務 branch 不見的標成遺失；審閱中的回到進行中；等待 merge 的維持原狀。
    /// 清理未完成的任務不檢查，它的 Workspace 本來就可能已刪除。
    func reconcileOnLaunch() async {
        let checkedStates: [TaskState] = [.working, .reviewing, .awaitingMerge]
        var changed = false
        for task in tasks where checkedStates.contains(task.state) {
            let branchExists = (try? await git.branchExists(task.branch, repository: task.repositoryRoot)) ?? false
            // 查 branch 期間任務可能已被丟棄或改了狀態：依 id 重新找，找不到或已不需檢查就略過，不能沿用舊的位置。
            guard let index = tasks.firstIndex(where: { $0.id == task.id }), checkedStates.contains(tasks[index].state)
            else { continue }
            let isIntact = workspaces.workspace(task.workspaceID) != nil && directoryExists(task.worktreePath)
                && branchExists
            // 等待 merge 的任務完整時維持原狀（不退回進行中），遺失才標 missing。
            let intactState: TaskState = tasks[index].state == .awaitingMerge ? .awaitingMerge : .working
            let state: TaskState = isIntact ? intactState : .missing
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
        busyTaskIDs.insert(id)
        await onWillReleaseWorktree?(id)
        do {
            _ = try await git.commitAll(worktree: task.worktreePath, message: "Splex: 合併前收齊 \(task.name) 的修改")
            try await git.squashMerge(branch: task.branch, repository: task.repositoryRoot)
        } catch {
            busyTaskIDs.remove(id)
            throw error
        }
        return "\(task.name)\n\n\(task.prompt)"
    }

    /// 取消 commit 訊息 sheet：還原 squash，任務留在審閱中。
    func cancelMerge(_ id: TaskID) async throws {
        guard let task = task(id) else { return }
        defer { busyTaskIDs.remove(id) }
        try await git.resetMerge(repository: task.repositoryRoot)
    }

    /// commit 後清理；commit 失敗（例如 pre-commit hook 拒絕）時還原 squash 並拋出錯誤，任務留在審閱中。
    func finishMerge(_ id: TaskID, message: String) async throws {
        guard let task = task(id) else { return }
        defer { busyTaskIDs.remove(id) }
        do {
            try await git.commit(repository: task.repositoryRoot, message: message)
        } catch {
            do {
                try await git.resetMerge(repository: task.repositoryRoot)
            } catch let resetError {
                throw TaskManagerError.mergeNotReverted("\(Self.describe(error))\n\(Self.describe(resetError))")
            }
            throw error
        }
        await runCleanUp(id, from: .deleteWorkspace)
    }

    // MARK: - 主管任務：送出、重開與關閉

    /// 只數 `.working`：送出後等 merge 的任務不佔 worker 名額，主管才能繼續派新任務；
    /// 重開（`sendFeedback`）時再檢查一次，避免重開後超過上限。
    private func reserveWorkingSlot(for owner: WorkspaceID, policy: SupervisedTaskPolicy) throws {
        guard let maxWorking = policy.maxWorking else {
            throw TaskManagerError.wrongState(Self.supervisorConfigUnreadableMessage)
        }
        let working = tasks.filter { $0.origin?.workspaceID == owner && $0.state == .working }.count
        let reserved = reservedSlots[owner, default: 0]
        if working + reserved >= maxWorking {
            throw TaskManagerError.supervisorLimitReached(maxWorking: maxWorking, working: working, reserved: reserved)
        }
        reservedSlots[owner, default: 0] += 1
    }

    private func releaseWorkingSlot(for owner: WorkspaceID) {
        let remaining = reservedSlots[owner, default: 0] - 1
        reservedSlots[owner] = remaining > 0 ? remaining : nil
    }

    /// 檢查通過且程式碼沒再改過，才 commit 並 push 任務 branch；push 成功才進入等待 merge。
    /// push 失敗時任務維持進行中，`submittedCommit` 不變，可以直接重試。
    func submit(_ id: TaskID) async throws -> TaskModel {
        guard let task = task(id) else { throw TaskManagerError.notFound }
        guard !isBusy(id) else { throw TaskManagerError.busy }
        guard task.state == .working else { throw TaskManagerError.wrongState("只有進行中的任務可以送出。") }
        busyTaskIDs.insert(id)
        defer { busyTaskIDs.remove(id) }
        guard let check = task.lastCheck else {
            throw TaskManagerError.checksNotPassed("這個任務沒有檢查結果（Project 沒設定檢查或尚未執行）。")
        }
        guard check.outcome == .passed else { throw TaskManagerError.checksNotPassed("檢查未通過。") }
        let fingerprint = try await git.worktreeFingerprint(worktree: task.worktreePath)
        guard check.endFingerprint == fingerprint else {
            throw TaskManagerError.checksNotPassed("程式碼在檢查後改過，請重新執行檢查。")
        }
        // 沒有東西可 commit（false）時照樣往下：worktree 裡的 commit 可能早就做好了。
        _ = try await git.commitAll(worktree: task.worktreePath, message: "Task: \(task.name)")
        // 算指紋到 commitAll 之間 worktree 可能又被改過（commitAll 會收進所有檔案）：
        // commit 出來的 tree 必須就是檢查過的內容，否則不推。
        guard try await git.headTree(worktree: task.worktreePath) == fingerprint else {
            throw TaskManagerError.checksNotPassed("程式碼在檢查後改過，請重新執行檢查。")
        }
        let head = try await git.commit(of: "HEAD", repository: task.worktreePath)
        try await git.push(branch: task.branch, worktree: task.worktreePath)
        // push 期間狀態被改掉（例如開始審閱）就不能再覆寫；branch 已經推上去，照實回報。
        guard self.task(id)?.state == .working else {
            throw TaskManagerError.wrongState("任務在送出途中狀態已改變，branch 已推送但沒有標成等待 merge。")
        }
        update(id) {
            $0.submittedCommit = head
            $0.state = .awaitingMerge
        }
        guard let submitted = self.task(id) else { throw TaskManagerError.notFound }
        return submitted
    }

    /// 把審閱意見交給 `deliver` 貼進 agent。等待 merge 的任務要先確認還有名額，
    /// 而且只有真的貼上了才改回進行中；沒貼成功就維持原狀。
    func sendFeedback(
        _ id: TaskID, deliver: @MainActor () async -> ReviewFeedbackDelivery.Outcome
    ) async throws -> ReviewFeedbackDelivery.Outcome {
        guard let task = task(id) else { throw TaskManagerError.notFound }
        // 送出或關閉進行中：狀態隨時會變，這時貼意見會和它們互相覆蓋。
        guard !isBusy(id) else { throw TaskManagerError.busy }
        switch task.state {
        case .working:
            return await deliver()
        case .awaitingMerge:
            // deliver 期間先占住名額與任務，重開的結果才不會讓同時進行的請求超過上限，也不會被關閉清掉。
            busyTaskIDs.insert(id)
            defer { busyTaskIDs.remove(id) }
            var reservedOwner: WorkspaceID?
            defer { if let reservedOwner { releaseWorkingSlot(for: reservedOwner) } }
            if let owner = task.origin?.workspaceID, let policy = supervisorPolicy(owner) {
                try reserveWorkingSlot(for: owner, policy: policy)
                reservedOwner = owner
            }
            let outcome = await deliver()
            if outcome == .pasted { update(id) { $0.state = .working } }
            return outcome
        default:
            throw TaskManagerError.wrongState("只有進行中或等待 merge 的任務可以傳送意見。")
        }
    }

    /// 只有 GitLab 上已 merge 的 commit 正好是送出的那一個，才清理 worktree 與 branch；
    /// 同名 branch 可能在 merge 後又有新工作，不能只看有沒有 merge 過。
    func close(_ id: TaskID) async throws {
        guard let task = task(id) else { throw TaskManagerError.notFound }
        guard !isBusy(id) else { throw TaskManagerError.busy }
        guard task.state == .awaitingMerge, let commit = task.submittedCommit else {
            throw TaskManagerError.wrongState("只有已送出、等待 merge 的任務可以關閉。")
        }
        guard let mergeChecker else { throw TaskManagerError.gitLabUnavailable("沒有設定 GitLab 查詢") }
        busyTaskIDs.insert(id)
        let outcome: MergeRequestOutcome
        do {
            outcome = try await mergeChecker.check(branch: task.branch, commit: commit, repositoryRoot: task.repositoryRoot)
        } catch {
            busyTaskIDs.remove(id)
            throw TaskManagerError.gitLabUnavailable(Self.gitLabMessage(for: error))
        }
        busyTaskIDs.remove(id)
        guard outcome == .merged else { throw TaskManagerError.notMerged(outcome) }
        // 查詢期間任務可能已被改動：只有仍是送出時的那個狀態與 commit 才能清理。
        guard let current = self.task(id), current.state == .awaitingMerge, current.submittedCommit == commit else {
            throw TaskManagerError.wrongState("任務在查詢期間狀態已改變，沒有清理。")
        }
        await runCleanUp(id, from: .deleteWorkspace)
    }

    private static func gitLabMessage(for error: Error) -> String {
        switch error {
        case MergeCheckError.notGitLabProject: "這個 repo 不是設定的 GitLab 專案"
        case MergeCheckError.unavailable(let reason): reason
        default: describe(error)
        }
    }

    // MARK: - 丟棄與清理

    func discardSummary(_ id: TaskID) async throws -> DiscardSummary {
        guard let task = task(id) else { throw TaskManagerError.notFound }
        let commits = (try? await git.commitCount(from: task.baseCommit, to: task.branch, repository: task.repositoryRoot)) ?? 0
        // worktree 遺失時讀不到，沒有未 commit 的檔案可以丟。
        let uncommitted = (try? await git.uncommittedCount(worktree: task.worktreePath)) ?? 0
        return DiscardSummary(commitCount: commits, uncommittedCount: uncommitted, worktreePath: task.worktreePath)
    }

    /// 合併進行中時不動作（UI 先用 `isBusy` 擋下並說明）。
    func discard(_ id: TaskID) async {
        guard !isBusy(id) else { return }
        await runCleanUp(id, from: .deleteWorkspace)
    }

    func retryCleanup(_ id: TaskID) async {
        guard !isBusy(id), case .cleanupFailed(let step, _) = task(id)?.state else { return }
        await runCleanUp(id, from: step)
    }

    /// 清理一直失敗（例如主 repo 已被搬走）或任務遺失時的出口：只移除紀錄，剩下的由使用者手動處理。
    func forget(_ id: TaskID) {
        guard !isBusy(id), let task = task(id) else { return }
        switch task.state {
        case .cleanupFailed, .missing:
            tasks.removeAll { $0.id == id }
            commit()
        case .working, .reviewing, .awaitingMerge:
            return
        }
    }

    private static func describe(_ outcome: MergeRequestOutcome) -> String {
        switch outcome {
        case .merged: "已 merge"
        case .open: "還沒 merge"
        case .closedUnmerged: "已關閉但沒有 merge"
        case .mergedOtherCommit: "已 merge 的不是送出的那個 commit"
        case .notFound: "找不到 merge request"
        }
    }

    /// 清理期間也算進行中，避免重試清理被連按。
    private func runCleanUp(_ id: TaskID, from firstStep: CleanupStep) async {
        busyTaskIDs.insert(id)
        defer { busyTaskIDs.remove(id) }
        await onWillReleaseWorktree?(id)
        await cleanUp(id, from: firstStep)
    }

    /// 依序：結束終端機並刪 Workspace → 移除 worktree → 刪任務 branch → 刪紀錄。
    /// 任一步失敗時停在那一步（已完成的不回復），記下錯誤，之後從那一步重試。
    private func cleanUp(_ id: TaskID, from firstStep: CleanupStep) async {
        guard let task = task(id) else { return }
        for step in CleanupStep.allCases.drop(while: { $0 != firstStep }) {
            do {
                switch step {
                case .deleteWorkspace:
                    if workspaces.workspace(task.workspaceID) != nil { workspaces.deleteWorkspace(task.workspaceID) }
                case .removeWorktree:
                    try await git.removeWorktree(repository: task.repositoryRoot, path: task.worktreePath)
                case .deleteBranch:
                    try await git.deleteBranch(task.branch, repository: task.repositoryRoot)
                }
            } catch {
                update(id) { $0.state = .cleanupFailed(step: step, message: Self.describe(error)) }
                return
            }
        }
        tasks.removeAll { $0.id == id }
        commit()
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

    /// 檔案清單最多列 10 個，其餘以數量表示。
    private static func list(_ paths: [String]) -> String {
        let shown = paths.prefix(10).joined(separator: "、")
        return paths.count > 10 ? "\(shown) 等 \(paths.count) 個檔案" : shown
    }

    /// git 的錯誤保留 stderr 原文，不翻譯。
    static func describe(_ error: Error) -> String {
        switch error {
        case GitError.commandFailed(let stderr): stderr
        case GitError.gitNotFound(let detail): detail
        case GitError.notARepository: "不是 Git repository。"
        case TaskManagerError.invalidDraft(let problem): problem
        case TaskManagerError.notFound: "找不到這個任務。"
        case TaskManagerError.setupFailed(let detail): "worktree 初始化失敗，已還原。\n\(detail)"
        case TaskManagerError.busy: "這個任務正在處理中，請稍候。"
        case TaskManagerError.wrongState(let detail): detail
        case TaskManagerError.checksNotPassed(let detail): detail
        case TaskManagerError.notMerged(let outcome): "GitLab 上的 merge request 還不能清理：\(describe(outcome))。"
        case TaskManagerError.gitLabUnavailable(let detail): "查不到 GitLab 上的狀態：\(detail)"
        case TaskManagerError.mergeNotReverted(let detail):
            "主工作目錄仍留著 squash 的暫存內容，請手動執行 git reset --merge 或自行處理。\n\(detail)"
        default: error.localizedDescription
        }
    }
}

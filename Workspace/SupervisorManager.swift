import Foundation

/// 設定主管時要向 GitLab 問的事；測試換成假的實作，不碰真的 GitLab、git 或 Keychain。
protocol SupervisorGitLabLookup: Sendable {
    /// Splex 設定的 GitLab 網址；沒設定時為 nil。
    func baseURL() -> URL?
    /// repo 的 origin 對應的 GitLab 專案路徑（例如 `group/app`）；不是 GitLab 專案或查不到時為 nil。
    func projectPath(forRepository root: String) async -> String?
    /// 目前 token 的 GitLab 帳號；查不到時為 nil。
    func currentUsername() async -> String?
}

/// 正式版：用 Splex 的 GitLab 設定、repo 的 origin 與鑰匙圈裡的 token 查詢；任何錯誤都當成查不到。
struct LiveSupervisorGitLabLookup: SupervisorGitLabLookup {
    func baseURL() -> URL? {
        GitLabPreferences().baseURL
    }

    func projectPath(forRepository root: String) async -> String? {
        guard let gitLabURL = baseURL() else { return nil }
        return await Self.gitLabProjectPath(of: root, gitLabURL: gitLabURL)
    }

    func currentUsername() async -> String? {
        guard let gitLabURL = baseURL(), let token = try? await GitLabTokenReader().read() else { return nil }
        let client = GitLabClient(baseURL: gitLabURL, token: token, transport: URLSessionGitLabTransport())
        return try? await client.currentUser().username
    }

    /// `IssueScopeResolver` 綁在主執行緒，每次查詢建一個新的，不共用快取。
    @MainActor
    private static func gitLabProjectPath(of root: String, gitLabURL: URL) async -> String? {
        let scope = await IssueScopeResolver(probe: IssueLocationProbe()).scope(
            for: IssueLocation(directory: root, isSSHPane: false),
            settings: IssueScopeSettings(gitLabBaseURL: gitLabURL, isGitHubEnabled: false))
        guard case .project(.gitLab, let path) = scope else { return nil }
        return path
    }
}

/// 設定表單編輯的內容：`supervisor.json` 與 `RULES.md`。
struct SupervisorDraft: Equatable {
    var config: SupervisorConfig
    var rules: String
}

enum SupervisorRegenerateResult: Equatable {
    /// 用原本的設定與規則寫回（資料夾還讀得到，或記憶體裡有）。
    case restoredFromCache
    /// 原本的設定已找不到，用預設值重建；規則也回到預設。
    case rebuiltFromDefaults
}

enum SupervisorSaveResult: Equatable {
    case saved
    /// 主管允許清單（或 repo 目錄）變了，要重新啟動主管 claude 才會生效。
    case needsRestart
}

enum SupervisorError: LocalizedError, Equatable {
    case gitLabNotConfigured
    case notGitLabProject
    case invalidConfig(SupervisorConfig.Problem)
    case alreadyConfigured
    case notConfigured
    case folderMissing

    var errorDescription: String? {
        switch self {
        case .gitLabNotConfigured: "尚未在 Splex 設定 GitLab 網址，請先到設定填寫。"
        case .notGitLabProject: "這個 repo 的 origin 不是設定的 GitLab 上的專案，無法設定主管。"
        case .invalidConfig(let problem): Self.message(for: problem)
        case .alreadyConfigured: "這個 repo 已經有主管了。"
        case .notConfigured: "這個 repo 還沒有設定主管。"
        case .folderMissing: "主管資料夾不見了，請按「重新產生」；若無法重建，請移除主管後重新設定。"
        }
    }

    private static func message(for problem: SupervisorConfig.Problem) -> String {
        switch problem {
        case .noAuthors: "至少要有一位白名單作者。"
        case .pollOutOfRange: "輪詢間隔要在 \(SupervisorConfig.pollRange.lowerBound)～\(SupervisorConfig.pollRange.upperBound) 分鐘。"
        case .concurrencyOutOfRange:
            "並行上限要在 \(SupervisorConfig.concurrencyRange.lowerBound)～\(SupervisorConfig.concurrencyRange.upperBound) 之間。"
        case .retriesOutOfRange:
            "檢查失敗重試要在 \(SupervisorConfig.retriesRange.lowerBound)～\(SupervisorConfig.retriesRange.upperBound) 次。"
        case .emptyLabel: "狀態 label 不能空白。"
        case .duplicateLabels: "狀態 label 不能重複。"
        }
    }
}

/// repo 主管的唯一入口：主管資料夾、`ProjectModel.supervisor`、主管 Workspace，以及主管對任務的並行規則。
///
/// 設定（`supervisor.json` 與 `RULES.md`）以資料夾為準：編輯、儲存、重新產生都先讀資料夾（使用者可能手改過），
/// 讀到的內容存進記憶體快取。任務規則（`policy`）只查快取，App 剛開沒有快取時才讀資料夾。
/// 資料夾在執行中被刪掉時，快取讓「重新產生」能寫回原本的內容；連快取都沒有就用預設值重建。
@MainActor
final class SupervisorManager {
    /// 主管 claude 的啟動指令：從 Finder 開的 App 的 PATH 找不到 claude，所以透過登入互動 shell；結束後留在 shell。
    /// 開頭不能寫 `exec`（見 `TaskManager.launchCommand`）。
    static let launchCommand = #""${SHELL:-/bin/zsh}" -lic 'claude; exec "${SHELL:-/bin/zsh}" -l'"#

    private let workspaces: WorkspaceManager
    private let gitLab: SupervisorGitLabLookup
    private let folderRoot: URL
    private let fileExists: (URL) -> Bool
    private var drafts: [ProjectID: SupervisorDraft] = [:]

    /// 建構時就接上 `tasks.supervisorPolicy` 與 Workspace 刪除通知，呼叫端不必另外接線。
    init(
        workspaces: WorkspaceManager, tasks: TaskManager, gitLab: SupervisorGitLabLookup,
        folderRoot: URL = SupervisorFolder.defaultRoot,
        fileExists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) {
        self.workspaces = workspaces
        self.gitLab = gitLab
        self.folderRoot = folderRoot
        self.fileExists = fileExists
        tasks.supervisorPolicy = { [weak self] in self?.policy(forWorkspace: $0) }
        workspaces.onWorkspaceDeleted = { [weak self] in self?.workspaceWasDeleted($0) }
    }

    // MARK: - 查詢

    func binding(forRepository root: String) -> SupervisorBinding? {
        workspaces.project(forRepository: root)?.supervisor
    }

    /// 所有已建立主管 Workspace 的主管（排程敲門用）。
    var supervisorWorkspaceIDs: [WorkspaceID] {
        workspaces.projects.compactMap { $0.supervisor?.workspaceID }
    }

    /// 只要有綁定就回傳主管；`config` 為 nil 表示設定讀不到（資料夾不見或 `supervisor.json` 讀不懂，記憶體裡也沒有），
    /// 主管列據此顯示「重新產生」，任務規則據此拒絕新增與重開。
    func supervisor(forWorkspace id: WorkspaceID) -> (root: String, binding: SupervisorBinding, config: SupervisorConfig?)? {
        guard let project = workspaces.projects.first(where: { $0.supervisor?.workspaceID == id }),
              let binding = project.supervisor
        else { return nil }
        return (project.rootDirectory, binding, cachedDraft(of: project)?.config)
    }

    /// 設定讀不到時 `maxWorking` 為 nil（見 `SupervisedTaskPolicy`），不回 nil：回 nil 會讓任務改算 CLI 上限。
    func policy(forWorkspace id: WorkspaceID) -> SupervisedTaskPolicy? {
        guard let supervisor = supervisor(forWorkspace: id) else { return nil }
        return SupervisedTaskPolicy(
            maxWorking: supervisor.config?.maxConcurrent,
            workerSettingsPath: Self.folder(of: supervisor.binding).workerSettingsPath)
    }

    /// 已有主管就讀它目前的設定（以資料夾為準，使用者可能從「開啟資料夾」手改過）；
    /// 沒有（或讀不到）就用預設值，作者預填目前登入的 GitLab 帳號。
    func makeDraft(forRepository root: String) async throws -> SupervisorDraft {
        if let project = workspaces.project(forRepository: root), project.supervisor != nil,
           let existing = currentDraft(of: project) {
            return existing
        }
        return try await defaultDraft(forRepository: root)
    }

    private func defaultDraft(forRepository root: String) async throws -> SupervisorDraft {
        guard let gitLabURL = gitLab.baseURL() else { throw SupervisorError.gitLabNotConfigured }
        guard let projectPath = await gitLab.projectPath(forRepository: root) else {
            throw SupervisorError.notGitLabProject
        }
        let author = await gitLab.currentUsername()
        let checkCommands = workspaces.project(forRepository: root)?.checkSettings?.checks.map(\.command) ?? []
        let config = SupervisorDefaults.config(
            gitLabProject: projectPath, author: author, checkCommands: checkCommands,
            gitLabBaseURL: gitLabURL.absoluteString, repositoryRoot: Self.standardized(root))
        return SupervisorDraft(config: config, rules: SupervisorDefaults.rules)
    }

    // MARK: - 建立與編輯

    /// 寫出主管資料夾、記下主管，並在該 Project 群組開主管 Workspace 啟動 claude。
    @discardableResult
    func create(_ draft: SupervisorDraft, forRepository root: String) throws -> WorkspaceID {
        guard binding(forRepository: root) == nil else { throw SupervisorError.alreadyConfigured }
        let cleaned = try Self.validated(draft)
        let folder = chooseFolder(forRepository: root)
        try folder.write(config: cleaned.config, rules: cleaned.rules)

        var binding = SupervisorBinding(directory: folder.url.path)
        let projectID = workspaces.saveSupervisorBinding(binding, forRepository: root)
        let workspaceID: WorkspaceID
        do {
            workspaceID = try openWorkspace(forRepository: root, folder: folder, projectID: projectID)
        } catch {
            workspaces.saveSupervisorBinding(nil, forRepository: root)
            throw error
        }
        binding.workspaceID = workspaceID
        workspaces.saveSupervisorBinding(binding, forRepository: root)
        drafts[projectID] = cleaned
        return workspaceID
    }

    /// 寫回資料夾（不見了也會重建）；主管允許清單或 repo 目錄變了要重新啟動主管才生效。
    func save(_ draft: SupervisorDraft, forRepository root: String) throws -> SupervisorSaveResult {
        guard let project = workspaces.project(forRepository: root), let binding = project.supervisor else {
            throw SupervisorError.notConfigured
        }
        let cleaned = try Self.validated(draft)
        let previous = currentDraft(of: project)
        let folder = Self.folder(of: binding)
        try folder.write(config: cleaned.config, rules: cleaned.rules)
        drafts[project.id] = cleaned
        // 不知道原本的設定時，無法確定主管 claude 載入的是哪一版，保守地要求重新啟動。
        guard let previous else { return .needsRestart }
        return folder.supervisorAllowChanged(from: previous.config, to: cleaned.config) ? .needsRestart : .saved
    }

    /// 在原本的資料夾路徑重寫主管檔案（資料夾被外部刪除或檔案缺漏時用）。
    /// 讀得到原本的設定（資料夾或記憶體）就照原樣寫回；都沒有（例如 Splex 關閉時被刪）就用預設值重建，
    /// GitLab 查詢失敗時丟出與 `makeDraft` 相同的錯誤。
    func regenerate(forRepository root: String) async throws -> SupervisorRegenerateResult {
        guard let project = workspaces.project(forRepository: root), let binding = project.supervisor else {
            throw SupervisorError.notConfigured
        }
        let folder = Self.folder(of: binding)
        if let existing = currentDraft(of: project) {
            try folder.write(config: existing.config, rules: existing.rules)
            return .restoredFromCache
        }
        let defaults = try await defaultDraft(forRepository: root)
        // 查 GitLab 期間主管可能已被移除或換了資料夾，不能寫到別處。
        guard self.binding(forRepository: root)?.directory == binding.directory else {
            throw SupervisorError.notConfigured
        }
        let rebuilt = Self.validatedOrAsIs(defaults)
        try folder.write(config: rebuilt.config, rules: rebuilt.rules)
        drafts[project.id] = rebuilt
        return .rebuiltFromDefaults
    }

    // MARK: - 主管 Workspace

    /// 在主管 Workspace 的第一個窗格結束並重新啟動 claude（不先確認，呼叫端負責）。
    /// 任務的 `origin` 記著主管 Workspace ID，所以一律原地重啟：Tab 全關了就開新 Tab；
    /// 只有 Workspace 本身不在（建立到一半失敗）才重開一個並更新記錄。
    func restart(forRepository root: String) throws {
        guard let project = workspaces.project(forRepository: root), var binding = project.supervisor else {
            throw SupervisorError.notConfigured
        }
        let folder = Self.folder(of: binding)
        guard folder.isPresent else { throw SupervisorError.folderMissing }
        let launch = SessionLaunch(command: Self.launchCommand, environment: [:])
        if let workspaceID = binding.workspaceID, let workspace = workspaces.workspace(workspaceID) {
            if let pane = workspace.tabs.first?.layout.paneIDs.first {
                workspaces.relaunchSession(in: pane, workspaceID: workspaceID, launch: launch)
            } else {
                workspaces.newTab(in: workspaceID, launch: launch)
            }
            return
        }
        binding.workspaceID = try openWorkspace(forRepository: root, folder: folder, projectID: project.id)
        workspaces.saveSupervisorBinding(binding, forRepository: root)
    }

    func setPaused(_ paused: Bool, forRepository root: String) {
        guard var binding = binding(forRepository: root), binding.isPaused != paused else { return }
        binding.isPaused = paused
        workspaces.saveSupervisorBinding(binding, forRepository: root)
    }

    /// 解除主管並關閉主管 Workspace；資料夾保留，回傳它的路徑。沒有主管時回傳空字串。
    /// 進行中的任務不受影響。
    @discardableResult
    func remove(forRepository root: String) -> String {
        guard let project = workspaces.project(forRepository: root), let binding = project.supervisor else { return "" }
        // 先解除再刪 Workspace：刪除通知回來時已找不到這個主管，不會重複處理。
        workspaces.saveSupervisorBinding(nil, forRepository: root)
        drafts[project.id] = nil
        if let workspaceID = binding.workspaceID { workspaces.deleteWorkspace(workspaceID) }
        return binding.directory
    }

    // MARK: - 內部

    /// 使用者從 Sidebar 關閉主管 Workspace，等同移除主管。
    private func workspaceWasDeleted(_ id: WorkspaceID) {
        guard let project = workspaces.projects.first(where: { $0.supervisor?.workspaceID == id }) else { return }
        remove(forRepository: project.rootDirectory)
    }

    /// Workspace 名稱一律是「主管 · <repo 目錄名>」，不跟資料夾的 `-2` 後綴：RULES.md 靠這個名稱收養孤兒任務。
    private func openWorkspace(forRepository root: String, folder: SupervisorFolder, projectID: ProjectID) throws -> WorkspaceID {
        try workspaces.createWorkspace(
            name: "主管 · " + Self.repositoryName(root), workingDirectory: folder.url.path, linkToProject: false,
            firstLaunch: SessionLaunch(command: Self.launchCommand, environment: [:]), select: true, projectID: projectID)
    }

    /// 同一個 repo 先前移除主管時保留的資料夾直接沿用（`needs/`、`state.json` 不會被覆蓋），
    /// 其他 repo 的資料夾才算撞名。
    private func chooseFolder(forRepository root: String) -> SupervisorFolder {
        let target = Self.canonical(root)
        return SupervisorFolder.choose(in: folderRoot, repositoryName: Self.repositoryName(root)) { [fileExists] url in
            guard fileExists(url) else { return false }
            guard let config = try? SupervisorFolder(url: url).readConfig() else { return true }
            return Self.canonical(config.repositoryRoot) != target
        }
    }

    /// 任務每次建立都會查 policy，所以平常只查記憶體；快取沒有（App 剛開）才讀資料夾。
    private func cachedDraft(of project: ProjectModel) -> SupervisorDraft? {
        drafts[project.id] ?? currentDraft(of: project)
    }

    /// 以資料夾為準並更新快取；資料夾讀不到時才用快取（例如資料夾在執行中被刪掉）。
    private func currentDraft(of project: ProjectModel) -> SupervisorDraft? {
        guard let binding = project.supervisor else { return nil }
        let folder = Self.folder(of: binding)
        guard let config = try? folder.readConfig(), let rules = try? folder.readRules() else {
            return drafts[project.id]
        }
        let loaded = SupervisorDraft(config: config, rules: rules)
        drafts[project.id] = loaded
        return loaded
    }

    private static func validated(_ draft: SupervisorDraft) throws -> SupervisorDraft {
        switch draft.config.validated() {
        case .success(let config): return SupervisorDraft(config: config, rules: draft.rules)
        case .failure(let problem): throw SupervisorError.invalidConfig(problem)
        }
    }

    /// 重建時作者可能查不到（清單為空、過不了檢查），仍要先把資料夾寫回；作者留給「編輯主管」補。
    private static func validatedOrAsIs(_ draft: SupervisorDraft) -> SupervisorDraft {
        (try? validated(draft)) ?? draft
    }

    private static func folder(of binding: SupervisorBinding) -> SupervisorFolder {
        SupervisorFolder(url: URL(fileURLWithPath: binding.directory))
    }

    private static func repositoryName(_ root: String) -> String {
        (standardized(root) as NSString).lastPathComponent
    }

    private static func standardized(_ path: String) -> String {
        (path as NSString).standardizingPath
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

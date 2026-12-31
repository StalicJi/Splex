import CoreGraphics
import Foundation
import OSLog

/// Workspace 資料變更的通知種類，UI 依此決定要重繪哪個部分。
enum WorkspaceChange: Equatable {
    /// Workspace 清單、名稱或選取狀態改變。
    case list
    /// 某個 Workspace 的 Tab、Pane 或 Session 狀態改變。
    case content(WorkspaceID)
    /// 「需要注意」的終端機有增減（只存在執行期間，不寫入設定檔）。
    case attention
}

enum SSHConnectionError: Error, Equatable {
    case workspaceNotFound
    case duplicate
    case connectionNotFound

    var message: String {
        switch self {
        case .workspaceNotFound: return "這個 Workspace 已不存在。"
        case .duplicate: return "這個 Workspace 已經有相同參數的連線。"
        case .connectionNotFound: return "這個連線已被刪除。"
        }
    }
}

enum WorkspaceManagerError: LocalizedError, Equatable {
    case directoryNotFound(String)
    case workspaceNotFound
    case relinkTargetChanged

    var errorDescription: String? {
        switch self {
        case .directoryNotFound(let path): "找不到工作目錄：\(path)"
        case .workspaceNotFound: "找不到指定的 Workspace。"
        case .relinkTargetChanged: "要關聯的 Project 已變動，欄位已更新，請確認後再儲存。"
        }
    }
}

enum TabLaunchFailure: Error, Equatable {
    case workspaceNotFound
    /// 帶 `SessionMetadata.failureReason`，沒有時是空字串。
    case sessionFailed(String)
}

struct TabAgentLocation: Equatable {
    let workspaceID: WorkspaceID
    let workspaceName: String
    /// 1 起算，等於 Tab 在 Workspace 裡的順序。
    let tabNumber: Int
    let sessionID: SessionID
}

/// 只用在終端機第一次啟動的指令與環境變數；不寫進 `SessionMetadata`，重新啟動時回到一般 shell。
struct SessionLaunch: Equatable, Sendable {
    var command: String?
    var environment: [String: String]
    var initialInput: String?
    var tracksClaudeBackgroundSession: Bool

    init(
        command: String?, environment: [String: String], initialInput: String? = nil,
        tracksClaudeBackgroundSession: Bool = false
    ) {
        self.command = command
        self.environment = environment
        self.initialInput = initialInput
        self.tracksClaudeBackgroundSession = tracksClaudeBackgroundSession
    }
}

/// 點 SSH 項目時要不要先跳到連線中的窗格。
enum SSHOpenMode {
    /// 有窗格連線中就跳過去，連點才不會開出兩個連線；沒有才開。
    case jumpOrOpen
    /// 「再開一個區塊」：已經有窗格連線中也開新的。
    case openAnother
}

/// Workspace 系統的唯一變更入口：選單、Sidebar、libghostty 的 keybind 都透過這裡操作。
///
/// 職責分工：
/// - 這裡管理可序列化的模型（`WorkspaceDocument`）與 Session 的狀態轉換。
/// - 實際的 Shell 程序由 `TerminalSessionManager` 管理，以 `SessionID` 對應。
/// - 切換 Workspace、Tab 只改變選取狀態，不會結束或重新啟動任何 Session。
@MainActor
final class WorkspaceManager {
    private nonisolated static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Splex", category: "Workspace")

    private(set) var document: WorkspaceDocument
    /// 資料變更通知（目前只有主視窗訂閱）。
    var onChange: ((WorkspaceChange) -> Void)?
    /// 出現新的「需要注意」提示時呼叫（系統通知用）；同一個終端機的提示內容沒變時不重複呼叫。
    var onAttentionRaised: ((AttentionNotice) -> Void)?

    private let sessions: TerminalSessionManager
    private let autosaver: WorkspaceAutosaver?
    let filePaneReader: FilePaneReader
    private var filePaneContents: [TabID: FilePaneContents] = [:]
    private var fileOpenRequests: [TabID: UUID] = [:]
    private let claudeStopRunner: any ProcessRunning
    /// 只有 CLI 啟動／還原的 Claude Code 窗格可以登記背景工作。
    private var claudeBackgroundSessions: Set<SessionID> = []
    private let directoryExists: (String) -> Bool
    /// Splex 是否為作用中的 App。不是作用中時，使用者沒有在看任何終端機。
    private let isAppActive: () -> Bool
    /// 目前選取的 Workspace 的終端機是否被 Git 歷史或審閱蓋住；由內容區設定，預設 false。
    var isTerminalCovered: () -> Bool = { false }
    /// 終端機前景 AI CLI 目前的對話；不是 AI CLI 或對不上時回傳 nil。
    private let locateConversation: @MainActor (TerminalSession) -> AgentConversation?
    private var pendingAttention = AttentionQueue()
    private var commandTracker = CommandFinishTracker()
    /// 長指令提示的設定；每次指令結束時才讀，設定改了不用重啟。
    private let commandFinishRule: () -> CommandFinishRule
    /// claude 仍在等使用者的終端機；以 SessionID 記錄，搬到別的 Workspace 時不用改。
    private var agentWaitingBySession: [SessionID: AgentWaiting] = [:]
    /// AI CLI 主對話閒置的終端機，由 `AgentMonitor` 每一輪寫入。
    private var idleAgentSessions: Set<SessionID> = []
    /// 上一輪算出的終端機狀態。前景指令開始沒有事件，結束時有 shell integration 才有事件；狀態靠 `refreshStatuses()` 定期比對，有變才重繪。
    private var lastStatuses: [SessionID: SessionStatus] = [:]
    private var lastSSHCommands: [SessionID: SSHCommand] = [:]
    /// Splex 自己開的 `ssh` 窗格；開啟後第一次讀到 `sshCommand` 前也算連線中。
    private(set) var launchedSSH: [SessionID: LaunchedSSH] = [:]
    /// 剛發出啟動卻一直讀不到 `ssh`（例如 .zshrc 吃掉輸入）時，多久後放棄。
    static let launchedSSHTimeout: TimeInterval = 10
    /// 從發出 `ssh` 或回到本機 Shell 之後還沒按過鍵的窗格，點 SSH 項目時才能在同一個區塊換 Session 重連。
    private var reconnectableSessions: Set<SessionID> = []
    /// 每個終端機上次被使用者造訪（跳過去或點進去）的時間；⇧⌘U 繞「仍在等」時最久沒去看的先。
    private var lastVisitedAt: [SessionID: Date] = [:]
    private let now: () -> Date
    /// 啟動終端機前最後一道環境加工（注入 token、socket 路徑等控制變數）；只作用在這次啟動的設定，不寫進 SessionMetadata。
    private let sessionEnvironment: (@MainActor (SessionID, [String: String]) -> [String: String])?
    /// 每次 `refreshStatuses()` 結束都會呼叫，狀態沒變也一樣；供等待中的請求每一輪重新檢查。
    var afterStatusRefresh: (() -> Void)?
    /// 每個 Session 上次查對話的時間：標題變動很頻繁（AI CLI 工作中會一直更新），不必每次都讀狀態檔。
    private var conversationCheckedAt: [SessionID: Date] = [:]
    /// 重開 App 後正在接回對話、還沒查到新對話的 Session，值是 AI CLI 上線過沒有。
    private var resumesInProgress: [SessionID: Bool] = [:]
    static let conversationCheckInterval: TimeInterval = 10

    init(
        document: WorkspaceDocument,
        sessions: TerminalSessionManager,
        autosaver: WorkspaceAutosaver?,
        claudeStopRunner: any ProcessRunning = ProcessRunner(),
        directoryExists: @escaping (String) -> Bool = WorkspaceManager.isExistingDirectory,
        isAppActive: @escaping () -> Bool = { true },
        commandFinishRule: @escaping () -> CommandFinishRule = { .default },
        locateConversation: @escaping @MainActor (TerminalSession) -> AgentConversation?,
        now: @escaping () -> Date = Date.init,
        sessionEnvironment: (@MainActor (SessionID, [String: String]) -> [String: String])? = nil,
        filePaneReader: FilePaneReader = FilePaneReader()
    ) {
        self.document = Self.normalizedForLaunch(document)
        self.sessions = sessions
        self.autosaver = autosaver
        self.claudeStopRunner = claudeStopRunner
        self.directoryExists = directoryExists
        self.commandFinishRule = commandFinishRule
        self.isAppActive = isAppActive
        self.locateConversation = locateConversation
        self.now = now
        self.sessionEnvironment = sessionEnvironment
        self.filePaneReader = filePaneReader
    }

    // MARK: - 查詢

    var workspaces: [WorkspaceModel] { document.workspaces }

    var selectedWorkspace: WorkspaceModel? {
        document.workspaces.first { $0.id == document.selectedWorkspaceID }
    }

    func workspace(_ id: WorkspaceID) -> WorkspaceModel? {
        document.workspaces.first { $0.id == id }
    }

    /// 所有 Project，依名稱排序。
    var projects: [ProjectModel] {
        document.projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func project(_ id: ProjectID?) -> ProjectModel? {
        guard let id else { return nil }
        return document.projects.first { $0.id == id }
    }

    /// Workspace 所屬的 Project 群組。未連結或連結的 Project 已不存在時回傳 nil。
    func groupID(of id: WorkspaceID) -> ProjectID? {
        WorkspaceOrdering.groups(workspaces: document.workspaces, projects: document.projects)
            .first { $0.value.contains(id) }?.key
    }

    func isGroupCollapsed(_ projectID: ProjectID) -> Bool {
        document.collapsedProjectIDs?.contains(projectID) == true
    }

    /// 只有成群的 Project 能收合；收合狀態存進文件，下次開啟還原。
    func setGroupCollapsed(_ projectID: ProjectID, _ isCollapsed: Bool) {
        guard isCollapsed != isGroupCollapsed(projectID) else { return }
        if isCollapsed {
            let groups = WorkspaceOrdering.groups(workspaces: document.workspaces, projects: document.projects)
            guard groups[projectID] != nil else { return }
            document.collapsedProjectIDs = (document.collapsedProjectIDs ?? []).union([projectID])
        } else {
            document.collapsedProjectIDs?.remove(projectID)
            if document.collapsedProjectIDs?.isEmpty == true { document.collapsedProjectIDs = nil }
        }
        commit([.list])
    }

    /// 執行中的終端機（供 UI 取得 View）；Session 尚未啟動或已結束時為 nil。
    /// Workspace 目前作用中終端機的目錄；沒有終端機時為 Workspace 的工作目錄。
    func currentDirectory(in id: WorkspaceID) -> String? {
        guard let workspace = workspace(id) else { return nil }
        return activeWorkingDirectory(in: workspace) ?? workspace.workingDirectory
    }

    func liveSession(_ id: SessionID) -> TerminalSession? {
        sessions.session(for: id)
    }

    func runningSessionCount(in workspaceID: WorkspaceID) -> Int {
        workspace(workspaceID)?.sessions.keys.filter(sessions.isLive).count ?? 0
    }

    /// 窗格總數與程序還活著的數量；「執行中」看程序是否存活，不看有沒有需要注意的提示。
    func sessionCounts(in workspaceID: WorkspaceID) -> RunningCount {
        let paneSessions = workspace(workspaceID)?.tabs.flatMap { $0.paneSessions.values } ?? []
        return RunningCount(running: paneSessions.filter(sessions.isLive).count, total: paneSessions.count)
    }

    /// 結束這個 Workspace 的 Session 前，是否有前景程序需要使用者確認。
    func needsConfirmationToTerminateSessions(in workspaceID: WorkspaceID) -> Bool {
        guard let workspace = workspace(workspaceID) else { return false }
        return sessions.needsCloseConfirmation(workspace.sessions.keys)
    }

    func needsConfirmationToClosePane(_ pane: PaneID, in workspaceID: WorkspaceID) -> Bool {
        guard let sessionID = sessionID(for: pane, in: workspaceID) else { return false }
        return sessions.needsCloseConfirmation([sessionID])
    }

    func needsConfirmationToCloseTab(_ tabID: TabID, in workspaceID: WorkspaceID) -> Bool {
        guard let tab = workspace(workspaceID)?.tabs.first(where: { $0.id == tabID }) else { return false }
        return sessions.needsCloseConfirmation(tab.paneSessions.values)
    }

    func sessionID(for pane: PaneID, in workspaceID: WorkspaceID) -> SessionID? {
        guard let workspace = workspace(workspaceID), let tabIndex = workspace.tabIndex(containing: pane) else {
            return nil
        }
        return workspace.tabs[tabIndex].paneSessions[pane]
    }

    // MARK: - Workspace 操作

    /// 建立 Workspace，並在其中開啟一個終端機。`firstLaunch` 只套用在這個終端機的第一次啟動（例如任務啟動 agent）。
    /// `select` 為 false 時不切換到新 Workspace（claude 從 CLI 開任務時不搶走使用者正在看的畫面）。
    /// `projectID` 不為 nil 時直接關聯它，忽略 `linkToProject`。
    @discardableResult
    func createWorkspace(
        name: String, workingDirectory: String, linkToProject: Bool, firstLaunch: SessionLaunch? = nil,
        select: Bool = true, projectID: ProjectID? = nil
    ) throws -> WorkspaceID {
        let directory = (workingDirectory as NSString).standardizingPath
        guard directoryExists(directory) else { throw WorkspaceManagerError.directoryNotFound(directory) }

        let now = Date()
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let workspace = WorkspaceModel(
            id: WorkspaceID(),
            name: trimmedName.isEmpty ? (directory as NSString).lastPathComponent : trimmedName,
            projectID: projectID ?? (linkToProject ? self.projectID(forDirectory: directory) : nil),
            workingDirectory: directory,
            createdAt: now,
            updatedAt: now)
        document.workspaces.append(workspace)
        keepGroupsAdjacent(joining: workspace.id)
        if select { document.selectedWorkspaceID = workspace.id }
        addTab(to: workspace.id, workingDirectory: directory, launch: firstLaunch)
        commit([.list, .content(workspace.id)])
        return workspace.id
    }

    /// 兩邊都解開 symlink 後比對 Project 的根目錄（任務的 repository 路徑可能是 symlink，例如 /tmp）。
    func project(forRepository root: String) -> ProjectModel? {
        let target = Self.canonicalPath(root)
        return document.projects.first { Self.canonicalPath($0.rootDirectory) == target }
    }

    /// 有 Project 就更新檢查設定，沒有就以 `root` 建立後寫入；只有儲存時才會建立 Project。
    @discardableResult
    func saveCheckSettings(_ settings: ProjectCheckSettings, forRepository root: String) -> ProjectID {
        let projectID = project(forRepository: root)?.id ?? self.projectID(forDirectory: (root as NSString).standardizingPath)
        if let index = document.projects.firstIndex(where: { $0.id == projectID }) {
            document.projects[index].checkSettings = settings
        }
        commit([.list])
        return projectID
    }

    /// 第一次儲存初始化設定才建立專案，清空既有設定時保留專案。
    @discardableResult
    func saveWorktreeSetup(_ setup: WorktreeSetup?, forRepository root: String) -> ProjectID? {
        let existingID = project(forRepository: root)?.id
        guard existingID != nil || setup != nil else { return nil }
        let projectID = existingID ?? self.projectID(forDirectory: (root as NSString).standardizingPath)
        guard let index = document.projects.firstIndex(where: { $0.id == projectID }) else { return nil }
        document.projects[index].worktreeSetup = setup
        commit([.list])
        return projectID
    }

    // MARK: - 保存的 SSH 連線

    func sshConnections(in workspaceID: WorkspaceID) -> [SSHConnection] {
        workspace(workspaceID)?.sshConnections?.elements ?? []
    }

    /// 名稱空白時用連線目標。同一個 Workspace 內參數相同視為重複。
    @discardableResult
    func addSSHConnection(name: String, command: SSHCommand, to workspaceID: WorkspaceID) throws -> SSHConnectionID {
        guard workspace(workspaceID) != nil else { throw SSHConnectionError.workspaceNotFound }
        guard !sshConnections(in: workspaceID).contains(where: { $0.command == command }) else {
            throw SSHConnectionError.duplicate
        }
        let connection = SSHConnection(id: SSHConnectionID(), name: Self.connectionName(name, for: command), command: command)
        mutateWorkspace(workspaceID) { workspace in
            workspace.sshConnections = LossyArray((workspace.sshConnections?.elements ?? []) + [connection])
        }
        commit([.list])
        return connection.id
    }

    /// 只改清單項目；已開啟的窗格維持原樣，下次開啟才用新參數。
    /// 編輯 sheet 開著時連線可能已從選單刪掉，這時丟出錯誤，sheet 才不會當成儲存成功。
    func updateSSHConnection(
        _ id: SSHConnectionID, name: String, command: SSHCommand, in workspaceID: WorkspaceID
    ) throws {
        guard workspace(workspaceID) != nil else { throw SSHConnectionError.workspaceNotFound }
        let connections = sshConnections(in: workspaceID)
        guard let index = connections.firstIndex(where: { $0.id == id }) else {
            throw SSHConnectionError.connectionNotFound
        }
        guard !connections.contains(where: { $0.id != id && $0.command == command }) else {
            throw SSHConnectionError.duplicate
        }
        var updated = connections
        updated[index].name = Self.connectionName(name, for: command)
        updated[index].command = command
        mutateWorkspace(workspaceID) { $0.sshConnections = LossyArray(updated) }
        commit([.list])
    }

    /// 只移除清單項目，不中斷連線中的窗格；窗格之後視為未保存，所以清掉指向它的對應。
    func removeSSHConnection(_ id: SSHConnectionID, in workspaceID: WorkspaceID) {
        guard sshConnections(in: workspaceID).contains(where: { $0.id == id }) else { return }
        mutateWorkspace(workspaceID) { workspace in
            workspace.sshConnections = LossyArray(workspace.sshConnections?.elements.filter { $0.id != id } ?? [])
            for sessionID in workspace.sessions.keys where workspace.sessions[sessionID]?.sshConnectionID == id {
                workspace.sessions[sessionID]?.sshConnectionID = nil
            }
        }
        launchedSSH = launchedSSH.filter { $0.value.connection != id }
        commit([.list])
    }

    // MARK: - SSH 項目與窗格的對應

    /// 保存的連線依清單順序在前，未保存的依窗格順序在後。
    func sshEntries(in workspaceID: WorkspaceID) -> [SSHEntry] {
        guard let workspace = workspace(workspaceID) else { return [] }
        let connections = sshConnections(in: workspaceID)
        var sessionsByEntry: [SSHEntry.ID: [SessionID]] = [:]
        var unsavedOrder: [SSHEntry.ID] = []
        for sessionID in workspace.tabs.flatMap({ tab in tab.layout.paneIDs.compactMap { tab.paneSessions[$0] } }) {
            guard let entryID = sshEntryID(of: sessionID, connections: connections) else { continue }
            if sessionsByEntry[entryID] == nil, case .unsaved = entryID { unsavedOrder.append(entryID) }
            sessionsByEntry[entryID, default: []].append(sessionID)
        }
        let saved = connections.map { connection in
            SSHEntry(id: .saved(connection.id), name: connection.name, command: connection.command,
                     sessions: sessionsByEntry[.saved(connection.id)] ?? [])
        }
        let unsaved = unsavedOrder.compactMap { entryID -> SSHEntry? in
            guard case .unsaved(let command) = entryID else { return nil }
            return SSHEntry(id: entryID, name: command.destination, command: command,
                            sessions: sessionsByEntry[entryID] ?? [])
        }
        return saved + unsaved
    }

    /// 把手打的 `ssh` 存成連線，並讓已連線中的窗格立刻對到它。
    @discardableResult
    func saveUnsavedSSH(_ command: SSHCommand, in workspaceID: WorkspaceID) throws -> SSHConnectionID {
        guard !command.containsSecretTool else { throw SSHCommandError.secretTool }
        let id = try addSSHConnection(name: "", command: command, to: workspaceID)
        let linked = sshEntries(in: workspaceID).first { $0.id == .saved(id) }?.sessions ?? []
        for sessionID in linked {
            mutateSession(sessionID, in: workspaceID) { $0.sshConnectionID = id }
            // 寫入啟動紀錄，之後編輯連線參數，這些窗格仍屬於它（不靠參數比對）。
            if launchedSSH[sessionID] != nil {
                launchedSSH[sessionID]?.connection = id
            } else {
                launchedSSH[sessionID] = LaunchedSSH(connection: id, command: command, startedAt: now(), hasStarted: true)
            }
        }
        if !linked.isEmpty { commit([.list]) }
        return id
    }

    /// Splex 剛發出 `ssh` 啟動（Task 13 的 `openSSH` 使用）；`connection` 為 nil 表示未保存項目的再開一個區塊。
    /// 發出啟動時就算可重用：連線很快失敗（主機名打錯、連線被拒、`.zshrc` 吃掉輸入）時輪詢看不到 `ssh`，
    /// 等「看到回到提示字元」就永遠等不到，每點一次會多一個區塊。這段時間按過鍵一樣會移除。
    func markLaunched(_ session: SessionID, connection: SSHConnectionID?, command: SSHCommand) {
        launchedSSH[session] = LaunchedSSH(connection: connection, command: command, startedAt: now(), hasStarted: false)
        reconnectableSessions.insert(session)
        onChange?(.attention)
    }

    /// 窗格屬於哪個項目：Splex 自己開的算那個連線，不比對參數（別名會讓參數不同）；
    /// 其他窗格參數完全相同才算保存的連線；都不符合就是未保存。尚未讀到 `ssh` 時用啟動時的參數。
    private func sshEntryID(
        of sessionID: SessionID, connections: [SSHConnection], observed: SSHCommand? = nil
    ) -> SSHEntry.ID? {
        let launched = launchedSSH[sessionID]
        if let id = launched?.connection, connections.contains(where: { $0.id == id }) { return .saved(id) }
        guard let command = observed ?? lastSSHCommands[sessionID] ?? launched?.command else { return nil }
        if let saved = connections.first(where: { $0.command == command }) { return .saved(saved.id) }
        return .unsaved(command)
    }

    /// 更新啟動紀錄與窗格的 `sshConnectionID`；只有值真的改變才寫入，避免每秒存一次檔。回傳是否有變。
    private func updateSSHMapping(with sshCommands: [SessionID: SSHCommand]) -> Bool {
        var changed = false
        var metadataChanged = false
        for workspace in document.workspaces {
            let connections = sshConnections(in: workspace.id)
            for sessionID in workspace.tabs.flatMap(\.paneSessions.values) {
                let observed = sshCommands[sessionID]
                if var launched = launchedSSH[sessionID] {
                    if observed != nil {
                        if !launched.hasStarted {
                            launched.hasStarted = true
                            launchedSSH[sessionID] = launched
                            changed = true
                        }
                    } else if launched.hasStarted || now().timeIntervalSince(launched.startedAt) >= Self.launchedSSHTimeout {
                        launchedSSH.removeValue(forKey: sessionID)
                        changed = true
                    }
                }
                guard let observed else { continue }
                var target: SSHConnectionID?
                if case .saved(let id) = sshEntryID(of: sessionID, connections: connections, observed: observed) {
                    target = id
                }
                guard workspace.sessions[sessionID]?.sshConnectionID != target else { continue }
                mutateSession(sessionID, in: workspace.id) { $0.sshConnectionID = target }
                metadataChanged = true
            }
        }
        if metadataChanged { autosaver?.scheduleSave(document) }
        return changed || metadataChanged
    }

    // MARK: - 開啟 SSH

    /// 依序判斷（spec 5.3）：切到該 Workspace、跳到連線中的窗格、重用同一個區塊、向右分割、開新 Tab。
    /// 回傳的窗格已經是作用中窗格；連線已被刪除或 Workspace 不存在時回傳 nil，不做任何事。
    @discardableResult
    func openSSH(_ entryID: SSHEntry.ID, in workspaceID: WorkspaceID, mode: SSHOpenMode) -> SessionID? {
        guard workspace(workspaceID) != nil, let entry = sshEntry(entryID, in: workspaceID) else { return nil }
        selectWorkspace(workspaceID)
        if mode == .jumpOrOpen, let connected = nextSession(among: entry.sessions, in: workspaceID) {
            revealSession(connected)
            return connected
        }
        let connection: SSHConnectionID? = if case .saved(let id) = entryID { id } else { nil }
        // command 是 nil 才會蓋掉 defaultCommand：ssh 要在一般登入 Shell 裡跑，結束後才回得到本機 Shell。
        let launch = SessionLaunch(command: nil, environment: [:], initialInput: entry.command.launchInput)
        let reopened = connection.flatMap { reopenInReusablePane(connection: $0, launch: launch, in: workspaceID) }
        guard let sessionID = reopened ?? openNewSSHPane(launch: launch, in: workspaceID) else { return nil }
        if let connection {
            mutateSession(sessionID, in: workspaceID) { $0.sshConnectionID = connection }
        }
        // 啟動失敗時沒有 Shell 會跑 ssh，不算連線中；窗格留著 `sshConnectionID`，再點一次會在同一個區塊重試。
        if sessions.isLive(sessionID) {
            markLaunched(sessionID, connection: connection, command: entry.command)
        }
        revealSession(sessionID)
        return sessionID
    }

    /// 未保存的項目可能剛好隨著 `ssh` 結束而消失；參數還在識別值裡，照樣開得起來。
    private func sshEntry(_ id: SSHEntry.ID, in workspaceID: WorkspaceID) -> SSHEntry? {
        if let entry = sshEntries(in: workspaceID).first(where: { $0.id == id }) { return entry }
        guard case .unsaved(let command) = id else { return nil }
        return SSHEntry(id: id, name: command.destination, command: command, sessions: [])
    }

    /// 從目前窗格往後找第一個還活著的 `candidates`，到尾端繞回開頭；目前窗格排在最後，只有它符合時就是它。
    /// 項目讀的是上一輪輪詢的快取，裡面可能有剛結束的 Session，那種窗格要走重啟，不是跳過去。
    private func nextSession(among candidates: [SessionID], in workspaceID: WorkspaceID) -> SessionID? {
        guard let workspace = workspace(workspaceID) else { return nil }
        let order = workspace.tabs.flatMap { tab in tab.layout.paneIDs.compactMap { tab.paneSessions[$0] } }
        let current = workspace.selectedTab.flatMap { $0.paneSessions[$0.activePaneID] }
        let start = current.flatMap(order.firstIndex(of:)).map { $0 + 1 } ?? 0
        return (order[start...] + order[..<start]).first { candidates.contains($0) && sessions.isLive($0) }
    }

    /// 在同一個 Pane 換新 Session 並連線。`terminate` 走 `close()`，它先把 `surface` 設 nil，
    /// 關閉回呼會被 guard 擋掉，所以只換 Session、不會關掉 Pane；Pane 已停止時 `terminate` 沒有作用。
    private func reopenInReusablePane(
        connection: SSHConnectionID, launch: SessionLaunch, in workspaceID: WorkspaceID
    ) -> SessionID? {
        guard let workspace = workspace(workspaceID), let candidate = panesInSearchOrder(of: workspace)
            .first(where: { isReusable($0.sessionID, for: connection, in: workspace) }) else { return nil }
        sessions.terminate(candidate.sessionID)
        return restart(candidate.pane, in: workspaceID, resumingConversation: false, launch: launch)
    }

    /// 換 Session 會清掉畫面內容和 Shell 的環境變數，還會不經確認就結束 PTY，所以活著的 Session 這些條件都要符合：
    /// 停在提示字元、PTY 上沒有別的程序、關閉不用確認、`ssh` 結束後沒按過鍵。只查按鍵擋不住手打 `npm run dev &`
    /// 之後才 `ssh`；只查前景的子程序擋不住巢狀 Shell（外層的背景工作掛在外層 Shell 底下）；只查程序擋不住用過一小時的 Shell。
    /// 關閉確認和關閉窗格用同一個判斷，也照使用者的 `confirm-close-surface` 設定。
    /// 還在 `launchedSSH` 裡的也不算：`ssh` 跑起來前 Shell 看起來停在提示字元，換掉會中斷這次連線。Pane 已停止時沒有東西會被結束。
    private func isReusable(_ sessionID: SessionID, for connection: SSHConnectionID, in workspace: WorkspaceModel) -> Bool {
        guard workspace.sessions[sessionID]?.sshConnectionID == connection else { return false }
        guard let session = liveSession(sessionID) else { return true }
        return launchedSSH[sessionID] == nil
            && reconnectableSessions.contains(sessionID)
            && session.isAtShellPrompt
            && !session.hasOtherProcessesOnTerminal
            && !session.needsCloseConfirmation
    }

    private func openNewSSHPane(launch: SessionLaunch, in workspaceID: WorkspaceID) -> SessionID? {
        guard let workspace = workspace(workspaceID) else { return nil }
        if let pane = workspace.selectedTab?.activePaneID {
            return split(pane, placement: .right, in: workspaceID, launch: launch)
        }
        let sessionID = addTab(to: workspaceID, workingDirectory: workspace.workingDirectory, launch: launch)
        commit([.list, .content(workspaceID)])
        return sessionID
    }

    /// 輪詢第一次看到窗格從 `ssh` 回到提示字元，才開始算按鍵：從最後一次看到 `ssh` 起算的話，輸入 `exit` 本身就算按過鍵。
    /// 這一輪之前打的字不算（最多約 2.5 秒的空窗），背景工作由 PTY 上的程序條件擋住。
    private func noteSSHEnded(previous: [SessionID: SSHCommand], current: [SessionID: SSHCommand]) {
        for sessionID in previous.keys where current[sessionID] == nil && liveSession(sessionID)?.isAtShellPrompt == true {
            reconnectableSessions.insert(sessionID)
        }
    }

    private static func connectionName(_ name: String, for command: SSHCommand) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? command.destination : trimmed
    }

    func linkWorkspace(_ id: WorkspaceID, toProject projectID: ProjectID) {
        guard project(projectID) != nil, workspace(id)?.projectID != projectID else { return }
        mutateWorkspace(id) { $0.projectID = projectID }
        keepGroupsAdjacent(joining: id)
        commit([.list])
    }

    /// 執行檢查時的環境變數：Project → Workspace（與 `startSession` 同順序，不含 Session 層），
    /// 最後移除 Splex 控制變數，設定檔不能偽造 token 或 socket。
    func checkEnvironment(forWorkspace id: WorkspaceID) -> [String: String] {
        guard let workspace = workspace(id) else { return [:] }
        let merged = (project(workspace.projectID)?.environment ?? [:])
            .merging(workspace.settings.environment) { $1 }
        return InheritedSessionEnvironment.removingControlVariables(from: merged)
    }

    nonisolated static func canonicalPath(_ path: String) -> String {
        ((path as NSString).standardizingPath as NSString).resolvingSymlinksInPath
    }

    /// 切換到工作目錄相同的 Workspace；沒有時以 `name` 建立新的（「從 Worktree 開啟」⌥⌘O）。
    @discardableResult
    func openWorkspace(atDirectory directory: String, name: String) throws -> WorkspaceID {
        let standardized = (directory as NSString).standardizingPath
        if let existing = document.workspaces.first(where: { $0.workingDirectory == standardized }) {
            selectWorkspace(existing.id)
            return existing.id
        }
        return try createWorkspace(name: name, workingDirectory: standardized, linkToProject: false)
    }

    /// 切換到關聯此 Project 的第一個 Workspace；沒有時在 Project 目錄建立並關聯（「從 Project 開啟」⇧⌘O）。
    @discardableResult
    func openProject(_ projectID: ProjectID) throws -> WorkspaceID {
        if let existing = document.workspaces.first(where: { $0.projectID == projectID }) {
            selectWorkspace(existing.id)
            return existing.id
        }
        guard let project = project(projectID) else { throw WorkspaceManagerError.workspaceNotFound }
        return try createWorkspace(name: project.name, workingDirectory: project.rootDirectory, linkToProject: true)
    }

    func selectWorkspace(_ id: WorkspaceID) {
        guard document.selectedWorkspaceID != id, workspace(id) != nil else { return }
        document.selectedWorkspaceID = id
        commit([.list, .content(id)])
    }

    /// 依 `⌘` 編號的順序選取（0 起算，任務不佔編號，見 `WorkspaceOrdering.shortcutOrder`）。超出範圍時不動作。
    func selectWorkspace(atIndex index: Int) {
        let order = shortcutOrder
        guard order.indices.contains(index) else { return }
        selectWorkspace(order[index])
    }

    /// 選單「切換到第 N 個 Workspace」能不能按。
    func hasWorkspace(atIndex index: Int) -> Bool {
        shortcutOrder.indices.contains(index)
    }

    private var shortcutOrder: [WorkspaceID] {
        WorkspaceOrdering.shortcutOrder(workspaces: document.workspaces, projects: document.projects)
    }

    /// 選取上一個（-1）或下一個（+1）Workspace，頭尾循環。
    func selectAdjacentWorkspace(offset: Int) {
        let list = document.workspaces
        guard list.count > 1, let index = list.firstIndex(where: { $0.id == document.selectedWorkspaceID }) else {
            return
        }
        selectWorkspace(list[(index + offset + list.count) % list.count].id)
    }

    /// Sidebar 拖曳排序。`destination` 是放開的位置：插在原清單第幾列之前（0...數量，與 NSTableView 的 drop row 相同）。
    /// 只改順序（⌘N 編號跟著變），選取與 Session 不變；順序沒變或超出範圍時不動作。
    /// `destination` 與 `id` 都是文件順序（不是畫面上的列），群組與收合不影響它的算法。
    func moveWorkspace(_ id: WorkspaceID, to destination: Int) {
        guard let source = document.workspaces.firstIndex(where: { $0.id == id }),
              (0...document.workspaces.count).contains(destination) else { return }
        // 移除原本那一列後，它後面的位置都往前一格。
        let target = destination > source ? destination - 1 : destination
        guard target != source else { return }
        document.workspaces.insert(document.workspaces.remove(at: source), at: target)
        commit([.list])
    }

    /// 以整段為單位搬移（拖拉整個群組）：`block` 依段內順序插在 `before` 之前，`before` 為 nil 代表移到最後。
    /// `before` 在 `block` 裡時等於放回原處，視為不移動；順序沒變時不存檔也不通知。
    func moveWorkspaces(_ block: [WorkspaceID], before: WorkspaceID?) {
        if let before, block.contains(before) { return }
        let reordered = WorkspaceOrdering.moving(block: block, before: before, in: document.workspaces)
        guard reordered.map(\.id) != document.workspaces.map(\.id) else { return }
        document.workspaces = reordered
        commit([.list])
    }

    /// 重新命名只改顯示名稱，不影響任何 ID、Session 或 Project。
    func renameWorkspace(_ id: WorkspaceID, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        mutateWorkspace(id) { $0.name = name }
        commit([.list, .content(id)])
    }

    // MARK: - 設定

    func settingsDraft(for id: WorkspaceID) -> WorkspaceSettingsDraft? {
        guard let workspace = workspace(id) else { return nil }
        return WorkspaceSettingsDraft(
            name: workspace.name,
            workingDirectory: workspace.workingDirectory,
            defaultCommand: workspace.settings.defaultCommand ?? "",
            environment: workspace.settings.environment,
            project: project(workspace.projectID).map {
                ProjectSettingsDraft(name: $0.name, environment: $0.environment)
            })
    }

    /// 先找根目錄字串相同的 Project，避免挑到存檔裡指向同一目錄的另一個 Project。
    func firstLinkTarget(directory: String) -> ProjectRelinkTarget {
        let existing = document.projects.first { $0.rootDirectory == directory }
            ?? project(forRepository: directory)
        return existing.map { .existing($0.id) } ?? .new(rootDirectory: directory)
    }

    func projectSettings(for target: ProjectRelinkTarget) -> ProjectSettingsDraft {
        switch target {
        case .existing(let id):
            let project = project(id)
            return ProjectSettingsDraft(name: project?.name ?? "", environment: project?.environment ?? [:])
        case .new(let directory):
            return ProjectSettingsDraft(name: (directory as NSString).lastPathComponent, environment: [:])
        }
    }

    /// 只有目錄確實在原 Project 範圍外時才有改關聯對象。
    func relinkTarget(outside original: ProjectModel, directory: String) -> ProjectRelinkTarget? {
        guard directoryExists(directory), !WorkspaceOrdering.contains(directory, in: original) else { return nil }
        let existing = document.projects.filter { WorkspaceOrdering.contains(directory, in: $0) }.max {
            Self.canonicalPath($0.rootDirectory).count < Self.canonicalPath($1.rootDirectory).count
        }
        return existing.map { .existing($0.id) } ?? .new(rootDirectory: directory)
    }

    /// 與這個 Workspace 關聯同一個 Project 的其他 Workspace 名稱，修改 Project 設定時會一併影響它們。
    func otherWorkspaceNames(sharingProjectWith id: WorkspaceID) -> [String] {
        otherWorkspaceNames(sharing: workspace(id)?.projectID, excluding: id)
    }

    func otherWorkspaceNames(sharing projectID: ProjectID?, excluding id: WorkspaceID) -> [String] {
        guard let projectID else { return [] }
        return document.workspaces.filter { $0.id != id && $0.projectID == projectID }.map(\.name)
    }

    /// 套用設定。只影響之後啟動的終端機，執行中的程序不會被中斷。
    ///
    /// - 名稱空白時保留原名；指令空白表示使用登入 Shell。
    /// - 使用畫面選定的 Project。對象無效時拒絕套用，新建時回傳它的 ID。
    /// - 未指定對象時沿用原關聯，沒有原關聯時按目錄找既有 Project 或新建。解除關聯時保留 Project。
    @discardableResult
    func applySettings(_ draft: WorkspaceSettingsDraft, to id: WorkspaceID) throws -> ProjectID? {
        guard let workspace = workspace(id) else { throw WorkspaceManagerError.workspaceNotFound }
        let directory = (draft.workingDirectory as NSString).standardizingPath
        guard directoryExists(directory) else { throw WorkspaceManagerError.directoryNotFound(directory) }

        let previousGroup = groupID(of: id)
        let projectID: ProjectID?
        var createdProjectID: ProjectID?
        switch (draft.project, draft.relinkTarget) {
        case (nil, _):
            projectID = nil
        case (_, .existing(let target)):
            guard project(target) != nil else { throw WorkspaceManagerError.relinkTargetChanged }
            projectID = target
        case (_, .new(let rootDirectory)):
            guard project(forRepository: rootDirectory) == nil else { throw WorkspaceManagerError.relinkTargetChanged }
            let created = self.projectID(forDirectory: rootDirectory)
            projectID = created
            createdProjectID = created
        case (_, nil):
            projectID = workspace.projectID ?? self.projectID(forDirectory: directory)
        }
        if let projectID, let projectDraft = draft.project,
           let index = document.projects.firstIndex(where: { $0.id == projectID }) {
            let name = projectDraft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            document.projects[index].name = name.isEmpty
                ? (document.projects[index].rootDirectory as NSString).lastPathComponent : name
            document.projects[index].environment = projectDraft.environment
        }

        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = draft.defaultCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        mutateWorkspace(id) { workspace in
            if !name.isEmpty {
                workspace.name = name
            }
            workspace.workingDirectory = directory
            workspace.settings.defaultCommand = command.isEmpty ? nil : command
            workspace.settings.environment = draft.environment
            workspace.projectID = projectID
        }
        // 原本就在群組內的成員只靠攏、不排到最後，否則改名等設定會讓 ⌘ 編號無故改變。
        keepGroupsAdjacent(joining: previousGroup != nil && previousGroup == projectID ? nil : id)
        commit([.list, .content(id)])
        return createdProjectID
    }

    /// 結束 Workspace 內所有 Session，但保留 Workspace 與版面，之後可以重新啟動。
    func terminateSessions(in id: WorkspaceID) {
        guard let workspace = workspace(id) else { return }
        let sessionIDs = workspace.sessions.keys.filter {
            sessions.isLive($0) || recordedClaudeJobID(of: $0, in: workspace) != nil
        }
        stopClaudeBackgroundSessions(sessionIDs, in: workspace)
        for sessionID in sessionIDs {
            sessions.terminate(sessionID)
            mutateSession(sessionID, in: id) {
                $0.state = .terminated
                $0.claudeBackgroundJobID = nil
            }
        }
        commit([.list, .content(id)])
    }

    /// 刪除 Workspace 設定。執行中的 Session 會一併結束，呼叫前應先向使用者確認。
    /// 不會刪除任何檔案，也不會刪除 Project（可能被其他 Workspace 使用）。
    func deleteWorkspace(_ id: WorkspaceID) {
        guard let index = document.workspaces.firstIndex(where: { $0.id == id }) else { return }
        let workspace = document.workspaces[index]
        stopClaudeBackgroundSessions(workspace.sessions.keys, in: workspace)
        workspace.sessions.keys.forEach(sessions.terminate)
        document.workspaces.remove(at: index)
        dropCollapsedStateOfDissolvedGroups()
        if document.selectedWorkspaceID == id {
            let neighbor = document.workspaces.indices.contains(index) ? index : document.workspaces.count - 1
            document.selectedWorkspaceID = neighbor >= 0 ? document.workspaces[neighbor].id : nil
        }
        var changes: [WorkspaceChange] = [.list]
        if let selected = document.selectedWorkspaceID {
            changes.append(.content(selected))
        }
        commit(changes)
    }

    private func stopClaudeBackgroundSessions(_ ids: some Sequence<SessionID>, in workspace: WorkspaceModel) {
        let jobs = Set(ids.compactMap { sessionID in
            recordedClaudeJobID(of: sessionID, in: workspace) ?? foregroundClaudeJobID(of: sessionID, in: workspace)
        })
        let runner = claudeStopRunner
        for job in jobs {
            Task { await ClaudeBackgroundSession.stop(job, runner: runner) }
        }
    }

    // MARK: - Tab 操作

    func newTab(in workspaceID: WorkspaceID) {
        guard let workspace = workspace(workspaceID) else { return }
        let directory = activeWorkingDirectory(in: workspace) ?? workspace.workingDirectory
        addTab(to: workspaceID, workingDirectory: directory)
        commit([.content(workspaceID)])
    }

    func selectTab(_ tabID: TabID, in workspaceID: WorkspaceID) {
        guard workspace(workspaceID)?.selectedTabID != tabID else { return }
        mutateWorkspace(workspaceID) { $0.selectedTabID = tabID }
        commit([.content(workspaceID)])
    }

    func selectTab(atIndex index: Int, in workspaceID: WorkspaceID) {
        guard let workspace = workspace(workspaceID), workspace.tabs.indices.contains(index) else { return }
        selectTab(workspace.tabs[index].id, in: workspaceID)
    }

    func selectAdjacentTab(offset: Int, in workspaceID: WorkspaceID) {
        guard let workspace = workspace(workspaceID), workspace.tabs.count > 1,
              let current = workspace.selectedTab,
              let index = workspace.tabs.firstIndex(where: { $0.id == current.id })
        else { return }
        let count = workspace.tabs.count
        selectTab(workspace.tabs[(index + offset + count) % count].id, in: workspaceID)
    }

    /// 只改顯示名稱；空白或空字串清掉自訂名稱，恢復顯示終端機標題（與 Workspace 改名忽略空白不同）。
    func renameTab(_ tabID: TabID, in workspaceID: WorkspaceID, to newName: String) {
        guard let index = workspace(workspaceID)?.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        mutateWorkspace(workspaceID) { $0.tabs[index].customName = name.isEmpty ? nil : name }
        commit([.content(workspaceID)])
    }

    /// 關閉 Tab 並結束其中所有 Session。
    func closeTab(_ tabID: TabID, in workspaceID: WorkspaceID) {
        guard let workspace = workspace(workspaceID),
              let index = workspace.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let sessionIDs = Array(workspace.tabs[index].paneSessions.values)
        stopClaudeBackgroundSessions(sessionIDs, in: workspace)
        sessionIDs.forEach(sessions.terminate)
        mutateWorkspace(workspaceID) { workspace in
            workspace.removeTab(at: index)
            sessionIDs.forEach { workspace.sessions.removeValue(forKey: $0) }
        }
        commit([.list, .content(workspaceID)])
    }

    // MARK: - Pane 操作

    /// 在指定 Pane 旁邊開新的終端機，沿用原 Pane 目前的工作目錄。`launch` 只套用在這個終端機的第一次啟動。
    @discardableResult
    func split(
        _ pane: PaneID, placement: SplitPlacement, in workspaceID: WorkspaceID, launch: SessionLaunch? = nil
    ) -> SessionID? {
        guard let workspace = workspace(workspaceID), let tabIndex = workspace.tabIndex(containing: pane) else {
            return nil
        }
        let directory = workingDirectory(ofPane: pane, in: workspace) ?? workspace.workingDirectory
        let newPane = PaneID()
        let sessionID = makeSessionMetadata(in: workspaceID, workingDirectory: directory)
        mutateWorkspace(workspaceID) { workspace in
            workspace.tabs[tabIndex].layout = workspace.tabs[tabIndex].layout
                .inserting(newPane, beside: pane, at: placement)
            workspace.tabs[tabIndex].paneSessions[newPane] = sessionID
            workspace.tabs[tabIndex].activate(newPane)
        }
        startSession(sessionID, in: workspaceID, launch: launch)
        commit([.list, .content(workspaceID)])
        return sessionID
    }

    /// 關閉 Pane 並結束其 Session；Tab 的最後一個 Pane 關閉時，Tab 也一併關閉。
    /// Workspace 沒有任何 Tab 時仍然保留（Workspace 是持續存在的工作情境）。
    func closePane(_ pane: PaneID, in workspaceID: WorkspaceID) {
        guard let workspace = workspace(workspaceID), let tabIndex = workspace.tabIndex(containing: pane) else {
            return
        }
        let tab = workspace.tabs[tabIndex]
        guard tab.layout.removing(pane) != nil else {
            closeTab(tab.id, in: workspaceID)
            return
        }
        let sessionID = tab.paneSessions[pane]
        if let sessionID {
            stopClaudeBackgroundSessions([sessionID], in: workspace)
            sessions.terminate(sessionID)
        }
        mutateWorkspace(workspaceID) { workspace in
            workspace.removePane(pane, fromTabAt: tabIndex)
            if let sessionID {
                workspace.sessions.removeValue(forKey: sessionID)
            }
        }
        if let sessionID { launchedSSH.removeValue(forKey: sessionID) }
        commit([.list, .content(workspaceID)])
    }

    // MARK: - 搬到別的 Workspace

    /// 能不能把終端機放到 `target`：來源存在，而且不在 `target` 裡。拖曳經過 Sidebar 時用來決定是否接受。
    func canTransfer(_ transfer: TerminalTransfer, to target: WorkspaceID) -> Bool {
        guard let source = workspaceID(containing: transfer) else { return false }
        return source != target && workspace(target) != nil
    }

    /// 把終端機搬到 `target` 的新 Tab（整個 Tab 時沿用原本的 Tab 與版面），Shell 持續執行、不重新啟動。
    /// 來源 Tab 搬空時關閉，Workspace 保留；之後切到 `target` 並選取搬過去的 Tab。
    @discardableResult
    func transfer(_ transfer: TerminalTransfer, to target: WorkspaceID) -> Bool {
        guard canTransfer(transfer, to: target), let source = workspaceID(containing: transfer) else { return false }
        let fileSource = workspace(source)?.filePaneSource(for: transfer)
        var moved: (tab: TerminalTabModel, sessions: [SessionMetadata])?
        mutateWorkspace(source) { workspace in
            guard let tab = workspace.detachTab(for: transfer) else { return }
            moved = (tab, tab.paneSessions.values.compactMap { workspace.sessions.removeValue(forKey: $0) })
        }
        guard let moved else { return false }
        mutateWorkspace(target) { workspace in
            for var metadata in moved.sessions {
                metadata.workspaceID = target
                metadata.sshConnectionID = nil
                launchedSSH.removeValue(forKey: metadata.id)
                workspace.sessions[metadata.id] = metadata
            }
            workspace.tabs.append(moved.tab)
            workspace.selectedTabID = moved.tab.id
        }
        if let fileSource, let contents = filePaneContents[fileSource] {
            filePaneContents[moved.tab.id] = contents
        }
        pendingAttention.reassign(Set(moved.tab.paneSessions.values), to: target)
        document.selectedWorkspaceID = target
        commit([.list, .content(source), .content(target)])
        return true
    }

    private func workspaceID(containing transfer: TerminalTransfer) -> WorkspaceID? {
        document.workspaces.first { workspace in
            switch transfer {
            case .pane(let pane): workspace.tabIndex(containing: pane) != nil
            case .tab(let tabID): workspace.tabs.contains { $0.id == tabID }
            }
        }?.id
    }

    // MARK: - 在 Workspace 裡拖曳搬移

    /// 能不能把終端機放到 `destination`：來源與目標都在這個 Workspace 裡，而且不是放到自己身上
    /// （窗格放在自己旁邊、整個 Tab 放到自己的窗格旁都不算）。拖曳經過終端機區域與 Tab 列時用來決定是否接受。
    func canMove(
        _ transfer: TerminalTransfer, to destination: TerminalDropDestination, in workspaceID: WorkspaceID
    ) -> Bool {
        guard let workspace = workspace(workspaceID), self.workspaceID(containing: transfer) == workspaceID else {
            return false
        }
        switch destination {
        case .beside(let target, _):
            guard let targetTabIndex = workspace.tabIndex(containing: target) else { return false }
            switch transfer {
            case .pane(let pane): return pane != target
            case .tab(let tabID): return workspace.tabs[targetTabIndex].id != tabID
            }
        case .newTab(let index):
            return (0...workspace.tabs.count).contains(index)
        }
    }

    /// 把終端機搬到 `destination`，Shell 持續執行、不重新啟動。整個 Tab 放到窗格旁時保留它原本的分割；
    /// 來源 Tab 搬空時關閉。之後選取放進去的終端機所在的 Tab。
    @discardableResult
    func move(
        _ transfer: TerminalTransfer, to destination: TerminalDropDestination, in workspaceID: WorkspaceID
    ) -> Bool {
        guard canMove(transfer, to: destination, in: workspaceID) else { return false }
        let fileSource = workspace(workspaceID)?.filePaneSource(for: transfer)
        let acceptsFile: Bool
        if case .beside(let pane, _) = destination, let workspace = workspace(workspaceID),
           let index = workspace.tabIndex(containing: pane) {
            acceptsFile = workspace.tabs[index].filePane == nil
        } else {
            acceptsFile = true
        }
        mutateWorkspace(workspaceID) { workspace in
            switch destination {
            case .beside(let target, let placement):
                workspace.moveIntoSplit(transfer, beside: target, at: placement)
            case .newTab(let index):
                workspace.moveIntoNewTab(transfer, at: index)
            }
        }
        if acceptsFile, let fileSource, let contents = filePaneContents[fileSource],
           let tabID = workspace(workspaceID)?.selectedTabID {
            filePaneContents[tabID] = contents
        }
        commit([.list, .content(workspaceID)])
        return true
    }

    /// 由終端機取得焦點時呼叫；已是作用中的 Pane 時不會發出通知，避免焦點更新循環。
    func setActivePane(_ pane: PaneID, in workspaceID: WorkspaceID) {
        guard let workspace = workspace(workspaceID), let tabIndex = workspace.tabIndex(containing: pane),
              workspace.tabs[tabIndex].activePaneID != pane || workspace.selectedTabID != workspace.tabs[tabIndex].id
              || workspace.tabs[tabIndex].filePaneFocused
        else { return }
        mutateWorkspace(workspaceID) { workspace in
            workspace.tabs[tabIndex].activate(pane)
            workspace.selectedTabID = workspace.tabs[tabIndex].id
        }
        commit([.content(workspaceID)])
    }

    /// 選取指定窗格與它所在的 Tab、Workspace。找不到窗格時不變更選取。
    @discardableResult
    func focusPane(_ pane: PaneID, in workspaceID: WorkspaceID) -> Bool {
        guard workspace(workspaceID)?.tabIndex(containing: pane) != nil else { return false }
        setActivePane(pane, in: workspaceID)
        selectWorkspace(workspaceID)
        return true
    }

    func focusAdjacentPane(_ target: PaneFocusTarget, in workspaceID: WorkspaceID) {
        guard let tab = workspace(workspaceID)?.selectedTab else { return }
        let panes = tab.layout.paneIDs
        if tab.filePaneFocused {
            switch target {
            case .next:
                if let first = panes.first { setActivePane(first, in: workspaceID) }
            case .previous:
                if let last = panes.last { setActivePane(last, in: workspaceID) }
            case .direction(.left):
                setActivePane(tab.rightmostPane, in: workspaceID)
            case .direction:
                break
            }
            return
        }
        if tab.filePane != nil {
            let entersFilePane: Bool
            switch target {
            case .next: entersFilePane = tab.activePaneID == panes.last
            case .previous: entersFilePane = tab.activePaneID == panes.first
            case .direction(.right): entersFilePane = tab.layout.neighbor(of: tab.activePaneID, target) == nil
            case .direction: entersFilePane = false
            }
            if entersFilePane {
                focusFilePane(in: workspaceID)
                return
            }
        }
        if let neighbor = tab.layout.neighbor(of: tab.activePaneID, target) {
            setActivePane(neighbor, in: workspaceID)
        }
    }

    func setSplitRatio(_ ratio: Double, at path: SplitTree.Path, tab tabID: TabID, in workspaceID: WorkspaceID) {
        guard let tabIndex = workspace(workspaceID)?.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        mutateWorkspace(workspaceID) { workspace in
            workspace.tabs[tabIndex].layout = workspace.tabs[tabIndex].layout.settingRatio(ratio, at: path)
        }
        commit([.content(workspaceID)])
    }

    /// 放大作用中的窗格，或還原完整版面。
    func toggleZoom(in workspaceID: WorkspaceID) {
        mutateSelectedTab(in: workspaceID) { tab in
            guard tab.canZoomPane else { return }
            if tab.filePaneFocused {
                tab.filePane?.isZoomed.toggle()
            } else {
                tab.zoomedPaneID = tab.zoomedPaneID == nil ? tab.activePaneID : nil
            }
        }
    }

    // MARK: - 檔案窗格

    func focusFilePane(in workspaceID: WorkspaceID) {
        mutateSelectedTab(in: workspaceID) { tab in
            guard tab.filePane != nil else { return }
            tab.filePaneFocused = true
            tab.zoomedPaneID = nil
        }
    }

    @discardableResult
    func closeFilePane(in workspaceID: WorkspaceID) -> Bool {
        guard let tab = workspace(workspaceID)?.selectedTab, tab.filePane != nil else { return false }
        filePaneContents.removeValue(forKey: tab.id)
        fileOpenRequests.removeValue(forKey: tab.id)
        mutateSelectedTab(in: workspaceID) { tab in
            tab.filePane = nil
            tab.filePaneFocused = false
            if tab.layout.paneIDs.count == 1 { tab.zoomedPaneID = nil }
        }
        return true
    }

    func setFilePaneWidth(_ width: Double, in workspaceID: WorkspaceID) {
        mutateSelectedTab(in: workspaceID) {
            $0.filePane?.width = min(max(width, SplitTree.minimumRatio), SplitTree.maximumRatio)
        }
    }

    func setFilePaneMode(_ mode: FilePaneState.Mode, in workspaceID: WorkspaceID) {
        mutateSelectedTab(in: workspaceID) { $0.filePane?.mode = mode }
    }

    func contents(ofFilePaneIn tabID: TabID) -> FilePaneContents {
        filePaneContents[tabID] ?? FilePaneContents()
    }

    func saveFilePaneViewport(_ origin: CGPoint, in tabID: TabID, path: String) {
        guard workspaces.contains(where: { workspace in
            workspace.tabs.contains { $0.id == tabID && $0.filePane?.path == path }
        }) else { return }
        filePaneContents[tabID, default: FilePaneContents()].viewport = origin
    }

    func updateFilePane(_ snapshot: FilePaneSnapshot, in tabID: TabID, path: String) {
        guard selectedWorkspace?.selectedTab?.id == tabID,
              selectedWorkspace?.selectedTab?.filePane?.path == path else { return }
        filePaneContents[tabID, default: FilePaneContents()].update(with: snapshot)
    }

    func openFilePaneLink(_ link: TerminalLink, in tabID: TabID, fallback: @escaping (TerminalLink) -> Void) {
        guard let url = link.filePreviewURL else {
            fileOpenRequests.removeValue(forKey: tabID)
            fallback(link)
            return
        }
        let request = UUID()
        fileOpenRequests[tabID] = request
        Task { [weak self, filePaneReader] in
            let result = await filePaneReader.read(url, nil)
            guard let self, fileOpenRequests[tabID] == request else { return }
            fileOpenRequests.removeValue(forKey: tabID)
            guard let workspace = workspaces.first(where: { $0.tabs.contains(where: { $0.id == tabID }) }),
                  let tabIndex = workspace.tabs.firstIndex(where: { $0.id == tabID }) else { return }
            guard let result else { return }
            switch result.content {
            case .missing, .unsupported:
                fallback(link)
            case .text, .tooLarge, .unreadable:
                filePaneContents[tabID] = FilePaneContents()
                filePaneContents[tabID]?.update(with: result)
                mutateWorkspace(workspace.id) { workspace in
                    var tab = workspace.tabs[tabIndex]
                    var file = FilePaneState(
                        path: result.path, width: tab.filePane?.width ?? 0.5, isZoomed: tab.isFilePaneZoomed)
                    if !file.isMarkdown { file.mode = .source }
                    tab.filePane = file
                    tab.zoomedPaneID = nil
                    workspace.tabs[tabIndex] = tab
                }
                commit([.content(workspace.id)])
            }
        }
    }

    func equalizeSplits(in workspaceID: WorkspaceID) {
        mutateSelectedTab(in: workspaceID) { tab in
            tab.layout = tab.layout.equalized()
        }
    }

    /// 往指定方向移動作用中 Pane 旁的分隔線。`bounds` 是終端機區域的大小，用來把點數換算成比例。
    func resizeSplit(_ direction: PaneDirection, by amount: CGFloat, in bounds: CGRect, workspaceID: WorkspaceID) {
        mutateSelectedTab(in: workspaceID) { tab in
            tab.layout = tab.layout.resizing(tab.activePaneID, direction, by: amount, in: bounds)
        }
    }

    // MARK: - Session 生命週期

    /// 重新啟動已結束的 Session（需由使用者觸發）。Pane 不變，Session 換新 ID，
    /// 優先在上次的工作目錄啟動；目錄已不存在時改用 Workspace 目錄或家目錄。
    func restartSession(in pane: PaneID, workspaceID: WorkspaceID) {
        restart(pane, in: workspaceID, resumingConversation: false)
    }

    /// 開啟 App 時呼叫：上次結束（或當掉）時還在執行的終端機自動重新啟動，當時有 AI 對話的接回對話。
    func restoreSessionsFromLastRun() {
        for workspace in document.workspaces {
            let panes = workspace.tabs.flatMap { tab in
                tab.paneSessions.filter { workspace.sessions[$0.value]?.restartsOnLaunch == true }.map(\.key)
            }
            panes.forEach { restart($0, in: workspace.id, resumingConversation: true) }
        }
    }

    @discardableResult
    private func restart(
        _ pane: PaneID, in workspaceID: WorkspaceID, resumingConversation: Bool, launch: SessionLaunch? = nil
    ) -> SessionID? {
        guard let workspace = workspace(workspaceID), let tabIndex = workspace.tabIndex(containing: pane),
              let oldSessionID = workspace.tabs[tabIndex].paneSessions[pane],
              !sessions.isLive(oldSessionID)
        else { return nil }
        let previous = workspace.sessions[oldSessionID]
        let directory = previous?.lastWorkingDirectory ?? previous?.configuration.workingDirectory
        let newSessionID = makeSessionMetadata(
            in: workspaceID,
            workingDirectory: directory ?? workspace.workingDirectory,
            command: previous?.configuration.command)
        let conversation = resumingConversation ? previous?.agentConversation : nil
        let backgroundJob = resumingConversation ? recordedClaudeJobID(of: oldSessionID, in: workspace) : nil
        let sshConnectionID = previous?.sshConnectionID
        mutateWorkspace(workspaceID) { workspace in
            workspace.sessions.removeValue(forKey: oldSessionID)
            workspace.tabs[tabIndex].paneSessions[pane] = newSessionID
            // 接回的對話先記著，AI CLI 還沒啟動完就又結束 App 時才不會遺失。
            workspace.sessions[newSessionID]?.agentConversation = conversation
            workspace.sessions[newSessionID]?.claudeBackgroundJobID = backgroundJob
            workspace.sessions[newSessionID]?.sshConnectionID = sshConnectionID
        }
        if conversation != nil { resumesInProgress[newSessionID] = false }
        let firstLaunch = launch ?? backgroundJob.map { ClaudeBackgroundSession.restore(jobID: $0, conversation: conversation) }
            ?? conversation?.resumeLaunch(startingIn: directory ?? workspace.workingDirectory)
        // 重開後是全新的本機 Shell，還沒按過鍵，點 SSH 項目時可以在同一個區塊連線。
        // 會跑指令的不是閒置的 Shell（接回的 AI 對話、窗格自己的指令、defaultCommand）；SSH 連線由 `markLaunched` 接手。
        let startsPlainShell = firstLaunch == nil
            && previous?.configuration.command == nil
            && workspace.settings.defaultCommand == nil
        if startsPlainShell, sshConnectionID != nil {
            reconnectableSessions.insert(newSessionID)
        }
        startSession(newSessionID, in: workspaceID, launch: firstLaunch)
        commit([.list, .content(workspaceID)])
        return newSessionID
    }

    /// 重新啟動 Workspace 內所有已結束的 Session。
    func restartStoppedSessions(in workspaceID: WorkspaceID) {
        guard let workspace = workspace(workspaceID) else { return }
        let stoppedPanes = workspace.tabs.flatMap { tab in
            tab.paneSessions.filter { !sessions.isLive($0.value) }.map(\.key)
        }
        stoppedPanes.forEach { restartSession(in: $0, workspaceID: workspaceID) }
    }

    /// 結束 App 前呼叫：記下各終端機的 AI 對話、標記執行中的 Session 為 terminated 並在下次開啟時重新啟動，
    /// 立即存檔，再結束所有程序。重新啟動由 `restoreSessionsFromLastRun()` 負責。
    func prepareForTermination() {
        for workspace in document.workspaces {
            for sessionID in workspace.sessions.keys where sessions.isLive(sessionID) {
                updateAgentConversation(of: sessionID, in: workspace.id)
                mutateSession(sessionID, in: workspace.id) {
                    $0.state = .terminated
                    $0.restartsOnLaunch = true
                }
            }
        }
        autosaver?.saveNow(document)
        sessions.shutdown()
    }

    // MARK: - 需要注意

    /// 需要注意的終端機數量（Dock 圖示的數字）。
    var attentionCount: Int { pendingAttention.count }

    /// 所有還沒看到的提示，新的在前（工具列需要注意清單的「新的」段）。
    var attentionNotices: [AttentionNotice] { pendingAttention.notices.reversed() }

    /// 終端機的顯示名稱：執行中時用目前的標題，否則用最後記錄的標題（需要注意清單與系統通知）。
    func title(ofSession sessionID: SessionID) -> String {
        if let title = sessions.session(for: sessionID)?.title {
            return title
        }
        return document.workspaces.lazy.compactMap { $0.sessions[sessionID]?.lastTitle }.first ?? "終端機"
    }

    /// 窗格的顯示名稱（Sidebar 第二行、Inspector 卡片）：目前的標題，沒有時用最後記錄的標題；
    /// AI CLI 的窗格拿掉它加在標題前的狀態符號。都沒有時是「終端機」。
    func paneName(of sessionID: SessionID) -> String {
        let live = liveSession(sessionID)
        let agent = live?.codingAgent
        let lastTitle = document.workspaces.lazy.compactMap { $0.sessions[sessionID]?.lastTitle }.first
        return [live?.title, lastTitle].lazy.compactMap { Self.paneTitle($0, agent: agent) }.first ?? "終端機"
    }

    /// 拿掉狀態符號後的標題；空白或只剩狀態符號時為 nil，讓呼叫端改用下一個來源。
    /// Claude Code 剛啟動時標題可能是空字串或「✳ 」，`headerTitle` 在符號後沒有文字時會原樣保留，這裡也當成沒有標題。
    private static func paneTitle(_ title: String?, agent: CodingAgent?) -> String? {
        guard let title else { return nil }
        let cleaned = (agent?.headerTitle(from: title) ?? title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = cleaned.first, !(cleaned.count == 1 && CodingAgent.isStatusGlyph(first)) else { return nil }
        return cleaned
    }

    /// Workspace 中最新的一筆提示，Sidebar 用來顯示標示與說明文字。
    func latestAttention(in workspaceID: WorkspaceID) -> AttentionNotice? {
        pendingAttention.newest(in: workspaceID)
    }

    /// Sidebar 第二行的提示句：還沒看的最新提示優先，其次是看過提示但 claude 仍在等你；兩者都沒有時為 nil。
    /// Workspace 有兩個以上窗格時，前面加「窗格名稱 · 」，分得出是哪個窗格在等（包括被放大窗格蓋住的）。
    func attentionLine(in workspaceID: WorkspaceID) -> String? {
        guard let workspace = workspace(workspaceID) else { return nil }
        let line: (sessionID: SessionID, text: String)
        if let notice = latestAttention(in: workspaceID) {
            line = (notice.sessionID, notice.reason.summary)
        } else if let still = stillWaitingSession(in: workspace) {
            // 和等待提示的摘要同一句：看過提示後第二行的文字與版面都不變，Sidebar 不必重繪這一列。
            line = (still.sessionID, AgentAlert.waiting(still.waiting.text).summary)
        } else {
            return nil
        }
        let sessions = workspace.tabs.flatMap { tab in tab.layout.paneIDs.compactMap { tab.paneSessions[$0] } }
        guard sessions.count > 1 else { return line.text }
        return "\(distinctPaneName(of: line.sessionID, among: sessions)) · \(line.text)"
    }

    /// 窗格名稱；同一個 Workspace 裡有同名的窗格（例如兩個都叫 zsh）時，依 Tab 與版面順序加編號（「zsh 2」），
    /// 不然 Sidebar 的「窗格名稱 · 」分不出是哪一個在等。
    private func distinctPaneName(of sessionID: SessionID, among sessions: [SessionID]) -> String {
        let name = paneName(of: sessionID)
        let sameName = sessions.filter { paneName(of: $0) == name }
        guard sameName.count > 1, let index = sameName.firstIndex(of: sessionID) else { return name }
        return "\(name) \(index + 1)"
    }

    /// 某個終端機的提示；沒有時為 nil。
    func attention(for sessionID: SessionID) -> AttentionNotice? {
        pendingAttention.notice(for: sessionID)
    }

    /// 終端機的顯示狀態：取「提示的狀態」（子代理失敗、指令失敗是 FAIL，其餘是 WAIT）與「claude 仍在等 ? WAIT」較高的；
    /// 兩者都沒有才看程序：還活著時，AI CLI 主對話閒置或 Shell 停在提示字元是 IDLE，其餘是 RUN。
    /// 看過提示但 claude 還在等時仍是 WAIT。
    func status(of sessionID: SessionID, in workspaceID: WorkspaceID) -> SessionStatus {
        let noticeStatus = pendingAttention.notice(for: sessionID)?.reason.status
        let waitingStatus: SessionStatus? = agentWaiting(for: sessionID) == nil ? nil : .waiting
        if let needsUser = [noticeStatus, waitingStatus].compactMap({ $0 }).max() {
            return needsUser
        }
        if sessions.isLive(sessionID) {
            return isIdle(sessionID) ? .idle : .running
        }
        return workspace(workspaceID)?.sessions[sessionID]?.state == .failed ? .failed : .exited
    }

    private func isIdle(_ sessionID: SessionID) -> Bool {
        idleAgentSessions.contains(sessionID) || sessions.session(for: sessionID)?.isForegroundIdle == true
    }

    /// 重算所有終端機的狀態，和上一輪不同時通知 UI。`AgentMonitor` 每一輪讀完呼叫。
    func refreshStatuses() {
        defer { afterStatusRefresh?() }
        let statuses = document.workspaces.reduce(into: [SessionID: SessionStatus]()) { statuses, workspace in
            for sessionID in workspace.tabs.flatMap(\.paneSessions.values) {
                statuses[sessionID] = status(of: sessionID, in: workspace.id)
            }
        }
        for sessionID in statuses.keys {
            commandTracker.observe(sessionID, arguments: liveSession(sessionID)?.foregroundArguments)
        }
        // ssh 窗格和 Shell 窗格同樣是 IDLE，狀態比對看不出差別，所以另外比對 ssh 指令。
        let sshCommands = statuses.keys.reduce(into: [SessionID: SSHCommand]()) { commands, sessionID in
            commands[sessionID] = liveSession(sessionID)?.sshCommand
        }
        let sshCommandsChanged = sshCommands != lastSSHCommands
        noteSSHEnded(previous: lastSSHCommands, current: sshCommands)
        lastSSHCommands = sshCommands
        let mappingChanged = updateSSHMapping(with: sshCommands)
        guard statuses != lastStatuses || sshCommandsChanged || mappingChanged else { return }
        lastStatuses = statuses
        onChange?(.attention)
    }

    /// Tab 有窗格需要注意時取這些窗格的彙總，否則沿用作用中窗格的狀態。
    func status(of tab: TerminalTabModel, in workspaceID: WorkspaceID) -> SessionStatus? {
        let needingAttention = tab.paneSessions.values.filter(needsAttention)
        if let status = SessionStatus.summary(of: needingAttention.map { status(of: $0, in: workspaceID) }) {
            return status
        }
        return tab.paneSessions[tab.activePaneID].map { status(of: $0, in: workspaceID) }
    }

    func terminalTitle(for sessionID: SessionID, in workspace: WorkspaceModel) -> String {
        liveSession(sessionID)?.title ?? workspace.sessions[sessionID]?.lastTitle ?? "終端機"
    }

    func tabTitle(_ tab: TerminalTabModel, in workspace: WorkspaceModel) -> String {
        if let customName = tab.customName { return customName }
        guard let sessionID = tab.paneSessions[tab.activePaneID] else { return "終端機" }
        return terminalTitle(for: sessionID, in: workspace)
    }

    /// Workspace 所有終端機合併後的狀態；沒有終端機時為 nil。
    func status(ofWorkspace workspaceID: WorkspaceID) -> SessionStatus? {
        SessionStatus.summary(of: sessionStatuses(ofWorkspace: workspaceID))
    }

    /// 和 `status(ofWorkspace:)` 相同，但略過 Tab agent 的窗格：背景 Tab agent 不該影響 Workspace 的任務判斷。
    func status(ofWorkspaceExcludingTabAgents workspaceID: WorkspaceID) -> SessionStatus? {
        guard let workspace = workspace(workspaceID) else { return nil }
        let tabAgentPanes = Set(tabAgents.map(\.paneID))
        let statuses = workspace.tabs
            .flatMap(\.paneSessions)
            .filter { !tabAgentPanes.contains($0.key) }
            .map { status(of: $0.value, in: workspaceID) }
        return SessionStatus.summary(of: statuses)
    }

    /// Workspace 每個終端機各自的狀態；Workspace 不存在時是空的。
    /// 每次都會讀程序 argv，同時需要合併狀態與計數（`StatusTally`）時，呼叫一次再自己合併。
    func sessionStatuses(ofWorkspace workspaceID: WorkspaceID) -> [SessionStatus] {
        guard let workspace = workspace(workspaceID) else { return [] }
        return workspace.tabs.flatMap(\.paneSessions.values).map { status(of: $0, in: workspaceID) }
    }

    func tabNeedsAttention(_ tabID: TabID, in workspaceID: WorkspaceID) -> Bool {
        guard let tab = workspace(workspaceID)?.tabs.first(where: { $0.id == tabID }) else { return false }
        return tab.paneSessions.values.contains(where: needsAttention)
    }

    /// 終端機有還沒看的提示，或 claude 仍在等你（提示看過也算）；Tab 旗標依它決定取彙總或看作用中窗格。
    func needsAttention(_ sessionID: SessionID) -> Bool {
        pendingAttention.contains(sessionID) || agentWaiting(for: sessionID) != nil
    }

    /// Workspace 裡跑著指定 agent 的窗格（Tab agent 的窗格不算，它們有自己的紀錄）。搜尋順序：目前 Tab 的作用中窗格、同 Tab 其他窗格、其他 Tab（依 Tab 順序）。
    func agentPane(running agent: CodingAgent, in workspaceID: WorkspaceID) -> AgentPane? {
        guard let workspace = workspace(workspaceID) else { return nil }
        let tabAgentPanes = Set(tabAgents.map(\.paneID))
        return panesInSearchOrder(of: workspace)
            .first { !tabAgentPanes.contains($0.pane) && liveSession($0.sessionID)?.codingAgent == agent }
            .map { AgentPane(pane: $0.pane, sessionID: $0.sessionID) }
    }

    /// 找窗格時共用的順序：目前 Tab 的作用中窗格、同 Tab 其他窗格、其他 Tab（依 Tab 順序）。
    private func panesInSearchOrder(of workspace: WorkspaceModel) -> [(pane: PaneID, sessionID: SessionID)] {
        let currentTab = workspace.selectedTab
        let otherTabs = workspace.tabs.filter { $0.id != currentTab?.id }
        return ((currentTab.map { [$0] } ?? []) + otherTabs).flatMap { tab in
            let panes = tab.id == currentTab?.id
                ? [tab.activePaneID] + tab.layout.paneIDs.filter { $0 != tab.activePaneID }
                : tab.layout.paneIDs
            return panes.compactMap { pane in tab.paneSessions[pane].map { (pane, $0) } }
        }
    }

    /// `AgentMonitor` 讀到需要使用者處理或知道的事（主對話在等你、子代理失敗、回答完成）。
    /// 跟響鈴一樣：使用者正在看這個終端機時不提示，回傳 false；Session 已不存在時也回傳 false。
    @discardableResult
    func raiseAgentAlert(_ alert: AgentAlert, for sessionID: SessionID) -> Bool {
        let reason = AttentionReason.agent(alert)
        let isViewed = sessionID == viewedSessionID
        guard !isViewed || !reason.clearsWhenSeen, sessions.isLive(sessionID),
              let workspaceID = document.workspaces.first(where: { $0.sessions[sessionID] != nil })?.id
        else { return false }
        raiseAttention(
            AttentionNotice(sessionID: sessionID, workspaceID: workspaceID, reason: reason, receivedAt: Date()),
            notifiesSystem: !isViewed)
        return true
    }

    /// `AgentMonitor` 每一輪寫入 claude 是否仍在等使用者；nil 表示不在等。有變動才通知 UI。
    /// 程序已不在的終端機不記，不然結束後還會顯示 WAIT。
    func setAgentWaiting(_ waiting: AgentWaiting?, for sessionID: SessionID) {
        let waiting = sessions.isLive(sessionID) ? waiting : nil
        guard agentWaitingBySession[sessionID] != waiting else { return }
        agentWaitingBySession[sessionID] = waiting
        onChange?(.attention)
    }

    /// `AgentMonitor` 每一輪寫入 AI CLI 主對話是否閒置；畫面由同一輪結束時的 `refreshStatuses()` 更新。
    func setAgentIdle(_ isIdle: Bool, for sessionID: SessionID) {
        if isIdle {
            idleAgentSessions.insert(sessionID)
        } else {
            idleAgentSessions.remove(sessionID)
        }
    }

    func agentWaiting(for sessionID: SessionID) -> AgentWaiting? {
        sessions.isLive(sessionID) ? agentWaitingBySession[sessionID] : nil
    }

    /// Workspace 中依 Tab、窗格順序第一個「claude 仍在等、但提示已看過」的終端機（Sidebar 第二行）。
    /// 還有沒看的提示時由提示摘要優先顯示，所以這裡跳過。
    func stillWaiting(in workspaceID: WorkspaceID) -> AgentWaiting? {
        workspace(workspaceID).flatMap(stillWaitingSession(in:))?.waiting
    }

    private func stillWaitingSession(in workspace: WorkspaceModel) -> (sessionID: SessionID, waiting: AgentWaiting)? {
        let sessionIDs = workspace.tabs.flatMap { tab in tab.layout.paneIDs.compactMap { tab.paneSessions[$0] } }
        for sessionID in sessionIDs where !pendingAttention.contains(sessionID) {
            if let waiting = agentWaiting(for: sessionID) {
                return (sessionID, waiting)
            }
        }
        return nil
    }

    /// 主對話不再等待時，撤掉使用者還沒看到的等待提示；其他種類的提示（響鈴、失敗）不受影響。
    func withdrawAgentWaiting(for sessionID: SessionID) {
        guard case .agent(.waiting) = pendingAttention.notice(for: sessionID)?.reason else { return }
        pendingAttention.remove(sessionID)
        onChange?(.attention)
    }

    /// AI CLI 開始新的一輪時，上一輪的回答完成已經過時，撤掉（The Answered Rule）。
    func withdrawAgentAnswered(for sessionID: SessionID) {
        guard case .agent(.answered) = pendingAttention.notice(for: sessionID)?.reason else { return }
        pendingAttention.remove(sessionID)
        onChange?(.attention)
    }

    /// 蓋住或露出終端機後呼叫：露出來的終端機視為已看到，有提示被清掉才通知 UI。
    func terminalCoverageDidChange() {
        if reconcileAttention() {
            onChange?(.attention)
        }
    }

    /// 回到 Splex 時，正在顯示的作用中窗格視為已看到。
    func appDidBecomeActive() {
        if reconcileAttention() {
            onChange?(.attention)
        }
    }

    /// claude 仍在等、而且沒有還沒看的提示的終端機；依上次造訪由舊到新，沒造訪過的排最前（同樣沒造訪過時依
    /// Workspace、Tab、窗格順序）。
    var stillWaitingSessions: [SessionID] {
        let sessionIDs = document.workspaces.flatMap { workspace in
            workspace.tabs.flatMap { tab in tab.layout.paneIDs.compactMap { tab.paneSessions[$0] } }
        }
        let waiting = sessionIDs.filter { !pendingAttention.contains($0) && agentWaiting(for: $0) != nil }
        return waiting.enumerated()
            .sorted { lhs, rhs in
                let lhsVisit = lastVisitedAt[lhs.element] ?? .distantPast
                let rhsVisit = lastVisitedAt[rhs.element] ?? .distantPast
                return lhsVisit == rhsVisit ? lhs.offset < rhs.offset : lhsVisit < rhsVisit
            }
            .map(\.element)
    }

    /// ⇧⌘U 的下一站（spec C4）：先是還沒看的提示（不分種類，新的在前），再是看過但 claude 仍在等的
    /// （最久沒去看的在前）；跳過目前畫面上的那一個，連按才能把所有在等你的繞完，刻意擱著的不會卡住後面的。
    /// 「畫面上」指選取的 Workspace 的選取 Tab 的作用中窗格（不管 App 是否在前景）；終端機被審閱或 Git 歷史
    /// 蓋住時沒有「畫面上」的終端機，蓋住的作用中窗格也是下一站，跳過去會離開審閱、關掉 Git 歷史（spec C2）。
    func nextAttentionTarget() -> SessionID? {
        let displayed = isTerminalCovered()
            ? nil
            : selectedWorkspace?.selectedTab.flatMap { $0.paneSessions[$0.activePaneID] }
        let unseen = attentionNotices.map(\.sessionID)
        return (unseen + stillWaitingSessions).first { $0 != displayed }
    }

    /// 切換到 ⇧⌘U 的下一站並清除它的提示；沒有下一站時回傳 false，不做任何事。
    @discardableResult
    func jumpToLatestAttention() -> Bool {
        nextAttentionTarget().map(revealSession) ?? false
    }

    /// 切換到這個終端機所在的 Workspace、Tab 與窗格，清除它看到就算處理過的提示並記下造訪時間
    /// （`MainWindowController.reveal` 的第 1、5 步）。找不到終端機時回傳 false，不做任何事。
    @discardableResult
    func revealSession(_ sessionID: SessionID) -> Bool {
        guard let workspaceID = document.workspaces.first(where: { $0.sessions[sessionID] != nil })?.id,
              let pane = pane(of: sessionID, in: workspaceID) else { return false }
        pendingAttention.removeSeen(sessionID)
        lastVisitedAt[sessionID] = now()
        mutateWorkspace(workspaceID) { workspace in
            guard let tabIndex = workspace.tabIndex(containing: pane) else { return }
            workspace.selectedTabID = workspace.tabs[tabIndex].id
            workspace.tabs[tabIndex].activate(pane)
        }
        document.selectedWorkspaceID = workspaceID
        commit([.list, .content(workspaceID), .attention])
        return true
    }

    /// 記下提示並通知 UI；是新的提示（之前沒有，或內容不同）時再通知系統通知的訂閱者。
    /// 同一個終端機在這段時間內、其中一筆來自 `AgentMonitor` 的第二筆提示只更新內容、不再發系統通知：
    /// claude 窗格的響鈴與 `AgentMonitor` 讀到的狀態，常常是同一件事在幾秒內先後到
    /// （claude 窗格的桌面通知已在 `terminalSession(_:didRequestAttention:)` 擋掉）。
    /// 終端機自己的提示之間（例如響鈴後緊接著通知）不合併，照舊各自通知。
    static let attentionMergeWindow: TimeInterval = 5

    /// `notifiesSystem` 為 false 時（使用者正在看那個窗格）只更新畫面，不發系統通知。
    private func raiseAttention(_ notice: AttentionNotice, notifiesSystem: Bool = true) {
        let previous = pendingAttention.notice(for: notice.sessionID)
        let isMerged = previous.map { previous in
            (previous.reason.isAgent || notice.reason.isAgent)
                && notice.receivedAt.timeIntervalSince(previous.receivedAt) < Self.attentionMergeWindow
        } ?? false
        let isNew = previous?.reason != notice.reason && !isMerged
        pendingAttention.raise(notice)
        onChange?(.attention)
        if isNew && notifiesSystem {
            onAttentionRaised?(notice)
        }
    }

    // MARK: - 私有輔助

    /// 成員變動後讓同一個群組在文件裡重新相鄰：新加入的 `joining` Workspace 排到群組最後（nil 表示沒有新成員），解散或離開的成員留在原處。
    /// 群組解散時一併清掉它的收合狀態，之後再成群會是展開的。
    private func keepGroupsAdjacent(joining id: WorkspaceID?) {
        let joined = id.map { WorkspaceOrdering.joining($0, in: document.workspaces, projects: document.projects) }
            ?? document.workspaces
        document.workspaces = WorkspaceOrdering.normalized(joined, projects: document.projects)
        dropCollapsedStateOfDissolvedGroups()
    }

    private func dropCollapsedStateOfDissolvedGroups() {
        Self.dropCollapsedStateOfDissolvedGroups(in: &document)
    }

    private static func dropCollapsedStateOfDissolvedGroups(in document: inout WorkspaceDocument) {
        guard let collapsed = document.collapsedProjectIDs else { return }
        let groupIDs = Set(WorkspaceOrdering.groups(workspaces: document.workspaces, projects: document.projects).keys)
        let remaining = collapsed.intersection(groupIDs)
        document.collapsedProjectIDs = remaining.isEmpty ? nil : remaining
    }

    var tabAgents: [TabAgentModel] { document.tabAgents?.elements ?? [] }

    func tabAgent(_ id: TabAgentID) -> TabAgentModel? {
        tabAgents.first { $0.id == id }
    }

    /// Tab agent 紀錄所在的位置；窗格被搬到別的 Workspace 後，位置跟著變。
    func location(ofTabAgent tab: TabAgentModel) -> TabAgentLocation? {
        for workspace in document.workspaces {
            guard let tabIndex = workspace.tabIndex(containing: tab.paneID),
                  let sessionID = workspace.tabs[tabIndex].paneSessions[tab.paneID] else { continue }
            return TabAgentLocation(
                workspaceID: workspace.id, workspaceName: workspace.name, tabNumber: tabIndex + 1, sessionID: sessionID)
        }
        return nil
    }

    /// Tab agent 的窗格：前景必須還是紀錄裡的那個 agent（結束後回到 Shell 或換成別的 agent 都算不在）。
    func agentPane(ofTabAgent tab: TabAgentModel) -> AgentPane? {
        guard let location = location(ofTabAgent: tab),
              liveSession(location.sessionID)?.codingAgent == tab.agentType.codingAgent else { return nil }
        return AgentPane(pane: tab.paneID, sessionID: location.sessionID)
    }

    /// 工作目錄在 `path` 之下（含自己）的 Tab agent；兩邊都先解開 symlink。
    func tabAgents(under path: String) -> [TabAgentModel] {
        guard !tabAgents.isEmpty else { return [] }
        let root = Self.canonicalPath(path)
        return tabAgents.filter {
            let directory = Self.canonicalPath($0.workingDirectory)
            return directory == root || directory.hasPrefix(root + "/")
        }
    }

    func directoryExists(atPath path: String) -> Bool {
        directoryExists(path)
    }

    /// 在 Workspace 最後面開一個 Tab 並啟動 Session，不搶走使用者正在看的 Tab 或 Workspace。
    /// 啟動失敗時把剛開的 Tab 與 Session 紀錄移除，呼叫端不必收拾；無論成功或失敗只通知一次。
    func openBackgroundTab(
        in workspaceID: WorkspaceID, workingDirectory: String, launch: SessionLaunch
    ) -> Result<AgentPane, TabLaunchFailure> {
        guard workspace(workspaceID) != nil else { return .failure(.workspaceNotFound) }
        let sessionID = addTab(to: workspaceID, workingDirectory: workingDirectory, launch: launch, selects: false)
        defer { commit([.content(workspaceID)]) }
        guard let workspace = workspace(workspaceID), let location = workspace.pane(for: sessionID) else {
            return .failure(.workspaceNotFound)
        }
        guard sessions.isLive(sessionID) else {
            let reason = workspace.sessions[sessionID]?.failureReason ?? ""
            mutateWorkspace(workspaceID) {
                $0.removeTab(at: location.tabIndex)
                $0.sessions[sessionID] = nil
            }
            return .failure(.sessionFailed(reason))
        }
        return .success(AgentPane(pane: location.pane, sessionID: sessionID))
    }

    func addTabAgent(_ tab: TabAgentModel) {
        document.tabAgents = LossyArray(tabAgents + [tab])
        commit([])
    }

    private func commit(_ changes: [WorkspaceChange]) {
        Self.dropOrphanTabAgents(in: &document)
        if !filePaneContents.isEmpty || !fileOpenRequests.isEmpty {
            let tabs = document.workspaces.flatMap(\.tabs)
            let fileTabs = Set(tabs.filter { $0.filePane != nil }.map(\.id))
            let tabIDs = Set(tabs.map(\.id))
            filePaneContents = filePaneContents.filter { fileTabs.contains($0.key) }
            fileOpenRequests = fileOpenRequests.filter { tabIDs.contains($0.key) }
        }
        autosaver?.scheduleSave(document)
        var changes = changes
        if reconcileAttention() && !changes.contains(.attention) {
            changes.append(.attention)
        }
        changes.forEach { onChange?($0) }
    }

    /// 使用者正在看的終端機：作用中 App 裡，選取的 Workspace 的選取 Tab 的作用中窗格。
    /// 終端機被 Git 歷史或審閱蓋住時使用者看不到它，所以不算「正在看」，提示照常提出、也不會被清掉。
    private var viewedSessionID: SessionID? {
        guard isAppActive(), !isTerminalCovered(), let tab = selectedWorkspace?.selectedTab,
              !tab.isFilePaneZoomed else { return nil }
        return tab.paneSessions[tab.activePaneID]
    }

    /// 移除已不需要的提示：Session 已結束（關閉窗格、結束 Workspace、Shell exit），
    /// 或是使用者正在看的終端機（回答完成除外，見 `AttentionReason.clearsWhenSeen`）。
    /// 已結束的 Session 也一併忘掉「仍在等」與造訪時間。回傳是否有變動。
    private func reconcileAttention() -> Bool {
        let viewed = viewedSessionID
        let removedNotices = pendingAttention.removeAll {
            !sessions.isLive($0.sessionID) || ($0.sessionID == viewed && $0.reason.clearsWhenSeen)
        }
        let waitingCount = agentWaitingBySession.count
        agentWaitingBySession = agentWaitingBySession.filter { sessions.isLive($0.key) }
        lastVisitedAt = lastVisitedAt.filter { sessions.isLive($0.key) }
        let launchedCount = launchedSSH.count
        launchedSSH = launchedSSH.filter { sessions.isLive($0.key) }
        reconnectableSessions = reconnectableSessions.filter(sessions.isLive)
        resumesInProgress = resumesInProgress.filter { sessions.isLive($0.key) }
        claudeBackgroundSessions = claudeBackgroundSessions.filter(sessions.isLive)
        commandTracker.retain { sessions.isLive($0) }
        return removedNotices || agentWaitingBySession.count != waitingCount || launchedSSH.count != launchedCount
    }

    private func mutateWorkspace(_ id: WorkspaceID, _ body: (inout WorkspaceModel) -> Void) {
        guard let index = document.workspaces.firstIndex(where: { $0.id == id }) else { return }
        body(&document.workspaces[index])
        document.workspaces[index].updatedAt = Date()
    }

    /// 修改 Workspace 目前選取的 Tab；內容沒有改變時不存檔也不通知。
    private func mutateSelectedTab(in workspaceID: WorkspaceID, _ body: (inout TerminalTabModel) -> Void) {
        guard let workspace = workspace(workspaceID), let selected = workspace.selectedTab,
              let tabIndex = workspace.tabs.firstIndex(where: { $0.id == selected.id }) else { return }
        var tab = selected
        body(&tab)
        guard tab != selected else { return }
        mutateWorkspace(workspaceID) { $0.tabs[tabIndex] = tab }
        commit([.content(workspaceID)])
    }

    private func mutateSession(_ id: SessionID, in workspaceID: WorkspaceID, _ body: (inout SessionMetadata) -> Void) {
        guard let index = document.workspaces.firstIndex(where: { $0.id == workspaceID }),
              var metadata = document.workspaces[index].sessions[id] else { return }
        body(&metadata)
        document.workspaces[index].sessions[id] = metadata
    }

    @discardableResult
    private func addTab(
        to workspaceID: WorkspaceID, workingDirectory: String, launch: SessionLaunch? = nil, selects: Bool = true
    ) -> SessionID {
        let pane = PaneID()
        let sessionID = makeSessionMetadata(in: workspaceID, workingDirectory: workingDirectory)
        let tab = TerminalTabModel(
            id: TabID(), layout: SplitTree(pane: pane), activePaneID: pane, paneSessions: [pane: sessionID])
        mutateWorkspace(workspaceID) { workspace in
            workspace.tabs.append(tab)
            if selects || workspace.selectedTabID == nil { workspace.selectedTabID = tab.id }
        }
        startSession(sessionID, in: workspaceID, launch: launch)
        return sessionID
    }

    private func makeSessionMetadata(
        in workspaceID: WorkspaceID, workingDirectory: String, command: String? = nil
    ) -> SessionID {
        let now = Date()
        let metadata = SessionMetadata(
            id: SessionID(),
            workspaceID: workspaceID,
            configuration: TerminalSessionConfiguration(workingDirectory: workingDirectory, command: command),
            state: .created,
            createdAt: now,
            lastActivityAt: now)
        mutateWorkspace(workspaceID) { $0.sessions[metadata.id] = metadata }
        return metadata.id
    }

    /// created → starting → running / failed。
    private func startSession(_ sessionID: SessionID, in workspaceID: WorkspaceID, launch: SessionLaunch? = nil) {
        guard let workspace = workspace(workspaceID), let metadata = workspace.sessions[sessionID] else { return }
        mutateSession(sessionID, in: workspaceID) { $0.state = .starting }

        var configuration = metadata.configuration
        configuration.workingDirectory = resolvedDirectory(
            [metadata.lastWorkingDirectory, metadata.configuration.workingDirectory, workspace.workingDirectory])
        configuration.command = configuration.command ?? workspace.settings.defaultCommand
        configuration.environment = (project(workspace.projectID)?.environment ?? [:])
            .merging(workspace.settings.environment) { $1 }
            .merging(metadata.configuration.environment) { $1 }
        if let launch {
            configuration.command = launch.command
            configuration.initialInput = launch.initialInput
            configuration.environment.merge(launch.environment) { $1 }
        }
        if let sessionEnvironment {
            configuration.environment = sessionEnvironment(sessionID, configuration.environment)
        }

        do {
            _ = try sessions.start(sessionID, configuration: configuration, delegate: self)
            if launch?.tracksClaudeBackgroundSession == true {
                claudeBackgroundSessions.insert(sessionID)
            }
            mutateSession(sessionID, in: workspaceID) {
                $0.state = .running
                $0.failureReason = nil
                $0.lastActivityAt = Date()
            }
        } catch {
            Self.logger.error("Session 啟動失敗：\(error.localizedDescription, privacy: .public)")
            mutateSession(sessionID, in: workspaceID) {
                $0.state = .failed
                $0.failureReason = error.localizedDescription
            }
        }
    }

    /// 依序使用第一個仍存在的目錄，全部不存在時使用家目錄。
    private func resolvedDirectory(_ candidates: [String?]) -> String {
        candidates.compactMap { $0 }.first(where: directoryExists) ?? NSHomeDirectory()
    }

    private func projectID(forDirectory directory: String) -> ProjectID {
        if let existing = document.projects.first(where: { $0.rootDirectory == directory }) {
            return existing.id
        }
        let project = ProjectModel(
            id: ProjectID(), name: (directory as NSString).lastPathComponent, rootDirectory: directory)
        document.projects.append(project)
        return project.id
    }

    private func activeWorkingDirectory(in workspace: WorkspaceModel) -> String? {
        guard let tab = workspace.selectedTab else { return nil }
        return workingDirectory(ofPane: tab.activePaneID, in: workspace)
    }

    private func workingDirectory(ofPane pane: PaneID, in workspace: WorkspaceModel) -> String? {
        guard let tabIndex = workspace.tabIndex(containing: pane),
              let sessionID = workspace.tabs[tabIndex].paneSessions[pane] else { return nil }
        if let live = sessions.session(for: sessionID)?.workingDirectory {
            return live
        }
        let metadata = workspace.sessions[sessionID]
        return metadata?.lastWorkingDirectory ?? metadata?.configuration.workingDirectory
    }

    private func location(of session: TerminalSession) -> (workspaceID: WorkspaceID, sessionID: SessionID)? {
        guard let sessionID = sessions.sessionID(of: session),
              let workspace = document.workspaces.first(where: { $0.sessions[sessionID] != nil })
        else { return nil }
        return (workspace.id, sessionID)
    }

    private func pane(of sessionID: SessionID, in workspaceID: WorkspaceID) -> PaneID? {
        workspace(workspaceID)?.pane(for: sessionID)?.pane
    }

    private func recordedClaudeJobID(of sessionID: SessionID, in workspace: WorkspaceModel) -> String? {
        guard let id = workspace.sessions[sessionID]?.claudeBackgroundJobID,
              ClaudeBackgroundSession.isValidJobID(id) else { return nil }
        return id
    }

    func foregroundClaudeJobID(of sessionID: SessionID, in workspace: WorkspaceModel) -> String? {
        guard claudeBackgroundSessions.contains(sessionID),
              let arguments = liveSession(sessionID)?.foregroundArguments,
              let job = ClaudeBackgroundSession.attachJobID(arguments) else { return nil }
        if let recorded = recordedClaudeJobID(of: sessionID, in: workspace), recorded != job { return nil }
        return job
    }

    /// 監看讀到的是 worker 的對話。attach client 剛啟動時只看得到工作 ID，也先存下。
    func recordClaudeBackgroundSession(
        _ job: String, conversationID: String?, for sessionID: SessionID, in workspace: WorkspaceModel
    ) {
        guard let previous = workspace.sessions[sessionID] else { return }
        let conversation = conversationID.map { AgentConversation(agent: .claude, id: $0) }
            ?? previous.agentConversation
        guard previous.claudeBackgroundJobID != job || previous.agentConversation != conversation else { return }
        mutateSession(sessionID, in: workspace.id) {
            $0.claudeBackgroundJobID = job
            $0.agentConversation = conversation
        }
        autosaver?.scheduleSave(document)
    }

    /// 重新查一次 Session 前景 AI CLI 的對話並記下。
    private func updateAgentConversation(of sessionID: SessionID, in workspaceID: WorkspaceID) {
        guard let session = sessions.session(for: sessionID), let workspace = workspace(workspaceID) else { return }
        conversationCheckedAt[sessionID] = Date()
        if let job = foregroundClaudeJobID(of: sessionID, in: workspace) {
            recordClaudeBackgroundSession(job, conversationID: nil, for: sessionID, in: workspace)
            return
        }
        // 同一個工作可能已離開 attach。保留它的 ID 供關閉和還原使用。
        if recordedClaudeJobID(of: sessionID, in: workspace) != nil { return }
        let conversation = locateConversation(session)
        let recorded = workspace.sessions[sessionID]?.agentConversation
        if conversation == nil, isStillResuming(recorded, in: session, sessionID) { return }
        resumesInProgress[sessionID] = nil
        guard recorded != conversation else { return }
        mutateSession(sessionID, in: workspaceID) { $0.agentConversation = conversation }
        autosaver?.scheduleSave(document)
    }

    /// 接回中查不到對話，可能只是 AI CLI 還在啟動或還沒寫好狀態檔，這時保留原本那段。
    /// 確定不會接回才放棄：換成別的 AI CLI、上線過又離開，或已經停在 Shell。
    private func isStillResuming(
        _ conversation: AgentConversation?, in session: TerminalSession, _ sessionID: SessionID
    ) -> Bool {
        guard let conversation, let hasStarted = resumesInProgress[sessionID] else { return false }
        if let agent = session.codingAgent {
            resumesInProgress[sessionID] = true
            return agent == conversation.agent
        }
        return !hasStarted && !session.isForegroundIdle
    }

    /// 正式版的對話查詢：前景是 AI CLI 時，用它的 pid 讀 CLI 自己的狀態檔。
    static func foregroundAgentConversation(home: URL) -> @MainActor (TerminalSession) -> AgentConversation? {
        let locator = AgentConversationLocator(homeDirectory: home)
        return { session in
            guard let agent = session.codingAgent, let pid = session.foregroundProcessID,
                  let process = AgentProcess.inspect(pid: pid) else { return nil }
            return locator.conversation(of: agent, in: process)
        }
    }

    /// 上次 App 結束時仍在執行的 Session，重新開啟時已不存在：標記為 terminated。
    /// 沒經過 `prepareForTermination`（App 當掉或被強制結束）也一樣要在開啟時重新啟動。
    private static func normalizedForLaunch(_ document: WorkspaceDocument) -> WorkspaceDocument {
        var document = document
        for workspaceIndex in document.workspaces.indices {
            for (sessionID, metadata) in document.workspaces[workspaceIndex].sessions where metadata.state.isAlive {
                document.workspaces[workspaceIndex].sessions[sessionID]?.state = .terminated
                document.workspaces[workspaceIndex].sessions[sessionID]?.restartsOnLaunch = true
            }
        }
        if !document.workspaces.contains(where: { $0.id == document.selectedWorkspaceID }) {
            document.selectedWorkspaceID = document.workspaces.first?.id
        }
        document.workspaces = WorkspaceOrdering.normalized(document.workspaces, projects: document.projects)
        dropCollapsedStateOfDissolvedGroups(in: &document)
        dropOrphanTabAgents(in: &document)
        return document
    }

    /// 窗格被關閉、Tab 或 Workspace 被刪除後，對應的 Tab agent 紀錄就沒有意義；搬移窗格不會改 PaneID，紀錄會保留。
    private static func dropOrphanTabAgents(in document: inout WorkspaceDocument) {
        guard let records = document.tabAgents?.elements else { return }
        let livePaneIDs = Set(document.workspaces.flatMap(\.tabs).flatMap { $0.paneSessions.keys })
        let remaining = records.filter { livePaneIDs.contains($0.paneID) }
        guard remaining.count != records.count else { return }
        document.tabAgents = remaining.isEmpty ? nil : LossyArray(remaining)
    }

    nonisolated static func isExistingDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

// MARK: - 終端機事件

extension WorkspaceManager: TerminalSessionDelegate {
    /// AI CLI 啟動、結束或工作中都會改標題，順便更新它的對話；App 當掉時重開才接得回最近的對話。
    func terminalSession(_ session: TerminalSession, didChangeTitle title: String) {
        guard let (workspaceID, sessionID) = location(of: session) else { return }
        mutateSession(sessionID, in: workspaceID) {
            $0.lastTitle = title
            $0.lastActivityAt = Date()
        }
        let lastCheck = conversationCheckedAt[sessionID] ?? .distantPast
        if Date().timeIntervalSince(lastCheck) >= Self.conversationCheckInterval {
            updateAgentConversation(of: sessionID, in: workspaceID)
        }
        onChange?(.content(workspaceID))
    }

    func terminalSession(_ session: TerminalSession, didChangeWorkingDirectory path: String) {
        guard let (workspaceID, sessionID) = location(of: session) else { return }
        mutateSession(sessionID, in: workspaceID) {
            $0.lastWorkingDirectory = path
            $0.lastActivityAt = Date()
        }
        commit([.content(workspaceID)])
    }

    /// 取得焦點的終端機成為作用中窗格；被蓋住時使用者看不到它，提示保留。
    /// 點進終端機也算造訪過（Review Focus 2），⇧⌘U 繞「仍在等」時改去比較久沒看的。
    func terminalSessionDidBecomeFocused(_ session: TerminalSession) {
        guard let (workspaceID, sessionID) = location(of: session),
              let pane = pane(of: sessionID, in: workspaceID) else { return }
        if workspace(workspaceID)?.selectedTab?.isFilePaneZoomed == true { return }
        lastVisitedAt[sessionID] = now()
        let cleared = !isTerminalCovered() && pendingAttention.removeSeen(sessionID)
        setActivePane(pane, in: workspaceID)
        if cleared {
            onChange?(.attention)
        }
    }

    /// 使用者在終端機裡輸入就是回應了它，連回答完成也清掉（The Answered Rule）。
    /// 按過鍵的 Shell 也不能再被重用；這和有沒有提示無關，所以要在判斷提示之前處理。
    func terminalSessionDidReceiveUserInput(_ session: TerminalSession) {
        guard let (_, sessionID) = location(of: session) else { return }
        reconnectableSessions.remove(sessionID)
        guard pendingAttention.remove(sessionID) else { return }
        onChange?(.attention)
    }

    /// claude 窗格送的桌面通知（閒置、等授權）不標示：`AgentMonitor` 讀登記檔已經提出回答完成與在等你，
    /// 而且那些提示會在新一輪撤掉；終端機通知不會，被放大窗格蓋住時會一直顯示 WAIT。響鈴照舊標示。
    func terminalSession(_ session: TerminalSession, didRequestAttention attention: TerminalAttention) -> Bool {
        if case .notification = attention, session.codingAgent == .claude { return false }
        guard let (workspaceID, sessionID) = location(of: session), sessionID != viewedSessionID else {
            return false
        }
        raiseAttention(AttentionNotice(
            sessionID: sessionID, workspaceID: workspaceID, reason: .terminal(attention), receivedAt: Date()))
        return true
    }

    /// 先交給 tracker 判斷（連正在看的窗格也要清掉它的紀錄），再決定要不要提示：正在看的窗格不提示。
    func terminalSession(_ session: TerminalSession, didFinishCommand result: CommandResult) {
        guard let (workspaceID, sessionID) = location(of: session),
              let completion = commandTracker.finish(
                  sessionID, result: result, foreground: session.foregroundArguments, rule: commandFinishRule()),
              sessionID != viewedSessionID else { return }
        raiseAttention(AttentionNotice(
            sessionID: sessionID, workspaceID: workspaceID, reason: .command(completion), receivedAt: now()))
    }

    func terminalSession(_ session: TerminalSession, didRequest request: TerminalSessionRequest) -> Bool {
        guard let (workspaceID, sessionID) = location(of: session),
              let pane = pane(of: sessionID, in: workspaceID) else { return false }
        switch request {
        case .newTab:
            newTab(in: workspaceID)
        case .newSplit(let placement):
            split(pane, placement: placement, in: workspaceID)
        case .focusPane(let target):
            setActivePane(pane, in: workspaceID)
            focusAdjacentPane(target, in: workspaceID)
        case .resizeSplit(let direction, let amount):
            guard let container = session.view.superview else { return false }
            let bounds = (container as? TerminalSplitBoundsProviding)?.terminalBounds ?? container.bounds
            guard !bounds.isEmpty else { return false }
            setActivePane(pane, in: workspaceID)
            resizeSplit(direction, by: CGFloat(amount), in: bounds, workspaceID: workspaceID)
        case .equalizeSplits:
            setActivePane(pane, in: workspaceID)
            equalizeSplits(in: workspaceID)
        case .toggleSplitZoom:
            setActivePane(pane, in: workspaceID)
            toggleZoom(in: workspaceID)
        case .closeTab:
            guard let tabIndex = workspace(workspaceID)?.tabIndex(containing: pane),
                  let tabID = workspace(workspaceID)?.tabs[tabIndex].id else { return false }
            closeTab(tabID, in: workspaceID)
        }
        return true
    }

    func terminalSession(
        _ session: TerminalSession, open link: TerminalLink, fallback: @escaping (TerminalLink) -> Void
    ) -> Bool {
        guard link.isFileReference, let (workspaceID, sessionID) = location(of: session),
              let workspace = workspace(workspaceID), let pane = pane(of: sessionID, in: workspaceID),
              let index = workspace.tabIndex(containing: pane) else { return false }
        if link.source == .generated { return false }
        // 遠端 Shell 印出的路徑可能碰巧與本機相同。
        guard session.sshCommand == nil, launchedSSH[sessionID] == nil else { return true }
        let directory = workingDirectory(ofPane: pane, in: workspace) ?? workspace.workingDirectory
        openFilePaneLink(link.relative(to: directory), in: workspace.tabs[index].id, fallback: fallback)
        return true
    }

    /// Shell 自行結束（exit）時移除 Pane；libghostty 要求關閉時（processAlive 為 true）同樣關閉 Pane。
    func terminalSessionDidRequestClose(_ session: TerminalSession, processAlive: Bool) {
        guard let (workspaceID, sessionID) = location(of: session),
              let pane = pane(of: sessionID, in: workspaceID) else {
            session.close()
            return
        }
        if !processAlive {
            mutateSession(sessionID, in: workspaceID) { $0.state = .exited }
        }
        closePane(pane, in: workspaceID)
    }
}

// MARK: - Tab 與 Pane 的版面調整（關閉與搬移共用）

private extension WorkspaceModel {
    func filePaneSource(for transfer: TerminalTransfer) -> TabID? {
        switch transfer {
        case .tab(let tab): return tab
        case .pane(let pane):
            guard let index = tabIndex(containing: pane), tabs[index].paneSessions.count == 1 else { return nil }
            return tabs[index].id
        }
    }

    /// 拿掉一個 Tab；被拿掉的是選取中的 Tab 時改選旁邊的。
    @discardableResult
    mutating func removeTab(at index: Int) -> TerminalTabModel {
        let tab = tabs.remove(at: index)
        if selectedTabID == tab.id {
            let neighbor = min(index, tabs.count - 1)
            selectedTabID = neighbor >= 0 ? tabs[neighbor].id : nil
        }
        return tab
    }

    /// 從 Tab 的版面拿掉一個窗格；作用中或放大的是它時改到旁邊的窗格。
    /// 它是 Tab 的最後一個窗格時不動作並回傳 false，由呼叫端決定是否連 Tab 一起拿掉。
    @discardableResult
    mutating func removePane(_ pane: PaneID, fromTabAt tabIndex: Int) -> Bool {
        let tab = tabs[tabIndex]
        guard let remainingLayout = tab.layout.removing(pane) else { return false }
        tabs[tabIndex].paneSessions.removeValue(forKey: pane)
        if tab.activePaneID == pane {
            let neighbor = tab.layout.neighbor(of: pane, .previous) ?? remainingLayout.paneIDs.first ?? pane
            if tab.filePaneFocused {
                tabs[tabIndex].activePaneID = neighbor
            } else {
                tabs[tabIndex].activate(neighbor)
            }
        }
        if tabs[tabIndex].zoomedPaneID == pane {
            tabs[tabIndex].zoomedPaneID = nil
        }
        tabs[tabIndex].layout = remainingLayout
        return true
    }

    /// 拿出要搬走的 Tab：整個 Tab 直接拿掉；單一窗格從版面拿掉（最後一個窗格時連 Tab 一起拿掉），
    /// 再包成只有它的新 Tab。找不到時回傳 nil。
    mutating func detachTab(for transfer: TerminalTransfer) -> TerminalTabModel? {
        switch transfer {
        case .tab(let tabID):
            guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return nil }
            return removeTab(at: index)
        case .pane(let pane):
            guard let tabIndex = tabIndex(containing: pane), let sessionID = tabs[tabIndex].paneSessions[pane] else {
                return nil
            }
            var moved = TerminalTabModel(
                id: TabID(), layout: SplitTree(pane: pane), activePaneID: pane, paneSessions: [pane: sessionID])
            if !removePane(pane, fromTabAt: tabIndex) {
                let original = removeTab(at: tabIndex)
                moved.filePane = original.filePane
                moved.filePaneFocused = original.filePaneFocused
                if moved.filePane != nil { moved.zoomedPaneID = original.zoomedPaneID }
            }
            return moved
        }
    }

    /// 拿出終端機，放到 `target` 窗格的一側；被放進去的終端機成為作用中窗格。
    /// 呼叫端要先確認 `target` 不在被拿出的範圍裡。
    mutating func moveIntoSplit(_ transfer: TerminalTransfer, beside target: PaneID, at placement: SplitPlacement) {
        guard let moved = detachTab(for: transfer), let tabIndex = tabIndex(containing: target) else { return }
        tabs[tabIndex].layout = tabs[tabIndex].layout.inserting(moved.layout, beside: target, at: placement)
        tabs[tabIndex].paneSessions.merge(moved.paneSessions) { _, movedSession in movedSession }
        if tabs[tabIndex].isFilePaneZoomed {
            tabs[tabIndex].activePaneID = moved.activePaneID
        } else {
            tabs[tabIndex].activate(moved.activePaneID)
        }
        if tabs[tabIndex].filePane == nil {
            tabs[tabIndex].filePane = moved.filePane
            tabs[tabIndex].filePaneFocused = moved.filePaneFocused
            if moved.filePane != nil { tabs[tabIndex].zoomedPaneID = moved.zoomedPaneID }
        }
        selectedTabID = tabs[tabIndex].id
    }

    /// 拿出終端機變成獨立的 Tab，插在 `index` 並選取它。
    /// `index` 以拿出前的 Tab 順序計算：來源 Tab 在它前面且被拿掉時，實際位置往前一格。
    mutating func moveIntoNewTab(_ transfer: TerminalTransfer, at index: Int) {
        let sourceIndex: Int? = switch transfer {
        case .pane(let pane): tabIndex(containing: pane)
        case .tab(let tabID): tabs.firstIndex { $0.id == tabID }
        }
        let tabCountBefore = tabs.count
        guard let sourceIndex, let moved = detachTab(for: transfer) else { return }
        let sourceTabRemoved = tabs.count < tabCountBefore
        let insertionIndex = sourceTabRemoved && sourceIndex < index ? index - 1 : index
        tabs.insert(moved, at: min(insertionIndex, tabs.count))
        selectedTabID = moved.id
    }
}

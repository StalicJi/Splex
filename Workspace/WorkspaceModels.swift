import Foundation

// 這個檔案只放可序列化的資料模型，不含任何 View、程序控制代碼或 libghostty 指標。
// 執行中的 TerminalSession 由 TerminalSessionManager 另外管理，兩者以 SessionID 對應。

/// 實際的開發專案或工作目錄。同一個 Project 可以被多個 Workspace 參照。
struct ProjectModel: Codable, Equatable, Identifiable, Sendable {
    let id: ProjectID
    var name: String
    var rootDirectory: String
    /// 這個專案的 Session 都會帶入的環境變數。
    var environment: [String: String] = [:]
    /// nil 或沒有任何檢查，都代表沒有設定檢查。
    var checkSettings: ProjectCheckSettings? = nil
    var worktreeSetup: WorktreeSetup? = nil
}

extension ProjectModel {
    private enum CodingKeys: String, CodingKey {
        case id, name, rootDirectory, environment, checkSettings, worktreeSetup
    }

    /// 個別選用設定讀不懂時當成 nil，不能讓整份 `workspaces.json` 被視為損毀。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(ProjectID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        rootDirectory = try container.decode(String.self, forKey: .rootDirectory)
        environment = try container.decode([String: String].self, forKey: .environment)
        checkSettings = (try? container.decodeIfPresent(ProjectCheckSettings.self, forKey: .checkSettings)) ?? nil
        worktreeSetup = (try? container.decodeIfPresent(WorktreeSetup.self, forKey: .worktreeSetup)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(rootDirectory, forKey: .rootDirectory)
        try container.encode(environment, forKey: .environment)
        try container.encodeIfPresent(checkSettings, forKey: .checkSettings)
        try container.encodeIfPresent(worktreeSetup, forKey: .worktreeSetup)
    }
}

/// Workspace 層級的設定。
struct WorkspaceSettings: Codable, Equatable, Sendable {
    /// 新 Session 預設執行的指令；nil 表示使用者的登入 Shell。
    var defaultCommand: String?
    /// 新 Session 額外帶入的環境變數，優先於 Project 的設定。
    var environment: [String: String] = [:]
}

/// Session 的生命週期狀態，來源是實際的程序事件，而不是 View 是否存在。
enum SessionState: String, Codable, Sendable {
    /// 已有設定，尚未啟動（例如重新開啟 App 後還原的 Session）。
    case created
    /// 正在建立終端機與 Shell。
    case starting
    /// Shell 程序執行中。
    case running
    /// Shell 程序自行結束。
    case exited
    /// 啟動失敗。
    case failed
    /// 被 Splex 結束（使用者關閉、關閉 Workspace 或結束 App）。
    case terminated

    var isAlive: Bool { self == .starting || self == .running }
}

/// 一個終端機 Session 的描述資料。可以持久化，不代表程序仍然存在。
struct SessionMetadata: Codable, Equatable, Sendable {
    let id: SessionID
    /// 終端機被拖到別的 Workspace 時會改變。
    var workspaceID: WorkspaceID
    /// 啟動時使用的設定（目錄、指令、環境變數）。
    var configuration: TerminalSessionConfiguration
    /// Shell 最後回報的工作目錄，重新啟動時優先使用。
    var lastWorkingDirectory: String?
    var lastTitle: String?
    var state: SessionState
    /// 啟動失敗時的原因。
    var failureReason: String?
    let createdAt: Date
    var lastActivityAt: Date
    /// 前景 AI CLI 最近一次的對話；回到 Shell 時清掉。舊版設定檔沒有這個欄位，解碼時視為 nil。
    var agentConversation: AgentConversation? = nil
    /// CLI 開啟的 Claude Code 背景工作 ID，重開 App 時用來 attach。
    var claudeBackgroundJobID: String? = nil
    /// App 結束（或當掉）時還在執行：下次開啟 App 時自動重新啟動，有 AI 對話就接回。舊版設定檔沒有這個欄位。
    var restartsOnLaunch: Bool? = nil
    /// 這個窗格對應的保存連線；用來在斷線或 App 重開後重用同一個區塊。舊版設定檔沒有這個欄位。
    var sshConnectionID: SSHConnectionID? = nil
}

/// 一條保存在 Workspace 裡的 SSH 連線。
struct SSHConnection: Codable, Equatable, Identifiable, Sendable {
    let id: SSHConnectionID
    var name: String
    var command: SSHCommand
}

/// 終端機裡 AI CLI 的一段對話，重新開啟 App 時用來接回。
struct AgentConversation: Codable, Equatable, Sendable {
    let agent: CodingAgent
    /// nil 表示知道是哪個 CLI、但分不出是哪段對話（同一個目錄有好幾個 Codex），接回時改開 CLI 自己的對話選單。
    let id: String?
    /// 前景 Claude Code 對話所在的目錄，重開 App 時用來接回。
    var directory: String? = nil
}

/// 一個 Tab：一組分割版面，每個 Pane 對應一個 Session。
struct TerminalTabModel: Codable, Equatable, Identifiable, Sendable {
    let id: TabID
    var layout: SplitTree
    var activePaneID: PaneID
    /// Pane（畫面位置）與 Session（程序）分開：重新啟動 Session 時 Pane 不變、Session ID 會換新。
    var paneSessions: [PaneID: SessionID]
    /// 放大顯示的 Pane（Ghostty 的 `toggle_split_zoom`）；nil 表示顯示完整版面。
    /// 舊版設定檔沒有這個欄位，解碼時視為 nil。
    var zoomedPaneID: PaneID? = nil
    /// 使用者取的名稱；nil 表示顯示作用中窗格的終端機標題。舊版設定檔沒有這個欄位，解碼時視為 nil。
    var customName: String? = nil
    var filePane: FilePaneState? = nil
    /// 鍵盤焦點只在這次執行期間保留。還原放大的檔案時，由檔案窗格接收焦點。
    var filePaneFocused = false

    var isFilePaneZoomed: Bool { filePane?.isZoomed == true }
    var canZoomPane: Bool { filePane != nil || layout.paneIDs.count > 1 }
    var rightmostPane: PaneID {
        var pane = activePaneID
        while let right = layout.neighbor(of: pane, .direction(.right)) { pane = right }
        return pane
    }

    /// 畫面上實際要顯示的版面：放大時只有被放大的 Pane。
    var visibleLayout: SplitTree {
        guard let zoomedPaneID, layout.contains(zoomedPaneID) else { return layout }
        return SplitTree(pane: zoomedPaneID)
    }

    /// 切換作用中的 Pane。切到被放大以外的 Pane 時取消放大，否則新的作用中 Pane 會看不到。
    mutating func activate(_ pane: PaneID) {
        activePaneID = pane
        if filePaneFocused || isFilePaneZoomed {
            filePaneFocused = false
            filePane?.isZoomed = false
        }
        if zoomedPaneID != pane {
            zoomedPaneID = nil
        }
    }
}

extension TerminalTabModel {
    private enum CodingKeys: String, CodingKey {
        case id, layout, activePaneID, paneSessions, zoomedPaneID, customName, filePane
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(TabID.self, forKey: .id)
        layout = try values.decode(SplitTree.self, forKey: .layout)
        activePaneID = try values.decode(PaneID.self, forKey: .activePaneID)
        paneSessions = try values.decode([PaneID: SessionID].self, forKey: .paneSessions)
        zoomedPaneID = try values.decodeIfPresent(PaneID.self, forKey: .zoomedPaneID)
        customName = try values.decodeIfPresent(String.self, forKey: .customName)
        if let file = try? values.decode(FilePaneState.self, forKey: .filePane), file.isValid {
            filePane = file
            filePaneFocused = file.isZoomed
            if file.isZoomed { zoomedPaneID = nil }
        }
    }
}

/// 一套獨立的工作環境。以 `id` 識別，名稱與目錄都可以變動。
struct WorkspaceModel: Codable, Equatable, Identifiable, Sendable {
    let id: WorkspaceID
    var name: String
    var projectID: ProjectID?
    var workingDirectory: String
    var settings = WorkspaceSettings()
    var tabs: [TerminalTabModel] = []
    var selectedTabID: TabID?
    var sessions: [SessionID: SessionMetadata] = [:]
    let createdAt: Date
    var updatedAt: Date
    /// nil 視為空清單；用容錯包裝解碼，壞掉的連線只丟棄該筆。舊版設定檔沒有這個欄位。
    var sshConnections: LossyArray<SSHConnection>? = nil

    var selectedTab: TerminalTabModel? {
        tabs.first { $0.id == selectedTabID } ?? tabs.first
    }

    func tabIndex(containing pane: PaneID) -> Int? {
        tabs.firstIndex { $0.paneSessions[pane] != nil }
    }

    func pane(for session: SessionID) -> (tabIndex: Int, pane: PaneID)? {
        for (index, tab) in tabs.enumerated() {
            if let pane = tab.paneSessions.first(where: { $0.value == session })?.key {
                return (index, pane)
            }
        }
        return nil
    }
}

/// 持久化的根文件。`schemaVersion` 用來判斷是否需要遷移。
struct WorkspaceDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion = WorkspaceDocument.currentSchemaVersion
    var projects: [ProjectModel] = []
    var workspaces: [WorkspaceModel] = []
    var selectedWorkspaceID: WorkspaceID?
    /// 收合的群組（以 Project 識別）；舊版文件沒有這個欄位，nil 代表全部展開。
    var collapsedProjectIDs: Set<ProjectID>?
    /// 背景開出的 Tab agent 紀錄；舊版文件沒有這個欄位。讀不懂的紀錄單筆丟棄。
    var tabAgents: LossyArray<TabAgentModel>? = nil
}

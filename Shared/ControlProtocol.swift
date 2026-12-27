import Foundation

/// App 與 `splex` CLI 共用的協定常數。兩邊編譯同一份檔案，版本永遠一致。
enum ControlProtocol {
    static let version = 2
    static let cliVersion = "0.4.0"
    static let maxDepartmentMessageBytes = 16 * 1_024
    static let maxRequestBytes = 262_144
    static let maxPromptBytes = 65_536
    static let maxWaitIDs = 32
    static let defaultWaitTimeout = 1800
    static let maxWaitTimeout = 86_400

    /// 鍵排序讓 `--json` 的輸出穩定；路徑裡的 `/` 不跳脫，方便閱讀。
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

/// 一行請求：`{"version":…,"token":…,"cwd":…,"command":"task.new","arguments":{…}}`。
struct ControlRequest: Codable, Sendable, Equatable {
    var version: Int
    var token: String
    var cwd: String
    var command: ControlCommand
    /// 連線對方的 pid，由 App 的 server 從 socket（`LOCAL_PEERPID`）補上；不在 JSON 裡，不信任請求內容。
    var peerPID: Int32? = nil

    private enum CodingKeys: String, CodingKey {
        case version, token, cwd
    }

    init(version: Int, token: String, cwd: String, command: ControlCommand, peerPID: Int32? = nil) {
        self.version = version
        self.token = token
        self.cwd = cwd
        self.command = command
        self.peerPID = peerPID
    }

    // `command` 與 `arguments` 跟其他欄位在同一層，所以 `ControlCommand` 直接讀寫同一個容器。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        token = try container.decode(String.self, forKey: .token)
        cwd = try container.decode(String.self, forKey: .cwd)
        command = try ControlCommand(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(token, forKey: .token)
        try container.encode(cwd, forKey: .cwd)
        try command.encode(to: encoder)
    }
}

/// 解碼時遇到不認得的 `command`，讓 server 回 `unsupported` 而不是 `bad_request`。
enum ControlDecodingError: Error, Equatable {
    case unsupportedCommand(String)
}

/// `task.new` 的參數；`agentType` 在線上必填，缺少或不認得時整個請求解碼失敗。
struct TaskNewArguments: Sendable, Equatable {
    var name: String
    var prompt: String
    var base: String?
    var repo: String?
    var agentType: TaskAgent = .claude
    /// 只對 codex：不經授權、沒有沙箱（`--dangerously-bypass-approvals-and-sandbox`）。線上只在 true 時寫出，缺少時是 false。
    var fullAccess = false
}

/// `tab.new` 的參數；`agentType` 在線上必填，缺少或不認得時整個請求解碼失敗。
struct TabNewArguments: Sendable, Equatable {
    var name: String
    var prompt: String
    var agentType: TaskAgent
    /// 同 `TaskNewArguments.fullAccess`。
    var fullAccess = false
}

struct DepartmentSendArguments: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case ask, reply, handoff
    }

    var to: String
    var topic: String?
    var thread: String?
    var message: String
    var kind: Kind?
}

struct ControlDepartmentSummary: Codable, Sendable, Equatable {
    var name: String
    var duty: String
    var agentType: String
    var status: String
    var isSelf: Bool
}

struct ControlDepartmentSent: Codable, Sendable, Equatable {
    var thread: String
    var count: Int
    var held: Bool
}

struct ControlDepartmentLog: Codable, Sendable, Equatable {
    struct Entry: Codable, Sendable, Equatable {
        var sender: String
        var kind: String
        var status: String
        var message: String
        var createdAt: String
    }

    var thread: String
    var topic: String
    var entries: [Entry]
}

struct ControlDepartmentList: Codable, Sendable, Equatable {
    var departments: [ControlDepartmentSummary]
}

/// 編碼成 `command` 字串與 `arguments` 物件兩個鍵（spec 4.5）。
enum ControlCommand: Codable, Sendable, Equatable {
    case taskNew(TaskNewArguments)
    case taskList
    case taskStatus(id: String)
    case taskWait(ids: [String], timeout: Int)
    case taskDiscard(id: String)
    case tabNew(TabNewArguments)
    case tabList
    case tabStatus(id: String)
    case tabClose(id: String)
    case tabWait(ids: [String], timeout: Int)

    case departmentList
    case departmentSend(DepartmentSendArguments)
    case departmentLog(id: String)

    private enum CodingKeys: String, CodingKey {
        case command, arguments
    }

    private enum ArgumentKeys: String, CodingKey {
        case name, prompt, base, repo, agentType, fullAccess, id, ids, timeout
    }

    var wireName: String {
        switch self {
        case .taskNew: "task.new"
        case .taskList: "task.list"
        case .taskStatus: "task.status"
        case .taskWait: "task.wait"
        case .taskDiscard: "task.discard"
        case .tabNew: "tab.new"
        case .tabList: "tab.list"
        case .tabStatus: "tab.status"
        case .tabClose: "tab.close"
        case .tabWait: "tab.wait"
        case .departmentList: "dept.list"
        case .departmentSend: "dept.send"
        case .departmentLog: "dept.log"
        }
    }

    /// 會佔著連線等 agent 停下來的指令；server 要另外登記、並在對方斷線時取消。
    var isWait: Bool {
        switch self {
        case .taskWait, .tabWait: true
        default: false
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .command)
        if name == "task.list" {
            self = .taskList
            return
        }
        if name == "tab.list" {
            self = .tabList
            return
        }
        if name == "dept.list" {
            self = .departmentList
            return
        }
        if name == "dept.send" {
            self = .departmentSend(try container.decode(DepartmentSendArguments.self, forKey: .arguments))
            return
        }
        guard ["dept.log", "task.new", "task.status", "task.wait", "task.discard", "tab.new", "tab.status", "tab.close", "tab.wait"].contains(name) else {
            throw ControlDecodingError.unsupportedCommand(name)
        }
        let arguments = try container.nestedContainer(keyedBy: ArgumentKeys.self, forKey: .arguments)
        switch name {
        case "task.new":
            let agentName = try arguments.decode(String.self, forKey: .agentType)
            guard let agentType = TaskAgent(rawValue: agentName) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .agentType, in: arguments, debugDescription: "不認得的 agentType：\(agentName)")
            }
            self = .taskNew(TaskNewArguments(
                name: try arguments.decode(String.self, forKey: .name),
                prompt: try arguments.decode(String.self, forKey: .prompt),
                base: try arguments.decodeIfPresent(String.self, forKey: .base),
                repo: try arguments.decodeIfPresent(String.self, forKey: .repo),
                agentType: agentType,
                fullAccess: try arguments.decodeIfPresent(Bool.self, forKey: .fullAccess) ?? false
            ))
        case "tab.new":
            let agentName = try arguments.decode(String.self, forKey: .agentType)
            guard let agentType = TaskAgent(rawValue: agentName) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .agentType, in: arguments, debugDescription: "不認得的 agentType：\(agentName)")
            }
            self = .tabNew(TabNewArguments(
                name: try arguments.decode(String.self, forKey: .name),
                prompt: try arguments.decode(String.self, forKey: .prompt),
                agentType: agentType,
                fullAccess: try arguments.decodeIfPresent(Bool.self, forKey: .fullAccess) ?? false
            ))
        case "dept.log":
            self = .departmentLog(id: try arguments.decode(String.self, forKey: .id))
        case "task.status":
            self = .taskStatus(id: try arguments.decode(String.self, forKey: .id))
        case "tab.status":
            self = .tabStatus(id: try arguments.decode(String.self, forKey: .id))
        case "task.discard":
            self = .taskDiscard(id: try arguments.decode(String.self, forKey: .id))
        case "tab.close":
            self = .tabClose(id: try arguments.decode(String.self, forKey: .id))
        case "task.wait":
            self = .taskWait(
                ids: try arguments.decode([String].self, forKey: .ids),
                timeout: try arguments.decode(Int.self, forKey: .timeout)
            )
        default:
            self = .tabWait(
                ids: try arguments.decode([String].self, forKey: .ids),
                timeout: try arguments.decode(Int.self, forKey: .timeout)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(wireName, forKey: .command)
        if case .departmentSend(let send) = self {
            try container.encode(send, forKey: .arguments)
            return
        }
        var arguments = container.nestedContainer(keyedBy: ArgumentKeys.self, forKey: .arguments)
        switch self {
        case .taskNew(let newTask):
            try arguments.encode(newTask.name, forKey: .name)
            try arguments.encode(newTask.prompt, forKey: .prompt)
            try arguments.encode(newTask.base, forKey: .base)
            try arguments.encode(newTask.repo, forKey: .repo)
            try arguments.encode(newTask.agentType.rawValue, forKey: .agentType)
            // 只在 true 時寫出：舊版 App 讀不到這個鍵也照常開（只是沒有完整權限）。
            if newTask.fullAccess { try arguments.encode(true, forKey: .fullAccess) }
        case .taskList, .tabList, .departmentList, .departmentSend:
            break
        case .departmentLog(let id), .taskStatus(let id), .taskDiscard(let id), .tabStatus(let id), .tabClose(let id):
            try arguments.encode(id, forKey: .id)
        case .taskWait(let ids, let timeout), .tabWait(let ids, let timeout):
            try arguments.encode(ids, forKey: .ids)
            try arguments.encode(timeout, forKey: .timeout)
        case .tabNew(let newTab):
            try arguments.encode(newTab.name, forKey: .name)
            try arguments.encode(newTab.prompt, forKey: .prompt)
            try arguments.encode(newTab.agentType.rawValue, forKey: .agentType)
            if newTab.fullAccess { try arguments.encode(true, forKey: .fullAccess) }
        }
    }
}

/// 摘要裡的時間：自己轉成字串，不依賴呼叫端 encoder 的日期策略；精度到秒（`2026-10-23T14:00:00Z`），解析時也接受小數秒。
private enum SummaryTimestamp {
    static func text(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle())
    }

    static func parse(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle()) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}

struct OpenedBy: Codable, Sendable, Equatable {
    var workspaceName: String
}

/// 回給 CLI 的任務狀態。`state` 是 `TaskModel.state`，`agent` 見 spec 4.3；
/// 沒有值的欄位明確寫成 `null`，讓 `--json` 的讀者看得到每個鍵。
struct ControlTaskSummary: Codable, Sendable, Equatable {
    var id: String
    var name: String
    var agentType: TaskAgent
    var branch: String
    var worktreePath: String
    var state: String
    var agent: String?
    var reason: String?
    var openedBy: OpenedBy?
    var createdAt: Date
    /// agent 停下來（閒置）時最近一輪完整的回覆；JSON 只在有值時寫出，舊版 App 沒有這個欄位時是 nil。
    var lastReply: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, agentType, branch, worktreePath, state, agent, reason, openedBy, createdAt, lastReply
    }

    init(
        id: String,
        name: String,
        agentType: TaskAgent,
        branch: String,
        worktreePath: String,
        state: String,
        agent: String?,
        reason: String?,
        openedBy: OpenedBy?,
        createdAt: Date,
        lastReply: String? = nil
    ) {
        self.id = id
        self.name = name
        self.agentType = agentType
        self.branch = branch
        self.worktreePath = worktreePath
        self.state = state
        self.agent = agent
        self.reason = reason
        self.openedBy = openedBy
        self.createdAt = createdAt
        self.lastReply = lastReply
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let agentName = try container.decode(String.self, forKey: .agentType)
        guard let decodedAgentType = TaskAgent(rawValue: agentName) else {
            throw DecodingError.dataCorruptedError(
                forKey: .agentType, in: container, debugDescription: "不認得的 agentType：\(agentName)")
        }
        agentType = decodedAgentType
        branch = try container.decode(String.self, forKey: .branch)
        worktreePath = try container.decode(String.self, forKey: .worktreePath)
        state = try container.decode(String.self, forKey: .state)
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        openedBy = try container.decodeIfPresent(OpenedBy.self, forKey: .openedBy)
        let createdText = try container.decode(String.self, forKey: .createdAt)
        guard let created = SummaryTimestamp.parse(createdText) else {
            throw DecodingError.dataCorruptedError(forKey: .createdAt, in: container, debugDescription: "createdAt 不是 ISO 8601 時間：\(createdText)")
        }
        createdAt = created
        lastReply = try container.decodeIfPresent(String.self, forKey: .lastReply)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(agentType.rawValue, forKey: .agentType)
        try container.encode(branch, forKey: .branch)
        try container.encode(worktreePath, forKey: .worktreePath)
        try container.encode(state, forKey: .state)
        try container.encode(agent, forKey: .agent)
        try container.encode(reason, forKey: .reason)
        try container.encode(openedBy, forKey: .openedBy)
        try container.encode(createdAtText, forKey: .createdAt)
        try container.encodeIfPresent(lastReply, forKey: .lastReply)
    }

    var createdAtText: String { SummaryTimestamp.text(createdAt) }
}

/// 回給 CLI 的 Tab agent 狀態；沒有值的欄位同樣明確寫成 `null`。
/// `workspaceName`、`tabNumber` 是查詢當下的位置，之後關 Tab 或拖動 Tab 都會改變。
struct ControlTabAgentSummary: Codable, Sendable, Equatable {
    var id: String
    var name: String
    var agentType: TaskAgent
    var workingDirectory: String
    var workspaceName: String
    var tabNumber: Int?
    var agent: String?
    var reason: String?
    var openedBy: OpenedBy?
    var createdAt: Date
    /// 停下來（閒置）時最近一輪完整的回覆；JSON 只在有值時寫出，舊版 App 沒有這個欄位時是 nil。
    var lastReply: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, agentType, workingDirectory, workspaceName, tabNumber, agent, reason, openedBy, createdAt, lastReply
    }

    init(
        id: String,
        name: String,
        agentType: TaskAgent,
        workingDirectory: String,
        workspaceName: String,
        tabNumber: Int?,
        agent: String?,
        reason: String?,
        openedBy: OpenedBy?,
        createdAt: Date,
        lastReply: String? = nil
    ) {
        self.id = id
        self.name = name
        self.agentType = agentType
        self.workingDirectory = workingDirectory
        self.workspaceName = workspaceName
        self.tabNumber = tabNumber
        self.agent = agent
        self.reason = reason
        self.openedBy = openedBy
        self.createdAt = createdAt
        self.lastReply = lastReply
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let agentName = try container.decode(String.self, forKey: .agentType)
        guard let decodedAgentType = TaskAgent(rawValue: agentName) else {
            throw DecodingError.dataCorruptedError(
                forKey: .agentType, in: container, debugDescription: "不認得的 agentType：\(agentName)")
        }
        agentType = decodedAgentType
        workingDirectory = try container.decode(String.self, forKey: .workingDirectory)
        workspaceName = try container.decode(String.self, forKey: .workspaceName)
        tabNumber = try container.decodeIfPresent(Int.self, forKey: .tabNumber)
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        openedBy = try container.decodeIfPresent(OpenedBy.self, forKey: .openedBy)
        let createdText = try container.decode(String.self, forKey: .createdAt)
        guard let created = SummaryTimestamp.parse(createdText) else {
            throw DecodingError.dataCorruptedError(forKey: .createdAt, in: container, debugDescription: "createdAt 不是 ISO 8601 時間：\(createdText)")
        }
        createdAt = created
        lastReply = try container.decodeIfPresent(String.self, forKey: .lastReply)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(agentType.rawValue, forKey: .agentType)
        try container.encode(workingDirectory, forKey: .workingDirectory)
        try container.encode(workspaceName, forKey: .workspaceName)
        try container.encode(tabNumber, forKey: .tabNumber)
        try container.encode(agent, forKey: .agent)
        try container.encode(reason, forKey: .reason)
        try container.encode(openedBy, forKey: .openedBy)
        try container.encode(createdAtText, forKey: .createdAt)
        try container.encodeIfPresent(lastReply, forKey: .lastReply)
    }

    var createdAtText: String { SummaryTimestamp.text(createdAt) }
}

/// `tab.new` 的結果：新 Tab agent 的狀態，加上給發起者的 `next`（接著要跑的 wait 指令）與 `note`。
struct ControlTabCreated: Codable, Sendable, Equatable {
    var tab: ControlTabAgentSummary
    var next: String?
    var note: String

    private enum CodingKeys: String, CodingKey {
        case tab, next, note
    }

    init(tab: ControlTabAgentSummary, next: String?, note: String) {
        self.tab = tab
        self.next = next
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tab = try container.decode(ControlTabAgentSummary.self, forKey: .tab)
        next = try container.decodeIfPresent(String.self, forKey: .next)
        note = try container.decode(String.self, forKey: .note)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tab, forKey: .tab)
        try container.encode(next, forKey: .next)
        try container.encode(note, forKey: .note)
    }
}

/// `task.discard` 的結果：丟棄的是哪一個任務（Workspace、worktree、branch 與紀錄都已刪除）。
struct ControlTaskDiscarded: Codable, Sendable, Equatable {
    var id: String
    var name: String
    var branch: String
}

/// `tab.close` 的結果：關掉的是哪一個 Tab agent（位置是關閉前的 Workspace）。
struct ControlTabClosed: Codable, Sendable, Equatable {
    var id: String
    var name: String
    var workspaceName: String
}

struct ControlTabWaitResult: Codable, Sendable, Equatable {
    var tabs: [ControlTabAgentSummary]
    var gone: [String]
    var timedOut: Bool
}

struct ControlWaitResult: Codable, Sendable, Equatable {
    var tasks: [ControlTaskSummary]
    var gone: [String]
    var timedOut: Bool
}

enum ControlErrorCode: String, Codable, Sendable, Equatable {
    case badRequest = "bad_request"
    case unsupported
    case unauthorized
    case tooLarge = "too_large"
    case busy
    case limitReached = "limit_reached"
    case notARepository = "not_a_repository"
    case invalidDraft = "invalid_draft"
    case gitFailed = "git_failed"
    case notFound = "not_found"
    /// `tab.close`、`task.discard`：不是這個終端機開的。
    case forbidden
    /// `tab.close`、`task.discard`：agent 還在工作、在等使用者，或看不出是否停下來。
    case agentNotStopped = "agent_not_stopped"
    /// `task.discard`：任務還有沒收好的東西（未 commit 的檔案、沒合併的 commit、worktree 裡的 Tab agent），
    /// 或狀態不能由 CLI 丟棄（清理失敗、遺失、合併中）。
    case notDiscardable = "not_discardable"
    case `internal`
    /// 以下兩個只由 CLI 自己產生，App 不會回：本機參數錯誤（結束碼 2）與連不到 Splex（結束碼 3）。
    case usageError = "usage_error"
    case connectionFailed = "connection_failed"
}

/// 一行回應：成功 `{"ok":true,"result":{…}}`，失敗 `{"ok":false,"error":{"code":…,"message":…}}`。
/// `result` 的形狀由送出的指令決定，所以只編碼、不自己解碼；解碼用 `decode(_:for:)`。
enum ControlResponse: Encodable, Sendable, Equatable {
    case task(ControlTaskSummary)
    case tasks([ControlTaskSummary])
    case wait(ControlWaitResult)
    case taskDiscarded(ControlTaskDiscarded)
    case tabCreated(ControlTabCreated)
    case tabAgent(ControlTabAgentSummary)
    case tabAgents([ControlTabAgentSummary])
    case tabWait(ControlTabWaitResult)
    case tabClosed(ControlTabClosed)
    case departmentList(ControlDepartmentList)
    case departmentSent(ControlDepartmentSent)
    case departmentLog(ControlDepartmentLog)
    case failure(ControlErrorCode, String)

    private enum CodingKeys: String, CodingKey {
        case ok, result, error
    }

    private enum ErrorKeys: String, CodingKey {
        case code, message
    }

    private struct TaskList: Codable {
        var tasks: [ControlTaskSummary]
    }

    private struct TabList: Codable {
        var tabs: [ControlTabAgentSummary]
    }

    /// `ok == false` 與指令無關，一律解成 `.failure`；成功的 `result` 依 `command` 決定解成哪一種。
    static func decode(_ line: Data, for command: ControlCommand) throws -> ControlResponse {
        let decoder = JSONDecoder()
        let envelope = try decoder.decode(Envelope.self, from: line)
        guard envelope.ok else {
            // 新版 App 可能回舊版 CLI 不認得的錯誤碼；保留訊息，當成 internal 處理。
            let failure = try decoder.decode(FailureEnvelope.self, from: line).error
            return .failure(ControlErrorCode(rawValue: failure.code) ?? .internal, failure.message)
        }
        switch command {
        case .departmentList:
            return .departmentList(try decoder.decode(Success<ControlDepartmentList>.self, from: line).result)
        case .departmentSend:
            return .departmentSent(try decoder.decode(Success<ControlDepartmentSent>.self, from: line).result)
        case .departmentLog:
            return .departmentLog(try decoder.decode(Success<ControlDepartmentLog>.self, from: line).result)
        case .taskNew, .taskStatus:
            return .task(try decoder.decode(Success<ControlTaskSummary>.self, from: line).result)
        case .taskList:
            return .tasks(try decoder.decode(Success<TaskList>.self, from: line).result.tasks)
        case .taskWait:
            return .wait(try decoder.decode(Success<ControlWaitResult>.self, from: line).result)
        case .taskDiscard:
            return .taskDiscarded(try decoder.decode(Success<ControlTaskDiscarded>.self, from: line).result)
        case .tabNew:
            return .tabCreated(try decoder.decode(Success<ControlTabCreated>.self, from: line).result)
        case .tabStatus:
            return .tabAgent(try decoder.decode(Success<ControlTabAgentSummary>.self, from: line).result)
        case .tabClose:
            return .tabClosed(try decoder.decode(Success<ControlTabClosed>.self, from: line).result)
        case .tabList:
            return .tabAgents(try decoder.decode(Success<TabList>.self, from: line).result.tabs)
        case .tabWait:
            return .tabWait(try decoder.decode(Success<ControlTabWaitResult>.self, from: line).result)
        }
    }

    private struct Envelope: Decodable {
        var ok: Bool
    }

    private struct Success<Result: Decodable>: Decodable {
        var result: Result
    }

    private struct FailureEnvelope: Decodable {
        struct Detail: Decodable {
            var code: String
            var message: String
        }
        var error: Detail
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .task(let task):
            try container.encode(true, forKey: .ok)
            try container.encode(task, forKey: .result)
        case .tasks(let tasks):
            try container.encode(true, forKey: .ok)
            try container.encode(TaskList(tasks: tasks), forKey: .result)
        case .wait(let result):
            try container.encode(true, forKey: .ok)
            try container.encode(result, forKey: .result)
        case .taskDiscarded(let discarded):
            try container.encode(true, forKey: .ok)
            try container.encode(discarded, forKey: .result)
        case .tabCreated(let created):
            try container.encode(true, forKey: .ok)
            try container.encode(created, forKey: .result)
        case .tabAgent(let tab):
            try container.encode(true, forKey: .ok)
            try container.encode(tab, forKey: .result)
        case .tabAgents(let tabs):
            try container.encode(true, forKey: .ok)
            try container.encode(TabList(tabs: tabs), forKey: .result)
        case .tabWait(let result):
            try container.encode(true, forKey: .ok)
            try container.encode(result, forKey: .result)
        case .tabClosed(let closed):
            try container.encode(true, forKey: .ok)
            try container.encode(closed, forKey: .result)
        case .departmentList(let result):
            try container.encode(true, forKey: .ok)
            try container.encode(result, forKey: .result)
        case .departmentSent(let result):
            try container.encode(true, forKey: .ok)
            try container.encode(result, forKey: .result)
        case .departmentLog(let result):
            try container.encode(true, forKey: .ok)
            try container.encode(result, forKey: .result)
        case .failure(let code, let message):
            try container.encode(false, forKey: .ok)
            var error = container.nestedContainer(keyedBy: ErrorKeys.self, forKey: .error)
            try error.encode(code, forKey: .code)
            try error.encode(message, forKey: .message)
        }
    }
}

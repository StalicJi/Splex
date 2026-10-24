import Foundation

/// App 與 `splex` CLI 共用的協定常數。兩邊編譯同一份檔案，版本永遠一致。
enum ControlProtocol {
    static let version = 2
    static let cliVersion = "0.2.0"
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
}

/// 編碼成 `command` 字串與 `arguments` 物件兩個鍵（spec 4.5）。
enum ControlCommand: Codable, Sendable, Equatable {
    case taskNew(TaskNewArguments)
    case taskList
    case taskStatus(id: String)
    case taskWait(ids: [String], timeout: Int)

    private enum CodingKeys: String, CodingKey {
        case command, arguments
    }

    private enum ArgumentKeys: String, CodingKey {
        case name, prompt, base, repo, agentType, id, ids, timeout
    }

    var wireName: String {
        switch self {
        case .taskNew: "task.new"
        case .taskList: "task.list"
        case .taskStatus: "task.status"
        case .taskWait: "task.wait"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .command)
        if name == "task.list" {
            self = .taskList
            return
        }
        guard ["task.new", "task.status", "task.wait"].contains(name) else {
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
                agentType: agentType
            ))
        case "task.status":
            self = .taskStatus(id: try arguments.decode(String.self, forKey: .id))
        default:
            self = .taskWait(
                ids: try arguments.decode([String].self, forKey: .ids),
                timeout: try arguments.decode(Int.self, forKey: .timeout)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(wireName, forKey: .command)
        var arguments = container.nestedContainer(keyedBy: ArgumentKeys.self, forKey: .arguments)
        switch self {
        case .taskNew(let newTask):
            try arguments.encode(newTask.name, forKey: .name)
            try arguments.encode(newTask.prompt, forKey: .prompt)
            try arguments.encode(newTask.base, forKey: .base)
            try arguments.encode(newTask.repo, forKey: .repo)
            try arguments.encode(newTask.agentType.rawValue, forKey: .agentType)
        case .taskList:
            break
        case .taskStatus(let id):
            try arguments.encode(id, forKey: .id)
        case .taskWait(let ids, let timeout):
            try arguments.encode(ids, forKey: .ids)
            try arguments.encode(timeout, forKey: .timeout)
        }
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

    private enum CodingKeys: String, CodingKey {
        case id, name, agentType, branch, worktreePath, state, agent, reason, openedBy, createdAt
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
        createdAt: Date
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
        guard let created = Self.parseTimestamp(createdText) else {
            throw DecodingError.dataCorruptedError(forKey: .createdAt, in: container, debugDescription: "createdAt 不是 ISO 8601 時間：\(createdText)")
        }
        createdAt = created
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
    }

    /// 時間自己轉成字串，不依賴呼叫端 encoder 的日期策略；精度到秒（`2026-10-23T14:00:00Z`）。
    var createdAtText: String {
        createdAt.formatted(Date.ISO8601FormatStyle())
    }

    private static func parseTimestamp(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle()) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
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
    case `internal`
    /// 以下兩個只由 CLI 自己產生，App 不會回：本機參數錯誤（結束碼 2）與連不到 Splex（結束碼 3）。
    case usageError = "usage_error"
    case connectionFailed = "connection_failed"
}

/// 一行回應：成功 `{"ok":true,"result":{…}}`，失敗 `{"ok":false,"error":{"code":…,"message":…}}`。
/// `result` 依種類是任務物件、`{"tasks":[…]}`（list）或 `{"tasks":[…],"gone":[…],"timedOut":…}`（wait）。
enum ControlResponse: Codable, Sendable, Equatable {
    case task(ControlTaskSummary)
    case tasks([ControlTaskSummary])
    case wait(ControlWaitResult)
    case failure(ControlErrorCode, String)

    private enum CodingKeys: String, CodingKey {
        case ok, result, error
    }

    private enum ErrorKeys: String, CodingKey {
        case code, message
    }

    private enum ResultKeys: String, CodingKey {
        case tasks, timedOut
    }

    private struct TaskList: Codable {
        var tasks: [ControlTaskSummary]
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Bool.self, forKey: .ok) else {
            let error = try container.nestedContainer(keyedBy: ErrorKeys.self, forKey: .error)
            // 新版 App 可能回舊版 CLI 不認得的錯誤碼；保留訊息，當成 internal 處理。
            let code = ControlErrorCode(rawValue: try error.decode(String.self, forKey: .code)) ?? .internal
            self = .failure(code, try error.decode(String.self, forKey: .message))
            return
        }
        let result = try container.nestedContainer(keyedBy: ResultKeys.self, forKey: .result)
        if result.contains(.timedOut) {
            self = .wait(try container.decode(ControlWaitResult.self, forKey: .result))
        } else if result.contains(.tasks) {
            self = .tasks(try container.decode(TaskList.self, forKey: .result).tasks)
        } else {
            self = .task(try container.decode(ControlTaskSummary.self, forKey: .result))
        }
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
        case .failure(let code, let message):
            try container.encode(false, forKey: .ok)
            var error = container.nestedContainer(keyedBy: ErrorKeys.self, forKey: .error)
            try error.encode(code, forKey: .code)
            try error.encode(message, forKey: .message)
        }
    }
}

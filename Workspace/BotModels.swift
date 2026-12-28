import Foundation

extension TaskAgent: Codable {}

struct BotConfiguration: Codable, Equatable, Sendable {
    var name: String
    var responsibility: String
    var agent: TaskAgent
    var projectID: ProjectID
}

struct Bot: Codable, Equatable, Sendable, Identifiable {
    let id: BotID
    var configuration: BotConfiguration
    var memory: String = ""

    var name: String { configuration.name }
    var responsibility: String { configuration.responsibility }
    var agent: TaskAgent { configuration.agent }
    var projectID: ProjectID { configuration.projectID }

    var directConversationID: BotConversationID { BotConversationID(id.rawValue) }
}

extension BotConfiguration {
    private enum CodingKeys: String, CodingKey { case name, responsibility, agent, projectID }

    fileprivate static var recoveredDefault: Self {
        Self(name: "未命名 Bot", responsibility: "", agent: .claude, projectID: ProjectID())
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self = Self.recoveredDefault
        name = (try? fields.decode(String.self, forKey: .name)) ?? name
        responsibility = (try? fields.decode(String.self, forKey: .responsibility)) ?? responsibility
        agent = (try? fields.decode(TaskAgent.self, forKey: .agent)) ?? agent
        projectID = (try? fields.decode(ProjectID.self, forKey: .projectID)) ?? projectID
    }
}

extension Bot {
    private enum CodingKeys: String, CodingKey { case id, configuration, memory }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(BotID.self, forKey: .id)
        configuration = (try? fields.decode(BotConfiguration.self, forKey: .configuration)) ?? .recoveredDefault
        memory = (try? fields.decode(String.self, forKey: .memory)) ?? ""
    }
}

struct BotSender: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case user, bot, system }

    let id: String
    let name: String
    let kind: Kind

    static let user = Self(id: "user", name: "使用者", kind: .user)
}

enum BotMessageState: String, Codable, Sendable {
    case queued, working, completed, failed, stopped, interrupted
}

struct BotMessage: Codable, Equatable, Sendable, Identifiable {
    let id: BotMessageID
    let botID: BotID
    let sender: BotSender
    let content: String
    let time: Date
    var state: BotMessageState
    var duration: TimeInterval?
    var reply: String?
    var responder: BotSender?
    var note: String?
    var addedToMemory = false
}

struct BotConversationStatus: Equatable, Sendable {
    var isWorking = false
    var startedAt: Date?
    var hasQueuedMessage = false
}

struct BotTurnOptions: Sendable {
    var directory: URL?
    var permission: BotPermission = .readOnly
    var schema: BotTurnSchema?
    var prompt: String?
    var timeout: Duration = BotTurnRequest.defaultTimeout
}

enum BotActionError: LocalizedError, Equatable {
    case missingBot, emptyName, longName, invalidName, duplicateName, longMemory
    case emptyMessage, longMessage, queueFull, missingMessage, cannotRetry, shuttingDown
    case forbidden(String)

    var errorDescription: String? {
        switch self {
        case .missingBot: "找不到 Bot。"
        case .emptyName: "請輸入 Bot 名字。"
        case .longName: "Bot 名字最多 20 字。"
        case .invalidName: "Bot 名字不能包含換行或 @。"
        case .duplicateName: "這個 Bot 名字已使用。"
        case .longMemory: "記憶最多 8,000 字。"
        case .emptyMessage: "請輸入訊息。"
        case .longMessage: "訊息最多 20,000 字。"
        case .queueFull: "已有一則訊息在等待。"
        case .missingMessage: "找不到訊息。"
        case .cannotRetry: "這則訊息目前無法重試。"
        case .shuttingDown: "App 正在結束。"
        case .forbidden(let reason): reason
        }
    }
}

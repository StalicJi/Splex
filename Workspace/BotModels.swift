import Foundation

extension TaskAgent: Codable {}

struct BotConfiguration: Codable, Equatable, Sendable {
    var name: String
    var responsibility: String
    var agent: TaskAgent
    var projectID: ProjectID
    var avatar: BotAvatarStyle? = nil
}

struct Bot: Codable, Equatable, Sendable, Identifiable {
    let id: BotID
    var configuration: BotConfiguration
    var memory: String = ""

    var name: String { configuration.name }
    var responsibility: String { configuration.responsibility }
    var agent: TaskAgent { configuration.agent }
    var projectID: ProjectID { configuration.projectID }

    var avatar: BotAvatarStyle { configuration.avatar ?? .legacyAvatar(for: id) }

    var directConversationID: BotConversationID { BotConversationID(id.rawValue) }
}

extension BotConfiguration {
    private enum CodingKeys: String, CodingKey { case name, responsibility, agent, projectID, avatar }

    fileprivate static var recoveredDefault: Self {
        Self(name: "未命名 Bot", responsibility: "", agent: .claude, projectID: ProjectID())
    }

    init(from decoder: Decoder) throws { self = try Self.recover(from: decoder).configuration }

    fileprivate static func recover(from decoder: Decoder) throws -> (configuration: Self, partial: Bool) {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        var value = Self.recoveredDefault
        let agent = try? fields.decode(TaskAgent.self, forKey: .agent)
        value.name = (try? fields.decode(String.self, forKey: .name)) ?? value.name
        value.responsibility = (try? fields.decode(String.self, forKey: .responsibility)) ?? value.responsibility
        value.agent = agent ?? value.agent
        value.projectID = (try? fields.decode(ProjectID.self, forKey: .projectID)) ?? value.projectID
        value.avatar = try? fields.decode(BotAvatarStyle.self, forKey: .avatar)
        return (value, fields.contains(.agent) && agent == nil)
    }
}

extension Bot {
    private enum CodingKeys: String, CodingKey { case id, configuration, memory }

    init(from decoder: Decoder) throws { self = try Self.recover(from: decoder).bot }

    static func recover(from decoder: Decoder) throws -> (bot: Self, partial: Bool) {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let id = try fields.decode(BotID.self, forKey: .id)
        let configuration = try? BotConfiguration.recover(from: fields.superDecoder(forKey: .configuration))
        let memory = try? fields.decode(String.self, forKey: .memory)
        let partial = configuration?.partial == true || (fields.contains(.memory) && memory == nil)
        return (Self(id: id, configuration: configuration?.configuration ?? .recoveredDefault, memory: memory ?? ""), partial)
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
    enum WorkNoticeKind: String, Codable, Sendable {
        case dispatch, check, returned, needsAttention, approved
    }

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
    var workID: BotWorkID?
    var workNoticeKind: WorkNoticeKind?
    @BotIssueURLs var issueURLs: [String]? = nil
}

/// 只容忍單據關聯欄位的格式錯誤，讓整則訊息仍可正常載入。
@propertyWrapper
struct BotIssueURLs: Codable, Equatable, Sendable {
    var wrappedValue: [String]?

    init(wrappedValue: [String]?) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        let urls = try LossyArray<String>(from: decoder).elements.filter { value in
            guard let url = URL(string: value), let host = url.host, !host.isEmpty else { return false }
            return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        }
        wrappedValue = urls.isEmpty ? nil : urls
    }

    func encode(to encoder: Encoder) throws {
        try LossyArray(wrappedValue ?? []).encode(to: encoder)
    }
}

extension KeyedDecodingContainer {
    func decode(_ type: BotIssueURLs.Type, forKey key: Key) throws -> BotIssueURLs {
        try decodeIfPresent(type, forKey: key) ?? BotIssueURLs(wrappedValue: nil)
    }
}

extension KeyedEncodingContainer {
    mutating func encode(_ value: BotIssueURLs, forKey key: Key) throws {
        if value.wrappedValue?.isEmpty == false {
            try encodeIfPresent(Optional(value), forKey: key)
        }
    }
}

struct BotWorkNotice {
    let kind: BotMessage.WorkNoticeKind
    let text: String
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
    var groupRole: BotGroupRole?
    var workID: BotWorkID?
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
